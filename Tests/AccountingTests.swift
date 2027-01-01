import Foundation

func fakeRow(_ pid: Int32, _ parent: Int32, uid: UInt32 = 501, tty: Bool = true,
                 start: UInt64 = 0, zombie: Bool = false, name: String = "worker") -> ProcessRow {
    ProcessRow(id: ProcessID(pid: pid, start: start), parent: parent, uid: uid,
               terminal: tty, zombie: zombie, name: name)
}

func fakeUsage(_ user: UInt64, child: UInt64 = 0, ram: UInt64 = 1024, start: UInt64 = 0) -> Usage {
    Usage(user: user, system: 0, childUser: child, childSystem: 0, footprint: ram, startTicks: start)
}

private extension TreeSample {
    func evaluate(previous: Counters?, cpus: Int, reset: Bool) -> (Readings, [ProcessLine], Counters?, Double) {
        let measurement = measure(previous: previous, cpus: cpus, reset: reset)
        return measurement.resolve(PollCPU([measurement.interval].compactMap { $0 }, cpus: cpus))
    }
}

final class FakeProcesses: ProcessSource {
    var onRead: ((Int32) -> Void)?
    var processes = [fakeRow(2, 1), fakeRow(3, 2)]
    var counters = [2: fakeUsage(200), 3: fakeUsage(80)]
    var calls = [Int32]()
    var failChecks = 0
    var recheck: ((ProcessRow) -> ProcessRow?)?
    var goneFromList = Set<Int32>()
    // A transient counter error need not mean macOS has reaped the job.
    var uncollected = Set<Int32>()
    func collected(_ pid: Int32, startTicks: UInt64) -> Bool {
        !uncollected.contains(pid) && usage(pid)?.startTicks != startTicks
    }
    func gone(_ pid: Int32) -> Bool {
        goneFromList.contains(pid) || (row(pid) == nil && usage(pid) == nil)
    }
    var failed = false
    var omitted: Int32?
    var omittedBranch = Set<Int32>()
    var omitOnce: Int32?
    var scans = 0
    var supportsChildLists = false
    var childLists = 0
    var lookups = 0
    func directChildren(of pid: Int32) -> [ProcessRow]? {
        guard supportsChildLists else { return nil }
        childLists += 1
        return processes.filter { $0.parent == pid }
    }
    func rows() -> [ProcessRow]? {
        scans += 1
        defer { omitOnce = nil }
        return failed ? nil : processes.filter {
            $0.id.pid != omitted && $0.id.pid != omitOnce && !omittedBranch.contains($0.id.pid)
        }
    }
    func row(_ pid: Int32) -> ProcessRow? {
        lookups += 1
        if failChecks > 0 {
            failChecks -= 1
            return nil
        }
        guard let row = processes.first(where: { $0.id.pid == pid }) else { return nil }
        if let recheck { return recheck(row) }
        return row
    }
    func usage(_ pid: Int32) -> Usage? {
        calls.append(pid)
        onRead?(pid)
        return counters[Int(pid)]
    }
    var paths: [Int32: String] = [2: "/opt/homebrew/bin/claude"]
    var readPath: ((Int32, String?) -> String?)?
    func executable(_ pid: Int32) -> String? {
        if let readPath { return readPath(pid, paths[pid]) }
        return paths[pid]
    }
    var registrations = [ProcessID: ClaudeSession]()
    func claudeSession(_ id: ProcessID) -> ClaudeSession? { registrations[id] }
    var server: ProcessID?
    func codexServer() -> ProcessID? { server }
    var desktopThreads: [ProcessID: Int] = [:]
    var readThreadCount: ((ProcessID) -> Int?)?
    var failedMarkers = 0
    var markerReads = 0
    func desktopThreadCount(_ id: ProcessID) -> Int? {
        markerReads += 1
        if failedMarkers > 0 { failedMarkers -= 1; return nil }
        if let readThreadCount { return readThreadCount(id) }
        return desktopThreads[id]
    }
    var directories: [Int32: String] = [2: "/project/docs", 3: "/project/docs", 6: "/project/docs"]
    var onDirectory: ((Int32) -> Void)?
    func directory(_ pid: Int32) -> String? { onDirectory?(pid); return directories[pid] }
}

func testDiscovery() {
    let paths = Executables(home: "/Users/test")
    check(paths.identify("/Users/test/.local/share/claude/versions/2.1.0") == .claude, "native Claude")
    check(paths.identify("/Users/test/.codex/packages/standalone/releases/1/bin/codex") == .codex, "native Codex")
    for invalid in ["/tmp/claude", "/Applications/Test.app/Contents/MacOS/codex", "/usr/bin/node", "codex"] {
        check(paths.identify(invalid) == nil, "reject unverified path")
    }
    let rows = [fakeRow(4, 3), fakeRow(3, 2, tty: false), fakeRow(2, 1), fakeRow(5, 1), fakeRow(6, 1, uid: 502),
                fakeRow(7, 1, tty: false), fakeRow(8, 2), fakeRow(9, 8), fakeRow(10, 1)]
    let trees = Discovery.trees(rows, uid: 501, monitor: 8, paths: paths) { $0 == 10 ? nil : "/usr/local/bin/codex" }
    check(trees.map { $0.root.id.pid } == [2, 5], "distinct outermost roots")
    check(trees[0].members.map { $0.id.pid } == [2, 3, 4], "parent order, nested CLI once")
    let attached = [fakeRow(2, 1, start: 30), fakeRow(3, 2, start: 31),
                    fakeRow(4, 3, start: 10), fakeRow(5, 4, start: 12)]
    let debug = Discovery.trees(attached, uid: 501, monitor: 99, paths: paths) {
        $0 == 2 ? "/usr/local/bin/codex" : nil
    }
    check(debug.first?.members.map(\.id.pid) == [2, 3], "older app attached to debugger stays outside the session")
    print("PASS UID, terminal, monitor, native paths, wrappers and nested CLIs")
}

private func testStalledPoll() {
    let fake = FakeProcesses()
    fake.processes = [fakeRow(2, 1)]
    let second = UInt64((1 / MachClock.secondsPerTick).rounded())
    var sampler = Sampler(source: fake, uid: 501, monitor: 99)
    func sample(_ time: Double, cpu: Double) -> Session {
        let tick = UInt64((time * Double(second)).rounded())
        fake.counters[2] = fakeUsage(UInt64((cpu * Double(second)).rounded()))
        return sampler.poll(clock: { tick }).sessions[0]
    }
    for t in 1...16 { _ = sample(Double(t), cpu: 0) }
    check(sample(17, cpu: 0).state == .quiet, "quiet before stall")
    let after = sample(21.338, cpu: 0.8)
    check(after.state == .neutral && after.readings.cpuPercent == nil &&
          after.readings.issues.contains(.reset), "a stall resets activity and does not spread the missed burst")
    let fresh = sample(22.338, cpu: 1)
    check(abs((fresh.readings.cpuPercent ?? 0) - 20) < 0.001 && fresh.state != .recentlyQuiet,
          "only new work is credited after a stall")
    print("PASS 4.338 s gap, missing CPU, neutral activity and independent next burst")
}

func testAccounting() {
    testStalledPoll()
    let fake = FakeProcesses()
    var sampler = Sampler(source: fake, uid: 501, monitor: 99)
    let capacity = Capacity(physicalMemoryBytes: 32 << 30, activeLogicalCPUs: 12)
    var tick: UInt64 = 0
    func poll(wake: Bool = false) -> Readings {
        tick += 100
        return sampler.poll(capacity: capacity, woke: wake, clock: { tick }).sessions[0].readings
    }
    let initial = poll()
    check(initial.ramBytes == 2048 && initial.cpuPercent == nil && fake.calls == [2, 3], "baseline and order")
    fake.processes[1] = fakeRow(3, 2, zombie: true)
    let zombie = poll()
    check(zombie.ramBytes == 1024 && zombie.cpuPercent == 0, "zombie CPU only")
    fake.processes.removeLast()
    fake.counters[2] = fakeUsage(200, child: 80)
    check(poll().cpuPercent == 0, "reaping transfers exactly once")
    fake.counters[2] = fakeUsage(200, child: 120)
    let quick = poll()
    check(quick.cpuPercent == 40 && quick.approximate, "short-lived worker")
    fake.counters[2] = fakeUsage(220, child: 120)
    check(poll().cpuPercent == 20 && poll().cpuPercent == 0, "busy then idle")
    check(poll(wake: true).cpuPercent == nil, "wake")
    fake.counters[2] = fakeUsage(1)
    check(poll().cpuPercent == nil, "counter drop")
    fake.counters[2] = fakeUsage(2000)
    check(poll().cpuPercent == nil && poll().cpuPercent == 0, "impossible jump resets")
    fake.counters[2] = fakeUsage(.max, child: 1)
    check(poll().issues.contains(.overflow), "overflow")
    fake.counters[2] = fakeUsage(200)
    fake.processes.append(fakeRow(3, 2))
    fake.failChecks = 1
    let scans = fake.scans
    check(poll().ramBytes == 2048 && fake.scans == scans + 2, "retry once")
    fake.failChecks = 4
    check(poll().issues.contains(.changed), "failed recheck")
    fake.counters.removeValue(forKey: 3)
    let partial = poll()
    check(partial.partialRAM && partial.ramBytes == 1024 && partial.cpuPercent == nil, "partial metrics")
    let sum = Readings.sum([partial, Readings(ramBytes: 1024, cpuPercent: 0.6)])
    check(sum.ramBytes == 2048 && sum.cpuPercent == 0.6 && sum.partialCPU && sum.partialRAM, "partial total")
    check(Format.reading(sum, metric: .cpu) == "0.6%*", "uncertainty visible")
    fake.counters[3] = fakeUsage(80)
    _ = poll()
    fake.processes[1] = fakeRow(3, 1)
    let detached = poll()
    check(detached.issues.contains(.detached) && detached.cpuPercent == 0 && detached.ramBytes == 2048, "lost coverage")
    fake.processes[1] = fakeRow(3, 2)
    _ = poll()
    fake.processes[1] = fakeRow(3, 2, start: 12)
    check(poll().cpuPercent == nil, "child PID reuse")
    fake.failed = true
    check(poll().issues.contains(.scan), "failed discovery")
    let frozen = Counters(time: 1, usage: [:])!
    var later = frozen
    check(later.interval(since: frozen, cpus: 1) == nil, "nonpositive elapsed")
    print("PASS cumulative CPU, RAM, reaping, partial scans, retries, gaps, wake and resets")
}

private func testCPUCapacityBoundaries() {
    enum Load { case direct, mixed, interrupted, server }
    let capacity = Capacity(physicalMemoryBytes: 16 << 30, activeLogicalCPUs: 8)
    let elapsed: UInt64 = 24_000_000
    func sample(_ load: Load, count: Int, offset: Int, service: UInt64 = 0) -> Snapshot {
        let fake = FakeProcesses()
        fake.processes = []
        fake.paths = [:]
        let parent: Int32
        switch load {
        case .direct, .mixed:
            parent = 1
        case .interrupted:
            parent = 2
            fake.processes = [fakeRow(2, 1), fakeRow(5, 2)]
            fake.paths[2] = "/opt/homebrew/bin/claude"
        case .server:
            parent = 4
            fake.processes = [fakeRow(2, 1), fakeRow(4, 1, tty: false, name: "codex")]
            fake.paths[2] = "/opt/homebrew/bin/codex"
            fake.paths[4] = FileManager.default.homeDirectoryForCurrentUser.path +
                "/.codex/packages/app-server-daemon/releases/0.180.0-aarch64-apple-darwin/bin/codex"
            fake.server = fake.processes[1].id
        }
        for i in 0..<count {
            let pid = Int32(i + 10)
            fake.processes.append(fakeRow(pid, parent, tty: parent == 1))
            if parent == 1 { fake.paths[pid] = "/opt/homebrew/bin/claude" }
        }
        fake.counters = Dictionary(uniqueKeysWithValues: fake.processes.map { (Int($0.id.pid), fakeUsage(0)) })
        var sampler = Sampler(source: fake, uid: 501, monitor: 99)
        _ = sampler.poll(capacity: capacity, clock: { elapsed })
        let target = Int(elapsed) * (load == .server ? 4 : 8)
        var left = target + offset
        for i in 0..<count {
            let share = target / count - (load == .mixed ? i + 1 : 0)
            let ticks = i == count - 1 ? left : share
            let child = load == .mixed ? ticks / 4 : 0
            fake.counters[i + 10] = fakeUsage(UInt64(ticks - child), child: UInt64(child))
            left -= ticks
        }
        if load == .interrupted { fake.counters[5] = nil }
        if load == .server { fake.counters[4] = fakeUsage(service) }
        return sampler.poll(capacity: capacity, clock: { 2 * elapsed })
    }
    for delta in -1...1 {
        let direct = sample(.direct, count: 6, offset: delta)
        check((direct.total.cpuPercent == nil) == (delta > 0), "strict full-capacity reset")
        let partial = sample(.interrupted, count: 6, offset: delta)
        check(partial.total.partialCPU && partial.total.issues.contains(.directOnly) == (delta <= 0),
              "strict full-capacity direct subtotal during churn")
        let mixed = sample(.mixed, count: 5, offset: delta)
        check(mixed.total.approximate == (delta <= 0) && (mixed.total.unplacedCPUSeconds > 0) == (delta > 0),
              "exclude uncertain CPU only over capacity")
        var server = sample(.server, count: 6, offset: delta)
        let pet = server.sessions[0]
        check(PetSummary(pet, in: server, metric: .cpu, single: true).above == (delta > 0), "strict visible half")
        server.setHidden(true, for: pet.id)
        check(server.hiddenAbove(.cpu) == (delta > 0), "strict hidden half")
    }
    for service in UInt64(0)...1 {
        let footer = sample(.server, count: 9, offset: 0, service: service).serverNote!
        check(footer.readings.cpuPercent != nil && (footer.readings.cpuPercent == 0) == (service == 0), "zero overhead and one real CPU tick")
    }
    print("PASS CPU exact capacity, uncertain and partial rates, strict half, server subtraction and one-tick controls")
}

private func testSeparateCollectors() {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    let path = home + "/.codex/packages/app-server-daemon/releases/0.180.0-aarch64-apple-darwin/bin/codex"
    let tick = UInt64((1 / MachClock.secondsPerTick).rounded())
    let client = fakeRow(2, 1, start: 1)
    let server = fakeRow(4, 2, tty: false, start: 2, name: "codex")
    let worker = fakeRow(5, 4, tty: false, start: 3)
    let capacity = Capacity(physicalMemoryBytes: 16 << 30, activeLogicalCPUs: 8)
    for late in [false, true] {
        for detach in [false, true] {
            let f = FakeProcesses()
            f.paths = [2: "/usr/local/bin/codex", 4: path]
            f.server = late ? nil : server.id
            f.processes = [client, server, worker]
            f.counters = [2: fakeUsage(0), 4: fakeUsage(tick/4), 5: fakeUsage(3*tick/4)]
            var s = Sampler(source: f, uid: 501, monitor: 99)
            func read(_ t: UInt64) -> Readings {
                s.poll(capacity: capacity, clock: { tick * t }).total
            }
            _ = read(1)
            f.server = server.id
            f.counters[5] = fakeUsage(3*tick/2)
            let moved = read(2)
            check(moved.cpuPercent == 75 && !moved.partialCPU, "transfer baseline with the live branch")
            s.observeWorkers()
            f.counters[2] = fakeUsage(0, child: 3*tick/4)
            if detach { f.processes[1] = fakeRow(4, 1, tty: false, start: 2, name: "codex") }
            let fresh = read(3)
            check(fresh.uncertainCPU == 75 && !fresh.partialCPU, "an unrelated job is never spent on a live child")
            f.processes = [client]
            f.server = nil
            f.counters[5] = nil
            check(read(4).cpuPercent == 0, "collection can be delayed")
            f.processes.append(fakeRow(4, 1, tty: false, start: 12))
            f.counters[4] = fakeUsage(0, start: tick * 4)
            // A live collector receives the original measured branch plus a
            // fresh 1/8 second. Reparenting leaves only the new sibling.
            f.counters[2] = fakeUsage(0, child: (detach ? 7 : 21) * tick / 8)
            let collected = read(5)
            check(collected.cpuPercent == 12.5 && !collected.partialCPU,
                  "subtract nested work exactly once, preserve fresh tail across PID reuse")
        }
    }
    for fault in ["read", "row", "row and identity", "directory", "registration", "exit"] {
        let f = FakeProcesses()
        let b = fakeRow(3, 1, start: 1)
        f.paths = [2: "/usr/local/bin/codex", 3: "/usr/local/bin/codex", 4: path]
        f.server = server.id
        f.processes = [client, b, server, worker, fakeRow(6, 4, tty: false, start: 4)]
        f.directories = [2: "/project/a", 3: "/project/b", 5: "/project/a", 6: "/project/b"]
        f.counters = [2: fakeUsage(0, ram: 64), 3: fakeUsage(0), 4: fakeUsage(0), 6: fakeUsage(0)]
        var s = Sampler(source: f, uid: 501, monitor: 99)
        for t in 0...51 {
            let busy = UInt64(min(6, max(0, t - 15)) + (t == 51 ? 1 : 0))
            f.counters[5] = fakeUsage(busy * tick / 10, ram: 300)
            if t == 51 {
                switch fault {
                case "row": f.omitted = 5
                case "row and identity":
                    f.omitted = 5
                    f.recheck = { $0.id.pid == 5 ? nil : $0 }
                case "read": f.counters[5] = nil
                case "directory": f.directories[5] = nil
                case "registration": f.server = nil
                default:
                    f.processes.removeAll { $0.id == worker.id }
                    f.counters[5] = nil
                    f.counters[4] = fakeUsage(0, child: 6*tick/10)
                }
            }
            let result = s.poll(capacity: capacity, clock: { UInt64(t) * tick })
            if t == 51 {
                let a = result.sessions[0], missing = fault != "exit"
                check(a.readings.ramBytes == 64 && a.readings.partialRAM == missing &&
                      a.readings.partialCPU == missing && a.enteredRecentlyQuiet == !missing,
                      "outage protects the right client without caching RAM, confirmed exit permits a cue")
                check(result.sessions[1].readings.partialCPU == (fault == "registration") &&
                      !result.sessions[1].readings.issues.contains(.missingWorker),
                      "unaffected worker retains its verified reading")
            }
        }
    }
    for replace in [false, true] {
        let f = FakeProcesses()
        var head = fakeRow(4, 3, start: 4), sibling = fakeRow(5, 3, start: 5)
        var orphan = fakeRow(6, 1, tty: false, start: 8)
        head.group = 4
        sibling.group = 4
        orphan.group = 4
        f.processes = [client, fakeRow(3, 2, start: 2), head, sibling]
        f.counters = Dictionary(uniqueKeysWithValues: (2...6).map { ($0, fakeUsage(0)) })
        var s = Sampler(source: f, uid: 501, monitor: 99)
        _ = s.poll(clock: { tick })
        f.processes.removeLast()
        f.omitted = 4
        _ = s.poll(clock: { 2*tick })
        f.omitted = nil
        if replace { f.processes[2] = fakeRow(4, 3, start: 7); f.processes[2].group = 4 }
        f.processes.append(orphan)
        let item = s.poll(clock: { 3*tick }).sessions[0]
        check(item.hasGroupMatch == replace, "only a new leader identity retires a live dispute")
    }
    print("PASS L57–L60 separate collectors, late recognition, owner-specific gaps and disputed leaders")
}

private func testLaunchRetest() {
    let tick = UInt64((1 / MachClock.secondsPerTick).rounded())
    let client = fakeRow(2, 1, start: 1)
    let peer = fakeRow(3, 1, start: 2)
    let daemon = fakeRow(4, 2, tty: false, start: 3, name: "codex")
    let worker = fakeRow(5, 4, tty: false, start: 4)
    let capacity = Capacity(physicalMemoryBytes: 16 << 30, activeLogicalCPUs: 8)
    func source() -> FakeProcesses {
        let f = FakeProcesses()
        f.paths = [2: "/usr/local/bin/codex", 3: "/usr/local/bin/codex",
                   4: FileManager.default.homeDirectoryForCurrentUser.path +
                       "/.codex/packages/app-server-daemon/releases/0.180.0-aarch64-apple-darwin/bin/codex"]
        f.processes = [client, daemon, worker]
        f.server = daemon.id
        f.counters = [2: fakeUsage(0), 3: fakeUsage(0), 4: fakeUsage(0), 5: fakeUsage(0)]
        return f
    }
    for subfolder in [true, false] {
        let f = source()
        f.directories = [2: "/project", 3: "/project", 5: subfolder ? "/project/src" : "/project"]
        var sampler = Sampler(source: f, uid: 501, monitor: 99)
        func read(_ t: Int) -> Snapshot {
            f.counters[5] = fakeUsage(UInt64(t) * tick / 10)
            return sampler.poll(capacity: capacity, clock: { UInt64(t) * tick })
        }
        for t in 0...55 {
            if t == 23 {
                f.processes.append(peer)
                if subfolder { f.directories[3] = nil }
            }
            let s = read(t)
            guard t >= 23 else { continue }
            let a = s.sessions.first { $0.id == client.id }!
            let b = s.sessions.first { $0.id == peer.id }!
            let baseline = t == 23
            check(a.readings.partialCPU && a.readings.partialRAM && a.state != .recentlyQuiet &&
                  a.readings.issues.contains(.unmatched) && b.readings.partialCPU == baseline,
                  "L67 only the previous client loses evidence of quiet")
            check(s.sharedFootnote?.readings.cpuPercent == 10 && s.total.cpuPercent == 10 &&
                  s.total.ramBytes == 4096 && !s.total.partialRAM && s.total.partialCPU == baseline,
                  "an ambiguous but measured worker remains complete in the panel total")
        }
        f.processes.append(fakeRow(6, 2, start: 6))
        let broken = read(56)
        check(broken.total.partialRAM && broken.total.partialCPU, "real gaps survive an ambiguous worker")
        f.processes.removeLast()
        f.directories[3] = "/elsewhere"
        f.directories[5] = "/elsewhere"
        let reassigned = read(57)
        check(reassigned.sessions[1].processes.contains { $0.pid == 5 } &&
              !reassigned.sessions[0].readings.issues.contains(.unmatched), "reassignment releases the old pet")
        f.directories[5] = "/elsewhere-other"
        check(!read(58).sessions[1].readings.partialCPU, "do not retain a prefix-only folder match")
    }
    for onWorker in [false, true] {
        let f = source()
        f.processes.append(fakeRow(6, 4, start: 6))
        f.counters[6] = fakeUsage(0)
        let pid = onWorker ? 5 : 4
        f.counters[pid] = fakeUsage(tick)
        var sampler = Sampler(source: f, uid: 501, monitor: 99)
        func read(_ t: UInt64) -> Readings { sampler.poll(capacity: capacity, clock: { t * tick }).total }
        _ = read(1)
        f.counters[6] = nil
        for t in 2...3 {
            f.counters[pid] = fakeUsage(tick + UInt64(t - 1) * tick / 4)
            let r = read(UInt64(t))
            check(r.partialCPU && r.cpuPercent == 25, "partial direct delta reported once")
        }
        f.processes = [client]
        f.server = nil
        f.counters = [2: fakeUsage(0, child: 7 * tick / 4)]
        check(read(4).cpuPercent == 25, "L68 only the new tail and independent job remain")
        check(read(5).cpuPercent == 0, "no residual debt")
    }
    do {
        let f = source()
        f.processes.append(fakeRow(6, 4, start: 6))
        f.counters[6] = fakeUsage(0)
        var sampler = Sampler(source: f, uid: 501, monitor: 99)
        func read(_ t: UInt64) -> Readings { sampler.poll(capacity: capacity, clock: { t * tick }).total }
        _ = read(1)
        f.counters[6] = nil
        f.counters[5] = fakeUsage(tick / 4)
        check(read(2).cpuPercent == 25, "first partial interval precedes detachment")
        f.processes[2] = fakeRow(5, 1, tty: false, start: 4)
        f.counters[5] = fakeUsage(tick / 2)
        check(read(3).cpuPercent == 25, "a detached worker can still do verified work")
        f.processes = [client]
        f.counters = [2: fakeUsage(0, child: tick / 8)]
        f.server = nil
        check(read(4).cpuPercent == 12.5, "a detached worker cannot consume the launcher's new credit")
    }
    for checkpoint in [false, true] {
        let f = source()
        f.server = nil
        var sampler = Sampler(source: f, uid: 501, monitor: 99)
        func read(_ t: UInt64) -> Readings { sampler.poll(capacity: capacity, clock: { t * tick }).total }
        _ = read(1)
        f.counters[5] = fakeUsage(tick / 2)
        check(read(2).cpuPercent == 50, "worker originally billed under launcher")
        if checkpoint {
            f.counters[5] = fakeUsage(5 * tick / 8)
            sampler.observeWorkers()
        }
        f.server = daemon.id
        f.counters[4] = fakeUsage(0, child: 3 * tick / 4)
        f.processes[2] = fakeRow(5, 4, tty: false, start: 7)
        f.counters[5] = fakeUsage(tick / 8, start: 2 * tick)
        let split = read(3)
        check(split.cpuPercent == 37.5 && split.uncertainCPU == (checkpoint ? 12.5 : 25) &&
              !split.partialCPU, "L69 split keeps checkpoint, fresh tail and reused PID independent")
        check(read(4).cpuPercent == 0, "no repeated transfer after recognition")
    }
    print("PASS L67–L69 ambiguous attribution, multi-poll incomplete collection and simultaneous handoff")
}

