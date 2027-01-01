import Foundation

let gibibyte = 1_073_741_824.0

enum Agent: String, Codable, Sendable {
    case claude = "Claude Code"
    // Only terminal clients (.codex) share the registered terminal daemon.
    case codex = "Codex"
    case codexStandalone = "Codex (standalone)"
    case codexDesktop = "Codex (ChatGPT)"
    case codexVSCode = "Codex (VS Code)"
    case codexShared = "Codex shared"

    var species: Species { self == .claude ? .crab : .cloud }
    var requiresMarker: Bool { isGroupedServer || self == .codexStandalone }
    var isGroupedServer: Bool { self == .codexDesktop || self == .codexVSCode }
    var fallback: String {
        switch self {
        case .claude: "claude"
        case .codex, .codexStandalone: "codex"
        case .codexDesktop: "ChatGPT"
        case .codexVSCode: "VS Code"
        case .codexShared: rawValue
        }
    }
}

enum Species: String, Codable, CaseIterable, Sendable { case crab, cloud }
enum Tint: String, Codable, CaseIterable, Sendable {
    case coral, sky, mint, lilac, apricot
    case rose, buttercup, pistachio, lagoon, blueberry

    static func available(for agent: Agent, excluding used: Set<Tint>) -> Tint? {
        let preferred: Tint = agent == .claude ? .coral : .sky
        return used.contains(preferred) ? allCases.first { !used.contains($0) } : preferred
    }
}
enum Activity: String, Codable, CaseIterable, Sendable {
    case neutral, quiet, active
    case recentlyQuiet = "recently quiet"
}
enum Metric: String, CaseIterable, Sendable { case ram = "RAM", cpu = "CPU" }

/// Width as a fraction of the sprite's base width. Layout spends the
/// horizontal padding between the same two anchors used by the artwork.
enum RAMScale {
    private static let minimum = 0.45
    private static let light = 0.95
    private static let middle = 1.35
    private static let heavy = 1.47
    private static let maximum = 1.65

    static func growth(_ scale: Double) -> Double {
        min(1, max(0, (scale - light) / (heavy - light)))
    }

    // Keep light sessions comparable across Macs. Spread the remaining
    // growth above 1 GiB over the machine's installed memory.
    static func factor(_ load: Double, ceiling: Double) -> Double {
        guard ceiling > 0 else { return minimum }
        let gib = min(1, ceiling / 2)
        let half = gib / 2
        let knee = min(120.0 / 1024, half / 2)
        if load <= knee { return lightFactor(load / knee) }
        if load <= half {
            let t = (load - knee) / (half - knee)
            let u = max(0, 2 * t - 1)
            let smooth = u * u * (3 - 2 * u)
            return light + (middle - light) * (0.2 * t + 0.8 * smooth)
        }
        if load <= gib {
            let t = load / half - 1
            return middle + (heavy - middle) * t * t
        }
        let fraction = log2(min(load, ceiling) / gib) / log2(ceiling / gib)
        return heavy + (maximum - heavy) * pow(fraction, 0.75)
    }

    private static func lightFactor(_ fraction: Double) -> Double {
        sqrt(minimum * minimum + (light * light - minimum * minimum) * fraction * fraction)
    }

    // Keep the original space allowance for swaps, including when a large
    // pet changes rows. The actual artwork may also request more space.
    static func reservationFactor(_ value: Double, ceiling: Double) -> Double {
        guard ceiling > 0 else { return minimum }
        let load = min(ceiling, max(0, value))
        let gib = min(1, ceiling / 2)
        let half = gib / 2
        let knee = min(120.0 / 1024, half / 2)
        if load <= knee { return lightFactor(load / knee) }
        if load <= half {
            return light + (middle - light) * pow((load - knee) / (half - knee), 1.6)
        }
        if load <= gib {
            return middle + (heavy - middle) * log2(load / half)
        }
        let fraction = log(load / gib) / log(ceiling / gib)
        return heavy + (maximum - heavy) * (1 - pow(1 - fraction, 1.5))
    }
}

