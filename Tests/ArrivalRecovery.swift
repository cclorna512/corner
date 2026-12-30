import Foundation

private func row(_ pid: Int32, _ start: UInt64, parent: Int32? = nil) -> ProcessRow {
    ProcessRow(id: ProcessID(pid: pid, start: start), parent: parent ?? (pid == 2 ? 1 : 2), uid: 501,
               terminal: pid == 2, zombie: false, name: "worker")
}

private func usage(_ ticks: UInt64, _ birth: UInt64, child: UInt64 = 0) -> Usage {
    Usage(user: ticks, system: 0, childUser: child, childSystem: 0, footprint: 1024, startTicks: birth)
}

func testArrivalRecovery() {
    let root = row(2, 10), peer = row(3, 20), new = row(4, 995)
    let members = [root, peer, new]
    let before = Counters(time: 1000, usage: [root.id: usage(0, 10), peer.id: usage(30, 20)],
                          members: [root, peer], listBegan: 990)!
    let tree = RootTree(root: root, agent: .claude, members: members)
    // One tick is one thousandth of this test's poll. At most 40 ticks
    // could precede the last endpoint on eight CPUs.
    for work: UInt64 in [0, 2, 500] {
        let sample = TreeSample(tree: tree, time: 2000, usage: [
            root.id: usage(0, 10), new.id: usage(work, 995)
        ], issues: [.unreadable])
        let partial = sample.measure(previous: before, cpus: 8, reset: false)
        let withheld = min(work, 40)
        check((partial.interval?.confirmed ?? 0) == Double(work - withheld) / 10 &&
              partial.unplacedSeconds == Double(withheld) * MachClock.secondsPerTick,
              "only the guaranteed new part of a verified birth has a current rate")
        if work == 500 {
            let shared = TreeSample(tree: RootTree(root: root, agent: .codexShared, members: members),
                                    time: sample.time, usage: sample.usage, issues: sample.issues)
            let server = shared.measure(previous: before, cpus: 8, reset: false)
            check(server.unplacedSeconds == 0 &&
                  server.lines.first(where: { $0.pid == new.id.pid })?.startupTicks == withheld,
                  "route withheld shared startup seconds with their worker")
            let collected = TreeSample(tree: RootTree(root: root, agent: .claude, members: [root, peer]),
                                       time: 3000, usage: [root.id: usage(0, 10, child: work),
                                                           peer.id: usage(280, 20)],
                                       issues: [], collected: [new.id])
            let point = WorkerPoint(parent: root.id, usage: usage(work, 995))
            let early = collected.measure(previous: partial.counters, cpus: 8, reset: false,
                                          workers: [new.id: point])
            check(early.interval?.confirmed == 0 && early.interval?.uncertain == 0 &&
                  early.unplacedSeconds == 250 * MachClock.secondsPerTick,
                  "a wait during recovery repays only the missing peer")
        }
        let healthy = TreeSample(tree: tree, time: 3000, usage: [
            root.id: usage(0, 10), peer.id: usage(280, 20), new.id: usage(work + 20, 995)
        ], issues: [])
        let recovered = healthy.measure(previous: partial.counters, cpus: 8, reset: false)
        check(recovered.interval?.confirmed == 2 && recovered.unplacedSeconds == 250 * MachClock.secondsPerTick,
              "a peer's missed work comes back once as seconds, including with an idle newcomer")
        let collector = RootTree(root: root, agent: .claude, members: [root])
        let receipt = 280 + work + 20
        let waited = TreeSample(tree: collector, time: 4000, usage: [root.id: usage(0, 10, child: receipt)],
                                issues: [], collected: [peer.id, new.id])
            .measure(previous: recovered.counters, cpus: 8, reset: false)
        check(waited.interval?.confirmed == 0 && waited.interval?.uncertain == 0 && waited.unplacedSeconds == 0,
              "later collection cannot repeat the partial or recovered payment")
        let next = TreeSample(tree: collector, time: 5000, usage: [root.id: usage(0, 10, child: receipt + 41)],
                              issues: []).measure(previous: waited.counters, cpus: 8, reset: false)
        check(next.interval?.uncertain == 4.1, "a later independent job remains payable")
    }
    let reused = row(4, 12)
    let conflicting = Counters(time: 1000, usage: [root.id: usage(0, 10), reused.id: usage(0, 12)],
                               members: [root, reused], listBegan: 990)!
    for (baseline, birth) in [(before, UInt64(989)), (conflicting, 995)] {
        let invalid = TreeSample(tree: tree, time: 2000, usage: [root.id: usage(0, 10), new.id: usage(500, birth)],
                                 issues: [.unreadable]).measure(previous: baseline, cpus: 8, reset: false)
        check(invalid.interval == nil && invalid.unplacedSeconds == 0,
              "unverified older workers and reused PIDs cannot claim startup time")
    }
    let nested = row(4, 995, parent: peer.id.pid)
    let branch = RootTree(root: root, agent: .claude, members: [root, peer, nested])
    for missing: Set<ProcessID> in [[root.id], [new.id], [root.id, new.id]] {
        let missOwner = missing.contains(root.id)
        var live = [root.id: usage(0, 10), peer.id: usage(280, 20), new.id: usage(500, 995)]
        for id in missing { live[id] = nil }
        let gap = TreeSample(tree: tree, time: 2000, usage: live, issues: [.unreadable],
                             verifiedLinks: missing)
        let deferred = gap.measure(previous: before, cpus: 8, reset: false)
        check(deferred.unplacedSeconds == 0 && (deferred.interval?.confirmed ?? 0) == (missOwner ? 0 : 25),
              "neither a missing owner nor an unreadable new worker authorizes early payment")
        let full = TreeSample(tree: tree, time: 3000, usage: [
            root.id: usage(0, 10), peer.id: usage(280, 20), new.id: usage(520, 995)
        ], issues: [])
        let end = full.measure(previous: deferred.counters, cpus: 8, reset: false)
        check((end.interval?.confirmed ?? 0) == 0 && (end.interval?.uncertain ?? 0) == 0 &&
              end.unplacedSeconds == (missOwner ? 770 : 520) * MachClock.secondsPerTick,
              "a matching direct child repays only the unpaid lifetime, entirely as seconds")
        let waited = TreeSample(tree: RootTree(root: root, agent: .claude, members: [root]),
                                time: 4000, usage: [root.id: usage(0, 10, child: 841)], issues: [],
                                collected: [peer.id, new.id])
            .measure(previous: end.counters, cpus: 8, reset: false)
        check(waited.interval?.uncertain == 4.1 && waited.unplacedSeconds == 0,
              "a later wait for both workers leaves only the independent 41-tick job")
        let moved = TreeSample(tree: branch, time: full.time, usage: full.usage, issues: [])
        let missingLink = TreeSample(tree: tree, time: gap.time, usage: live, issues: [.unreadable])
            .measure(previous: before, cpus: 8, reset: false)
        let stale = gap.measure(previous: deferred.counters, cpus: 8, reset: false)
        for invalid in [moved.measure(previous: deferred.counters, cpus: 8, reset: false),
                        full.measure(previous: missingLink.counters, cpus: 8, reset: false),
                        full.measure(previous: stale.counters, cpus: 8, reset: false),
                        full.measure(previous: deferred.counters, cpus: 8, reset: true)] {
            check(invalid.unplacedSeconds == 0,
                  "a changed parent, absent identity proof, second interruption or reset cancels the claim")
        }
        // The established peer may itself have launched the newcomer.
        let nestedGap = TreeSample(tree: branch, time: gap.time, usage: live, issues: [.unreadable],
                                   verifiedLinks: missing)
            .measure(previous: before, cpus: 8, reset: false)
        let recovered = moved.measure(previous: nestedGap.counters, cpus: 8, reset: false)
        check((recovered.interval?.confirmed ?? 0) == 0 && (recovered.interval?.uncertain ?? 0) == 0 &&
              recovered.unplacedSeconds == (missOwner ? 770 : 520) * MachClock.secondsPerTick,
              "an unchanged root, peer and child recover only unpaid seconds")
        let movedPeer = RootTree(root: root, agent: .claude, members: [root, row(3, 20, parent: 1), nested])
        let reparented = TreeSample(tree: movedPeer, time: full.time, usage: full.usage, issues: [])
            .measure(previous: nestedGap.counters, cpus: 8, reset: false)
        check(reparented.unplacedSeconds == 0, "the peer must still belong to the original root")
        let short = TreeSample(tree: RootTree(root: root, agent: .claude, members: [root, peer]),
                               time: 4000, usage: [root.id: usage(0, 10), peer.id: usage(280, 20, child: 510)],
                               issues: [], collected: [new.id])
            .measure(previous: recovered.counters, cpus: 8, reset: false)
        check((short.interval?.uncertain ?? 0) == 0 && short.unplacedSeconds == 0,
              "a short wait receipt cannot replay the nested child's known work")
    }
    // L111. An idle newcomer should not erase the peer's 250 ticks just
    // because both the owner and the newcomer missed one counter read.
    for verified: Set<ProcessID> in [[root.id], [new.id], [root.id, new.id]] {
        let gap = TreeSample(tree: tree, time: 2000, usage: [peer.id: usage(280, 20)],
                             issues: [.unreadable], verifiedLinks: verified)
            .measure(previous: before, cpus: 8, reset: false)
        let end = TreeSample(tree: tree, time: 3000, usage: [
            root.id: usage(0, 10), peer.id: usage(280, 20), new.id: usage(0, 995)
        ], issues: []).measure(previous: gap.counters, cpus: 8, reset: false)
        check(gap.interval == nil && gap.unplacedSeconds == 0 &&
              (end.interval?.confirmed ?? 0) == 0 && (end.interval?.uncertain ?? 0) == 0 &&
              end.unplacedSeconds == (verified.count == 2 ? 250 : 0) * MachClock.secondsPerTick,
              "the peer's work returns as seconds only after both missing identities were verified")
    }
    // L112. A boundary arrival behind two established helpers must not
    // erase an older sibling's measured work. List the helpers in reverse
    // order and interrupt either the root or the new and existing workers.
    let shell = row(5, 30), node = row(6, 40, parent: 5), leaf = row(4, 995, parent: 6)
    let older = [root.id: usage(0, 10), peer.id: usage(30, 20), shell.id: usage(0, 30), node.id: usage(0, 40)]
    let deepBaseline = Counters(time: 1000, usage: older, members: [root, peer, node, shell], listBegan: 990)!
    let deep = RootTree(root: root, agent: .claude, members: [root, peer, leaf, node, shell])
    for missing: Set<ProcessID> in [[root.id], [root.id, leaf.id], [peer.id, leaf.id]] {
        for ticks: UInt64 in [0, 500] {
            var full = older
            full[peer.id] = usage(280, 20)
            full[leaf.id] = usage(ticks, 995)
            let gap = TreeSample(tree: deep, time: 2000, usage: full.filter { !missing.contains($0.key) },
                                 issues: [.unreadable], verifiedLinks: missing)
                .measure(previous: deepBaseline, cpus: 8, reset: false)
            let recovered = TreeSample(tree: deep, time: 3000, usage: full, issues: [])
                .measure(previous: gap.counters, cpus: 8, reset: false)
            check(gap.unplacedSeconds == 0 && (gap.interval?.confirmed ?? 0) == 0 &&
                  recovered.unplacedSeconds == Double(250 + ticks) * MachClock.secondsPerTick &&
                  (recovered.interval?.confirmed ?? 0) == 0 && (recovered.interval?.uncertain ?? 0) == 0,
                  "preserve the peer and deep leaf once, without a recovery spike")
            var moved = deep
            moved.members = [root, peer, leaf, node, row(5, 30, parent: 3)]
            let invalid = TreeSample(tree: moved, time: 3000, usage: full, issues: [])
                .measure(previous: gap.counters, cpus: 8, reset: false)
            check(invalid.unplacedSeconds == 0, "a changed ancestor invalidates even an unchanged leaf edge")
            let collected = RootTree(root: root, agent: .claude, members: [root, shell, node])
            let waited = TreeSample(tree: collected, time: 4000, usage: [
                root.id: usage(0, 10, child: 321), shell.id: usage(0, 30), node.id: usage(0, 40, child: ticks)
            ], issues: [], collected: [peer.id, leaf.id])
                .measure(previous: recovered.counters, cpus: 8, reset: false)
            check(waited.interval?.uncertain == 4.1 && waited.unplacedSeconds == 0,
                  "later waits leave only the independent 41-tick job")
        }
    }
    print("PASS L106/L111/L112 verified births, missed counters, withheld time, recovery, collection and next job")

    // L116. A new shell and its child both appear inside the preceding list.
    // The older worker's 250 ticks stay payable even if the newcomers are idle.
    let helper = row(5, 994), child = row(6, 998, parent: 5)
    let pair = RootTree(root: root, agent: .claude, members: [root, peer, child, helper])
    for fault in [root.id, helper.id] {
        for work: UInt64 in [0, 25] {
            let full = [root.id: usage(0, 10), peer.id: usage(280, 20),
                        helper.id: usage(work, 994), child.id: usage(work, 998)]
            let interrupted = TreeSample(tree: pair, time: 2000, usage: full.filter { $0.key != fault },
                                         issues: [.unreadable], verifiedLinks: [fault])
            let gap = interrupted.measure(previous: before, cpus: 8, reset: false)
            let current = TreeSample(tree: pair, time: 3000, usage: full, issues: [])
            let recovery = current.measure(previous: gap.counters, cpus: 8, reset: false)
            let direct = (gap.interval?.confirmed ?? 0) + (recovery.interval?.confirmed ?? 0)
            let expected: UInt64 = fault == root.id ? 250 : 0
            check(direct == (fault == root.id ? 0 : 25) && (recovery.interval?.uncertain ?? 0) == 0 &&
                  gap.unplacedSeconds == 0 &&
                  recovery.unplacedSeconds == Double(expected + work * 2) * MachClock.secondsPerTick,
                  "L116 pay only measured work once, without a spike on recovery")
            let waited = TreeSample(tree: RootTree(root: root, agent: .claude, members: [root]),
                                    time: 4000, usage: [root.id: usage(0, 10, child: 321 + work * 2)],
                                    issues: [], collected: [peer.id, helper.id, child.id])
                .measure(previous: recovery.counters, cpus: 8, reset: false)
            check(waited.interval?.uncertain == 4.1 && waited.unplacedSeconds == 0,
                  "L116 collecting the full branch leaves only the independent 41-tick job")
            var moved = pair
            moved.members = [root, peer, child, row(5, 994, parent: 3)]
            var reversed = full
            reversed[helper.id] = usage(work, 999)
            var unverified = interrupted
            unverified.verifiedLinks = []
            let lost = unverified.measure(previous: before, cpus: 8, reset: false)
            for rejected in [TreeSample(tree: moved, time: 3000, usage: full, issues: []),
                             TreeSample(tree: pair, time: 3000, usage: reversed, issues: [])] {
                check(rejected.measure(previous: gap.counters, cpus: 8, reset: false).unplacedSeconds == 0,
                      "L116 reject a changed ancestor or a child clock preceding its helper")
            }
            check(current.measure(previous: lost.counters, cpus: 8, reset: false).unplacedSeconds == 0,
                  "L116 an unverified helper or root must not bridge the interruption")
        }
    }
    // A single unreadable intermediate can be rechecked from both ends.
    // If both the root and helper lacked counters, no such bridge exists.
    let absent = TreeSample(tree: pair, time: 2000, usage: [peer.id: usage(280, 20), child.id: usage(5, 998)],
                            issues: [.unreadable], verifiedLinks: [root.id, helper.id])
        .measure(previous: before, cpus: 8, reset: false)
    let after = TreeSample(tree: pair, time: 3000, usage: [
        root.id: usage(0, 10), peer.id: usage(280, 20), helper.id: usage(0, 994), child.id: usage(5, 998)
    ], issues: []).measure(previous: absent.counters, cpus: 8, reset: false)
    check(after.unplacedSeconds == 0, "L116 two missing counters cannot prove an intermediate link")
    print("PASS L116 simultaneous shell and child, gap, rechecked ancestry, wait and next job")
}