private func testServiceTransitions() {
    let tick = UInt64((1 / MachClock.secondsPerTick).rounded())
    let capacity = Capacity(physicalMemoryBytes: 16 << 30, activeLogicalCPUs: 8)
    let terminal = fakeRow(2, 1, start: 1)
    let peer = fakeRow(3, 1, start: 2)
    let service = fakeRow(4, 2, tty: false, start: 3, name: "codex")
    let worker = fakeRow(5, 4, tty: false, start: 5)
    let replacement = fakeRow(6, 2, tty: false, start: 6, name: "codex")
    let binary = FileManager.default.homeDirectoryForCurrentUser.path +
        "/.codex/packages/app-server-daemon/releases/0.180.0-aarch64-apple-darwin/bin/codex"
    func fixture() -> FakeProcesses {
        let f = FakeProcesses()
        f.paths = [2: "/usr/local/bin/codex", 3: "/usr/local/bin/codex", 4: binary, 6: binary]
        f.directories = [2: "/p", 3: "/p", 5: "/p"]
        f.processes = [terminal, service, worker]
        f.counters = [2: fakeUsage(0), 3: fakeUsage(0), 4: fakeUsage(0), 5: fakeUsage(tick / 4)]
        return f
    }
    for paired in [true, false] {
        let f = fixture()
        if paired { f.processes.append(peer) }
        f.server = service.id
        var sampler = Sampler(source: f, uid: 501, monitor: 99)
        func read(_ t: UInt64) -> Snapshot { sampler.poll(capacity: capacity, clock: { t * tick }) }
        _ = read(1)
        f.counters[5] = fakeUsage(tick / 2)
        check(read(2).total.cpuPercent == 25, "pre-switch worker delta")
        f.processes.append(replacement)
        f.counters[6] = fakeUsage(0, start: 2 * tick)
        f.server = replacement.id
        _ = read(3)
        f.counters[5] = fakeUsage(3 * tick / 4)
        let after = read(4)
        let all = after.sessions.flatMap(\.processes) + (after.sharedCodex?.processes ?? [])
        check(after.total.cpuPercent == 25 && after.leftBehind.count == 0 &&
              all.filter { $0.pid == 5 }.count == 1 && after.serverNote?.readings.ramBytes == 2048 &&
              (after.sharedFootnote != nil) == paired, "L72 overlapping services count once and preserve folder rules")
        f.processes.removeAll { $0.id == service.id || $0.id == worker.id }
        f.counters[4] = nil
        f.counters[5] = nil
        f.counters[2] = fakeUsage(0, child: 7 * tick / 8)
        check(read(5).total.cpuPercent == 12.5, "L72 preserve the tail after the old service exits")
    }
    for gap in ["service", "launcher", "both", "at split"] {
        let f = fixture()
        f.processes.append(peer)
        var sampler = Sampler(source: f, uid: 501, monitor: 99)
        func read(_ t: UInt64) -> Double? { sampler.poll(capacity: capacity, clock: { t * tick }).total.cpuPercent }
        _ = read(1)
        f.counters[5] = fakeUsage(tick / 2)
        check(read(2) == 25, "worker measured before registration")
        if gap == "launcher" || gap == "both" { f.paths[2] = nil }
        _ = read(3)
        f.paths[2] = gap == "at split" ? nil : "/usr/local/bin/codex"
        f.server = service.id
        if gap == "service" || gap == "both" { f.counters[4] = nil }
        _ = read(4)
        f.paths[2] = "/usr/local/bin/codex"
        f.processes = [terminal, peer]
        f.server = nil
        f.counters[4] = fakeUsage(0, child: tick / 2)
        f.counters[5] = nil
        _ = read(5)
        f.counters[2] = fakeUsage(0, child: tick / 8)
        check(read(6) == 12.5, "L74 a surviving baseline cannot absorb an independent job")
        f.counters[4] = nil
        f.counters[2] = fakeUsage(0, child: 11 * tick / 16)
        check(read(7) == 6.25 && read(8) == 0, "L73 subtract the verified lifetime once after a gap")
    }
    for (survives, paired) in [(true, true), (true, false), (false, true), (false, false)] {
        let f = fixture()
        f.server = service.id
        f.processes[2] = fakeRow(5, 7, tty: false, start: 5)
        if paired { f.processes.append(peer) }
        f.processes.append(fakeRow(7, 4, tty: false, start: 4))
        f.counters[7] = fakeUsage(tick / 8)
        var sampler = Sampler(source: f, uid: 501, monitor: 99)
        _ = sampler.poll(capacity: capacity, clock: { tick })
        f.server = nil
        f.processes = paired ? [terminal, peer] : [terminal]
        if survives { f.processes.append(fakeRow(5, 1, tty: false, start: 5)) }
        f.counters[4] = nil
        f.counters[7] = nil
        if !survives { f.counters[5] = nil }
        f.counters[2] = fakeUsage(0, child: (survives ? 5 : 7) * tick / 8)
        let result = sampler.poll(capacity: capacity, clock: { 2 * tick })
        // Only a sole terminal loses a previously assigned worker here.
        // The two same-folder clients shared it before the service exited.
        check(result.total.cpuPercent == 50 && result.leftBehind.count == (survives ? 1 : 0) &&
              result.total.partialCPU == (survives && !paired),
              "L75 deduct the collected wrapper and only the workers it could collect")
    }
    print("PASS L72–L75 overlapping services, registration gaps, surviving worker and orderly collection")
    let f = fixture()
    f.server = service.id
    var sampler = Sampler(source: f, uid: 501, monitor: 99)
    for t in 1...48 {
        f.processes = [terminal, service, worker]
        f.counters = [2: fakeUsage(0), 4: fakeUsage(UInt64(t - 1) * tick / 20,
            child: UInt64(max(0, t - 2)) * tick / 50)]
        if t == 1 || t > 46 { f.counters[5] = fakeUsage(0) }
        if t > 1 {
            for pid in (100 + t * 4)..<(104 + t * 4) {
                f.processes.append(fakeRow(Int32(pid), 4, tty: false, start: UInt64(pid)))
                f.counters[pid] = fakeUsage(tick / 200, start: UInt64(t) * tick - tick / 2)
            }
        }
        f.lookups = 0
        let sample = sampler.poll(capacity: capacity, clock: { UInt64(t) * tick })
        for _ in 0..<3 where sampler.needsWorkerSamples { sampler.observeWorkers() }
        check(f.lookups < 100, "L77 collected unpaid leaves do not accumulate during a prolonged interruption")
        if t == 48 {
            check(abs((sample.total.cpuPercent ?? -1) - 7) < 0.01, "L77 recovery pays current work once")
        }
    }
    print("PASS L77 short workers during an unreadable sibling and recovery")

    // Inner service has a lower PID and the same start as the outer one.
    // The entire nested branch may be collected before the next poll.
    for survives in [true, false] {
        let f = fixture()
        let outer = fakeRow(6, 2, tty: false, start: 3, name: "codex")
        let inner = fakeRow(4, 6, tty: false, start: 3, name: "codex")
        f.processes = [inner, terminal, worker, outer]
        f.counters[6] = fakeUsage(tick / 8)
        f.counters[4] = fakeUsage(tick / 16)
        var sm = Sampler(source: f, uid: 501, monitor: 99)
        f.server = outer.id
        _ = sm.poll(capacity: capacity, clock: { tick })
        f.server = inner.id
        _ = sm.poll(capacity: capacity, clock: { 2 * tick })
        f.server = nil
        f.processes = [terminal]
        f.counters = [2: fakeUsage(0, child: (survives ? 5 : 9) * tick / 16)]
        if survives {
            f.processes.append(fakeRow(5, 1, tty: false, start: 5))
            f.counters[5] = fakeUsage(tick / 4)
        }
        let end = sm.poll(capacity: capacity, clock: { 3 * tick })
        check(end.total.cpuPercent == 12.5, "L81 retain nested credits except surviving descendants")
    }
    print("PASS L81 nested service waits, equal starts and a surviving grandchild")

    for count in [2, 12] {
        let f = fixture()
        f.processes = [terminal]
        let children = (0..<count).map { fakeRow(Int32(20 + $0), 2, tty: false, start: 3, name: "codex") }
        for child in children {
            f.processes.append(child)
            f.paths[child.id.pid] = binary
            f.counters[Int(child.id.pid)] = fakeUsage(tick / 32)
        }
        var sm = Sampler(source: f, uid: 501, monitor: 99)
        func read(_ t: Int) -> Double? { sm.poll(capacity: capacity, clock: { UInt64(t) * tick }).total.cpuPercent }
        for (i, child) in children.enumerated() {
            f.server = child.id
            _ = read(i + 1)
        }
        f.processes = [terminal]
        f.server = nil
        _ = read(count + 1)
        var reads = 0
        f.onRead = { [unowned f] pid in
            guard pid == 2 else { return }
            reads += 1
            guard reads <= count else { return }
            f.counters[Int(children[reads - 1].id.pid)] = nil
            f.counters[2] = fakeUsage(0, child: UInt64(reads) * 3 * tick / 64)
        }
        check(read(count + 2) == Double(count) * 100 / 64 && reads == count + 1,
              "L82 each reread requires one new collection and only the tails are new")
        f.onRead = nil
        f.counters[2] = fakeUsage(0, child: (UInt64(count) * 3 + 8) * tick / 64)
        check(read(count + 3) == 12.5 && read(count + 4) == 0, "L82 keep independent work after the waits")
    }
    for change in ["lost", "reused", "reparented", "unreadable"] {
        let f = fixture()
        f.server = service.id
        var sm = Sampler(source: f, uid: 501, monitor: 99)
        _ = sm.poll(capacity: capacity, clock: { tick })
        f.processes = [terminal]
        f.server = nil
        f.counters[5] = nil
        var reads = 0
        f.onRead = { [unowned f] pid in
            guard pid == 2 else { return }
            reads += 1
            if reads == 1 {
                f.counters[4] = nil
                f.counters[2] = fakeUsage(0, child: 3 * tick / 8)
            } else if reads == 2 {
                switch change {
                case "lost": f.processes = []
                case "reused":
                    f.processes = [fakeRow(2, 1, start: 90)]
                    f.counters[2] = fakeUsage(3 * tick, start: tick)
                case "reparented": f.processes = [fakeRow(2, 88, start: 1)]
                default: f.counters[2] = nil
                }
            }
        }
        let result = sm.poll(capacity: capacity, clock: { 2 * tick })
        check(reads >= 2 && reads <= 3, "L82 a failed verification can trigger at most one fresh scan")
        if change == "reparented" {
            check(result.total.cpuPercent == 12.5, "L82 revalidate the collector after a parent change")
        } else {
            check(result.sessions.isEmpty || (result.total.partialCPU && result.total.cpuPercent == nil),
                  "L82 a missing or replaced collector cannot supply a rate")
        }
    }
    print("PASS L82 successive collections, lost or changed collectors and the next job")

    let interrupted = fixture()
    interrupted.server = service.id
    var monitor = Sampler(source: interrupted, uid: 501, monitor: 99)
    var charged = 0.0
    for time in 1...52 {
        interrupted.processes = [terminal, service, worker]
        let collected = min(48, max(0, time - 3))
        interrupted.counters = [2: fakeUsage(0), 4: fakeUsage(UInt64(time - 1) * tick / 64,
            child: UInt64(collected) * tick / 64)]
        if time == 1 { interrupted.counters[5] = fakeUsage(0) }
        for born in [time - 1, time] where (2...49).contains(born) {
            let pid = 100 + born
            interrupted.processes.append(fakeRow(Int32(pid), 4, tty: false, start: UInt64(pid)))
            interrupted.counters[pid] = fakeUsage(time == born ? 0 : tick / 64, start: UInt64(born) * tick - tick / 2)
        }
        interrupted.lookups = 0
        let s = monitor.poll(capacity: capacity, clock: { UInt64(time) * tick })
        charged += (s.total.cpuPercent ?? 0) / 100
        for _ in 0..<3 where monitor.needsWorkerSamples { monitor.observeWorkers() }
        check(interrupted.lookups < 64, "L84 paid leaves should no longer require individual checks")
    }
    interrupted.processes = [terminal]
    interrupted.server = nil
    interrupted.counters = [2: fakeUsage(0, child: 101 * tick / 64)]
    let exit = monitor.poll(capacity: capacity, clock: { 53 * tick })
    check(charged == 99.0 / 64 && exit.total.cpuPercent == 3.125, "L84 all 48 paid leaves preserved through service exit")
    print("PASS L84 bounded checks and exact credit for paid workers during a partial run")

    for event in ["escaped", "collected", "reused"] {
        let f = fixture()
        f.server = service.id
        f.processes += [fakeRow(7, 5, tty: false, start: 7), fakeRow(8, 4, tty: false, start: 8)]
        f.counters[7] = fakeUsage(tick / 8)
        f.counters[8] = fakeUsage(tick / 16)
        var sm = Sampler(source: f, uid: 501, monitor: 99)
        func read(_ t: UInt64) -> Double? { sm.poll(capacity: capacity, clock: { t * tick }).total.cpuPercent }
        _ = read(1)
        _ = read(2)
        f.server = nil
        f.processes = [terminal]
        let returned = tick / 16 + (event == "escaped" ? 0 : 3 * tick / 8)
        f.counters = [2: fakeUsage(0), 4: fakeUsage(0, child: returned)]
        if event != "collected" {
            f.processes.append(fakeRow(5, 1, tty: false, start: event == "escaped" ? 5 : 500))
            f.counters[5] = fakeUsage(tick / 4, child: tick / 8)
        }
        _ = read(3)
        f.processes = [terminal]
        f.counters[5] = nil
        _ = read(4)
        f.counters = [2: fakeUsage(0, child: returned + tick / 2)]
        check(read(5) == 50, "L87 keep a real sibling payment and remove only a verified escaped branch")
        f.counters[2] = fakeUsage(0, child: returned + 5 * tick / 8)
        check(read(6) == 12.5, "L87 the next job is independent")
    }
    print("PASS L87 escaped subtree, sibling, true wait, PID reuse and next job")

    for missing in [0, 2, 3, 4] {
        let f = fixture()
        f.paths[4] = "/usr/local/bin/node"
        var sm = Sampler(source: f, uid: 501, monitor: 99)
        let two = Capacity(physicalMemoryBytes: 16 << 30, activeLogicalCPUs: 2)
        var total = 0.0
        for t in 1...9 {
            f.processes = [terminal]
            let waited = t < 8 ? 0 : (t == 8 ? 5 * tick / 4 : 11 * tick / 8)
            f.counters = [2: fakeUsage(0, child: waited)]
            if t < 7 {
                f.processes += [service, worker]
                if t < 7 - missing { f.counters[5] = fakeUsage(0) }
                f.counters[4] = fakeUsage(tick / 16, child: t == 6 ? tick / 4 : 0)
                if t == 4 || t == 5 {
                    f.processes.append(fakeRow(7, 4, tty: false, start: 7))
                    f.counters[7] = fakeUsage(t == 5 ? tick / 4 : 0, start: 7 * tick / 2)
                }
            } else if t == 7 { f.counters[4] = fakeUsage(tick / 16, child: tick / 4) }
            let reading = sm.poll(capacity: two, clock: { UInt64(t) * tick }).total
            total += reading.cpuPercent ?? 0
            if t == 8 {
                check(reading.cpuPercent == 93.75 && !reading.partialCPU, "L93 no repeated CPU or false warning")
            }
            if t == 9 { check(reading.cpuPercent == 12.5, "L93 following wait stays independent") }
        }
        check(total == 131.25, "L93 worker paid exactly once across interruption")
    }
    print("PASS L93 measured leaf, disappearing wrapper and delayed wait after zero to four missing reads")

    for simultaneous in [false, true] {
        let f = fixture()
        f.server = service.id
        var sm = Sampler(source: f, uid: 501, monitor: 99)
        var paid = 0.0
        for t in 1...52 {
            let completed = UInt64(min(48, max(0, t - 3))) * tick / 64
            f.processes = [terminal, service, worker]
            f.counters = [2: fakeUsage(0), 4: fakeUsage(UInt64(t - 1) * tick / 64,
                                                       child: simultaneous ? completed : 0)]
            if t == 1 { f.counters[5] = fakeUsage(0) }
            if !simultaneous && t >= 2 {
                f.processes.append(fakeRow(10, 4, tty: false, start: 10))
                f.counters[10] = fakeUsage(0, child: completed, start: tick + tick / 4)
            }
            for born in [t - 1, t] where (2...49).contains(born) {
                let shell = simultaneous ? 100 + born : 10
                let leaf = 200 + born
                let start = UInt64(born) * tick - tick / 2
                if simultaneous {
                    f.processes.append(fakeRow(Int32(shell), 4, tty: false, start: UInt64(shell)))
                    f.counters[shell] = fakeUsage(0, start: start)
                }
                f.processes.append(fakeRow(Int32(leaf), Int32(shell), tty: false, start: UInt64(leaf)))
                f.counters[leaf] = fakeUsage(t == born ? 0 : tick / 64, start: start)
            }
            f.lookups = 0
            let s = sm.poll(capacity: capacity, clock: { UInt64(t) * tick })
            paid += (s.total.cpuPercent ?? 0) / 100
            for _ in 0..<3 where sm.needsWorkerSamples { sm.observeWorkers() }
            check(f.lookups < 96, "L90 retired shell branches do not accumulate checks")
        }
        f.processes = [terminal]
        f.server = nil
        f.counters = [2: fakeUsage(0, child: 101 * tick / 64)]
        let tail = sm.poll(capacity: capacity, clock: { 53 * tick }).total
        check(paid == 99.0 / 64 && tail.cpuPercent == 3.125, "L90 preserve paid work before a service wait")
    }
    print("PASS L90 bounded shell churn with surviving and simultaneously exiting parents")
}

func testCPUSpikes() {
    testServiceTransitions()
    testLaunchRetest()
    testSeparateCollectors()
    testCPUCapacityBoundaries()
    let root = fakeRow(2, 1)
    let worker = fakeRow(3, 2)
    let tree = RootTree(root: root, agent: .claude, members: [root])
    for reaped in [false, true] {
        var baseline = Counters(time: 1000, usage: [root.id: fakeUsage(0)])
        var activity = ActivityTracker()
        for i in 1...3 {
            let extra: UInt64 = i == 1 ? 0 : 870
            let usage = fakeUsage(UInt64(i * 15) + (reaped ? 0 : extra), child: reaped ? extra : 0)
            let sample = TreeSample(tree: tree, time: UInt64(i + 1) * 1000, usage: [root.id: usage], issues: [])
            let (reading, _, next, confirmed) = sample.evaluate(previous: baseline, cpus: 1, reset: false)
            baseline = next
            check(reading.cpuPercent == (i == 2 ? 88.5 : 1.5), "one-interval CPU spike")
            check(reading.approximate == (reaped && i == 2), "mark only uncertain credit")
            check(confirmed == (!reaped && i == 2 ? 88.5 : 1.5), "confirmed live CPU")
            activity.observe(cpu: reading.cpuPercent, confirmed: confirmed, at: Double(i))
            check(activity.state == .neutral, "one burst does not cause a hop")
        }
    }

    let before = Counters(time: 1000, usage: [root.id: fakeUsage(0)])
    func sample(_ time: UInt64, started: UInt64) -> TreeSample {
        TreeSample(tree: RootTree(root: root, agent: .claude, members: [root, worker]),
                   time: time, usage: [root.id: fakeUsage(time == 2000 ? 15 : 30),
                                       worker.id: fakeUsage(870, start: started)], issues: [])
    }
    let (gap, lines, next, _) = sample(2000, started: 100).evaluate(previous: before, cpus: 1, reset: false)
    check(gap.cpuPercent == nil && gap.issues.contains(.reset) && gap.ramBytes == 2048,
          "older, previously unseen worker resets CPU only")
    check(lines.allSatisfy { $0.cpuPercent == nil }, "no lifetime CPU in inspector")
    let recovered = sample(3000, started: 100).evaluate(previous: next, cpus: 1, reset: false)
    check(recovered.0.cpuPercent == 1.5, "fresh baseline after missing worker")
    let fresh = sample(2000, started: 1010).evaluate(previous: before, cpus: 1, reset: false)
    check(fresh.0.cpuPercent == 88.5 && fresh.3 == 88.5, "new workers count immediately")
    print("PASS direct and reaped CPU spikes, missed workers and recovery")
}

func testRetentionAndCredit(art: Artwork) {
    let fake = FakeProcesses()
    var sampler = Sampler(source: fake, uid: 501, monitor: 99)
    let root = ProcessID(pid: 2, start: 0)
    var tick: UInt64 = 0
    func poll() -> Snapshot {
        tick += 100
        return sampler.poll(inspecting: root, clock: { tick })
    }
    _ = poll()
    fake.processes[1] = fakeRow(3, 1, tty: false)
    fake.counters[3] = fakeUsage(95)
    let attached = poll()
    let worker = attached.sessions[0].processes.first { $0.pid == 3 }
    check(worker?.detached == true && worker?.folder == "docs" && worker?.cpuPercent == 15, "detached worker detail")
    check(attached.sessions[0].top(.cpu).first?.pid == 3, "CPU ranking")
    check(attached.total.ramBytes == 2048 && !attached.total.partialRAM, "detached attribution once")
    let child = fakeRow(4, 3, start: 210)
    let grandchild = fakeRow(5, 4, start: 220)
    fake.processes += [grandchild, child, fakeRow(6, 3, uid: 502), fakeRow(7, 4, start: 150)]
    fake.counters[4] = fakeUsage(60, ram: 150 << 20, start: 210)
    fake.counters[5] = fakeUsage(70, ram: 150 << 20, start: 220)
    sampler.observeWorkers()
    check(fake.calls.contains(4) && fake.calls.contains(5), "checkpoint follows newly detached descendants")
    let grown = poll()
    check(grown.total.ramBytes == (300 << 20) + 2048 && grown.total.cpuPercent == 130 &&
          grown.sessions[0].processes.filter { $0.detached == true }.map(\.pid) == [3,4,5],
          "new generations of a detached server, excluding older and different-user processes")
    fake.processes.removeFirst()
    check(Set(poll().leftBehind.processes.map(\.pid)) == [3,4,5], "orphaned branch is counted once")
    fake.processes = [fakeRow(3, 1, tty: false)]
    let orphan = poll()
    check(orphan.sessions.isEmpty && !orphan.isEmpty && orphan.leftBehind.count == 1, "left behind without CLI")
    check(orphan.leftBehind.processes.first?.ramBytes == 1024 && orphan.total.ramBytes == nil, "separate total")
    check(orphan.pollSeconds == 1 && orphan.layout(art: art).panelSize.height == 48, "orphan-only panel")
    fake.processes[0] = fakeRow(3, 1, start: 1)
    let empty = poll()
    check(empty.isEmpty && empty.pollSeconds == 5, "PID reuse forgets attribution")
    print("PASS detached retention, left-behind memory, active ranking and polling")
}

func testInstallations() {
    let paths = Executables(home: "/Users/test")
    let vendor = "/usr/local/lib/node_modules/@openai/codex/vendor/aarch64-apple-darwin/codex/"
    check(paths.identify(vendor + "codex-aarch64-apple-darwin") == .codex, "Rust executable")
    check(paths.identify(vendor + "codex") == .codex, "npm native executable")
    check(paths.identify("/Users/test/.local/share/claude/versions/2.x.y") == nil, "false version")
    let rows = [fakeRow(2, 1, tty: false), fakeRow(3, 1), fakeRow(4, 3), fakeRow(5, 4, tty: false)]
    let trees = Discovery.trees(rows, uid: 501, monitor: 99, paths: paths) { pid in
        if pid == 3 { return "/opt/homebrew/bin/node" }
        if pid == 4 { return vendor + "codex" }
        return "/Users/test/.local/share/claude/versions/2.1.331"
    }
    check(trees.count == 1 && trees[0].root.id.pid == 4, "exclude background root, promote native child")
    check(trees[0].members.count == 2, "known background child counted")
    print("PASS versioned Claude, background workers, npm wrapper and native Rust CLI")
}

func testVSCode() {
    let paths = Executables(home: "/Users/test")
    let binary = "/Users/test/.vscode/extensions/anthropic.claude-code-2.1.358-darwin-arm64/resources/native-binary/claude"
    let host = "/Applications/Visual Studio Code.app/Contents/Frameworks/Code Helper (Plugin).app/Contents/MacOS/Code Helper (Plugin)"
    let rows = [
        fakeRow(2, 1, tty: false), fakeRow(3, 2, tty: false, name: "claude"),
        fakeRow(4, 2, tty: false, name: "claude"), fakeRow(5, 3, tty: false, name: "claude"),
        fakeRow(6, 4), fakeRow(7, 2, uid: 502, tty: false, name: "claude")
    ]
    func discover(_ executable: String, _ editor: String) -> [RootTree] {
        Discovery.trees(rows, uid: 501, monitor: 99, paths: paths) { pid in
            if pid == 2 { return editor }
            return pid == 6 ? "/usr/bin/node" : executable
        }
    }
    let trees = discover(binary, host)
    check(trees.map { $0.root.id.pid } == [3, 4], "two independent VS Code sessions")
    check(trees.flatMap { $0.members.map { $0.id.pid } } == [3, 5, 4, 6], "no editor or duplicate workers")
    check(discover(binary, "/tmp/Code Helper (Plugin)").isEmpty, "reject unrelated hosts")
    check(discover("/opt/homebrew/bin/claude", host).isEmpty, "no general background exception")
    check(discover(binary.replacingOccurrences(of: "anthropic.", with: "another."), host).isEmpty, "wrong extension")
    check(discover(binary.replacingOccurrences(of: "/Users/test", with: "/Users/other"), host).isEmpty, "wrong home")
    print("PASS verified local Claude extension sessions in VS Code")
}

func testVSCodeCodex() {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    let editor = "/Applications/Visual Studio Code.app/Contents/Frameworks/Code Helper (Plugin).app/Contents/MacOS/Code Helper (Plugin)"
    let bin = home + "/.vscode/extensions/openai.chatgpt-26.1218.51550-darwin-arm64/bin/macos-aarch64/"
    let host = fakeRow(2, 1, tty: false, start: 1, name: "Code Helper (Plugin)")
    let root = fakeRow(3, 2, tty: false, start: 2, name: "codex")
    let paths = Executables()
    func identify(_ path: String, _ parent: String, _ row: ProcessRow? = nil) -> Agent? {
        paths.identify(root, parent: row ?? host) { $0 == 3 ? path : parent }
    }
    let intel = bin.replacingOccurrences(of: "darwin-arm64/bin/macos-aarch64", with: "darwin-x64/bin/macos-x86_64")
    check(identify(bin + "codex", editor) == .codexVSCode &&
          identify(intel + "codex", home + editor) == .codexVSCode, "native VS Code Codex paths")
    for bad in ["/tmp/codex", "/opt/homebrew/bin/codex", bin + "codex-code-mode-host",
                bin.replacingOccurrences(of: "openai.", with: "other.") + "codex",
                "/Users/other/.vscode/extensions/openai.chatgpt-26.1218.51550-darwin-arm64/bin/macos-aarch64/codex"] {
        check(identify(bad, editor) == nil, "reject unrelated binaries and extension publishers")
    }
    check(identify(bin + "codex", "/tmp" + editor) == nil &&
          identify(bin + "codex", editor.replacingOccurrences(of: "Plugin", with: "Renderer")) == nil &&
          identify(bin + "codex", editor, fakeRow(2, 1, uid: 502, tty: false)) == nil &&
          identify(bin + "codex", editor, fakeRow(2, 1, tty: false, start: 3)) == nil &&
          paths.identify(bin + "codex") == nil, "require the real same-user extension host")

    let fake = FakeProcesses()
    let helper = fakeRow(4, 3, tty: false, start: 3, name: "codex-code-mode-host")
    let python = fakeRow(5, 3, tty: false, start: 4, name: "Python")
    fake.processes = [host, root, helper]
    fake.paths = [2: editor, 3: bin + "codex", 4: bin + "codex-code-mode-host", 5: "/usr/bin/python3"]
    fake.counters = [2: fakeUsage(0, ram: 359 << 20), 3: fakeUsage(100, ram: 92 << 20),
                     4: fakeUsage(0, ram: 7 << 20), 5: fakeUsage(250, ram: 483 << 20, start: 3100)]
    var sampler = Sampler(source: fake, uid: 501, monitor: 99)
    check(sampler.poll(clock: { 1000 }).isEmpty, "unavailable markers do not imply a session")
    fake.desktopThreads[root.id] = 0
    check(sampler.poll(clock: { 2000 }).isEmpty, "empty VS Code server stays invisible")
    fake.desktopThreads[root.id] = 2
    let idle = sampler.poll(clock: { 3000 })
    check(idle.sessions.map(\.label) == ["VS Code"] && idle.sessions[0].agent == .codexVSCode &&
          idle.total.ramBytes == 99 << 20 && idle.scope(of: idle.sessions[0])?.contains("No command workers") == true,
          "one server, two markers, helpers counted without editor overhead")
    for target in [host.id.pid, root.id.pid] {
        var copy = sampler
        var prior = idle
        prior.setHidden(true, for: root.id)
        var misses = 1
        fake.readPath = { pid, path in
            if pid == target && misses > 0 { misses -= 1; return nil }
            return path
        }
        let recovered = copy.poll(clock: { 3100 }).keepingOrder(of: prior)
        check(recovered.hidden.map(\.id) == [root.id] && recovered.total.ramBytes == idle.total.ramBytes,
              "L142 guarded retry on either hosted executable")
        misses = 100
        check(copy.poll(clock: { 3200 }).sessions.isEmpty, "L142 no hosted server without current path proof")
        fake.readPath = nil
    }
    fake.processes.append(python)
    let work = sampler.poll(inspecting: root.id, clock: { 4000 })
    let pet = work.sessions[0]
    check(work.total.ramBytes == 582 << 20 && work.total.cpuPercent == 25 && pet.top(.ram).first?.pid == 5 &&
          work.scope(of: pet)?.contains("Worker · Python") == true && pet.tint == idle.sessions[0].tint,
          "live worker CPU and footprint counted once")
    fake.processes.removeLast()
    fake.counters[3] = fakeUsage(100, child: 250, ram: 92 << 20)
    let done = sampler.poll(clock: { 5000 })
    check(done.total.cpuPercent == 0 && done.total.ramBytes == idle.total.ramBytes,
          "memory returns to baseline, reaping does not add CPU")

    // Two commands can have the same executable and the same direct parent.
    // The inspector must preserve both identities and count the server once.
    fake.processes += [fakeRow(8, 3, tty: false, start: 8, name: "Python"),
                       fakeRow(9, 3, tty: false, start: 9, name: "Python")]
    fake.directories[8] = "/private/tmp"
    fake.directories[9] = "/project/docs"
    fake.counters[8] = fakeUsage(0, ram: 293 << 20, start: 5010)
    fake.counters[9] = fakeUsage(0, ram: 388 << 20, start: 5020)
    fake.desktopThreads[root.id] = 3
    let pair = sampler.poll(inspecting: root.id, clock: { 5200 })
    let ranked = pair.sessions[0].top(.ram)
    check(pair.sessions.count == 1 && pair.total.ramBytes == 780 << 20 &&
          ranked.map(\.pid) == [9, 8, 3] && ranked.prefix(2).map(\.folder) == ["docs", "tmp"] &&
          pair.scope(of: pair.sessions[0])?.contains("2 worker processes") == true,
          "same-server workers keep distinct PIDs and folders independent of marker count")
    fake.processes.removeAll { $0.id.pid == 8 }
    let remaining = sampler.poll(clock: { 5400 })
    check(remaining.total.ramBytes == 487 << 20 && remaining.sessions[0].id == root.id &&
          remaining.sessions[0].top(.ram).first?.pid == 9, "only the first allocation leaves")
    fake.processes.removeLast()
    let settled = sampler.poll(clock: { 5600 })
    check(settled.total.ramBytes == idle.total.ramBytes && settled.leftBehind.count == 0,
          "both allocations released without orphaning helpers")

    let second = fakeRow(6, 2, tty: false, start: 6, name: "codex")
    let terminal = fakeRow(7, 1, start: 7, name: "codex")
    fake.processes += [second, terminal]
    fake.paths[6] = bin + "codex"
    fake.paths[7] = "/opt/homebrew/bin/codex"
    fake.counters[6] = fakeUsage(0, ram: 12 << 20)
    fake.counters[7] = fakeUsage(0, ram: 23 << 20)
    fake.desktopThreads[second.id] = 1
    let mixed = sampler.poll(clock: { 6000 })
    check(mixed.sessions.map(\.label).prefix(2) == ["VS Code", "VS Code·2"] &&
          mixed.sessions.last?.agent == .codex && mixed.total.ramBytes == 134 << 20 && mixed.sharedFootnote == nil,
          "independent windows and terminal retain distinct identities")
    fake.desktopThreads[root.id] = 0
    let closed = sampler.poll(clock: { 7000 })
    check(closed.sessions.map(\.id) == [second.id, terminal.id] && closed.leftBehind.count == 0 &&
          closed.total.ramBytes == 35 << 20, "unloading last thread drops only that server and attached helpers")
    print("PASS VS Code Codex host, session evidence, workers, RAM, idle, concurrent servers and terminal isolation")
}

