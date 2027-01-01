import Foundation

private let release = FileManager.default.homeDirectoryForCurrentUser.path +
    "/.codex/packages/standalone/releases/0.180.0-aarch64-apple-darwin/bin/codex"
private let second = UInt64((1 / MachClock.secondsPerTick).rounded())

func testConnectedHandoffs() {
    // L131. The worker has already been paid as a live process. The physical
    // tree stays intact through a change in which launch path is recognized.
    for reverse in [false, true] {
        for history in [false, true] {
            for mode in ["exec", "path", "terminal", "marker"] {
                for collect in [4, 5, 7] {
                    let source = FakeProcesses()
                    let standalone = mode == "marker"
                    let host = fakeRow(2, 1, tty: false, start: 2, name: "host")
                    let outer = fakeRow(3, 2, tty: !standalone, start: 3, name: "codex")
                    let worker = fakeRow(5, 4, tty: false, start: 5, name: "builder")
                    var sampler = Sampler(source: source, uid: 501, monitor: 99)
                    for tick in 0...9 {
                        let wrapper = (history && tick == 0) || tick >= 5
                        let child = fakeRow(4, 3, tty: !standalone && !(mode == "terminal" && wrapper),
                                            start: 4, name: "codex")
                        source.processes = [host, outer, child]
                        if tick < collect { source.processes.append(worker) }
                        if reverse { source.processes.reverse() }
                        source.paths = [3: standalone ? release : "/custom/bin/codex", 4: "/opt/homebrew/bin/codex"]
                        if standalone {
                            source.paths[4] = release
                            source.desktopThreads[outer.id] = wrapper ? 1 : 0
                            source.desktopThreads[child.id] = 1
                        } else if wrapper && mode != "terminal" {
                            source.paths[4] = mode == "path" ? nil : "/other/bin/codex"
                        }
                        let paid = tick >= collect ? second / 2 : 0
                        // A different, fresh wait can arrive on the same
                        // tick as the older worker's receipt.
                        let extra = history && tick >= 5 ? second / 20 : 0
                        source.counters = [
                            3: fakeUsage(second, ram: 4, start: 3),
                            4: fakeUsage(tick >= 5 ? second / 8 : 0, child: paid + extra + (tick >= 9 ? second / 10 : 0),
                                         ram: 2, start: 4)
                        ]
                        if tick < collect {
                            source.counters[5] = fakeUsage(tick >= 2 ? second / 2 : 0, ram: 512, start: 5)
                        }
                        let snapshot = sampler.poll(clock: { UInt64(tick + 10) * second })
                        let bytes: UInt64 = (wrapper ? 6 : 2) + (tick < collect ? 512 : 0)
                        let label = "L131 \(mode) history=\(history) collect=\(collect) tick=\(tick)"
                        check(snapshot.sessions.map(\.id) == [wrapper ? outer.id : child.id] &&
                              snapshot.leftBehind.count == 0 && snapshot.total.ramBytes == bytes, label + " membership")
                        let expected = tick == 2 ? 50.0 : tick == 5 ? 12.5 : tick == 9 ? 10.0 : 0.0
                        if tick > 1 {
                            check(abs((snapshot.total.cpuPercent ?? -1) - expected) < 0.001, label + " CPU")
                            let untimed = history && tick == 5 ? 0.05 : 0.0
                            check(abs(snapshot.total.unplacedCPUSeconds - untimed) < 0.0001,
                                  label + " unplaced seconds")
                        }
                    }
                }
            }
        }
    }
    // The former root can still be verified even when its last usage
    // read fails. Its parent collects both its own and its worker's time.
    for wait in [4, 5] {
        let f = FakeProcesses()
        let outer = fakeRow(10, 1, start: 10, name: "codex")
        let inner = fakeRow(20, 10, start: 20, name: "codex")
        let worker = fakeRow(50, 20, tty: false, start: 50)
        var sampler = Sampler(source: f, uid: 501, monitor: 99)
        for tick in 0...8 {
            f.processes = [outer]
            f.paths = [10: "/custom/bin/codex", 20: tick < 4 ? "/opt/homebrew/bin/codex" : "/other/bin/codex"]
            let collected = tick >= 5 ? second * 3 / 4 : 0
            f.counters = [10: fakeUsage(second, child: collected + (tick >= 8 ? second / 8 : 0), start: 10)]
            if tick < 5 { f.processes.append(inner) }
            if tick < 4 { f.counters[20] = fakeUsage(second / 20, start: 20) }
            if tick < wait {
                f.processes.append(worker)
                f.counters[50] = fakeUsage(tick >= 2 ? second * 7 / 10 : 0, start: 50)
            }
            let result = sampler.poll(clock: { UInt64(tick + 10) * second })
            if tick >= 5 {
                let expected = tick == 8 ? 12.5 : 0.0
                check(abs((result.total.cpuPercent ?? 0) - expected) < 0.001 &&
                      result.total.unplacedCPUSeconds == 0, "L131 missing counter on transfer tick \(tick)")
            }
        }
    }
    print("PASS L131 attached workers, verified direct deltas and collection before, during and after root change")
}

func testHandoffIdentityRetry() {
    for missing: Int32 in [2, 3, 4, 5] {
        for misses in 1...((missing == 3 || missing == 4) ? 3 : 2) {
            let f = FakeProcesses()
            let wrapper = fakeRow(2, 1, start: 2, name: "codex")
            let child = fakeRow(3, 2, start: 3, name: "codex")
            let shell = fakeRow(4, 3, tty: false, start: 4, name: "sh")
            let worker = fakeRow(5, 4, tty: false, start: 5)
            var sampler = Sampler(source: f, uid: 501, monitor: 99)
            for tick in 1...12 {
                f.processes = [wrapper, child, shell]
                f.paths = [2: "/outer/bin/codex", 3: tick >= 4 ? "/other/bin/codex" : "/opt/homebrew/bin/codex"]
                let paid = tick >= 2 ? second * 7 / 10 : 0
                f.counters = [2: fakeUsage(0, ram: 11, start: 2), 3: fakeUsage(0, ram: 12, start: 3),
                              4: fakeUsage(0, child: tick >= 10 ? paid : 0, ram: 16, start: 4)]
                if tick < 10 {
                    f.processes.append(worker)
                    f.counters[5] = fakeUsage(paid, ram: 64, start: 5)
                }
                // The third variant also loses the intermediate row in
                // both lists. Its child still names it and usage is live.
                f.omitted = tick == 4 && misses == 3 ? missing : nil
                var remaining = tick == 4 ? misses : 0
                f.recheck = { row in
                    guard row.id.pid == missing && (remaining > 0 || (tick == 4 && misses == 3)) else { return row }
                    remaining -= 1
                    return nil
                }
                let snap = sampler.poll(clock: { UInt64(tick + 10) * second })
                let context = "L131 failed check on \(missing), \(misses) misses, tick \(tick)"
                check(snap.leftBehind.count == 0, context + " false detachment")
                if tick == 4 && misses >= 2 {
                    check(snap.scanFailed && snap.total.ramBytes == nil, context + " unresolved scan")
                    continue
                }
                check(!snap.scanFailed && snap.total.ramBytes == (tick < 4 ? 92 : tick < 10 ? 103 : 39),
                      context + " full branch")
                if tick >= 6 {
                    check(snap.total.cpuPercent == 0 && snap.total.unplacedCPUSeconds == 0, context + " CPU")
                }
            }
        }
    }
    print("PASS L131 handoff identity retry, preserved branch after two misses, no repeat charge")
}

func testSiblingHandoff() {
    let f = FakeProcesses()
    let wrapper = fakeRow(2, 1, start: 2, name: "codex")
    let app = fakeRow(3, 2, tty: false, start: 3, name: "codex")
    let cli = fakeRow(4, 2, start: 4, name: "codex")
    f.processes = [wrapper, app, cli, fakeRow(5, 3, start: 5), fakeRow(6, 4, start: 6)]
    f.paths = [2: "/tools/bin/codex", 3: release, 4: "/other/bin/codex"]
    var sampler = Sampler(source: f, uid: 501, monitor: 99)
    for tick in 0...10 {
        let open = (2...4).contains(tick) || tick >= 7
        f.desktopThreads[app.id] = open ? 1 : 0
        let time = UInt64(tick) * second
        f.counters = [2: fakeUsage(30, ram: 10), 3: fakeUsage(0, ram: 11),
                      4: fakeUsage(0, ram: 12), 5: fakeUsage(time / 10, ram: 101),
                      6: fakeUsage(time / 4, ram: 102)]
        let snapshot = sampler.poll(clock: { time + second })
        check(snapshot.sessions.map(\.id) == (open ? [app.id, cli.id] : [wrapper.id]) &&
              snapshot.total.ramBytes == (open ? 226 : 236) && snapshot.leftBehind.count == 0,
              "L131 independent direct sibling follows its worker")
        if tick > 0 { check(abs((snapshot.total.cpuPercent ?? -1) - 35) < 0.001, "L131 reunited CPU") }
        f.processes.reverse()
    }
    print("PASS L131 repeated same-folder sibling split and reunion")
}

// A nested CLI temporarily becomes the only recognized root on this
// branch. A worker that was already paid keeps working across the switch.
func testInterruptedHandoff() {
    for fault in ["none", "usage", "identity", "conflict"] {
        for gap in [1, 5] {
            let f = FakeProcesses()
            f.paths = [10: "/custom/bin/codex", 20: "/opt/homebrew/bin/codex",
                       40: "/opt/homebrew/bin/codex", 50: "/opt/homebrew/bin/codex"]
            var sampler = Sampler(source: f, uid: 501, monitor: 99)
            let resume = 4 + gap
            let collect = resume + 21
            // Two 60 ms increments across a one-poll interruption.
            // Only their sum is observable after the transfer.
            let untimed = gap == 1 ? 0.12 : 0
            var billed = 0.0
            for tick in 0...collect + 1 {
                let missing = tick == resume - 1
                // A marker gap can leave no candidate at all on this
                // branch while the old owner's identity is unreadable.
                let unloaded = fault == "identity" && (4..<resume).contains(tick)
                f.paths[10] = unloaded ? nil : "/custom/bin/codex"
                let middle = fakeRow(20, 10, tty: tick < 4, start: 20, name: "codex")
                f.processes = [fakeRow(10, 1, start: 10, name: "codex"), middle,
                               fakeRow(50, 1, start: 50, name: "codex")]
                if tick < resume && !unloaded { f.processes.append(fakeRow(40, 20, start: 40, name: "codex")) }
                if tick < collect { f.processes.append(fakeRow(30, 20, tty: false, start: 30)) }
                f.counters = [10: fakeUsage(0, ram: 10, start: 10),
                              40: fakeUsage(0, ram: 40, start: 40),
                              50: fakeUsage(UInt64(tick) * second * 3 / 100, ram: 50, start: 50)]
                let extra = gap == 1 ? 6 * min(2, max(0, tick - 3)) : 0
                let work = UInt64(35 * min(tick, 2) + 30 * min(20, max(0, tick - resume)) + extra) * second / 100
                if tick < collect { f.counters[30] = fakeUsage(work, ram: 30, start: 30) }
                if !missing || fault != "usage" {
                    f.counters[20] = fakeUsage(0, child: tick >= collect ? work : 0, ram: 20, start: 20)
                }
                let conflict = tick == 4 && fault == "conflict"
                let noIdentity = (missing && unloaded) || conflict
                f.omitted = missing && unloaded ? 20 : nil
                f.recheck = { row in noIdentity && row == middle ? nil : row }
                if sampler.needsWorkerSamples { sampler.observeWorkers() }
                let snap = sampler.poll(clock: { UInt64(100 + tick) * second })
                let context = "L137 \(fault) gap=\(gap) tick=\(tick)"
                let peer = snap.sessions.first { $0.id.pid == 50 }
                // A contradictory direct check during a split still
                // invalidates that scan, as required by L131.
                if conflict {
                    check(snap.scanFailed && snap.total.ramBytes == nil, context + " no unverified transfer")
                    continue
                }
                let reset = tick == 0 || (fault == "conflict" && tick == 5)
                check(peer?.readings.ramBytes == 50 && (reset || peer?.readings.cpuPercent == 3),
                      context + " independent pet")
                if unloaded {
                    check(snap.sessions.count == 1 && snap.total.partialRAM && snap.total.partialCPU,
                          context + " pending owner with no new pet")
                    continue
                }
                guard let pet = snap.sessions.first(where: { $0.id.pid != 50 }) else {
                    check(false, context + " missing session")
                    return
                }
                billed += (pet.readings.cpuPercent ?? 0) / 100 + pet.readings.unplacedCPUSeconds
                if (4..<resume).contains(tick) {
                    check(snap.total.partialRAM && snap.total.partialCPU && peer?.readings.partialCPU == reset,
                          context + " pending transfer affects only aggregate")
                }
                if tick >= resume {
                    check(pet.id.pid == 10 && snap.leftBehind.count == 0 &&
                          pet.readings.ramBytes == (tick < collect ? 60 : 30), context + " reattachment")
                    if tick == resume {
                        check(abs(pet.readings.unplacedCPUSeconds - untimed) < 0.0001 &&
                              (pet.readings.cpuPercent ?? 0) == 0 && pet.state != .active,
                              context + " only verified untimed work across the interruption")
                    }
                    if tick > resume {
                        check(pet.readings.cpuPercent == (tick < collect ? 30 : 0), context + " timed CPU")
                    }
                    if tick >= resume + 2 && tick < collect {
                        check(pet.state == .active, context + " busy worker")
                    }
                }
            }
            check(abs(billed - 6.7 - untimed) < 0.0001, "L137 no second charge on collection")
        }
    }
    print("PASS L137 interrupted transfers, active worker, single payment and independent pet")
}

func testMissingLauncherHandoff() {
    let owner = fakeRow(10, 1, start: 10, name: "codex")
    let shell = fakeRow(20, 10, tty: false, start: 20)
    let root = fakeRow(40, 20, start: 40, name: "codex")
    let worker = fakeRow(50, 40, tty: false, start: 50)
    let peer = fakeRow(90, 1, start: 90, name: "claude")
    let f = FakeProcesses()
    var sampler = Sampler(source: f, uid: 501, monitor: 99)
    var paid = 0.0
    for i in 0...39 {
        f.processes = [owner, shell, root, peer]
        if i < 38 { f.processes.append(worker) }
        let known = "/opt/homebrew/bin/codex"
        f.paths = [10: i < 4 ? known : "/tools/bin/codex", 90: "/opt/homebrew/bin/claude"]
        if i >= 4 { f.paths[40] = known }
        let cpu = UInt64(min(i, 37)) * second / 20
        f.counters = [10: fakeUsage(0, start: 10), 20: fakeUsage(0, start: 20),
                      40: fakeUsage(0, child: i < 38 ? 0 : cpu, ram: 6, start: 40),
                      90: fakeUsage(UInt64(i) * second * 3 / 100, start: 90)]
        if i < 38 { f.counters[50] = fakeUsage(cpu, ram: 64, start: 50) }
        f.omitted = i == 3 ? 40 : nil
        f.recheck = { row in i == 3 && row == root ? nil : row }
        let snapshot = sampler.poll(clock: { UInt64(i + 100) * second })
        check(!snapshot.scanFailed && snapshot.sessions.count == 2, "L140 two distinct sessions")
        let active = snapshot.sessions.first { $0.id != peer.id }!
        paid += (active.readings.cpuPercent ?? 0) / 100 + active.readings.unplacedCPUSeconds
        if i >= 4 {
            check(active.id == root.id && active.readings.ramBytes == (i < 38 ? 70 : 6) &&
                  snapshot.leftBehind.count == 0, "L140 worker retained and live ancestor excluded")
            check(snapshot.sessions.first { $0.id == peer.id }?.readings.cpuPercent == 3, "L140 peer unaffected")
            if i > 4 && i < 38 {
                check(active.readings.cpuPercent == 5 && active.state != .quiet, "L140 resumed worker cannot sleep")
            } else if i >= 38 {
                check(active.readings.cpuPercent == 0, "L140 no spike at collection")
            }
        }
        for _ in 0..<3 { sampler.observeWorkers() }
    }
    check(abs(paid - 1.85) < 0.0001, "L140 each paid interval moves once")

    let other = fakeRow(51, 40, tty: false, start: 51)
    let members = [owner, shell, root, worker]
    var prior = Counters(time: second, usage: Dictionary(uniqueKeysWithValues: members.map {
        ($0.id, fakeUsage(0, start: $0.id.start))
    }), members: members)!
    prior.interrupt()
    for failure in ["reused parent", "conflicting owners", "moved child", "detached"] {
        let parent = failure == "reused parent" ? fakeRow(20, 10, tty: false, start: 21) : shell
        let moved = failure == "moved child" ? fakeRow(50, 40, tty: false, start: 55) :
            failure == "detached" ? fakeRow(50, 1, tty: false, start: 50) : worker
        var rows = [owner, parent, root, moved]
        if failure == "conflicting owners" { rows.append(other) }
        let branch = [root] + rows.filter { $0.parent == root.id.pid }
        let a = Attribution(trees: [RootTree(root: root, agent: .codex, members: branch)], rows: rows,
            previous: [worker.id: owner.id, other.id: peer.id], uid: 501, monitor: 99,
            priorRoots: [owner.id, peer.id], interruptedOwner: { $0 == owner.id ? prior : nil })
        check(a.promotions.isEmpty, "L140 no assumed donor for " + failure)
        check(a.incompleteRoots.contains(root.id) == (failure == "reused parent" || failure == "conflicting owners"),
              "L140 mark only unresolved attached work for " + failure)
        if failure == "detached" { check(a.leftBehind == [moved], "L140 genuine detachment stays visible") }
    }
    checkGrandchildHandoff()
    print("PASS L140 and L147 missed ancestors, direct and deeper promotion, competing owners and collection")
}

private func checkGrandchildHandoff() {
    let owner = fakeRow(10, 1, start: 10, name: "codex")
    let shell = fakeRow(20, 10, tty: false, start: 20)
    let root = fakeRow(40, 20, start: 40, name: "codex")
    let collector = fakeRow(50, 40, tty: false, start: 50)
    let peer = fakeRow(90, 1, start: 90, name: "claude")
    let members = [owner, shell, root, collector]
    // L147. Lose the pending client and its collecting shell together.
    // The still-measured grandchild is the only surviving link to owner.
    let job = fakeRow(60, 50, tty: false, start: 60)
    let branch = members + [job]
    let g = FakeProcesses()
    g.paths = [10: "/tools/bin/codex"]
    g.counters = Dictionary(uniqueKeysWithValues: branch.map {
        (Int($0.id.pid), fakeUsage(0, start: $0.id.start))
    })
    var deeper = Sampler(source: g, uid: 501, monitor: 99)
    var credit = 0.0
    for tick in 0...11 {
        let missing = (3...5).contains(tick)
        g.processes = tick < 10 ? branch : members
        g.omittedBranch = missing ? [40, 50] : []
        g.recheck = { row in missing && (row == root || row == collector) ? nil : row }
        if tick == 6 { g.paths[40] = "/opt/homebrew/bin/codex" }
        let work = UInt64(min(9, tick)) * second / 20
        g.counters[60] = tick < 10 ? fakeUsage(work, start: 60) : nil
        g.counters[50] = fakeUsage(0, child: tick < 10 ? 0 : work, start: 50)
        let snap = deeper.poll(clock: { UInt64(tick + 100) * second })
        credit += (snap.total.cpuPercent ?? 0) / 100 + snap.total.unplacedCPUSeconds
        if (6...9).contains(tick) {
            check(snap.sessions.map(\.id) == [root.id] && snap.leftBehind.count == 0 &&
                  snap.sessions[0].processes.map(\.pid).sorted() == [40, 50, 60],
                  "L147 reattach the surviving grandchild")
            if tick > 6 { check(snap.total.cpuPercent == 5, "L147 live work follows the new owner") }
        }
        if tick >= 10 { check(snap.total.cpuPercent == 0, "L147 collection never pays twice") }
        for _ in 0..<3 { deeper.observeWorkers() }
    }
    check(abs(credit - 0.45) < 0.0001, "L147 credit once through a three-poll gap")

    let extra = fakeRow(61, 50, tty: false, start: 61)
    let priorRows = branch + [extra]
    let history = Counters(time: second, usage: Dictionary(uniqueKeysWithValues: priorRows.map {
        ($0.id, fakeUsage(0, start: $0.id.start))
    }), members: priorRows)!
    for fault in ["none", "reused shell", "conflict", "broken link", "lost check"] {
        var old = history
        old.interrupt()
        if fault == "broken link" { _ = old.recordPartial(0, for: extra.id, parent: nil) }
        let current = fault == "reused shell" ? fakeRow(50, 40, tty: false, start: 51) : collector
        let tree = RootTree(root: root, agent: .codex, members: [root, current, job, extra])
        var checked: [Int32] = []
        let result = Attribution(trees: [tree], rows: [owner, shell] + tree.members,
            previous: [job.id: owner.id, extra.id: fault == "conflict" ? peer.id : owner.id],
            uid: 501, monitor: 99, priorRoots: [owner.id, peer.id],
            interruptedOwner: { $0 == owner.id ? old : nil }, stillPresent: { pid in
                checked.append(pid)
                return fault != "lost check" || pid != 50
            })
        if fault == "none" {
            check(result.promotions[root.id] == owner.id && checked.sorted() == [10, 20, 40, 50, 60],
                  "L147 recheck just one proven path")
        } else {
            check(result.promotions.isEmpty && result.incompleteRoots == [root.id],
                  "L147 keep uncertain ownership incomplete after " + fault)
            check(result.handoffConflict == (fault == "lost check"), "L147 retry a failed identity read")
        }
    }
}