struct Capacity: Sendable {
    let physicalMemoryBytes: UInt64
    let activeLogicalCPUs: Int

    static var current: Self {
        let system = ProcessInfo.processInfo
        return Self(physicalMemoryBytes: system.physicalMemory, activeLogicalCPUs: system.activeProcessorCount)
    }

    func maximum(_ metric: Metric) -> Double {
        metric == .ram ? Double(physicalMemoryBytes) / gibibyte : Double(activeLogicalCPUs) * 100
    }

    func warningThreshold(_ metric: Metric) -> Double {
        maximum(metric) / (metric == .ram ? 4 : 2)
    }

    func sizeCeiling(_ metric: Metric) -> Double {
        metric == .ram ? maximum(.ram) : warningThreshold(.cpu)
    }

    func width(_ value: Double?, metric: Metric, base: Double) -> Double {
        let ceiling = sizeCeiling(metric)
        let load = min(ceiling, max(0, value ?? 0))
        switch metric {
        case .ram:
            return base * RAMScale.factor(load, ceiling: ceiling)
        case .cpu:
            guard ceiling > 0 else { return base * 0.70 }
            let q = log1p(load / 10) / log1p(ceiling / 10)
            return base * sqrt(0.49 + 1.6125 * q)
        }
    }
}

struct ProcessID: Hashable, Sendable {
    let pid: Int32
    let start: UInt64
}

struct ProcessLine: Decodable, Equatable, Sendable {
    let name: String
    var isDockerClient: Bool { name == "docker" || name == "docker-compose" || name == "docker-buildx" }
    let pid: Int32
    let ramBytes: UInt64
    var cpuPercent: Double?
    var start: UInt64?
    var folder: String?
    // A fresh snapshot can be shown before the first inspector-only lookup.
    var folderLookupFailed: Bool?
    var folderDetail: String? { folder ?? (folderLookupFailed == true ? "Folder unavailable" : nil) }
    var detached: Bool?
    var viaGroup: Bool?
    var viaServer: Bool?
    var serverHelper: Bool?
    var helperUnverified: Bool?
    var startupTicks: UInt64?

    func age(at sample: Date) -> String? {
        guard let start, start > 0 else { return nil }
        let seconds = max(0, Int(sample.timeIntervalSince1970 - Double(start) / 1e6))
        if seconds < 60 { return "\(seconds)s" }
        if seconds < 3600 { return "\(seconds / 60)m" }
        if seconds < 86400 { return "\(seconds / 3600)h \(seconds % 3600 / 60)m" }
        return "\(seconds / 86400)d"
    }

    func value(_ metric: Metric) -> Double? {
        metric == .ram ? Double(ramBytes) / gibibyte : cpuPercent
    }
}

enum Issue: String, Sendable, Hashable {
    case directOnly = "CPU includes only verified changes in live processes."
    case recovered = "Recovered CPU from an interrupted reading. Its exact timing is unknown."
    case startup = "A worker was already running when first measured. Only its verified share counts toward this rate."
    case unreadable = "Some process counters could not be read."
    case detached = "Includes detached workers."
    case changed = "The process tree changed during sampling."
    case registration = "Codex server registration unavailable. Its readings are excluded."
    case unmatched = "A previous worker has no unique session match. Its usage is in the shared total."
    case helper = "A previously verified helper could not be rechecked. Its usage stays with the server."
    case unlisted = "Session verified separately. Retrying the process list."
    case launcher = "Claude launcher path unavailable. Holding this session for one reading."
    case overflow = "A counter exceeded the supported range."
    case timing = "≈ Worker CPU can arrive late or be missed when several jobs exit together."
    case shortfall = "Worker exit order is unclear. Some CPU may be missing."
    case missingWorker = "A previously seen worker could not be verified. Its usage may be missing."
    case waiting = "Worker exit timing or CPU transfer is unresolved."
    case baseline = "Waiting for a second CPU sample."
    case reset = "The CPU baseline was reset after a gap or counter change."
    case scan = "Process discovery was interrupted."
    case markers = "Thread markers unavailable. Retrying without using old readings."
}