func testArrivalCollection() {
    let root = row(2, 10), peer = row(3, 20), child = row(6, 998, parent: 5)
    // L118. The shell and first leaf appear inside enumeration. Its second
    // leaf starts later and earns 32 ticks while the old helper is unreadable.
    // Collecting that leaf before recovery must not forfeit the other 81.
    let oldHelper = row(7, 900), shell = row(5, 994, parent: 7), late = row(8, 1002, parent: 5)
    let baseline = Counters(time: 1000, usage: [
        root.id: usage(0, 10), peer.id: usage(30, 20), oldHelper.id: usage(0, 900)
    ], members: [root, peer, oldHelper], listBegan: 990)!
    let active = RootTree(root: root, agent: .claude, members: [root, peer, oldHelper, shell, child, late])
    let seen = [root.id: usage(0, 10), peer.id: usage(280, 20), shell.id: usage(30, 994),
                child.id: usage(31, 998), late.id: usage(32, 1002)]
    let gap = TreeSample(tree: active, time: 2000, usage: seen, issues: [.unreadable],
                         verifiedLinks: [oldHelper.id]).measure(previous: baseline, cpus: 8, reset: false)
    check(gap.interval?.confirmed == 28.2 && gap.resolve(.include).0.partialCPU,
          "L118 pay the peer and later leaf directly, keep the gap marked")
    for early in [true, false] {
        var prior = gap.counters!
        var points = [shell.id: WorkerPoint(parent: oldHelper.id, usage: seen[shell.id]!),
                      late.id: WorkerPoint(parent: shell.id, usage: seen[late.id]!)]
        var live = seen
        live[oldHelper.id] = usage(20, 900)
        var survivors = active
        let retired: Set<ProcessID> = early ? [late.id] : []
        if early {
            survivors.members.removeAll { $0.id == late.id }
            live[late.id] = nil
            live[shell.id] = usage(30, 994, child: 32)
            prior.retireCollectedLeaves(retired, live: live, links: [], points: &points)
            check(points[late.id] == nil, "L118 fold the retired leaf onto its verified shell")
        }
        let sample = TreeSample(tree: survivors, time: 3000, usage: live, issues: [], collected: retired)
        let recovered = sample.measure(previous: prior, cpus: 8, reset: false, workers: points)
        let reading = recovered.resolve(.include).0
        check(recovered.unplacedSeconds == 81 * MachClock.secondsPerTick &&
              (reading.cpuPercent ?? 0) == 0 && reading.partialCPU,
              "L118 early and late collection recover the same work as seconds only")
        let next = TreeSample(tree: RootTree(root: root, agent: .claude, members: [root]), time: 4000,
                              usage: [root.id: usage(0, 10, child: 393 + 41)], issues: [],
                              collected: Set(survivors.members.dropFirst().map(\.id)))
            .measure(previous: recovered.counters, cpus: 8, reset: false)
        check(next.interval?.uncertain == 4.1 && next.unplacedSeconds == 0,
              "L118 the next collection only adds the independent 41 ticks")
        if early {
            live[shell.id] = usage(30, 994, child: 31)
            let short = TreeSample(tree: survivors, time: 3000, usage: live, issues: [], collected: retired)
            check(short.measure(previous: prior, cpus: 8, reset: false, workers: points).unplacedSeconds == 0,
                  "L118 reject a child receipt smaller than the prior payment")
            check(prior.recordPartial(1, for: shell.id, parent: oldHelper.id) &&
                  sample.measure(previous: prior, cpus: 8, reset: false, workers: points).unplacedSeconds == 0,
                  "L118 an existing payment for the shell itself blocks lifetime recovery")
        }
    }
    print("PASS L118 early and late worker collection, child receipt, shell payment and next job")
}