func testStandaloneReopen() {
    // L133. Launch evidence outlives a thread, never a process identity.
    let host = fakeRow(2, 1, tty: false, start: 2, name: "host")
    let app = fakeRow(3, 2, tty: false, start: 3, name: "codex")
    let orphan = fakeRow(3, 1, tty: false, start: 3, name: "codex")
    let worker = fakeRow(4, 3, tty: false, start: 4)
    let f = FakeProcesses()
    f.paths = [3: release]
    f.counters = [3: fakeUsage(0, ram: 7), 4: fakeUsage(0, ram: 10)]
    var sampler = Sampler(source: f, uid: 501, monitor: 99)
    var tick: UInt64 = 0
    func poll(_ count: Int?, wake: Bool = false) -> Snapshot {
        tick += second
        f.desktopThreads[app.id] = count
        return sampler.poll(woke: wake, clock: { tick })
    }
    f.processes = [orphan, worker]
    check(poll(1).isEmpty, "L133 no cold launchd admission")
    f.processes = [host, app, worker]
    check(poll(1).total.ramBytes == 17, "L133 verified launch")
    check(poll(0).isEmpty, "L133 unload before host lookup failure")
    f.omitted = 2
    check(poll(0).isEmpty, "L133 a missing host cannot itself reopen the pet")
    f.omitted = nil
    f.processes = [orphan, worker]
    check(poll(1).total.ramBytes == 17, "L133 launch proof survives an omitted parent while unloaded")
    for _ in 0..<2 {
        let closed = poll(0)
        check(closed.isEmpty && closed.leftBehind.count == 0, "L133 unload while still attached")
        check(poll(1).total.ramBytes == 17, "L133 same-server thread reopen")
    }
    check(poll(nil, wake: true).isEmpty && poll(1).total.ramBytes == 17, "L133 wake needs new evidence")
    _ = poll(nil)
    _ = poll(nil)
    check(poll(nil).isEmpty && poll(1).total.ramBytes == 17, "L133 marker grace expiry and recovery")
    var arranged = poll(1)
    arranged.setHidden(true, for: app.id)
    var miss = true
    f.readPath = { pid, path in
        if pid == 3 && miss { miss = false; return nil }
        return path
    }
    let retry = poll(1).keepingOrder(of: arranged)
    check(retry.hidden.map(\.id) == [app.id] && retry.total.ramBytes == 17, "L142 hidden across a single missing path")
    var contradicted = sampler
    miss = true
    var changed = true
    f.recheck = { row in
        if row == orphan && changed {
            changed = false
            return fakeRow(3, 1, tty: false, start: 7, name: "codex")
        }
        return row
    }
    check(contradicted.poll(clock: { tick + second }).sessions.isEmpty &&
          contradicted.poll(clock: { tick + 2 * second }).sessions.isEmpty,
          "L142 contradictory identity retires launch proof even after a successful later read")
    f.recheck = nil
    miss = true
    check(poll(0).isEmpty, "L142 a positive retry cannot override marker zero")
    f.readPath = nil
    check(poll(1).total.ramBytes == 17, "L142 reopen after real unload")
    f.paths[3] = nil
    let missing = poll(1)
    check(missing.sessions.isEmpty && missing.leftBehind.count == 0, "L133 path miss cannot manufacture an orphan")
    f.paths[3] = release
    check(poll(1).total.ramBytes == 17, "L133 path recovered")
    f.paths[3] = nil
    var attempts = 0
    f.recheck = { row in
        if row == orphan { attempts += 1 }
        return row == orphan && attempts == 1 ? nil : row
    }
    check(poll(1).isEmpty && attempts >= 2, "L138 retry preserves history without admitting an unreadable server")
    f.recheck = nil
    f.paths[3] = release
    check(poll(1).total.ramBytes == 17 && poll(0).isEmpty && poll(1).total.ramBytes == 17,
          "L138 fresh markers restore the same standalone before and after a reopen")
    f.paths[3] = "/custom/bin/codex"
    check(poll(1).sessions.isEmpty, "L133 different executable")
    f.paths[3] = release
    check(poll(1).sessions.isEmpty, "L133 observed executable change retires launch evidence")
    f.processes = [host, app, worker]
    _ = poll(1)
    let replacement = fakeRow(3, 1, tty: false, start: 7, name: "codex")
    f.processes = [replacement]
    f.desktopThreads[replacement.id] = 1
    check(poll(1).sessions.isEmpty, "L133 PID reuse cannot inherit launch evidence")
    print("PASS L133 and L138 standalone reopen, marker grace, wake, paired lookup misses, replacement and cold controls")
}

func testStandaloneLauncherExit() {
    let host = fakeRow(2, 1, tty: false, start: 2)
    let server = fakeRow(3, 2, tty: false, start: 3, name: "codex")
    let orphan = fakeRow(3, 1, tty: false, start: 3, name: "codex")
    let peer = fakeRow(4, 1, start: 4, name: "claude")
    let job = fakeRow(5, 3, tty: false, start: 5)
    for includeJob in [false, true] {
        for reverse in [false, true] {
            for fault in ["none", "first identity", "both paths", "close", "exit", "new pid", "other parent",
                          "other user", "new exec", "different group"] {
                let f = FakeProcesses()
                f.processes = [host, server, peer] + (includeJob ? [job] : [])
                if reverse { f.processes.reverse() }
                f.paths = [3: release, 4: "/opt/homebrew/bin/claude"]
                f.desktopThreads[server.id] = 1
                f.counters = [3: fakeUsage(0, ram: 7, start: 3), 4: fakeUsage(0, ram: 3, start: 4),
                              5: fakeUsage(0, ram: 11, start: 5)]
                var live = Sampler(source: f, uid: 501, monitor: 99)
                var initial = live.poll(clock: { second })
                initial.setHidden(true, for: server.id)
                let before = f.scans
                var changed = orphan
                switch fault {
                case "other parent": changed = fakeRow(3, 8, tty: false, start: 3, name: "codex")
                case "other user": changed = fakeRow(3, 1, uid: 502, tty: false, start: 3, name: "codex")
                case "new pid": changed = fakeRow(3, 1, tty: false, start: 9, name: "codex")
                case "different group": changed.group = 42
                default: break
                }
                var switched = false
                f.readPath = { [unowned f] pid, path in
                    guard pid == 3 else { return path }
                    if switched { return fault == "both paths" ? nil : path }
                    switched = true
                    f.processes.removeAll { $0 == host || $0 == server }
                    if fault != "exit" { f.processes.append(changed) }
                    if fault == "new exec" { f.paths[3] = "/unrelated/bin/codex" }
                    if fault == "close" { f.desktopThreads[server.id] = 0 }
                    if fault == "first identity" { f.failChecks = 1 }
                    return nil
                }
                let event = live.poll(clock: { 2 * second }).keepingOrder(of: initial)
                let label = "L145 \(fault), worker \(includeJob), reversed \(reverse)"
                check(switched && !event.scanFailed && f.scans - before <= 2 &&
                      event.sessions.first { $0.id == peer.id }?.readings.ramBytes == 3, label + " bounded retry and peer")
                if fault == "none" || fault == "first identity" {
                    check(event.hidden.map(\.id) == [server.id] && event.hiddenTotal.ramBytes == (includeJob ? 18 : 7),
                          label + " complete hidden branch")
                } else {
                    check(!event.sessions.contains { $0.id.pid == 3 }, label + " withhold unconfirmed server")
                }
                f.readPath = nil
                f.processes = [peer, orphan]
                f.paths[3] = release
                f.desktopThreads[server.id] = 1
                let next = live.poll(clock: { 3 * second })
                let survives = ["none", "first identity", "both paths", "close"].contains(fault)
                check(next.sessions.contains { $0.id == server.id } == survives, label + " verified launch history")
                var cold = Sampler(source: f, uid: 501, monitor: 99)
                check(cold.poll(clock: { 3 * second }).sessions.map(\.id) == [peer.id], label + " reject cold orphan")
            }
        }
    }
    print("PASS L145 standalone exit during discovery, 40 transitions with independent peer and cold controls")
}

func testIndependentServerRetry() {
    // One launcher exits while an unrelated, already reparented server
    // changes. The second walk must respect evidence from the first.
    let host = fakeRow(2, 1, tty: false, start: 2)
    let a = fakeRow(3, 2, tty: false, start: 3, name: "codex")
    let b = fakeRow(4, 2, tty: false, start: 4, name: "codex")
    let releasedA = fakeRow(3, 1, tty: false, start: 3, name: "codex")
    let releasedB = fakeRow(4, 1, tty: false, start: 4, name: "codex")
    for reverse in [false, true] {
        for fault in ["none", "other path", "other user", "reused", "closed", "closed then unreadable",
                      "closed during order check"] {
            let f = FakeProcesses()
            f.processes = [host, a, b]
            f.paths = [3: release, 4: release]
            f.desktopThreads = [a.id: 1, b.id: 1]
            f.counters = [3: fakeUsage(0, ram: 3, start: 3), 4: fakeUsage(0, ram: 7, start: 4)]
            var sampler = Sampler(source: f, uid: 501, monitor: 99)
            _ = sampler.poll(clock: { second })
            f.processes = [host, a, releasedB]
            var before = sampler.poll(clock: { 2 * second })
            before.setHidden(true, for: b.id)
            if fault == "other user" { f.processes[2] = fakeRow(4, 1, uid: 502, tty: false, start: 4, name: "codex") }
            if fault == "reused" { f.processes[2] = fakeRow(4, 1, tty: false, start: 9, name: "codex") }
            if reverse { f.processes.reverse() }
            let first = f.scans + 1
            let late = fault == "closed during order check"
            if late {
                // The other server's missed counter forces a second walk
                // after the order check, rather than during discovery.
                f.onRead = { [unowned f] pid in
                    if pid == 3 { f.counters[3] = f.scans == first ? nil : fakeUsage(0, ram: 3, start: 3) }
                }
            }
            f.readPath = { [unowned f] pid, path in
                if !late && pid == 3 && f.scans == first {
                    f.processes = [releasedA, releasedB]
                    return nil
                }
                if pid == 4 {
                    if f.scans == first && fault == "other path" { return "/other/bin/codex" }
                    if fault.hasPrefix("closed") {
                        f.desktopThreads[b.id] = f.scans == first ? 0 : (fault == "closed" ? 1 : nil)
                        if late && f.scans == first { return nil }
                    }
                }
                return path
            }
            let event = sampler.poll(clock: { 3 * second }).keepingOrder(of: before)
            let label = "L145 peer \(fault), reversed \(reverse)"
            check(f.scans == first + 1 && !event.scanFailed && event.total.ramBytes == (fault == "none" ? 10 : 3)
                  && event.sessions.contains { $0.id == a.id } && event.hidden.count == (fault == "none" ? 1 : 0), label)
            f.readPath = nil
            f.desktopThreads[b.id] = 1
            let after = sampler.poll(clock: { 4 * second }).keepingOrder(of: event)
            let eligible = fault == "none" || fault.hasPrefix("closed")
            check(after.total.ramBytes == (eligible ? 10 : 3) && after.hidden.count == (fault == "none" ? 1 : 0),
                  label + " reopens only a verified process and resets Hide after close")
        }
    }
    print("PASS L145 rescan keeps peer invalidations and honors marker zero in both discovery orders")
}

func testConfirmedThreadClosure() {
    let host = fakeRow(2, 1, tty: false, start: 2)
    let a = fakeRow(3, 2, tty: false, start: 3, name: "codex")
    let b = fakeRow(4, 5, tty: false, start: 4, name: "codex")
    let launcher = fakeRow(5, 1, tty: false, start: 2)
    let orphan = fakeRow(4, 1, tty: false, start: 4, name: "codex")
    for reverse in [false, true] {
        for change in ["stable", "unreadable", "launcher exit"] {
            for retryCount: Int? in [1, nil] {
                let f = FakeProcesses()
                f.processes = [host, a, launcher, b]
                if reverse { f.processes.reverse() }
                f.paths = [3: release, 4: release]
                f.desktopThreads = [a.id: 1, b.id: 1]
                f.counters = [3: fakeUsage(0, ram: 3, start: 3), 4: fakeUsage(0, ram: 7, start: 4)]
                var sampler = Sampler(source: f, uid: 501, monitor: 99)
                var before = sampler.poll(clock: { second })
                before.setHidden(true, for: b.id)
                let first = f.scans + 1
                f.onRead = { [unowned f] pid in
                    if pid == 3 { f.counters[3] = f.scans == first ? nil : fakeUsage(0, ram: 3, start: 3) }
                }
                f.readPath = { [unowned f] pid, path in pid == 4 && f.scans == first ? nil : path }
                var confirmed = false
                f.readThreadCount = { [unowned f] id in
                    guard id == b.id else { return 1 }
                    guard f.scans == first else { return retryCount }
                    guard f.row(id.pid)?.id == id else { return nil }
                    confirmed = true
                    // The marker reader has verified the identity. Disrupt
                    // only the subsequent full-row check for saving a slot.
                    if change == "unreadable" {
                        f.recheck = { [unowned f] row in f.scans == first && row.id == id ? nil : row }
                    } else if change == "launcher exit" {
                        f.processes.removeAll { $0 == launcher || $0.id == id }
                        f.processes.append(orphan)
                    }
                    return 0
                }
                let closed = sampler.poll(clock: { 2 * second }).keepingOrder(of: before)
                check(confirmed && f.scans == first + 1 && closed.sessions.map(\.id) == [a.id]
                      && closed.total.ramBytes == 3, "L150 verified zero survives \(change) and rescan")
                f.readThreadCount = nil
                let reopened = sampler.poll(clock: { 3 * second }).keepingOrder(of: closed)
                check(reopened.visible.count == 2 && reopened.hiddenCount == 0 && reopened.total.ramBytes == 10,
                      "L150 reopened thread starts visible after \(change)")
            }
        }
    }
    print("PASS L150 verified closure survives a missing row or launcher exit in both server orders")
}

func testLastServerCadence() {
    let f = FakeProcesses()
    let host = fakeRow(2, 1, tty: false, start: 1)
    let server = fakeRow(3, 2, tty: false, start: 3, name: "codex")
    f.processes = [host, server]
    f.desktopThreads[server.id] = 1
    f.counters[3] = fakeUsage(0, ram: 10, start: 3)
    var sampler = Sampler(source: f, uid: 501, monitor: 99)
    var tick = second
    func poll(path: String?) -> Snapshot {
        f.paths[3] = path
        let value = sampler.poll(clock: { tick })
        // The app schedules from the raw snapshot before restoring display order.
        tick += UInt64(value.pollSeconds) * second
        return value
    }
    let initial = poll(path: release)
    check(initial.sessions.map(\.id) == [server.id], "L152 start with one standalone server")
    let missed = poll(path: nil)
    check(missed.isEmpty && missed.pollSeconds == 1 && missed.total.partialRAM &&
          (missed.total.ramBytes ?? 0) == 0, "L152 retry a verified open server without showing stale RAM")
    f.counters[3] = fakeUsage(0, ram: 31, start: 3)
    let fresh = poll(path: release)
    check(fresh.total.ramBytes == 31, "L152 fresh usage after the quick retry")
    let first = poll(path: nil)
    let secondMiss = poll(path: nil)
    check(first.pollSeconds == 1 && secondMiss.isEmpty && secondMiss.pollSeconds == 5,
          "L152 a second consecutive miss restores idle polling")
    let reopened = poll(path: release)
    check(reopened.sessions.map(\.id) == [server.id], "L152 rediscovery after idle polling")
    f.desktopThreads[server.id] = 0
    let closed = poll(path: nil)
    check(closed.isEmpty && closed.pollSeconds == 5, "L152 a verified last close goes straight to idle")
    print("PASS L152 one quick retry for a missing last server, then idle on repeated loss or closure")
}

func testServerOrderGap() {
    let f = FakeProcesses()
    let host = fakeRow(2, 1, tty: false, start: 1)
    let servers = [3, 4, 5].map { fakeRow(Int32($0), 2, tty: false, start: UInt64($0), name: "codex") }
    let ids = servers.map(\.id)
    f.processes = [host] + servers
    for id in ids {
        f.desktopThreads[id] = 1
        f.counters[Int(id.pid)] = fakeUsage(0, ram: 10, start: id.start)
        f.paths[id.pid] = release
    }
    var live = Sampler(source: f, uid: 501, monitor: 99)
    var tick = second
    var view = live.poll(clock: { tick })
    view.swapPets(ids[0], ids[2])
    view.setHidden(true, for: ids[1])
    let order = view.sessions.map(\.id)
    func refresh(missing: Set<Int32> = []) {
        tick += second
        f.readPath = { pid, path in missing.contains(pid) ? nil : path }
        view = live.poll(clock: { tick }).keepingOrder(of: view)
    }
    refresh(missing: [4, 5])
    check(view.visible.map(\.id) == [ids[0]] && view.hiddenCount == 0 &&
          view.total.ramBytes == 10 && view.total.partialRAM && view.total.partialCPU,
          "L144 withhold missing servers and mark incomplete totals")
    f.counters[5] = fakeUsage(0, ram: 25, start: 5)
    refresh(missing: [3])
    check(view.hidden.map(\.id) == [ids[1]] && view.total.ramBytes == 35, "L144 fresh usage on return")
    refresh()
    check(view.sessions.map(\.id) == order && view.hidden.map(\.id) == [ids[1]],
          "L144 alternating gaps retain user order")
    refresh(missing: [3, 4, 5])
    check(view.isEmpty && view.hiddenCount == 0, "L144 no phantom session or cached usage")
    refresh()
    check(view.sessions.map(\.id) == order && view.hidden.map(\.id) == [ids[1]],
          "L144 multiple choices return after an empty snapshot")
    refresh(missing: [4])
    refresh(missing: [4])
    refresh()
    check(view.hiddenCount == 0, "L144 choice expires after a second missing snapshot")
    view.setHidden(true, for: ids[1])
    f.desktopThreads[ids[1]] = 0
    refresh(missing: [4])
    f.desktopThreads[ids[1]] = 1
    refresh()
    check(view.hiddenCount == 0, "L144 marker closure discards a prior choice")
    // A positive marker proves the server is live, but saving Hide still
    // needs the same attachment after the marker read.
    view.setHidden(true, for: ids[1])
    var interrupted = false
    f.readThreadCount = { [unowned f] id in
        if id == ids[1] {
            interrupted = true
            f.recheck = { $0.id == id ? nil : $0 }
        }
        return f.desktopThreads[id]
    }
    refresh(missing: [4])
    f.readThreadCount = nil
    f.recheck = nil
    refresh()
    check(interrupted && view.visible.count == 3 && view.hiddenCount == 0,
          "L150 positive marker alone cannot preserve a choice after a missing attachment")
    view.setHidden(true, for: ids[1])
    refresh(missing: [4])
    f.processes[0] = fakeRow(2, 1, tty: false, start: 2)
    refresh()
    check(view.hiddenCount == 0, "L144 PID reuse in the host cannot inherit a choice")
    print("PASS L144 missing, returning and alternating servers, expiry, actual close and replacement")
}

func testServerOutageTiming() {
    // Follow the app's actual next deadline. Equal poll counts can cover
    // different amounts of time when the last pet disappears.
    let cases: [(Double, Range<Double>?, Int)] = [
        (0.45, nil, 1), (2.25, nil, 6), (4.5, nil, 6), (5.65, nil, 6), (7.1, nil, 11),
        (0.45, 0.3..<2.26, 6),  // The retry sees the last thread close.
        (2.25, 1.5..<2.75, 6)   // An entire close and reopen falls between readings.
    ]
    for (outage, closed, expected) in cases {
        let f = FakeProcesses()
        let servers = [3, 4].map { fakeRow(Int32($0), 2, tty: false, start: UInt64($0), name: "codex") }
        let ids = servers.map(\.id)
        f.processes = [fakeRow(2, 1, tty: false, start: 1)] + servers
        for id in ids {
            f.paths[id.pid] = release
            f.desktopThreads[id] = 1
            f.counters[Int(id.pid)] = fakeUsage(0, ram: 10, start: id.start)
        }
        var sampler = Sampler(source: f, uid: 501, monitor: 99)
        var view = sampler.poll(clock: { second })
        view.swapPets(ids[0], ids[1])
        view.setHidden(true, for: ids[0])
        let order = view.sessions.map(\.id)
        var elapsed = 0
        while elapsed <= expected {
            for id in ids {
                f.paths[id.pid] = Double(elapsed) < outage ? nil : release
                f.desktopThreads[id] = closed?.contains(Double(elapsed)) == true ? 0 : 1
                f.counters[Int(id.pid)] = fakeUsage(0, ram: UInt64(20 + elapsed), start: id.start)
            }
            let raw = sampler.poll(clock: { UInt64(2 + elapsed) * second })
            view = raw.keepingOrder(of: view)
            if !view.isEmpty { break }
            check(view.hiddenCount == 0 && (view.total.ramBytes ?? 0) == 0, "L154 no stale reading")
            elapsed += raw.pollSeconds
        }
        check(elapsed == expected && view.total.ramBytes == UInt64(2 * (20 + elapsed)),
              "L154 first fresh reading after \(outage) s")
        check(view.sessions.map(\.id) == (expected == 1 ? order : ids) &&
              view.manuallyHidden == (expected == 1 ? [ids[0]] : []), "L154 Hide and order expire safely")
    }
    print("PASS L154 elapsed outages, observed closure and unseen thread replacement")
}

func testInterruptedServerWorkers() {
    // A single path miss must not delay an ordinary, unambiguous group match.
    do {
        let f = FakeProcesses()
        let host = fakeRow(2, 1, tty: false, start: 2)
        var root = fakeRow(10, 2, tty: false, start: 10, name: "codex")
        var shell = fakeRow(20, 10, tty: false, start: 20)
        var worker = fakeRow(30, 20, tty: false, start: 30)
        root.group = 10
        shell.group = 10
        worker.group = 10
        f.processes = [host, root, shell, worker]
        f.paths = [10: release]
        f.desktopThreads[root.id] = 1
        for pid in [10, 20, 30] {
            f.counters[pid] = fakeUsage(0, ram: UInt64(pid), start: UInt64(pid))
        }
        var sampler = Sampler(source: f, uid: 501, monitor: 99)
        check(sampler.poll(clock: { second }).total.ramBytes == 60, "L155 attached group")
        f.paths[10] = nil
        check(sampler.poll(clock: { second * 2 }).isEmpty, "L155 single path miss")
        f.paths[10] = release
        var orphan = fakeRow(30, 1, tty: false, start: 30)
        orphan.group = 10
        f.processes = [host, root, orphan]
        f.counters[20] = nil
        check(sampler.poll(clock: { second * 3 }).total.ramBytes == 40,
              "L155 verified group leader recovers the worker on the first retry")
    }
    // One poll misses the path, the next misses the server itself. The shell
    // exits while the server is absent and its child moves to launchd.
    for mode in ["solo", "peer", "both", "conflict", "expired", "transfer", "exit", "reuse", "wake", "pause", "closed"] {
        let f = FakeProcesses()
        let host = fakeRow(2, 1, tty: false, start: 2)
        let roots = [10, 11].map { fakeRow(Int32($0), 2, tty: false, start: UInt64($0), name: "codex") }
        let affected = mode == "both" ? roots : [roots[0]]
        let blind = Set(affected.map { $0.id.pid })
        var sampler = Sampler(source: f, uid: 501, monitor: 99)
        var tick: UInt64 = 10
        for step in 0...10 {
            let returning = step >= 4
            let ownerChanged = mode == "transfer" && step >= 5
            f.processes = [host] + (mode == "peer" || mode == "both" ? roots : affected)
            f.paths = [:]
            f.counters = [:]
            for root in roots {
                let pid = root.id.pid
                if step != 2 || !blind.contains(pid) { f.paths[pid] = release }
                f.counters[Int(pid)] = fakeUsage(0, ram: 10, start: root.id.start)
                f.desktopThreads[root.id] = mode == "closed" && step == 4 ? 0 : 1
            }
            if (mode == "conflict" && returning) || ownerChanged {
                var other = fakeRow(7, 2, start: 7, name: "codex")
                other.group = 7
                f.processes.append(other)
                f.paths[7] = "/opt/homebrew/bin/codex"
                f.counters[7] = fakeUsage(0, ram: 7, start: 7)
            }
            for root in affected {
                let shell = root.id.pid + 10, pid = shell + 10
                if step <= 3 {
                    f.processes.append(fakeRow(shell, root.id.pid, tty: false, start: UInt64(shell)))
                    f.counters[Int(shell)] = fakeUsage(0, ram: 3, start: UInt64(shell))
                }
                if mode == "exit" && returning { continue }
                let start = mode == "reuse" && returning ? 70 : UInt64(pid)
                var job = fakeRow(pid, ownerChanged ? 7 : returning ? 1 : shell, tty: false, start: start)
                job.group = mode == "conflict" ? 7 : pid
                f.processes.append(job)
                f.counters[Int(pid)] = fakeUsage(tick * second / 4, ram: returning ? 79 : 33, start: start)
            }
            if step.isMultiple(of: 2) { f.processes.reverse() }
            var omitted: Set<Int32> = step == 3 ? blind : []
            if mode == "expired" && (4...6).contains(step) { omitted.insert(30) }
            f.omittedBranch = omitted
            f.recheck = { omitted.contains($0.id.pid) ? nil : $0 }
            if step == 4 && mode == "pause" { tick += 20 }
            let snap = sampler.poll(woke: mode == "wake" && step == 4, clock: { tick * second })
            tick += UInt64(snap.pollSeconds)
            if step == 3 && mode == "peer" {
                check(snap.sessions.count == 1 && snap.sessions.first?.id == roots[1].id &&
                      snap.sessions.first?.readings.partialRAM == false && snap.total.partialRAM &&
                      snap.total.partialCPU, "L155 mark only the combined total during a missing server")
            }
            if !returning { continue }
            for root in affected {
                let pet = snap.sessions.first { $0.id == root.id }
                let child = root.id.pid + 20
                let claims = snap.sessions.filter { $0.processes.contains { $0.pid == child } }
                check(claims.count <= 1, "L155 unique claim")
                if ownerChanged {
                    check(claims.first?.id.pid == 7, "L155 a new physical owner wins")
                } else if mode == "conflict" || mode == "expired" ||
                            (step == 4 && ["solo", "peer", "both", "transfer"].contains(mode)) {
                    check(claims.isEmpty && pet?.readings.ramBytes == 10 &&
                          pet?.readings.issues.contains(.missingWorker) == true &&
                          pet?.readings.partialCPU == true && pet?.state == .neutral,
                          "L155 provisional or contested coverage stays visibly incomplete")
                } else if ["solo", "peer", "both"].contains(mode) {
                    check(claims.first?.id == root.id && pet?.readings.ramBytes == 89 && snap.leftBehind.count == 0,
                          "L155 restore only fresh RAM for the same server")
                    if step >= 7 {
                        check(pet?.state == .active && abs((pet?.readings.cpuPercent ?? 0) - 25) < 0.01,
                              "L155 activity from fresh intervals only")
                    }
                } else {
                    check(claims.isEmpty, "L155 discard stale recovery after " + mode)
                }
            }
        }
    }
    print("PASS L155 worker recovery, independent servers, ownership disputes, exit, closure, reuse and wake")
}