struct Readings: Sendable {
    let ramBytes: UInt64?
    let cpuPercent: Double?
    private var missingRAM: Bool
    private var missingCPU: Bool
    var hasMissingMeasurements: Bool { missingRAM || missingCPU }
    var uncertainCPU = 0.0
    var unplacedCPUSeconds = 0.0
    var issues: Set<Issue> = []
    var approximate: Bool { uncertainCPU > 0 }

    // The number includes CPU that macOS may have credited after a worker
    // exited. Only the portion placed in this interval can trigger a warning.
    var observedCPU: Double? {
        cpuPercent.map { CPUSum.normalized(max(0, $0 - uncertainCPU)) }
    }

    func aboveWarning(_ metric: Metric, capacity: Capacity) -> Bool {
        let load = metric == .cpu ? observedCPU : value(.ram)
        return (load ?? 0) > capacity.warningThreshold(metric)
    }

    init(ramBytes: UInt64?, cpuPercent: Double?, partialRAM: Bool = false, partialCPU: Bool = false,
         uncertainCPU: Double = 0, unplacedCPUSeconds: Double = 0, issues: Set<Issue> = []) {
        self.ramBytes = ramBytes
        self.cpuPercent = cpuPercent
        missingRAM = partialRAM
        missingCPU = partialCPU
        self.uncertainCPU = uncertainCPU
        self.unplacedCPUSeconds = unplacedCPUSeconds
        self.issues = issues
    }

    // Unresolved ownership limits what one pet can say. The shared
    // remainder includes the worker, so only actual gaps affect the total.
    var partialRAM: Bool {
        get { missingRAM || issues.contains(.unmatched) }
        set { missingRAM = newValue }
    }
    var partialCPU: Bool {
        get { missingCPU || issues.contains(.unmatched) }
        set { missingCPU = newValue }
    }

    func value(_ metric: Metric) -> Double? {
        metric == .ram ? ramBytes.map { Double($0) / gibibyte } : cpuPercent
    }

    func partial(_ metric: Metric) -> Bool { metric == .ram ? partialRAM : partialCPU }

    static func sum(_ readings: [Self], includingUnmatched: Bool = false) -> Self {
        var bytes: UInt64 = 0
        var rates = CPUSum()
        var overflow = false
        var issues = Set<Issue>()
        for item in readings {
            let addition = bytes.addingReportingOverflow(item.ramBytes ?? 0)
            overflow = overflow || addition.overflow
            bytes = addition.partialValue
            rates.add(item.cpuPercent ?? 0)
            issues.formUnion(item.issues)
        }
        let cpu = rates.value
        if includingUnmatched { issues.remove(.unmatched) }
        if overflow || !cpu.isFinite { issues.insert(.overflow) }
        return Self(
            ramBytes: !overflow && readings.contains { $0.ramBytes != nil } ? bytes : nil,
            cpuPercent: cpu.isFinite && readings.contains { $0.cpuPercent != nil } ? cpu : nil,
            partialRAM: overflow || readings.contains { $0.missingRAM || $0.ramBytes == nil },
            partialCPU: !cpu.isFinite || readings.contains { $0.missingCPU || $0.cpuPercent == nil },
            uncertainCPU: readings.reduce(0) { $0 + $1.uncertainCPU },
            unplacedCPUSeconds: readings.reduce(0) { $0 + $1.unplacedCPUSeconds }, issues: issues
        )
    }
}

struct Session: Identifiable, Sendable {
    let id: ProcessID
    let agent: Agent
    let name: String
    let suffix: String
    var tint: Tint?
    let state: Activity
    let readings: Readings
    let processes: [ProcessLine]
    var desktopThreads: Int?
    var enteredRecentlyQuiet = false
    var suffixOnly = false

