import Foundation

// Exercise the real sampler on just this test program and its short-lived
// child. Only session identification is simulated. All clocks, footprints,
// child transfers and CPU counters come from macOS.
private final class TestTree: ProcessSource {
    let mac = MacProcesses()
    let pid = getpid()
    var parentUsage: Usage?
    var launcherPID: Int32?
    var launcherUsage: Usage?
    var workerReads: [Int32: (time: UInt64, usage: Usage)] = [:]
    func rows() -> [ProcessRow]? {
        mac.rows()?.map { identify($0) }
    }
    func directChildren(of pid: Int32) -> [ProcessRow]? { mac.directChildren(of: pid) }
    private func identify(_ row: ProcessRow) -> ProcessRow {
        guard row.id.pid == pid else { return row }
        return ProcessRow(id: row.id, parent: 0, uid: getuid(), terminal: true, zombie: false, name: "benchmark")
    }
    var missingProbes = 0
    var missingTicks: UInt64 = 0
    func row(_ id: Int32) -> ProcessRow? {
        let start = mach_absolute_time()
        if let row = mac.row(id) { return identify(row) }
        missingTicks += mach_absolute_time() - start
        missingProbes += 1
        return nil
    }
    func executable(_ id: Int32) -> String? { id == pid ? "/opt/homebrew/bin/claude" : nil }
    func collected(_ pid: Int32, startTicks: UInt64) -> Bool {
        mac.collected(pid, startTicks: startTicks)
    }
    func usage(_ id: Int32) -> Usage? {
        let value = mac.usage(id)
        if id == pid { parentUsage = value }
        if id == launcherPID { launcherUsage = value }
        if launcherPID != nil, id != pid, id != launcherPID, let value {
            workerReads[id] = (mach_absolute_time(), value)
        }
        return value
    }
    func directory(_ id: Int32) -> String? { nil }
    func claudeSession(_ id: ProcessID) -> ClaudeSession? { nil }
    func codexServer() -> ProcessID? { nil }
    func desktopThreadCount(_ id: ProcessID) -> Int? { nil }
}

@main
struct WorkerTiming {
    static func burn(_ seconds: Double) {
        let stop = clock() + clock_t(seconds * Double(CLOCKS_PER_SEC))
        while clock() < stop {}
    }