// A verified job is about to outlive its shell. Poll 1 loses the server
// path and poll 2 loses its identity. Poll 3 is the first scheduled retry.
func testWorkerVerification() {
    let host = fakeRow(2, 1, tty: false, start: 2)
    let root = fakeRow(10, 2, tty: false, start: 10, name: "codex")
    let peer = fakeRow(11, 2, start: 11, name: "codex")
    let shell = fakeRow(20, 10, tty: false, start: 20)
    func run(_ fault: String, at when: Int = 3, withPeer: Bool = false, reverse: Bool = false) {
        let f = FakeProcesses()
        var sampler = Sampler(source: f, uid: 501, monitor: 99)
        var previous: Snapshot?
        var tick: UInt64 = 20
        let relay = fault.hasPrefix("relay")
        let disputed = ["group", "exec", "expired", "relayBirth", "relayGroup", "relayUser", "relayReuse",
                         "relayHidden", "relayDirect", "parent", "terminal"].contains(fault)
        let label = "verification \(fault) at \(when) peer \(withPeer) reverse \(reverse)"
        for step in 0...25 {
            let now = step == when
            let attached = step < 3
            let helper = relay && (attached || step == 3 || fault == "relayStays")
            f.processes = [host, root]
            f.counters = [2: fakeUsage(0, start: 2), 10: fakeUsage(0, ram: 10, start: 10)]
            f.paths = [10: release, 11: "/opt/homebrew/bin/codex"]
            if withPeer {
                f.processes.append(peer)
                f.counters[11] = fakeUsage(0, ram: 11, start: 11)
            }
            if attached {
                f.processes.append(shell)
                f.counters[20] = fakeUsage(0, ram: 20, start: 20)
            }
            if helper {
                let uid: UInt32 = now && ["relayUser", "relayHidden", "relayDirect"].contains(fault) ? 502 : 501
                let birth: UInt64 = now && fault == "relayReuse" ? 88 : 25
                var row = fakeRow(25, attached ? 20 : 1, uid: uid, tty: false, start: birth)
                row.group = now && fault == "relayGroup" ? 88 : 25
                f.processes.append(row)
                f.counters[25] = fakeUsage(0, ram: 25, start: now && fault == "relayBirth" ? 88 : birth)
            }
            let ram = UInt64(100 + step)
            let parent: Int32 = now && fault == "parent" ? 26 : helper ? 25 : attached ? 20 : 1
            var worker = fakeRow(30, parent,
                                 tty: now && fault == "terminal", start: 30,
                                 name: now && fault == "exec" ? "changed" : "worker")
            worker.group = now && fault == "group" ? 99 : 30
            f.processes.append(worker)
            f.counters[30] = fakeUsage(tick * second / 4, ram: ram, start: 30)
            if fault == "newChild" && step >= 3 {
                f.processes.append(fakeRow(40, 30, tty: false, start: 40))
                f.counters[40] = fakeUsage(0, ram: 40, start: 40)
            }
            if reverse { f.processes.reverse() }
            if step == 1 || now && ["path", "combined"].contains(fault) || fault == "expired" && (3...4).contains(step) {
                f.paths[10] = nil
            }
            let omitted: Int32? = step == 2 || now && fault == "server" ? 10 : now && fault == "host" ? 2 : nil
            let hidden = now && ["relayHidden", "relayDirect"].contains(fault) ? Int32(30) : omitted
            let missing = step == 2 && fault == "both" ? Set<Int32>([2, 10]) : Set([hidden].compactMap { $0 })
            f.omittedBranch = now && fault == "relayDirect" ? missing.union([25]) : missing
            f.recheck = { row in
                if missing.contains(row.id.pid) { return nil }
                if now && fault == "combined" && row.id.pid == 10 { return nil }
                if now && fault == "parent" && row.id.pid == 30 { return nil }
                return row
            }
            f.desktopThreads[root.id] = now && fault == "threads" ? nil : 1
            if now && fault == "usage" { f.counters[10] = nil }
            f.failed = now && fault == "scan"
            let raw = sampler.poll(clock: { tick * second })
            tick += UInt64(raw.pollSeconds)
            var snap = previous.map { raw.keepingOrder(of: $0) } ?? raw
            if step == 0 { snap.setHidden(true, for: root.id) }
            previous = snap
            guard step >= 2 else { continue }
            check(snap.hiddenCount == 0, label + " never extend Hide")
            if withPeer && !snap.scanFailed {
                check(snap.sessions.first { $0.id == peer.id }?.readings.partialRAM == false,
                      label + " independent peer")
            }
            let pet = snap.sessions.first { $0.id == root.id }
            let claims = snap.sessions.flatMap(\.processes).filter { $0.pid == 30 }
            if fault == "newChild" && step >= 4 {
                let measured = pet?.processes.contains { $0.pid == 40 } == true
                check(step == 4 ? !measured && snap.total.partialRAM : measured, "L160 newly spawned helper")
            }
            if claims.isEmpty {
                check(snap.total.partialRAM && snap.total.partialCPU, label + " warn at \(step)")
                if let pet, !snap.scanFailed {
                    check(pet.readings.issues.contains(.missingWorker) && pet.state == .neutral,
                          label + " no false sleep at \(step)")
                }
                check(disputed || step < 6, label + " restore a live worker")
            } else {
                check(!disputed && claims.count == 1 && claims.first?.ramBytes == ram &&
                      pet?.processes.contains { $0.pid == 30 } == true, label + " only fresh, verified usage")
                if step >= 8 {
                    check(pet?.state == .active && abs((pet?.readings.cpuPercent ?? 0) - 25) < 0.01 &&
                          pet?.readings.partialRAM == false, label + " fresh CPU interval")
                }
            }
        }
    }
    for fault in ["host", "server", "usage", "path", "threads", "scan", "combined"] {
        for when in [3, 4] {
            for peer in [false, true] { run(fault, at: when, withPeer: peer) }
        }
    }
    for fault in ["relay", "relayStays", "relayBirth", "relayGroup", "relayUser", "relayReuse",
                  "relayHidden", "relayDirect", "parent", "terminal", "group", "exec", "expired", "both", "newChild"] {
        for reverse in [false, true] { run(fault, reverse: reverse) }
    }
    print("PASS L157/L159/L160 interrupted checks, relay exit and disqualification, fresh RAM, CPU and warnings")
}

// Keep a confirmed survivor out of the replacement thread, even when its
// original process group would identify the newly reopened server.
func testClosedServerWorkers() {
    let host = fakeRow(2, 1, tty: false, start: 2)
    var root = fakeRow(10, 2, tty: false, start: 10, name: "codex")
    root.group = 10
    let shell = fakeRow(20, 10, tty: false, start: 20)
    for mode in ["closed", "late", "branch", "sameGroup", "exit", "reuse", "transfer", "daemon", "daemonOpen", "wake"] {
        let f = FakeProcesses()
        var sampler = Sampler(source: f, uid: 501, monitor: 99)
        var tick: UInt64 = 20
        for step in 0...11 {
            let attached = step < (mode == "late" ? 4 : 3)
            let changed = step >= 6
            let daemon = mode.hasPrefix("daemon")
            let moving = mode == "transfer" && changed
            let nested = mode == "branch" && step < 8
            var job = fakeRow(30, nested ? 25 : moving ? 7 : attached ? 20 : 1, tty: false,
                              start: mode == "reuse" && changed ? 99 : 30, name: daemon ? "codex" : "worker")
            job.group = mode == "sameGroup" ? 10 : 30
            f.processes = [host, root] + (attached ? [shell] : [])
            if mode != "exit" || !changed { f.processes.append(job) }
            if nested { f.processes.append(fakeRow(25, attached ? 20 : 1, tty: false, start: 25)) }
            if moving { f.processes.append(fakeRow(7, 2, start: 7, name: "codex")) }
            f.counters = [:]
            for row in f.processes {
                let pid = row.id.pid
                f.counters[Int(pid)] = fakeUsage(0, ram: UInt64(pid) + UInt64(step), start: row.id.start)
            }
            f.paths = [7: "/opt/homebrew/bin/codex"]
            if step != 1 { f.paths[10] = release }
            if daemon {
                f.paths[30] = release.replacingOccurrences(of: "standalone", with: "app-server-daemon")
                if step >= 3 { f.server = job.id }
            }
            f.desktopThreads[root.id] = mode != "daemonOpen" && step == 3 ? 0 : 1
            f.omitted = step == 2 ? 10 : mode == "closed" && step == 7 ? 30 : nil
            let omitted = f.omitted
            f.recheck = { $0.id.pid == omitted ? nil : $0 }
            let snap = sampler.poll(woke: mode == "wake" && step == 4, clock: { tick * second })
            tick += UInt64(snap.pollSeconds)
            guard step >= 4 else { continue }
            let pet = snap.sessions.first { $0.id == root.id }
            let behind = snap.leftBehind
            let retire = daemon || mode == "wake" || changed && ["exit", "reuse", "transfer"].contains(mode)
            check(pet?.readings.ramBytes == UInt64(10 + step) && behind.count == (retire ? 0 : nested ? 2 : 1),
                  "L158 distinct old and new owners \(mode) at \(step)")
            if !retire {
                if omitted == 30 {
                    check(behind.processes.isEmpty, "L158 missing orphan has no stale measurement")
                } else {
                    check(behind.processes.first { $0.pid == 30 }?.ramBytes == UInt64(30 + step),
                          "L158 fresh orphan RAM")
                    if nested {
                        check(behind.processes.first { $0.pid == 25 }?.ramBytes == UInt64(25 + step),
                              "L158 verified helper remains with its surviving child")
                    }
                }
            }
            if moving {
                check(snap.sessions.first { $0.id.pid == 7 }?.processes.contains { $0.pid == 30 } == true,
                      "L158 a new physical owner supersedes Left Behind")
            }
        }
    }
    print("PASS L158 closure, re-open, late shell exit, group, orphan reads, exit, reuse, daemon, transfer and wake")
}

func testOverlappingWorkerChecks() {
    let f = FakeProcesses()
    let server = fakeRow(10, 2, tty: false, start: 10, name: "codex")
    f.desktopThreads[server.id] = 1
    var sampler = Sampler(source: f, uid: 501, monitor: 99)
    var tick: UInt64 = 10
    for step in 0...28 {
        f.processes = [fakeRow(2, 1, tty: false, start: 2), server]
        if step < 3 { f.processes.append(fakeRow(20, 10, tty: false, start: 20)) }
        if step < 12 {
            var first = fakeRow(30, step < 3 ? 20 : 1, tty: false, start: 30)
            first.group = step < 3 ? 30 : 99
            f.processes.append(first)
        }
        if (6...8).contains(step) { f.processes.append(fakeRow(40, 10, tty: false, start: 40)) }
        if step >= 6 { f.processes.append(fakeRow(50, step <= 8 ? 40 : 1, tty: false, start: 50)) }
        f.paths = [1, 7].contains(step) ? [:] : [10: release]
        f.omitted = [2, 8].contains(step) ? 10 : nil
        let omitted = f.omitted
        f.recheck = { $0.id.pid == omitted ? nil : $0 }
        f.counters = [:]
        for row in f.processes {
            let pid = row.id.pid
            f.counters[Int(pid)] = fakeUsage(pid == 50 ? tick * second / 4 : 0,
                                             ram: UInt64(pid), start: row.id.start)
        }
        let snap = sampler.poll(clock: { tick * second })
        tick += UInt64(snap.pollSeconds)
        if (3...11).contains(step) {
            check(snap.total.partialRAM, "L159 earlier dispute remains while the first job is live")
        }
        if step >= 10 {
            check(snap.total.ramBytes == 60, "L159 recover a second job without reviving a disputed one")
        }
        if step >= 14 {
            check(!snap.total.partialRAM && snap.sessions.first?.state == .active,
                  "L159 new work remains visible after disputed worker exits")
        }
    }
    print("PASS independent deadlines for overlapping standalone server interruptions")
}

// A lost lookup is not evidence that an old worker has exited. Once a
// link is doubtful, only warn, even across sleep and long sampling gaps.
func testInterruptedWorkerWarnings() {
    let host = fakeRow(2, 1, tty: false, start: 2)
    let root = fakeRow(10, 2, tty: false, start: 10, name: "codex")
    for mode in ["host", "listed", "wake", "pause", "earlyWake", "earlyPause",
                 "replacement", "close", "owner", "missingMiddle", "clean"] {
        let f = FakeProcesses()
        var sampler = Sampler(source: f, uid: 501, monitor: 99)
        var tick: UInt64 = 10
        let chain = mode == "missingMiddle" || mode == "clean"
        for k in 0...31 {
            let context = "worker warning \(mode) \(k)"
            f.processes = [host, root]
            f.paths = [10: release]
            f.desktopThreads[root.id] = mode == "close" && k == 12 ? 0 : 1
            if k < 4 { f.processes.append(fakeRow(20, 10, tty: false, start: 20)) }
            if chain && k <= 4 {
                let controller = fakeRow(25, k < 4 ? 20 : 1, tty: false, start: 25, name: "codex")
                f.processes.append(controller)
                f.paths[25] = release.replacingOccurrences(of: "standalone", with: "app-server-daemon")
                if k < 4 { f.processes.append(fakeRow(26, 25, tty: false, start: 26)) }
                if k == 4 && mode == "missingMiddle" { f.server = controller.id }
            }
            let transferred = mode == "owner" && k >= 12
            if transferred {
                f.processes.append(fakeRow(7, 2, start: 7, name: "codex"))
                f.paths[7] = "/opt/homebrew/bin/codex"
            }
            if k < 29 {
                let parent: Int32 = transferred ? 7 : k >= 4 ? 1 : chain ? 26 : 20
                var worker = fakeRow(30, parent, tty: false, start: mode == "replacement" && k >= 12 ? 31 : 30)
                worker.group = 20
                f.processes.append(worker)
            }
            f.counters = [:]
            for row in f.processes {
                let pid = row.id.pid
                f.counters[Int(pid)] = fakeUsage(pid == 30 ? tick * second / 5 : 0,
                                                ram: UInt64(pid + Int32(k)), start: row.id.start)
            }
            let early = ["listed", "host", "earlyWake", "earlyPause"].contains(mode)
            if k == 2 && mode != "host" || k == 3 && mode == "listed" { f.paths[10] = nil }
            let miss: Int32? = k == 2 && mode == "host" ? 2 : k == 3 ? 10 :
                !early && !chain && (4...5).contains(k) ? 30 : nil
            f.omitted = mode == "listed" && k == 3 ? nil : miss
            f.recheck = { $0.id.pid == miss ? nil : $0 }
            if k == 8 && mode == "pause" || k == 3 && mode == "earlyPause" { tick += 3 }
            let woke = k == 8 && ["wake", "owner", "close", "replacement"].contains(mode)
                || k == 3 && mode == "earlyWake"
            let snap = sampler.poll(woke: woke, clock: { tick * second })
            tick += UInt64(snap.pollSeconds)
            guard k >= 9, k != 12 else { continue }
            guard let pet = snap.sessions.first(where: { $0.id == root.id }) else {
                check(false, context + " root missing")
                continue
            }
            let ended = k >= 29 || k >= 12 && ["replacement", "close", "owner"].contains(mode)
            let claims = snap.sessions.filter { $0.processes.contains { $0.pid == 30 } }
            if mode == "clean" && !ended {
                check(claims.map(\.id) == [root.id] && pet.state == .active, context + " valid recovery")
            } else if ended {
                check(!pet.readings.issues.contains(.missingWorker), context + " retire warning")
                check(claims.count == (transferred && k < 29 ? 1 : 0), context + " old claim retired")
            } else {
                check(claims.isEmpty && pet.readings.ramBytes == UInt64(10 + k) &&
                      pet.readings.partialRAM && pet.readings.partialCPU && pet.state == .neutral &&
                      pet.readings.issues.contains(.missingWorker), context + " uncertain, no false sleep")
            }
        }
    }
    print("PASS L163/L165/L166 missing ancestors, early outages and gap warnings, transfer, closure and exit")
}

func testOrphanTransition() {
    let host = fakeRow(2, 1, tty: false, start: 2)
    var root = fakeRow(10, 2, tty: false, start: 10, name: "codex")
    root.group = 10
    for mode in ["zero", "pending", "confirmed", "transfer", "earlyTransfer", "unlisted", "shortOwner", "shortDaemon", "replaced", "reuse"] {
        let f = FakeProcesses()
        var sampler = Sampler(source: f, uid: 501, monitor: 99)
        var tick: UInt64 = 10
        for k in 0...14 {
            let brief = ["shortOwner", "shortDaemon", "replaced"].contains(mode)
            let transfer = brief || ["transfer", "earlyTransfer", "unlisted"].contains(mode)
            let move = mode == "zero" ? 4 : ["pending", "earlyTransfer"].contains(mode) ? 5 : 7
            let departed = brief && k > move
            let changing = transfer && k >= move && !departed
            let daemon = mode == "shortDaemon"
            var helper = fakeRow(25, k < 4 ? 20 : 1, tty: changing && !daemon, start: 25, name: "codex")
            helper.group = 25
            let birth: UInt64 = (mode == "reuse" || mode == "replaced") && k > move ? 31 : 30
            var worker = fakeRow(30, (!transfer || departed) && k > move ? 1 : 25, tty: false, start: birth)
            worker.group = transfer ? 25 : 10
            f.processes = [host, root, worker]
            if k < 4 { f.processes.append(fakeRow(20, 10, tty: false, start: 20)) }
            if !departed && (transfer || k <= move) { f.processes.append(helper) }
            f.counters = [:]
            for row in f.processes {
                f.counters[Int(row.id.pid)] = fakeUsage(0, ram: UInt64(k) + UInt64(row.id.pid), start: row.id.start)
            }
            f.paths = [:]
            if k != 2 { f.paths[10] = release }
            if daemon {
                f.paths[25] = release.replacingOccurrences(of: "standalone", with: "app-server-daemon")
                f.server = changing ? helper.id : nil
            } else if changing { f.paths[25] = "/opt/homebrew/bin/codex" }
            f.desktopThreads[root.id] = k == 4 ? 0 : 1
            let race = !transfer && k == move
            if race { f.counters[25] = nil }
            f.goneFromList = race ? [25] : []
            f.omitted = k == 3 ? 10 : changing && k < 11 ? 30 : nil
            f.recheck = { row in
                if (k == 3 && row.id.pid == 10) || (race && row.id.pid == 25) { return nil }
                if mode == "unlisted" && k > move && k < 11 && row.id.pid == 30 { return nil }
                if race && row.id.pid == 30 {
                    var moved = fakeRow(30, 1, tty: false, start: mode == "reuse" ? 31 : 30)
                    moved.group = row.group
                    return moved
                }
                return row
            }
            let snap = sampler.poll(clock: { tick * second })
            tick += UInt64(snap.pollSeconds)
            guard k >= move else { continue }
            let context = "orphan \(mode) \(k)"
            let line = snap.leftBehind.processes.first { $0.pid == 30 }
            if changing && daemon {
                check(snap.leftBehind.count == 0 && line == nil, context + " transferred to unbilled root")
            } else if changing {
                guard let next = snap.sessions.first(where: { $0.id.pid == 25 }) else {
                    check(false, context + " missing new owner")
                    continue
                }
                check(snap.leftBehind.count == 0, context + " stale count")
                if k < 11 {
                    check(next.readings.partialCPU && next.readings.partialRAM && next.state == .neutral &&
                          !next.processes.contains { $0.pid == 30 }, context + " warn until measured")
                } else {
                    check(next.processes.contains { $0.pid == 30 } && !next.readings.partialRAM,
                          context + " measured by new owner")
                }
            } else if k == move || mode == "reuse" || mode == "replaced" {
                check(line == nil, context + " no stale RAM")
            } else {
                check(!snap.sessions.contains { $0.processes.contains { $0.pid == 30 } }, context + " kept separate")
                if k >= move + 2 { check(line?.ramBytes == UInt64(k + 30), context + " fresh RAM") }
            }
        }
    }
    print("PASS L158/L164 helper exit during closure, identity change and unlisted physical transfer")
}