    var label: String { name + suffix }
    static let dockerNote = "Docker client visible. VM and container usage excluded."
    var hasDockerClient: Bool {
        processes.contains(where: \.isDockerClient)
    }
    var hasGroupMatch: Bool { processes.contains { $0.viaGroup == true } }
    func top(_ metric: Metric) -> [ProcessLine] {
        Array(processes.sorted {
            let lhs = $0.value(metric) ?? -1, rhs = $1.value(metric) ?? -1
            return lhs == rhs ? $0.pid < $1.pid : lhs > rhs
        }.prefix(3))
    }
    func other(_ metric: Metric) -> Double? {
        guard let total = readings.value(metric) else { return nil }
        let rest = top(metric).reduce(total) { $0 - ($1.value(metric) ?? 0) }
        return rest > 0.0000000001 ? rest : nil
    }
}

struct LeftBehind: Sendable {
    var count = 0
    var processes: [ProcessLine] = []
    var summary: String {
        var data = Readings.sum(processes.map { Readings(ramBytes: $0.ramBytes, cpuPercent: nil) })
        data.partialRAM = count > processes.count
        return "\(count) left behind, " + Format.reading(data, metric: .ram)
    }
}

enum ServerEstimate {
    case soleTerminal, folderMatch

    var symbol: String { self == .soleTerminal ? "terminal" : "folder" }
    var rowLabel: String { self == .soleTerminal ? "Only terminal" : "Folder match" }
    var explanation: String {
        switch self {
        case .soleTerminal: "Estimate · Includes command workers because this is the only Codex terminal."
        case .folderMatch: "Estimate · Includes terminal server workers matched by working folder."
        }
    }
}

struct Snapshot: Sendable {
    var machine = MachineUsage()
    let capacity: Capacity
    private(set) var sessions: [Session]
    let sampledAt: Date
    let total: Readings
    let scanFailed: Bool
    let leftBehind: LeftBehind
    let sharedCodex: ServerLoad?
    private let terminalCount: Int
    let serverNote: ServerLoad?
    let sharedFootnote: ServerLoad?
    static let sessionLimit = 10
    private(set) var visibleLimit = sessionLimit
    private(set) var manuallyHidden: Set<ProcessID> = []
    // These keys affect presentation only. A missing pet never occupies a
    // visible slot, contributes usage or appears in the hidden count.
    struct ServerOrigin: Equatable, Sendable {
        let agent: Agent
        let host: ProcessID?
    }
    // Independent terminal clients may be grouped under their launcher for
    // one poll when both executable lookups fail. No measurements are cached.
    struct TerminalPeer: Sendable {
        let row: ProcessRow
        let launcher: ProcessID
        let provider: ProcessID
        let path: String?
        var hiddenPath: String?
    }
    private var peers: [ProcessID: TerminalPeer]
    private let serverOrigins: [ProcessID: ServerOrigin]
    private let retryTerminal: Bool
    private var missingSlots: [(id: ProcessID, index: Int, hidden: Bool, tint: Tint?)] = []

    init(capacity: Capacity, sessions: [Session], sampledAt: Date = .now, scanFailed: Bool = false,
         leftBehind: LeftBehind = LeftBehind(), sharedCodex: ServerLoad? = nil,
         pendingHandoff: Bool = false, serverOrigins: [ProcessID: ServerOrigin] = [:],
         peers: [ProcessID: TerminalPeer] = [:], retryTerminal: Bool = false) {
        self.retryTerminal = retryTerminal
        self.peers = peers
        self.serverOrigins = serverOrigins
        self.capacity = capacity
        self.sessions = sessions
        terminalCount = sessions.lazy.filter { $0.agent == .codex }.count
        let remainder = terminalCount > 0 ? sharedCodex : nil
        self.sharedCodex = remainder
        sharedFootnote = remainder?.unassignedWorkers
        serverNote = remainder?.serverOverhead(excluding: sharedFootnote)
        self.sampledAt = sampledAt
        self.scanFailed = scanFailed
        self.leftBehind = leftBehind
        var readings = sessions.map(\.readings)
        if let remainder { readings.append(remainder.readings) }
        if pendingHandoff {
            readings.append(Readings(ramBytes: nil, cpuPercent: nil, issues: [.changed]))
        }
        total = .sum(readings, includingUnmatched: remainder != nil)
        assignVisibleColors()
    }