func testChatGPT() {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    let app = "/Applications/ChatGPT.app/Contents/"
    let host = app + "Frameworks/Codex Framework.framework/Versions/159.0.8154.113/Helpers/Codex (Aperitif).app/Contents/MacOS/Codex (Aperitif)"
    let cli = app + "Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"
    let launcher = fakeRow(2, 1, tty: false, start: 1, name: "Codex (Aperitif)")
    let root = fakeRow(3, 2, tty: false, start: 2, name: "codex")
    let child = fakeRow(4, 3, tty: false, start: 3, name: "make")
    let paths = Executables()
    func identify(_ parent: ProcessRow?, _ path: String, _ launch: String) -> Agent? {
        paths.identify(root, parent: parent) { $0 == 3 ? path : launch }
    }
    check(identify(launcher, cli, host) == .codexDesktop && identify(launcher, home + cli, home + host) == .codexDesktop,
          "bundled Codex under matching same-installation helper")
    check(identify(launcher, cli, home + host) == nil && identify(launcher, "/tmp" + cli, host) == nil &&
          identify(launcher, cli, app + "MacOS/ChatGPT") == nil && identify(launcher, cli, "/tmp" + host) == nil &&
          identify(launcher, cli, host.replacingOccurrences(of: "Aperitif", with: "Aperitif Renderer")) == nil &&
          identify(launcher, "/opt/homebrew/bin/codex", host) == nil && paths.identify(cli) == nil,
          "exclude renderer, wrong path, unrelated CLI and direct background service")
    for invalid in [fakeRow(2, 1, uid: 502, tty: false, name: launcher.name),
                    fakeRow(2, 1, tty: false, start: 9, name: launcher.name),
                    fakeRow(2, 1, tty: false, zombie: true, name: launcher.name)] {
        check(identify(invalid, cli, host) == nil, "recycled or invalid helper")
    }
    let fake = FakeProcesses()
    let daemon = fakeRow(8, 1, tty: false, start: 1, name: "codex")
    fake.processes = [launcher, root, child, fakeRow(5, 1, tty: false, name: "codex"), daemon]
    fake.server = daemon.id
    fake.directories[4] = "/project/docs"
    fake.paths = [2: host, 3: cli, 4: "/usr/bin/make", 5: cli, 6: "/opt/homebrew/bin/codex",
                  8: home + "/.codex/packages/app-server-daemon/releases/0.180.0-aarch64-apple-darwin/bin/codex"]
    fake.counters = [2: fakeUsage(0, ram: 500), 3: fakeUsage(100, ram: 110), 4: fakeUsage(200, ram: 25),
                     5: fakeUsage(0, ram: 900), 6: fakeUsage(0, ram: 20), 8: fakeUsage(0, ram: 40)]
    var sampler = Sampler(source: fake, uid: 501, monitor: 99)
    check(sampler.poll(clock: { 1000 }).isEmpty, "no desktop marker means no pet")
    fake.desktopThreads[root.id] = 1
    let only = sampler.poll(clock: { 2000 })
    check(only.sessions.map(\.label) == ["ChatGPT"] && only.sessions[0].agent == .codexDesktop &&
          only.sessions[0].processes.map(\.pid) == [3, 4] && only.total.ramBytes == 135 &&
          only.sharedCodex == nil && only.sharedFootnote == nil, "only the desktop server and its workers")
    fake.desktopThreads[root.id] = 2
    fake.counters[4] = fakeUsage(450, ram: 25)
    fake.processes.append(fakeRow(6, 1, start: 4))
    let both = sampler.poll(inspecting: root.id, clock: { 3000 })
    let pet = both.sessions[0]
    check(pet.id == root.id && pet.label == "ChatGPT" && pet.tint == only.sessions[0].tint &&
          both.scope(of: pet)?.contains("2 thread markers") == true && pet.readings.cpuPercent == 25 &&
          pet.top(.cpu).first?.pid == child.id.pid && pet.top(.cpu).first?.folder == "docs",
          "combined count, stable identity and real child CPU")
    check(both.sessions.map { $0.readings.ramBytes } == [135, 20] && both.total.ramBytes == 195 &&
          both.serverNote?.readings.ramBytes == 40 &&
          both.sharedFootnote == nil, "desktop stays independent of the terminal server in the same folder")
    fake.desktopThreads[root.id] = 5
    let idle = sampler.poll(clock: { 3500 })
    check(idle.sessions[0].label == "ChatGPT" && idle.sessions[0].readings.cpuPercent == 0 &&
          idle.scope(of: idle.sessions[0])?.contains("5 thread markers") == true &&
          idle.scope(of: idle.sessions[0])?.contains("idle") == true && idle.total.ramBytes == 195,
          "idle markers neither multiply server RAM nor claim running commands")
    fake.processes[2] = fakeRow(4, 3, tty: false, start: 3, name: "codex-code-mode-host")
    fake.paths[4] = app + "Resources/codex-cli/bin/codex-code-mode-host"
    fake.processes.append(fakeRow(9, 3, tty: false, start: 4, name: "node_repl"))
    fake.paths[9] = app + "Resources/cua_node/bin/node_repl"
    fake.counters[9] = fakeUsage(0, ram: 8, start: 3510)
    let helpers = sampler.poll(clock: { 3600 })
    check(helpers.scope(of: helpers.sessions[0])?.contains("No command workers") == true &&
          helpers.sessions[0].readings.ramBytes == 143, "bundled infrastructure stays in RAM")
    fake.processes.append(fakeRow(10, 3, tty: false, start: 5, name: "Python"))
    fake.counters[10] = fakeUsage(0, ram: 506 << 20, start: 3650)
    let python = sampler.poll(clock: { 3700 })
    check(python.scope(of: python.sessions[0])?.contains("Worker · Python") == true &&
          python.sessions[0].readings.ramBytes == 143 + (506 << 20) &&
          python.sessions[0].id == pet.id, "new command appears on the same server")
    fake.counters.removeValue(forKey: 10)
    let partial = sampler.poll(clock: { 3800 })
    check(partial.scope(of: partial.sessions[0])?.contains("incomplete") == true, "no idle claim on partial scan")
    fake.processes.removeLast(2)
    fake.processes[2] = child
    fake.paths[4] = "/usr/bin/make"
    fake.desktopThreads[root.id] = 0
    let closed = sampler.poll(clock: { 4000 })
    check(closed.sessions.map(\.agent) == [.codex] && closed.leftBehind.count == 0 && closed.total.ramBytes == 60,
          "last desktop thread unloaded without orphaning attached helpers")
    fake.desktopThreads[root.id] = 1
    let reopened = sampler.poll(clock: { 5000 })
    check(reopened.sessions.last?.readings.cpuPercent == nil, "new desktop activity starts a fresh baseline")
    fake.processes[2] = fakeRow(4, 1, tty: false, start: 3, name: "make")
    fake.desktopThreads[root.id] = 0
    let detached = sampler.poll(clock: { 6000 })
    check(detached.leftBehind.processes.map(\.pid) == [4], "a real detached worker remains visible")
    print("PASS ChatGPT host, thread presence and sharing, idle transitions, terminal isolation and detached work")
}

func testMarkerRecovery() {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    let app = "/Applications/ChatGPT.app/Contents/"
    for agent in [Agent.codexDesktop, .codexVSCode] {
        let fake = FakeProcesses()
        let host = fakeRow(2, 1, tty: false, start: 1, name: agent == .codexVSCode ? "Code Helper (Plugin)" : "Codex (Aperitif)")
        let root = fakeRow(3, 2, tty: false, start: 2, name: "codex")
        let cli = fakeRow(5, 1, start: 4, name: "codex")
        fake.processes = [host, root, fakeRow(4, 3, tty: false, start: 3), cli]
        if agent == .codexVSCode {
            fake.paths[2] = "/Applications/Visual Studio Code.app/Contents/Frameworks/Code Helper (Plugin).app/Contents/MacOS/Code Helper (Plugin)"
            fake.paths[3] = home + "/.vscode/extensions/openai.chatgpt-26.1218.51550-darwin-arm64/bin/macos-aarch64/codex"
        } else {
            fake.paths[2] = app + "Frameworks/Codex Framework.framework/Versions/159.0/Helpers/Codex (Aperitif).app/Contents/MacOS/Codex (Aperitif)"
            fake.paths[3] = app + "Resources/codex-cli/bin/codex"
        }
        testDesktopDockerAndQuiet(agent: agent, host: host, root: root, paths: fake.paths)
        fake.paths[5] = "/opt/homebrew/bin/codex"
        fake.counters = [3: fakeUsage(0, ram: 100), 4: fakeUsage(0, ram: 200), 5: fakeUsage(0, ram: 10)]
        var sampler = Sampler(source: fake, uid: 501, monitor: 99)
        var seconds = 0
        var panel = Snapshot(capacity: .current, sessions: [])
        func poll(_ count: Int?) -> Snapshot {
            seconds += 1
            fake.desktopThreads[root.id] = count
            let time = UInt64((Double(seconds) / MachClock.secondsPerTick).rounded())
            panel = sampler.poll(clock: { time }).keepingOrder(of: panel)
            return panel
        }
        check(poll(nil).sessions.map(\.id) == [cli.id] && fake.markerReads == 2, "no prior marker, no phantom pet")
        fake.failedMarkers = 1
        let hit = poll(1)
        check(hit.total.ramBytes == 310 && fake.markerReads == 4, "one immediate retry succeeds")
        panel.swapPets(root.id, cli.id)
        panel.setHidden(true, for: root.id)
        let gap = poll(nil)
        let pet = gap.sessions[0]
        check(pet.id == root.id && pet.agent == agent && pet.label == agent.fallback &&
              pet.tint == hit.sessions.last?.tint && gap.manuallyHidden.contains(root.id), "marker gap preserves arranged pet")
        check(pet.readings.issues.contains(.markers) && pet.readings.ramBytes == nil &&
              pet.readings.cpuPercent == nil && pet.processes.isEmpty && pet.desktopThreads == nil &&
              gap.total.ramBytes == 10 && gap.total.partialRAM && gap.leftBehind.count == 0, "no stale credit or false orphan")
        let restored = poll(1)
        check(restored.sessions[0].id == root.id && restored.manuallyHidden.contains(root.id) &&
              restored.total.ramBytes == 310 && restored.sessions[0].readings.cpuPercent == nil &&
              poll(1).sessions[0].readings.cpuPercent == 0, "recovery preserves placement and starts a fresh rate")
        fake.omitted = host.id.pid
        fake.counters[4] = fakeUsage(0, ram: 250)
        let missingHost = poll(1)
        check(missingHost.sessions.map(\.id) == [root.id, cli.id] &&
              missingHost.manuallyHidden.contains(root.id) && missingHost.hidden.first?.tint == pet.tint &&
              missingHost.total.ramBytes == 360 && missingHost.leftBehind.count == 0,
              "\(agent) missing host keeps arrangement, current RAM and ownership")
        fake.omitted = nil
        let listed = poll(1)
        check(listed.sessions.map(\.id) == [root.id, cli.id] && listed.manuallyHidden.contains(root.id) &&
              listed.leftBehind.count == 0, "\(agent) stays hidden after host returns")
        fake.counters[4] = fakeUsage(0, ram: 200)
        check(poll(nil).sessions.count == 2 && poll(0).sessions.count == 1, "zero overrides marker grace immediately")
        _ = poll(1)
        fake.omitted = root.id.pid
        let verified = poll(1)
        check(verified.sessions.first(where: { $0.id == root.id })?.readings.issues.contains(.unlisted) == true &&
              verified.leftBehind.count == 0 && verified.total.ramBytes == 10,
              "omitted desktop server retains a verified slot without stale readings")
        fake.omitted = nil
        check(poll(nil).sessions.count == 2, "a marker failure after an omitted root keeps its grace period")
        fake.omitted = root.id.pid
        let unloaded = poll(0)
        check(unloaded.sessions.map(\.id) == [cli.id] && unloaded.leftBehind.count == 0,
              "zero markers unload an omitted server and its attached helper")
        fake.omitted = nil
        check(poll(1).sessions.count == 2 && poll(nil).sessions.count == 2 &&
              poll(nil).sessions.count == 2 && poll(nil).sessions.count == 1, "persistent read failure expires")
        _ = poll(1)
        fake.processes[1] = fakeRow(3, 2, tty: false, start: 55, name: "codex")
        check(poll(nil).sessions.map(\.id) == [cli.id], "a new server cannot inherit a prior marker")

        fake.processes[1] = root
        let hostPath = fake.paths[host.id.pid]!
        for condition in ["wrong path", "other user", "new PID owner", "exited", "unloaded", "missing"] {
            fake.processes[0] = host
            fake.paths[2] = hostPath
            fake.omitted = nil
            check(poll(1).sessions.count == 2, "restore eligible server before \(condition)")
            panel.setHidden(true, for: root.id)
            fake.omitted = host.id.pid
            switch condition {
            case "wrong path": fake.paths[2] = "/tmp/helper"
            case "other user": fake.processes[0] = fakeRow(2, 1, uid: 502, tty: false, start: 1, name: host.name)
            case "new PID owner": fake.processes[0] = fakeRow(2, 1, tty: false, start: 25, name: host.name)
            case "exited": fake.processes[0] = fakeRow(2, 1, tty: false, start: 1, zombie: true, name: host.name)
            case "missing": fake.processes.removeFirst()
            default: break
            }
            let removed = poll(condition == "unloaded" ? 0 : 1)
            check(removed.sessions.map(\.id) == [cli.id] && removed.manuallyHidden.isEmpty,
                  "\(agent) missing host cannot bypass \(condition)")
        }
    }
    print("PASS ChatGPT and VS Code marker retry, short gap, identity, recovery, expiry and unload")
}

private let standaloneRelease = FileManager.default.homeDirectoryForCurrentUser.path +
    "/.codex/packages/standalone/releases/0.180.0-aarch64-apple-darwin/bin/codex"

private let serverReleaseForTest = FileManager.default.homeDirectoryForCurrentUser.path +
    "/.codex/packages/app-server-daemon/releases/0.180.0-aarch64-apple-darwin/bin/codex"

func testStandaloneCodex() {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    let provider = "/Applications/Orca.app/Contents/MacOS/orca-provider-exec"
    let native = standaloneRelease
    let daemon = serverReleaseForTest
    let paths = Executables()
    let host = fakeRow(2, 1, tty: false, start: 10, name: "orca-provider-exec")
    let codex = fakeRow(3, 2, tty: false, start: 11, name: "codex")
    let child = fakeRow(4, 3, tty: false, start: 12, name: "node")
    let helper = fakeRow(5, 3, tty: false, start: 12, name: "orca-provider-exec")
    let nested = fakeRow(6, 5, tty: false, start: 13, name: "codex")
    let other = fakeRow(7, 2, tty: false, start: 14, name: "codex")
    let rows = [host, codex, child, helper, nested, other]
    check(Discovery.trees(rows, uid: 501, monitor: 99, paths: paths) { _ in native }.isEmpty,
          "standalone candidates require explicit admission")
    let trees = Discovery.trees(rows, uid: 501, monitor: 99, paths: paths, admit: { _, _ in true }) { pid in
        switch pid {
        case 2, 5: provider
        case 4: "/usr/bin/node"
        default: native
        }
    }
    check(trees.map(\.agent) == [.codexStandalone, .codexStandalone] && trees.map { $0.root.id.pid } == [3, 7],
          "one pet per independent Orca Codex process")
    check(trees.flatMap { $0.members.map { $0.id.pid } } == [3, 4, 5, 6, 7], "no host or nested duplicates")
    func identify(_ parent: ProcessRow?, _ path: String, _ launch: String) -> Agent? {
        paths.identify(codex, parent: parent) { $0 == 3 ? path : launch }
    }
    check(identify(host, native, home + provider) == .codexStandalone, "per-user installation")
    check(identify(nil, native, provider) == nil &&
          identify(host, native, "/tmp/other-manager") == .codexStandalone &&
          identify(host, "/custom/bin/codex", provider) == nil &&
          identify(host, native.replacingOccurrences(of: "0.180.0", with: "development"), provider) == nil,
          "standalone candidates require a valid parent and release, independent of launcher name")
    check(identify(host, "/tmp/codex", provider) == nil && identify(host, daemon, provider) == nil &&
          identify(host, "/usr/bin/node", provider) == nil, "reject unrelated workers and background server")
    for invalid in [fakeRow(2, 1, uid: 502, name: host.name), fakeRow(2, 1, zombie: true, name: host.name),
                    fakeRow(2, 1, start: 15, name: host.name), fakeRow(9, 1, name: host.name)] {
        check(identify(invalid, native, provider) == nil, "wrong user, zombie or reused provider")
    }

    let fake = FakeProcesses()
    let server = fakeRow(8, 1, tty: false, name: "codex")
    fake.desktopThreads[codex.id] = 1
    fake.processes = [host, codex, child, server, fakeRow(9, 8, tty: false)]
    fake.paths = [2: provider, 3: native, 8: daemon, 10: native, 11: native]
    fake.server = server.id
    fake.counters = [2: fakeUsage(0, ram: 500), 3: fakeUsage(0, ram: 70), 4: fakeUsage(0, ram: 30),
                     8: fakeUsage(0, ram: 150), 9: fakeUsage(0, ram: 40), 10: fakeUsage(0, ram: 20),
                     11: fakeUsage(0, ram: 10)]
    fake.directories = [3: "/projects/docs", 4: "/projects/docs", 9: "/projects/docs",
                        10: "/projects/docs", 11: "/projects/other"]
    var sampler = Sampler(source: fake, uid: 501, monitor: 99)
    let first = sampler.poll(clock: { 1000 })
    check(first.sessions.map(\.agent) == [.codexStandalone] && first.sessions[0].agent.species == .cloud &&
          first.total.ramBytes == 100 && first.sharedCodex == nil, "Orca alone excludes terminal daemon")
    fake.counters[4] = fakeUsage(20, ram: 30)
    fake.processes.append(fakeRow(10, 1, start: 20))
    let mixed = sampler.poll(inspecting: codex.id, clock: { 2000 })
    check(mixed.sessions.map(\.label) == ["docs", "docs·2"] && mixed.sessions[0].readings.cpuPercent == 2 &&
          mixed.sessions[0].processes.map(\.pid) == [3, 4] && mixed.sessions[0].processes[0].folder == "docs",
          "Orca inspector and CPU with a terminal in the same folder")
    check(mixed.serverNote?.readings.ramBytes == 150 && mixed.sessions[1].readings.ramBytes == 60 &&
          mixed.total.ramBytes == 310, "one terminal receives only live workers")
    fake.processes.append(fakeRow(11, 1, start: 21))
    let multiple = sampler.poll(clock: { 3000 })
    check(multiple.sessions.map { $0.readings.ramBytes } == [100, 60, 10] &&
          multiple.sharedCodex?.readings.ramBytes == 150 && multiple.sharedFootnote == nil &&
          multiple.total.ramBytes == 320, "Orca does not compete for terminal workers")
    fake.processes = [host, codex, child]
    fake.server = nil
    for pid: Int32 in 12...21 {
        fake.processes.append(fakeRow(pid, 1, start: 1))
        fake.paths[pid] = native
        fake.counters[Int(pid)] = fakeUsage(0, ram: 20)
    }
    var crowded = Sampler(source: fake, uid: 501, monitor: 99)
    _ = crowded.poll(clock: { 4000 })
    fake.counters[4] = fakeUsage(40, ram: 30)
    let overflow = crowded.poll(clock: { 5000 })
    check(overflow.firstHidden == codex.id && overflow.hiddenHelp(.cpu).contains("docs · Codex (standalone) · 2%") &&
          overflow.hiddenTotal.ramBytes == 100 && overflow.total.ramBytes == 300,
          "hidden Orca name, source and readings")
    fake.processes.removeLast()
    let promoted = crowded.poll(clock: { 6000 }).keepingOrder(of: overflow)
    check(promoted.hiddenCount == 0 && promoted.visible.last?.id == codex.id &&
          promoted.visible.last?.tint != nil && promoted.total.ramBytes == 280, "Orca promotion")
    print("PASS standalone Codex under Orca, independent workers, terminal-only sharing and eleventh pet")
}

func testStandaloneLifecycle() {
    let fake = FakeProcesses()
    let host = fakeRow(2, 1, tty: false, start: 10, name: "other-manager")
    let app = fakeRow(3, 2, tty: false, start: 11, name: "codex")
    let worker = fakeRow(4, 3, tty: false, start: 12, name: "node")
    let terminal = fakeRow(5, 3, start: 13, name: "codex")
    let other = fakeRow(6, 2, tty: false, start: 14, name: "codex")
    fake.paths = [2: "/Applications/Other.app/Contents/MacOS/Host", 3: standaloneRelease,
                  5: standaloneRelease, 6: standaloneRelease]
    fake.counters = [2: fakeUsage(0, ram: 512), 3: fakeUsage(0, ram: 58), 4: fakeUsage(0, ram: 42),
                     5: fakeUsage(0, ram: 20), 6: fakeUsage(0, ram: 10)]
    fake.processes = [host, app, worker]
    let second = UInt64((1 / MachClock.secondsPerTick).rounded())
    var sampler = Sampler(source: fake, uid: 501, monitor: 99)
    var now: UInt64 = 0
    func poll(_ count: Int?) -> Snapshot {
        fake.desktopThreads[app.id] = count
        now += second
        return sampler.poll(clock: { now })
    }
    check(poll(nil).isEmpty && fake.markerReads == 2 && poll(0).isEmpty && fake.markerReads == 3,
          "cold unavailable marker retries once, zero is conclusive")
    fake.failedMarkers = 1
    let open = poll(1)
    check(open.sessions.map(\.id) == [app.id] && open.sessions.first?.name == "docs" &&
          open.total.ramBytes == 100 && fake.markerReads == 5, "one retry admits only the marked process tree")
    for _ in 0..<17 { _ = poll(1) }
    let idle = poll(4)
    check(idle.sessions.count == 1 && idle.sessions.first?.state == .quiet && idle.total.ramBytes == 100,
          "multiple open markers are neither activity nor multiple pets")
    let gap = poll(nil)
    check(gap.sessions.map(\.id) == [app.id] && gap.sessions[0].readings.issues.contains(.markers) &&
          gap.sessions[0].readings.ramBytes == nil && gap.sessions[0].readings.cpuPercent == nil &&
          gap.leftBehind.count == 0, "unavailable marker holds verified identity only")
    check(poll(1).total.ramBytes == 100 && poll(nil).sessions.count == 1 &&
          poll(nil).sessions.count == 1 && poll(nil).isEmpty, "recovery restarts three-second marker grace")
    fake.processes.append(other)
    fake.desktopThreads[other.id] = 2
    let two = poll(1)
    check(two.sessions.map(\.id) == [app.id, other.id] && two.sessions.map(\.label) == ["docs", "docs·2"] &&
          two.total.ramBytes == 110, "two independent marked processes in the same folder")
    check(poll(nil).sessions.count == 2 && poll(0).sessions.map(\.id) == [other.id],
          "closing a thread overrides grace without removing its neighbor")
    fake.processes = [host, app, worker, terminal]
    for count in [0, 1, 0] {
        let prior = poll(count)
        check(prior.sessions.map(\.id) == [terminal.id] && prior.total.ramBytes == 20 && prior.leftBehind.count == 0,
              "a late parent marker cannot take an established terminal")
    }
    sampler = Sampler(source: fake, uid: 501, monitor: 99)
    let outer = poll(1)
    check(outer.sessions.map(\.id) == [app.id] && outer.total.ramBytes == 120,
          "a marked parent discovered first owns its nested terminal once")
    for count in [0, 0, 1] {
        let released = poll(count)
        check(released.sessions.map(\.id) == [terminal.id] && released.total.ramBytes == 20 &&
              released.leftBehind.count == 0, "unloading releases a live nested terminal without an orphan")
    }
    fake.processes = [host, app, worker]
    sampler = Sampler(source: fake, uid: 501, monitor: 99)
    check(poll(1).sessions.map(\.id) == [app.id], "independent launcher with a marker")
    fake.processes = [fakeRow(3, 1, tty: false, start: 11, name: "codex"), worker]
    check(poll(1).total.ramBytes == 100, "verified marked tree survives reparenting")
    now += second * 5
    let awake = sampler.poll(woke: true, clock: { now })
    check(awake.sessions.map(\.id) == [app.id] && awake.total.ramBytes == 100 && awake.leftBehind.count == 0,
          "a fresh marker on wake preserves an already verified reparented root")
    let closed = poll(0)
    check(closed.isEmpty && closed.leftBehind.count == 0, "last lock closes after wake without stranding helpers")
    sampler = Sampler(source: fake, uid: 501, monitor: 99)
    check(poll(1).isEmpty, "no cold launchd admission")
    fake.processes = [host, app, worker]
    _ = poll(1)
    fake.processes = [host, app, fakeRow(4, 1, tty: false, start: 12, name: "node")]
    check(poll(1).total.ramBytes == 100 && poll(0).leftBehind.count == 1,
          "only genuinely detached work survives marker close")
    fake.processes = [fakeRow(2, 1, start: 10, name: "codex"), app, worker]
    fake.paths[2] = "/custom/bin/codex"
    sampler = Sampler(source: fake, uid: 501, monitor: 99)
    fake.processes.append(fakeRow(6, 2, tty: false, start: 15, name: "helper"))
    check(poll(0).sessions.map(\.id) == [host.id], "custom terminal starts before child opens its thread")
    let marked = poll(1)
    check(marked.sessions.map(\.id) == [app.id] && marked.leftBehind.count == 0 && marked.total.ramBytes == 100,
          "marked child takes precedence without stranding its own workers")
    fake.paths[2] = "/Applications/Other.app/Contents/MacOS/Host"
    fake.processes = [host, app]
    sampler = Sampler(source: fake, uid: 501, monitor: 99)
    fake.directories[3] = nil
    check(poll(1).sessions.first?.name == "codex", "standalone without folder uses CLI fallback")
    fake.processes[1] = fakeRow(3, 2, tty: false, start: 31, name: "codex")
    check(poll(1).isEmpty, "PID reuse cannot inherit a marker or its grace")
    let appBundle = "/Applications/ChatGPT.app/Contents/"
    let helper = fakeRow(7, 1, tty: false, start: 12, name: "Codex (Aperitif)")
    let desktop = fakeRow(8, 7, tty: false, start: 13, name: "codex")
    fake.processes = [host, app, worker, helper, desktop]
    fake.paths[7] = appBundle + "Frameworks/Codex Framework.framework/Versions/159.0/Helpers/Codex (Aperitif).app/Contents/MacOS/Codex (Aperitif)"
    fake.paths[8] = appBundle + "Resources/codex-cli/bin/codex"
    fake.counters[8] = fakeUsage(0, ram: 70)
    fake.desktopThreads[desktop.id] = 4
    fake.directories[3] = "/project/docs"
    let concurrent = poll(2)
    check(concurrent.sessions.map(\.label) == ["docs", "ChatGPT"] && concurrent.total.ramBytes == 170 &&
          concurrent.sessions[1].desktopThreads == 4 && poll(0).sessions.map(\.id) == [desktop.id],
          "desktop keeps its combined label and independent marker count")
    fake.desktopThreads[desktop.id] = 0
    check(poll(1).sessions.map(\.id) == [app.id], "desktop unload leaves standalone intact")
    let reads = fake.markerReads
    fake.processes = [host, app]
    for invalid in ["/custom/bin/codex", serverReleaseForTest] {
        fake.paths[3] = invalid
        check(poll(1).sessions.isEmpty && fake.markerReads == reads,
              "even a live marker cannot qualify an arbitrary suffix or unregistered daemon")
    }
    print("PASS standalone admission, quiet, marker grace, PID reuse, independent roots and reparenting")
}

func testCustomTerminals() {
    let paths = Executables()
    let daemon = serverReleaseForTest
    let launcher = fakeRow(2, 1, start: 10, name: "claude")
    let child = fakeRow(3, 2, start: 11, name: "claude")
    let worker = fakeRow(4, 3, tty: false, start: 12, name: "node")
    for path in ["/custom/sbin/claude", "/custom/bin/codex-helper", "/custom/claude", "local/bin/claude",
                 "/custom/../bin/claude", "/Applications/Test.app/Contents/bin/codex", daemon] {
        check(paths.identify(launcher, parent: nil) { _ in path } == nil, "reject terminal path \(path)")
    }
    let second = UInt64((1 / MachClock.secondsPerTick).rounded())
    for agent in [Agent.claude, .codex] {
        let path = "/custom/bin/" + agent.fallback
        let fake = FakeProcesses()
        fake.processes = [fakeRow(2, 1), fakeRow(3, 1), fakeRow(4, 1, tty: false), fakeRow(5, 1, uid: 502),
                          fakeRow(6, 1, zombie: true), fakeRow(7, 1)]
        for pid: Int32 in 2...6 { fake.paths[pid] = path }
        check(paths.identify(path) == nil && paths.identify(launcher, parent: nil) { _ in path } == agent,
              "custom executable accepted only through terminal classification")
        var sampler = Sampler(source: fake, uid: 501, monitor: 99)
        let independent = sampler.poll(clock: { second })
        check(independent.sessions.map(\.agent) == [agent, agent] && independent.sessions.map(\.label) == ["docs", "docs·2"] &&
              independent.sessions.map { $0.id.pid } == [2, 3] && fake.markerReads == 0,
              "same folder, two terminals, no detached, wrong-user, zombie or unreadable pet")
    }

    let fake = FakeProcesses()
    fake.processes = [launcher, child, worker]
    fake.paths = [2: "/pkg/bin/claude", 3: "/pkg/claude"]
    fake.counters = [2: fakeUsage(0, ram: 10), 3: fakeUsage(0, ram: 100), 4: fakeUsage(0, ram: 30)]
    var sampler = Sampler(source: fake, uid: 501, monitor: 99)
    _ = sampler.poll(clock: { second })
    fake.counters = [2: fakeUsage(second / 4, ram: 10), 3: fakeUsage(second / 4, ram: 100),
                     4: fakeUsage(second / 4, ram: 30)]
    let wrapped = sampler.poll(clock: { second * 2 })
    check(wrapped.sessions.map(\.id) == [launcher.id] && wrapped.sessions[0].processes.map(\.pid).sorted() == [2, 3, 4] &&
          wrapped.total.ramBytes == 140 && wrapped.total.cpuPercent == 75, "unrecognized child and workers counted once")

    fake.registrations[child.id] = ClaudeSession(name: "builder", working: true)
    for time in 3...21 {
        let registered = sampler.poll(clock: { UInt64(time) * second })
        check(registered.sessions.map(\.id) == [launcher.id] && registered.sessions[0].label == "builder" &&
              registered.sessions[0].state == .neutral && registered.total.ramBytes == 140,
              "a registered direct Claude child supplies the managed launcher's name and busy signal")
    }
    let secondChild = fakeRow(5, 2, start: 12, name: "claude")
    fake.paths[5] = "/pkg/claude"
    fake.counters[5] = fakeUsage(0, ram: 15)
    fake.registrations[secondChild.id] = ClaudeSession(name: "reviewer", working: true)
    fake.processes.append(secondChild)
    let ambiguous = sampler.poll(clock: { second * 21 })
    check(ambiguous.sessions.map(\.label) == ["docs"], "ambiguous children clear a borrowed label")
    for children in [[child, secondChild], [fakeRow(3, 1, start: 11, name: "claude")],
                     [fakeRow(3, 2, start: 20, name: "claude")]] {
        fake.processes = [launcher] + children
        sampler = Sampler(source: fake, uid: 501, monitor: 99)
        var idle = sampler.poll(clock: { second })
        for time in 2...19 { idle = sampler.poll(clock: { UInt64(time) * second }) }
        check(idle.sessions.map(\.label) == ["docs"] && idle.sessions.first?.state == .quiet,
              "multiple children, siblings and reused PIDs cannot supply a name or work signal")
    }
    for delayed in [false, true] {
        fake.processes = [launcher, child, worker]
        fake.counters[2] = fakeUsage(0, ram: 10)
        sampler = Sampler(source: fake, uid: 501, monitor: 99)
        if delayed {
            fake.paths[3] = "/pkg/claude"
            check(sampler.poll(clock: { second }).sessions.map(\.id) == [launcher.id], "initial launcher")
        }
        fake.paths[3] = "/opt/homebrew/bin/claude"
        for time in 2...20 {
            let known = sampler.poll(clock: { UInt64(time) * second })
            check(known.sessions.map(\.id) == [child.id] && known.sessions[0].label == "builder" &&
                  known.sessions[0].state == .neutral && known.total.ramBytes == 130 && known.leftBehind.count == 0,
                  "recognized child outranks suffix launcher and retains PID-specific name and work signal")
        }
        var missed = false
        fake.readPath = { pid, path in
            if pid == 3 && !missed { missed = true; return nil }
            return path
        }
        let brief = sampler.poll(clock: { second * 20 + second / 2 })
        check(missed && brief.sessions.map(\.id) == [child.id], "one missed executable read retains the known child")
        fake.readPath = nil
        fake.processes = [fakeRow(3, 1, start: 11, name: "claude"), worker]
        fake.counters[2] = nil
        let after = sampler.poll(clock: { second * 21 })
        check(after.sessions.map(\.id) == [child.id] && after.leftBehind.count == 0 && after.total.ramBytes == 130,
              "wrapper exit preserves child identity and descendants")
    }
    print("PASS custom terminal paths, independent sessions, wrapper ownership and late recognition")
}

