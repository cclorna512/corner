import Foundation

/// Split an already measured server interval. The physical process tree keeps
/// its own baseline even when a client opens, closes or changes directories.
struct ServerLoad: Sendable {
    static let serverTitle = "Codex shared server"
    static let workersTitle = "Unmatched workers"

    let id: ProcessID
    private let baseReadings: Readings
    private(set) var readings: Readings
    let processes: [ProcessLine]
    let confirmedCPU: Double

    // Keep the server-wide gaps separate from startup time carried
    // by individual workers. A split or merge rebuilds the latter from
    // the exact rows in each share, without charging the total twice.
    init(id: ProcessID, readings: Readings, processes: [ProcessLine], confirmedCPU: Double) {
        self.id = id
        self.baseReadings = readings
        self.processes = processes
        self.confirmedCPU = confirmedCPU
        var result = readings
        for line in processes {
            guard let ticks = line.startupTicks else { continue }
            result.unplacedCPUSeconds += Double(ticks) * MachClock.secondsPerTick
            result.issues.insert(.startup)
            result.partialCPU = true
        }
        self.readings = result
    }

    // Each service owns an independent counter history. Combine only
    // after measurement so every root stays out of the worker allocation.
    func including(_ other: Self) -> Self {
        var lines = other.processes
        for index in lines.indices where lines[index].pid == other.id.pid {
            lines[index].serverHelper = true
        }
        return Self(id: id, readings: .sum([baseReadings, other.baseReadings]),
                    processes: processes + lines, confirmedCPU: confirmedCPU + other.confirmedCPU)
    }

    private func isInfrastructure(_ line: ProcessLine) -> Bool {
        line.pid == id.pid || line.serverHelper == true
    }

    // The two footer amounts explain disjoint portions of the remainder.
    // Only the original aggregate contributes to the panel total.
    var unassignedWorkers: Self? {
        let workers = processes.filter { !isInfrastructure($0) }
        guard !workers.isEmpty else { return nil }
        let measured = Readings.sum(workers.map { Readings(ramBytes: $0.ramBytes, cpuPercent: $0.cpuPercent) })
        guard (measured.ramBytes ?? 0) > 0 || (measured.cpuPercent ?? 0) > 0 ||
              workers.contains(where: { $0.startupTicks != nil }) else { return nil }
        var work = measured
        work.partialRAM = work.partialRAM || baseReadings.partialRAM
        work.partialCPU = work.partialCPU || baseReadings.partialCPU
        return Self(id: id, readings: work, processes: workers, confirmedCPU: measured.cpuPercent ?? 0)
    }

    func serverOverhead(excluding workers: Self?) -> Self? {
        var overhead = remainder(lines: processes.filter(isInfrastructure),
                                 movedBytes: workers?.readings.ramBytes ?? 0,
                                 movedCPU: workers?.readings.cpuPercent ?? 0)
        guard (overhead.readings.ramBytes ?? 0) > 0 || (overhead.readings.cpuPercent ?? 0) > 0 ||
              overhead.readings.issues.contains(.startup) else { return nil }
        // Only the classification is uncertain. The current measurements
        // still count once in the total and unrelated worker splits are valid.
        if overhead.processes.contains(where: { $0.helperUnverified == true }) {
            overhead.readings.issues.insert(.helper)
            overhead.readings.partialRAM = true
            overhead.readings.partialCPU = true
        }
        return overhead
    }

    var hasDockerClient: Bool { processes.contains(where: \.isDockerClient) }

    func help(_ metric: Metric) -> String {
        let lines = processes.sorted { ($0.value(metric) ?? -1) > ($1.value(metric) ?? -1) }.prefix(3)
        let details = lines.map { line in
            let amount = line.value(metric).map { Format.amount($0, metric: metric) } ?? "—"
            return "\(line.name) · PID \(line.pid) · \(amount)"
        }
        let description = processes.contains(where: isInfrastructure)
            ? "Terminal server and bundled helpers. Includes any CPU left after workers exit. Counted once in the total."
            : "Live workers without a unique session match. Included in the total."
        return ([description, hasDockerClient ? Session.dockerNote : "",
                 Format.panelExplanation(readings, metric: metric)] + details).filter { !$0.isEmpty }.joined(separator: "\n")
    }

    private static let broadRoots: Set<String> = ["/", "/Users", "/tmp", "/private/tmp", "/var/tmp", "/private/var/tmp",
        FileManager.default.homeDirectoryForCurrentUser.path, FileManager.default.temporaryDirectory.path]