// The worker is visible to direct reads when the CLI takes over, but not
// in the process list. Its immediate parent exits before the next listing.
func testUnlistedTransferExit() {
    enum Scenario: CaseIterable {
        case missing, prolonged, noLeader, noUsage, noRecheck, replaced, parentReused
        case helper, disputed, changedName, laterExec, laterHelperExec, midReadExec
    }
    let host = fakeRow(2, 1, tty: false, start: 2)
    var root = fakeRow(10, 2, tty: false, start: 10, name: "codex")
    root.group = 10
    for scenario in Scenario.allCases {
        let nested = [.helper, .disputed, .changedName, .laterHelperExec].contains(scenario)
        let delayed = [.laterExec, .laterHelperExec, .midReadExec].contains(scenario)
        let listedAgain = nested ? 8 : scenario == .prolonged ? 11 : 9
        let f = FakeProcesses()
        var sampler = Sampler(source: f, uid: 501, monitor: 99)
        var tick: UInt64 = 10
        for k in 0...18 {
            let context = "unlisted transfer \(scenario) \(k)"
            f.processes = [host, root]
            if k < 4 { f.processes.append(fakeRow(20, 10, tty: false, start: 20)) }
            if k <= 7 || nested {
                var cli = fakeRow(25, k < 4 ? 20 : 1, tty: k >= 7, start: 25, name: "codex")
                cli.group = 25
                f.processes.append(cli)
            } else if scenario == .parentReused {
                f.processes.append(fakeRow(25, 1, tty: false, start: 90))
            }
            if nested && k <= 7 {
                var helper = fakeRow(26, 25, tty: false, start: 26)
                helper.group = 25
                f.processes.append(helper)
            }
            if k < 16 {
                let parent: Int32 = k >= 8 ? 1 : nested ? 26 : 25
                let birth: UInt64 = scenario == .replaced && k >= 8 ? 31 : 30
                let changed = (scenario == .changedName && k == 8) ||
                    (delayed && scenario != .midReadExec && k == 12)
                let name = changed ? "other" : "worker"
                var worker = fakeRow(30, parent, tty: false, start: birth, name: name)
                switch scenario {
                case .disputed: worker.group = 25
                case .noLeader, .replaced: worker.group = 20
                default: worker.group = 10
                }
                f.processes.append(worker)
            }
            f.counters = [:]
            for row in f.processes {
                f.counters[Int(row.id.pid)] = fakeUsage(row.id.pid == 30 ? tick * second / 5 : 0,
                    ram: UInt64(row.id.pid) + UInt64(k), start: row.id.start)
            }
            let retry = (listedAgain..<listedAgain + 3).contains(k)
            f.uncollected = scenario == .noUsage && retry ? [30] : []
            if f.uncollected.contains(30) { f.counters[30] = nil }
            f.desktopThreads[root.id] = k == 4 ? 0 : 1
            f.paths = k == 2 ? [:] : [10: release]
            if k == 7 || k > 7 && nested { f.paths[25] = "/opt/homebrew/bin/codex" }
            f.omitted = k == 3 ? 10 : (7..<listedAgain).contains(k) ? 30 : nil
            f.recheck = { row in
                if k == 3 && row.id.pid == 10 { return nil }
                if row.id.pid == 30 && ((8..<listedAgain).contains(k) || scenario == .noRecheck && retry) { return nil }
                if row.id.pid == 30 && k == 12 && scenario == .midReadExec {
                    var replacement = fakeRow(30, 1, tty: false, start: 30, name: "other")
                    replacement.group = row.group
                    return replacement
                }
                return row
            }
            let snap = sampler.poll(woke: delayed && k == 13, clock: { tick * second })
            tick += UInt64(snap.pollSeconds)
            guard k >= 6 else { continue }
            let orphan = snap.leftBehind.processes.first { $0.pid == 30 }
            let cli = snap.sessions.first { $0.id.pid == 25 }
            check(!snap.sessions.contains { $0.processes.contains { $0.pid == 30 } }, context + " wrong owner")
            if k == 6 {
                check(orphan != nil, context + " missing original survivor")
            } else if k == 7 {
                check(orphan == nil && cli?.readings.partialRAM == true, context + " missed transfer")
            } else if k >= 16 {
                check(orphan == nil && !snap.total.partialRAM && !snap.total.partialCPU, context + " exit")
            } else if delayed && k >= 12 {
                check(orphan == nil && snap.leftBehind.count == 0 &&
                      snap.total.partialRAM && snap.total.partialCPU, context + " aggregate warning after exec")
                check(!snap.sessions.contains { $0.readings.partialRAM || $0.readings.issues.contains(.missingWorker) },
                      context + " warning leaked to a pet")
            } else if scenario == .disputed || scenario == .changedName {
                check(orphan == nil && cli?.readings.partialRAM == true &&
                      cli?.readings.partialCPU == true, context + " disputed link")
            } else if scenario == .replaced {
                // The counter's birth time already disproves the old worker,
                // even on the first poll when its process row is missing.
                check(orphan == nil && snap.leftBehind.count == 0 && !snap.total.partialRAM,
                      context + " replacement inherited the transfer")
            } else if k < listedAgain || scenario == .parentReused ||
                        retry && [.noUsage, .noRecheck].contains(scenario) {
                check(orphan == nil && snap.leftBehind.count == 0 &&
                      snap.total.partialRAM && snap.total.partialCPU, context + " unresolved survivor")
            } else {
                check(orphan?.ramBytes == UInt64(k + 30), context + " fresh survivor")
                if nested && k > listedAgain {
                    check(cli != nil && !snap.total.partialRAM && !snap.total.partialCPU &&
                          cli?.readings.partialRAM == false && cli?.readings.partialCPU == false,
                          context + " lingering warning")
                }
            }
        }
    }
    print("PASS L169/L170 unlisted transfer, parent exit, conflicting group and worker retirement")
    print("PASS L174 delayed exec after recovery, mid-read changes, aggregate warning and cleanup")
}

// A group leader can gain its first open thread during a terminal exit.
// Its group alone cannot reclaim a measured worker that missed the list.
func testTerminalSurvivors() {
    enum Fault: CaseIterable {
        case none, list, both, earlier, late, separate, reused, physical, failedList, unavailable
    }
    for cli in ["claude", "codex"] {
        for opening in 7...9 {
            for fault in Fault.allCases {
                let f = FakeProcesses()
                var sampler = Sampler(source: f, uid: 501, monitor: 99)
                let host = fakeRow(2, 1, tty: false, start: 2)
                var server = fakeRow(3, 2, tty: false, start: 3, name: "codex")
                server.group = 3
                let terminal = fakeRow(4, 1, start: 4, name: cli)
                f.paths = [3: release, 4: "/usr/local/bin/" + cli, 6: "/usr/local/bin/codex"]
                var tick: UInt64 = 100
                for t in 0...29 {
                    let whereAt = "L173 \(cli) \(opening) \(fault) \(t)"
                    let moved = fault == .physical && t >= 11
                    let replaced = fault == .reused && t >= 11
                    let hidden = fault == .both && (8...10).contains(t)
                    let firstMiss = fault == .earlier ? 7 : fault == .late ? 16 : 8
                    f.processes = [host, server]
                    if t < 8 { f.processes.append(terminal) }
                    if moved { f.processes.append(fakeRow(6, 1, start: 4, name: "codex")) }
                    if t < 27 {
                        var worker = fakeRow(5, t < 8 ? 4 : moved ? 6 : 1, tty: false, start: replaced ? 9 : 5)
                        worker.group = fault == .separate || fault == .reused ? 5 : 3
                        f.processes.append(worker)
                    }
                    let bytes = UInt64(t < 8 ? 32 : 48 + t) << 20
                    f.counters = [:]
                    for row in f.processes {
                        let worker = row.id.pid == 5
                        f.counters[Int(row.id.pid)] = fakeUsage(worker ? tick * second / 10 : 0,
                            ram: worker ? bytes : 1024, start: row.id.start * second)
                    }
                    f.desktopThreads[server.id] = t >= opening ? 1 : 0
                    f.failed = fault == .failedList && t == 8
                    f.omitted = fault != .none && (t == firstMiss || hidden) ? 5 : nil
                    f.recheck = { row in
                        if row.id.pid == 5 && (hidden || (fault == .earlier && t == 7)) { return nil }
                        return row
                    }
                    let missingUsage = fault == .unavailable && (8...10).contains(t)
                    if missingUsage { f.counters[5] = nil }
                    f.uncollected = missingUsage ? [5] : []
                    let snap = sampler.poll(clock: { tick * second })
                    tick += UInt64(snap.pollSeconds)
                    guard t >= 8, !f.failed else { continue }
                    let owners = snap.sessions.filter { $0.processes.contains { $0.pid == 5 } }
                    check(!snap.sessions.contains { $0.id == server.id && $0.state == .active },
                          whereAt + " unrelated server activity")
                    if t >= 27 || replaced || moved {
                        check(snap.leftBehind.count == 0 && owners.map(\.id.pid) == (moved && t < 27 ? [6] : []),
                              whereAt + " exit, replacement or new owner")
                    } else if hidden || missingUsage {
                        check(owners.isEmpty && snap.leftBehind.processes.isEmpty &&
                              snap.total.partialRAM && snap.total.partialCPU, whereAt + " invisible gap")
                    } else {
                        check(owners.isEmpty && snap.leftBehind.count == 1 &&
                              snap.leftBehind.processes.first?.ramBytes == bytes, whereAt + " fresh survivor")
                    }
                }
            }
        }
    }
    print("PASS L173 terminal exit, earlier or later missing row, group conflict and physical owner")
}

// Exercise both the ordinary detached walk and recovery with an unrelated
// server opening in the same group. Vary the footprint on every reading.
func testTerminalWorkerChains() {
    enum Scenario: CaseIterable {
        case path, pathHelper, expiredPath, otherPath, ownerClock, helperClock
        case helper, lingering, doubleMiss, reuse, staleOwner
        case child, grandchild, independent, moved, replaced, switched, changedParent, foreign
    }
    for cli in ["claude", "codex"] {
        for scenario in Scenario.allCases {
            let f = FakeProcesses()
            var sampler = Sampler(source: f, uid: 501, monitor: 99)
            let host = fakeRow(2, 1, tty: false, start: 2)
            var server = fakeRow(3, 2, tty: false, start: 3, name: "codex")
            server.group = 3
            let owner = fakeRow(4, 1, start: 4, name: cli)
            let invalid = [.expiredPath, .otherPath, .ownerClock, .helperClock, .staleOwner].contains(scenario)
            let privateGroup = invalid || [.replaced, .changedParent].contains(scenario)
            let branch = [.helper, .lingering, .doubleMiss, .pathHelper, .helperClock].contains(scenario)
            let child = [.child, .grandchild, .independent, .moved, .replaced, .switched,
                         .changedParent, .foreign].contains(scenario)
            let path = [.path, .pathHelper, .expiredPath, .otherPath, .ownerClock, .helperClock].contains(scenario)
            let end = scenario == .expiredPath ? 9 : 8
            // A custom bin path releases its attached tree on lost recognition.
            f.paths = [3: release, 4: "/opt/tools/bin/" + cli, 7: "/usr/local/bin/codex", 9: "/usr/local/bin/claude"]
            var tick: UInt64 = 100
            for t in 0...22 {
                let note = "\(cli) \(scenario) \(t)"
                var pathReads = 0
                f.readPath = { pid, value in
                    if pid == 4 && path && t >= 7 {
                        pathReads += 1
                        return scenario == .otherPath ? "/usr/bin/unrelated" : nil
                    }
                    return value
                }
                f.processes = [host, server]
                if t < end { f.processes.append(owner) }
                if t >= end && (scenario == .reuse || scenario == .staleOwner) {
                    f.processes.append(fakeRow(4, 1, tty: false, start: scenario == .reuse ? 14 : 1))
                }
                let helper = branch && t < (scenario == .lingering ? 19 : scenario == .doubleMiss ? 10 : 8)
                if helper { f.processes.append(fakeRow(6, t < 8 ? 4 : 1, tty: false, start: 5)) }
                let worker = t < (child ? 14 : 19)
                if worker {
                    var job = fakeRow(5, helper ? 6 : t < end ? 4 : 1, tty: false, start: 6)
                    job.group = privateGroup ? 5 : 3
                    f.processes.append(job)
                }
                let independent = scenario == .independent && t >= 12
                let moved = scenario == .moved && t >= 12
                if moved { f.processes.append(fakeRow(9, 1, start: 7, name: "claude")) }
                let replaced = scenario == .replaced && t >= 14
                if child && t >= 10 && t < 19 {
                    var leaf = fakeRow(7, moved ? 9 : worker ? 5 : 1, uid: scenario == .foreign ? 502 : 501,
                                       tty: independent, start: replaced ? 17 : 8,
                                       name: independent ? "codex" : scenario == .switched && t >= 12 ? "other" : "leaf")
                    leaf.group = privateGroup ? 7 : 3
                    f.processes.append(leaf)
                    if scenario == .grandchild {
                        f.processes.append(fakeRow(8, 7, tty: false, start: 9))
                    }
                }
                f.processes.reverse()
                f.counters = [:]
                for row in f.processes {
                    let active = row.id.pid == 5 || row.id.pid == 7
                    let bytes = UInt64(t + Int(row.id.pid)) << 20
                    let mismatch = t == 7 && ((scenario == .ownerClock && row.id.pid == 4) ||
                                              (scenario == .helperClock && row.id.pid == 6))
                    f.counters[Int(row.id.pid)] = fakeUsage(active ? tick * second / 8 : 0,
                        ram: bytes, start: (row.id.start + (mismatch ? 1 : 0)) * second)
                }
                f.desktopThreads[server.id] = t >= end ? 1 : 0
                let hidden = scenario == .doubleMiss && (8...10).contains(t)
                f.omitted = !path && (t == end || hidden) ? 5 : nil
                f.recheck = { row in
                    if hidden && row.id.pid == 5 { return nil }
                    if scenario == .changedParent && row.id.pid == 7 { return nil }
                    return row
                }
                let result = sampler.poll(clock: { tick * second })
                tick += UInt64(result.pollSeconds)
                let left = result.leftBehind.processes
                check(pathReads <= 2, note + " per-worker executable retry")
                if t == 7 && [.path, .pathHelper, .expiredPath].contains(scenario) {
                    check(result.isEmpty && result.pollSeconds == 1 && result.total.partialRAM,
                          note + " one quick recheck without phantom usage")
                }
                if t == 8 && scenario == .expiredPath {
                    check(result.isEmpty && result.pollSeconds == 1 && !result.total.partialRAM,
                          note + " ownership expired before the scheduling retry")
                }
                guard t >= end else { continue }
                if worker && !hidden && !invalid && !(helper && t == 8) {
                    check(left.filter { $0.pid == 5 }.map(\.ramBytes) == [UInt64(t + 5) << 20],
                          note + " missing or duplicate worker")
                } else {
                    check(!left.contains { $0.pid == 5 }, note + " stale worker")
                }
                check(!result.sessions.contains { $0.id == server.id &&
                    ($0.state == .active || $0.processes.contains { $0.pid == 5 || $0.pid == 7 }) },
                    note + " unrelated group claim")
                if child && t >= 10 && t < 19 {
                    let switched = scenario == .switched && t >= 12
                    let valid = !independent && !moved && !replaced && !switched &&
                        scenario != .changedParent && scenario != .foreign
                    let amounts = left.filter { $0.pid == 7 }.map(\.ramBytes)
                    check(amounts == (valid ? [UInt64(t + 7) << 20] : []), note + " child identity")
                    if switched { check(result.total.partialRAM && result.total.partialCPU, note + " child exec") }
                    if independent || moved {
                        let root: Int32 = moved ? 9 : 7
                        check(result.sessions.contains { $0.id.pid == root && $0.processes.contains { $0.pid == 7 } },
                              note + " independent owner")
                    }
                    if scenario == .grandchild {
                        check(left.filter { $0.pid == 8 }.map(\.ramBytes) == [UInt64(t + 8) << 20],
                              note + " grandchild")
                    }
                }
                if t >= 20 { check(result.leftBehind.count == 0 && !result.total.partialRAM, note + " cleanup") }
            }
        }
    }
    print("PASS L175 single path interruption, expiry and changed executable")
    print("PASS L176 terminal helper exit, simultaneous gaps and surviving helper")
    print("PASS L177 fresh children, parent exit, program change, descendants and new owners")
    print("PASS L178 terminal reuse, stale owner row and worker replacement")
}

// Change the amounts every poll so recovery cannot pass with cached RAM.
private func terminalPoll(_ f: FakeProcesses, _ sampler: inout Sampler, _ t: Int, wake: Bool = false) -> Snapshot {
    f.counters = [:]
    let tick = UInt64(100 + t) * second
    for row in f.processes {
        let pid = Int(row.id.pid)
        f.counters[pid] = fakeUsage(pid == 5 ? tick / 10 : 0, ram: UInt64(t + pid) << 20,
                                    start: row.id.start * second)
    }
    return sampler.poll(woke: wake, clock: { tick })
}

func testTerminalRetryTiming() {
    enum Fault: CaseIterable { case short, long, replaced, mismatched, wake, exit }
    for cli in ["claude", "codex"] {
        for fault in Fault.allCases {
            let f = FakeProcesses()
            let terminal = fakeRow(4, 1, start: 4, name: cli)
            var sampler = Sampler(source: f, uid: 501, monitor: 99)
            var t = 0
            var polls: [Int] = []
            while t <= 33 {
                let live = fault == .short ? t < 14 : fault != .exit || t < 10
                f.processes = live ? [terminal] : []
                if t < 27 {
                    f.processes.append(fakeRow(5, live ? 4 : 1, tty: false,
                                               start: fault == .replaced && t >= 10 ? 15 : 5))
                }
                f.paths = [4: "/opt/custom/bin/" + cli]
                if t >= 8 && !(fault == .short && t >= 10) {
                    f.paths[4] = fault == .mismatched && t >= 10 ? "/usr/bin/other" : nil
                }
                let snap = terminalPoll(f, &sampler, t, wake: fault == .wake && t == 10)
                let note = "L179 \(cli) \(fault) \(t)"
                if t >= 8 { polls.append(t) }
                if fault == .short && t >= 10 && t < 14 {
                    check(snap.sessions.first?.id == terminal.id, note + " restored terminal")
                } else if fault == .short && t >= 14 && t < 27 {
                    check(snap.leftBehind.processes.map(\.ramBytes) == [UInt64(t + 5) << 20], note + " survivor")
                } else if t >= 8 {
                    check(snap.isEmpty && snap.leftBehind.processes.isEmpty, note + " no retained charge")
                }
                if t == 10 && ![.short, .long, .replaced].contains(fault) {
                    check(snap.pollSeconds == 5, note + " canceled check")
                }
                t += snap.pollSeconds
            }
            if fault == .short { check(polls.contains(10) && polls.contains(13), "L179 check before exit") }
            if fault == .long || fault == .replaced {
                let cutoff = fault == .long ? 24 : 25
                check(polls == Array(8...cutoff) + [cutoff + 5], "L179 preserve idle phase after cutoff")
            }
        }
        // Either sibling can exit. Losing it at second 10 must not push
        // the second 14 check past the terminal's exit at 15.
        for survivor: Int32 in [5, 6] {
            let f = FakeProcesses()
            let terminal = fakeRow(4, 1, start: 4, name: cli)
            var sampler = Sampler(source: f, uid: 501, monitor: 99)
            for t in 0...16 {
                f.paths = [4: "/opt/custom/bin/" + cli]
                if (8..<14).contains(t) { f.paths[4] = nil }
                f.processes = t < 15 ? [terminal] : []
                for pid: Int32 in [5, 6] where pid == survivor || t < 10 {
                    f.processes.append(fakeRow(pid, t < 15 ? 4 : 1, tty: false, start: UInt64(pid)))
                }
                let snapshot = terminalPoll(f, &sampler, t)
                if (8..<14).contains(t) {
                    check(snapshot.isEmpty && snapshot.pollSeconds == 1, "L179 keep checking surviving sibling")
                } else if t == 14 {
                    check(snapshot.sessions.first?.id == terminal.id, "L179 identify returning parent")
                } else if t >= 15 {
                    check(snapshot.leftBehind.processes.map(\.pid) == [survivor], "L179 only surviving sibling")
                }
            }
        }
    }
    print("PASS L179 bounded empty-panel checks, restoration and cancellation without extending ownership")
}

func testIndependentGroupLeader() {
    enum Change: CaseIterable { case promoted, sameGroup, nested, attachedLater, pathGap, noTTY }
    for cli in ["claude", "codex"] {
        for change in Change.allCases {
            let f = FakeProcesses()
            var sampler = Sampler(source: f, uid: 501, monitor: 99)
            var server = fakeRow(3, 2, tty: false, start: 3, name: "codex")
            server.group = 3
            f.desktopThreads[server.id] = 1
            for t in 0...14 {
                let connected = t < 6 && (change == .nested || (change == .attachedLater && t >= 3))
                var job = fakeRow(5, connected ? 3 : 1, tty: t >= 6 && change != .noTTY,
                                  start: 5, name: t >= 6 ? cli : "worker")
                job.group = t < 6 || change == .sameGroup ? 3 : 5
                f.paths = [3: release]
                if t >= 6 && !(change == .pathGap && t == 6) { f.paths[5] = "/usr/local/bin/" + cli }
                f.processes = [fakeRow(2, 1, tty: false, start: 2), server]
                if t < 12 { f.processes += [fakeRow(6, 5, tty: false, start: 6), job] }
                let snap = terminalPoll(f, &sampler, t)
                let note = "L181 \(cli) \(change) \(t)"
                if t == 2 { check(snap.sessions.first?.hasGroupMatch == (change != .nested), note + " initial link") }
                if t >= 8 && t < 12 {
                    let independent = change == .promoted || change == .pathGap
                    let tree = snap.sessions.first { $0.id.pid == (independent ? 5 : 3) }
                    let ids = snap.sessions.flatMap(\.processes).map(\.pid)
                    check(snap.sessions.count == (independent ? 2 : 1) && Set(ids).count == 3 && ids.count == 3 &&
                          tree?.processes.contains { $0.pid == 6 } == true && snap.leftBehind.count == 0,
                          note + " independent tree or original physical owner")
                }
                if t >= 13 { check(snap.sessions.count == 1 && snap.leftBehind.count == 0, note + " exit") }
            }
        }
    }
    print("PASS L181 independent terminal group leader, actual nested clients, physical reattachment and exit")
}