func testCustomCodexWorkers() {
    let fake = FakeProcesses()
    let client = fakeRow(2, 1, start: 10, name: "codex")
    let child = fakeRow(3, 2, start: 11, name: "codex")
    let server = fakeRow(4, 1, tty: false, start: 12, name: "codex")
    let worker = fakeRow(6, 4, tty: false, start: 13, name: "rustc")
    let other = fakeRow(7, 1, start: 14, name: "codex")
    let daemon = serverReleaseForTest
    fake.paths = [2: "/custom/bin/codex", 3: "/opt/homebrew/bin/codex", 4: daemon, 7: "/opt/homebrew/bin/codex"]
    fake.server = server.id
    fake.counters = [2: fakeUsage(0, ram: 10), 3: fakeUsage(0, ram: 30), 4: fakeUsage(0, ram: 20),
                     6: fakeUsage(0, ram: 100), 7: fakeUsage(0, ram: 40)]
    fake.directories = [2: "/tools", 3: "/project", 6: "/project", 7: "/other"]
    func sample(_ clients: [ProcessRow]) -> Snapshot {
        fake.processes = clients + [server, worker]
        var sampler = Sampler(source: fake, uid: 501, monitor: 99)
        _ = sampler.poll(clock: { 1000 })
        return sampler.poll(clock: { 2000 })
    }
    let unmatched = sample([client])
    check(unmatched.sessions.map(\.id) == [client.id] && unmatched.sessions[0].readings.ramBytes == 10 &&
          unmatched.sharedCodex?.readings.ramBytes == 120 && unmatched.total.ramBytes == 130,
          "sole custom terminal cannot take unrelated workers")
    let known = sample([client, child, other])
    check(known.sessions.map(\.id) == [child.id, other.id] && known.sessions.map(\.label) == ["project", "other"] &&
          known.sessions.map { $0.readings.ramBytes } == [130, 40] && known.total.ramBytes == 190,
          "recognized child's folder wins over launcher for competing terminals")
    fake.directories[2] = "/project"
    let matched = sample([client])
    check(matched.sessions.first?.readings.ramBytes == 110 && matched.sharedCodex?.readings.ramBytes == 20 &&
          matched.estimate(for: matched.sessions[0]) == .folderMatch,
          "custom terminal can receive a uniquely matched worker")
    let host = fakeRow(8, 1, tty: false, start: 11, name: "orca-provider-exec")
    let standalone = fakeRow(9, 8, tty: false, start: 13, name: "codex")
    fake.desktopThreads[standalone.id] = 1
    fake.paths[8] = "/Applications/Orca.app/Contents/MacOS/orca-provider-exec"
    fake.paths[9] = standaloneRelease
    fake.counters[9] = fakeUsage(0, ram: 50)
    fake.directories[9] = "/project"
    let mixed = sample([client, host, standalone])
    check(mixed.sessions.map(\.agent) == [.codex, .codexStandalone] &&
          mixed.sessions.map { $0.readings.ramBytes } == [110, 50] && mixed.total.ramBytes == 180,
          "a marked standalone in the same folder never competes for custom terminal workers")
    fake.directories[7] = "/project"
    let ambiguous = sample([client, other])
    check(ambiguous.sessions.map { $0.readings.ramBytes } == [10, 40] && ambiguous.sharedCodex?.readings.ramBytes == 120,
          "same-folder competition leaves worker shared")
    var pathReads = 0
    fake.readPath = { pid, path in
        guard pid == 2 else { return path }
        pathReads += 1
        return pathReads.isMultiple(of: 2) ? "/custom/bin/codex" : "/opt/homebrew/bin/codex"
    }
    let changed = sample([client])
    check(changed.sessions.first?.readings.issues.contains(.changed) == true &&
          changed.sharedCodex?.readings.ramBytes == 120 && changed.sessions[0].processes.isEmpty,
          "client changing executable evidence on both attempts cannot receive shared work")
    fake.readPath = nil
    fake.paths[2] = daemon
    check(sample([client]).sessions.isEmpty, "daemon release is never a fallback client even with a terminal")
    print("PASS custom terminal shared worker matching, ambiguous folders and daemon exclusion")
}

func testClaudeActivity() throws {
    let id = ProcessID(pid: 2, start: 1_000_000_000)
    func read(_ status: String?, at updated: Int = 1_002_000, parked: Bool = false) throws -> ClaudeSession? {
        var info: [String: Any] = ["pid": 2, "startedAt": 1_000_300, "statusUpdatedAt": updated]
        info["status"] = status
        if parked { info["parkedJobId"] = "parked" }
        let data = try JSONSerialization.data(withJSONObject: info)
        return ClaudeSession.read(data, for: id, now: Date(timeIntervalSince1970: 1010))
    }
    let busy = try read("busy")
    check(busy?.working == true && busy?.name == nil, "work signal independent of short label")
    let others = try [read("idle"), read("waiting"), read(nil), read("other"), read("busy", at: 999),
                      read("busy", at: 1_200_000), read("busy", parked: true)]
    check(others.allSatisfy { $0?.working == false }, "no wake on stale, parked or unrecognized status")

    let source = FakeProcesses()
    source.processes = [fakeRow(2, 1, start: id.start)]
    var sampler = Sampler(source: source, uid: 501, monitor: 99)
    var tick = UInt64(0)
    func poll() -> Session {
        tick += UInt64((1 / MachClock.secondsPerTick).rounded())
        return sampler.poll(clock: { tick }).sessions[0]
    }
    for _ in 0..<18 { _ = poll() }
    check(poll().state == .quiet, "low CPU sleep")
    source.registrations[id] = busy
    for _ in 0..<20 {
        let awake = poll()
        check(awake.state == .neutral && awake.readings.cpuPercent == 0 && awake.readings.ramBytes == 1024,
              "verified registration wakes sleeping pet without inventing utilization")
    }
    source.registrations[id] = try read("idle")
    for _ in 0..<15 { check(poll().state == .neutral, "normal quiet timer after busy") }
    check(poll().state == .quiet, "Claude idle period completed")
    print("PASS Claude work signal, quiet timer, unchanged counters and stale metadata")
}

func testSharedServer(art: Artwork) {
    let valid = #"{"pid":4,"processIdentity":{"startSeconds":42,"startMicroseconds":3}}"#
    let server = ProcessID(pid: 4, start: 42_000_003)
    check(CodexServer.identity(in: Data(valid.utf8)) == server, "exact Codex server timestamp")
    for bad in ["{}", #"{"pid":4}"#, valid.replacingOccurrences(of: ":3", with: ":1000000"),
                valid.replacingOccurrences(of: ":42", with: ":18446744073709551615")] {
        check(CodexServer.identity(in: Data(bad.utf8)) == nil, "missing or malformed server identity")
    }
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    let path = home + "/.codex/packages/app-server-daemon/releases/0.180.0-aarch64-apple-darwin/bin/codex"
    let fake = FakeProcesses()
    let daemon = fakeRow(4, 1, tty: false, start: server.start, name: "codex")
    let updater = fakeRow(5, 1, tty: false, start: server.start + 1, name: "codex")
    fake.processes = [fakeRow(2, 1), fakeRow(3, 1), daemon, updater, fakeRow(6, 4, tty: false, start: server.start + 2)]
    fake.paths = [2: "/opt/homebrew/bin/codex", 3: "/opt/homebrew/bin/codex", 4: path, 5: path]
    let paths = Executables()
    func found(_ id: ProcessID?, _ executable: String = path, uid: UInt32 = 501) -> Bool {
        let rows = [fakeRow(4, 1, uid: uid, tty: false, start: daemon.id.start, name: "codex"), updater]
        let trees = Discovery.trees(rows, uid: 501, monitor: 99, paths: paths, server: id) { _ in executable }
        return trees.map(\.root.id) == [server]
    }
    check(found(server) && !found(nil), "registration distinguishes the updater")
    check(!found(ProcessID(pid: 4, start: server.start + 1)), "reject recycled server PID")
    check(!found(server, uid: 502) && !found(server, "/tmp/codex"), "reject wrong user and executable")
    fake.server = server
    fake.counters = [2: fakeUsage(0, ram: 22), 3: fakeUsage(0, ram: 31), 4: fakeUsage(0, ram: 160),
                     5: fakeUsage(0, ram: 15), 6: fakeUsage(0, ram: 320)]
    var sampler = Sampler(source: fake, uid: 501, monitor: 99)
    let client = fake.processes[0].id
    let first = sampler.poll(inspecting: client, clock: { 1000 })
    check(first.sessions.map(\.label) == ["docs", "docs·2"], "one pet per session")
    check(first.total.ramBytes == 533 && first.sessions[0].readings.ramBytes == 22, "shared RAM counted once")
    check(first.sharedCodex?.readings.ramBytes == 480, "identical folders stay shared")
    check(first.sharedFootnote?.readings.ramBytes == 320, "only the ambiguous worker appears in the footnote")
    check(first.serverNote?.readings.ramBytes == 160 && first.sharedFootnote?.help(.ram).contains("PID 6") == true &&
          first.serverNote?.help(.ram).contains("PID 6") == false, "unmatched worker only in footnote")
    fake.directories[3] = "/other/docs"
    fake.counters[6] = fakeUsage(885, ram: 320)
    let active = sampler.poll(inspecting: client, clock: { 2000 })
    check(active.total.cpuPercent == 88.5 && active.sessions[0].readings.cpuPercent == 88.5,
          "worker CPU goes to exact folder once")
    check(active.sessions[0].readings.ramBytes == 342 && active.sharedCodex?.readings.ramBytes == 160 &&
          active.total.ramBytes == 533, "equal folder names on different paths")
    check(active.visible.count == 2 && active.sharedFootnote == nil &&
          active.layout(art: art).panelSize.height == active.layout(art: art).size.height + 26,
          "only the server footer remains after successful matching")
    let top = active.sessions[0].top(.cpu).first
    check(top?.pid == 6 && top?.folder == "docs" && top?.viaServer == true, "assigned worker in inspector")
    check(active.scope(of: active.sessions[0]) != nil && active.scope(of: active.sessions[1]) == nil,
          "only explain attributed workers")
    check(active.estimate(for: active.sessions[0]) == .folderMatch &&
          active.estimate(for: active.sessions[1]) == nil, "mark only the folder-matched terminal")
    // Keep every worker and its counters fixed. Only a second terminal changes.
    do {
        var fixed = Sampler(source: fake, uid: 501, monitor: 99)
        let other = fake.processes.remove(at: 1)
        fake.directories[6] = "/unrelated"
        let sole = fixed.poll(clock: { 1000 })
        fake.processes.insert(other, at: 1)
        let two = fixed.poll(clock: { 2000 })
        fake.processes.remove(at: 1)
        let again = fixed.poll(clock: { 3000 })
        fake.processes.insert(other, at: 1)
        fake.directories[6] = "/project/docs"
        for snap in [sole, two, again] {
            let lines = snap.sessions.flatMap(\.processes) + (snap.sharedCodex?.processes ?? [])
            let single = snap.sessions.count == 1
            check(lines.map(\.pid).sorted() == (single ? [2, 4, 6] : [2, 3, 4, 6]),
                  "each client, worker and server contributes once")
            check(snap.total.ramBytes == (single ? 502 : 533) && (snap.total.cpuPercent ?? 0) == 0,
                  "only the new client changes the total")
            check(snap.sessions[0].readings.ramBytes == (single ? 342 : 22) &&
                  snap.serverNote?.readings.ramBytes == 160 &&
                  snap.estimate(for: snap.sessions[0]) == (single ? .soleTerminal : nil) &&
                  snap.sharedFootnote?.readings.ramBytes == (single ? nil : 320),
                  "stable server footer, with a footnote only for ambiguous work")
        }
    }
    fake.counters[6] = fakeUsage(895, ram: 320)
    fake.counters[4] = fakeUsage(20, child: 40, ram: 160)
    fake.directories[6] = "/other/docs"
    let changed = sampler.poll(clock: { 3000 })
    check(changed.sessions[0].readings.cpuPercent == 0 && changed.sessions[1].readings.cpuPercent == 1,
          "folder change carries only interval CPU")
    check(changed.sharedCodex?.readings.cpuPercent == 6 && changed.sharedCodex?.readings.approximate == true &&
          changed.total.cpuPercent == 7, "reaped credit stays in remainder")
    check(changed.sessions.allSatisfy { !$0.readings.approximate } &&
          changed.total.uncertainCPU == 4 && changed.totalHelp(.cpu).contains("3% CPU observed"),
          "matched live workers never inherit the server's uncertainty")
    check(changed.sharedFootnote == nil && changed.serverNote?.readings.cpuPercent == 6,
          "server and reaped CPU stay in the footer")
    fake.directories[6] = nil
    let missing = sampler.poll(clock: { 4000 })
    check(missing.sharedCodex?.readings.ramBytes == 480, "missing directory stays shared")
    fake.directories[6] = "/project/docs/subfolder"
    fake.counters[6] = fakeUsage(905, ram: 320)
    let nested = sampler.poll(clock: { 5000 })
    check(nested.sharedFootnote == nil && nested.sessions[0].readings.ramBytes == 342 &&
          nested.sessions[0].readings.cpuPercent == 1 && nested.total.cpuPercent == 1 &&
          nested.total.ramBytes == 533, "unique project subdirectory counts once")
    func match(_ first: String, _ second: String?, _ worker: String) -> Int32? {
        fake.directories = [2: first, 6: worker]
        fake.directories[3] = second
        var local = Sampler(source: fake, uid: 501, monitor: 99)
        let sample = local.poll()
        check(sample.total.ramBytes == 533, "no missing or duplicate memory")
        if sample.sharedFootnote != nil { return nil }
        return sample.sessions.first { $0.processes.contains { $0.pid == 6 } }?.id.pid
    }
    check(match("/project/docs", "/other/docs", "/project/docs-copy") == nil, "sibling prefix")
    check(match("/project/docs", "/project/docs", "/project/docs/out") == nil, "duplicate folders")
    check(match("/project", "/project/docs", "/project/docs/out") == nil, "two enclosing projects")
    check(match("/project", "/project/docs", "/project/docs") == 3, "exact match takes precedence")
    check(match("/project", nil, "/project/out") == nil, "unreadable root prevents inference")
    for root in ["/private/tmp", "/tmp", home, FileManager.default.temporaryDirectory.path] {
        check(match(root, "/project", root + "/unrelated") == nil, "broad folder does not claim work")
        check(match(root, "/project", root) == 2, "preserve direct folder match")
    }
    check(match("/project", "/other", "/project/.build/objects") == 2, "deep build folder")
    fake.directories = [2: "/project/docs", 3: "/other/docs", 6: "/project/docs/subfolder"]
    fake.processes.remove(at: 1)
    fake.processes.append(fakeRow(7, 1))
    fake.paths[7] = "/opt/homebrew/bin/claude"
    fake.counters[7] = fakeUsage(0, ram: 61)
    fake.counters[2] = fakeUsage(10, ram: 22)
    fake.counters[6] = fakeUsage(935, ram: 320)
    let single = sampler.poll(inspecting: client, clock: { 6000 })
    check(single.sessions.count == 2 && single.serverNote?.readings.ramBytes == 160 &&
          single.sharedFootnote == nil && single.total.ramBytes == 563,
          "one Codex client and one Claude session, no footnote")
    check(single.sessions[0].readings.cpuPercent == 4 && single.sessions[0].readings.ramBytes == 342 &&
          single.sessions[0].processes.map(\.pid) == [2,6], "sole client gets workers and own CPU")
    fake.processes.removeAll { $0.id.pid == 2 }
    let claudeOnly = sampler.poll(clock: { 7000 })
    check(claudeOnly.sessions.map(\.agent) == [.claude] && claudeOnly.sharedFootnote == nil &&
          claudeOnly.total.ramBytes == 61 && claudeOnly.layout(art: art).isPill &&
          claudeOnly.layout(art: art).panelSize == claudeOnly.layout(art: art).size,
          "no Codex session with a running server and worker")
    fake.processes.removeAll { $0.id.pid == 7 }
    let closed = sampler.poll(clock: { 8000 })
    check(closed.isEmpty && closed.leftBehind.count == 0 && closed.sharedCodex == nil,
          "idle service alone does not keep panel open")
    print("PASS server identity, single client, unique folders, ambiguous workers, reaped CPU and client exit")
}

func testSharedFootnote(_ example: Example, art: Artwork) {
    let ordinary = example.snapshot()
    check(ordinary.sharedFootnote == nil, "two Codex sessions without server")
    func sample(_ bytes: UInt64?, _ cpu: Double?, workers: [ProcessLine] = []) -> Snapshot {
        let rest = ServerLoad(id: ProcessID(pid: 15, start: 1),
            readings: Readings(ramBytes: bytes, cpuPercent: cpu), processes: workers, confirmedCPU: 0)
        return Snapshot(capacity: ordinary.capacity, sessions: ordinary.sessions, sharedCodex: rest)
    }
    for empty in [sample(0, 0), sample(nil, nil), sample(0, nil), sample(nil, 0)] {
        check(empty.sharedFootnote == nil && empty.layout(art: art).panelSize == ordinary.layout(art: art).panelSize,
              "empty remainder has no footnote or space")
    }
    let runtime = [ProcessLine(name: "codex", pid: 15, ramBytes: 150 << 20, cpuPercent: 0.5),
                   ProcessLine(name: "codex-code-mode-host", pid: 16, ramBytes: 13 << 20, serverHelper: true)]
    let idle = sample(163 << 20, 0.5, workers: runtime)
    check(idle.sharedFootnote == nil && idle.total.ramBytes == ordinary.total.ramBytes! + (163 << 20) &&
          idle.serverNote?.readings.ramBytes == 163 << 20 &&
          idle.layout(art: art).panelSize.height == ordinary.layout(art: art).panelSize.height + 26 &&
          idle.totalHelp(.ram).contains("163 MiB"), "service overhead gets one footer")
    for command in [ProcessLine(name: "Python", pid: 22, ramBytes: 1024, cpuPercent: 0),
                    ProcessLine(name: "Python", pid: 22, ramBytes: 0, cpuPercent: 0.01)] {
        let live = sample((163 << 20) + command.ramBytes, 0.5 + command.cpuPercent!, workers: runtime + [command])
        check(live.layout(art: art) == idle.layout(art: art), "worker churn keeps one stable footer")
        check(live.sharedFootnote?.readings.ramBytes == command.ramBytes &&
              live.serverNote?.readings.ramBytes == 163 << 20 && live.serverNote?.readings.cpuPercent == 0.5 &&
              live.sharedFootnote?.readings.cpuPercent == command.cpuPercent &&
              live.sharedFootnote?.processes == [command], "footnote only covers real unassigned worker")
    }
    let daemon = "/native/release/bin/codex"
    check(CodexServer.isHelper("codex-code-mode-host", path: "/native/release/bin/codex-code-mode-host", serverPath: daemon)
          && CodexServer.isHelper("node_repl", path: "/Applications/ChatGPT.app/Contents/Resources/cua_node/bin/node_repl", serverPath: daemon)
          && !CodexServer.isHelper("node_repl", path: "/project/bin/node_repl", serverPath: daemon)
          && !CodexServer.isHelper("codex-code-mode-host", path: "/tmp/codex-code-mode-host", serverPath: daemon),
          "recognize installed helpers without hiding same-named user commands")
    print("PASS shared line for unassigned workers only, idle server and bundled helper exclusions")
}

func testEvaluationReplays() {
    let capacity = Capacity(physicalMemoryBytes: 16 << 30, activeLogicalCPUs: 8)
    func ticks(_ ms: Int) -> UInt64 {
        UInt64((Double(ms) / 1000 / MachClock.secondsPerTick).rounded())
    }
    for (worker, delay, parent) in [(800, 0, 0), (800, 1, 0), (40, 2, 0), (40, 1, 10)] {
        let fake = FakeProcesses()
        var sampler = Sampler(source: fake, uid: 501, monitor: 99)
        var ms = 0
        func step(_ direct: Int, _ child: Int) -> Snapshot {
            ms += 1000
            fake.counters[2] = fakeUsage(ticks(direct), child: ticks(child))
            return sampler.poll(capacity: capacity, clock: { ticks(ms) })
        }
        func expect(_ snapshot: Snapshot, _ percent: Double, waiting: Bool = false) {
            let pet = snapshot.sessions[0]
            let rows = pet.processes.reduce(0.0) { $0 + ($1.cpuPercent ?? 0) }
            check(snapshot.total.cpuPercent == percent && pet.readings.cpuPercent == percent &&
                  rows == percent && pet.other(.cpu) == nil, "inspector, pet and header agree through transfer")
            check(snapshot.total.partialCPU == waiting && !snapshot.total.approximate,
                  "only outstanding transfers mark a partial reading")
        }
        fake.counters[3] = fakeUsage(0)
        check(step(0, 0).total.cpuPercent == nil, "initial sample")
        fake.counters[3] = fakeUsage(ticks(worker))
        expect(step(0, 0), Double(worker) / 10)
        fake.processes.removeLast()
        for i in 0..<delay {
            expect(step(parent, 0), i == 0 ? Double(parent) / 10 : 0, waiting: true)
        }
        expect(step(parent, worker), 0)
        expect(step(parent, worker), 0)
        let quick = step(parent, worker + 40)
        check(quick.total.cpuPercent == 4 && quick.total.uncertainCPU == 4 &&
              quick.sessions[0].other(.cpu) == 4, "a new unseen short job still counts once")
        expect(step(parent + 6130, worker + 40), 613)
    }
    for late in [true, false] {
        let fake = FakeProcesses()
        fake.processes.append(fakeRow(4, 3))
        fake.counters = [2: fakeUsage(0), 3: fakeUsage(20), 4: fakeUsage(800)]
        var sampler = Sampler(source: fake, uid: 501, monitor: 99)
        func poll(_ time: UInt64) -> Readings { sampler.poll(clock: { time }).total }
        _ = poll(1000)
        fake.processes = [fakeRow(2, 1)]
        fake.counters[4] = nil
        if !late { fake.counters[3] = nil; fake.counters[2] = fakeUsage(0, child: 20) }
        check(poll(2000).issues.contains(.waiting) == late, "only uncollected branches remain open")
        fake.counters[3] = nil
        fake.counters[2] = fakeUsage(0, child: 20)
        let settled = poll(3000)
        check(settled.cpuPercent == 0 && settled.partialCPU == late && !settled.issues.contains(.waiting),
              "a shortfall flags only the collection interval and is no longer owed")
        fake.counters[2] = fakeUsage(0, child: 420)
        check(poll(4000).uncertainCPU == 40, "fresh jobs survive an earlier cancellation")
    }
    print("PASS cancelled branches, immediate and delayed launcher collection and fresh jobs")
    print("PASS Mach-time evaluation replays, 800 ms, 40 ms, concurrent parent work and multicore CPU")
}

func testInspectorFolders() {
    let source = FakeProcesses()
    let a = fakeRow(2, 1, start: 100), b = fakeRow(3, 1, start: 200)
    source.processes = [a, b]
    source.paths[3] = "/usr/local/bin/codex"
    source.directories[3] = "/project/tests"
    var sampler = Sampler(source: source, uid: 501, monitor: 99)
    var time: UInt64 = 0
    func read(_ selection: ProcessID? = nil) -> [ProcessLine] {
        time += 1000
        return sampler.poll(inspecting: selection, clock: { time }).sessions
            .flatMap(\.processes).sorted { $0.pid < $1.pid }
    }
    let opened = read()
    check(opened.count == 2 && opened.allSatisfy { $0.age(at: Date()) != nil && $0.folderDetail == nil },
          "Opening before a folder lookup keeps the age without an error")
    check(read(a.id).map(\.folderDetail) == ["docs", nil], "neighbor has no stale folder or error")
    check(read(b.id).map(\.folderDetail) == [nil, "tests"], "arrow to the second inspector")
    source.directories[2] = nil
    check(read(a.id).map(\.folderDetail) == ["Folder unavailable", nil], "verified lookup failed on return")
    source.directories[2] = "/project/recovered"
    check(read(a.id).first?.folderDetail == "recovered", "successful lookup clears the message")
    source.onDirectory = { [weak source] pid in
        if pid == 2 { source?.recheck = { $0.id == a.id ? fakeRow(2, 1, start: 999) : $0 } }
    }
    check(read(a.id).first?.folderDetail == nil, "PID reuse during lookup publishes no folder or failure")
    print("PASS L109 pending folder, inspector navigation, failure, recovery and reused PID")
}

func testDetachedBurn() {
    for mode in ["between polls", "detached at baseline", "nested", "PID reused", "wrong user", "counter unavailable"] {
        let fake = FakeProcesses()
        let root = fakeRow(2, 1), launcher = fakeRow(3, 2), worker = fakeRow(4, 3, start: 10)
        let detached = fakeRow(4, 1, start: 10)
        let descendants = mode == "nested" ? [fakeRow(5, 4, start: 15)] : []
        fake.processes = [root, launcher, worker] + descendants
        fake.supportsChildLists = true
        fake.counters = [2: fakeUsage(0), 3: fakeUsage(0), 4: fakeUsage(50, start: 10)]
        if mode == "nested" { fake.counters[5] = fakeUsage(0, start: 15) }
        var sampler = Sampler(source: fake, uid: 501, monitor: 99)
        var now: UInt64 = 0
        func poll() -> Readings {
            now += 1000
            return sampler.poll(clock: { now }).total
        }
        _ = poll()
        fake.counters[2] = fakeUsage(20)
        if mode == "detached at baseline" { fake.processes = [root, detached] }
        _ = poll()
        fake.processes = [root, detached] + descendants
        sampler.observeWorkers()
        fake.counters[4] = fakeUsage(225, start: 10)
        sampler.observeWorkers()
        fake.counters[4] = fakeUsage(250, start: 10)
        switch mode {
        case "nested": fake.counters[5] = fakeUsage(100, start: 15)
        case "PID reused": fake.processes[1] = fakeRow(4, 1, start: 20)
        case "wrong user": fake.processes[1] = fakeRow(4, 1, uid: 502, start: 10)
        case "counter unavailable": fake.counters[4] = nil
        default: break
        }
        sampler.observeWorkers()
        fake.processes = [root]
        let burst = poll()
        let expected: Double
        switch mode {
        case "nested": expected = 30
        case "between polls", "detached at baseline": expected = 20
        default: expected = 17.5
        }
        check(burst.cpuPercent == expected && !burst.approximate && !burst.partialCPU,
              "\(mode) keeps only the latest verified detached delta")
        fake.counters[2] = fakeUsage(30, child: 40)
        let next = poll()
        check(next.cpuPercent == 5 && next.uncertainCPU == 4 && !next.partialCPU && poll().cpuPercent == 0,
              "\(mode) gives the next job exactly one credit")
    }
    print("PASS detached work across successive checks, verified identity, last good value and fresh job")
}

func testLauncherOrder() {
    for waits in [false, true] {
        for jobs in [0, 4, 8] {
            let fake = FakeProcesses()
            fake.processes.append(fakeRow(4, 3))
            fake.counters = [2: fakeUsage(0), 3: fakeUsage(20), 4: fakeUsage(800)]
            var sampler = Sampler(source: fake, uid: 501, monitor: 99)
            _ = sampler.poll(clock: { 1000 })
            fake.processes = [fakeRow(2, 1)]
            let collected = UInt64((waits ? 820 : 20) + jobs * 50)
            fake.counters = [2: fakeUsage(5, child: collected)]
            let sample = sampler.poll(clock: { 2000 })
            let reading = sample.sessions[0].readings
            check(reading.partialCPU == !waits && sample.total.partialCPU == !waits &&
                  reading.issues.contains(.shortfall) == !waits && !reading.partialRAM &&
                  reading.cpuPercent == 0.5 + (waits ? Double(jobs * 5) : 0),
                  "keep direct work and flag a branch shortfall even with simultaneous jobs")
            if !waits {
                var state = ActivityTracker()
                for second in 0..<15 { state.observe(cpu: 0, confirmed: 0, at: Double(second)) }
                state.observe(cpu: reading.cpuPercent, confirmed: 0.5, at: 15, partial: reading.partialCPU)
                state.observe(cpu: 0, confirmed: 0, at: 16)
                check(state.state == .neutral && Format.reading(reading, metric: .cpu).contains("*") &&
                      !Format.reading(reading, metric: .ram).contains("*"), "partial CPU cannot establish idle")
            }
            fake.counters[2] = fakeUsage(5, child: collected + 50)
            let fresh = sampler.poll(clock: { 3000 }).total
            check(fresh.cpuPercent == 5 && !fresh.partialCPU, "shortfall does not mask a later job")
        }
    }
    print("PASS launcher-first and worker-first, zero, four and eight jobs, warning, quiet timer and recovery")
    for mode in ["wait", "detach", "zombie", "tail", "reused", "other user", "checkpoint only", "gap", "omitted", "unseen"] {
        let fake = FakeProcesses()
        let root = fakeRow(2, 1), launcher = fakeRow(3, 2), worker = fakeRow(4, 3, start: 10)
        fake.processes = [root]
        fake.counters = [2: fakeUsage(0)]
        fake.supportsChildLists = true
        var now: UInt64 = 0
        var sampler = Sampler(source: fake, uid: 501, monitor: 99)
        func poll() -> Readings {
            now += 1000
            return sampler.poll(clock: { now }).total
        }
        _ = poll()
        fake.processes.append(launcher)
        fake.counters[3] = fakeUsage(20, start: 1010)
        let checkpoint = mode == "checkpoint only"
        if checkpoint { _ = poll() }
        fake.processes.append(worker)
        fake.counters[4] = fakeUsage(250, start: now + 10)
        if checkpoint { sampler.observeWorkers() }
        else { check(poll().cpuPercent == 27, "launcher and worker observed") }
        if mode != "wait" {
            fake.processes = [root, fakeRow(4, 1, uid: mode == "other user" ? 502 : 501,
                                            start: mode == "reused" ? 11 : 10)]
            if mode == "zombie" { fake.processes.append(fakeRow(3, 2, zombie: true)) }
            if mode == "tail" { fake.counters[4] = fakeUsage(300, start: 1010) }
        }
        let transferred = ["wait", "reused", "other user"].contains(mode)
        if mode == "omitted" {
            fake.omitted = 4
            check(poll().partialRAM, "omitted worker remains readable under a different parent")
            fake.omitted = nil
        } else if mode != "unseen" { sampler.observeWorkers() }
        fake.processes = [root]
        let credit: UInt64 = transferred ? 270 : 20
        fake.counters[2] = fakeUsage(10, child: credit)
        if mode == "gap" {
            fake.failed = true
            _ = poll()
            fake.failed = false
        }
        let interrupted = mode == "gap" || mode == "omitted"
        if interrupted { _ = poll() }
        let settled = poll()
        if mode == "unseen" {
            check(settled.issues.contains(.waiting) && poll().issues.contains(.waiting),
                  "unseen exit order stays unresolved until actual credit arrives")
            fake.counters[2] = fakeUsage(10, child: 270)
            check(poll().cpuPercent == 0, "no double count on late transfer")
            continue
        }
        let expected = checkpoint ? 26.0 : (interrupted ? 0.0 : (mode == "tail" ? 6.0 : 1.0))
        check(settled.cpuPercent == expected && !settled.partialCPU, "launcher \(mode) clears balance")
        fake.counters[2] = fakeUsage(20, child: credit + 40)
        let fresh = poll()
        check(fresh.cpuPercent == 5 && fresh.uncertainCPU == 4 && !fresh.partialCPU && poll().cpuPercent == 0,
              "launcher \(mode) preserves fresh CPU and direct work once")
    }
    let wide = FakeProcesses()
    wide.processes = [fakeRow(2, 1), fakeRow(3, 2)]
    wide.supportsChildLists = true
    for i in 4..<516 {
        wide.processes.append(fakeRow(Int32(i), 3))
        wide.counters[i] = fakeUsage(0)
    }
    var sampler = Sampler(source: wide, uid: 501, monitor: -1)
    _ = sampler.poll(clock: { 1000 })
    wide.counters[2] = fakeUsage(300)
    _ = sampler.poll(clock: { 2000 })
    wide.processes = [fakeRow(2, 1)] + (4..<516).map { fakeRow(Int32($0), 1) }
    for _ in 0..<2 {
        wide.lookups = 0
        sampler.observeWorkers()
        check(wide.lookups > 1 && wide.lookups <= 129, "128 lookups including rechecks plus the root")
    }
    wide.processes.removeLast(wide.processes.count - 1)
    wide.lookups = 0
    sampler.observeWorkers()
    check(wide.lookups > 1 && wide.lookups <= 129, "bounded disappearance checks across a large branch")
    print("PASS launch order, checkpoint-only workers, unknown exits, PID reuse, UID checks and lookup budget")
}