    // Keep manually hidden sessions in their original positions. Filtering
    // before applying the limit lets waiting sessions fill vacancies.
    private var slots: [Int] {
        Array(sessions.indices.lazy.filter { !manuallyHidden.contains(sessions[$0].id) }.prefix(visibleLimit))
    }
    var visible: [Session] { slots.map { sessions[$0] } }
    var hidden: [Session] {
        let shown = Set(slots)
        return sessions.indices.filter { !shown.contains($0) }.map { sessions[$0] }
    }
    var hiddenCount: Int { sessions.count - min(visibleLimit, sessions.count - manuallyHidden.count) }
    var firstHidden: ProcessID? { hidden.first?.id }
    var hiddenTotal: Readings { .sum(hidden.map(\.readings)) }
    var isEmpty: Bool { sessions.isEmpty && leftBehind.count == 0 }
    var pollSeconds: Int { isEmpty && serverOrigins.isEmpty && !retryTerminal ? 5 : 1 }

    func neighbor(of id: ProcessID, offset: Int) -> ProcessID? {
        let pets = visible
        guard let i = pets.firstIndex(where: { $0.id == id }), pets.indices.contains(i + offset) else { return nil }
        return pets[i + offset].id
    }

    mutating func swapPets(_ first: ProcessID, _ second: ProcessID) {
        let indices = slots
        guard first != second, let a = indices.first(where: { sessions[$0].id == first }),
              let b = indices.first(where: { sessions[$0].id == second }) else { return }
        sessions.swapAt(a, b)
    }

    mutating func setVisibleLimit(_ value: Int) {
        let retained = Set(visible.map(\.id))
        visibleLimit = min(Self.sessionLimit, max(1, value))
        assignVisibleColors(preserving: retained)
    }

    mutating func setHidden(_ hidden: Bool, for id: ProcessID) {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        let retained = Set(visible.map(\.id))
        if hidden {
            manuallyHidden.insert(id)
        } else {
            manuallyHidden.remove(id)
            // Showing a pet from beyond the current limit should always make it
            // visible. The last visible pet then heads the automatic queue.
            if let last = slots.last, index > last {
                let returning = sessions.remove(at: index)
                sessions.insert(returning, at: last)
            }
        }
        assignVisibleColors(preserving: retained)
    }

    private mutating func assignVisibleColors(preserving retained: Set<ProcessID> = []) {
        let indices = slots
        var used = Set<Tint>()
        let first = indices.filter { retained.contains(sessions[$0].id) }
        let others = indices.filter { !retained.contains(sessions[$0].id) }
        for i in first + others {
            if let color = sessions[i].tint, used.insert(color).inserted { continue }
            if let color = Tint.available(for: sessions[i].agent, excluding: used) {
                sessions[i].tint = color
                used.insert(color)
            }
        }
    }

