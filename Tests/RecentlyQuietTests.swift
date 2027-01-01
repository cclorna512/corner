import Foundation

// Each reading describes the interval ending at the sample. No sleeping or live agents.
private struct Replay {
    var tracker = ActivityTracker()
    var now = 0.0
    var entries = 0
    var state: Activity { tracker.state }

    init() { tracker.observe(cpu: nil, confirmed: 0, at: now) }

    mutating func tick(_ cpu: Double? = 0, after duration: Double = 1, late: Double = 0,
                       busy: Bool = false, partial: Bool = false, wake: Bool = false) {
        now += duration
        tracker.observe(cpu: cpu.map { $0 + late }, confirmed: cpu ?? 0, working: busy, at: now,
                        partial: partial, woke: wake)
        if tracker.enteredRecentlyQuiet { entries += 1 }
    }

    mutating func run(_ seconds: Int, _ cpu: Double = 0) {
        for _ in 0..<seconds { tick(cpu) }
    }

    static func qualified() -> Self {
        var replay = Self()
        replay.run(15)
        replay.run(6, 2)
        check(replay.state == .active, "qualified burst still hops")
        return replay
    }
}

func testRecentlyQuiet() {
    var idle = Replay()
    idle.run(16)
    check(idle.state == .quiet, "ordinary sleep after 15 seconds from first low")
    idle.run(160)
    check(idle.entries == 0, "idle discovery")
    var startup = Replay()
    startup.run(15, 150)
    startup.run(50)
    check(startup.entries == 0 && startup.state == .quiet, "startup spikes never arm")
    for (duration, load, qualifies) in [(1, 300.0, false), (2, 80, false), (3, 40, true),
                                       (3, 20, false), (5, 2, false), (6, 2, true), (8, 1.99, false)] {
        var sample = idle
        sample.run(duration, load)
        sample.run(30)
        check((sample.state == .recentlyQuiet) == qualifies, "burst \(duration)s at \(load)%")
    }
    var noise = idle
    for _ in 0..<30 { noise.run(2, 80); noise.run(2) }
    for _ in 0..<10 { noise.tick(late: 350) }
    noise.run(60)
    check(noise.entries == 0, "unrelated bursts and late-only CPU cannot accumulate")

    var clean = Replay.qualified()
    for _ in 1...29 {
        clean.tick()
        check(clean.state == .neutral, "open eyes and still during the entire settling period")
    }
    clean.tick()
    check(clean.state == .recentlyQuiet && clean.tracker.enteredRecentlyQuiet, "entry at 30")
    clean.run(119)
    check(clean.state == .recentlyQuiet && !clean.tracker.enteredRecentlyQuiet, "still at 149")
    clean.tick()
    check(clean.state == .quiet && clean.entries == 1, "expires at 150")
    clean.run(180)
    check(clean.entries == 1, "no repeat while idle")

    var irregular = idle
    irregular.tick(50, after: 1.25)
    irregular.tick(50, after: 1.75)
    for _ in 0..<19 { irregular.tick(0, after: 1.5) }
    irregular.tick(0, after: 1.25)
    check(irregular.state == .neutral, "29.75 seconds")
    irregular.tick(0, after: 0.25)
    check(irregular.state == .recentlyQuiet, "elapsed time, not sample count")
    var single = idle
    single.tick(100, after: 3)
    single.run(40)
    check(single.entries == 0, "a single long sample cannot qualify")

    for (period, first) in [(5, 0), (15, 32)] {
        var sample = Replay.qualified()
        var entered = 0
        for i in 1...90 {
            sample.tick(i % period == 0 ? 12 : 0)
            if sample.tracker.enteredRecentlyQuiet { entered = i }
        }
        check(entered == first, "bounded 30 of 33 noise tolerance")
    }
    var bounded = Replay.qualified()
    bounded.run(29)
    bounded.run(40, 1.5)
    bounded.run(29)
    check(bounded.entries == 0, "stale quiet intervals roll off")
    bounded.tick(late: 0.5)
    check(bounded.entries == 0, "uncertain CPU does not advance quiet")
    bounded.tick()
    check(bounded.entries == 1, "quiet resumes")
    for load in [1, 1.99, 2, 300] {
        bounded.tick(load)
        bounded.tick()
        check(bounded.state == .recentlyQuiet, "stray readings leave the mark alone")
    }
    bounded.tick(late: 300)
    bounded.tick(late: 300)
    check(bounded.state == .recentlyQuiet, "late credit cannot wake the pet")
    bounded.tick(2)
    bounded.tick(2)
    check(bounded.state == .active, "dismiss on the second high")
    bounded.run(50)
    check(bounded.state == .quiet && bounded.entries == 1, "two samples cannot by themselves rearm")
    bounded.run(3, 40)
    bounded.run(30)
    check(bounded.entries == 2, "fresh work earns a second cue")
    bounded.run(3, 40)
    bounded.run(30)
    check(bounded.entries == 3, "resumption samples count toward the next burst")
    bounded.tick(0, busy: true)
    check(bounded.state == .neutral, "verified busy clears immediately")
    bounded.run(45)
    check(bounded.entries == 3, "busy alone does not arm")

    var paused = Replay.qualified()
    paused.run(14)
    paused.run(2, 2)
    paused.run(29)
    check(paused.entries == 0, "resumption resets quiet time")
    for _ in 0..<45 { paused.tick(0, busy: true) }
    paused.run(29)
    check(paused.entries == 0, "verified busy prevents a cue")
    paused.tick()
    check(paused.entries == 1, "one fresh quiet period after busy")
    print("PASS Recently quiet thresholds, noisy windows, debounced resumption, expiry and rearming")
}