func testPollCapacity() {
    let capacity = Capacity(physicalMemoryBytes: 16 << 30, activeLogicalCPUs: 8)
    let second = UInt64((1 / MachClock.secondsPerTick).rounded())
    for mode in ["one", "two", "hidden", "sole client", "unmatched", "folder", "different periods", "mixed"] {
        let fake = FakeProcesses()
        fake.processes = [fakeRow(2, 1)]
        let daemon = ["sole client", "unmatched", "folder"].contains(mode)
        if !["one", "sole client"].contains(mode) {
            fake.processes.append(fakeRow(3, 1))
            fake.paths[3] = "/opt/homebrew/bin/codex"
        }
        if daemon {
            let server = fakeRow(4, 1, tty: false, name: "codex")
            fake.processes += [server, fakeRow(6, 4, tty: false)]
            fake.server = server.id
            fake.paths[2] = "/opt/homebrew/bin/codex"
            fake.paths[4] = FileManager.default.homeDirectoryForCurrentUser.path +
                "/.codex/packages/app-server-daemon/releases/0.180.0-aarch64-apple-darwin/bin/codex"
            if mode == "folder" { fake.directories[3] = "/other" }
        }
        fake.counters = [2: fakeUsage(0), 3: fakeUsage(0), 4: fakeUsage(0), 6: fakeUsage(0)]
        var sampler = Sampler(source: fake, uid: 501, monitor: 99)
        var previous = sampler.poll(capacity: capacity, clock: { second })
        if mode == "hidden" { previous.setHidden(true, for: fake.processes[1].id) }
        let uneven = mode == "different periods"
        let mixed = mode == "mixed"
        fake.counters[2] = fakeUsage(5 * second, child: mode == "one" || mixed ? 4 * second : 0)
        if !daemon { fake.counters[3] = fakeUsage(0, child: uneven ? 2 * second : 4 * second) }
        if daemon { fake.counters[4] = fakeUsage(0, child: 4 * second) }
        var calls = 0
        let snapshot = sampler.poll(capacity: capacity, clock: {
            calls += 1
            return uneven && calls == 3 ? 3 * second / 2 : 2 * second
        }).keepingOrder(of: previous)
        let total = snapshot.total
        let excluded = uneven ? 2.0 : (mixed ? 8.0 : 4.0)
        check(total.cpuPercent == 500 && !total.approximate && !total.issues.contains(.timing) &&
              total.partialCPU && abs(total.unplacedCPUSeconds - excluded) < 1e-6 &&
              Format.explanation(total).contains("Excluded"), "whole-poll capacity \(mode)")
        check(snapshot.sessions.first?.readings.cpuPercent == 500 &&
              snapshot.sessions.allSatisfy { !$0.readings.approximate && $0.other(.cpu) == nil },
              "no unplaced work in pets or inspector \(mode)")
        if mode == "hidden" { check(snapshot.hiddenTotal.unplacedCPUSeconds > 0, "hidden pet keeps excluded seconds") }
        if ["sole client", "unmatched", "folder"].contains(mode) {
            check(snapshot.sharedCodex?.readings.cpuPercent == 0 &&
                  snapshot.sharedCodex?.readings.unplacedCPUSeconds ?? 0 > 0, "unplaced credit remains on daemon")
        }
        let idle = sampler.poll(capacity: capacity, clock: { 3 * second }).total
        check(idle.cpuPercent == 0 && !idle.partialCPU && idle.unplacedCPUSeconds == 0, "no spillover \(mode)")
    }
    let fake = FakeProcesses()
    fake.processes[1] = fakeRow(3, 1)
    fake.paths[3] = "/opt/homebrew/bin/codex"
    fake.counters = [2: fakeUsage(0), 3: fakeUsage(0)]
    var sampler = Sampler(source: fake, uid: 501, monitor: 99)
    _ = sampler.poll(capacity: capacity, clock: { second })
    fake.counters = [2: fakeUsage(5 * second), 3: fakeUsage(0, child: 3 * second)]
    let exact = sampler.poll(capacity: capacity, clock: { 2 * second }).total
    check(exact.cpuPercent == 800 && exact.uncertainCPU == 300 && !exact.partialCPU, "keep credit at capacity")
    fake.counters = [2: fakeUsage(10 * second), 3: fakeUsage(4 * second, child: 3 * second)]
    let invalid = sampler.poll(capacity: capacity, clock: { 3 * second })
    check(invalid.total.cpuPercent == nil && invalid.total.issues.contains(.reset) &&
          invalid.sessions.flatMap(\.processes).allSatisfy { $0.cpuPercent == nil } &&
          invalid.total.ramBytes == 2048, "impossible direct sum resets CPU without clipping or dropping RAM")
    fake.counters[2] = fakeUsage(10 * second + 613 * second / 100)
    check(sampler.poll(capacity: capacity, clock: { 4 * second }).total.cpuPercent == 613, "valid work after reset")
    print("PASS poll-wide CPU limit across pets, hidden sessions, Codex merges, unmatched work and unequal intervals")
}

private func testLateFirstLeaf() {
    let tick = UInt64((1 / MachClock.secondsPerTick).rounded())
    let capacity = Capacity(physicalMemoryBytes: 16 << 30, activeLogicalCPUs: 8)
    for condition in ["live", "old", "tooEarly", "waited", "gap", "expired", "split", "wake", "reused", "branch", "reset"] {
        let fake = FakeProcesses()
        let root = fakeRow(2, 1), helper = fakeRow(3, 2, tty: false, start: 1)
        fake.processes = [root]
        fake.counters = [2: fakeUsage(0)]
        var sampler = Sampler(source: fake, uid: 501, monitor: 99)
        _ = sampler.poll(capacity: capacity, clock: { tick })
        fake.processes.append(helper)
        let launch = condition == "old" ? tick / 2 : 7 * tick / 4
        fake.counters[3] = fakeUsage(0, start: launch)
        if condition == "reset" { fake.counters[2] = fakeUsage(9 * tick) }
        if condition == "reused" {
            fake.processes.append(fakeRow(4, 2, tty: false, start: 1))
            fake.counters[4] = fakeUsage(0, start: launch)
        }
        let observed = sampler.poll(capacity: capacity, woke: condition == "gap", clock: { 2 * tick })
        if condition == "reset" {
            check(observed.sessions[0].readings.issues.contains(.reset), "first observation rejected at poll capacity")
        }
        if condition == "expired" { _ = sampler.poll(capacity: capacity, clock: { 5 * tick / 2 }) }
        if condition == "split" { fake.processes[1] = fakeRow(3, 1, tty: false, start: 1) }
        // The first scan and its direct lookup both missed this worker.
        let lead = tick / 1024, work = tick / 16
        let birth = condition == "tooEarly" ? launch - 1 : 2 * tick - lead
        fake.processes = fake.processes.filter { $0.id.pid != 4 }
        fake.processes.append(fakeRow(4, 3, tty: false, start: 2))
        fake.counters[4] = fakeUsage(work, child: condition == "waited" ? 1 : 0, start: birth)
        if condition == "branch" {
            fake.processes.append(fakeRow(5, 4, tty: false, start: 3))
            fake.counters[5] = fakeUsage(0, start: 2 * tick)
        }
        let first = sampler.poll(capacity: capacity, woke: condition == "wake", clock: { 3 * tick })
        let reading = first.sessions[0].readings
        guard condition == "live" else {
            check(!reading.issues.contains(.startup) && reading.unplacedCPUSeconds == 0 &&
                  (reading.cpuPercent ?? 0) == 0, "no first-worker allowance for " + condition)
            continue
        }
        let held = Double(8 * lead) * MachClock.secondsPerTick
        check(reading.issues.contains(.startup) && reading.partialCPU &&
              abs(reading.unplacedCPUSeconds - held) < 1e-8 &&
              abs((reading.cpuPercent ?? 0) / 100 + held - 0.0625) < 1e-8,
              "an unpaid first worker keeps its CPU, split at the physical limit")
        fake.counters[4] = fakeUsage(2 * work, start: birth)
        check(sampler.poll(capacity: capacity, clock: { 4 * tick }).total.cpuPercent == 6.25,
              "a second live reading counts only new work")
        fake.processes = [root]
        fake.counters = [2: fakeUsage(0, child: 2 * work)]
        check(sampler.poll(capacity: capacity, clock: { 5 * tick }).total.cpuPercent == 0,
              "waiting for a late worker never pays its startup twice")
        fake.counters[2] = fakeUsage(0, child: 3 * work)
        check(sampler.poll(capacity: capacity, clock: { 6 * tick }).total.cpuPercent == 6.25,
              "a later independent job keeps its own CPU")
    }
    let client = fakeRow(2, 1)
    let helpers = (3...66).map { fakeRow(Int32($0), 2, tty: false, start: 1) }
    let helper = helpers[0], worker = fakeRow(67, 3, tty: false, start: 2)
    let prior = Counters(time: 1000, usage: [client.id: fakeUsage(0)], members: [client], listBegan: 980)!
    var live = Dictionary(uniqueKeysWithValues: helpers.map { ($0.id, fakeUsage(0, start: 1800)) })
    live[client.id] = fakeUsage(0)
    var launch = Counters(time: 2000, usage: live, members: [client] + helpers, listBegan: 1980)!
    launch.rememberNewHelpers(root: client.id, since: prior, workers: [:])
    let observedHelper = WorkerPoint(parent: client.id, usage: live[helper.id]!)
    let changedHelper = WorkerPoint(parent: nil, usage: live[helper.id]!)
    live[worker.id] = fakeUsage(500, start: 1970)
    for condition in ["clean", "changed", "paid", "partition"] {
        var next = Counters(time: 3000, usage: live, members: [client, worker] + helpers, listBegan: 2980)!
        let baseline = condition == "partition" ? launch.retaining { _ in true } : launch
        var checkpoints = [helper.id: condition == "changed" ? changedHelper : observedHelper]
        if condition == "paid" { checkpoints[worker.id] = WorkerPoint(parent: helper.id, usage: live[worker.id]!) }
        let rate = next.interval(since: baseline, cpus: 8, workers: checkpoints)
        check((rate != nil) == (condition == "clean"), "only a continuous launch can use the first-worker proof " + condition)
    }
    print("PASS L97 late first worker, one-poll proof, CPU bound, expiry, handoff and collection")
}

private func testLaunchFollowUp() {
    let tick = UInt64((1 / MachClock.secondsPerTick).rounded())
    for mode in ["busy", "quiet", "direct", "wake", "gap"] {
        let fake = FakeProcesses()
        fake.processes = [fakeRow(2, 1)]
        fake.counters = [2: fakeUsage(0)]
        var sampler = Sampler(source: fake, uid: 501, monitor: 99)
        _ = sampler.poll(clock: { tick })
        let start = 3 * tick / 2
        fake.processes += [fakeRow(3, 2, tty: false), fakeRow(4, mode == "direct" ? 2 : 3, tty: false)]
        fake.counters[3] = fakeUsage(0, start: start)
        let amount = mode == "quiet" ? 0 : tick / 16
        fake.counters[4] = fakeUsage(amount, start: start)
        _ = sampler.poll(clock: { 2 * tick })
        check(sampler.needsWorkerSamples, "normal membership change")
        sampler.observeWorkers()
        fake.counters[4] = fakeUsage(amount + tick / 200, start: start)
        let endpoint = mode == "gap" ? 6 * tick : 3 * tick
        let settling = sampler.poll(woke: mode == "wake", clock: { endpoint })
        check(sampler.needsWorkerSamples == (mode == "busy"), "only one busy nested launch gets a follow-up " + mode)
        if mode == "busy" {
            check(settling.total.cpuPercent == 0.5 && !settling.total.partialCPU, "extra checks do not raise CPU")
            sampler.observeWorkers()
        }
        _ = sampler.poll(clock: { endpoint + tick })
        check(!sampler.needsWorkerSamples, "follow-up never arms itself")
    }
    print("PASS L97 one follow-up for a busy nested launch, idle, direct, wake and gap controls")
}

private func testLaunchCrossCheck() {
    testLaunchFollowUp()
    testLateFirstLeaf()
    let tick = UInt64((1 / MachClock.secondsPerTick).rounded())
    for omitBoth in [false, true] {
        for condition in ["live", "old", "unavailable", "woke", "changed", "during"] {
            let fake = FakeProcesses()
            fake.processes = [fakeRow(2, 1)]
            fake.counters = [2: fakeUsage(0)]
            fake.supportsChildLists = condition != "unavailable"
            var sampler = Sampler(source: fake, uid: 501, monitor: 99)
            _ = sampler.poll(clock: { tick })
            fake.processes += [fakeRow(3, 2, tty: false), fakeRow(4, 3, tty: false)]
            let birth = condition == "old" ? tick / 2 : condition == "during" ? 2 * tick : 3 * tick / 2
            fake.counters[3] = fakeUsage(0, start: birth)
            fake.counters[4] = fakeUsage(0, start: birth)
            fake.omittedBranch = omitBoth ? [3, 4] : [4]
            if condition == "changed" {
                fake.recheck = { $0.id.pid == 4 ? fakeRow(4, 3, tty: false, start: 99) : $0 }
            }
            let launch = sampler.poll(woke: condition == "woke", clock: { 2 * tick })
            let seen = launch.sessions.first?.processes.contains { $0.pid == 4 } == true
            check(seen == (condition == "live"), "require a verified new child in the original interval")
            guard seen else { continue }
            fake.omittedBranch = []
            fake.counters[4] = fakeUsage(tick / 16, start: birth)
            check(sampler.poll(clock: { 3 * tick }).total.cpuPercent == 6.25, "retain the first live worker burst")
            fake.processes = [fakeRow(2, 1)]
            fake.counters = [2: fakeUsage(0, child: tick / 16)]
            check(sampler.poll(clock: { 4 * tick }).total.cpuPercent == 0, "no duplicate wait after a list omission")
        }
    }
    // A helper seen only by a checkpoint can still acquire a new
    // child before the next poll. Do not lose that child's baseline.
    let fake = FakeProcesses()
    fake.processes = [fakeRow(2, 1)]
    fake.supportsChildLists = true
    fake.counters = [2: fakeUsage(0)]
    var sampler = Sampler(source: fake, uid: 501, monitor: 99)
    _ = sampler.poll(clock: { tick })
    fake.counters[2] = fakeUsage(tick / 8)
    _ = sampler.poll(clock: { 2 * tick })
    fake.processes.append(fakeRow(3, 2, tty: false))
    fake.counters[3] = fakeUsage(0, start: 9 * tick / 4)
    sampler.observeWorkers()
    fake.processes.append(fakeRow(4, 3, tty: false))
    fake.counters[4] = fakeUsage(0, start: 5 * tick / 2)
    fake.omitted = 4
    fake.childLists = 0
    let sample = sampler.poll(clock: { 3 * tick })
    check(sample.sessions.first?.processes.count == 3 && fake.childLists == 2, "new helper seen between polls")
    fake.omitted = nil
    fake.childLists = 0
    _ = sampler.poll(clock: { 4 * tick })
    check(fake.childLists == 1, "skip established helpers during the launch check")
    print("PASS L97 missing worker and missing helper, old birth, unavailable list, wake, PID change and later start")
}

func testMissingListings() {
    testLaunchCrossCheck()
    for omissions in [2, 3] {
        let fake = FakeProcesses()
        fake.counters = [2: fakeUsage(0), 3: fakeUsage(0)]
        var sampler = Sampler(source: fake, uid: 501, monitor: 99)
        var time: UInt64 = 0
        func poll() -> Readings {
            time += 1000
            return sampler.poll(clock: { time }).total
        }
        _ = poll()
        fake.counters[3] = fakeUsage(800)
        check(poll().cpuPercent == 80, "original worker")
        fake.omitted = 3
        for _ in 0..<omissions {
            let gap = poll()
            check(gap.partialRAM && gap.ramBytes == 1024 && gap.cpuPercent == nil && gap.issues.contains(.changed),
                  "every omitted worker listing remains partial")
        }
        fake.omitted = nil
        check(poll().cpuPercent == nil && poll().cpuPercent == 0, "reappearing worker resets then recovers")
        fake.processes.removeLast()
        fake.counters[2] = fakeUsage(0, child: 800)
        let transfer = poll()
        check(transfer.cpuPercent == 0 && !transfer.partialCPU, "one transfer after repeated omissions")
        fake.counters[2] = fakeUsage(0, child: 840)
        check(poll().uncertainCPU == 4 && poll().cpuPercent == 0, "new job survives \(omissions) omissions")
    }
    let fake = FakeProcesses()
    fake.processes.append(fakeRow(5, 1))
    fake.paths[5] = "/opt/homebrew/bin/codex"
    fake.counters[5] = fakeUsage(0, ram: 20)
    var sampler = Sampler(source: fake, uid: 501, monitor: 99)
    var panel = Snapshot(capacity: .current, sessions: [])
    var time: UInt64 = 0
    func refresh() {
        time += 1000
        panel = sampler.poll(clock: { time }).keepingOrder(of: panel)
    }
    refresh()
    let root = fake.processes[0].id, second = fake.processes[2].id
    panel.swapPets(root, second)
    panel.setHidden(true, for: root)
    let tint = panel.hidden.first?.tint
    let scans = fake.scans
    fake.omitOnce = root.pid
    refresh()
    check(fake.scans == scans + 2 && panel.hidden.first?.id == root && panel.leftBehind.count == 0 &&
          panel.total.ramBytes == 2068 && !panel.total.partialRAM, "one retry can recover a skipped root immediately")
    fake.omitted = root.pid
    refresh()
    check(panel.sessions.map(\.id) == [second, root] && panel.hidden.first?.tint == tint && panel.leftBehind.count == 0 &&
          panel.total.partialRAM && panel.total.ramBytes == 20 && panel.hidden.first?.processes.isEmpty == true,
          "missing verified root keeps placement without stale values or false orphans")
    fake.omitted = nil
    refresh()
    check(panel.sessions.map(\.id) == [second, root] && panel.manuallyHidden.contains(root) &&
          panel.hidden.first?.readings.cpuPercent == nil && panel.total.ramBytes == 2068, "restore hidden root")
    fake.omitted = root.pid
    fake.processes.removeFirst()
    refresh()
    check(panel.sessions.map(\.id) == [second] && panel.manuallyHidden.isEmpty && panel.leftBehind.count == 1,
          "real root exit removes identity and leaves worker")
    fake.omitted = nil
    fake.processes.append(fakeRow(2, 1, start: 12))
    refresh()
    let replacement = fake.processes.last!.id
    panel.setHidden(true, for: replacement)
    fake.omitted = 2
    fake.processes[2] = fakeRow(2, 1, start: 13)
    refresh()
    check(panel.manuallyHidden.isEmpty && panel.sessions.map(\.id) == [second], "PID reuse cannot keep hidden identity")
    fake.omitted = nil
    refresh()
    fake.omitted = 2
    fake.paths[2] = "/tmp/claude"
    refresh()
    check(panel.sessions.map(\.id) == [second], "omitted executable must still qualify")
    for reused in [false, true] {
        let tree = FakeProcesses()
        tree.paths[3] = "/usr/local/bin/claude"
        tree.processes = [fakeRow(2, 1), fakeRow(3, 2, start: 10)]
        var monitor = Sampler(source: tree, uid: 501, monitor: 99)
        _ = monitor.poll(clock: { 1000 })
        tree.omitted = 3
        if reused { tree.processes[1] = fakeRow(3, 2, start: 20) }
        tree.processes += [fakeRow(4, 3, start: 30), fakeRow(5, 4, start: 40), fakeRow(6, 5, start: 50)]
        tree.counters[4] = fakeUsage(0)
        tree.counters[5] = fakeUsage(0)
        tree.counters[6] = fakeUsage(0, ram: 197 << 20)
        let incomplete = monitor.poll(clock: { 2000 })
        check(incomplete.sessions.count == 1 && incomplete.total.partialRAM == !reused,
              "recover only a verified parent link and mark that sample partial")
        tree.omitted = nil
        tree.processes = [fakeRow(2, 1), fakeRow(6, 1, start: 50)]
        let detached = monitor.poll(clock: { 3000 })
        check(detached.total.ramBytes == (reused ? 1024 : (197 << 20) + 1024) && detached.leftBehind.count == 0,
              "new daemon survives a parent list omission but cannot inherit a reused PID")
    }
    let chain = FakeProcesses()
    chain.processes = [fakeRow(2, 1)]
    var recovery = Sampler(source: chain, uid: 501, monitor: 99)
    _ = recovery.poll(clock: { 1000 })
    chain.failed = true
    _ = recovery.poll(clock: { 2000 })
    chain.failed = false
    chain.processes += [fakeRow(3, 2, start: 10), fakeRow(4, 3, start: 20)]
    chain.counters[3] = fakeUsage(0, ram: 12 << 20)
    chain.counters[4] = fakeUsage(0, ram: 28 << 20)
    chain.omitted = 3
    let linked = recovery.poll(clock: { 3000 })
    check(linked.total.ramBytes == (40 << 20) + 1024 && linked.total.partialRAM,
          "new child points to a skipped launcher under a verified session after a failed scan")
    chain.omitted = nil
    let full = recovery.poll(clock: { 4000 })
    check(full.total.ramBytes == linked.total.ramBytes && !full.total.partialRAM,
          "next complete listing clears the warning without duplicating either worker")
    print("PASS new daemon beneath an omitted nested CLI, launcher exit, PID reuse and skipped new parent")
    print("PASS repeated omissions, partial RAM, restored accounting, hidden order, exits, PID reuse and eligibility")
}

func testLateCredit() {
    let root = fakeRow(2, 1), worker = fakeRow(3, 2), branch = fakeRow(4, 2), leaf = fakeRow(5, 4)
    let initial = [root, worker, branch, leaf]
    var baseline: Counters?
    var time: UInt64 = 0
    func measure(_ values: [Usage], _ rows: [ProcessRow], reset: Bool = false,
                 issues: Set<Issue> = []) -> Readings {
        time += 1000
        let usage = Dictionary(uniqueKeysWithValues: zip(rows.map(\.id), values))
        let tree = RootTree(root: root, agent: .claude, members: rows)
        let sample = TreeSample(tree: tree, time: time, usage: usage, issues: issues)
        let (readings, lines, next, observed) = sample.evaluate(previous: baseline, cpus: 8, reset: reset)
        baseline = next
        if let cpu = readings.cpuPercent {
            check(cpu == observed + readings.uncertainCPU && lines.reduce(0.0) { $0 + ($1.cpuPercent ?? 0) } <= observed + 1e-9,
                  "live CPU is never suppressed or counted twice")
        }
        return readings
    }
    _ = measure([fakeUsage(0), fakeUsage(5000)], [root, worker])
    let dip = measure([fakeUsage(20)], [root])
    check(dip.cpuPercent == 2 && dip.partialCPU && dip.issues.contains(.waiting), "large dip preserves real work")
    let partial = measure([fakeUsage(40, child: 1800)], [root])
    check(partial.cpuPercent == 2 && baseline?.pending[root.id] == 3200, "partial credit over multiple polls")
    let recovered = measure([fakeUsage(60, child: 5000)], [root])
    check(recovered.cpuPercent == 2 && !recovered.partialCPU && !recovered.approximate, "no phantom 502 percent")
    let real = measure([fakeUsage(5360, child: 5000)], [root])
    check(real.cpuPercent == 530 && !real.approximate, "real multicore CPU stays visible")
    let burst = measure([fakeUsage(5380, child: 5050)], [root])
    check(burst.cpuPercent == 7 && burst.uncertainCPU == 5 && Format.explanation(burst).contains("2% CPU observed"),
          "only unobserved credit has uncertain timing")
    let tooLate = measure([fakeUsage(5400, child: 15050)], [root])
    check(tooLate.cpuPercent == 2 && tooLate.partialCPU && tooLate.unplacedCPUSeconds > 0 &&
          Format.explanation(tooLate).contains("Excluded"), "over-capacity credit cannot erase direct work")

    baseline = nil
    _ = measure([fakeUsage(0), fakeUsage(100), fakeUsage(150, child: 60), fakeUsage(200)], initial)
    let sibling = measure([fakeUsage(10, child: 150), fakeUsage(160, child: 60)], [root, branch])
    check(sibling.cpuPercent == 7 && sibling.uncertainCPU == 5 && baseline?.pending[branch.id] == 200,
          "sibling excess does not pay another parent's balance")
    let nested = measure([fakeUsage(20, child: 570)], [root])
    check(nested.cpuPercent == 1 && !nested.partialCPU, "outstanding grandchild transfer follows parent")
    baseline = nil
    _ = measure([fakeUsage(0), fakeUsage(20), fakeUsage(150, child: 60), fakeUsage(200)], initial)
    let simultaneous = measure([fakeUsage(0, child: 430)], [root])
    check(simultaneous.cpuPercent == 0 && !simultaneous.partialCPU, "simultaneous exits include previous child totals once")
    for wake in [true, false] {
        baseline = nil
        _ = measure([fakeUsage(0), fakeUsage(5000)], [root, worker])
        let gap = measure([fakeUsage(20)], [root], reset: wake, issues: wake ? [] : [.changed])
        check(wake ? gap.cpuPercent == nil : gap.cpuPercent == 2 && gap.partialCPU && gap.issues.contains(.directOnly),
              "wake suppresses rates, churn preserves verified direct CPU")
        if !wake { check(measure([fakeUsage(20)], [root]).cpuPercent == nil, "rebaseline after interrupted scan") }
        let settled = measure([fakeUsage(40, child: 5000)], [root])
        check(settled.cpuPercent == 2 && !settled.partialCPU, "no resurrection across wake or interrupted scans")
    }
    print("PASS multisecond and partial credit, nested transfers, real bursts, capacity, gaps and numeric timing")
}

func testWorkerObservations() {
    let fake = FakeProcesses()
    let root = fakeRow(2, 1)
    fake.processes = [root]
    fake.counters = [2: fakeUsage(0)]
    var sampler = Sampler(source: fake, uid: 501, monitor: 99)
    func poll(_ tick: UInt64, wake: Bool = false) -> Snapshot {
        sampler.poll(woke: wake, clock: { tick })
    }
    _ = poll(1000)
    _ = poll(2000)
    let scans = fake.scans
    sampler.observeWorkers()
    check(!sampler.needsWorkerSamples && scans == fake.scans, "no extra scans when quiet")
    fake.counters[2] = fakeUsage(20)
    _ = poll(3000)
    check(sampler.needsWorkerSamples, "busy baseline enables checkpoints")
    var coarse = sampler
    fake.processes += [fakeRow(3, 2), fakeRow(4, 2, uid: 502), fakeRow(5, 1), fakeRow(99, 2)]
    fake.counters[3] = fakeUsage(60, start: 3050)
    fake.calls = []
    sampler.observeWorkers()
    fake.counters[3] = fakeUsage(250, start: 3050)
    fake.supportsChildLists = true
    let fullScans = fake.scans
    sampler.observeWorkers()
    check(fake.calls == [3, 3] && fake.scans == fullScans && fake.childLists == 2,
          "targeted checkpoints read only verified workers and skip full process scans")
    fake.processes = [root]
    fake.counters[2] = fakeUsage(20, child: 300)
    let quick = poll(4000)
    let slow = coarse.poll(clock: { 4000 })
    check(quick.total.cpuPercent == 30 && quick.total.uncertainCPU == 5 && slow.total.cpuPercent == 30 &&
          slow.total.uncertainCPU == 30, "two checkpoints confirm 250ms of 300ms with unchanged total")
    check(quick.sessions[0].state == .active && slow.sessions[0].state != .active, "only directly sampled work can start a hop")
    check(poll(5000).total.cpuPercent == 0 && !sampler.needsWorkerSamples, "checkpoint state cleared after one poll")

    fake.counters[2] = fakeUsage(50, child: 300)
    _ = poll(6000)
    fake.processes.append(fakeRow(3, 2, start: 20))
    fake.counters[3] = fakeUsage(150, start: 6010)
    sampler.observeWorkers()
    fake.counters[3] = fakeUsage(250, start: 6010)
    let survived = poll(7000)
    check(survived.total.cpuPercent == 25 && !survived.total.approximate, "live worker counted only at endpoint")
    fake.counters[3] = fakeUsage(400, start: 6010)
    sampler.observeWorkers()
    fake.processes = [root]
    let missing = poll(8000)
    check(missing.total.cpuPercent == 15 && missing.total.partialCPU, "last observed CPU survives missing reaping")
    fake.counters[2] = fakeUsage(50, child: 750)
    check(poll(9000).total.uncertainCPU == 5, "only unobserved tail remains when parent catches up")
    fake.processes.append(fakeRow(3, 2, start: 30))
    fake.counters[3] = fakeUsage(5000, start: 1000)
    sampler.observeWorkers()
    fake.processes = [root]
    check(poll(10000).total.cpuPercent == 0, "ignore old lifetime at supplemental checkpoint")
    fake.processes.append(fakeRow(3, 2, start: 40))
    fake.counters[3] = fakeUsage(150, start: 10100)
    _ = poll(11000)
    fake.omitted = 3
    check(poll(12000).total.issues.contains(.changed), "missing list entry is still readable")
    fake.omitted = nil
    check(poll(13000).total.cpuPercent == nil, "returning worker starts a fresh rate")
    fake.processes = [root]
    fake.counters[2] = fakeUsage(50, child: 900)
    let returned = poll(14000)
    check(returned.total.cpuPercent == 0 && !returned.total.partialCPU, "one transfer after temporary omission")
    fake.counters[2] = fakeUsage(90, child: 900)
    _ = poll(15000)
    fake.processes.append(fakeRow(3, 2, start: 50))
    fake.counters[3] = fakeUsage(40, start: 15100)
    sampler.observeWorkers()
    fake.processes[1] = fakeRow(3, 1, start: 50)
    let detached = poll(16000)
    check(detached.total.cpuPercent == 4 && detached.sessions[0].processes.last?.detached == true,
          "checkpoint retains an observed worker that detached before the full poll")
    fake.processes = [root]
    let gone = poll(17000)
    check(!gone.total.partialCPU && gone.total.cpuPercent == 0, "detached exits do not burden the old parent")
    fake.counters[2] = fakeUsage(130, child: 900)
    _ = poll(18000)
    for i in 3...24 {
        fake.processes.append(fakeRow(Int32(i), Int32(i - 1), start: UInt64(i + 100)))
        fake.counters[i] = fakeUsage(i == 24 ? 80 : 0, start: 18100)
    }
    let previousScans = fake.scans
    fake.childLists = 0
    sampler.observeWorkers()
    check(fake.scans == previousScans + 1 && fake.childLists == 16, "one fallback scan for deep trees")
    fake.processes = [root]
    fake.counters[2] = fakeUsage(130, child: 980)
    let nested = poll(19000)
    check(nested.total.cpuPercent == 8 && !nested.total.approximate && !nested.total.partialCPU,
          "fallback still catches short-lived nested work exactly once")
    print("PASS busy-only checkpoints, direct CPU for exited workers, no duplication and verified boundaries")
}