func testDetachedLinks() {
    enum History: CaseIterable { case born, grandchild, stagger, noMiss, transfer, renamed, renamedTransfer, regrouped }
    for history in History.allCases {
        for reversed in [false, true] {
            let f = FakeProcesses()
            var sampler = Sampler(source: f, uid: 501, monitor: 99)
            var server = fakeRow(3, 2, tty: false, start: 3, name: "codex")
            server.group = 3
            let stagger = history == .stagger
            for t in 0...21 {
                f.paths = [3: release, 4: "/opt/tools/bin/claude", 10: "/usr/local/bin/codex"]
                if stagger && t == 6 { f.paths[4] = nil }
                f.processes = [fakeRow(2, 1, tty: false, start: 2), server]
                if t < 8 { f.processes.append(fakeRow(4, 1, start: 4, name: "claude")) }
                if t < (stagger ? 7 : 13) {
                    let renamed = (history == .renamed || history == .renamedTransfer) && t >= 9
                    var helper = fakeRow(6, t < 8 ? 4 : 1, tty: false, start: 6,
                                         name: renamed ? "linker" : "worker")
                    if history == .regrouped { helper.group = t < 9 ? 6 : 3 }
                    f.processes.append(helper)
                }
                if history == .grandchild && (10..<13).contains(t) {
                    f.processes.append(fakeRow(7, 6, tty: false, start: 7))
                }
                let moved = (history == .transfer || history == .renamedTransfer) && t >= 15
                if moved { f.processes.append(fakeRow(10, 1, start: 8, name: "codex")) }
                if (stagger || t >= 10) && t < 19 {
                    let detached = stagger ? t >= 7 : t >= 13
                    let parent: Int32 = moved ? 10 : detached ? 1 : history == .grandchild ? 7 : 6
                    var job = fakeRow(5, parent, tty: false, start: 9)
                    job.group = 3
                    f.processes.append(job)
                }
                f.desktopThreads[server.id] = t >= 8 ? 1 : 0
                f.omitted = t == (stagger ? 9 : 13) && history != .noMiss ? 5 : nil
                if reversed { f.processes.reverse() }
                let snap = terminalPoll(f, &sampler, t)
                let issue = [.renamed, .renamedTransfer, .regrouped].contains(history) ? "L184" : stagger ? "L182" : "L180"
                let note = "\(issue) \(history) \(t)"
                guard t >= (stagger ? 8 : 10) else { continue }
                let lines = snap.leftBehind.processes.filter { $0.pid == 5 }
                let owners = snap.sessions.filter { $0.processes.contains { $0.pid == 5 } }
                check(lines.map(\.ramBytes) == (t < 19 && !moved ? [UInt64(t + 5) << 20] : []),
                      note + " fresh detached job")
                check(owners.map(\.id.pid) == (moved && t < 19 ? [10] : []) &&
                      !snap.sessions.contains { $0.id == server.id && $0.state == .active },
                      note + " physical takeover or unrelated activity")
            }
        }
    }
    print("PASS L184 helper program change before launch, omitted child and fresh transfer")
    print("PASS L180 ordinary Left Behind children and grandchildren, reversed rows, transfer and cleanup")
    print("PASS L182 helper exit after launcher path loss and a second omission after terminal exit")
}

func testTerminalDeadlines() {
    enum Change: CaseIterable { case exec, missingChild, missingRoot, newChild }
    for cli in ["claude", "codex"] {
        for change in Change.allCases {
            for restored in [14, 19, 20, 21, 24, 26] {
                let f = FakeProcesses()
                var sampler = Sampler(source: f, uid: 501, monitor: 99)
                var t = 0
                var recovered = false
                while t <= 29 {
                    let root = fakeRow(4, 1, start: 4, name: cli)
                    f.paths = [4: "/opt/managed/bin/" + cli]
                    if (8..<restored).contains(t) { f.paths[4] = nil }
                    let changed = t >= 11
                    let child = fakeRow(5, t > restored ? 1 : 4, tty: false,
                                        start: changed && change == .newChild ? 15 : 5,
                                        name: changed && change == .exec ? "linker" : "worker")
                    f.processes = t > restored ? [child] : [root, child]
                    f.omitted = t != 11 ? nil : change == .missingChild ? 5 : change == .missingRoot ? 4 : nil
                    let snap = terminalPoll(f, &sampler, t)
                    let note = "L179 \(cli) \(change) return \(restored) at \(t)"
                    if (8..<restored).contains(t) {
                        check(snap.isEmpty && snap.leftBehind.count == 0, note + " no stale charge")
                    }
                    if t == restored {
                        recovered = snap.sessions.first?.id == root.id
                    } else if t > restored {
                        check(snap.leftBehind.processes.map(\.ramBytes) == [UInt64(t + 5) << 20], note + " fresh worker")
                    }
                    t += snap.pollSeconds
                }
                check(recovered, "L179 restored before terminal exit")
            }
        }
    }
    print("PASS L179 check deadlines despite exec, omitted rows and child PID reuse")
}

func testReturningWorkerFamily() {
    enum History: CaseIterable { case nested, estimated, renewed, replaced, moved }
    for cli in ["claude", "codex"] {
        for history in History.allCases {
            let nested = history != .estimated
            let interrupted = history == .nested || history == .estimated
            for misses in interrupted ? [1, 2] : [3] {
                let f = FakeProcesses()
                var sampler = Sampler(source: f, uid: 501, monitor: 99)
                var server = fakeRow(3, 2, tty: false, start: 3, name: "codex")
                server.group = 3
                f.desktopThreads[server.id] = 1
                let first = nested ? 5 : 10
                let returned = first + misses
                for t in 0...210 {
                    let terminal = t >= (interrupted ? returned : 10)
                    let moved = history == .moved && terminal
                    let reused = history == .replaced && t >= returned
                    let missing = (first..<returned).contains(t) || (!interrupted && t == 9)
                    let absentChild = interrupted && t == returned
                    let attached = nested && t < 5
                    f.processes = [fakeRow(2, 1, tty: false, start: 2), server]
                    if attached { f.processes.append(fakeRow(4, 3, tty: false, start: 4)) }
                    if moved { f.processes.append(fakeRow(8, 1, start: 4, name: "claude")) }
                    var job = fakeRow(5, moved ? 8 : attached ? 4 : 1, tty: terminal, start: reused ? 7 : 5,
                                      name: terminal ? cli : "worker")
                    job.group = terminal ? 5 : 3
                    var child = fakeRow(6, 5, tty: false, start: reused ? 8 : 6)
                    child.group = job.group
                    f.processes.append(job)
                    // For the takeover check, launch a fresh child under
                    // the new owner, with no competing prior assignment.
                    if t < 205 && (history != .moved || moved) { f.processes.append(child) }
                    f.paths = [3: release, 5: terminal ? "/custom/bin/" + cli : "/opt/worker",
                               6: "/opt/job", 8: "/usr/local/bin/claude"]
                    let absent: Int32? = missing ? 5 : absentChild ? 6 : nil
                    f.omitted = absent
                    f.recheck = { row in row.id.pid == absent ? nil : row }
                    let now = UInt64(100 + t) * second
                    let work = UInt64(min(100 + t, 140)) * second / 10
                    f.counters = [:]
                    for row in f.processes {
                        let pid = row.id.pid
                        f.counters[Int(pid)] = fakeUsage(pid == 6 ? work : 0, child: pid == 5 && t >= 205 ? work : 0,
                                                         start: row.id.start * second)
                    }
                    let snap = sampler.poll(clock: { now })
                    let note = "\(history) \(cli) \(misses) at \(t)"
                    let owners = snap.sessions.filter { $0.processes.contains { $0.pid == 5 } }
                    if missing { check(owners.isEmpty, note + " unverified worker is never billed") }
                    guard t >= 15 else { continue }
                    let expected: Int32 = moved ? 8 : reused || !nested ? 5 : 3
                    check(owners.map(\.id.pid) == [expected], note + " verified owner")
                    guard let pet = owners.first else { continue }
                    check(pet.processes.filter { $0.pid == 6 }.count == (t < 205 ? 1 : 0), note + " child once")
                    if !interrupted { break }
                    check(!pet.readings.partialCPU && pet.readings.cpuPercent == (t <= 40 ? 10 : 0),
                          note + " live work and later collection")
                    if t == 39 { check(pet.state == .active, note + " active child") }
                    if t == 90 { check(pet.state == .recentlyQuiet, note + " sparkle") }
                    if t >= 200 { check(pet.state == .quiet, note + " sleep through wait") }
                }
            }
        }
    }
    print("PASS L186 fresh group match after three misses, recheck, transfer and replacement")
    print("PASS L187 staggered worker and child return, activity, sparkle, sleep and collection")
}

func testMissingClientOrigins() {
    enum Origin: CaseIterable { case nested, estimated, serverExit, reuse, transferred }
    for cli in ["claude", "codex"] {
        for origin in Origin.allCases {
            let f = FakeProcesses()
            var sampler = Sampler(source: f, uid: 501, monitor: 99)
            var server = fakeRow(3, 2, tty: false, start: 3, name: "codex")
            server.group = 3
            f.desktopThreads[server.id] = 1
            for t in 0...18 {
                let nested = origin != .estimated && origin != .serverExit
                let miss = t == (nested ? 5 : 9)
                let transfer = origin == .transferred && t >= 6
                let changed = t >= 9
                f.processes = [fakeRow(2, 1, tty: false, start: 2)]
                if origin != .serverExit || t < 9 { f.processes.append(server) }
                if nested && t < 5 { f.processes.append(fakeRow(4, 3, tty: false, start: 4)) }
                f.paths = [3: release, 8: "/usr/local/bin/claude"]
                if transfer { f.processes.append(fakeRow(8, 1, start: 4, name: "claude")) }
                if t < 16 {
                    var job = fakeRow(5, transfer ? 8 : nested && t < 5 ? 4 : 1,
                                      tty: changed, start: origin == .reuse && t >= 6 ? 7 : 5,
                                      name: changed ? cli : "worker")
                    job.group = changed ? 5 : 3
                    f.processes.append(job)
                    if changed { f.paths[5] = "/custom/bin/" + cli }
                    if !nested {
                        var child = fakeRow(6, 5, tty: false, start: 6)
                        child.group = 3
                        f.processes.append(child)
                    }
                }
                f.omitted = miss ? 5 : nil
                f.recheck = { row in miss && row.id.pid == 5 ? nil : row }
                let snap = terminalPoll(f, &sampler, t)
                let note = "\(nested ? "L183" : "L185") \(cli) \(origin) \(t)"
                let clients = snap.sessions.filter { $0.processes.contains { $0.pid == 5 } }
                if miss || t >= 16 { check(clients.isEmpty, note + " no charge") }
                if (10..<16).contains(t) {
                    let expected: Int32 = transfer ? 8 : origin == .nested ? 3 : 5
                    check(clients.map(\.id.pid) == [expected], note + " verified owner")
                    if !nested {
                        check(clients.first?.processes.contains { $0.pid == 6 } == true, note + " child follows parent")
                    }
                }
            }
        }
    }
    print("PASS L183 physical nesting after a gap, PID reuse and actual transfer")
    print("PASS L185 independent terminal and physical child after missed promotion")
}

func testTerminalInterruptedDeadlines() {
    for cli in ["claude", "codex"] {
        for peer in [false, true] {
            // A worker changes program at 9 and the terminal at 10,
            // or a second terminal appears at 20 and leaves at 21.
            // The final two returns check the old five-second cadence.
            let cutoff = peer ? 31 : 30
            for restored in peer ? [24, 26, 29, cutoff, cutoff + 5] : [11, 14, 15, 25, cutoff, cutoff + 5] {
                let f = FakeProcesses()
                var sampler = Sampler(source: f, uid: 501, monitor: 99)
                var t = 0
                var recovered = false
                while t <= restored + 2 {
                    let root = fakeRow(4, 1, start: 4, name: !peer && t >= 10 ? "updated" : cli)
                    let job = fakeRow(5, t > restored ? 1 : 4, tty: false, start: 5,
                                      name: !peer && t >= 9 ? "linker" : "worker")
                    f.processes = t > restored ? [job] : [root, job]
                    if peer && t == 20 { f.processes.append(fakeRow(7, 1, start: 7, name: "codex")) }
                    f.paths = [4: "/opt/custom/bin/" + cli, 7: "/opt/custom/bin/codex"]
                    if (8..<restored).contains(t) { f.paths[4] = nil }
                    if restored == 15 && t == 11 { f.paths[4] = "/tools/updater" }
                    let snap = terminalPoll(f, &sampler, t)
                    let note = "L179 \(cli) peer \(peer) return \(restored) at \(t)"
                    if (8..<restored).contains(t) {
                        let expected: [Int32] = peer && t == 20 ? [7] : []
                        check(snap.sessions.map(\.id.pid) == expected && snap.leftBehind.count == 0, note + " no stale charge")
                        check(snap.pollSeconds == (t < cutoff ? 1 : 5), note + " bounded retry")
                    } else if t == restored {
                        recovered = snap.sessions.first?.id == root.id
                    } else if t > restored {
                        check(snap.leftBehind.processes.map(\.ramBytes) == [UInt64(t + 5) << 20], note + " fresh survivor")
                    }
                    t += snap.pollSeconds
                }
                check(recovered, "L179 recovered before terminal exit")
            }
        }
    }
    print("PASS L179 short peer and same-lifetime launcher exec preserve early and late checks")
}

// A child born after its launcher detached may open its own terminal.
// One seen inside the server first stays nested. A missing identity must
// not swap the two in either direction, or lend either history to a
// different lifetime or owner.
func testDetachedBirthOrder() {
    enum Control: CaseIterable { case same, grouped, reused, adopted, blind }
    let schedules: [(name: String, misses: [Bool])] = [
        ("clean", []), ("one", [true]), ("two", [true, true]), ("three", [true, true, true]),
        ("twoOne", [true, true, false, false, true]), ("threeOne", [true, true, true, false, true]),
    ]
    for cli in ["claude", "codex"] {
        for late in [true, false] {
            for schedule in schedules {
                for control in Control.allCases {
                    let gap = schedule.misses.count
                    if control == .adopted && gap != 3 && gap != 5 { continue }
                    if control == .blind && gap < 2 { continue }
                    // A terminal that returns from a miss without its own
                    // group is a new root on every build. Not this issue.
                    if (control == .grouped || control == .reused) && gap == 5 { continue }
                    let f = FakeProcesses()
                    var sampler = Sampler(source: f, uid: 501, monitor: 99)
                    var server = fakeRow(3, 2, tty: false, start: 3, name: "codex")
                    server.group = 3
                    f.desktopThreads[server.id] = 1
                    for t in 0...20 {
                        let detached = late ? t >= 2 : t >= 5
                        let terminal = t >= 10
                        let replaced = control == .reused && t >= 8
                        let moved = control == .adopted && t >= 8
                        f.processes = [fakeRow(2, 1, tty: false, start: 2), fakeRow(9, 1, start: 1, name: "claude")]
                        if t < 18 { f.processes.append(server) }
                        if !detached {
                            var helper = fakeRow(4, 3, tty: false, start: 4)
                            helper.group = 3
                            f.processes.append(helper)
                        }
                        if t < 5 {
                            var launcher = fakeRow(6, detached ? 1 : 4, tty: false, start: 5)
                            launcher.group = 3
                            f.processes.append(launcher)
                        }
                        if (3..<18).contains(t) {
                            var child = fakeRow(8, t < 5 ? 6 : moved ? 9 : 1, tty: terminal,
                                                start: replaced ? 107 : 102, name: terminal ? cli : "worker")
                            // Without its own group only the earlier birth
                            // order can make this terminal independent.
                            child.group = terminal && control != .grouped && control != .reused ? 8 : 3
                            f.processes.append(child)
                        }
                        f.paths = [3: release, 9: "/usr/local/bin/claude"]
                        if terminal { f.paths[8] = "/usr/local/bin/" + cli }
                        let missing = t >= 5 && t - 5 < gap && schedule.misses[t - 5]
                        f.omitted = missing ? 8 : nil
                        f.recheck = { row in missing && row.id.pid == 8 ? nil : row }
                        let now = UInt64(100 + t) * second
                        f.counters = [:]
                        for row in f.processes {
                            let pid = Int(row.id.pid)
                            f.counters[pid] = fakeUsage(pid == 8 ? UInt64(t) * second / 20 : 0,
                                                        ram: UInt64(t + pid) << 20, start: row.id.start * second)
                        }
                        if control == .blind && t == 6 { f.counters[8] = nil }
                        let snap = sampler.poll(clock: { now })
                        let note = "L188 \(cli) \(late ? "late" : "early") \(schedule.name) \(control) \(t)"
                        let lines = snap.sessions.flatMap(\.processes).filter { $0.pid == 8 }
                        let owners = snap.sessions.filter { $0.processes.contains { $0.pid == 8 } }
                        check(lines.count <= 1 && !snap.leftBehind.processes.contains { $0.pid == 8 && !owners.isEmpty },
                              note + " counted once")
                        if missing { check(lines.isEmpty, note + " no usage for a missing identity") }
                        if let line = lines.first {
                            check(line.ramBytes == UInt64(t + 8) << 20 && line.start == (replaced ? 107 : 102),
                                  note + " fresh reading of the current lifetime")
                        }
                        if t >= 18 { check(snap.leftBehind.count == 0 && lines.isEmpty, note + " exit") }
                        guard (12..<18).contains(t) else { continue }
                        let expected: Int32
                        switch control {
                        case .same, .grouped: expected = late ? 8 : 3
                        case .reused: expected = 3
                        case .adopted: expected = 9
                        case .blind:
                            // An earlier nesting needs the counter. See L186.
                            guard late else { continue }
                            expected = 8
                        }
                        check(owners.map(\.id.pid) == [expected], note + " verified owner")
                    }
                }
            }
        }
    }
    print("PASS L188 detached birth order across one to three missing identities, a second miss and no own group")
    print("PASS L188 no provisional history for a reused PID, an adopting terminal or a lost counter")
}

private struct Family {
    // Cumulative milliseconds at each poll, as the kernel would report them.
    var exits: [Int32: Int]
    var waits: [Int32: Int]
    // Every process stops working after this poll.
    var idle = Int.max
    // A fourth generation under 7. Its earlier work is spread over the
    // first eight polls and fully measured before any handoff. A final
    // burst lands just before its exit.
    var leaf: (earlier: Int, burst: Int)?
    let rate: [Int32: Int] = [3: 11, 5: 62, 6: 31, 7: 27]
    let initial: [Int32: Int] = [3: 250, 5: 620, 6: 340, 7: 90]
    let born: [Int32: Int] = [3: 3, 5: 5, 6: 6, 7: 7, 8: 8]
    var workers: [Int32] { leaf == nil ? [5, 6, 7] : [5, 6, 7, 8] }

    func parent(_ pid: Int32) -> Int32 { pid == 8 ? 7 : pid == 7 ? 6 : 5 }
    func own(_ pid: Int32, _ t: Int) -> Int {
        guard pid != 8 else {
            guard let leaf else { return 0 }
            return leaf.earlier * min(t, 8) / 8 + (t >= (exits[8] ?? 1000) ? leaf.burst : 0)
        }
        return initial[pid]! + rate[pid]! * min(t, (exits[pid] ?? 1000) - 1, idle)
    }
    func final(_ pid: Int32) -> Int {
        own(pid, exits[pid]!) + waits.keys.filter { parent($0) == pid && $0 != pid }.map(final).reduce(0, +)
    }
    func lifetime(_ pid: Int32) -> Int {
        1000 * (100 + exits[pid]! - born[pid]!) - 500 +
            waits.keys.filter { parent($0) == pid && $0 != pid }.map(lifetime).reduce(0, +)
    }
    // Independent jobs collected by the outer worker alongside each wait.
    func extra(_ t: Int) -> Int {
        var ms = 0
        if let wait = waits[6] { ms += (t >= wait ? 41 : 0) + (t >= wait + 1 ? 23 : 0) }
        if let wait = waits[7], t >= wait { ms += 57 }
        if let wait = waits[8], t >= wait { ms += 73 }
        return ms
    }
    func usage(_ pid: Int32, _ t: Int) -> Usage {
        let now = UInt64(100 + t) * second
        var paid = 0, life = 0
        for (child, wait) in waits where parent(child) == pid && child != pid && wait <= t {
            paid += final(child)
            life += lifetime(child)
        }
        if pid == 5 {
            paid += extra(t)
            life += 2 * extra(t)
        }
        let ended = exits[pid].map { $0 <= t } ?? false
        return Usage(user: UInt64(own(pid, t)) * second / 1000, system: 0,
                     childUser: UInt64(paid) * second / 1000, childSystem: 0, footprint: UInt64(pid) << 20,
                     startTicks: UInt64(born[pid]!) * second, childElapsed: UInt64(life) * second / 1000,
                     exitTicks: ended ? (UInt64(100 + exits[pid]!) * second - second / 2) : 0, readTicks: now)
    }
    // New work between two polls, in tenths of a percent of one core.
    func work(_ t: Int, server: Bool = true) -> Int {
        var ms = extra(t) - extra(t - 1)
        for pid in [3] + workers where server || pid != 3 { ms += own(pid, t) - own(pid, t - 1) }
        return ms
    }
}

// The server, the worker that becomes a terminal at poll 11, its child
// and a grandchild. `hidden` rows are missing from both the list and the
// direct lookup while their counters stay readable.
private func promotedFamily(_ cli: String, _ family: Family, hidden: [Int: Set<Int32>], reversed: Bool,
                            adopted: Bool = false, last: Int = 25,
                            _ body: (Int, Snapshot) -> Void) {
    let f = FakeProcesses()
    var sampler = Sampler(source: f, uid: 501, monitor: 99)
    var server = fakeRow(3, 2, tty: false, start: 3, name: "codex")
    server.group = 3
    f.desktopThreads[server.id] = 1
    for t in 0...last {
        let terminal = t >= 11
        f.processes = [fakeRow(2, 1, tty: false, start: 2), fakeRow(9, 1, start: 1, name: "claude"), server]
        f.paths = [3: release, 9: "/usr/local/bin/claude", 6: "/usr/bin/worker", 7: "/usr/bin/worker",
                   8: "/usr/bin/worker"]
        if terminal { f.paths[5] = "/opt/homebrew/bin/" + cli }
        f.counters = [2: fakeUsage(0, start: 2 * second), 9: fakeUsage(0, start: second)]
        f.counters[3] = family.usage(3, t)
        for pid in family.workers {
            // An exit record stays readable until the parent's wait.
            if let wait = family.waits[pid], wait <= t { continue }
            f.counters[Int(pid)] = family.usage(pid, t)
            if let exit = family.exits[pid], exit <= t { continue }
            let parent: Int32 = pid == 5 ? 1 : pid == 7 && adopted && t >= 12 ? 9 : family.parent(pid)
            var row = fakeRow(pid, parent, tty: pid == 5 && terminal, start: UInt64(family.born[pid]!),
                              name: pid == 5 && terminal ? cli : "worker")
            row.group = pid == 5 && terminal ? 5 : 3
            f.processes.append(row)
        }
        if reversed { f.processes.reverse() }
        let absent = hidden[t] ?? []
        f.omittedBranch = absent
        f.recheck = { row in absent.contains(row.id.pid) ? nil : row }
        let now = UInt64(100 + t) * second
        body(t, sampler.poll(clock: { now }))
    }
}