func testQuietInterruptions() {
    let interruptions: [(inout Replay) -> Void] = [
        { $0.tick(nil) }, { $0.tick(0, partial: true) },
        { $0.tick(0, after: 5) }, { $0.tick(nil, after: 10, wake: true) }
    ]
    for interrupt in interruptions {
        var pending = Replay.qualified()
        pending.run(29)
        interrupt(&pending)
        pending.run(45)
        check(pending.entries == 0, "cannot earn a mark across missing readings")
        var active = Replay.qualified()
        active.run(30)
        let end = active.now + 120
        interrupt(&active)
        check(active.state != .recentlyQuiet, "hide until validated")
        active.tick(1.5)
        check(active.state != .recentlyQuiet, "neutral cannot revalidate quiet")
        active.tick()
        check(active.state == .recentlyQuiet && active.entries == 1, "restore still, no new entry")
        while active.now < end - 1 { active.tick() }
        check(active.state == .recentlyQuiet, "retain remaining lifetime")
        active.tick()
        check(active.state == .quiet && active.entries == 1, "preserve original expiry")
    }
    var asleep = Replay.qualified()
    asleep.run(30)
    asleep.tick(nil, after: 3600, wake: true)
    asleep.tick()
    check(asleep.state != .recentlyQuiet, "expired during sleep")
    asleep.run(14, 100)
    asleep.run(45)
    check(asleep.entries == 1, "no rearm from wake burst")
    asleep.run(6, 2)
    asleep.run(30)
    check(asleep.entries == 2, "post-wake work can qualify")
    print("PASS Recently quiet partial samples, gaps, lid close, revalidation and wake guard")
}

func testQuietPresentation(_ art: Artwork) {
    let agents: [Agent] = [.claude, .codex, .codexStandalone, .codexDesktop, .codexVSCode]
    var roster = Roster()
    func sample(_ t: Int, start: UInt64 = 1) -> [Session] {
        let cpu: Double = (16...21).contains(t) ? 2 : 0
        let values = agents.enumerated().map { index, agent in
            Observation(id: ProcessID(pid: Int32(index + 1), start: start),
                        agent: agent, folder: "test", readings: Readings(ramBytes: 32 << 20, cpuPercent: cpu),
                        confirmedCPU: cpu, processes: [])
        }
        return roster.update(values, at: Double(t))
    }
    for t in 0...49 { _ = sample(t) }
    let before = Snapshot(capacity: .current, sessions: sample(50))
    let entered = Snapshot(capacity: .current, sessions: sample(51))
    let during = Snapshot(capacity: .current, sessions: sample(52))
    check(entered.sessions.allSatisfy { $0.state == .recentlyQuiet && $0.enteredRecentlyQuiet }, "one rule across hosts")
    check(during.sessions.allSatisfy { $0.state == .recentlyQuiet && !$0.enteredRecentlyQuiet }, "one entry per cue")
    check(sample(53, start: 2).allSatisfy { $0.state == .neutral }, "new identity loses previous cue")
    for metric in Metric.allCases {
        for labels in [false, true] {
            check(before.layout(art: art, metric: metric, showsLabels: labels) ==
                  entered.layout(art: art, metric: metric, showsLabels: labels), "no geometry change")
        }
        for single in [true, false] {
            let summary = PetSummary(entered.sessions[0], in: entered, metric: metric, single: single)
            check(summary.detail.contains("Recently active, now quiet."), "help and accessibility hint")
        }
    }
    for species in Species.allCases {
        for tint in Tint.allCases {
            check(art.sprite(species, tint, .recentlyQuiet).image === art.sprite(species, tint, .neutral).image,
                  "open eyes on all tints")
        }
    }
    var demo = QuietDemo()
    let initial = demo.snapshot(after: 0)
    check(initial.sessions.first?.state == .neutral, "demo starts still")
    check(demo.snapshot(after: 5).sessions.first?.enteredRecentlyQuiet == true, "even a slow demo poll gets the entry")
    check(demo.snapshot(after: 6).sessions.first?.enteredRecentlyQuiet == false, "demo entry once")
    check(demo.snapshot(after: 122).sessions.first?.state == .quiet, "demo falls asleep")
    let builderID = initial.sessions[0].id
    for limit in 1...3 {
        for hidden in 0..<8 {
            var previous = initial
            previous.swapPets(builderID, initial.sessions[2].id)
            previous.setVisibleLimit(limit)
            for (i, session) in initial.sessions.enumerated() where hidden & (1 << i) != 0 {
                previous.setHidden(true, for: session.id)
            }
            let original = previous.manuallyHidden
            let restarted = demo.replay(from: previous)
            check(restarted.visibleLimit == limit && restarted.visible.first?.id == builderID &&
                  restarted.visible.first?.state == .neutral &&
                  restarted.manuallyHidden == original.subtracting([builderID]) &&
                  previous.manuallyHidden == original, "only builder comes forward for an explicit replay")
            let glitter = demo.snapshot(after: 2).keepingOrder(of: restarted)
            check(glitter.visible.first?.enteredRecentlyQuiet == true &&
                  glitter.visible.first?.state == .recentlyQuiet, "the cue is visible after replay")
            check(demo.snapshot(after: 122).keepingOrder(of: previous).manuallyHidden == original,
                  "ordinary updates preserve even a hidden builder")
        }
    }
    print("PASS 24 quiet replays after swaps, manual hides, overflow and all hidden")
    print("PASS Recently quiet all hosts, identity reuse, tooltip, 20 awake sprites, unchanged grids and Preview")
}