private func testUnresolvedWorker() {
    let second = UInt64((1 / MachClock.secondsPerTick).rounded())
    let root = fakeRow(2, 1, start: 2)
    let worker = fakeRow(3, 2, tty: false, start: 3)
    for mode in ["missing", "exit", "sealed", "reuse", "detach", "observed"] {
        let source = FakeProcesses()
        source.processes = [root, worker]
        var sampler = Sampler(source: source, uid: 501, monitor: 99)
        var now: UInt64 = 0
        var work: UInt64 = 0
        func poll(busy: Bool = false) -> Session {
            now += second
            if busy { work += second / 4 }
            // Leave a small but measurable direct rate on the launcher.
            source.counters[2] = fakeUsage(now / 2000, ram: 100, start: 2)
            var usage = fakeUsage(work, ram: 64 << 20, start: 3)
            usage.exitTicks = 0
            source.counters[3] = usage
            if busy {
                switch mode {
                case "missing":
                    source.omitted = 3
                    source.recheck = { $0.id == worker.id ? nil : $0 }
                case "exit", "sealed":
                    source.processes = [root]
                    source.counters[3] = nil
                    if mode == "sealed" {
                        usage.exitTicks = now - second / 2
                        source.counters[3] = usage
                    }
                case "reuse":
                    source.processes = [root, fakeRow(3, 1, start: 33)]
                    source.counters[3] = fakeUsage(0, start: 33)
                case "detach": source.processes = [root, fakeRow(3, 1, tty: false, start: 3)]
                default: break
                }
            }
            let snapshot = sampler.poll(clock: { now })
            let pet = snapshot.sessions[0]
            check(snapshot.total.partialRAM == pet.readings.partialRAM, "L148 total agrees with the pet")
            return pet
        }
        for _ in 0..<20 { _ = poll() }
        check(poll().state == .quiet, "L148 initially quiet")
        for _ in 0..<13 {
            let pet = poll(busy: true)
            let r = pet.readings
            if mode == "missing" {
                check(pet.state == .neutral && r.partialRAM && r.partialCPU && r.ramBytes == 100 &&
                      pet.processes.map(\.pid) == [2] && Format.reading(r, metric: .ram).hasSuffix("*") &&
                      Format.inspectorWarning(r).contains(Issue.missingWorker.rawValue) &&
                      Format.explanation(r).contains(Issue.missingWorker.rawValue),
                      "L148 uncertain worker cannot support sleep, activity or cached RAM")
            } else {
                check(!r.partialRAM && !r.issues.contains(.missingWorker), "L148 no false RAM gap after " + mode)
            }
        }
        if mode == "missing" {
            source.omitted = nil
            source.recheck = nil
            let resumed = poll()
            check(resumed.readings.ramBytes == (64 << 20) + 100 && !resumed.readings.partialRAM,
                  "L148 recover the known worker on the first healthy sample")
        } else if mode == "observed" || mode == "detach" {
            check(poll(busy: true).state == .active, "L148 confirmed work wakes the pet in " + mode)
        }
    }
    print("PASS L148 unresolved worker, neutral state, RAM warning, recovery, real exit, PID reuse and detachment")
}

func testQuietWorkers() {
    testUnresolvedWorker()
    let fake = FakeProcesses()
    fake.counters[2] = fakeUsage(0)
    let ticks = UInt64((1 / MachClock.secondsPerTick).rounded())
    let capacity = Capacity(physicalMemoryBytes: 16 << 30, activeLogicalCPUs: 10)
    var sampler = Sampler(source: fake, uid: 501, monitor: 99)
    var mode = PanelMode()
    var panel = Snapshot(capacity: capacity, sessions: [])
    var time: UInt64 = 0
    var sleep: UInt64 = 0
    var worker: UInt64 = 0
    func poll(_ busy: Bool = false, wokeAfter: UInt64 = 0) -> Session {
        time += ticks
        sleep += wokeAfter * ticks
        if busy { worker += ticks / 2 }
        fake.counters[3] = fakeUsage(worker)
        let current = sampler.poll(capacity: capacity, woke: wokeAfter > 0,
                                   activityTime: time + sleep, clock: { time })
        panel = current.keepingOrder(of: panel)
        mode.received(panel, hasDemo: false)
        check(panel.pollSeconds == 1 && panel.sessions.count == 1, "worker belongs to one pet")
        return panel.sessions[0]
    }
    _ = poll()
    mode.hide()
    for _ in 1...40 {
        let pet = poll(true)
        check(pet.readings.cpuPercent == 50 && pet.top(.cpu).first?.pid == 3, "child on one logical CPU")
        check(mode.visible(live: panel, example: nil) == nil, "panel hidden during work")
    }
    check(panel.sessions[0].state == .active, "child-only work keeps parent hopping")
    for _ in 1...30 { _ = poll() }
    mode.show()
    let shown = mode.visible(live: panel, example: nil)
    check(shown?.sessions.first?.state == .recentlyQuiet, "hidden-session timing")
    check(poll(wokeAfter: 8).state == .neutral, "wait for wake baseline")
    let restored = poll()
    check(restored.state == .recentlyQuiet && !restored.enteredRecentlyQuiet, "short wake restores still")
    _ = poll(wokeAfter: 180)
    check(poll().state != .recentlyQuiet, "long wake includes sleep in expiry")
    print("PASS Recently quiet child-only activity, hidden sampling and separate CPU and sleep clocks")
}

func testServerFooter(art: Artwork) {
    let fake = FakeProcesses()
    let cli = fakeRow(2, 1, name: "codex")
    let daemon = fakeRow(4, 1, tty: false, name: "codex")
    let helper = fakeRow(6, 4, tty: false, name: "codex-code-mode-host")
    let worker = fakeRow(7, 6, tty: false, name: "python")
    let bin = FileManager.default.homeDirectoryForCurrentUser.path +
        "/.codex/packages/app-server-daemon/releases/0.180.0-aarch64-apple-darwin/bin/"
    fake.processes = [cli, daemon, helper]
    fake.paths = [2: "/opt/homebrew/bin/codex", 3: "/opt/homebrew/bin/codex",
                  4: bin + "codex", 6: bin + helper.name, 7: "/usr/bin/python"]
    fake.directories = [2: "/private/tmp", 3: "/project/doc", 6: "/private/tmp", 7: "/private/tmp"]
    fake.server = daemon.id
    let second = UInt64((1 / MachClock.secondsPerTick).rounded())
    var time: UInt64 = 0
    var sampler = Sampler(source: fake, uid: 501, monitor: 99)
    var workerTicks: UInt64 = 0
    func poll(running: Bool = false) -> Snapshot {
        time += second
        if running { workerTicks += second / 2 }
        // Server and helper stay busy even when the terminal client is idle.
        fake.counters = [2: fakeUsage(0, ram: 27 << 20), 3: fakeUsage(0, ram: 12 << 20),
                         4: fakeUsage(time/4, ram: 807 << 20), 6: fakeUsage(time/4, ram: 20 << 20),
                         7: fakeUsage(workerTicks, ram: 300 << 20, start: 60 * second)]
        let shot = sampler.poll(inspecting: cli.id, clock: { time })
        let footer = shot.serverNote!
        check(footer.readings.ramBytes == 827 << 20 && footer.processes.map(\.pid).sorted() == [4, 6],
              "server and its recognized helper stay together even with a matching folder")
        check(shot.sharedFootnote == nil && shot.sessions.allSatisfy {
            !$0.processes.contains { $0.pid == 4 || $0.pid == 6 }
        }, "runtime never belongs to a terminal or the unmatched worker line")
        check(shot.total.ramBytes == shot.sessions.reduce(footer.readings.ramBytes!) { $0 + $1.readings.ramBytes! },
              "server counts once")
        return shot
    }
    for _ in 1...59 { _ = poll() }
    let solo = poll()
    let pet = solo.sessions[0]
    check(pet.readings.ramBytes == 27 << 20 && solo.total.ramBytes == 854 << 20 &&
          solo.estimate(for: pet) == nil && pet.state == .quiet, "a busy daemon cannot wake or swell tmp")
    check(pet.readings.cpuPercent == 0 && solo.serverNote?.readings.cpuPercent == 50 &&
          solo.total.cpuPercent == 50, "CPU attribution agrees with the header")
    for metric in Metric.allCases {
        let summary = PetSummary(pet, in: solo, metric: metric, single: true)
        check(summary.reading == (metric == .ram ? "27 MiB" : "0%") &&
              summary.separateTotal == (metric == .ram ? "854 MiB" : "50%"),
              "pill separates terminal reading and combined total")
        let grid = solo.layout(art: art, metric: metric)
        let plain = Snapshot(capacity: solo.capacity, sessions: [pet]).layout(art: art, metric: metric)
        check(grid.cells == plain.cells && grid.top == 0 && grid.bottom == 26, "footer never changes pet size or local grid")
    }
    fake.processes.append(worker)
    for _ in 1...5 { _ = poll(running: true) }
    let work = poll(running: true)
    let busy = work.sessions[0]
    check(busy.state == .active && busy.readings.ramBytes == 327 << 20 && busy.readings.cpuPercent == 50 &&
          work.total.cpuPercent == 100, "the command, even under a helper, still belongs to the sole pet")
    fake.processes.append(fakeRow(3, 1))
    let pair = poll(running: true)
    for snap in [work, pair] {
        let item = snap.sessions[0]
        let single = snap.sessions.count == 1
        let estimate = snap.estimate(for: item)
        check(estimate?.symbol == (single ? "terminal" : "folder") &&
              estimate?.rowLabel == (single ? "Only terminal" : "Folder match") &&
              snap.scope(of: item) == estimate?.explanation, "icon and inspector describe the same assignment")
        for metric in Metric.allCases {
            check(item.top(metric).first?.pid == worker.id.pid && item.top(metric).first?.viaServer == true,
                  "RAM and CPU inspector identify the same worker")
        }
    }
    fake.processes.removeLast()
    var paused = work
    for _ in 1...30 { paused = poll() }
    check(paused.sessions[0].state == .recentlyQuiet && paused.serverNote?.readings.cpuPercent == 50,
          "ongoing server activity cannot delay a qualified terminal sparkle")
    var hidden = paused
    hidden.setHidden(true, for: cli.id)
    check(hidden.visible.isEmpty && hidden.hiddenTotal.ramBytes == 327 << 20 &&
          hidden.total.ramBytes == 1154 << 20 && hidden.serverNote != nil, "server stays separate when all pets hidden")
    print("PASS 27 MiB terminal, 827 MiB server, worker ownership, per-pet CPU, inspector labels and sparkle isolation")
}

func testGroupRecovery() {
    let root = fakeRow(2, 1, start: 10)
    var leader = fakeRow(3, 2, start: 20)
    leader.group = 3
    var job = fakeRow(4, 1, tty: false, start: 30)
    job.group = 3
    let child = fakeRow(5, 4, start: 40)
    let source = FakeProcesses()
    source.processes = [root, leader]
    source.counters = [2: fakeUsage(0), 3: fakeUsage(0), 4: fakeUsage(300, ram: 65 << 20, start: 1200),
                       5: fakeUsage(20, start: 1250)]
    var sampler = Sampler(source: source, uid: 501, monitor: 99)
    _ = sampler.poll(clock: { 1000 })
    source.processes += [child, job]
    let launch = sampler.poll(clock: { 2000 })
    check(launch.sessions[0].processes.filter { $0.viaGroup == true }.map(\.pid) == [4,5] &&
          launch.total.ramBytes == (65 << 20) + 3072 && launch.total.cpuPercent == 32 &&
          launch.scope(of: launch.sessions[0])?.contains("process group") == true,
          "missing launcher recovered by current group leader, including descendants exactly once")
    source.processes = [root, child, job]
    source.counters[4] = fakeUsage(1200, ram: 65 << 20, start: 1200)
    let after = sampler.poll(clock: { 3000 })
    check(after.total.cpuPercent == 90 && after.sessions[0].hasGroupMatch, "keep matched identity after leader exits")
    source.processes = [child, job]
    check(sampler.poll(clock: { 4000 }).leftBehind.count == 2, "known group goes to left behind")

    for mode in ["gone","wrong user","older","shared","reused","not orphan","monitor","independent"] {
        var rows = [root, leader, job]
        var paths = source.paths
        switch mode {
        case "gone": rows.remove(at: 1)
        case "wrong user": rows[2] = fakeRow(4, 1, uid: 502, start: 30); rows[2].group = 3
        case "older": rows[2] = fakeRow(4, 1, start: 19); rows[2].group = 3
        case "shared":
            var other = fakeRow(6, 1, start: 11)
            other.group = 3
            rows.append(other)
            paths[6] = "/usr/local/bin/codex"
        case "reused": rows[1] = fakeRow(3, 2, start: 31); rows[1].group = 3
        case "not orphan": rows[2] = fakeRow(4, 27, start: 30); rows[2].group = 3
        case "independent": rows[2] = fakeRow(4, 1, start: 30); rows[2].group = 3; paths[4] = "/usr/local/bin/codex"
        default: break
        }
        let monitor: Int32 = mode == "monitor" ? 4 : 99
        let trees = Discovery.trees(rows, uid: 501, monitor: monitor, paths: Executables(), executable: { paths[$0] })
        let result = Attribution(trees: trees, rows: rows, previous: [:], uid: 501, monitor: monitor)
        check(result.groupMatches.isEmpty && result.trees[0].members.allSatisfy { $0.id.pid != 4 },
              "no group inference for \(mode)")
    }
    let live = [root, leader, job]
    let trees = Discovery.trees(live, uid: 501, monitor: 99, paths: Executables(), executable: source.executable)
    for vanished in [leader, root, job] {
        let result = Attribution(trees: trees, rows: live, previous: [:], uid: 501, monitor: 99,
                                 stillPresent: { $0 != vanished.id.pid })
        check(result.groupMatches.isEmpty, "no inference after a mid-read identity change")
    }
    for competitor in [false, true] {
        let fake = FakeProcesses()
        var head = fakeRow(2, 9, start: 10)
        head.group = 2
        var neighbor = fakeRow(3, 9, start: 20)
        neighbor.group = 2
        if competitor { fake.paths[3] = "/usr/local/bin/codex" }
        fake.processes = [head, neighbor]
        var sample = Sampler(source: fake, uid: 501, monitor: 99)
        _ = sample.poll(clock: { 1000 })
        var orphan = fakeRow(competitor ? 4 : 3, 1, start: competitor ? 30 : 20)
        orphan.group = 2
        fake.processes = [head, orphan]
        fake.counters[4] = fakeUsage(100)
        let result = sample.poll(clock: { 2000 })
        check(result.sessions.count == 1 && result.total.ramBytes == 1024 &&
              !result.sessions[0].hasGroupMatch, "shared leadership remains unsafe after shell or second root exits")
    }
    for nested in [false, true] {
        let fake = FakeProcesses()
        fake.paths[5] = "/usr/local/bin/codex"
        let branch = [fakeRow(4, 3), fakeRow(5, 4), fakeRow(6, 5)]
        fake.counters.merge([4: fakeUsage(0), 5: fakeUsage(0), 6: fakeUsage(0)]) { a, _ in a }
        if nested { fake.processes += branch }
        var sample = Sampler(source: fake, uid: 501, monitor: 99)
        _ = sample.poll(clock: { 1000 })
        fake.processes = [fakeRow(2, 1), fakeRow(3, 1)]
        if nested { fake.processes += branch }
        _ = sample.poll(clock: { 2000 })
        if !nested { fake.processes += branch }
        sample.observeWorkers()
        let live = sample.poll(clock: { 3000 })
        check(live.sessions.count == (nested ? 1 : 2), "only a new CLI in the detached terminal is independent")
        fake.processes.removeFirst()
        let after = sample.poll(clock: { 4000 })
        check(after.sessions.count == (nested ? 0 : 1) && after.leftBehind.count == (nested ? 4 : 2),
              "the independent agent and worker survive the first session exit")
    }
    print("PASS detached terminal, known nested CLI, pipeline neighbor and shared group after one agent exits")
    print("PASS process-group estimates, persistence, branching and eight unsafe alternatives")
}

func testTerminalPromotion() {
    // Child 4 is already running when launcher 3 detaches. Child 5
    // receives its terminal later and starts as a shell under the same PID.
    enum Case: CaseIterable {
        case shell, checkpoint, blind, worker, collected, skipped, beforeExit, afterExit, gap, terminalLoss
        case preTerminal, secondExec, launcherWait, pending
    }
    let second = UInt64((1 / MachClock.secondsPerTick).rounded())
    let ms = second / 1000
    let machine = Capacity(physicalMemoryBytes: 16 << 30, activeLogicalCPUs: 8)
    for mode in Case.allCases {
        for reversed in [false, true] {
            let source = FakeProcesses()
            let client = reversed ? "/usr/local/bin/codex" : "/opt/homebrew/bin/claude"
            source.paths[4] = client
            source.directories[5] = "/project/own-label"
            source.supportsChildLists = reversed
            var sampler = Sampler(source: source, uid: 501, monitor: 99)
            let gone = mode == .beforeExit || mode == .afterExit
            let exits = mode == .collected || mode == .pending
            let ready: UInt64 = mode == .checkpoint ? 12 : 13
            let start: UInt64 = mode == .gap ? 16 : mode == .terminalLoss ? 14 : ready
            let exit: UInt64 = mode == .beforeExit ? 12 : mode == .afterExit ? 13 : start + 2
            func arrange(_ time: UInt64, verified: Bool) {
                var rows: [ProcessRow] = []
                source.counters.removeAll()
                func add(_ pid: Int32, _ parent: Int32, _ start: UInt64, _ own: UInt64 = 0,
                         tty: Bool = false, wait: UInt64 = 0) {
                    rows.append(fakeRow(pid, parent, tty: tty, start: start))
                    source.counters[Int(pid)] = fakeUsage(own * ms, child: wait * ms,
                                                         ram: UInt64(pid) << 20, start: start)
                }
                if time < exit || mode == .secondExec {
                    add(2, 1, second, (time - 10) * 100, tty: true)
                }
                add(3, time == 10 ? 2 : 1, 2 * second)
                add(4, 3, 3 * second, tty: true)
                if time >= 12 {
                    let born = 11 * second + 250 * ms
                    let collected = mode == .collected && verified || mode == .pending && time >= 14
                    add(5, 3, born, 20 + (time - 12) * 130, tty: verified || mode != .preTerminal,
                        wait: collected ? 50 : 0)
                    source.paths[5] = verified ? client : mode == .blind ? nil : "/bin/zsh"
                    if mode == .worker || (exits && !verified) || (mode == .skipped && verified) {
                        add(6, 5, born + 200 * ms, 50 + (time - 12) * 70)
                    } else if mode == .pending && time == 13 {
                        // The worker disappeared from the list. Collection
                        // isn't confirmed until the following full poll.
                        source.counters[6] = fakeUsage(50 * ms, start: born + 200 * ms)
                    }
                }
                source.processes = reversed ? rows.reversed() : rows
            }
            func read(_ time: UInt64, verified: Bool = false) -> Snapshot {
                arrange(time, verified: verified)
                return sampler.poll(capacity: machine, clock: { time * second })
            }
            _ = read(10)
            _ = read(11)
            check(sampler.needsWorkerSamples, "active detached terminal fixture")
            arrange(12, verified: false)
            if mode == .checkpoint { sampler.observeWorkers() }
            if ready > 12 { _ = read(12) }
            if mode == .terminalLoss {
                source.recheck = { row in
                    row.id.pid == 5 ? fakeRow(5, 3, tty: false, start: row.id.start) : row
                }
                let uncertain = read(13, verified: true)
                check(uncertain.sessions.count == 1, "missing terminal confirmation blocks promotion")
                source.recheck = nil
            }
            let promoted = read(start, verified: true)
            let session = promoted.sessions.first { $0.id.pid == 5 }
            check(session?.name == "own-label", "new terminal gets its own working folder label")
            let hasWorker = mode == .worker || mode == .skipped
            check(session?.readings.ramBytes == (hasWorker ? 11 : 5) << 20,
                  "promoted terminal owns exactly its subtree: \(mode)")
            check(!promoted.sessions.contains { $0.id.pid == 4 }, "original nested client stays nested")
            let pids = promoted.sessions.flatMap(\.processes).map(\.pid) + promoted.leftBehind.processes.map(\.pid)
            check(pids.sorted() == source.processes.map(\.id.pid).sorted(), "disjoint ownership: \(mode)")
            if mode == .gap {
                check(session?.readings.cpuPercent == nil, "no rate across an extended gap")
            } else if !gone && mode != .checkpoint && mode != .terminalLoss {
                let expected = mode == .worker ? 20.0 : 13.0
                check(abs((session?.readings.cpuPercent ?? -1) - expected) < 0.001 &&
                      abs((promoted.total.cpuPercent ?? -1) - expected - 10) < 0.001,
                      "preserve verified CPU once during handoff: \(mode)")
                check(session?.readings.partialCPU == (mode == .skipped || mode == .pending),
                      "unknown child lifetime or unresolved wait stays partial")
            }
            if mode == .secondExec {
                check(read(start + 1).sessions.count == 1, "returning to a shell removes the pet")
                let again = read(start + 2, verified: true)
                check(again.sessions.count == 2 && abs((again.total.cpuPercent ?? -1) - 23) < 0.001,
                      "a second verified exec on the same terminal gets one fresh handoff")
                continue
            }
            if mode == .launcherWait {
                arrange(start + 1, verified: true)
                source.processes.removeAll { $0.id.pid == 5 }
                source.counters[5] = nil
                source.counters[3] = fakeUsage(0, child: 150 * ms, start: 2 * second)
                let waited = sampler.poll(capacity: machine, clock: { (start + 1) * second })
                check(abs((waited.total.cpuPercent ?? -1) - 10) < 0.001,
                      "launcher collecting a promoted client cannot charge it again")
                continue
            }
            let next = read(start + 1, verified: true)
            let rate = next.sessions.first { $0.id.pid == 5 }?.readings.cpuPercent ?? -1
            check(abs(rate - (hasWorker ? 20 : 13)) < 0.001, "post-handoff rate: \(mode)")
            let after = read(start + 2, verified: true)
            check(after.sessions.map(\.id.pid) == [5] && after.leftBehind.processes.map(\.pid).sorted() == [3, 4],
                  "only earlier nested clients stay behind: \(mode)")
        }
    }
    print("PASS detached terminal promotion, identity recheck, CPU and worker transfer across owner exit")
}

private func testInterruptedCredit() {
    let tick = UInt64((1 / MachClock.secondsPerTick).rounded())
    let capacity = Capacity(physicalMemoryBytes: 16 << 30, activeLogicalCPUs: 8)
    let root = fakeRow(2, 1, start: 1), peer = fakeRow(3, 2, tty: false, start: 2)
    let shell = fakeRow(4, 2, tty: false, start: 3, name: "codex")
    let leaf = fakeRow(5, 4, tty: false, start: 4)
    let born = tick + tick / 2
    let source = FakeProcesses()
    var sampler = Sampler(source: source, uid: 501, monitor: 99)
    var now: UInt64 = 0
    func read(after seconds: UInt64 = 1, woke: Bool = false) -> Readings {
        now += seconds * tick
        return sampler.poll(capacity: capacity, woke: woke, clock: { now }).total
    }
    func start(_ rows: [ProcessRow] = []) {
        now = 0
        sampler = Sampler(source: source, uid: 501, monitor: 99)
        source.paths = [2: "/opt/homebrew/bin/claude"]
        source.processes = [root, peer] + rows
        source.counters = [2: fakeUsage(0), 3: fakeUsage(0)]
        source.server = nil
    }
    // A newly born shell may be identifiable even when its counters
    // never become readable. Its worker can still earn two payments.
    for readable in [true, false] {
        for together in [true, false] {
            start()
            _ = read()
            source.processes += [shell, leaf]
            source.counters[3] = nil
            if readable { source.counters[4] = fakeUsage(0, start: born) }
            source.counters[5] = fakeUsage(tick / 8, start: born)
            let first = read()
            check(first.cpuPercent == 12.5 && first.partialCPU, "new worker paid on first partial observation")
            source.counters[5] = fakeUsage(3 * tick / 8, start: born)
            check(read().cpuPercent == 25, "partial credits are incremental")
            source.processes.removeLast()
            source.counters[5] = nil
            if !together {
                if readable { source.counters[4] = fakeUsage(0, child: 3 * tick / 8, start: born) }
                check((read().cpuPercent ?? 0) == 0, "retiring a partial worker makes no new payment")
            }
            source.processes.removeLast()
            source.counters[4] = nil
            source.counters[3] = fakeUsage(0)
            source.counters[2] = fakeUsage(tick / 4, child: tick / 2)
            let wait = read()
            check(wait.cpuPercent == 37.5 && wait.observedCPU == 25 && wait.uncertainCPU == 12.5 &&
                  wait.partialCPU && wait.issues.contains(.recovered) && wait.unplacedCPUSeconds == 0,
                  "count only unpaid tail through shell (readable \(readable), simultaneous \(together))")
            source.counters[2] = fakeUsage(tick / 4, child: 5 * tick / 8)
            check(read().cpuPercent == 12.5, "interrupted worker leaves no balance against the next job")
        }
    }

    // A previously measured worker is collected on the same poll as an
    // independent job. An earlier wait is already visible on the parent.
    for job in [UInt64(0), tick / 32] {
        start([shell])
        source.counters[4] = fakeUsage(tick / 4)
        _ = read()
        source.counters[3] = nil
        source.counters[2] = fakeUsage(0, child: tick / 8)
        for _ in 0..<30 { _ = read() }
        source.counters[3] = fakeUsage(5 * tick)
        source.processes.removeLast()
        source.counters[4] = nil
        source.counters[2] = fakeUsage(tick / 16, child: 3 * tick / 8 + job)
        let result = read()
        check(result.observedCPU == 6.25 && result.uncertainCPU == (job == 0 ? 0 : 3.125) &&
              abs(result.unplacedCPUSeconds - 5.125) < 0.000001 && result.partialCPU,
              "older work never borrows time from a later collection")
        check(read().cpuPercent == 0, "no second catch-up after a long interruption")
    }

    start()
    _ = read()
    source.counters[2] = nil
    _ = read()
    source.counters[2] = fakeUsage(tick, child: tick / 2)
    let restored = read()
    check(restored.cpuPercent == nil && restored.partialCPU && abs(restored.unplacedCPUSeconds - 1.5) < 0.000001,
          "verified identity without counters recovers seconds only")
    check(read().cpuPercent == 0, "new root endpoint starts clean")

    start()
    _ = read()
    source.omitted = root.id.pid
    let omitted = read()
    check(omitted.cpuPercent == nil && omitted.ramBytes == nil, "no stale values on an omitted session")
    source.omitted = nil
    source.counters[2] = fakeUsage(tick / 4, child: tick / 8)
    let listed = read()
    check(listed.cpuPercent == nil && listed.partialCPU && abs(listed.unplacedCPUSeconds - 0.375) < 0.000001,
          "verified identity during an omission proves elapsed CPU but no current rate")
    check(read().cpuPercent == 0, "omitted session resumes from its latest counters")

    for fault in ["wake", "slow", "scan", "rollback", "rebound", "older", "identity"] {
        start()
        _ = read()
        source.counters[3] = nil
        source.counters[2] = fakeUsage(0, child: tick / 2)
        _ = read()
        if fault == "scan" { source.failed = true }
        if fault == "identity" { source.recheck = { $0.id == root.id ? nil : $0 } }
        if fault == "older" {
            source.processes.append(shell)
            source.counters[4] = fakeUsage(0, start: tick / 2)
        }
        if fault == "rebound" { source.counters[2] = fakeUsage(0) }
        _ = read(after: fault == "slow" ? 4 : 1, woke: fault == "wake")
        source.recheck = nil
        source.failed = false
        source.processes = [root, peer]
        source.counters[4] = nil
        source.counters[2] = fakeUsage(0, child: tick / 2)
        _ = read()
        let balance = fault == "rollback" ? tick / 4 : tick
        source.counters[2] = fakeUsage(0, child: balance)
        source.counters[3] = fakeUsage(0)
        let restored = read()
        check(restored.uncertainCPU == 0 && restored.unplacedCPUSeconds == 0 &&
              !restored.issues.contains(.recovered), "never recover through \(fault)")
        source.counters[2] = fakeUsage(0, child: balance + tick / 8)
        check(read().cpuPercent == 12.5, "a later job survives \(fault)")
    }

    start()
    source.paths = [2: "/usr/local/bin/codex", 4: FileManager.default.homeDirectoryForCurrentUser.path +
        "/.codex/packages/app-server-daemon/releases/0.180.0-aarch64-apple-darwin/bin/codex"]
    _ = read()
    source.processes.append(shell)
    source.counters[3] = nil
    source.counters[4] = fakeUsage(tick / 4, start: born)
    check(read().cpuPercent == 25, "new service measured before registration")
    source.server = shell.id
    source.counters[2] = fakeUsage(0, child: tick / 8)
    source.counters[3] = fakeUsage(0)
    source.counters[4] = fakeUsage(3 * tick / 8, start: born)
    let split = read()
    check(split.cpuPercent == 25 && split.uncertainCPU == 12.5,
          "registration transfers earlier payments and leaves unrelated launcher work intact")
    source.server = nil
    source.processes.removeLast()
    source.counters[4] = nil
    source.counters[2] = fakeUsage(0, child: tick / 2)
    check(read().cpuPercent == 0, "service lifetime already paid by both owners")
    source.counters[2] = fakeUsage(0, child: 5 * tick / 8)
    check(read().cpuPercent == 12.5, "registration leaves no debt")

    // Before the service exits the launcher may have no idea when its
    // earlier work ran. Keep the surplus visible as seconds, while still
    // counting an independent job that arrives in the same wait.
    source.processes.append(shell)
    source.server = shell.id
    let serviceStart = now + tick / 2
    source.counters[4] = fakeUsage(tick / 8, start: serviceStart)
    _ = read()
    source.processes.append(fakeRow(7, 4, tty: false, start: 7))
    source.counters[4] = fakeUsage(tick / 8, child: tick, start: serviceStart)
    _ = read()
    source.server = nil
    source.processes = [root, peer]
    source.counters[4] = nil
    source.counters[2] = fakeUsage(tick / 4, child: 15 * tick / 8)
    let gap = read()
    check(gap.cpuPercent == 37.5 && gap.uncertainCPU == 12.5 && gap.partialCPU &&
          abs(gap.unplacedCPUSeconds - 1) < 0.000001,
          "only the new share of a service wait contributes to the launcher's rate")
    source.counters[2] = fakeUsage(tick / 4, child: 2 * tick)
    check(read().cpuPercent == 12.5, "unrelated job after a gap wait")

    // An unreadable wrapper may remain uncollected for several polls.
    // Its first counters appear only after it vanishes from the listing.
    start()
    _ = read()
    source.processes += [shell, leaf]
    source.counters[5] = fakeUsage(tick / 4, start: born)
    check(read().cpuPercent == 25, "verified leaf under a shell without counters")
    source.processes = [root, peer]
    source.counters[5] = nil
    source.counters[4] = fakeUsage(0, child: tick / 4, start: born)
    source.goneFromList.insert(4) // macOS can still have the exit record
    check((read().cpuPercent ?? 0) == 0, "no payment during the first clean read")
    for _ in 0..<2 {
        let due = read()
        check(due.cpuPercent == 0 && due.issues.contains(.waiting), "preserve uncollected shell identity")
    }
    source.counters[4] = nil
    source.counters[2] = fakeUsage(0, child: 3 * tick / 8)
    let late = read()
    check(late.cpuPercent == 12.5 && !late.partialCPU, "no duplicate payment at delayed wrapper collection")
    source.goneFromList.remove(4)

    start()
    _ = read()
    source.counters[3] = nil
    var checks = 0
    for n in 1...120 {
        let parent = Int32(100 + n * 2) // keep both PIDs outside the monitor's own branch
        source.processes = [root, peer, fakeRow(parent, 2, start: UInt64(n + 4)),
                            fakeRow(parent + 1, parent, start: UInt64(n + 5))]
        source.counters = [2: fakeUsage(0, child: UInt64(n - 1) * tick / 8),
                           Int(parent + 1): fakeUsage(tick / 8, start: now + tick / 2)]
        source.lookups = 0
        check(read().cpuPercent == 12.5, "short worker \(n) through an unreadable parent")
        if n == 10 { checks = source.lookups }
        if n > 10 { check(source.lookups <= checks + 2, "retire unreadable wrappers after verified exit") }
    }
    source.processes = [root, peer]
    source.counters = [2: fakeUsage(0, child: 15 * tick), 3: fakeUsage(0)]
    let finish = read()
    check((finish.cpuPercent ?? 0) == 0 && finish.unplacedCPUSeconds == 0, "no replay of retired wrapper work")
    print("PASS L05/L06 interrupted payments, invisible shell counters, old waits, hard gaps and registration")
}