    static func couldBelong(_ path: String, to root: String) -> Bool {
        path == root || (!broadRoots.contains(root) && path.hasPrefix(root + "/"))
    }

    func distribute(to sessions: inout [Observation], directories: [ProcessID: String]) -> Self? {
        let clients = sessions.indices.filter { sessions[$0].agent == .codex }
        guard let first = clients.first else { return nil }
        let byDirectory = Dictionary(grouping: clients, by: { directories[sessions[$0].id] })
        // A build tool often changes into a subfolder. Only infer an owner
        // when exactly one project contains it, with complete path components.
        // A client opened in the home or temp directory doesn't own its subtree.
        func owner(of line: ProcessLine) -> Int? {
            guard !isInfrastructure(line) else { return nil }
            if clients.count == 1 && !sessions[first].suffixOnly { return first }
            guard let start = line.start,
                  let path = directories[ProcessID(pid: line.pid, start: start)] else { return nil }
            if let exact = byDirectory[path] { return exact.count == 1 ? exact.first : nil }
            guard byDirectory[nil] == nil else { return nil }
            var match: Int?
            for (root, indices) in byDirectory {
                guard let root, Self.couldBelong(path, to: root) else { continue }
                guard match == nil, indices.count == 1 else { return nil }
                match = indices[0]
            }
            return match
        }
        var matched: [Int: [ProcessLine]] = [:]
        var shared: [ProcessLine] = []
        guard baseReadings.ramBytes != nil else { return self }
        for line in processes {
            // A client that changed identity during sampling still
            // competes for a match, but cannot receive another tree's work.
            if let index = owner(of: line), sessions[index].acceptsWorkers {
                matched[index, default: []].append(line)
            } else {
                shared.append(line)
            }
        }
        guard !matched.isEmpty else { return self }
        var movedBytes: UInt64 = 0
        var movedCPU = CPUSum()
        for (index, lines) in matched {
            let ram = lines.reduce(UInt64(0)) { $0 + $1.ramBytes }
            let cpu = lines.reduce(into: CPUSum()) { $0.add($1.cpuPercent ?? 0) }.value
            movedBytes += ram
            movedCPU.add(cpu)
            var issues = baseReadings.issues.subtracting([.timing, .recovered, .waiting, .shortfall, .startup])
            if !lines.contains(where: { $0.detached == true }) { issues.remove(.detached) }
            // These lines were verified individually. An unreadable sibling
            // belongs to its previous client, or to the shared remainder.
            let incomplete = lines.contains { $0.cpuPercent == nil }
            issues.subtract([.changed, .unreadable, .missingWorker])
            if !incomplete { issues.remove(.directOnly) }
            let share = Readings(ramBytes: ram, cpuPercent: baseReadings.cpuPercent.map { _ in cpu },
                                 partialCPU: baseReadings.cpuPercent == nil || incomplete, issues: issues)
            sessions[index].include(Self(id: id, readings: share, processes: lines, confirmedCPU: cpu))
        }
        return remainder(lines: shared, movedBytes: movedBytes, movedCPU: movedCPU.value)
    }

    // CPU credited after exit has no reliable worker identity. Leave that
    // uncertainty with the server even when there is only one terminal.
    private func remainder(lines: [ProcessLine], movedBytes: UInt64, movedCPU: Double) -> Self {
        var issues = baseReadings.issues
        if !lines.contains(where: { $0.detached == true }) { issues.remove(.detached) }
        // After both matched and unmatched workers move out, tiny subtraction
        // noise can remain. Use the same floor as Session.other, well below
        // one CPU tick even at the three-second sampling limit.
        func remaining(_ rate: Double) -> Double {
            let delta = rate - movedCPU
            return movedCPU > 0 && delta <= 1e-10 ? 0 : max(0, delta)
        }
        let rest = Readings(ramBytes: baseReadings.ramBytes.map { $0 - movedBytes },
                            cpuPercent: baseReadings.cpuPercent.map(remaining),
                            partialRAM: baseReadings.partialRAM, partialCPU: baseReadings.partialCPU,
                            uncertainCPU: baseReadings.uncertainCPU, unplacedCPUSeconds: baseReadings.unplacedCPUSeconds,
                            issues: issues)
        return Self(id: id, readings: rest, processes: lines, confirmedCPU: remaining(confirmedCPU))
    }
}

private extension Observation {
    mutating func include(_ load: ServerLoad) {
        readings = .sum([readings, load.readings])
        confirmedCPU += load.confirmedCPU
        for var line in load.processes {
            line.viaServer = true
            processes.append(line)
        }
    }
}