func testPromotedFamilyReturn() {
    func tenths(_ snap: Snapshot) -> Int { Int(((snap.total.cpuPercent ?? -1) * 10).rounded()) }
    func owner(_ pid: Int32, _ snap: Snapshot) -> Int32 {
        snap.sessions.first { $0.processes.contains { $0.pid == pid } }?.id.pid ?? 0
    }
    // The grandchild normally exits at 15 and is collected at 16. It can
    // also exit, and even be collected, while its parent is unreadable.
    var timings = [(exit: 15, wait: 16)]
    for exit in 11...14 { for wait in exit...(exit + 2) { timings.append((exit, wait)) } }
    var histories = 0
    for cli in ["claude", "codex"] {
        for reversed in [false, true] {
            for timing in timings {
                let family = Family(exits: [6: 18, 7: timing.exit], waits: [6: 18, 7: timing.wait])
                var control: [Int: (cpu: Int, partial: Bool, flags: Set<Issue>)] = [:]
                promotedFamily(cli, family, hidden: [:], reversed: reversed) { t, snap in
                    control[t] = (tenths(snap), snap.total.partialCPU, snap.total.issues)
                    if t >= 11 && t < 18 { check(owner(6, snap) == 5, "L190 control child follows its terminal") }
                    if t >= 1 && !snap.total.partialCPU {
                        check(tenths(snap) == family.work(t), "L190 \(cli) control \(timing) work at \(t)")
                    }
                }
                // Miss the child for one to three polls from the promotion,
                // optionally after missing the worker itself one poll earlier
                // or before missing the grandchild on the following poll.
                for polls in 1...3 {
                    for order in 0..<3 {
                        let both = order == 1, trailing = order == 2
                        if trailing && timing.exit <= 11 + polls { continue }
                        var hidden: [Int: Set<Int32>] = both ? [10: [5]] : [:]
                        for t in 11..<(11 + polls) { hidden[t] = [6] }
                        if trailing { hidden[11 + polls] = [7] }
                        let settled = 12 + polls + (trailing ? 1 : 0)
                        histories += 1
                        var shown = 0, done = 0
                        promotedFamily(cli, family, hidden: hidden, reversed: reversed) { t, snap in
                            let note = "L190 \(cli) \(timing) \(polls)\(both ? " both" : trailing ? " trailing" : "")\(reversed ? " reversed" : "") at \(t)"
                            let lines = snap.sessions.flatMap(\.processes) + snap.leftBehind.processes
                            check(Set(lines.map(\.pid)).count == lines.count, note + " counted once")
                            for pid in hidden[t] ?? [] { check(owner(pid, snap) == 0, note + " no usage while unreadable") }
                            guard t >= 1 else { return }
                            // An unflagged reading is the actual work. Work a
                            // hidden worker finished unseen can still arrive
                            // with its wait, marked approximate, but nothing
                            // already shown is ever counted again.
                            shown += max(0, tenths(snap))
                            done += family.work(t)
                            if !snap.total.partialCPU && !snap.total.issues.contains(.timing) {
                                check(tenths(snap) == family.work(t), note + " complete reading matches the work")
                            }
                            check(shown <= done, note + " no earlier CPU in a later rate")
                            guard t >= settled else { return }
                            for pid: Int32 in [6, 7] where family.exits[pid]! > t {
                                check(owner(pid, snap) == 5, note + " whole chain on the terminal")
                            }
                            check(owner(5, snap) == 5 && snap.sessions.count == 3, note + " independent terminal")
                            // One more poll can be needed when a payment
                            // arrives with the parent's first reading back.
                            if t >= settled + 2 {
                                check(control[t]! == (tenths(snap), snap.total.partialCPU, snap.total.issues),
                                      note + " same reading as the uninterrupted family")
                            }
                        }
                    }
                }
            }
            // A worker reported under an unrelated terminal keeps its
            // explicit owner. Only the promoted terminal finishes a release.
            let family = Family(exits: [6: 18, 7: 15], waits: [6: 18, 7: 16])
            promotedFamily(cli, family, hidden: [11: [6]], reversed: reversed, adopted: true, last: 14) { t, snap in
                if t >= 12 { check(owner(7, snap) == 3, "L190 \(cli) adopted elsewhere \(t) keeps the previous owner") }
            }
        }
    }
    print("PASS L190 \(histories) promotions with a missed child, both generations and exits while unreadable")
    print("PASS L190 collection, independent payments and later jobs match the uninterrupted family")
}

// A worker and its own child can miss the same lookups under an ordinary
// terminal. Once both are measured alive again, the joint reservation must
// not outlive them, swallow later work or keep the pet awake.
func testReturningBranch() {
    enum Gap: CaseIterable { case once, twice, late, staggered, replaced }
    func tenths(_ snap: Snapshot) -> Int { Int(((snap.total.cpuPercent ?? -1) * 10).rounded()) }
    var histories = 0
    for cli in ["claude", "codex"] {
        for elapsed in [true, false] {
            for reversed in [false, true] {
                for delay in [0, 3] {
                    let family = Family(exits: [6: 18, 7: 15], waits: [6: 18 + delay, 7: 16], idle: 24)
                    func run(_ hidden: [Int: Set<Int32>], replaced: Bool = false, last: Int = 230,
                             _ body: (Int, Snapshot, Session?) -> Void) {
                        let f = FakeProcesses()
                        var sampler = Sampler(source: f, uid: 501, monitor: 99)
                        for t in 0...last {
                            f.processes = [fakeRow(2, 1, tty: false, start: 2)]
                            f.paths = [5: "/opt/homebrew/bin/" + cli, 6: "/usr/bin/worker", 7: "/usr/bin/worker"]
                            f.counters = [2: fakeUsage(0, start: 2 * second)]
                            for pid: Int32 in [5, 6, 7] {
                                if let wait = family.waits[pid], wait <= t { continue }
                                var usage = family.usage(pid, t)
                                // A different process at the same PID from the return on.
                                let swapped = replaced && pid == 7 && t >= 7
                                if swapped {
                                    usage = Usage(user: UInt64(t) * second / 1000, system: 0, childUser: 0, childSystem: 0,
                                                  footprint: 7 << 20, startTicks: 106 * second, childElapsed: 0,
                                                  exitTicks: 0, readTicks: UInt64(100 + t) * second)
                                }
                                if !elapsed {
                                    usage.childElapsed = nil
                                    usage.readTicks = nil
                                    if usage.exitTicks == 0 { usage.exitTicks = nil }
                                }
                                f.counters[Int(pid)] = usage
                                if let exit = family.exits[pid], exit <= t { continue }
                                f.processes.append(fakeRow(pid, pid == 5 ? 2 : family.parent(pid), tty: pid == 5,
                                                           start: swapped ? 106 : UInt64(family.born[pid]!),
                                                           name: pid == 5 ? cli : "worker"))
                            }
                            if reversed { f.processes.reverse() }
                            let absent = hidden[t] ?? []
                            f.omittedBranch = absent
                            f.recheck = { row in absent.contains(row.id.pid) ? nil : row }
                            let now = UInt64(100 + t) * second
                            let snap = sampler.poll(clock: { now })
                            body(t, snap, snap.sessions.first)
                        }
                    }
                    var control: [Int: (cpu: Int, partial: Bool, state: Activity)] = [:]
                    run([:]) { t, snap, pet in
                        control[t] = (tenths(snap), snap.total.partialCPU, pet?.state ?? .neutral)
                        if t >= 1 && !snap.total.partialCPU {
                            check(tenths(snap) == family.work(t, server: false), "L189 \(cli) control work at \(t)")
                        }
                    }
                    check(control[8]?.state == .active && control[230]?.state == .quiet, "L189 control works, then sleeps")
                    for gap in Gap.allCases {
                        var hidden: [Int: Set<Int32>]
                        switch gap {
                        case .once, .replaced: hidden = [6: [6, 7]]
                        case .twice: hidden = [6: [6, 7], 7: [6, 7]]
                        case .late: hidden = [13: [6, 7]]
                        case .staggered: hidden = [6: [6, 7], 7: [7]]
                        }
                        let back = (hidden.keys.max() ?? 0) + 1
                        histories += 1
                        var shown = 0, done = 0
                        run(hidden, replaced: gap == .replaced) { t, snap, pet in
                            let note = "L189 \(cli) \(gap) \(elapsed ? "timed" : "untimed") delay \(delay)\(reversed ? " reversed" : "") at \(t)"
                            let lines = snap.sessions.flatMap(\.processes) + snap.leftBehind.processes
                            check(Set(lines.map(\.pid)).count == lines.count && snap.sessions.count == 1, note + " one pet, counted once")
                            for pid in hidden[t] ?? [] {
                                check(!lines.contains { $0.pid == pid }, note + " no usage while unreadable")
                            }
                            guard t >= 1, gap != .replaced else { return }
                            shown += max(0, tenths(snap))
                            done += family.work(t, server: false)
                            check(shown <= done, note + " no earlier CPU in a later rate")
                            if !snap.total.partialCPU && !snap.total.issues.contains(.timing) {
                                check(tenths(snap) == family.work(t, server: false), note + " complete reading matches the work")
                            }
                            // One clean reading follows the reset before a pose.
                            // A staggered return needs one for each of the two.
                            guard t > back + (gap == .staggered ? 2 : 1) else { return }
                            check(control[t]! == (tenths(snap), snap.total.partialCPU, pet?.state ?? .neutral),
                                  note + " same reading and pose as the uninterrupted family")
                        }
                    }
                }
            }
        }
    }
    print("PASS L189 \(histories) joint misses of a worker and its child, once, twice, late and staggered")
    print("PASS L189 final work, sibling payment, next job and sleep match the uninterrupted family")
}

// An unreadable path, a temporary updater and a brief second terminal.
// The check already scheduled for the first terminal must survive the
// visitor, without watching longer or charging anything unverified.
func testTerminalPeerDeadline() {
    enum Ending: CaseIterable { case returns, staysUpdater, recoversEarly, reused }
    for cli in ["claude", "codex"] {
        for peer in [false, true] {
            for ending in Ending.allCases {
                let f = FakeProcesses()
                var sampler = Sampler(source: f, uid: 501, monitor: 99)
                var t = 0, survived = 0, fast = 0
                while t < 30 {
                    let gone = t >= 16
                    // The updater replaces the program from 10. It gives
                    // way to the CLI again at 15, or at 12 for an early return.
                    let back = ending == .staysUpdater ? 100 : ending == .recoversEarly ? 12 : 15
                    let updater = t >= 10 && t < back
                    let swapped = ending == .reused && t >= 13
                    f.processes = []
                    f.paths = [21: "/custom/bin/codex", 5: t >= 9 ? "/usr/bin/clang" : "/usr/bin/worker"]
                    if !gone {
                        var root = fakeRow(4, 1, start: swapped ? 113 : 12, name: updater ? "updater" : cli)
                        root.group = 4
                        f.processes.append(root)
                        if t < 8 || t >= back { f.paths[4] = "/opt/local/bin/" + cli }
                        else if t >= 13 { f.paths[4] = "/opt/new/update" }
                    }
                    if peer && t == 13 {
                        var other = fakeRow(21, 1, start: 21, name: "codex")
                        other.group = 21
                        f.processes.append(other)
                    }
                    if t < 24 {
                        var job = fakeRow(5, gone || swapped ? 1 : 4, tty: false, start: 16, name: t >= 9 ? "clang" : "worker")
                        job.group = 4
                        f.processes.append(job)
                    }
                    f.counters = [:]
                    let bytes = UInt64(40 + t) << 20
                    for row in f.processes {
                        let job = row.id.pid == 5
                        f.counters[Int(row.id.pid)] = fakeUsage(job ? UInt64(100 + t) * second / 10 : 0,
                                                                ram: job ? bytes : 1024, start: row.id.start * second)
                    }
                    let now = UInt64(100 + t) * second
                    let snap = sampler.poll(clock: { now })
                    let note = "L179 \(cli) \(ending) peer \(peer) at \(t)"
                    let owners = snap.sessions.filter { $0.processes.contains { $0.pid == 5 } }
                    let left = snap.leftBehind.processes.filter { $0.pid == 5 }
                    check(owners.count + left.count <= 1 && (left + owners.flatMap(\.processes).filter { $0.pid == 5 })
                        .allSatisfy { $0.ramBytes == bytes && $0.start == 16 }, note + " one fresh reading at most")
                    check(owners.allSatisfy { $0.id.pid == 4 && $0.id.start == (swapped ? 113 : 12) } && (!gone || owners.isEmpty),
                          note + " only its verified terminal")
                    if (8..<min(back, 13)).contains(t) { check(owners.isEmpty && left.isEmpty, note + " nothing during the outage") }
                    if gone && t < 24 && left.count == 1 { survived += 1 }
                    if t >= 8 && snap.pollSeconds == 1 && snap.isEmpty { fast += 1 }
                    t += snap.pollSeconds
                }
                let note = "L179 \(cli) \(ending) peer \(peer)"
                // The fast checks stay inside the existing window.
                check(fast <= 24, note + " bounded empty-panel checks")
                switch ending {
                case .returns, .recoversEarly: check(survived == 8, note + " worker seen after every later poll")
                case .staysUpdater: check(survived == 0, note + " no session, no credit")
                case .reused: break
                }
            }
        }
    }
    print("PASS L179 pending check survives a brief peer beside a temporary updater, with unchanged limits")
}

// One generation deeper. A great-grandchild's fully measured earlier work
// must be deducted exactly once, whichever relatives are missed, in
// whatever order they return and however late it is collected. Nothing
// about a later reading may depend on how much it had done before.
func testDeepFamilyHandoff() {
    func tenths(_ snap: Snapshot) -> Int { Int(((snap.total.cpuPercent ?? -1) * 10).rounded()) }
    func owner(_ pid: Int32, _ snap: Snapshot) -> Int32 {
        snap.sessions.first { $0.processes.contains { $0.pid == pid } }?.id.pid ?? 0
    }
    // Unreadable PIDs on successive polls, starting with the promotion.
    let sequences: [[Set<Int32>]] = [
        [[6], [6, 8]], [[6], [8]], [[6], [7, 8]], [[6], [7], [8]], [[7], [7, 8]], [[6], [6, 8], [6, 7]],
        [[6, 7], [8]], [[6], [6, 7], [6, 8]], [[6], [6, 8], [6, 8], [6]], [[6], [6], [7]], [[6], [7, 8], [7, 8]],
        [[6], [8], [7]], [[6], [6, 7, 8]], [[7], [8]], [[6, 7], [6, 8], [7]],
    ]
    // When the leaf exits and when its parent collects it.
    let timings: [(exit: Int, wait: Int)] = [(13, 13), (13, 14), (13, 16), (14, 15), (15, 15), (18, 18), (18, 21)]
    var histories = 0
    for cli in ["claude", "codex"] {
        for reversed in [false, true] {
            for timing in timings {
                for burst in [0, 450] {
                    var control: [Int: [Int: (cpu: Int, partial: Bool, flags: Set<Issue>)]] = [:]
                    for earlier in [0, 400] {
                        let family = Family(exits: [8: timing.exit], waits: [8: timing.wait], leaf: (earlier, burst))
                        promotedFamily(cli, family, hidden: [:], reversed: reversed) { t, snap in
                            control[earlier, default: [:]][t] = (tenths(snap), snap.total.partialCPU, snap.total.issues)
                            if t >= 11 { check(owner(7, snap) == 5, "L191 control chain follows its terminal") }
                            if t >= 1 && !snap.total.partialCPU && !snap.total.issues.contains(.timing) {
                                check(tenths(snap) == family.work(t), "L191 \(cli) control \(timing) \(burst) work at \(t)")
                            }
                        }
                    }
                    for sequence in sequences {
                        var hidden: [Int: Set<Int32>] = [:]
                        for (offset, pids) in sequence.enumerated() { hidden[11 + offset] = pids }
                        let settled = 11 + sequence.count
                        histories += 1
                        // A leaf that is never measured again before its exit
                        // has no reading to price a final burst against.
                        let unseen = burst > 0 && timing.exit <= settled
                        var offsets: [Int: [Int: (Int, Bool)]] = [:]
                        for earlier in [0, 400] {
                            let family = Family(exits: [8: timing.exit], waits: [8: timing.wait], leaf: (earlier, burst))
                            var shown = 0, done = 0
                            promotedFamily(cli, family, hidden: hidden, reversed: reversed) { t, snap in
                                let note = "L191 \(cli) \(sequence.map { $0.sorted() }) \(timing) burst \(burst) earlier \(earlier)\(reversed ? " reversed" : "") at \(t)"
                                let lines = snap.sessions.flatMap(\.processes) + snap.leftBehind.processes
                                check(Set(lines.map(\.pid)).count == lines.count, note + " counted once")
                                for pid in hidden[t] ?? [] where family.exits[pid].map({ $0 > t }) ?? true {
                                    check(owner(pid, snap) == 0, note + " no usage while unreadable")
                                }
                                guard t >= 1 else { return }
                                shown += max(0, tenths(snap))
                                done += family.work(t)
                                check(shown <= done, note + " no earlier CPU in a later rate")
                                if !snap.total.partialCPU && !snap.total.issues.contains(.timing),
                                   !(unseen && (timing.exit...timing.wait).contains(t)) {
                                    check(tenths(snap) == family.work(t), note + " complete reading matches the work")
                                }
                                let clean = control[earlier]![t]!
                                if t >= 11 {
                                    offsets[earlier, default: [:]][t] = (tenths(snap) - clean.cpu, snap.total.partialCPU != clean.partial)
                                }
                                guard t >= settled else { return }
                                for pid: Int32 in [6, 7, 8] where family.exits[pid].map({ $0 > t }) ?? true {
                                    check(owner(pid, snap) == 5, note + " whole chain on the terminal")
                                }
                                check(owner(5, snap) == 5 && snap.sessions.count == 3, note + " independent terminal")
                                // The return poll itself has no rate, and a
                                // payment can need the parent's next reading.
                                guard t >= settled + 2 else { return }
                                if unseen && t <= timing.wait + 1 {
                                    // The burst is reported once: as seconds
                                    // when the exit is seen, or late with the wait.
                                    check(tenths(snap) == clean.cpu || tenths(snap) == clean.cpu + burst ||
                                          tenths(snap) == clean.cpu - burst, note + " final burst at most once")
                                } else {
                                    check(clean == (tenths(snap), snap.total.partialCPU, snap.total.issues),
                                          note + " same reading as the uninterrupted family")
                                }
                            }
                        }
                        // Nothing after the handoff depends on how much the
                        // leaf had done before it.
                        for t in (settled + 2)...25 where !unseen {
                            check(offsets[0]![t]! == offsets[400]![t]!,
                                  "L191 \(cli) \(sequence.map { $0.sorted() }) \(timing) burst \(burst) at \(t) independent of earlier work")
                        }
                    }
                }
            }
        }
    }
    // The leaf can be collected by a parent that is itself unreadable, and
    // that parent can exit before the terminal ever reads it. The wait that
    // finally delivers both lifetimes must deduct each measured part once.
    let relays: [(hidden: [Set<Int32>], leaf: (exit: Int, wait: Int), middle: (exit: Int, wait: Int))] = [
        ([[6, 7]], (11, 11), (12, 13)), ([[6, 7, 8]], (11, 11), (12, 13)), ([[6, 7], [7]], (11, 11), (12, 13)),
        ([[6, 7], [8]], (11, 11), (12, 13)), ([[6, 7], [7, 8]], (11, 11), (12, 13)),
        ([[6, 7, 8], [7]], (11, 11), (12, 13)), ([[6, 7, 8], [7, 8]], (11, 11), (12, 13)),
        ([[6, 7], [7], [6]], (13, 13), (14, 15)), ([[6, 7], [7], [6]], (13, 13), (14, 14)),
        ([[6], [7], [6]], (13, 13), (14, 15)), ([[6, 7], [6]], (12, 12), (13, 14)),
        ([[6, 7], [7], [6, 7]], (13, 13), (14, 15)), ([[6, 7]], (11, 12), (13, 14)),
    ]
    var relayed = 0
    for cli in ["claude", "codex"] {
        for reversed in [false, true] {
            for relay in relays {
                for leaf in [(earlier: 0, burst: 0), (400, 0), (400, 29), (0, 450)] {
                    relayed += 1
                    var hidden: [Int: Set<Int32>] = [:]
                    for (offset, pids) in relay.hidden.enumerated() { hidden[11 + offset] = pids }
                    let family = Family(exits: [8: relay.leaf.exit, 7: relay.middle.exit],
                                        waits: [8: relay.leaf.wait, 7: relay.middle.wait], leaf: leaf)
                    var shown = 0, done = 0
                    promotedFamily(cli, family, hidden: hidden, reversed: reversed) { t, snap in
                        let note = "L191 relay \(cli) \(relay.hidden.map { $0.sorted() }) \(relay.leaf) \(relay.middle) \(leaf)\(reversed ? " reversed" : "") at \(t)"
                        let lines = snap.sessions.flatMap(\.processes) + snap.leftBehind.processes
                        check(Set(lines.map(\.pid)).count == lines.count, note + " counted once")
                        guard t >= 1 else { return }
                        shown += max(0, tenths(snap))
                        done += family.work(t)
                        check(shown <= done, note + " no earlier CPU in a later rate")
                        if !snap.total.partialCPU && !snap.total.issues.contains(.timing) {
                            check(tenths(snap) == family.work(t), note + " complete reading matches the work")
                        }
                        // Once the outer wait has been read, nothing is left over.
                        guard t >= max(relay.middle.wait, 11 + relay.hidden.count) + 2 else { return }
                        check(owner(6, snap) == 5 && owner(5, snap) == 5, note + " chain on the terminal")
                        check(tenths(snap) == family.work(t) && !snap.total.partialCPU &&
                              !snap.total.issues.contains(.waiting), note + " settled reading")
                    }
                }
            }
        }
    }
    // After a long quiet spell the pet must be asleep when a late burst arrives.
    for cli in ["claude", "codex"] {
        for sequence: [Set<Int32>] in [[[6], [8]], [[6], [6, 8]], [[6], [7, 8]]] {
            var hidden: [Int: Set<Int32>] = [:]
            for (offset, pids) in sequence.enumerated() { hidden[11 + offset] = pids }
            let family = Family(exits: [8: 200], waits: [8: 200], idle: 17, leaf: (400, 450))
            var control: [Int: (cpu: Int, partial: Bool, state: Activity?)] = [:]
            promotedFamily(cli, family, hidden: [:], reversed: false, last: 204) { t, snap in
                control[t] = (tenths(snap), snap.total.partialCPU, snap.sessions.first { $0.id.pid == 5 }?.state)
            }
            check(control[199]?.state == .quiet && control[199]?.partial == false, "L191 control sleeps before the late burst")
            histories += 1
            promotedFamily(cli, family, hidden: hidden, reversed: false, last: 204) { t, snap in
                guard t >= 11 + sequence.count + 2 else { return }
                check(control[t]! == (tenths(snap), snap.total.partialCPU, snap.sessions.first { $0.id.pid == 5 }?.state),
                      "L191 \(cli) \(sequence.map { $0.sorted() }) long quiet at \(t) same reading and pose")
            }
        }
    }
    print("PASS L191 \(histories) four-generation handoffs, both return orders, early and late collection")
    print("PASS L191 readings independent of earlier work, final bursts once, sleep and the next job")
    print("PASS L191 \(relayed) collections relayed through an unreadable parent, each lifetime deducted once")
}