private func testCollectedWorkers() {
    let tick = UInt64((1 / MachClock.secondsPerTick).rounded())
    let capacity = Capacity(physicalMemoryBytes: 16 << 30, activeLogicalCPUs: 8)
    let client = fakeRow(2, 1), helper = fakeRow(3, 2, tty: false, name: "codex")
    let worker = fakeRow(4, 3, tty: false), peer = fakeRow(5, 3, tty: false)
    let path = FileManager.default.homeDirectoryForCurrentUser.path +
        "/.codex/packages/app-server-daemon/releases/0.180.0-aarch64-apple-darwin/bin/codex"
    let source = FakeProcesses()
    var sampler = Sampler(source: source, uid: 501, monitor: 99)
    var now: UInt64 = 0
    func read() -> Readings {
        now += tick
        return sampler.poll(capacity: capacity, clock: { now }).total
    }
    func start(service: Bool) {
        now = 0
        sampler = Sampler(source: source, uid: 501, monitor: 99)
        source.paths = [2: "/usr/local/bin/codex", 3: path]
        source.server = service ? helper.id : nil
        source.processes = [client, helper, worker, peer]
        source.counters = [2: fakeUsage(0), 3: fakeUsage(0), 4: fakeUsage(0), 5: fakeUsage(0)]
    }
    func usage(_ own: UInt64, _ child: UInt64 = 0, elapsed: UInt64 = 0, exit: UInt64 = 0) -> Usage {
        var value = fakeUsage(own, child: child)
        value.childElapsed = elapsed
        value.readTicks = now + tick
        value.exitTicks = exit
        return value
    }
    // The surviving client collects a helper and a direct sibling.
    // Only their combined floors rule out the helper waiting on its worker.
    let sibling = fakeRow(5, 2, tty: false)
    for service in [false, true] {
        for pending in [false, true] {
            for proof in ["cpu", "elapsed", "waited"] {
                start(service: service)
                source.processes = [client, helper, worker, sibling]
                _ = read()
                let h = tick / 64, w = tick / 8, b = 3 * tick / 16
                source.counters = [2: usage(0), 3: usage(h), 4: usage(w), 5: usage(b)]
                _ = read()
                if pending {
                    source.processes = [client, helper]
                    source.counters[4] = usage(w, exit: 5 * tick / 2)
                    source.counters[5] = usage(b, exit: 5 * tick / 2)
                } else {
                    source.counters[4] = usage(w)
                    source.counters[5] = usage(b)
                }
                source.counters[3] = usage(h)
                _ = read()
                let job = proof == "cpu" ? tick / 16 : tick / 4
                let cost = h + b + job + (proof == "waited" ? w : 0)
                let elapsed = (proof == "elapsed" ? 7 : 10) * tick
                source.processes = [client]
                source.server = nil
                source.counters = [2: usage(0, cost, elapsed: elapsed)]
                let receipt = read()
                check(receipt.cpuPercent == 100 * Double(job) / Double(tick),
                      "L105 keep the independent job, \(proof) service \(service) pending \(pending)")
                source.counters[2] = usage(0, cost + tick / 8, elapsed: elapsed + tick)
                check(read().cpuPercent == 12.5, "L105 no credit carried into the next job")
            }
        }
        // A receipt can cover either missing worker but not both. Prove
        // one exit at a time. The second worker may already be sealed.
        for bothMissing in [false, true] {
            start(service: service)
            _ = read()
            let a = tick / 8, b = tick / 16, job = 5 * tick / 32
            source.counters = [2: usage(0), 3: usage(0), 4: usage(a), 5: usage(b)]
            _ = read()
            source.processes = [client, helper]
            source.counters[3] = usage(0, job, elapsed: 6 * tick)
            let end = 5 * tick / 2
            if !bothMissing { source.counters[5] = usage(b, exit: end) }
            let initial = read()
            check(initial.partialCPU && initial.cpuPercent == (bothMissing ? 0 : 3.125),
                  "L108 withhold at most the unknown workers' combined balance")
            source.counters[4] = usage(a, exit: end)
            let one = read()
            check(one.cpuPercent == 0 && abs(one.unplacedCPUSeconds - (bothMissing ? 0.09375 : 0.125)) < 1e-9,
                  "L108 restore only the deduction proven so far")
            source.counters[5] = usage(b, exit: end)
            let two = read()
            check(two.cpuPercent == 0 && abs(two.unplacedCPUSeconds - (bothMissing ? 0.0625 : 0)) < 1e-9,
                  "L108 a second proof cannot repay the first worker again")
            source.counters = [2: usage(0), 3: usage(0, job + a + b, elapsed: 11 * tick)]
            let awaited = read()
            check(awaited.cpuPercent == 0 && awaited.unplacedCPUSeconds == 0, "L108 retain both real wait credits")
            source.counters[3] = usage(0, job + a + b + tick / 8, elapsed: 12 * tick)
            check(read().cpuPercent == 12.5, "L108 release both payments before a new job")
        }
    }
    print("PASS L105 and L108 direct siblings, staggered proof, collection and next jobs")
    for service in [false, true] {
        for together in [false, true] {
            for waited in [false, true] {
                start(service: service)
                _ = read()
                source.counters = [2: usage(0), 3: usage(0), 4: usage(tick / 4), 5: usage(0)]
                check(read().cpuPercent == 25, "pay a live worker once")
                let other = 3 * tick / 8, tail = tick / 32
                if !together {
                    source.processes = [client, helper, peer]
                    source.counters[3] = usage(0, other, elapsed: other)
                    source.counters[4] = usage(tick / 4, exit: 5 * tick / 2)
                    let fresh = read()
                    check(fresh.cpuPercent == 37.5 && fresh.partialCPU,
                          "a sibling cannot spend the payment of an uncollected worker")
                }
                source.processes = [client]
                source.server = nil
                // CPU alone could include both jobs. Elapsed lifetime
                // rules it out only for the cancellation.
                let work = 2 * other + tail + (waited ? tick / 4 : 0)
                let elapsed = now + 2 * other + tick / 8 + (waited ? 5 * tick / 2 : 0)
                source.counters = [2: usage(0, work, elapsed: elapsed)]
                let final = read()
                check(final.cpuPercent == (together ? 78.125 : 40.625) && final.unplacedCPUSeconds == 0,
                      "helper tail and independent jobs survive both kinds of wait")
                check(!waited || final.partialCPU, "indistinguishable outer wait stays partial")
                source.counters[2] = usage(0, work + tick / 8, elapsed: elapsed + tick / 8)
                let next = read()
                check(next.cpuPercent == 12.5 && !next.partialCPU, "retire only the previous job")
            }
        }
        // The older child receipt belongs in seconds even if the helper
        // itself is collected in the first clean interval.
        for helperExits in [false, true] {
            start(service: service)
            _ = read()
            source.counters[4] = fakeUsage(tick / 2)
            check(read().cpuPercent == 50, "worker lifetime before interruption")
            source.processes = [client, helper, peer]
            source.counters = [2: fakeUsage(0), 3: fakeUsage(0, child: 5 * tick / 8)]
            check(read().partialCPU, "interrupted collector")
            if helperExits {
                source.processes = [client]
                source.server = nil
                source.counters = [2: fakeUsage(0, child: 5 * tick / 4)]
            } else {
                source.counters[3] = fakeUsage(0, child: 5 * tick / 4)
                source.counters[5] = fakeUsage(0)
            }
            let recovered = read()
            check(recovered.cpuPercent == 62.5 && abs(recovered.unplacedCPUSeconds - 0.125) < 0.000001,
                  "retired worker does not withhold fresh work or promote an old receipt")
        }
    }
    // Losing both ways to read an intermediate parent must not turn its
    // still-linked worker into a clean, detached baseline.
    for missing in [false, true] {
        start(service: false)
        source.processes = [client, helper, worker]
        _ = read()
        source.counters[4] = fakeUsage(tick / 4)
        check(read().cpuPercent == 25, "worker before the parent row disappears")
        if missing {
            source.omitted = 3
            source.recheck = { $0.id == helper.id ? nil : $0 }
        }
        source.counters[4] = fakeUsage(3 * tick / 8)
        let live = read()
        check(live.cpuPercent == 12.5 && live.partialCPU == missing, "preserve a direct worker increment")
        source.omitted = nil
        source.recheck = nil
        source.processes = [client]
        source.counters = [2: fakeUsage(0, child: 13 * tick / 32)]
        let receipt = read()
        let cpu = (receipt.cpuPercent ?? 0) / 100 + receipt.unplacedCPUSeconds
        check(abs(cpu - 0.03125) < 0.000001, "do not replay the worker after a missing parent")
        source.counters = [2: fakeUsage(0, child: 17 * tick / 32)]
        let next = read()
        check(next.cpuPercent == 12.5 && !next.partialCPU, "resume cleanly after the missing parent")
    }
    // A service can lose its registration before its zombie row leaves
    // the list. Its sealed counters distinguish a skipped wait from a
    // second job that uses exactly the same amount of CPU.
    for listed in [false, true] {
        for waited in [false, true] {
            start(service: true)
            _ = read()
            source.counters = [2: usage(0), 3: usage(0), 4: usage(tick / 4), 5: usage(0)]
            check(read().cpuPercent == 25, "pay the registered service worker")
            source.server = nil
            source.processes = [client]
            if listed { source.processes.append(fakeRow(3, 2, tty: false, zombie: true, name: "codex")) }
            let payment = waited ? tick / 4 : 0
            source.counters = [2: usage(0), 3: usage(tick / 32, payment,
                               elapsed: waited ? 2 * tick : 0, exit: 5 * tick / 2)]
            let pending = read()
            source.processes = [client]
            let receipt = tick / 32 + tick / 4 + payment
            source.counters = [2: usage(0, receipt, elapsed: 6 * tick)]
            let collected = read()
            let cpu = ((pending.cpuPercent ?? 0) + (collected.cpuPercent ?? 0)) / 100
                + pending.unplacedCPUSeconds + collected.unplacedCPUSeconds
            check(abs(cpu - 0.28125) < 0.000001, "a listed zombie still proves which worker was collected")
            source.counters = [2: usage(0, receipt + tick / 8, elapsed: 7 * tick)]
            let next = read()
            check(next.cpuPercent == 12.5 && !next.partialCPU, "clear the final service payment only once")
        }
    }
    start(service: false)
    source.processes = [client, fakeRow(5, 2)]
    _ = read()
    source.processes += [helper, worker]
    source.counters = [2: fakeUsage(0), 3: fakeUsage(tick / 16, start: 5 * tick / 4),
                       4: fakeUsage(tick / 8, start: 3 * tick / 2)]
    check(read().cpuPercent == 18.75, "pay both processes before registration during a peer fault")
    source.server = helper.id
    source.counters[3] = nil
    source.counters[5] = fakeUsage(0)
    let split = read()
    check(split.partialCPU, "retain the physical link when the registering service is unreadable")
    source.processes = [client]
    source.server = nil
    source.counters = [2: fakeUsage(0, child: 5 * tick / 16)]
    let wait = read()
    check(wait.cpuPercent == 12.5 && wait.unplacedCPUSeconds == 0, "no second payment at collection")
    // First registration differs from handoff. Only a verifiable birth
    // after a previous reading of this launcher supplies a rate.
    for born in [false, true] {
        start(service: false)
        source.processes = [client]
        source.counters = [2: fakeUsage(0)]
        _ = read()
        source.server = helper.id
        source.processes.append(helper)
        source.counters[3] = fakeUsage(tick / 4, start: born ? 3 * tick / 2 : tick / 2)
        let initial = read()
        check((initial.cpuPercent ?? 0) == (born ? 25 : 0), "respect the first service observation boundary")
        source.server = nil
        source.processes = [client]
        source.counters = [2: fakeUsage(0, child: 3 * tick / 8)]
        check(read().cpuPercent == 12.5, "a first-seen service cannot replay its lifetime")
    }
    for service in [false, true] {
        // Each worker fits the helper's final receipt on its own, but
        // their sum cannot. Leave room for the helper's final own work.
        for tail in [UInt64(0), tick / 32] {
            for reverse in [false, true] {
                start(service: service)
                if reverse { source.processes.reverse() }
                _ = read()
                source.counters = [2: usage(0), 3: usage(0), 4: usage(tick / 4), 5: usage(tick / 8)]
                check(read().cpuPercent == 37.5, "pay both workers directly")
                source.processes = [client, helper]
                source.counters[4] = usage(tick / 4, exit: 5 * tick / 2)
                source.counters[5] = usage(tick / 8, exit: 9 * tick / 4)
                _ = read()
                source.processes = [client]
                source.server = nil
                source.counters = [2: usage(0), 3: usage(tail, tick / 4, elapsed: 5 * tick / 2, exit: 7 * tick / 2)]
                let finish = read()
                let bill = tick / 4 + tail + 3 * tick / 8
                source.counters = [2: usage(0, bill, elapsed: 7 * tick)]
                let receipt = read()
                let extra = (finish.cpuPercent ?? 0) / 100 + finish.unplacedCPUSeconds + receipt.unplacedCPUSeconds
                check(receipt.cpuPercent == 37.5 && abs(extra - Double(tail) / Double(tick)) < 0.000001,
                      "bound combined deductions and keep old helper work out of the next job")
                source.counters[2] = usage(0, bill + tick / 8, elapsed: 8 * tick)
                let next = read()
                check(next.cpuPercent == 12.5 && !next.partialCPU, "release the entire sibling balance")
            }
        }
        for fault in ["missing", "stale", "reused"] {
            for basis in ["cpu", "elapsed", "mixed", "later"] {
                start(service: service)
                if basis != "mixed" { source.processes.removeLast() }
                _ = read()
                let peerPaid = basis == "mixed" ? tick / 8 : 0
                source.counters = [2: usage(0), 3: usage(0), 4: usage(tick / 4), 5: usage(peerPaid)]
                _ = read()
                source.processes = [client, helper]
                // The peer was collected before reading the helper. The
                // other worker's final read races collection or PID reuse.
                let job = basis == "elapsed" || basis == "later" ? 3 * tick / 8 : 3 * tick / 16
                let age = basis == "elapsed" ? tick : 3 * tick
                let amount = job + peerPaid
                source.counters[3] = usage(0, amount, elapsed: age)
                source.counters[5] = nil
                var checkedWorker = false
                source.onRead = { [weak source] pid in
                    if pid == 4 { checkedWorker = true }
                    guard checkedWorker, pid == 3 else { return }
                    if fault == "missing" { source?.counters[4] = nil }
                    if fault == "reused" { source?.counters[4] = fakeUsage(tick, start: 2 * tick) }
                }
                let first = read()
                source.onRead = nil
                let withheld = basis == "later" ? tick / 4 : 0
                check(first.partialCPU && first.cpuPercent == 100 * Double(job - withheld) / Double(tick),
                      "first receipt \(service) \(fault) \(basis) was \(String(describing: first.cpuPercent))")
                let tail = basis == "later" ? tick / 16 : 0
                if basis == "later" {
                    source.counters[4] = usage(tick / 4 + tail, exit: 5 * tick / 2)
                    let verified = read()
                    check(verified.cpuPercent == 0 && abs(verified.unplacedCPUSeconds - 0.3125) < 0.000001,
                          "a later matching exit proves the earlier deduction was unwarranted")
                }
                source.counters = [2: usage(0), 3: usage(0, amount + tick / 4 + tail, elapsed: age + 5 * tick / 2)]
                check(read().cpuPercent == 0, "a late collection must not cause a new burst")
                source.counters[3] = usage(0, amount + 3 * tick / 8 + tail, elapsed: age + 3 * tick)
                let next = read()
                check(next.cpuPercent == 12.5 && !next.partialCPU, "the following job is independent")
            }
        }
    }
    // A second stale lookup can coincide with the real wait. Even an
    // exact lifetime cannot prove how to split those two intervals.
    for service in [false, true] {
        start(service: service)
        source.processes.removeLast()
        _ = read()
        source.counters = [2: usage(0), 3: usage(0), 4: usage(tick / 8)]
        _ = read()
        source.processes = [client, helper]
        source.counters[3] = usage(0, 3 * tick / 8, elapsed: 3 * tick)
        check(read().partialCPU, "mark the first ambiguous wait")
        source.counters[3] = usage(0, 7 * tick / 16, elapsed: 4 * tick)
        let other = read()
        check(other.cpuPercent == 6.25 && !other.issues.contains(.shortfall),
              "a smaller receipt cannot include the missing worker")
        source.counters[3] = usage(0, 9 * tick / 16, elapsed: 7 * tick)
        let second = read()
        check(second.cpuPercent == 12.5 && second.partialCPU && second.issues.contains(.shortfall),
              "keep delayed work marked when another lookup fails")
        source.counters[4] = nil
        check(read().cpuPercent == 0, "no third payment when the identity retires")
        source.counters[3] = usage(0, 11 * tick / 16, elapsed: 8 * tick)
        let next = read()
        check(next.cpuPercent == 12.5 && !next.partialCPU, "clear repeated uncertainty for the next job")
    }
    // The service has an earlier child receipt and then finishes its
    // own work. Its wrapper exits before the client waits. The job that
    // ran in the meantime must keep its original interval.
    for wrapperPaid in [UInt64(0), tick / 16] {
        start(service: true)
        let wrapper = fakeRow(6, 2, tty: false)
        source.processes = [client, wrapper, fakeRow(3, 6, tty: false, name: "codex"), worker]
        source.counters = [2: usage(0), 6: usage(0), 3: usage(0), 4: usage(0)]
        _ = read()
        source.counters = [2: usage(0), 6: usage(wrapperPaid), 3: usage(0, tick / 4, elapsed: tick)]
        check(read().partialCPU, "a peer is unreadable before service exit")
        source.server = nil
        source.processes = [client, wrapper]
        source.counters[3] = usage(tick / 8, tick / 4, elapsed: tick, exit: 5 * tick / 2)
        let seal = read()
        check(seal.cpuPercent == 0 && abs(seal.unplacedCPUSeconds - 0.125) < 0.000001,
              "pay the service's verified last work as seconds before collection")
        source.processes = [client]
        source.counters = [2: usage(0, tick / 8, elapsed: tick),
                           6: usage(wrapperPaid, 3 * tick / 8, elapsed: 4 * tick, exit: 7 * tick / 2)]
        let independent = read()
        check(independent.cpuPercent == 12.5 && independent.unplacedCPUSeconds == 0,
              "a pending wrapper cannot take the client's independent job")
        source.counters = [2: usage(0, wrapperPaid + 5 * tick / 8, elapsed: 10 * tick)]
        let wait = read()
        check(wait.cpuPercent == 12.5 && abs(wait.unplacedCPUSeconds - 0.25) < 0.000001,
              "keep the prior child receipt separate at the real wait")
        source.counters[2] = usage(0, wrapperPaid + 3 * tick / 4, elapsed: 11 * tick)
        let next = read()
        check(next.cpuPercent == 12.5 && !next.partialCPU, "a wrapper cannot replay its old service")
    }
    print("PASS L102/L103 combined sibling waits, service tails, nested waits, repeated missing and stale reads, PID reuse and later proof")
    // One unconfirmed exit can make the timing ambiguous. Preserve the
    // conservative total and the flag without charging the child twice.
    start(service: false)
    _ = read()
    source.counters[4] = fakeUsage(tick / 2)
    _ = read()
    source.processes.removeAll { $0.id == worker.id }
    source.counters[3] = fakeUsage(0, child: tick / 2)
    check(read().cpuPercent == 0, "a readable stale record does not prove a skipped wait")
    _ = read()
    _ = read()
    source.counters[4] = nil
    source.counters[3] = fakeUsage(0, child: tick)
    let ambiguous = read()
    check(ambiguous.cpuPercent == 50 && ambiguous.partialCPU && !read().partialCPU,
          "unconfirmed timing is visible and expires after the transfer")

    // The service exit rules out a wait. A temporarily hidden worker
    // can then reappear under launchd before the service is collected.
    // Removing that worker a second time used to underflow the balance.
    start(service: true)
    _ = read()
    source.counters = [2: usage(0), 3: usage(tick / 8), 4: usage(tick / 4), 5: usage(0)]
    check(read().cpuPercent == 37.5, "service plus worker")
    source.server = nil
    source.processes = [client]
    source.counters = [2: usage(0), 3: usage(tick / 8, exit: 9 * tick / 4), 4: usage(tick / 4)]
    _ = read()
    source.processes.append(fakeRow(4, 1, tty: false))
    source.counters = [2: usage(0, tick / 8, elapsed: 9 * tick / 4), 4: usage(tick / 4)]
    let reappeared = read()
    check(reappeared.cpuPercent == 0 && reappeared.unplacedCPUSeconds == 0,
          "the same escaped payment is removed only once")

    // The exit time and a previous live read can place an exact final
    // increment. A stale counter with no exit timestamp cannot.
    for interrupted in [false, true] {
        start(service: false)
        _ = read()
        source.counters[4] = usage(tick / 4)
        if interrupted { source.counters[5] = nil }
        check(read().cpuPercent == 25, "live worker before final increment")
        source.processes = [client, helper, peer]
        source.counters = [2: usage(0), 3: usage(0), 4: usage(tick / 2, exit: 5 * tick / 2), 5: usage(0)]
        let tail = read()
        check(tail.observedCPU == 25 && tail.uncertainCPU == 0 && tail.unplacedCPUSeconds == 0,
              "a final own increment bounded by the previous observation and exit belongs in this rate")
        source.counters[4] = nil
        source.counters[3] = usage(0, 5 * tick / 8, elapsed: 3 * tick)
        check(read().cpuPercent == 12.5, "waiting for the final increment cannot charge it twice")
    }

    // A missing peer interrupts the service while the worker's exit
    // remains visible. The helper's child CPU must be unrelated. Keep
    // both that old receipt and the measured worker tail exactly once.
    for service in [true, false] {
        start(service: service)
        _ = read()
        source.counters = [2: usage(0), 3: usage(0), 4: usage(tick / 2), 5: usage(0)]
        _ = read()
        source.processes = [client, helper, peer]
        source.counters = [2: usage(0), 3: usage(0, tick / 8, elapsed: tick / 8),
                           4: usage(7 * tick / 8, exit: 5 * tick / 2)]
        check(read().partialCPU, "an unreadable sibling interrupts the endpoint")
        source.server = nil
        source.processes = [client]
        source.counters = [2: usage(0, 3 * tick / 4, elapsed: 4 * tick)]
        let end = read()
        check(end.cpuPercent == 62.5 && abs(end.unplacedCPUSeconds - 0.5) < 0.000001,
              "retain a sealed tail and old receipt through cancellation, then restore a fresh job")
        source.counters = [2: usage(0, 7 * tick / 8, elapsed: 5 * tick)]
        check(read().cpuPercent == 12.5, "an interrupted cancellation leaves no debt")
    }

    // An escaped worker cannot cancel old work already observed on
    // its service. Moving the old half-second into the current rate would
    // cross the two-core limit and hide both sessions' fresh jobs.
    start(service: true)
    let other = fakeRow(6, 1)
    source.processes.append(other)
    source.paths[6] = "/usr/local/bin/claude"
    source.counters[6] = fakeUsage(0)
    _ = read()
    source.counters[3] = fakeUsage(0, child: tick / 2)
    source.counters[4] = fakeUsage(tick / 2)
    source.counters[5] = nil
    check(read().cpuPercent == 50, "keep the surviving worker's direct observation")
    source.processes = [client, other, fakeRow(4, 1, tty: false)]
    source.server = nil
    source.counters = [2: fakeUsage(0, child: 41 * tick / 32), 4: fakeUsage(tick / 2),
                       6: fakeUsage(0, child: 3 * tick / 4)]
    now += tick
    let two = Capacity(physicalMemoryBytes: 16 << 30, activeLogicalCPUs: 2)
    let result = sampler.poll(capacity: two, clock: { now })
    check(result.total.cpuPercent == 153.125 && abs(result.total.unplacedCPUSeconds - 0.5) < 0.000001 &&
          result.sessions.first(where: { $0.id == other.id })?.readings.cpuPercent == 75,
          "a surviving branch preserves the other session's capacity")
    print("PASS L94–L97 exit records, withheld payments, old receipts, cancellation, handoff and next job")
}

private func testEnumerationBirths() {
    let root = fakeRow(2, 1)
    let worker = fakeRow(3, 2, start: 20)
    let before = Counters(time: 1000, usage: [root.id: fakeUsage(0)], members: [root], listBegan: 980)!
    for start: UInt64 in [979, 990, 1000, 1001] {
        var after = Counters(time: 2000, usage: [root.id: fakeUsage(100), worker.id: fakeUsage(500, start: start)],
                             members: [root, worker])!
        let interval = after.interval(since: before, cpus: 8)
        if start < 980 {
            check(interval == nil, "a pre-existing unmeasured worker still resets the baseline")
        } else if start < 1000 {
            check(interval?.confirmed == 52 && interval?.startup == true &&
                  interval?.unplacedSeconds == 80 * MachClock.secondsPerTick &&
                  after.processCPU(worker.id, since: before) == 42,
                  "withhold at most the CPU capacity between birth and the previous timestamp")
        } else {
            check(interval?.confirmed == 60 && interval?.unplacedSeconds == 0, "ordinary new worker")
        }
    }
    let other = fakeRow(3, 2, start: 1)
    let reused = Counters(time: 1000, usage: [root.id: fakeUsage(0), other.id: fakeUsage(40)],
                          members: [root, other], listBegan: 980)!
    var after = Counters(time: 2000, usage: [root.id: fakeUsage(100), worker.id: fakeUsage(500, start: 990)],
                         members: [root, worker])!
    check(after.interval(since: reused, cpus: 8) == nil, "no startup allowance across PID reuse")
    print("PASS L100 bounded enumeration births, pre-existing workers and PID reuse")
}

func testPartialIntervals() {
    testCollectedWorkers()
    testEnumerationBirths()
    testInterruptedCredit()
    let source = FakeProcesses()
    let capacity = Capacity(physicalMemoryBytes: 16 << 30, activeLogicalCPUs: 8)
    var sampler = Sampler(source: source, uid: 501, monitor: 99)
    var now: UInt64 = 0
    func read() -> Snapshot {
        now += 1000
        return sampler.poll(capacity: capacity, clock: { now })
    }
    source.processes += [fakeRow(4, 2), fakeRow(5, 1)]
    source.paths[5] = "/usr/local/bin/codex"
    source.counters = [2:fakeUsage(0), 3:fakeUsage(0), 4:fakeUsage(50), 5:fakeUsage(0)]
    _ = read()
    source.omitted = 4
    source.counters[2] = fakeUsage(200)
    source.counters[3] = fakeUsage(1900)
    source.counters[5] = fakeUsage(90)
    let dip = read()
    check(dip.total.cpuPercent == 219 && dip.total.partialCPU && dip.sessions[0].readings.cpuPercent == 210 &&
          dip.sessions[0].top(.cpu).first?.cpuPercent == 190 && dip.total.uncertainCPU == 0,
          "verified 210% plus 9% across an omitted worker")
    source.counters[3] = fakeUsage(2600)
    check(read().total.cpuPercent == 70, "another partial uses only its own interval")
    source.omitted = nil
    source.counters[3] = fakeUsage(2700)
    let recovered = read()
    check(recovered.total.cpuPercent == 10 && recovered.total.partialCPU, "recovery uses the last direct endpoint once")
    source.processes.removeAll { $0.id.pid == 4 }
    source.counters[2] = fakeUsage(200, child: 50)
    let final = read()
    check(final.total.cpuPercent == 0 && !final.total.partialCPU, "no resurrection of earlier worker time")
    // Keep a worker's last measured delta if the worker leaves before
    // the first good scan and the parent waits until a later poll.
    source.processes.append(fakeRow(6, 2, start: 10))
    source.counters[6] = fakeUsage(0, start: now + 1)
    _ = read()
    source.omitted = 6
    source.counters[3] = fakeUsage(3000)
    check(read().total.cpuPercent == 30, "direct child time before exit")
    source.omitted = nil
    source.processes.removeAll { $0.id.pid == 3 }
    _ = read()
    source.counters[3] = nil
    source.counters[2] = fakeUsage(200, child: 3050)
    check(read().total.cpuPercent == 0, "delayed collection after partial interval never duplicates direct work")
    var tracker = ActivityTracker()
    for i in 0...20 { tracker.observe(cpu: 0.5, confirmed: 0.5, at: Double(i), partial: true) }
    check(tracker.state == .neutral, "partial observations alone cannot establish sleep")
    print("PASS direct CPU through churn, recovery, transfer and sleep protection")
}