    static func child(_ argument: String) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        process.arguments = [argument]
        try process.run()
        return process
    }

    private struct MissedWindow: Error { let detail: String }

    static func launchOrder(detach: Bool, delayed: Bool = false) throws -> Bool {
        for attempt in 1...3 {
            do { return try trial(detach: detach, delayed: delayed) }
            catch let error as MissedWindow {
                print("INCONCLUSIVE attempt \(attempt)/3, detached=\(detach) delayed=\(delayed) · \(error.detail)")
            }
        }
        return false
    }

    private static func trial(detach: Bool, delayed: Bool) throws -> Bool {
        let source = TestTree()
        var sampler = Sampler(source: source, monitor: -1)
        let tick = MachClock.secondsPerTick
        let start = mach_absolute_time()
        var last = start
        func poll() -> Readings {
            sampler.poll(clock: { last = mach_absolute_time(); return last }).total
        }
        func wait(_ target: Double) {
            let remaining = target - Double(mach_absolute_time() - start) * tick
            if remaining > 0 { Thread.sleep(forTimeInterval: remaining) }
        }
        func ownTime(_ usage: Usage) -> Double {
            Double(usage.user + usage.system) * tick
        }
        _ = poll()
        let launcher = try child((detach ? "--release" : "--join") + (delayed ? "-delayed" : ""))
        defer { if launcher.isRunning { launcher.waitUntilExit() } }
        source.launcherPID = launcher.processIdentifier
        func elapsed() -> Double { Double(mach_absolute_time() - start) * tick }
        wait(0.4)
        _ = poll()
        guard let leaf = source.directChildren(of: launcher.processIdentifier)?.first,
              leaf.uid == getuid(), source.mac.row(leaf.id.pid) == leaf else {
            throw MissedWindow(detail: "launcher \(launcher.processIdentifier) had no stable child at \(elapsed()) s")
        }
        let pid = leaf.id.pid
        guard let initial = source.workerReads[pid]?.usage, let initialLauncher = source.launcherUsage,
              let initialRoot = source.parentUsage, sampler.needsWorkerSamples else {
            print("FAIL no sampler baseline for worker \(leaf.id) at \(elapsed()) s")
            return false
        }
        let intervalStart = last
        var observed: [Double] = []
        func independent() throws -> Double {
            guard let row = source.mac.row(pid), row.id == leaf.id, row.uid == leaf.uid,
                  row.parent == (detach ? 1 : launcher.processIdentifier),
                  let usage = source.mac.usage(pid), usage.startTicks == initial.startTicks,
                  source.mac.row(pid) == row else {
                throw MissedWindow(detail: "worker \(leaf.id) exited or changed parent at \(elapsed()) s")
            }
            return ownTime(usage) - ownTime(initial)
        }
        for t in [0.65, 0.9, 1.15] {
            wait(t)
            if !delayed && !observed.isEmpty { sampler.observeWorkers(); continue }
            let low = try independent()
            let previous = source.workerReads[pid]?.time
            sampler.observeWorkers()
            let high = try independent()
            guard let read = source.workerReads[pid], read.time != previous,
                  read.usage.startTicks == initial.startTicks else {
                print("FAIL worker \(leaf.id) alive without a fresh checkpoint at \(elapsed()) s")
                return false
            }
            let actual = ownTime(read.usage) - ownTime(initial)
            print(String(format: "Worker %d start %llu alive at %.6f s, bounds [%.6f, %.6f] ms, sampled %.6f ms.",
                         pid, leaf.id.start, Double(read.time - start) * tick, low * 1000, high * 1000, actual * 1000))
            guard actual >= low && actual <= high else {
                print("FAIL worker counter outside independent bounds")
                return false
            }
            observed.append(actual)
        }
        launcher.waitUntilExit()
        wait(1.4)
        let alive = source.mac.row(pid)?.id == leaf.id
        let settled = poll()
        print("Worker \(leaf.id) alive at final poll=\(alive), elapsed=\(elapsed()) s, rate=\(settled.cpuPercent as Any), issues=\(settled.issues)")
        guard !alive else { throw MissedWindow(detail: "worker still present at collection check") }
        guard let before = source.parentUsage, let finalLauncher = source.launcherUsage else { return false }
        let begin = last
        // In the joined case both processes vanish before the final
        // poll. We know who waited from the fixture. The sampler sees
        // only the outer receipt, which could also include another job.
        // Check the whole receipt independently, including previously
        // paid CPU, and require the ambiguity marker on this poll only.
        let duration = Double(begin - intervalStart) * tick
        if !detach {
            guard let end = before.ticks, let root = initialRoot.ticks,
                  let helper = initialLauncher.ticks, let leaf = initial.ticks,
                  let rate = settled.cpuPercent else { return false }
            let expected = (Double(end) - Double(root) - Double(helper) - Double(leaf)) * tick
            let billed = rate / 100 * duration
            guard abs(billed - expected) < 0.000001, settled.unplacedCPUSeconds == 0,
                  settled.partialCPU, settled.issues.contains(.shortfall),
                  settled.issues.isSubset(of: [.shortfall, .timing]) else {
                print("FAIL joined receipt expected \(expected), measured \(billed), issues \(settled.issues)")
                return false
            }
            print("PASS joined receipt matches kernel counters with ambiguous collection marked partial")
        } else if settled.partialCPU {
            print("FAIL verified detachment was marked incomplete")
            return false
        }
        var workerOK = true
        if delayed {
            let confirmed = ((settled.cpuPercent ?? 0) - settled.uncertainCPU) / 100 * duration
            let rootCPU = ownTime(before) - ownTime(initialRoot)
            let launcherCPU = ownTime(finalLauncher) - ownTime(initialLauncher)
            let workerCPU = confirmed - rootCPU - launcherCPU
            workerOK = abs(workerCPU - observed[2]) < 0.000001
            // A mismatch always fails, even in a short window. An agreeing
            // sample is conclusive only once the full timing check passes.
            if workerOK && observed[2] - observed[0] <= 0.18 {
                throw MissedWindow(detail: "delayed burn did not span the required 180 ms between checkpoints")
            }
            print(String(format: "%@ delayed burn, launcher %@. Sampled deltas %.3f, %.3f, %.3f ms, attributed %.3f ms (tree %.2f%%).",
                         workerOK ? "PASS" : "FAIL", detach ? "exits first" : "waits",
                         1000 * observed[0], 1000 * observed[1], 1000 * observed[2],
                         1000 * workerCPU, settled.cpuPercent ?? -1))
            if !workerOK { return false }
        }
        let job = try child("--short")
        job.waitUntilExit()
        for t in [1.65, 1.9, 2.15] { wait(t); sampler.observeWorkers() }
        wait(2.4)
        let reading = poll()
        let after = source.parentUsage!
        let elapsed = Double(last - begin) * tick
        let own = Double(after.user - before.user + after.system - before.system) * tick
        let credit = Double(after.childUser - before.childUser + after.childSystem - before.childSystem) * tick
        let uncertain = reading.uncertainCPU / 100 * elapsed
        let direct = (reading.cpuPercent ?? 0) / 100 * elapsed - uncertain
        let idleStart = last
        wait(3.4)
        let idle = poll()
        let idleOwn = ownTime(source.parentUsage!) - ownTime(after)
        let idleMeasured = (idle.cpuPercent ?? -1) / 100 * Double(last - idleStart) * tick
        let ok = launcher.terminationStatus == 0 && job.terminationStatus == 0 && credit > 0 &&
                 abs(credit - uncertain) < 0.000001 && abs(own - direct) < 0.000001 &&
                 abs(idleMeasured - idleOwn) < 0.000001 &&
                 !reading.partialCPU && !idle.partialCPU && idle.uncertainCPU == 0
        print(String(format: "%@ launcher %@. Next child %.3f ms, attributed %.3f ms, direct %.3f ms, waiting %@.",
                     ok ? "PASS" : "FAIL", detach ? "exits first" : "waits", credit * 1000, uncertain * 1000,
                     direct * 1000, reading.issues.contains(.waiting) ? "yes" : "no"))
        return ok && workerOK
    }

    // The C benchmark removes its own fixture. Never run make from a
    // pre-existing build directory, even when it happens to contain files.
    static func buildCost() throws {
        let files = FileManager.default
        let fixture = files.temporaryDirectory.appendingPathComponent("AgentCorner-timing-\(UUID().uuidString)")
        let command = "/usr/bin/make -s -B -j8 all"
        var created = false
        defer { if created { try? files.removeItem(at: fixture) } }
        do {
            try files.createDirectory(at: fixture, withIntermediateDirectories: false,
                                      attributes: [.posixPermissions: 0o700])
            created = true
            var makefile = "all:"
            for index in 0..<192 {
                let name = "worker\(index)"
                makefile += " \(name).o"
                try "int \(name)(int x) { return x * \(index + 1); }\n"
                    .write(to: fixture.appendingPathComponent(name + ".c"), atomically: false, encoding: .utf8)
            }
            makefile += "\n%.o: %.c\n\t/usr/bin/clang -c $< -o $@\n"
            try makefile.write(to: fixture.appendingPathComponent("Makefile"), atomically: false, encoding: .utf8)
        } catch {
            print("FAIL preparing \(command) in \(fixture.path): \(error)")
            throw error
        }
        let source = TestTree()
        var sampler = Sampler(source: source, monitor: -1)
        _ = sampler.poll()
        burn(0.025)
        _ = sampler.poll()
        let build = Process()
        build.executableURL = URL(fileURLWithPath: "/usr/bin/make")
        build.arguments = ["-s", "-B", "-j8", "all"]
        build.currentDirectoryURL = fixture
        do { try build.run() } catch {
            print("FAIL starting \(command) in \(fixture.path): \(error)")
            throw error
        }
        var count = 0, probes = 0
        var ticks: UInt64 = 0
        var cost: clock_t = 0
        while build.isRunning {
            for _ in 0..<3 where build.isRunning {
                Thread.sleep(forTimeInterval: 0.25)
                guard sampler.needsWorkerSamples else { continue }
                let start = clock(), missing = source.missingProbes, time = source.missingTicks
                sampler.observeWorkers()
                cost += clock() - start
                count += 1
                probes += source.missingProbes - missing
                ticks += source.missingTicks - time
            }
            Thread.sleep(forTimeInterval: 0.25)
            _ = sampler.poll()
        }
        build.waitUntilExit()
        guard build.terminationStatus == 0 && count > 0 else {
            print("FAIL \(command) in \(fixture.path), status \(build.terminationStatus), \(count) checks")
            throw CocoaError(.validationMultipleErrors)
        }
        print(String(format: "make -j8, %d extra checks, %.3f ms CPU total, %d missing PID lookups in %.3f ms elapsed.",
                     count, 1000 * Double(cost) / Double(CLOCKS_PER_SEC), probes, Double(ticks) * MachClock.secondsPerTick * 1000))
    }

    static func main() throws {
        switch CommandLine.arguments.last {
        case "--leaf": burn(0.25); usleep(550000); return
        case "--leaf-delayed": usleep(720000); burn(0.20); usleep(270000); return
        case "--short": burn(0.04); return
        case "--worker": burn(0.62); return
        case "--join", "--release", "--join-delayed", "--release-delayed":
            let option = CommandLine.arguments.last!
            let worker = try child(option.hasSuffix("-delayed") ? "--leaf-delayed" : "--leaf")
            if option.hasPrefix("--release") { usleep(520000); _exit(0) }
            worker.waitUntilExit()
            exit(worker.terminationStatus)
        default: break
        }
        let source = TestTree()
        var sampler = Sampler(source: source, monitor: -1)
        let tick = MachClock.secondsPerTick
        var last: UInt64 = 0
        func poll() -> Snapshot {
            sampler.poll(clock: {
                last = mach_absolute_time()
                return last
            })
        }
        _ = poll()
        burn(0.025)
        _ = poll()
        precondition(sampler.needsWorkerSamples)
        let before = source.parentUsage!, start = last
        let child = try child("--worker")
        func wait(_ target: Double) {
            let remaining = target - Double(mach_absolute_time() - start) * tick
            if remaining > 0 { Thread.sleep(forTimeInterval: remaining) }
        }
        var overhead = 0.0
        for target in [0.25, 0.5, 0.75] {
            wait(target)
            let begin = clock()
            sampler.observeWorkers()
            overhead += Double(clock() - begin) / Double(CLOCKS_PER_SEC)
        }
        child.waitUntilExit()
        precondition(child.terminationStatus == 0)
        wait(1)
        let sample = poll().total
        let after = source.parentUsage!
        let elapsed = Double(last - start) * tick
        let own = Double(after.user - before.user + after.system - before.system) * tick
        let credit = Double(after.childUser - before.childUser + after.childSystem - before.childSystem) * tick
        let measured = (sample.cpuPercent ?? 0) / 100 * elapsed - own
        let uncertain = sample.uncertainCPU / 100 * elapsed
        let diagnostics = String(format: "elapsed=%.6fs expected=%.9fs measured=%.9fs uncertain=%.9fs checkpointCPU=%.2fms",
                                 elapsed, credit, measured, uncertain, overhead * 1000)
            + " partial=\(sample.partialCPU) issues=\(sample.issues)"
        var failures = [String]()
        if !(credit > 0) { failures.append("no child credit") }
        if sample.partialCPU { failures.append("partial reading") }
        if !(uncertain < credit) { failures.append("checkpoints did not reduce uncertainty") }
        if !(abs(measured - credit) < 0.00001) { failures.append("absolute error at least 10 microseconds") }
        if !failures.isEmpty {
            let status = elapsed > 3 && sample.partialCPU ? "INCONCLUSIVE missed sampling window" : "FAIL worker validation"
            // Preserve the failure on redirected runs without relying on
            // buffered stdout surviving a top-level Swift exception.
            let message = "\(status) · \(failures.joined(separator: ", "))\n\(diagnostics)\n"
            FileHandle.standardError.write(Data(message.utf8))
            exit(1)
        }
        print("Worker \(diagnostics)")
        precondition(poll().total.uncertainCPU == 0)
        print("PASS observed more of a short worker with unchanged cumulative CPU and no second credit")
        let joined = try launchOrder(detach: false)
        let detached = try launchOrder(detach: true)
        let delayedJoined = try launchOrder(detach: false, delayed: true)
        let delayedDetached = try launchOrder(detach: true, delayed: true)
        if CommandLine.arguments.last == "--build-cost" { try buildCost() }
        if !joined || !detached || !delayedJoined || !delayedDetached { exit(1) }
    }
}