    // Keep user choices by process identity, while taking every measurement
    // and label from the new poll. An exited session loses its hidden flag.
    func keepingOrder(of last: Snapshot) -> Self {
        var copy = self
        copy.visibleLimit = last.visibleLimit
        copy.missingSlots.removeAll()
        guard !last.sessions.isEmpty || !last.missingSlots.isEmpty else { return copy }
        var incoming = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0) })
        copy.manuallyHidden = last.manuallyHidden.intersection(incoming.keys)
        // Only a missing executable can bridge a single poll. A new owner,
        // different executable or second miss discards the preference.
        for (id, peer) in peers {
            guard let prior = last.peers[id], peer.row == prior.row, peer.launcher == prior.launcher,
                  peer.provider == prior.provider else { continue }
            if peer.path == nil, incoming[id] == nil, last.manuallyHidden.contains(id) {
                copy.peers[id]?.hiddenPath = prior.path
            } else if let path = peer.path, incoming[id] != nil, prior.hiddenPath == path {
                copy.manuallyHidden.insert(id)
            }
        }
        func sameServer(_ id: ProcessID) -> Bool {
            guard let origin = serverOrigins[id] else { return false }
            return origin == last.serverOrigins[id]
        }
        // Merge returning IDs with the user's current order. Only the
        // immediately preceding sample may supply a missed slot.
        var pending = last.missingSlots[...]
        var ordered: [Session] = []
        func restore(before index: Int) {
            while let slot = pending.first, slot.index <= index {
                pending.removeFirst()
                guard sameServer(slot.id), var fresh = incoming.removeValue(forKey: slot.id) else { continue }
                // A promoted pet's displayed color can differ from the
                // roster's. Continuously visible pets still get first pick.
                fresh.tint = slot.tint ?? fresh.tint
                ordered.append(fresh)
                if slot.hidden { copy.manuallyHidden.insert(slot.id) }
            }
        }
        for (index, previous) in last.sessions.enumerated() {
            restore(before: index)
            guard var fresh = incoming.removeValue(forKey: previous.id) else {
                if sameServer(previous.id) {
                    copy.missingSlots.append((previous.id, ordered.count,
                                              last.manuallyHidden.contains(previous.id), previous.tint))
                }
                continue
            }
            fresh.tint = previous.tint ?? fresh.tint
            ordered.append(fresh)
        }
        restore(before: last.sessions.count)
        copy.sessions = ordered
        copy.sessions.append(contentsOf: sessions.filter { incoming[$0.id] != nil })
        copy.assignVisibleColors(preserving: Set(last.visible.map(\.id)))
        return copy
    }

    func estimate(for session: Session) -> ServerEstimate? {
        guard session.agent == .codex, session.processes.contains(where: { $0.viaServer == true }) else { return nil }
        return terminalCount == 1 && !session.suffixOnly ? .soleTerminal : .folderMatch
    }

    func scope(of session: Session) -> String? {
        var notes: [String] = []
        if session.hasDockerClient { notes.append(Session.dockerNote) }
        if session.hasGroupMatch { notes.append("Estimate · Detached work matched by process group.") }
        if let ownership = ownership(of: session) { notes.append(ownership) }
        return notes.isEmpty ? nil : notes.joined(separator: "\n")
    }

    func shortScope(of session: Session) -> String? {
        guard session.hasDockerClient || session.hasGroupMatch else { return nil }
        var lines: [String] = []
        if session.agent.isGroupedServer {
            lines.append("All sessions on this \(session.agent.fallback) server combined.")
        }
        var estimates: [String] = []
        if let estimate = estimate(for: session) {
            estimates.append(estimate == .soleTerminal ? "sole terminal" : "working folder")
        }
        if session.hasGroupMatch { estimates.append("process group") }
        if !estimates.isEmpty { lines.append("Estimate · " + estimates.joined(separator: " and ")) }
        if session.hasDockerClient { lines.append("Docker VM and containers excluded.") }
        return lines.joined(separator: "\n")
    }

    private func ownership(of session: Session) -> String? {
        if session.agent.isGroupedServer, let count = session.desktopThreads {
            let markers = count == 1 ? "1 thread marker" : "\(count) thread markers"
            let workers = session.processes.filter { $0.pid != session.id.pid && $0.serverHelper != true }
            let detail: String
            if session.readings.partialRAM { detail = "Worker list incomplete." }
            else if workers.isEmpty { detail = "No command workers visible." }
            else if workers.count == 1 { detail = "Worker · \(workers[0].name)" }
            else { detail = "\(workers.count) worker processes visible." }
            return "All sessions on this \(session.agent.fallback) server combined.\n\(markers) may stay open while idle.\n\(detail)"
        }
        return estimate(for: session)?.explanation
    }

    func hiddenAbove(_ metric: Metric) -> Bool {
        hidden.contains { $0.readings.aboveWarning(metric, capacity: capacity) }
    }

    func next(_ current: ProcessID, by delta: Int) -> ProcessID? {
        guard let index = sessions.firstIndex(where: { $0.id == current }) else { return nil }
        return sessions[(index + delta + sessions.count) % sessions.count].id
    }
}