func testLiveServerCheckpoint() {
    let second = UInt64((1 / MachClock.secondsPerTick).rounded())
    let ms = second / 1000
    let launcher = fakeRow(2, 1, start: 100, name: "codex")
    let other = fakeRow(3, 1, start: 150, name: "codex")
    let service = fakeRow(4, 2, tty: false, start: 175, name: "codex")
    let worker = fakeRow(20, 4, tty: false, start: 200)
    for retry in [false, true] {
        let f = FakeProcesses()
        f.server = service.id
        f.paths = [2: "/usr/local/bin/codex", 3: "/usr/local/bin/codex",
                   4: NSHomeDirectory() + "/.codex/packages/app-server-daemon/releases/0.180.0-aarch64-apple-darwin/bin/codex"]
        f.directories = [2: "/work/app", 3: "/work/docs", 20: "/work/docs"]
        f.processes = [launcher, other, service, worker]
        f.counters = [2: fakeUsage(0, start: 100 * second), 3: fakeUsage(0, start: 150 * second),
                      4: fakeUsage(0, start: 175 * second), 20: fakeUsage(0, start: 200 * second)]
        var sampler = Sampler(source: f, uid: 501, monitor: 9999)
        var clock = 300 * second
        func poll() -> Readings {
            clock += second
            return sampler.poll(clock: { clock }).total
        }
        _ = poll()
        _ = poll()
        let warm = fakeUsage(45 * ms, start: 175 * second)
        f.counters[4] = warm
        _ = poll()
        check(sampler.needsWorkerSamples, "shared service enables worker checkpoints")
        for amount: UInt64 in [62, 125, 187] {
            f.counters[20] = fakeUsage(amount * ms, start: 200 * second)
            sampler.observeWorkers()
        }
        f.counters[20] = fakeUsage(250 * ms, start: 200 * second)
        f.counters[4] = nil
        // A missing counter can suggest collection to the launcher while
        // the registered service still has the same process identity.
        var reads = 0
        if retry {
            f.onRead = { [weak f] pid in
                if pid == 4 { reads += 1 }
                if reads > 1 { f?.counters[4] = warm }
            }
        }
        let gap = poll()
        f.onRead = nil
        f.counters[4] = warm
        let recovered = poll()
        f.processes.removeLast()
        f.counters[20] = nil
        f.counters[4] = fakeUsage(45 * ms, child: 250 * ms, start: 175 * second)
        let waited = poll()
        let paid = [gap, recovered, waited].reduce(0.0) {
            $0 + ($1.cpuPercent ?? 0) / 100 + $1.unplacedCPUSeconds
        }
        check(abs(paid - 0.250) < 0.000001, "count a live shared worker once through recovery and collection")
        if !retry {
            check(gap.partialCPU && (recovered.cpuPercent ?? 0) == 0,
                  "mark the gap and keep recovered work out of the current rate")
        }
        f.counters[4] = fakeUsage(45 * ms, child: 291 * ms, start: 175 * second)
        check(abs((poll().cpuPercent ?? 0) - 4.1) < 0.000001, "count the independent job after recovery")
    }
    print("PASS live shared service keeps its worker checkpoints through missing counters")
}

func testInterruptedServerLookup() {
    let second = UInt64((1 / MachClock.secondsPerTick).rounded())
    let client = fakeRow(2, 1), other = fakeRow(8, 1)
    let server = fakeRow(4, 1, tty: false, start: 5, name: "codex")
    let worker = fakeRow(6, 4, tty: false, start: 6)
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    for stage in ["listed", "first", "second", "both", "unreadable", "owner", "reuse", "zombie", "exit", "ticks"] {
        let source = FakeProcesses()
        source.server = server.id
        source.paths = [2: "/usr/local/bin/codex", 8: "/usr/local/bin/claude",
                        4: home + "/.codex/packages/app-server-daemon/releases/0.180.0-aarch64-apple-darwin/bin/codex"]
        source.processes = [client, server, worker, other]
        source.counters = [2: fakeUsage(0), 4: fakeUsage(0), 6: fakeUsage(0), 8: fakeUsage(0)]
        var sampler = Sampler(source: source, uid: 501, monitor: 99)
        var time: UInt64 = 0
        func read() -> Snapshot {
            time += second
            return sampler.poll(clock: { time })
        }
        _ = read()
        source.counters[6] = fakeUsage(second)
        check(read().total.cpuPercent == 100, "observe worker once")
        source.processes = [server, other]
        if stage == "first" || stage == "both" { source.omitted = 4 }
        let first = read()
        check(first.sessions.map(\.id) == [other.id] && first.sharedCodex == nil, "silent first gap")
        source.omitted = ["listed", "first"].contains(stage) ? nil : 4
        let reused = fakeRow(4, 1, tty: false, start: 10, name: "codex")
        switch stage {
        case "unreadable": source.recheck = { $0.id == server.id ? nil : $0 }
        case "owner": source.processes[0] = fakeRow(4, 1, uid: 502, tty: false, start: 5)
        case "reuse": source.processes[0] = reused
        case "zombie": source.processes[0] = fakeRow(4, 1, tty: false, start: 5, zombie: true)
        case "exit": source.processes = [other]
        case "ticks": source.counters[4] = fakeUsage(0, start: 12)
        default: break
        }
        let gap = read()
        check(gap.sharedCodex == nil && gap.total.cpuPercent == 0 && gap.leftBehind.count == 0,
              "no publication while disconnected \(stage)")
        source.omitted = nil
        source.recheck = nil
        let same = ["listed", "first", "second", "both"].contains(stage)
        let returning = ["reuse", "exit"].contains(stage) ? reused : server
        source.server = returning.id
        source.processes = [client, returning, other]
        source.counters[4] = fakeUsage(0)
        let resumed = read()
        check(resumed.sharedCodex != nil && resumed.sharedCodex?.readings.cpuPercent == nil &&
              resumed.total.uncertainCPU == 0, "never invent a rate across the gap \(stage)")
        // A verified parent collects the already measured second. For a failed
        // identity check the old balance must not swallow a fresh quarter second.
        let firstCredit = same ? second : second / 4
        source.counters[4] = fakeUsage(0, child: firstCredit)
        let collected = read()
        let expected = same ? 0.0 : 25.0
        check(abs((collected.total.cpuPercent ?? -1) - expected) < 0.001 &&
              abs((collected.sharedCodex?.readings.cpuPercent ?? -1) - expected) < 0.001,
              "no duplicate or stale credit \(stage)")
        source.counters[4] = fakeUsage(0, child: firstCredit + second / 4)
        check(abs((read().total.cpuPercent ?? -1) - 25) < 0.001 && read().total.cpuPercent == 0,
              "a separate job counts once \(stage)")
    }
    print("PASS L41 delayed collection, missed server rows, lookup failure, ownership, reuse, exit and fresh work")
}

private func testServiceSplitRecovery(path: String) {
    let launcher = fakeRow(2, 1), other = fakeRow(3, 1)
    let server = fakeRow(4, 2, tty: false, start: 100, name: "codex")
    let worker = fakeRow(5, 4, tty: false, start: 200)
    let peer = fakeRow(6, 2, tty: false, start: 300)
    let leaf = fakeRow(7, 4, tty: false, start: 2995)
    let rows = [launcher, other, server, worker, peer]
    for (extra, moves) in [(UInt64(0), false), (75, false), (75, true)] {
        let f = FakeProcesses()
        f.paths = [2: "/usr/local/bin/codex", 3: "/usr/local/bin/codex", 4: path]
        f.processes = rows
        f.counters = [2: fakeUsage(0), 3: fakeUsage(0), 4: fakeUsage(0, start: 100),
                      5: fakeUsage(0, start: 200), 6: fakeUsage(0, start: 300)]
        var sampler = Sampler(source: f, uid: 501, monitor: 99)
        var now: UInt64 = 0
        func poll() -> Snapshot {
            now += 1000
            var first = true
            return sampler.poll(clock: {
                defer { first = false }
                return first ? now - 10 : now
            })
        }
        _ = poll()
        _ = poll()
        _ = poll()

        // Leaf 7 was born during the previous scan. The launcher loses
        // its counters while its own worker and the service accrue work.
        f.processes.append(moves ? fakeRow(7, 2, tty: false, start: 2995) : leaf)
        f.counters[2] = nil
        f.counters[5] = fakeUsage(250, start: 200)
        f.counters[6] = fakeUsage(90, start: 300)
        f.counters[7] = fakeUsage(extra, start: 2995)
        let gap = poll().total
        check(gap.partialCPU && gap.unplacedCPUSeconds == 0 && (gap.cpuPercent ?? 0) == 0,
              "L113 no premature payment while the launcher is unreadable")

        f.server = server.id
        f.processes = rows + [leaf]
        f.counters[2] = fakeUsage(0)
        let recovered = poll()
        let owner = recovered.sessions.first { $0.id == launcher.id }
        let tick = MachClock.secondsPerTick
        if moves {
            check(owner?.readings.unplacedCPUSeconds == 90 * tick &&
                  (recovered.sharedCodex?.readings.unplacedCPUSeconds ?? .infinity) <= 250 * tick &&
                  recovered.total.partialCPU,
                  "L113 the service cannot import an edge from a different parent")
            continue
        }
        check(owner?.readings.unplacedCPUSeconds == 90 * tick &&
              recovered.sharedCodex?.readings.unplacedCPUSeconds == Double(250 + extra) * tick &&
              recovered.total.cpuPercent == 0 && recovered.total.partialCPU,
              "L113 first registration on recovery preserves each branch's own excluded work")

        f.processes = [launcher, other, server, peer]
        f.counters[5] = nil
        f.counters[7] = nil
        f.counters[4] = fakeUsage(0, child: 250 + extra + 41, start: 100)
        let next = poll().total
        check(next.unplacedCPUSeconds == 0 && next.cpuPercent == 4.1,
              "L113 only the independent job survives the worker wait")
        f.processes = [launcher, other, peer]
        f.counters[4] = nil
        f.server = nil
        f.counters[2] = fakeUsage(0, child: 250 + extra + 41)
        let waited = poll().total
        check(waited.unplacedCPUSeconds == 0 && waited.cpuPercent == 0,
              "L113 collecting the service cannot repay its work to the launcher")
    }
    // Isolate the newcomer's work. Merely filtering the same counters,
    // even to the identical branch, cannot prove a service registration.
    let initial = [launcher.id: fakeUsage(0), server.id: fakeUsage(0, start: 100),
                   worker.id: fakeUsage(0, start: 200)]
    let baseline = Counters(time: 3000, usage: initial, members: [launcher, server, worker], listBegan: 2990)!
    let branch = [server, worker, leaf]
    var measured = initial
    measured[launcher.id] = nil
    measured[leaf.id] = fakeUsage(75, start: 2995)
    let gap = TreeSample(tree: RootTree(root: launcher, agent: .codex, members: [launcher] + branch),
                         time: 4000, usage: measured, issues: [.unreadable], verifiedLinks: [launcher.id])
    let interrupted = gap.measure(previous: baseline, cpus: 8, reset: false).counters!
    let registered = TreeSample(tree: RootTree(root: server, agent: .codexShared, members: branch),
                                time: 5000, usage: measured, issues: [])
    let retained = Set(branch.map(\.id))
    let split = interrupted.retaining(registering: server.id, retained.contains)
    check(registered.measure(previous: split, cpus: 8, reset: false).unplacedSeconds == 75 * MachClock.secondsPerTick,
          "L113 verified registration preserves the pending birth")
    for invalid in [interrupted.retaining(retained.contains),
                    interrupted.retaining(registering: worker.id, retained.contains)] {
        check(registered.measure(previous: invalid, cpus: 8, reset: false).unplacedSeconds == 0,
              "L113 a generic partition or unrelated registration cannot transfer pending births")
    }
    // L116. A deferred parent can itself be new. On first registration
    // keep both edges only if the physical branch moved as a unit.
    let nested = fakeRow(8, 7, tty: false, start: 2998)
    var joined = measured
    joined[nested.id] = fakeUsage(35, start: 2998)
    let combined = TreeSample(tree: RootTree(root: launcher, agent: .codex,
                                             members: [launcher, nested] + branch),
                              time: 4000, usage: joined, issues: [.unreadable], verifiedLinks: [launcher.id])
        .measure(previous: baseline, cpus: 8, reset: false).counters!
    let next = TreeSample(tree: RootTree(root: server, agent: .codexShared, members: [nested] + branch),
                          time: 5000, usage: joined, issues: [])
    let whole = combined.retaining(registering: server.id) { $0 != launcher.id }
    let divided = combined.retaining(registering: server.id, retained.contains)
    check(next.measure(previous: whole, cpus: 8, reset: false).unplacedSeconds == 110 * MachClock.secondsPerTick &&
          next.measure(previous: divided, cpus: 8, reset: false).unplacedSeconds == 0,
          "L116 only a jointly retained helper and child can transfer their work")
    measured[launcher.id] = fakeUsage(0)
    let unchanged = TreeSample(tree: gap.tree, time: 5000, usage: measured, issues: [])
    for invalid in [interrupted.retaining { _ in true }, interrupted.retaining(registering: server.id) { _ in true }] {
        check(unchanged.measure(previous: invalid, cpus: 8, reset: false).unplacedSeconds == 0,
              "L106 a partition without separation cannot preserve pending births")
    }
    print("PASS L113 recovery during service registration, launcher and worker waits")
}

func testServerInterruptions() {
    let client = fakeRow(2, 1)
    let server = fakeRow(4, 1, tty: false, start: 5, name: "codex")
    let worker = fakeRow(6, 4, tty: false, start: 6)
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    let path = home + "/.codex/packages/app-server-daemon/releases/0.180.0-aarch64-apple-darwin/bin/codex"
    testServiceSplitRecovery(path: path)
    let second = UInt64((1 / MachClock.secondsPerTick).rounded())
    for mode in ["client", "registration"] {
        for stage in ["before", "during", "after", "long gap", "replacement", "exit"] {
            let fake = FakeProcesses()
            fake.server = server.id
            fake.paths = [2: "/usr/local/bin/codex", 4: path]
            fake.processes = [client, server, worker]
            fake.counters = [2: fakeUsage(0), 4: fakeUsage(0), 6: fakeUsage(0)]
            var sampler = Sampler(source: fake, uid: 501, monitor: 99)
            var time: UInt64 = 0
            func read(_ seconds: UInt64 = 1) -> Snapshot {
                time += second * seconds
                return sampler.poll(clock: { time })
            }
            _ = read()
            fake.counters[6] = fakeUsage(second)
            check(read().total.cpuPercent == 100, "measure live worker once")
            fake.processes = [client, server]
            func collect() {
                fake.counters[4] = fakeUsage(0, child: second)
                fake.counters[6] = nil
            }
            if stage == "before" { collect() }
            check(read().total.cpuPercent == 0, "no new work at exit")
            if mode == "client" { fake.processes = [server] }
            else { fake.server = nil }
            if stage == "during" { collect() }
            if stage == "exit" { fake.processes.removeAll { $0.id == server.id } }
            let skipped = read()
            check(skipped.leftBehind.count == 0 && skipped.serverNote == nil &&
                  skipped.total.uncertainCPU == 0 && (mode != "client" || skipped.isEmpty),
                  "no unverified publication or false orphans during \(mode) gap")
            let fresh = stage == "replacement" || stage == "exit"
            let returning = fresh ? fakeRow(4, 1, tty: false, start: 10, name: "codex") : server
            fake.server = returning.id
            fake.processes = [client, returning]
            if fresh { fake.counters[4] = fakeUsage(0, start: 10) }
            let resumed = read(stage == "long gap" ? 5 : 1)
            check(resumed.sharedCodex?.readings.cpuPercent == nil &&
                  resumed.total.uncertainCPU == 0, "no rate on a missing interval")
            if !fresh { collect() }
            let settled = read()
            check(settled.total.cpuPercent == 0 && settled.total.uncertainCPU == 0 &&
                  settled.sessions[0].state != .active, "no second receipt or hop \(mode) \(stage)")
            fake.counters[4] = fakeUsage(0, child: (fresh ? 0 : second) + second / 4, start: fresh ? 10 : 0)
            let next = read()
            check(abs((next.total.cpuPercent ?? -1) - 25) < 0.001 && next.sessions[0].state != .active &&
                  read().total.cpuPercent == 0, "independent next child, no stale balance")
        }
    }
    let fake = FakeProcesses()
    fake.paths = [2: "/usr/local/bin/codex", 3: "/usr/local/bin/codex", 4: path]
    fake.server = server.id
    fake.processes = [client, fakeRow(4, 2, tty: false, start: 5, name: "codex"), worker]
    fake.counters = [2: fakeUsage(0), 3: fakeUsage(0), 4: fakeUsage(0, ram: 400), 6: fakeUsage(0, ram: 500)]
    var sampler = Sampler(source: fake, uid: 501, monitor: 99)
    check(sampler.poll(clock: { second }).serverNote?.readings.ramBytes == 400, "registered child stays separate")
    fake.processes = [fakeRow(3, 1), server, worker]
    fake.counters[6] = fakeUsage(second, ram: 500)
    let other = sampler.poll(clock: { second * 2 })
    check(other.leftBehind.count == 0 && other.total.ramBytes == 1924 &&
          other.sessions.first?.readings.cpuPercent == 100, "launcher exit does not orphan server work")
    fake.server = nil
    let unavailable = sampler.poll(clock: { second * 3 })
    check(unavailable.leftBehind.count == 0 && unavailable.total.partialRAM &&
          unavailable.total.issues.contains(.registration) && unavailable.agentAmount(.cpu) == "—*",
          "a registration gap excludes server measurements without orphaning a live worker")
    print("PASS server gaps, collection timing, launcher exit, replacement, reuse and independent work")
}

func testMidReadExits() {
    let fake = FakeProcesses()
    var sampler = Sampler(source: fake, uid: 501, monitor: 99)
    var now: UInt64 = 0
    func read() -> Readings {
        now += 1000
        return sampler.poll(clock: { now }).total
    }
    _ = read()
    fake.recheck = { $0.id.pid == 3 ? fakeRow(3, 2, name: "true") : $0 }
    fake.counters[3] = fakeUsage(180)
    fake.counters[2] = fakeUsage(200, child: 800)
    let exec = read()
    check(exec.cpuPercent == 90 && exec.uncertainCPU == 80 && !exec.partialCPU, "same worker after exec")
    fake.recheck = { $0.id.pid == 3 ? nil : $0 }
    fake.counters[3] = nil
    fake.counters[2] = fakeUsage(210, child: 1980)
    let gone = read()
    check(gone.cpuPercent == 101 && gone.uncertainCPU == 100, "keep parent work minus previously measured exit")
    fake.processes.removeLast()
    check(read().cpuPercent == 0, "concurrent exit credited once")
    print("PASS verified exec and leaf exit during both scans preserve parent CPU")
}

private func testDesktopDockerAndQuiet(agent: Agent, host: ProcessRow, root: ProcessRow, paths: [Int32: String]) {
    let fake = FakeProcesses()
    fake.paths = paths
    fake.processes = [host, root, fakeRow(4, 3, tty: false, start: 3, name: "docker"),
                      fakeRow(5, 3, tty: false, start: 4, name: "cargo"),
                      fakeRow(6, 1, tty: false, start: 5, name: "Virtual Machine Service")]
    fake.desktopThreads[root.id] = 2
    var sampler = Sampler(source: fake, uid: 501, monitor: 99)
    let second = UInt64((1 / MachClock.secondsPerTick).rounded())
    for time in 0...53 {
        let active = UInt64(min(6, max(time - 15, 0)))
        let resumed = UInt64(max(0, time - 51))
        fake.counters = [3: fakeUsage(0, ram: 100), 4: fakeUsage(active * second / 20, ram: 20),
                         5: fakeUsage(resumed * second / 20, ram: 30),
                         6: fakeUsage(UInt64(time) * second * 309 / 100, ram: 4096 << 20)]
        let snapshot = sampler.poll(clock: { UInt64(time) * second })
        let pet = snapshot.sessions[0]
        check(snapshot.sessions.count == 1 && pet.agent == agent && pet.desktopThreads == 2 &&
              pet.hasDockerClient && snapshot.total.ramBytes == 150 &&
              (snapshot.total.cpuPercent ?? 0) <= 5.001 && snapshot.serverNote == nil,
              "only direct children count even with 309% CPU outside the host")
        switch time {
        case 21, 53: check(pet.state == .active, "either desktop worker can drive the same pet")
        case 50: check(pet.state != .recentlyQuiet, "wait for full quiet period")
        case 51, 52: check(pet.state == .recentlyQuiet, "a busy VM cannot prevent the local quiet cue")
        default: break
        }
    }
    print("PASS \(agent.rawValue) two threads, local Docker burst, external VM, quiet cue and other worker resume")
}

func testDockerOwnership() {
    let source = FakeProcesses()
    let server = fakeRow(4, 1, tty: false, start: 2, name: "codex")
    source.processes = [fakeRow(2, 1), server, fakeRow(6, 4, tty: false, start: 3, name: "docker-buildx"),
                        fakeRow(7, 1, tty: false, name: "docker"), fakeRow(8, 1, tty: false, name: "com.docker.backend")]
    source.paths = [2: "/usr/local/bin/codex", 3: "/usr/local/bin/codex",
                    4: FileManager.default.homeDirectoryForCurrentUser.path +
                       "/.codex/packages/app-server-daemon/releases/0.180.0-aarch64-apple-darwin/bin/codex"]
    source.server = server.id
    source.counters = [2: fakeUsage(0, ram: 20), 3: fakeUsage(0, ram: 21), 4: fakeUsage(0, ram: 100),
                       6: fakeUsage(0, ram: 35), 7: fakeUsage(0, ram: 30), 8: fakeUsage(0, ram: 1000)]
    source.directories = [2: "/project/api", 3: "/project/web", 6: "/somewhere"]
    var sampler = Sampler(source: source, uid: 501, monitor: 99)
    var tick: UInt64 = 0
    func read() -> Snapshot {
        tick += 1000
        return sampler.poll(clock: { tick })
    }
    let alone = read()
    check(alone.sessions[0].hasDockerClient && alone.estimate(for: alone.sessions[0]) == .soleTerminal &&
          alone.total.ramBytes == 155, "sole terminal receives Docker client, no unrelated Docker processes")
    source.processes.append(fakeRow(3, 1))
    source.directories[6] = "/project/web/tools"
    let matched = read()
    check(matched.sessions.map(\.hasDockerClient) == [false,true] &&
          matched.estimate(for: matched.sessions[1]) == .folderMatch &&
          matched.total.ramBytes == 176, "only the matching terminal gets the cube")
    source.directories[2] = "/project/web"
    let ambiguous = read()
    check(!ambiguous.sessions.contains(where: \.hasDockerClient) &&
          ambiguous.sharedFootnote?.readings.ramBytes == 35 && ambiguous.serverNote?.readings.ramBytes == 100 &&
          ambiguous.total.ramBytes == 176 && ambiguous.totalHelp(.ram).contains(Session.dockerNote) &&
          ambiguous.sharedFootnote?.help(.cpu).contains(Session.dockerNote) == true,
          "ambiguous Docker client is counted once, with the exclusion visible in help")
    source.processes.removeAll { $0.id.pid == 6 }
    source.counters[6] = nil
    let ended = read()
    check(ended.sharedFootnote == nil && !ended.totalHelp(.cpu).contains(Session.dockerNote) &&
          ended.total.ramBytes == 141, "client exit clears hint even with an unrelated Docker process still running")
    print("PASS sole, matched, unmatched and exited Codex Docker clients")
}

func testStartupRouting() {
    let tick = UInt64((1 / MachClock.secondsPerTick).rounded())
    let bin = FileManager.default.homeDirectoryForCurrentUser.path +
        "/.codex/packages/app-server-daemon/releases/0.180.0-aarch64-apple-darwin/bin/"
    let app = fakeRow(2, 1), docs = fakeRow(3, 1), server = fakeRow(4, 2, tty: false, name: "codex")
    let existing = fakeRow(5, 4, tty: false), arriving = fakeRow(6, 4, tty: false)
    func verify(_ data: Readings, rate: Double, excluded: UInt64) {
        let seconds = Double(excluded) * MachClock.secondsPerTick
        let flagged = excluded > 0
        check(abs((data.cpuPercent ?? -1) - rate) < 0.000001 &&
              abs(data.unplacedCPUSeconds - seconds) < 1e-10, "worker share and excluded seconds counted once")
        check(data.partialCPU == flagged && data.issues.contains(.startup) == flagged &&
              Format.panelExplanation(data, metric: .cpu).contains(Issue.startup.rawValue) == flagged &&
              !Format.panelExplanation(data, metric: .ram).contains(Issue.startup.rawValue),
              "keep startup warnings with their CPU share")
    }
    func sample(cores: Int, _ workers: (ProcessRow, String, Usage)...) -> Snapshot {
        let source = FakeProcesses()
        source.server = server.id
        source.paths = [2: "/usr/local/bin/codex", 3: "/usr/local/bin/codex",
                        4: bin + "codex", 8: bin + "codex-code-mode-host"]
        source.directories = [2: "/app", 3: "/docs", 5: "/docs"]
        source.processes = [app, docs, server, existing]
        source.counters = [2: fakeUsage(0), 3: fakeUsage(0), 4: fakeUsage(0), 5: fakeUsage(0)]
        var sampler = Sampler(source: source, uid: 501, monitor: 99)
        let capacity = Capacity(physicalMemoryBytes: 16 << 30, activeLogicalCPUs: cores)
        func read(_ n: UInt64) -> Snapshot {
            var first = true
            return sampler.poll(capacity: capacity, clock: {
                defer { first = false }
                return n * tick - (first ? tick / 100 : 0)
            })
        }
        _ = read(1)
        _ = read(2)
        source.counters[5] = fakeUsage(tick / 4)
        for (worker, directory, usage) in workers {
            source.processes.append(worker)
            source.directories[worker.id.pid] = directory
            source.counters[Int(worker.id.pid)] = usage
        }
        let result = read(3)
        verify(result.sessions.first { $0.id == docs.id }!.readings, rate: 25, excluded: 0)
        verify(read(4).total, rate: 0, excluded: 0)
        return result
    }
    for cores in [2, 4, 8, 16] {
        for matched in [false, true] {
            for age in [0, tick / 2500, tick / 1000, tick / 200] {
                for cost in [tick / 500, tick / 2] {
                    let usage = fakeUsage(cost, start: 2 * tick - age)
                    let result = sample(cores: cores, (arriving, matched ? "/app" : "/other", usage))
                    let withheld = min(cost, age * UInt64(cores))
                    let rate = 100 * Double(cost - withheld) / Double(tick)
                    verify(result.total, rate: 25 + rate, excluded: withheld)
                    verify(result.sessions.first { $0.id == app.id }!.readings,
                           rate: matched ? rate : 0, excluded: matched ? withheld : 0)
                    verify(result.serverNote!.readings, rate: 0, excluded: 0)
                    if matched {
                        check(result.sharedFootnote == nil, "known worker leaves no unmatched amount")
                    } else {
                        verify(result.sharedFootnote!.readings, rate: rate, excluded: withheld)
                    }
                }
            }
        }
    }
    // Three simultaneous starts. The first worker also has a child
    // receipt. A bundled helper stays with the server even in /docs.
    let ms = tick / 1000
    let other = fakeRow(7, 4, tty: false)
    let helper = fakeRow(8, 4, tty: false, name: "codex-code-mode-host")
    let mixed = sample(cores: 8,
        (arriving, "/app", fakeUsage(10 * ms, child: 20 * ms, start: 2 * tick - 5 * ms)),
        (other, "/other", fakeUsage(40 * ms, start: 2 * tick - ms)),
        (helper, "/docs", fakeUsage(250 * ms, start: 2 * tick - 2 * ms)))
    verify(mixed.sessions.first { $0.id == app.id }!.readings, rate: 0, excluded: 30 * ms)
    verify(mixed.sharedFootnote!.readings, rate: 3.2, excluded: 8 * ms)
    verify(mixed.serverNote!.readings, rate: 23.4, excluded: 16 * ms)
    verify(mixed.total, rate: 51.6, excluded: 54 * ms)
    print("PASS L104 matched, unmatched and server startup ownership, rates, warnings and next polls")
}

func testLiveWaitCancellation() {
    let parent = fakeRow(2, 1, start: 2)
    let leaf = fakeRow(3, 2, start: 3)
    let peer = fakeRow(4, 2, start: 4)
    func live(_ ticks: UInt64, _ birth: UInt64, child: UInt64 = 0) -> Usage {
        var value = fakeUsage(ticks, child: child, start: birth)
        value.childElapsed = 0
        value.exitTicks = 0
        value.readTicks = 900
        return value
    }
    let initial = Counters(time: 1000, usage: [parent.id: live(0, 2), leaf.id: live(300, 3),
                                              peer.id: live(0, 4)], members: [parent, leaf, peer])!
    var missing = Counters(time: 2000, usage: [parent.id: live(10, 2), peer.id: live(0, 4)],
                           members: [parent, peer])!
    _ = missing.interval(since: initial, cpus: 8, unconfirmed: [leaf.id])
    check(missing.pending[parent.id] == 300, "L187 wait remains while worker unconfirmed")
    enum Return: CaseIterable { case same, otherParent, reused, changedLifetime, regressed, exited }
    for kind in Return.allCases {
        let row = fakeRow(3, kind == .otherParent ? 4 : 2, start: kind == .reused ? 8 : 3)
        var value = live(kind == .regressed ? 290 : 330, kind == .changedLifetime ? 90 : 3)
        if kind == .exited { value.exitTicks = 2500 }
        var back = Counters(time: 3000, usage: [parent.id: live(20, 2), row.id: value, peer.id: live(0, 4)],
                            members: [parent, row, peer])!
        _ = back.interval(since: missing, cpus: 8)
        check(back.pending.isEmpty == (kind == .same), "L187 strict return validation \(kind)")
        guard kind == .same else { continue }
        for delayed in [false, true] {
            var previous = back
            if delayed {
                var exit = value
                exit.exitTicks = 3500
                var waiting = Counters(time: 4000, usage: [parent.id: live(30, 2)], members: [parent])!
                _ = waiting.interval(since: previous, cpus: 8, collected: [peer.id], exits: [leaf.id: exit])
                check(waiting.pending[parent.id] == 330, "L187 genuine wait has one payment")
                previous = waiting
            }
            // The wait includes the entire worker plus 41 ticks from
            // another job. The next job must also pass through intact.
            for (index, extra) in [41, 23].enumerated() {
                let tick = previous.time + 1000
                let total: UInt64 = index == 0 ? 371 : 394
                var next = Counters(time: tick, usage: [parent.id: live(tick / 100 - 10, 2, child: total)],
                                    members: [parent])!
                let interval = next.interval(since: previous, cpus: 8,
                                             collected: index == 0 ? [leaf.id, peer.id] : [])
                check(next.pending.isEmpty && interval?.transferShortfall == false &&
                      interval?.confirmed == 1 && interval?.uncertain == Double(extra) / 10,
                      "L187 independent receipts survive worker collection exactly once")
                previous = next
            }
        }
    }
    print("PASS L187 verified return, parent change, PID reuse, immediate and delayed independent receipts")
}
