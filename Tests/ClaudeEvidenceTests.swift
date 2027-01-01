import Foundation

func testClaudeEvidence() throws {
    let second = UInt64((1 / MachClock.secondsPerTick).rounded())
    let root = fakeRow(2, 1, start: 10, name: "claude")
    let child = fakeRow(3, 2, start: 11, name: "claude")
    let busy = ClaudeSession(name: "builder", working: true)

    // L132. An independent session can itself use a recognized CLI. Keep
    // the same identity whether the tool arrives first or between polls.
    for registration in [root, child] {
        for tool in ["claude", "codex"] {
            for reverse in [false, true] {
                let source = FakeProcesses()
                let worker = fakeRow(4, registration.id.pid, tty: false, start: 12)
                let shell = fakeRow(5, registration.id.pid, start: 13, name: "sh")
                let nested = fakeRow(6, 5, start: 14, name: tool)
                source.processes = [root, worker, shell]
                if registration == child { source.processes.append(child) }
                if reverse { source.processes.reverse() }
                source.paths = [2: "/pkg/bin/claude", 3: "/pkg/claude", 6: "/opt/homebrew/bin/" + tool]
                source.registrations[registration.id] = busy
                source.counters = [2: fakeUsage(0, ram: 10), 3: fakeUsage(0, ram: 100),
                                   4: fakeUsage(0, ram: 30), 5: fakeUsage(0, ram: 5)]
                var sampler = Sampler(source: source, uid: 501, monitor: 99)
                func poll(_ time: UInt64) -> Snapshot { sampler.poll(clock: { time * second }) }
                var before = poll(1)
                before.setHidden(true, for: root.id)
                source.processes.insert(nested, at: reverse ? 0 : source.processes.count)
                source.counters[6] = fakeUsage(0, ram: 2)
                var cold = Sampler(source: source, uid: 501, monitor: 99)
                let first = cold.poll(clock: { second })
                let total: UInt64 = registration == root ? 47 : 147
                check(first.sessions.map(\.id) == [root.id] && first.total.ramBytes == total,
                      "registered Claude owns its nested tool on first discovery")
                var misses = registration == child ? (reverse ? 2 : 1) : 0
                source.recheck = { row in
                    if row == child && misses > 0 { misses -= 1; return nil }
                    return row
                }
                for time in 2...20 {
                    before = poll(UInt64(time)).keepingOrder(of: before)
                    check(before.sessions.map(\.id) == [root.id] && before.hiddenCount == 1 &&
                          before.sessions[0].label == "builder" && before.sessions[0].state == .neutral &&
                          before.total.ramBytes == total && before.leftBehind.count == 0,
                          "registered Claude keeps its label, busy state, hidden choice and full tree")
                }
                // The verified direct child remains attached during a
                // registration gap. Keep the branch but clear borrowed signals.
                source.registrations[registration.id] = nil
                for time in 21...39 {
                    before = poll(UInt64(time)).keepingOrder(of: before)
                    check(before.sessions.map(\.id) == [root.id] && before.hiddenCount == 1 &&
                          before.sessions[0].label == (registration == child ? "docs" : "builder") &&
                          before.total.ramBytes == total, "registration gap keeps the confirmed branch")
                }
                check(before.sessions[0].state == .quiet, "registration gap cannot reuse a busy signal")
                source.registrations[registration.id] = busy
                source.counters[4] = fakeUsage(second / 2, ram: 30)
                let active = poll(40).keepingOrder(of: before)
                check(active.total.cpuPercent == 50 && !active.total.partialCPU &&
                      active.sessions.first?.label == "builder", "nested tool retains worker CPU on recovery")
                source.processes.removeAll { $0 == nested }
                source.counters[6] = nil
                let after = poll(41).keepingOrder(of: active)
                check(after.sessions.map(\.id) == [root.id] && after.hiddenCount == 1 &&
                      after.total.ramBytes == total - 2 && after.leftBehind.count == 0,
                      "exiting nested tool leaves the same hidden Claude session")
            }
        }
    }

    // L136. Keep a previously verified branch when another child arrives.
    // Direct, independently recognized terminals split out. The CLI below
    // the registered child remains a tool in every case.
    for peer in ["claude", "codex"] {
        let f = FakeProcesses()
        let worker = fakeRow(4, 3, tty: false, start: 12)
        let shell = fakeRow(5, 3, start: 13, name: "sh")
        let tool = fakeRow(6, 5, start: 14, name: "codex")
        let sibling = fakeRow(7, 2, start: 15, name: "claude")
        let custom = "/vendor/releases/2.1.358"
        f.processes = [root, child, worker, shell, tool]
        f.paths = [2: "/pkg/bin/claude", 3: custom, 6: "/opt/homebrew/bin/codex", 7: "/other/claude"]
        f.counters = [2: fakeUsage(0, ram: 10), 3: fakeUsage(0, ram: 100), 4: fakeUsage(0, ram: 20),
                      5: fakeUsage(0, ram: 10), 6: fakeUsage(0, ram: 5), 7: fakeUsage(0, ram: 31)]
        f.registrations[child.id] = busy
        var live = Sampler(source: f, uid: 501, monitor: 99)
        var tick: UInt64 = 0
        func step() -> Snapshot {
            tick += second
            return live.poll(clock: { tick })
        }
        var previous = step()
        check(previous.sessions.first?.label == "builder", "L136 versioned provider with valid registration")
        previous.setHidden(true, for: root.id)
        f.omitted = 5
        previous = step().keepingOrder(of: previous)
        f.omitted = nil
        f.registrations.removeAll()
        previous = step().keepingOrder(of: previous)
        check(previous.total.ramBytes == 145 && previous.hiddenCount == 1 &&
              previous.sessions.first?.label == "docs", "L136 shell miss then registration gap")
        f.registrations[child.id] = busy
        f.processes.insert(sibling, at: 0)
        var cold = Sampler(source: f, uid: 501, monitor: 99)
        check(cold.poll(clock: { tick }).sessions.map(\.id) == [tool.id], "L136 no borrowed proof on cold ambiguity")
        f.paths[3] = nil
        for _ in 1...20 {
            previous = step().keepingOrder(of: previous)
            check(previous.sessions.map(\.id) == [root.id] && previous.total.ramBytes == 176 &&
                  previous.hiddenCount == 1 && previous.sessions[0].label == "docs",
                  "L136 ambiguity retains the attached branch without a borrowed label")
        }
        check(previous.sessions.first?.state == .quiet, "L136 ambiguity cannot lend busy activity")
        f.paths[3] = custom
        // L146. Neither an unavailable attachment check nor a failed
        // final launcher check should let the nested tool become a root.
        for fault in ["provider path", "provider row", "launcher row", "final row", "prior scan"] {
            var trial = live
            var time = tick
            if fault == "prior scan" {
                f.failed = true
                time += second
                _ = trial.poll(clock: { time })
                f.failed = false
            }
            let scans = f.scans
            var missed = 0
            var launcherChecks = 0
            f.readPath = { pid, path in
                if pid == root.id.pid && missed < 2 { missed += 1; return nil }
                if missed == 2 && fault == "provider path" && pid == child.id.pid { missed += 1; return nil }
                return path
            }
            f.recheck = { row in
                guard missed == 2 else { return row }
                if row == root { launcherChecks += 1 }
                if (fault == "provider row" && row == child) ||
                    (fault == "launcher row" && row == root) ||
                    (fault == "final row" && row == root && launcherChecks == 2) {
                    missed += 1
                    return nil
                }
                return row
            }
            var snapshot = trial.poll(clock: { time + second }).keepingOrder(of: previous)
            f.readPath = nil
            f.recheck = nil
            check(f.scans == scans + 2 && missed == (fault == "prior scan" ? 2 : 3), "L146 one retry for " + fault)
            for offset in 2...4 {
                check(snapshot.hidden.map(\.id) == [root.id] && snapshot.visible.isEmpty &&
                      snapshot.total.ramBytes == 176 && snapshot.leftBehind.count == 0,
                      "L146 complete hidden branch after " + fault)
                snapshot = trial.poll(clock: { time + UInt64(offset) * second }).keepingOrder(of: snapshot)
            }
        }
        for misses in [2, 100] {
            var remaining = misses
            f.readPath = { pid, path in
                if pid == 2 && remaining > 0 { remaining -= 1; return nil }
                return path
            }
            previous = step().keepingOrder(of: previous)
            check(previous.hidden.map(\.id) == [root.id], "L141 keep only the verified slot")
            if misses == 100 {
                check(previous.total.partialRAM && previous.total.partialCPU && previous.sessions[0].readings.issues.contains(.launcher) &&
                      previous.sessions[0].readings.ramBytes == nil && previous.sessions[0].label == "docs",
                      "L141 no stale measurements or name without the executable")
            }
            f.readPath = nil
            for _ in 0..<6 {
                previous = step().keepingOrder(of: previous)
                check(previous.hidden.map(\.id) == [root.id] && previous.total.ramBytes == 176,
                      "L141 ambiguous branch restored with all workers")
            }
        }
        var expired = live
        f.paths[2] = nil
        _ = expired.poll(clock: { tick + second })
        check(expired.poll(clock: { tick + second * 2 }).sessions.map(\.id) == [tool.id],
              "L141 one unknown poll cannot become permanent proof")
        var changed = live
        f.paths[3] = "/different/claude"
        check(changed.poll(clock: { tick + second }).sessions.map(\.id) == [tool.id],
              "L141 a confirmed provider change prevents a hold")
        f.paths[3] = custom
        f.paths[2] = "/other/tool"
        var incompatible = live
        check(incompatible.poll(clock: { tick + second }).sessions.map(\.id) == [tool.id],
              "L141 an incompatible launcher is conclusive")
        f.paths[2] = "/pkg/bin/claude"
        f.paths[7] = "/opt/homebrew/bin/" + peer
        for _ in 1...3 {
            previous = step().keepingOrder(of: previous)
            check(previous.hidden.map(\.id) == [root.id] && previous.hiddenTotal.ramBytes == 145 &&
                  previous.visible.map(\.id) == [sibling.id] && previous.visible[0].readings.ramBytes == 31 &&
                  previous.total.ramBytes == 176 && previous.leftBehind.count == 0,
                  "L136 independent \(peer) beside the provider, nested tool stays in the original branch")
        }
        f.processes.removeAll { $0 == sibling }
        f.counters[7] = nil
        check(step().sessions.first?.label == "builder", "L136 unambiguous source recovers")
        f.paths[3] = "/other/provider/claude"
        for _ in 1...3 {
            check(step().sessions.map(\.id) == [tool.id], "L136 confirmed exec cannot reuse stale registration")
        }
    }
    // No nested tool here. A real ownership transfer has its own retry.
    let isolated = FakeProcesses()
    isolated.processes = [root, child]
    isolated.paths = [2: "/pkg/bin/claude", 3: "/pkg/claude"]
    isolated.registrations[child.id] = busy
    var verified = Sampler(source: isolated, uid: 501, monitor: 99)
    check(verified.poll(clock: { second }).sessions.first?.label == "builder", "L146 verified provider")
    isolated.paths[2] = nil
    for contradiction in [fakeRow(3, 1, start: 11, name: "claude"), fakeRow(3, 2, start: 99, name: "claude"),
                          fakeRow(3, 2, uid: 502, start: 11, name: "claude"), nil] {
        var trial = verified
        let scans = isolated.scans
        isolated.processes = [root, contradiction].compactMap { $0 }
        if contradiction == nil { isolated.goneFromList.insert(child.id.pid) }
        let snap = trial.poll(clock: { second * 2 })
        check(isolated.scans == scans + 1 && snap.sessions.isEmpty,
              "L146 confirmed exit, detachment, PID reuse or different user retires the attachment")
    }
    print("PASS L136 and L146 ambiguous siblings, attachment checks, registration and compound read recovery")

    // L135. Only a name from this exact root can survive a missing read.
    let source = FakeProcesses()
    source.processes = [root, child]
    source.paths = [2: "/pkg/bin/claude", 3: "/pkg/claude"]
    source.registrations[child.id] = busy
    var sampler = Sampler(source: source, uid: 501, monitor: 99)
    func poll(_ time: UInt64) -> Snapshot { sampler.poll(clock: { time * second }) }
    check(poll(1).sessions.first?.label == "builder", "direct child supplies a short name")
    source.processes = [root]
    source.counters[3] = nil
    source.paths[2] = "/opt/homebrew/bin/claude"
    check(poll(2).sessions.first?.label == "docs", "an exec cannot preserve a borrowed name after child exit")
    source.registrations[root.id] = ClaudeSession(name: "owner", working: true)
    check(poll(3).sessions.first?.label == "owner", "own registration replaces a borrowed name")
    source.registrations[root.id] = nil
    source.processes.append(child)
    source.counters[3] = fakeUsage(0)
    for time in 4...20 {
        check(poll(UInt64(time)).sessions.first?.label == "owner", "an unreadable own registration keeps its name")
    }
    check(poll(21).sessions.first?.state == .quiet, "no old busy signal or nested child's activity on a missing read")

    // A provider can disappear between discovery and the final leaf
    // check on the second scan. Drop both borrowed signals immediately.
    let race = FakeProcesses()
    let sibling = fakeRow(5, 2, tty: false, start: 12)
    race.processes = [root, child, sibling]
    race.paths = [2: "/pkg/bin/claude", 3: "/pkg/claude"]
    race.registrations[child.id] = busy
    race.counters[5] = fakeUsage(0)
    var retry = Sampler(source: race, uid: 501, monitor: 99)
    check(retry.poll(clock: { second }).sessions.first?.label == "builder", "initial borrowed source")
    race.counters[5] = nil
    let finalScan = race.scans + 2
    race.onRead = { [unowned race] pid in
        if race.scans == finalScan && pid == root.id.pid {
            race.processes = [root, sibling]
            race.counters[5] = fakeUsage(0)
            race.counters[3] = nil
            race.registrations.removeAll()
        }
    }
    let gone = retry.poll(clock: { second * 2 })
    check(race.scans == finalScan && gone.sessions.first?.label == "docs" &&
          gone.sessions.first?.processes.map(\.pid).sorted() == [2, 5],
          "L135 lost provider cannot lend its name during retry")

    // A symlink to the launcher must not silence a registered native child.
    let files = FileManager.default
    let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    let outer = home.appendingPathComponent("pkg/bin/claude")
    let link = home.appendingPathComponent(".local/bin/claude")
    try files.createDirectory(at: home, withIntermediateDirectories: false)
    defer { try? files.removeItem(at: home) }
    for url in [outer, link] {
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    }
    try Data().write(to: outer)
    try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: outer.path)
    try files.createSymbolicLink(at: link, withDestinationURL: outer)
    source.paths[2] = outer.path
    let linked = Discovery.trees(source.processes, uid: 501, monitor: 99, paths: Executables(home: home.path),
                                 claude: source, executable: source.executable)
    check(linked.count == 1 && !linked[0].suffixOnly && linked[0].claude?.source == child.id &&
          linked[0].claude?.session?.working == true, "linked launcher retains direct native child's registration")
    // L131. Two marked standalone servers surround a custom terminal.
    // Reloading both together must not let the superseded middle launcher
    // suppress the outer root for one poll.
    for agent in ["claude", "codex"] {
        let nested = FakeProcesses()
        let outer = fakeRow(3, 2, tty: false, start: 11, name: "codex")
        let launcher = fakeRow(4, 3, start: 12, name: agent)
        let inner = fakeRow(5, 4, tty: false, start: 13, name: "codex")
        let native = files.homeDirectoryForCurrentUser.path +
            "/.codex/packages/standalone/releases/0.182.0-aarch64-apple-darwin/bin/codex"
        nested.processes = [root, outer, launcher, inner]
        nested.paths = [3: native, 4: "/custom/bin/" + agent, 5: native]
        nested.counters = [3: fakeUsage(0, ram: 1), 4: fakeUsage(0, ram: 2), 5: fakeUsage(0, ram: 4)]
        var scan = Sampler(source: nested, uid: 501, monitor: 99)
        for (i, marker) in [1, 1, 0, 0, 0, 1, 1].enumerated() {
            nested.desktopThreads = [outer.id: marker, inner.id: marker]
            let result = scan.poll(clock: { second * UInt64(i + 1) })
            check(result.sessions.map(\.id) == [marker == 1 ? outer.id : launcher.id] &&
                  result.total.ramBytes == (marker == 1 ? 7 : 6) && result.leftBehind.count == 0,
                  "only a surviving terminal can suppress an outer standalone server")
        }
    }
    print("PASS L132 and L135 registered Claude roots, nested tools, hidden choices, aliases and name provenance")
}