// Counters that can fail for a live process, without any sign of an exit.
private final class BlindCounters: ProcessSource {
    let base: FakeProcesses
    var blind = Set<Int32>()
    init(_ base: FakeProcesses) { self.base = base }
    func rows() -> [ProcessRow]? { base.rows() }
    func row(_ pid: Int32) -> ProcessRow? { base.row(pid) }
    func executable(_ pid: Int32) -> String? { base.executable(pid) }
    func directory(_ pid: Int32) -> String? { base.directory(pid) }
    func claudeSession(_ id: ProcessID) -> ClaudeSession? { base.claudeSession(id) }
    func codexServer() -> ProcessID? { base.codexServer() }
    func desktopThreadCount(_ id: ProcessID) -> Int? { base.desktopThreadCount(id) }
    func usage(_ pid: Int32) -> Usage? { blind.contains(pid) ? nil : base.usage(pid) }
    func collected(_ pid: Int32, startTicks: UInt64) -> Bool {
        !blind.contains(pid) && base.collected(pid, startTicks: startTicks)
    }
    func gone(_ pid: Int32) -> Bool { !blind.contains(pid) && base.gone(pid) }
    func waited(_ pid: Int32) -> Bool { !blind.contains(pid) && base.gone(pid) && base.usage(pid) == nil }
}

// A worker first measured inside its session stays nested when it is
// found again under the launcher that has since detached. One born after
// the launcher detached keeps its own terminal. Neither changes with the
// launcher surviving or exiting between two missed readings.
func testNestedAfterRecovery() {
    enum Control: CaseIterable { case same, reused, adopted }
    let schedules: [(name: String, misses: Set<Int>)] = [
        ("clean", []), ("first", [7]), ("second", [9]), ("spaced", [7, 9]), ("early", [5]), ("two", [5, 6]),
        ("three", [5, 6, 7]), ("apart", [5, 7]), ("late", [7, 8]), ("blind", [5, 6, 7]),
        ("churn", [7]), ("churnSpaced", [7, 9]),
    ]
    var histories = 0
    for cli in ["claude", "codex"] {
        for late in [true, false] {
            // The launcher exits before poll 9, or outlives the terminal.
            for launcherEnds in [9, 18] {
                for schedule in schedules {
                    for control in Control.allCases {
                      // Between polls the quarter-second check can find the
                      // worker under its detached launcher before a full poll does.
                      for quarter in [false, true] {
                        if control != .same && !schedule.misses.contains(7) { continue }
                        histories += 1
                        let f = FakeProcesses()
                        let source = BlindCounters(f)
                        var sampler = Sampler(source: source, uid: 501, monitor: 99)
                        var server = fakeRow(3, 2, tty: false, start: 3, name: "codex")
                        server.group = 3
                        f.desktopThreads[server.id] = 1
                        for t in 0...20 {
                            let detached = late ? t >= 2 : t >= 5
                            let terminal = t >= 10
                            // The lifetime counter fails on the middle miss.
                            source.blind = schedule.name == "blind" && t == 6 ? [8] : []
                            // A sibling's counter fails on the same poll, so the
                            // server keeps its earlier record of the worker.
                            if schedule.name.hasPrefix("churn") && t == 7 { source.blind = [7] }
                            // From the first return a different process has the PID,
                            // or another session's terminal has adopted the worker.
                            let replaced = control == .reused && t >= 8
                            let moved = control == .adopted && t >= 8
                            let launcher = t < launcherEnds
                            f.processes = [fakeRow(2, 1, tty: false, start: 2), fakeRow(9, 1, start: 1, name: "claude")]
                            if t < 18 { f.processes.append(server) }
                            if !detached {
                                var helper = fakeRow(4, 3, tty: false, start: 4)
                                helper.group = 3
                                f.processes.append(helper)
                            }
                            if schedule.name.hasPrefix("churn") && t < 18 {
                                var sibling = fakeRow(7, 3, tty: false, start: 6)
                                sibling.group = 3
                                f.processes.append(sibling)
                            }
                            if launcher {
                                var row = fakeRow(6, detached ? 1 : 4, tty: false, start: 5)
                                row.group = 3
                                f.processes.append(row)
                            }
                            if (3..<18).contains(t) {
                                var child = fakeRow(8, moved ? 9 : launcher ? 6 : 1, tty: terminal,
                                                    start: replaced ? 107 : 102, name: terminal ? cli : "worker")
                                child.group = terminal ? 8 : 3
                                f.processes.append(child)
                            }
                            f.paths = [3: release, 9: "/usr/local/bin/claude"]
                            if terminal { f.paths[8] = "/usr/local/bin/" + cli }
                            let missing = schedule.misses.contains(t)
                            f.omitted = missing ? 8 : nil
                            f.recheck = { row in missing && row.id.pid == 8 ? nil : row }
                            let now = UInt64(100 + t) * second
                            f.counters = [:]
                            for row in f.processes {
                                // Kernel exit fields, as on a Mac. Zero means alive.
                                // The server stays busy, so the quarter-second
                                // checks also run after a missed worker.
                                let pid = Int(row.id.pid)
                                let share: UInt64 = pid == 8 ? 20 : pid == 3 ? 25 : 0
                                f.counters[pid] = Usage(user: share > 0 ? UInt64(t) * second / share : 0, system: 0, childUser: 0,
                                                        childSystem: 0, footprint: UInt64(t + pid) << 20,
                                                        startTicks: row.id.start * second, childElapsed: 0,
                                                        exitTicks: 0, readTicks: now)
                            }
                            let snap = sampler.poll(clock: { now })
                            if quarter {
                                f.omitted = nil
                                f.recheck = nil
                                for _ in 0..<3 where sampler.needsWorkerSamples { sampler.observeWorkers() }
                            }
                            let note = "L192 \(cli) \(late ? "late" : "early") launcher \(launcherEnds) \(schedule.name) \(control)\(quarter ? " quarter" : "") \(t)"
                            let lines = snap.sessions.flatMap(\.processes).filter { $0.pid == 8 }
                            let owners = snap.sessions.filter { $0.processes.contains { $0.pid == 8 } }
                            check(lines.count <= 1 && !(snap.leftBehind.processes.contains { $0.pid == 8 } && !owners.isEmpty),
                                  note + " counted once")
                            if missing { check(lines.isEmpty, note + " no usage for a missing identity") }
                            if let line = lines.first {
                                check(line.ramBytes == UInt64(t + 8) << 20 && line.start == (replaced ? 107 : 102),
                                      note + " fresh reading of the current lifetime")
                            }
                            if t >= 18 { check(snap.leftBehind.count == 0 && lines.isEmpty, note + " exit") }
                            guard (12..<18).contains(t) else { continue }
                            // A different process born under the detached
                            // launcher is new. An adopted one follows its parent,
                            // unless a quarter-second check measured it under the
                            // old launcher first. A measured worker keeps its session.
                            let measuredFirst = quarter && schedule.name == "churn"
                            let expected: Int32 = control == .adopted ? (measuredFirst ? 3 : 9)
                                : control == .reused || late ? 8 : 3
                            check(owners.map(\.id.pid) == [expected], note + " verified owner")
                            check(snap.sessions.count == (expected == 8 ? 3 : 2), note + " right number of pets")
                        }
                      }
                    }
                }
            }
        }
    }
    print("PASS L192 \(histories) recoveries under a surviving or exited launcher, both birth orders, with quarter-second checks")
    print("PASS L192 earlier nesting kept after one or two missed readings, reuse and adoption start fresh")
}

// A surviving launcher waits for the same worker that starts a terminal.
// Earlier workers remain nested. Those born after detachment are independent.
func testSurvivingLauncherCPU() {
    for cli in ["claude", "codex"] {
        for early in [false, true] {
            for burst in [11, 12] {
                for quiet in [false, true] {
                    let f = FakeProcesses()
                    var sampler = Sampler(source: f, uid: 501, monitor: 99)
                    var server = fakeRow(3, 2, tty: false, start: 3, name: "codex")
                    server.group = 3
                    f.desktopThreads[server.id] = 1
                    let wait = quiet ? 40 : 18
                    for t in 0...(wait + 1) {
                        let now = UInt64(100 + t) * second
                        let detached = t >= (early ? 5 : 2)
                        let terminal = t >= 10
                        let missed = t == 9 || (early && t == 7)
                        var launcher = fakeRow(6, detached ? 1 : 4, tty: false, start: 6)
                        launcher.group = 3
                        f.processes = [fakeRow(2, 1, tty: false, start: 2), server, launcher]
                        if !detached { f.processes.append(fakeRow(4, 3, tty: false, start: 4)) }
                        if (3..<wait).contains(t) {
                            var client = fakeRow(8, 6, tty: terminal, start: 103, name: terminal ? cli : "worker")
                            client.group = terminal ? 8 : 3
                            f.processes.append(client)
                        }
                        f.paths = [3: release, 8: terminal ? "/usr/local/bin/" + cli : "/opt/worker"]
                        f.omitted = missed ? 8 : nil
                        f.recheck = { row in missed && row.id.pid == 8 ? nil : row }
                        f.counters = [:]
                        let work: UInt64 = t >= burst ? 480 : t >= 5 ? 200 : 0
                        // The wait contains 75 ms of final work and a 55 ms
                        // sibling. A separate job contributes 41 ms next.
                        let receipt: UInt64 = t < wait ? 0 : t == wait ? 610 : 651
                        for row in f.processes {
                            let pid = Int(row.id.pid)
                            let own: UInt64 = pid == 8 ? work : pid == 3 ? UInt64(3 * t) : 0
                            f.counters[pid] = Usage(user: own * second / 1000, system: 0,
                                childUser: (pid == 6 ? receipt : 0) * second / 1000, childSystem: 0,
                                footprint: 1024, startTicks: row.id.start * second,
                                childElapsed: pid == 6 && t >= wait ? 40 * second : 0, exitTicks: 0, readTicks: now)
                        }
                        let snap = sampler.poll(clock: { now })
                        let note = "\(cli) early \(early) burst \(burst) wait \(wait) poll \(t)"
                        let owners = snap.sessions.filter { $0.processes.contains { $0.pid == 8 } }
                        if missed || t >= wait { check(owners.isEmpty, note + " no missing or stale worker") }
                        if (10..<wait).contains(t) {
                            check(owners.map(\.id.pid) == [early ? 3 : 8] && snap.sessions.count == (early ? 1 : 2),
                                  note + " classified at first return")
                        }
                        if t >= 11 {
                            let expected = t == burst ? 28.3 : t == wait ? 13.3 : t > wait ? 4.4 : 0.3
                            check(abs((snap.total.cpuPercent ?? -1) - expected) < 0.001 && !snap.total.partialCPU,
                                  note + " measured burst, independent receipts and cleared warning")
                        }
                        if t == 35 {
                            check(snap.sessions.allSatisfy { $0.state == .quiet }, note + " no stale warning")
                        }
                    }
                }
            }
        }
    }
    print("PASS L197 nested terminal return keeps the first and second CPU intervals")
    print("PASS L196 single launcher payment, independent waits, cleanup and sleep")
}

func testChildReturnsFirst() {
    let ms = second / 1000
    for cli in ["claude", "codex"] {
        for burst in [0, 153, 397] {
            for lag in [0, 1, 3] {
                let f = FakeProcesses()
                var sampler = Sampler(source: f, uid: 501, monitor: 99)
                let root = fakeRow(3, 2, start: 3, name: cli)
                let parent = fakeRow(7, 3, tty: false, start: 7)
                let child = fakeRow(8, 7, tty: false, start: 8)
                f.paths = [3: "/opt/homebrew/bin/" + cli, 7: "/opt/worker", 8: "/opt/job"]
                var total = 0
                for t in 0...22 {
                    let now = UInt64(t + 100) * second
                    let collected = t >= 16 + lag
                    let lifetime = 271 + (t >= 16 ? burst : 0)
                    let extra = t >= 21 ? 41 : 0
                    f.processes = [fakeRow(2, 1, tty: false, start: 2), root, parent]
                    if t < 16 { f.processes.append(child) }
                    f.counters = [3: fakeUsage(0, start: 3 * second),
                                  7: fakeUsage(0, child: UInt64((collected ? lifetime : 0) + extra) * ms,
                                               start: 7 * second)]
                    if !collected { f.counters[8] = fakeUsage(UInt64(lifetime) * ms, start: 8 * second) }
                    for id in Array(f.counters.keys) {
                        f.counters[id]?.readTicks = now
                        f.counters[id]?.childElapsed = id == 7 && collected ? 107500 * ms : 0
                        f.counters[id]?.exitTicks = id == 8 && t >= 16 ? 115500 * ms : 0
                    }
                    let missing: Int32? = t == 10 ? 8 : (11...12).contains(t) ? 7 : nil
                    f.omitted = missing
                    f.recheck = { $0.id.pid == missing ? nil : $0 }
                    let snap = sampler.poll(clock: { now })
                    let amount = Int(((snap.total.cpuPercent ?? -1) * 10).rounded())
                    let note = "L193 \(cli) burst \(burst) lag \(lag) t\(t)"
                    if t == 15 { check(!snap.total.partialCPU && amount == 0, note + " live reservation cleared") }
                    if (16...20).contains(t) { total += max(0, amount) }
                    if t == 21 { check(amount == 41 && !snap.total.partialCPU, note + " subsequent job") }
                }
                check(total == burst, "L193 final work once including delayed collection")
            }
        }
    }
    print("PASS L193 child returns before collector, visible exit, delayed wait and subsequent job")
}

func testPromotedSiblingsAfterHostExit() {
    let ms = second / 1000
    for reversed in [false, true] {
        for fresh in [0, 397] {
            let f = FakeProcesses()
            var sampler = Sampler(source: f, uid: 501, monitor: 99)
            var host = fakeRow(3, 2, tty: false, start: 3, name: "codex")
            host.group = 3
            f.desktopThreads[host.id] = 1
            for t in 0...18 {
                let now = UInt64(100 + t) * second
                f.processes = [fakeRow(2, 1, tty: false, start: 2)]
                f.counters = [2: fakeUsage(0, start: 2 * second)]
                f.paths = [3: release]
                if t < 11 { f.processes.append(host) }
                func add(_ pid: Int32, _ parent: Int32, _ work: Int, paid: Int = 0,
                         elapsed: Int = 0, exited: Bool = false) {
                    let cli = pid == 5 && t >= 10
                    var row = fakeRow(pid, parent, tty: cli, start: UInt64(pid), name: cli ? "claude" : "worker")
                    row.group = cli ? pid : 3
                    if pid != 3 && !exited { f.processes.append(row) }
                    if pid != 3 { f.paths[pid] = cli ? "/opt/homebrew/bin/claude" : "/opt/worker" }
                    f.counters[Int(pid)] = Usage(user: UInt64(work) * ms, system: 0,
                        childUser: UInt64(paid) * ms, childSystem: 0, footprint: 1024, startTicks: UInt64(pid) * second,
                        childElapsed: UInt64(elapsed) * ms, exitTicks: exited ? 113500 * ms : 0, readTicks: now)
                }
                if t < 11 { add(3, 2, 83) }
                add(5, 1, 92)
                add(6, 5, 103)
                add(7, 6, 71)
                add(8, 7, 271, paid: t >= 15 ? 202 + fresh + (t >= 17 ? 41 : 0) : 0,
                    elapsed: t >= 15 ? 208000 : 0)
                if t < 15 {
                    add(9, 8, 113 + (t == 14 ? fresh : 0), exited: t == 14)
                    add(10, 8, 89, exited: t == 14)
                }
                if reversed { f.processes.reverse() }
                let missing: Int32? = t == 10 ? 7 : (11...12).contains(t) ? 6 : t == 13 ? 8 : nil
                f.omitted = missing
                f.recheck = { $0.id.pid == missing ? nil : $0 }
                let snap = sampler.poll(clock: { now })
                if t == 14 {
                    let unplaced = Int((snap.total.unplacedCPUSeconds * 1000).rounded())
                    check(unplaced == fresh, "L193 host exit, recovered \(unplaced) of \(fresh) ms")
                }
                if t == 15 || t == 17 {
                    let expected = t == 15 ? 0 : 41
                    let amount = Int(((snap.total.cpuPercent ?? -1) * 10).rounded())
                    check(amount == expected && !snap.total.partialCPU,
                          "L193 host exit, sibling wait \(t), fresh \(fresh), measured \(amount)")
                }
            }
        }
    }
    print("PASS L193 promoted siblings, departing host and next payment")
}

// L194 and L195. Lose two different links on successive scans. The leaf
// exits just as the tree reconnects, then its parent collects it a poll later.
func testInterruptedLeafPayments() {
    let ms = second / 1000
    for handoff in [false, true] {
        for cli in ["claude", "codex"] {
            for burst in [0, 397] {
                for reversed in [false, true] {
                    let f = FakeProcesses()
                    var sampler = Sampler(source: f, uid: 501, monitor: 99)
                    let leaf: Int32 = handoff ? 9 : 8
                    let note = "\(handoff ? "L194" : "L195") \(cli) final \(burst) reversed \(reversed)"
                    var credited = 0
                    for t in 0...35 {
                        let now = UInt64(100 + t) * second
                        var host = fakeRow(3, 2, tty: !handoff, start: 3, name: handoff ? "codex" : cli)
                        host.group = 3
                        f.processes = [fakeRow(2, 1, tty: false, start: 2), host]
                        let binary = "/opt/homebrew/bin/" + cli
                        f.paths = [3: handoff ? release : binary]
                        if handoff {
                            f.desktopThreads[host.id] = 1
                            var terminal = fakeRow(5, 1, tty: t >= 10, start: 5, name: t >= 10 ? cli : "worker")
                            terminal.group = t >= 10 ? 5 : 3
                            f.processes.append(terminal)
                            f.paths[5] = t >= 10 ? binary : "/opt/worker"
                        }
                        f.counters = [3: fakeUsage(t >= 11 ? ms : 0, start: 3 * second)]
                        if handoff { f.counters[5] = fakeUsage(0, start: 5 * second) }
                        for pid in 6...leaf {
                            let parent = pid == 6 && !handoff ? 3 : pid - 1
                            var row = fakeRow(pid, parent, tty: false, start: UInt64(pid))
                            row.group = 3
                            if pid != leaf || t < 12 { f.processes.append(row) }
                            f.paths[pid] = "/opt/worker"
                            if pid == leaf && t >= 13 { continue }
                            let work = pid == leaf ? 271 + (t >= 12 ? burst : 0) : 0
                            let waited = pid == leaf - 1 && t >= 13
                            let paid = waited ? 271 + burst + (t >= 15 ? 41 : 0) : 0
                            var usage = fakeUsage(UInt64(work) * ms, child: UInt64(paid) * ms, start: UInt64(pid) * second)
                            usage.childElapsed = waited ? UInt64(111500 - leaf * 1000) * ms : 0
                            usage.exitTicks = pid == leaf && t == 12 ? 111500 * ms : 0
                            f.counters[Int(pid)] = usage
                        }
                        for id in Array(f.counters.keys) { f.counters[id]?.readTicks = now }
                        if reversed { f.processes.reverse() }
                        let missing: Set<Int32>
                        switch t {
                        case 10: missing = handoff ? [6] : [7]
                        case 11: missing = handoff ? [6, 8] : [6]
                        default: missing = []
                        }
                        f.omittedBranch = missing
                        f.recheck = { missing.contains($0.id.pid) ? nil : $0 }
                        let snap = sampler.poll(clock: { now })
                        let amount = Int(((snap.total.cpuPercent ?? -1) * 10).rounded())
                        if (12...14).contains(t) {
                            credited += max(0, amount) + Int((snap.total.unplacedCPUSeconds * 1000).rounded())
                        }
                        if t == 15 { check(amount == 41 && !snap.total.partialCPU, note + " separate wait") }
                        if t == 35 {
                            check(snap.sessions.count == (handoff ? 2 : 1) && !snap.total.partialCPU &&
                                  snap.sessions.allSatisfy { $0.state == .quiet }, note + " all asleep")
                        }
                    }
                    check(credited == burst, note + " recorded \(credited) ms across exit and wait")
                }
            }
        }
    }
    print("PASS L194 returning terminal inherits the entire measured chain")
    print("PASS L195 intermediate parent reappears before its launcher")
}

// The collector returns ahead of its launcher twice. It has already
// collected both children during the first gap. On the last poll its
// launcher receives their CPU plus the collector's own final burst.
func testRepeatedCollectorReturn() {
    let ms = second / 1000
    for host in [false, true] {
        for extraMiss in [false, true] {
            let f = FakeProcesses()
            var sampler = Sampler(source: f, uid: 501, monitor: 99)
            for t in 0...20 {
                let now = UInt64(100 + t) * second
                f.processes = [fakeRow(2, 1, tty: false, start: 2)]
                f.counters = [2: fakeUsage(0, start: 2 * second)]
                func add(_ pid: Int32, _ parent: Int32, _ work: Int, paid: Int = 0, elapsed: Int = 0) {
                    var row = fakeRow(pid, parent, tty: !host && pid == 3, start: UInt64(pid),
                                      name: pid == 3 ? (host ? "codex" : "claude") : "worker")
                    row.group = 3
                    if host && pid == 3 { f.desktopThreads[row.id] = 1 }
                    f.paths[pid] = pid == 3 ? (host ? release : "/opt/homebrew/bin/claude") : "/opt/worker"
                    f.processes.append(row)
                    f.counters[Int(pid)] = Usage(user: UInt64(work) * ms, system: 0, childUser: UInt64(paid) * ms,
                        childSystem: 0, footprint: 1024, startTicks: UInt64(pid) * second,
                        childElapsed: UInt64(elapsed) * ms, exitTicks: 0, readTicks: now)
                }
                add(3, 2, t * 11)
                add(5, host ? 1 : 3, t * 47)
                add(6, 5, t * 31)
                add(7, 6, t * 23, paid: t >= 19 ? 1106 : 0, elapsed: t >= 19 ? 314500 : 0)
                if t < 19 { add(8, 7, 271, paid: t >= 12 ? 438 : 0, elapsed: t >= 12 ? 204000 : 0) }
                if t < 12 {
                    add(9, 8, 113)
                    add(10, 8, 89)
                }
                let missing: Set<Int32>
                switch t {
                case 10, 13: missing = [8]
                case 14 where extraMiss: missing = [7, 8]
                case 11, 12, 14, 15: missing = [7]
                default: missing = []
                }
                f.omittedBranch = missing
                f.recheck = { missing.contains($0.id.pid) ? nil : $0 }
                let snap = sampler.poll(clock: { now })
                if t >= 17 {
                    let amount = Int(((snap.total.cpuPercent ?? -1) * 10).rounded())
                    check(amount == (t == 19 ? 112 + 397 : 112) && !snap.total.partialCPU,
                          "L193 returning collector host \(host) extra miss \(extraMiss) t\(t) got \(amount)")
                }
            }
        }
    }
    print("PASS L193 repeated collector return with previously collected children")
}

// Two collectors recover at once. One lacks an earlier baseline, but its
// child's exit is still visible and cannot yet be in the parent's receipt.
func testConcurrentExitPayments() {
    let ms = second / 1000
    for extra in [0, 157] {
        let f = FakeProcesses()
        var sampler = Sampler(source: f, uid: 501, monitor: 99)
        for t in 0...15 {
            let now = UInt64(t + 100) * second
            f.processes = [fakeRow(2, 1, tty: false, start: 2)]
            f.counters = [2: fakeUsage(0, start: 2 * second)]
            func add(_ pid: Int32, _ parent: Int32, _ work: Int, waited: Int = 0, elapsed: Int = 0) {
                let terminal = pid == 5 && t >= 10
                var row = fakeRow(pid, parent, tty: terminal, start: UInt64(pid),
                                  name: pid == 3 ? "codex" : terminal ? "claude" : "worker")
                row.group = terminal ? 5 : 3
                if pid == 3 { f.desktopThreads[row.id] = 1 }
                f.paths[pid] = pid == 3 ? release : terminal ? "/opt/homebrew/bin/claude" : "/opt/worker"
                let exited = pid >= 8 && t == 12
                if !exited { f.processes.append(row) }
                f.counters[Int(pid)] = Usage(user: UInt64(work) * ms, system: 0,
                    childUser: UInt64(waited) * ms, childSystem: 0, footprint: 1024, startTicks: UInt64(pid) * second,
                    childElapsed: UInt64(elapsed) * ms, exitTicks: exited ? 111500 * ms : 0, readTicks: now)
            }
            add(3, 2, t * 11)
            add(5, 1, t * 47)
            add(6, 5, t * 31, waited: t >= 13 ? 113 + extra : 0, elapsed: t >= 13 ? 102500 : 0)
            add(7, 6, t * 23, waited: t >= 13 ? 668 : 0, elapsed: t >= 13 ? 103500 : 0)
            if t <= 12 {
                add(8, 7, t == 12 ? 668 : 271)
                add(9, 6, t == 12 ? 113 + extra : 113)
            }
            let missing: Set<Int32> = t == 10 ? [6, 7, 8] : t == 11 ? [7] : []
            f.omittedBranch = missing
            f.recheck = { missing.contains($0.id.pid) ? nil : $0 }
            let snap = sampler.poll(clock: { now })
            if t == 12 {
                let recovered = Int((snap.total.unplacedCPUSeconds * 1000).rounded())
                check(recovered == extra, "L194 simultaneous exits preserve \(extra) ms, got \(recovered)")
            }
            if t >= 13 {
                let amount = Int(((snap.total.cpuPercent ?? -1) * 10).rounded())
                check(amount == (t == 13 ? 112 + 397 : 112), "L194 no second payment at \(t), got \(amount)")
            }
        }
    }
    print("PASS L194 simultaneous exits under two recovering parents")
}

// L06. The previous session can explain an incomplete subtotal for a
// short gap, without keeping a slot or lending any CPU to its peer.
func testMissingTerminalWarnings() {
    enum End: CaseIterable { case expires, exit, reused, replaced, listOnly, returns }
    for cli in ["claude", "codex"] {
        for end in End.allCases {
            for pathFirst in [false, true] {
                let f = FakeProcesses()
                let source = BlindCounters(f)
                var sampler = Sampler(source: source, uid: 501, monitor: 99)
                for t in 0...10 {
                    let gap = t >= 5
                    let secondMiss = t >= 6
                    let listed = !gap || (t == 5 && pathFirst) ||
                        (secondMiss && (end == .returns || (end == .expires && !pathFirst)))
                    let missingPath = gap && listed && !(secondMiss && end == .returns)
                    let host = fakeRow(3, 1, start: 3, name: "claude")
                    let start: UInt64 = secondMiss && end == .reused ? 104 : 8
                    let peer = fakeRow(8, 1, start: start, name: cli)
                    f.processes = [host]
                    f.counters = [3: fakeUsage(UInt64(t * 3) * (second / 1000), ram: 3 << 20, start: 3 * second)]
                    if !(secondMiss && end == .exit) {
                        f.processes.append(peer)
                        f.counters[8] = fakeUsage(UInt64(t * 10) * (second / 1000), ram: 8 << 20, start: start * second)
                    }
                    f.paths = [3: "/opt/homebrew/bin/claude", 8: "/opt/homebrew/bin/" + cli]
                    if missingPath { f.paths[8] = nil }
                    if secondMiss && end == .replaced { f.paths[8] = "/bin/sleep" }
                    let direct = listed || (secondMiss && (end == .listOnly || end == .replaced))
                    f.omitted = listed ? nil : 8
                    f.recheck = { !direct && $0.id.pid == 8 ? nil : $0 }
                    source.blind = t == 5 && !pathFirst ? [8] : []
                    let snap = sampler.poll(clock: { UInt64(100 + t) * second })
                    let note = "L06 \(cli) path first \(pathFirst) \(end) t\(t)"
                    if t == 4 || (secondMiss && end == .returns) {
                        check(snap.sessions.count == 2 && !snap.total.partialRAM, note + " intact peer")
                        if t != 6 { check(!snap.total.partialCPU, note + " clean interval") }
                    } else if gap {
                        let warn = t == 5 || (t < 8 && (end == .expires || end == .listOnly))
                        check(snap.sessions.map(\.id) == [host.id] && snap.total.ramBytes == 3 << 20 &&
                              abs((snap.total.cpuPercent ?? -1) - 0.3) < 0.001, note + " host only")
                        for metric in Metric.allCases {
                            let summary = PetSummary(snap.sessions[0], in: snap, metric: metric, single: true)
                            let own = metric == .cpu ? "0.3%" : "3 MiB"
                            check(summary.reading == own && snap.total.partial(metric) == warn &&
                                  summary.compactAmount == own + (warn ? "*" : ""), note + " aggregate only")
                        }
                    }
                }
            }
        }
    }
    print("PASS L06 bounded missing-terminal warnings, mixed gaps, peer return, replacement and exit")
}

// L205. A readable path on the discarded pass can confirm the original
// terminal, contradict it, or be superseded by a complete second pass.
func testTerminalRetryWarnings() {
    enum Scenario: CaseIterable {
        case lostAtVerification, peerRetry, returnsOnRetry, replacedAtDiscovery, replacedAtVerification
    }
    for cli in ["claude", "codex"] {
        for scenario in Scenario.allCases {
            let f = FakeProcesses()
            let host = fakeRow(3, 1, start: 3, name: "claude")
            let peer = fakeRow(8, 1, start: 8, name: cli)
            f.processes = [host, peer]
            f.paths = [3: "/opt/homebrew/bin/claude", 8: "/opt/homebrew/bin/" + cli]
            var sampler = Sampler(source: f, uid: 501, monitor: 99)
            for t in 0...8 {
                f.counters = [3: fakeUsage(UInt64(t * 3) * (second / 1000), ram: 3 << 20, start: 3 * second),
                              8: fakeUsage(UInt64(t * 280) * (second / 1000), ram: 8 << 20, start: 8 * second)]
                let first = f.scans + 1
                let retryHost = scenario == .peerRetry || scenario == .returnsOnRetry || scenario == .replacedAtDiscovery
                f.recheck = { [unowned f] row in
                    t == 5 && retryHost && f.scans == first && row.id == host.id ? nil : row
                }
                var calls = 0
                f.readPath = { [unowned f] pid, path in
                    guard pid == peer.id.pid, t >= 5 else { return path }
                    if scenario == .returnsOnRetry { return f.scans == first && t == 5 ? nil : path }
                    guard t == 5, f.scans == first else { return nil }
                    calls += 1
                    switch scenario {
                    case .lostAtVerification: return calls == 1 ? path : nil
                    case .replacedAtVerification: return calls == 1 ? path : "/bin/sleep"
                    case .replacedAtDiscovery: return "/bin/sleep"
                    default: return path
                    }
                }
                let snap = sampler.poll(clock: { UInt64(100 + t) * second })
                let note = "L205 \(cli) \(scenario) t\(t)"
                if t == 5 { check(f.scans == first + 1, note + " exercised retry") }
                guard t >= 4 else { continue }
                if t == 4 || scenario == .returnsOnRetry {
                    check(snap.sessions.count == 2 && snap.total.ramBytes == 11 << 20 &&
                          !snap.total.partialCPU && !snap.total.partialRAM, note + " complete total")
                } else {
                    let warn = t < 8 && (scenario == .lostAtVerification || scenario == .peerRetry)
                    check(snap.sessions.map(\.id) == [host.id], note + " no retained pet")
                    for metric in Metric.allCases {
                        let summary = PetSummary(snap.sessions[0], in: snap, metric: metric, single: true)
                        let own = metric == .cpu ? "0.3%" : "3 MiB"
                        check(summary.reading == own && snap.total.partial(metric) == warn &&
                              summary.compactAmount == own + (warn ? "*" : ""), note + " aggregate only")
                    }
                }
            }
        }
    }
    print("PASS L205 terminal retry warnings, peer retries, same-poll returns and replacements")
}

// A worker born after detachment can open a terminal. Missing the row and
// counters together must not turn an earlier nested worker into one, or
// turn an independent terminal's later CPU into work for the host.
func testTerminalBurstRecipients() {
    enum Fault: CaseIterable { case secondGap, returnCounter, path, burstGap, exit, child }
    let ms = second / 1000
    for cli in ["claude", "codex"] {
        for early in [false, true] {
            for fault in Fault.allCases {
                if early && fault != .secondGap { continue }
                let f = FakeProcesses()
                let source = BlindCounters(f)
                var sampler = Sampler(source: source, uid: 501, monitor: 99)
                var host = fakeRow(3, 2, tty: false, start: 3, name: "codex")
                host.group = 3
                f.desktopThreads[host.id] = 1
                for t in 0...20 {
                    let now = UInt64(100 + t) * second
                    let detached = t >= (early ? 5 : 2)
                    let terminal = t >= 10
                    let waited = t >= (fault == .exit ? 12 : 18)
                    let missed = t == 9 || (t == 12 && (fault == .secondGap || fault == .burstGap))
                    let burst = fault == .burstGap ? 12 : 14
                    var launcher = fakeRow(6, detached ? 1 : 4, tty: false, start: 6)
                    launcher.group = 3
                    f.processes = [fakeRow(2, 1, tty: false, start: 2), host, launcher]
                    if !detached { f.processes.append(fakeRow(4, 3, tty: false, start: 4)) }
                    if t >= 3 && !waited {
                        var worker = fakeRow(8, 6, tty: terminal, start: 103, name: terminal ? cli : "worker")
                        worker.group = terminal ? 8 : 3
                        f.processes.append(worker)
                        if fault == .child && t >= 4 {
                            var child = fakeRow(11, 8, tty: false, start: 104)
                            child.group = 3
                            f.processes.append(child)
                        }
                    }
                    f.paths = [3: release, 8: terminal ? "/usr/local/bin/" + cli : "/opt/worker"]
                    if fault == .path && t == 12 { f.paths[8] = nil }
                    f.omitted = missed ? 8 : nil
                    f.recheck = { missed && $0.id.pid == 8 ? nil : $0 }
                    source.blind = (t == 9 && fault != .burstGap && fault != .child) || (fault == .returnCounter && t == 10) ? [8] : []
                    f.counters = [:]
                    for row in f.processes {
                        let pid = Int(row.id.pid)
                        let work = pid == 8 ? (t >= burst ? 480 : 200) : pid == 3 ? 3 * t : 0
                        let receipt = pid == 6 && waited ? (fault == .exit ? 200 : 480) : 0
                        f.counters[pid] = Usage(user: UInt64(work) * ms, system: 0, childUser: UInt64(receipt) * ms,
                            childSystem: 0, footprint: 1024, startTicks: row.id.start * second,
                            childElapsed: receipt > 0 ? 20 * second : 0, exitTicks: 0, readTicks: now)
                    }
                    let snap = sampler.poll(clock: { now })
                    if fault == .child {
                        for _ in 0..<3 where sampler.needsWorkerSamples { sampler.observeWorkers() }
                        if (13...17).contains(t) {
                            check(snap.sessions.first(where: { $0.id.pid == 8 })?.processes.contains(where: { $0.pid == 11 }) == true,
                                  "\(cli) poll \(t) independent terminal keeps its own child")
                        }
                    }
                    let note = "\(cli) early \(early) \(fault) poll \(t)"
                    let root = snap.sessions.first { $0.id == host.id }
                    let owners = snap.sessions.filter { $0.processes.contains { $0.pid == 8 } }
                    if missed || waited {
                        check(owners.isEmpty, note + " missing or exited worker not charged")
                    } else if t >= 10 && !source.blind.contains(8) && !(fault == .path && t == 12) {
                        check(owners.map(\.id.pid) == [early ? 3 : 8], note + " verified recipient")
                    }
                    if t == 12 && !early && (missed || fault == .exit) {
                        check(snap.total.partialCPU == missed && root?.readings.partialCPU == false &&
                              abs((snap.total.cpuPercent ?? -1) - 0.3) < 0.001, note + " only missing total flagged")
                    }
                    if t == 12 && fault == .path {
                        check(abs((root?.readings.cpuPercent ?? -1) - 0.3) < 0.001 && snap.total.partialCPU,
                              note + " measured host during path miss")
                    }
                    if t == 14 && fault != .burstGap && !waited {
                        check(abs((snap.total.cpuPercent ?? -1) - 28.3) < 0.001 && !snap.total.partialCPU &&
                              abs((root?.readings.cpuPercent ?? -1) - (early ? 28.3 : 0.3)) < 0.001,
                              note + " full burst once on correct pet")
                    }
                    if t == 16 || t >= 19 {
                        check(!snap.total.partialCPU && abs((snap.total.cpuPercent ?? -1) - 0.3) < 0.001,
                              note + " no stale warning or replay")
                    }
                }
            }
        }
    }
    print("PASS L186 verified burst recipient through missing identity and counters")
    print("PASS L200 missing terminal affects the total only until return or exit")
}

// L198. A missing collector stays alive through two sibling waits. Its
// previously paid child is then collected one or two polls after exit.
func testSiblingWaitWhileParentMissing() {
    let ms = second / 1000
    for cli in ["claude", "codex"] {
        for fresh in [0, 95] {
            for lag in [1, 2] {
                for split in [0, 1] {
                    let f = FakeProcesses()
                    var sampler = Sampler(source: f, uid: 501, monitor: 99)
                    let wait = 11 + lag
                    let note = "L198 \(cli) fresh \(fresh) lag \(lag) split \(split)"
                    var total = 0
                    for t in 0...18 {
                        let now = UInt64(100 + t) * second
                        f.processes = [fakeRow(2, 1, tty: false, start: 2)]
                        f.counters = [2: fakeUsage(0, start: 2 * second)]
                        func add(_ pid: Int32, _ parent: Int32, _ work: Int = 0,
                                 paid: Int = 0, elapsed: Int = 0, exit: Int = 0) {
                            var row = fakeRow(pid, parent, tty: pid == 3, start: UInt64(pid),
                                              name: pid == 3 ? cli : "worker")
                            row.group = 3
                            f.paths[pid] = pid == 3 ? "/opt/homebrew/bin/" + cli : "/opt/worker"
                            if exit == 0 { f.processes.append(row) }
                            f.counters[Int(pid)] = Usage(user: UInt64(work) * ms, system: 0, childUser: UInt64(paid) * ms,
                                childSystem: 0, footprint: 1024, startTicks: UInt64(pid) * second,
                                childElapsed: UInt64(elapsed) * ms, exitTicks: UInt64(exit) * ms, readTicks: now)
                        }
                        add(3, 2, paid: t >= 17 ? 41 : 0)
                        add(5, 3, paid: t >= 16 ? 451 + fresh : 0, elapsed: t >= 16 ? 513500 + split * 1000 : 0)
                        if t < 16 {
                            let siblings = t < 9 ? 0 : t < 9 + split ? 47 : 94
                            let elapsed = t < 9 ? 0 : t < 9 + split ? 98500 : 196000 + split * 1000
                            add(6, 5, paid: siblings + (t >= 14 ? 357 + fresh : 0),
                                elapsed: elapsed + (t >= 14 ? 209000 : 0), exit: t == 15 ? 114500 : 0)
                        }
                        if t < 14 { add(7, 6, paid: t >= wait ? 357 + fresh : 0, elapsed: t >= wait ? 102500 : 0) }
                        if t < wait { add(8, 7, 357 * min(6, t) / 6 + (t >= 11 ? fresh : 0), exit: t >= 11 ? 110500 : 0) }
                        if t < 9 { add(10, 6, 47 * min(6, t) / 6) }
                        if t < 9 + split { add(11, 6, 47 * min(6, t) / 6) }
                        if split > 0 { f.processes.reverse() }
                        let missing: Int32? = t == 8 ? 8 : (9...10).contains(t) ? 7 : nil
                        f.omitted = missing
                        f.recheck = { $0.id.pid == missing ? nil : $0 }
                        let snap = sampler.poll(clock: { now })
                        let amount = Int(((snap.total.cpuPercent ?? -1) * 10).rounded())
                        total += max(0, amount) + Int((snap.total.unplacedCPUSeconds * 1000).rounded())
                        if t == 7 { check(total == 451, note + " initial payment") }
                        if t == wait {
                            // Longer waits can put the new work in recovered CPU before collection.
                            check((0...fresh).contains(amount) && !snap.total.partialCPU, note + " child wait \(amount)")
                            check(total == 451 + fresh, note + " through wait \(total)")
                        }
                        if t == 17 { check(amount == 41 && !snap.total.partialCPU, note + " unrelated job") }
                    }
                    check(total == 451 + fresh + 41, note + " entire history \(total)")
                }
            }
        }
    }
    print("PASS L198 sibling waits keep a live worker's prior payment")
}

// L199. The leaf is still measured by the host while the branch becomes
// a terminal. Its old payments must not reset the terminal's live clock.
func testTerminalWaitAfterPromotion() {
    let ms = second / 1000
    // 20 ms before the gap, 15 ms already paid during it, 5 ms seen
    // only between polls, plus 9 ms first seen in the parent's wait.
    let parent = fakeRow(8, 7, start: 8).id
    let leaf = fakeRow(10, 8, start: 10).id
    var donor = Counters(time: 100 * second, usage: [leaf: fakeUsage(20 * ms, start: 10 * second)])!
    donor.interrupt()
    check(donor.recordPartial(15 * ms, for: leaf, parent: parent), "L199 donor payment")
    var terminal = Counters(time: 104 * second, usage: [parent: fakeUsage(0, start: 8 * second)])!
    let point = WorkerPoint(parent: parent, usage: fakeUsage(40 * ms, start: 10 * second))
    for invalid in [WorkerPoint(parent: nil, usage: point.usage),
                    WorkerPoint(parent: parent, usage: fakeUsage(40 * ms, start: 11 * second)),
                    WorkerPoint(parent: parent, usage: fakeUsage(30 * ms, start: 10 * second))] {
        check(!terminal.acceptExitedLeaf(leaf, under: parent, from: donor, point: invalid),
              "L199 broken link, reused PID or insufficient checkpoint")
    }
    check(terminal.acceptExitedLeaf(leaf, under: parent, from: donor, point: point), "L199 matching checkpoint")
    var now = Counters(time: 105 * second, usage: [parent: fakeUsage(93 * ms, child: 49 * ms, start: 8 * second)])!
    let rate = now.interval(since: terminal, cpus: 2, workers: [leaf: point], collected: [leaf])
    check(rate?.untimedTicks == 14 * ms && rate?.uncertain == 0 && abs((rate?.confirmed ?? -1) - 9.3) < 0.001,
          "L199 keep the 93 ms direct and recover only the 5 + 9 ms still owed")

    for cli in ["claude", "codex"] {
        for early in [0, 271] {
            for during in [0, 8, 9, 10, 11] {
                for job in [false, true] {
                    let f = FakeProcesses()
                    var sampler = Sampler(source: f, uid: 501, monitor: 99)
                    var billed = 0
                    for t in 0...20 {
                        let now = UInt64(100 + t) * second
                        let terminal = t >= 10
                        let previous = early * min(6, t) / 6
                        let leaf = previous + (during != 0 && t >= during ? 157 : 0)
                        let fresh = t >= 12 ? 393 : 0
                        let later = t >= 15 ? 41 : 0
                        let initial = 25 * min(6, t) / 6
                        f.processes = [fakeRow(2, 1, tty: false, start: 2)]
                        f.counters = [2: fakeUsage(0, start: 2 * second)]
                        func add(_ pid: Int32, _ parent: Int32, _ cpu: Int, paid: Int = 0, elapsed: Int = 0) {
                            let tty = pid == 5 && terminal
                            var row = fakeRow(pid, parent, tty: tty, start: UInt64(pid),
                                              name: pid == 3 ? "codex" : tty ? cli : "worker")
                            row.group = tty ? pid : 3
                            if pid == 3 { f.desktopThreads[row.id] = 1 }
                            f.paths[pid] = pid == 3 ? release : tty ? "/opt/homebrew/bin/" + cli : "/opt/worker"
                            let exited = pid == 10 && t == 11
                            if !exited { f.processes.append(row) }
                            f.counters[Int(pid)] = Usage(user: UInt64(cpu) * ms, system: 0,
                                childUser: UInt64(paid) * ms, childSystem: 0, footprint: 1024,
                                startTicks: UInt64(pid) * second, childElapsed: UInt64(elapsed) * ms,
                                exitTicks: exited ? 110500 * ms : 0, readTicks: now)
                        }
                        add(3, 2, initial + 7 * t)
                        add(5, 1, initial + (job ? 0 : fresh), paid: (job ? fresh : 0) + later,
                            elapsed: (job && t >= 12 ? 540 : 0) + (t >= 15 ? 98 : 0))
                        add(7, 5, initial)
                        add(8, 7, initial, paid: t >= 12 ? leaf : 0, elapsed: t >= 12 ? 100500 : 0)
                        if t <= 11 { add(10, 8, leaf) }
                        if job { f.processes.reverse() }
                        let missing: Int32? = t == 8 || t == 10 ? 8 : t == 9 ? 7 : nil
                        f.omitted = missing
                        f.recheck = { $0.id.pid == missing ? nil : $0 }
                        let snap = sampler.poll(clock: { now })
                        let note = "L199 \(cli) earlier \(early) during \(during) job \(job) t\(t)"
                        let total = Int(((snap.total.cpuPercent ?? -1) * 10).rounded())
                        if t > 0 { billed += max(0, total) + Int((snap.total.unplacedCPUSeconds * 1000).rounded()) }
                        if t >= 12 {
                            let client = snap.sessions.first { $0.id.pid == 5 }
                            let amount = Int(((client?.readings.cpuPercent ?? -1) * 10).rounded())
                            let expected = t == 12 ? 393 : t == 15 ? 41 : 0
                            let recovered = t == 12 && during == 11 ? 157 : 0
                            check(Int(((client?.readings.unplacedCPUSeconds ?? -1) * 1000).rounded()) == recovered &&
                                  snap.total.partialCPU == (recovered > 0), note + " recovered amount and warning")
                            check(amount == expected && total == 7 + expected,
                                  note + " terminal \(amount), total \(total), expected \(expected) on terminal")
                            if t == 12 {
                                let direct = client?.processes.first { $0.pid == 5 }?.cpuPercent
                                check(abs((direct ?? -1) - (job ? 0 : 39.3)) < 0.001, note + " direct CPU")
                            }
                        }
                    }
                    let expected = 4 * 25 + 20 * 7 + early + (during == 0 ? 0 : 157) + 393 + 41
                    check(billed == expected, "L199 observed and recovered \(billed) ms, expected \(expected)")
                }
            }
        }
    }
    print("PASS L199 terminal keeps direct CPU and fresh short waits without repaying the host's measured leaf")
}