func testTerminalPeerHide() {
    let second = UInt64((1 / MachClock.secondsPerTick).rounded())
    let launcher = fakeRow(2, 1, start: 2, name: "claude")
    let provider = fakeRow(3, 2, start: 3, name: "claude")
    let peer = fakeRow(4, 2, start: 4, name: "codex")
    let path = "/opt/homebrew/bin/codex"
    for reverse in [false, true] {
        for mode in ["same", "reuse", "exit", "owner", "exec", "wake", "twice"] {
            let f = FakeProcesses()
            f.processes = [launcher, provider, peer]
            if reverse { f.processes.reverse() }
            f.registrations[provider.id] = ClaudeSession(name: "builder", working: true)
            f.paths = [2: "/pkg/bin/claude", 3: "/pkg/claude", 4: path]
            f.counters = [2: fakeUsage(0, ram: 45), 3: fakeUsage(0, ram: 100), 4: fakeUsage(0, ram: 31)]
            var sampler = Sampler(source: f, uid: 501, monitor: 99)
            var tick = second
            var snapshot = sampler.poll(clock: { tick })
            func advance() {
                tick += second
                snapshot = sampler.poll(woke: mode == "wake" && tick == 2 * second, clock: { tick })
                    .keepingOrder(of: snapshot)
            }
            snapshot.setHidden(true, for: launcher.id)
            snapshot.setHidden(true, for: peer.id)
            check(snapshot.hiddenCount == 2, "L149 hidden peer and launcher")
            f.paths[4] = nil
            if mode == "exit" { f.processes.removeAll { $0 == peer } }
            advance()
            check(snapshot.hiddenCount == 1 && snapshot.total.ramBytes == (mode == "exit" ? 145 : 176),
                  "L149 no phantom peer during one missing lookup")
            if mode == "twice" { advance() }
            if ["exit", "reuse", "owner"].contains(mode) {
                f.processes.removeAll { $0 == peer }
                f.processes.append(fakeRow(4, mode == "owner" ? 1 : 2, start: mode == "owner" ? 4 : 9, name: "codex"))
            }
            f.paths[4] = mode == "exec" ? "/usr/local/bin/codex" : path
            f.counters[4] = fakeUsage(0, ram: 93)
            for _ in 0..<7 {
                advance()
                check(snapshot.sessions.count == 2 && snapshot.total.ramBytes == 238 &&
                      snapshot.hiddenCount == (mode == "same" ? 2 : 1), "L149 fresh usage and Hide \(mode)")
            }
        }
    }
    print("PASS L149 a missed terminal lookup preserves Hide only for the same independent peer")
}
