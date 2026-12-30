import SwiftUI

func testRoster() {
    func observed(_ pid: Int32, _ name: String?, start: UInt64 = 1) -> Observation {
        Observation(id: ProcessID(pid: pid, start: start), agent: .codex, folder: name,
                    readings: Readings(ramBytes: 100, cpuPercent: 5), confirmedCPU: 5, processes: [])
    }
    var roster = Roster()
    let items = [observed(1, "docs"), observed(2, "docs"), observed(3, nil), observed(4, "api"),
                 observed(5, "test"), observed(6, "web"), observed(7, "sync")]
        + (8...12).map { observed(Int32($0), "extra\($0)") }
    let a = roster.update(items, at: 0)
    check(a[1].label == "docs·2" && a[2].label == "codex", "duplicate and fallback")
    check(Set(a.compactMap(\.tint)).count == 10 && a[10].tint == nil, "tint allocation")
    let b = roster.update(items.dropFirst().reversed(), at: 1)
    check(b.first?.label == "docs·2" && b[0].tint == a[1].tint, "stable suffix and tint")
    check(b[9].id == a[10].id && b[9].tint == a[0].tint && b[10].tint == nil, "oldest hidden")
    let c = roster.update([observed(2, "new", start: 2)], at: 2)
    check(c.first?.label == "new" && c.first?.state == .neutral, "PID reuse")
    print("PASS discovery order, duplicate names, promotion, tints and PID reuse")
}

func testActivityAndSize() {
    var pulse = ActivityTracker()
    var hops = 0
    for t in 0..<316 {
        let cpu = t >= 16 && (t - 16) % 17 < 2 ? 2.0 : 0.0
        pulse.observe(cpu: cpu, confirmed: cpu, at: Double(t))
        if pulse.state == .active { hops += 1 }
        check(!pulse.enteredRecentlyQuiet, "short pulses never arm a cue")
    }
    check(hops == 54 && pulse.state == .neutral, "three reliable lows settle a short burst before sleep")
    print("PASS L12 periodic watcher, 54 of 300 active readings and no sparkle")
    var tracker = ActivityTracker()
    for second in 0...14 { tracker.observe(cpu: 0.9, confirmed: 0.9, at: Double(second)) }
    check(tracker.state == .neutral, "early sleep")
    tracker.observe(cpu: 0, confirmed: 0, at: 15)
    check(tracker.state == .quiet, "sleep after 15s")
    tracker.observe(cpu: 60, confirmed: 0, at: 16)
    tracker.observe(cpu: 50, confirmed: 0.2, at: 17)
    check(tracker.state == .quiet, "no wake from delayed credit")
    tracker.observe(cpu: 1, confirmed: 1, at: 17.5)
    check(tracker.state == .neutral, "one confirmed reading wakes without hopping")
    tracker.observe(cpu: 2, confirmed: 2, at: 18)
    check(tracker.state == .neutral, "no hop on single high")
    tracker.observe(cpu: 2, confirmed: 2, at: 19)
    tracker.observe(cpu: 1, confirmed: 1, at: 20)
    check(tracker.state == .active, "high threshold and hysteresis")
    tracker.observe(cpu: 0.2, confirmed: 0.2, working: true, at: 20.5)
    check(tracker.state == .neutral, "busy metadata alone cannot sustain a hop")
    tracker.observe(cpu: nil, confirmed: 0, at: 21)
    check(tracker.state == .neutral, "reset on gap")
    for second in 22...37 { tracker.observe(cpu: 0, confirmed: 0, at: Double(second)) }
    check(tracker.state == .quiet, "quiet before a prompt")
    for second in 38...60 {
        tracker.observe(cpu: 0.2, confirmed: 0.2, working: true, at: Double(second))
        check(tracker.state == .neutral, "working prevents sleep without causing a hop")
    }
    tracker.observe(cpu: 0, confirmed: 0, at: 61)
    tracker.observe(cpu: 0, confirmed: 0, at: 75)
    check(tracker.state == .neutral, "fresh idle period")
    tracker.observe(cpu: 0, confirmed: 0, at: 76)
    check(tracker.state == .quiet, "sleep again after work stops")
    let capacity = Capacity(physicalMemoryBytes: 32 << 30, activeLogicalCPUs: 12)
    var size = SizeTarget(base: 68, metric: .ram, value: nil, capacity: capacity)
    func change(_ value: Double?, _ metric: Metric = .ram, reduced: Bool = false) {
        size.update(base: 68, metric: metric, value: value, capacity: capacity, reduced: reduced)
    }
    check(abs(size.width - 30.6) < 0.001, "minimum RAM width")
    change(0.001)
    check(size.duration == 0, "deadband")
    change(32)
    check(size.duration == 0.42 && abs(size.width - 112.2) < 0.001, "grow and cap")
    change(nil)
    check(abs(size.width - 112.2) < 0.001, "hold across missing data")
    change(1)
    check(size.duration == 0.72, "shrink")
    change(800, .cpu)
    check(size.duration == 0.26 && abs(size.width - 98.6) < 0.001, "switch and cap")
    change(1, .cpu, reduced: true)
    check(size.duration == 0, "reduced motion")
    // Choose loads by their raw width so the thresholds remain independent
    // of the shape of either resource curve.
    for metric in Metric.allCases {
        let goal: Double = metric == .cpu ? 3 : 1
        var target = SizeTarget(base: 68, metric: metric, value: 0, capacity: capacity)
        let original = target.width
        var steps = 0
        for i in 1...5000 {
            let value = Double(i) * capacity.sizeCeiling(metric) / 100000
            let raw = capacity.width(value, metric: metric, base: 68)
            target.update(base: 68, metric: metric, value: value, capacity: capacity, reduced: false)
            if raw - original >= goal {
                check(target.width == raw, "cumulative changes cross the threshold on this sample")
                break
            }
            check(target.width == original, "subthreshold changes do not move the displayed art")
            steps += 1
        }
        check(steps > 1 && target.width - original >= goal, "several small changes accumulate")
        target.update(base: 68, metric: metric, value: capacity.sizeCeiling(metric), capacity: capacity, reduced: false)
        check(target.width == capacity.width(capacity.sizeCeiling(metric), metric: metric, base: 68),
              "a large burst is immediate")
        target.update(base: 68, metric: metric, value: 0, capacity: capacity, reduced: true)
        check(target.width == original && target.duration == 0, "immediate shrink and Reduce Motion")
    }
    print("PASS 3 pt CPU and 1 pt RAM artwork thresholds, accumulated growth, large changes and Reduce Motion")
    print("PASS thresholds, uncertain credit, gaps, sizing and motion timing")
}

func testInspector(_ example: Example) {
    let demo = example.snapshot(count: 12)
    for session in demo.sessions {
        check(!session.processes.isEmpty && session.processes.allSatisfy { $0.cpuPercent != nil },
              "each demo pet has inspectable processes")
        for metric in [Metric.ram, .cpu] {
            let total = session.readings.value(metric)!
            let all = session.processes.reduce(0.0) { $0 + $1.value(metric)! }
            let top = session.top(metric).reduce(0.0) { $0 + $1.value(metric)! }
            check(abs(total - all) < 1e-8 && abs(total - top - (session.other(metric) ?? 0)) < 1e-8,
                  "known demo processes and displayed remainder must reconcile")
        }
    }
    let busy = demo.sessions.first { $0.readings.cpuPercent == 176 }!
    check(busy.top(.cpu).first?.name == "rustc" && busy.top(.cpu).first?.cpuPercent == 96 &&
          busy.other(.cpu) == 3, "busiest CPU session shows its compiler and the exact remainder")
    print("PASS all twelve demo breakdowns by RAM and CPU, including 176% and Other")
    var snapshot = example.snapshot(count: 6)
    snapshot.setHidden(true, for: snapshot.sessions[5].id)
    let web = snapshot.sessions[0]
    check(snapshot.firstHidden?.pid == 6112, "hidden session")
    check(snapshot.hiddenActionLabel == "Show 1 hidden session" &&
          demo.hiddenActionLabel == "Show 2 hidden sessions", "overflow accessibility follows the count")
    let late = Readings(ramBytes: 10, cpuPercent: 7, uncertainCPU: 5, issues: [.timing])
    check(Format.panelExplanation(late, metric: .cpu).contains("missed") &&
          !Format.panelExplanation(late, metric: .ram).contains("missed"), "explain missed jobs in CPU help only")
    check(snapshot.next(snapshot.firstHidden!, by: 1) == web.id, "forward wrap")
    check(snapshot.next(web.id, by: -1) == snapshot.firstHidden, "back wrap")
    check(web.top(.ram).map(\.pid) == [4980, 4812, 4861] && web.other(.ram) == nil, "two distinct node PIDs")
    let four = Session(id: web.id, agent: web.agent, name: web.name, suffix: "", tint: .sky,
        state: .quiet, readings: Readings(ramBytes: 120, cpuPercent: 125),
        processes: [10, 20, 50, 40].map { ProcessLine(name: "node", pid: Int32($0), ramBytes: $0) })
    check(four.top(.ram).map(\.ramBytes) == [50, 40, 20] && four.other(.ram) == 10 / gibibyte, "top three and Other")
    check(Format.reading(snapshot.total, metric: .ram, capacity: snapshot.capacity) == "21.0 / 32 GiB", "header")
    print("PASS inspector order, +1, PID identity, Other and totals")
}

func testLayout(_ example: Example, artwork: Artwork) {
    let eleven = example.snapshot(count: 11)
    check(eleven.hiddenTotal.ramBytes == 8 << 30 && !eleven.hiddenAbove(.ram), "at warning threshold")
    let server = ServerLoad(id: ProcessID(pid: 44, start: 1),
                            readings: Readings(ramBytes: 500 << 20, cpuPercent: 1),
                            processes: [ProcessLine(name: "python", pid: 55, ramBytes: 500 << 20, cpuPercent: 1)],
                            confirmedCPU: 1)
    let combined = Snapshot(capacity: eleven.capacity, sessions: eleven.sessions, sharedCodex: server)
    check(combined.visible.map(\.id) == eleven.visible.map(\.id), "footnote uses no pet slot")
    for labels in [true, false] {
        check(combined.layout(art: artwork, showsLabels: labels).panelSize.height ==
              eleven.layout(art: artwork, showsLabels: labels).panelSize.height + 26,
              "footnote clears grid with either label preference")
    }
    check(combined.hiddenCount == 1 && combined.firstHidden == eleven.firstHidden &&
          combined.hiddenTotal.ramBytes == eleven.hiddenTotal.ramBytes, "hidden total excludes shared")
    check(combined.total.cpuPercent == eleven.total.cpuPercent! + 1 &&
          combined.next(eleven.sessions.last!.id, by: 1) == eleven.sessions.first!.id, "footnote in total only")
    let stress = example.stress()
    check(stress.hiddenAbove(.ram) && stress.hiddenAbove(.cpu), "warning in both views")
    check(stress.hiddenTotal.cpuPercent == 800 && stress.hiddenTotal.ramBytes == 30 << 30, "uncapped hidden")
    let age = ProcessLine(name: "node", pid: 1, ramBytes: 1024, start: 1_000_000)
    check(age.age(at: Date(timeIntervalSince1970: 3721)) == "1h 2m", "process age")
    var layouts = 0
    for count in 1...10 {
        for mask in 0..<(1 << count) {
            layouts += 1
            let pets = stress.visible.prefix(count).enumerated().map { i, pet in
                Session(id: pet.id, agent: mask & (1 << i) == 0 ? .claude : .codex, name: pet.name, suffix: "",
                        tint: pet.tint, state: .active, readings: pet.readings, processes: [])
            }
            let sample = Snapshot(capacity: stress.capacity, sessions: pets)
            let layout = sample.layout(art: artwork)
            var boxes: [CGRect] = []
            for (i, cell) in layout.cells.enumerated() {
                let species = pets[i].agent.species
                let sprite = artwork.sprite(species, pets[i].tint!, .active)
                let height = cell.width / sprite.aspect
                let float: CGFloat = species == .cloud ? 2 : 0
                let mark = cell.mark(height: height, float: float)
                check(mark.y >= 12 && abs(cell.foot - height - float - mark.y) <= 10, "sleep mark tracks the head")
                check(mark.x < cell.frame.width - 10, "mark stays within slot")
                let box = CGRect(x: cell.frame.midX - cell.width / 2,
                    y: cell.frame.minY + cell.foot - height - float - 2.5,
                    width: cell.width, height: height + 2.5)
                let bounds = layout.staggeredRows ? cell.frame.insetBy(dx: -6, dy: 0) : cell.frame
                check(bounds.contains(box) && CGRect(origin: .zero, size: layout.size).contains(box), "bounds")
                check(!boxes.contains { $0.intersects(box) }, "no collisions")
                boxes.append(box)
            }
        }
    }
    check(layouts == 2046, "all layouts")
    print("PASS 2046 silhouettes, process age, hidden totals and resource warning")
}

func testSmallLoads() {
    let capacity = Capacity(physicalMemoryBytes: 16 << 30, activeLogicalCPUs: 8)
    let idle = Readings(ramBytes: 35_619_728, cpuPercent: 0)
    check(Format.reading(idle, metric: .ram) == "34 MiB", "small live footprint")
    check(Format.reading(idle, metric: .ram, capacity: capacity) == "34 MiB / 16 GiB", "mixed units")
    check(Format.amount(0.000001, metric: .ram) == "<1 MiB", "smallest RAM")
    check(Format.amount(0.001, metric: .cpu) == "<0.1%", "smallest CPU")
    check(Format.amount(0, metric: .cpu) == "0%", "real zero")
    check(Format.amount(1, metric: .ram) == "1.0 GiB", "GiB boundary")
    for base in [63.5, 68.0] {
        var target = SizeTarget(base: base, metric: .cpu, value: 0, capacity: capacity)
        let start = target.width
        target.update(base: base, metric: .cpu, value: 10, capacity: capacity, reduced: false)
        check(target.width - start >= 12 && target.duration == 0.42, "visible 10% change")
        for metric in Metric.allCases {
            let samples = (0...100).map { capacity.width(Double($0) / 100 * capacity.sizeCeiling(metric), metric: metric, base: base) }
            check(zip(samples, samples.dropFirst()).allSatisfy { $0 < $1 }, "strictly increasing below cap")
            let cap = metric == .ram ? 1.65 : 1.45
            check(abs(samples.last! - cap * base) < 0.001, "cap for selected metric")
        }
    }
    print("PASS live MiB labels, genuine zero, responsive 0–10% widths and separate scale caps")
}

func testPanelFrames(_ example: Example, art: Artwork) {
    let screen = CGRect(x: 0, y: 20, width: 1280, height: 750)
    let second = CGRect(x: -1280, y: 20, width: 1280, height: 750)
    let moved = CGRect(x: -840, y: 212, width: 368, height: 298)
    var placement = PanelPlacement()
    placement.remember(moved)
    placement.remember(nil)
    check(placement.frame(size: moved.size, screens: [screen, second], fallback: screen) == moved,
          "hide and show on second display restores dragged frame")
    let reduced = placement.frame(size: CGSize(width: 260, height: 172), screens: [screen, second], fallback: screen)
    check(reduced.maxX == moved.maxX && reduced.minY == moved.minY, "resize while hidden preserves anchor")
    check(screen.contains(placement.frame(size: moved.size, screens: [screen], fallback: screen)),
          "restored frame stays visible after display removal")
    let parked = CGRect(x: 100, y: screen.maxY - 182, width: 300, height: 172)
    placement.remember(parked)
    for _ in 0..<2 {
        let tall = placement.frame(size: CGSize(width: 300, height: 309), screens: [screen], fallback: screen)
        check(screen.contains(tall), "extra row fits under menu bar")
        placement.remember(tall)
        let small = placement.frame(size: parked.size, screens: [screen], fallback: screen)
        check(small == parked, "losing a row restores the parked position")
        placement.remember(small)
    }
    var previous: CGRect?
    for count in [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 4, 2, 1] {
        let sample = example.snapshot(count: count)
        let layout = sample.layout(art: art)
        let size = layout.panelSize
        let frame = PanelLayout.frame(size: size, previous: previous, screen: screen)
        check(frame.maxX == screen.maxX - 18 && frame.minY == screen.minY + 18, "fixed bottom right")
        let hidden = sample.layout(art: art, showsLabels: false)
        check(hidden.size.width <= size.width && hidden.size.height < size.height, "hidden labels reclaim space")
        if count > 1 {
            let columns = count <= 3 ? count : (count + 1) / 2
            check(size.width < max(260, CGFloat(columns * 116 + 20)), "narrower than the fixed grid")
            let extra = layout.cells.map { max(0, $0.foot - 88) }.max()!
            check(extra <= 12 && size.height <= (count > columns ? 298 + 2 * extra : 172 + extra),
                  "height grows only for extra hop clearance on tall pets")
            for cell in hidden.cells {
                check(cell.frame.minY >= hidden.headerHeight && cell.frame.maxY < hidden.size.height,
                      "compact rows stay between controls and panel edge")
            }
        } else {
            check(size == CGSize(width: 260, height: 120), "single-pet pill preserved")
        }
        previous = frame
    }
    for color in [ColorScheme.light, .dark] {
        let cove = Cove(color)
        let panel = cove.tintOpacity(inspector: false, reduced: false)
        let inspector = cove.tintOpacity(inspector: true, reduced: false)
        let clearer = cove.tintOpacity(inspector: false, reduced: false, opacity: 0.15)
        let solid = cove.tintOpacity(inspector: false, reduced: false, opacity: 1)
        check(clearer < panel && solid == 1, "adjustable glass")
        check(panel > 0 && panel < 0.2 && inspector > panel && inspector < 1, "glass tint")
        check(cove.tintOpacity(inspector: false, reduced: true) == 1, "solid fallback")
        let reference = PearlArtwork.colors(dark: cove.dark, strength: 0.70)
        let expected = cove.dark ? [188, 221, 212] : [219, 181, 194]
        for i in expected.indices {
            let stop = reference[i].resolve(in: EnvironmentValues())
            check(abs(stop.opacity * 255 - Float(expected[i])) < 0.01, "Pearl reference alpha")
            if !cove.dark {
                check(stop.red >= 0.93 && stop.green >= stop.red && stop.blue >= stop.green,
                      "Pearl stays near white without a purple cast")
            }
        }
        let clear = PearlArtwork.colors(dark: cove.dark, strength: 0.15)
        let opaque = PearlArtwork.colors(dark: cove.dark, strength: 1)
        check(clear.allSatisfy { $0.resolve(in: EnvironmentValues()).opacity < 0.25 }, "clear Pearl")
        check(opaque.allSatisfy { $0.resolve(in: EnvironmentValues()).opacity == 1 }, "opaque Pearl")
    }
    print("PASS automatic frame changes, fixed corner, adaptive glass and Reduce Transparency")
}

func testPanelMode(_ example: Example) {
    let live = example.snapshot(count: 1)
    let empty = example.snapshot(count: 0)
    let demo = example.snapshot(count: 11)
    var five = PanelMode()
    five.toggleDemo()
    five.received(live, hasDemo: true)
    let original = five.visible(live: live, example: example.snapshot())
    check(original?.sessions.count == 5 && original?.hiddenCount == 0 &&
          original?.sessions.filter { $0.state == .quiet }.max {
              ($0.readings.ramBytes ?? 0) < ($1.readings.ramBytes ?? 0)
          }?.name == "web", "five-session demo starts even with real sessions")
    five.toggleDemo()
    check(five.visible(live: live, example: example.snapshot())?.sessions.count == 1,
          "five-session demo returns to live")
    var preview = PanelMode()
    preview.received(empty, hasDemo: true)
    check(preview.visible(live: empty, example: demo)?.hiddenCount == 1 && preview.demo, "demo on first empty poll")
    preview.hide()
    preview.received(live, hasDemo: true)
    check(!preview.demo && preview.visible(live: live, example: demo) == nil, "hidden even after discovery")
    preview.show()
    check(preview.visible(live: live, example: demo)?.sessions.count == 1, "show live")
    preview.received(empty, hasDemo: true)
    check(preview.visible(live: empty, example: demo) == nil, "stay live after last exit")
    preview.toggleDemo()
    check(preview.visible(live: live, example: demo)?.hiddenCount == 1, "explicit demo")
    var normal = PanelMode()
    normal.received(empty, hasDemo: false)
    check(!normal.demo && normal.visible(live: empty, example: nil) == nil, "no demo in live app")
    check(InspectorCommand(keyCode: 53) == .close && InspectorCommand(keyCode: 123) == .step(-1)
          && InspectorCommand(keyCode: 124) == .step(1) && InspectorCommand(keyCode: 36) == nil, "keys")
    print("PASS empty, demo, live, hidden and inspector keyboard commands")
}

func testSessionNames() throws {
    let id = ProcessID(pid: 42, start: 1_000_000_000)
    func readName(_ name: String, pid: Int32 = 42, start: Int = 1_000_300, source: String = "user") throws -> String? {
        let data = try JSONSerialization.data(withJSONObject: [
            "pid": pid, "startedAt": start, "nameSource": source, "name": name
        ])
        return ClaudeSession.read(data, for: id)?.name
    }
    let trimmed = try readName("  builder ")
    let automatic = try readName("design", source: "auto")
    check(trimmed == "builder" && automatic == "design", "short metadata names")
    let invalid = try [
        readName("builder", pid: 8), readName("stale", start: 900_000),
        readName("later", start: 1_300_000), readName("skip", source: "prompt"),
        readName("  "), readName("two\nlines"), readName("A label that is too long to fit")
    ]
    check(invalid.allSatisfy { $0 == nil }, "unsafe, stale, wrong PID and oversized names")
    check(ClaudeSession.read(Data(), for: id) == nil, "invalid metadata")
    let brackets = try readName("a\"[{}]\\b")
    check(brackets == "a\"[{}]\\b", "quoted delimiters are data")
    for prefix in ["", "{\"extra\":"] {
        let malformed = Data((prefix + String(repeating: "[", count: 513)).utf8)
        check(ClaudeSession.read(malformed, for: id) == nil && CodexServer.identity(in: malformed) == nil,
              "both parsers reject deeply nested registrations")
    }
    var roster = Roster()
    func observe(_ pid: Int32, _ title: String?) -> Observation {
        Observation(id: ProcessID(pid: pid, start: id.start), agent: .claude, folder: "docs",
            readings: Readings(ramBytes: 1, cpuPercent: 12), confirmedCPU: 12, processes: [], sessionName: title)
    }
    let first = roster.update([observe(42, trimmed), observe(43, nil)], at: 0)
    var unavailable = observe(42, nil)
    unavailable.readings.issues.insert(.changed)
    unavailable.nameUnavailable = true
    let gap = roster.update([unavailable, observe(43, nil)], at: 0.5)
    check(gap.map(\.label) == ["builder", "docs"], "an unavailable name is not a rename")
    let second = roster.update([observe(42, trimmed), observe(43, trimmed)], at: 1)
    check(first.map(\.label) == ["builder", "docs"], "initial label and folder fallback")
    check(second.map(\.label) == ["builder", "builder·2"], "rename into a duplicate")
    let last = roster.update([observe(42, nil), observe(43, trimmed)], at: 2)
    check(last.map(\.label) == ["docs", "builder·2"], "stable suffix and restored folder")
    check(last[1].tint == first[1].tint && last[1].state == .active, "rename preserves identity")
    print("PASS Claude name matching, fit, fallback and stable renames")
}

func testTypicalMemory() {
    let capacity = Capacity(physicalMemoryBytes: 16 << 30, activeLogicalCPUs: 8)
    func width(_ mib: Double, _ base: Double) -> Double {
        capacity.width(mib / 1024, metric: .ram, base: base)
    }
    let small = width(35, 63.5), medium = width(68, 63.5)
    let large = width(107, 68), largest = width(115, 68)
    check(medium - small > 8 && large - medium > 15 && largest - large > 3, "example visual separation")
    check(largest - small > 30 && width(128, 68) < width(1024, 68), "range and headroom")
    check(abs(width(120.001, 68) - width(119.999, 68)) < 0.01, "continuous across threshold")
    let fixture = Capacity(physicalMemoryBytes: 32 << 30, activeLogicalCPUs: 8)
    let web = fixture.width(7.5, metric: .ram, base: 63.5)
    check(web - fixture.width(0.5, metric: .ram, base: 68) > 8 &&
          web - fixture.width(0.8, metric: .ram, base: 68) > 6, "quiet web stands apart from docs and tests")
    print("PASS 35, 68, 107 and 115 MiB width differences and continuity")
}

func testInstalledMemoryScale() {
    for gib in [8, 12, 16, 18, 24, 32, 36, 48, 64, 96, 128, 192, 256, 384, 512] {
        let cap = Capacity(physicalMemoryBytes: UInt64(gib) << 30, activeLogicalCPUs: 8)
        func width(_ mib: Double, _ base: Double = 68) -> Double {
            cap.width(mib / 1024, metric: .ram, base: base)
        }
        let ceiling = Double(gib) * 1024
        for base in [63.5, 68.0] {
            let joins = [120.0, 316, 512, 1024, ceiling / 4, ceiling]
            for join in joins {
                let before = width(join - 0.001, base), after = width(join + 0.001, base)
                check(before < after && after - before < 0.001, "continuous rising RAM curve")
            }
            var last = 0.0
            for mib in stride(from: 0, through: gib * 1024, by: 1) {
                let w = width(Double(mib), base)
                check(w > last && w <= 1.65 * base, "bounded monotonic targets through installed RAM")
                last = w
            }
            check(width(ceiling * 2, base) == last, "saturation beyond installed RAM")
        }
        check(abs(width(35, 63.5) - 32.51) < 0.01 && abs(width(115, 63.5) - 58.38) < 0.01,
              "light sessions retain their size on every machine")
        check(width(430) * 258 > 1.10 * width(288, 63.5) * 308, "430 MiB crab clearly taller than 288 MiB cloud")
    }

    let cap = Capacity(physicalMemoryBytes: 32 << 30, activeLogicalCPUs: 8)
    var target = SizeTarget(base: 68, metric: .ram, value: 8, capacity: cap)
    let original = target.width, slot = target.reservedWidth
    for value: Double? in [8.1, nil] {
        target.update(base: 68, metric: .ram, value: value, capacity: cap, reduced: false)
        check(target.width == original && target.reservedWidth == slot, "missing and tiny changes keep the same slot")
    }
    target.update(base: 68, metric: .ram, value: 16, capacity: cap, reduced: false)
    check(target.width > original + 2 && target.width < slot && target.reservedWidth == slot,
          "growth above the RAM warning can use the same reserved space")
    func session(_ id: Int32, _ bytes: UInt64) -> Session {
        Session(id: ProcessID(pid: id, start: 1), agent: .claude, name: "test", suffix: "",
                state: .neutral, readings: Readings(ramBytes: bytes, cpuPercent: 400), processes: [])
    }
    for above in [false, true] {
        let pet = session(1, (8 << 30) + (above ? 1 : 0))
        let single = Snapshot(capacity: cap, sessions: [pet])
        var pair = Snapshot(capacity: cap, sessions: [session(2, 1 << 30), pet])
        for isSingle in [false, true] {
            let summary = PetSummary(pet, in: isSingle ? single : pair, metric: .ram, single: isSingle)
            check(summary.above == above && summary.reading.contains("↑") == above &&
                  summary.detail.contains("25%") == above, "RAM explanation uses the raw reading")
        }
        pair.setVisibleLimit(1)
        check(pair.hiddenAbove(.ram) == above && pair.hiddenHelp(.ram).contains("25%") == above,
              "hidden warning uses the individual RAM threshold")
        check(!pair.hiddenAbove(.cpu) && cap.sizeCeiling(.cpu) == 400, "CPU warning and cap unchanged")
    }
    print("PASS L15 RAM targets at every MiB on 15 capacities, mixed species, stable slots and warnings")
}

func testSettledMemory(_ art: Artwork) {
    let capacity = Capacity(physicalMemoryBytes: 16 << 30, activeLogicalCPUs: 8)
    func sample(_ values: [Int?], time: Double, partial: Bool = false, failed: Bool = false) -> Snapshot {
        let pets = values.enumerated().map { i, mib in
            Session(id: ProcessID(pid: Int32(i+1), start: 1), agent: .codex, name: "pet", suffix: "",
                    tint: .sky, state: .neutral, readings: Readings(ramBytes: mib.map { UInt64($0) << 20 },
                    cpuPercent: 0, partialRAM: partial), processes: [])
        }
        return Snapshot(capacity: capacity, sessions: pets,
                        sampledAt: Date(timeIntervalSinceReferenceDate: time), scanFailed: failed)
    }
    func width(_ mib: Int) -> Double {
        capacity.width(Double(mib)/1024, metric: .ram, base: 63.5)
    }
    for labels in [true, false] {
        var sizing = PanelSizing()
        let original = [265, 225, 512], changed = [200, 288, 640]
        let initial = sizing.layout(sample(original, time: 0), art: art, showsLabels: labels)
        for t in 1...605 {
            let values = t <= 600 ? changed : original
            let s = sample(values, time: Double(t))
            let g = sizing.layout(s, art: art, showsLabels: labels)
            let expected = (5...604).contains(t) ? changed : original
            var fixed = initial
            for i in values.indices {
                let summary = PetSummary(s.visible[i], in: s, metric: .ram, single: false)
                check(summary.reading == "\(values[i]) MiB", "numeric label follows the current poll")
                fixed.cells[i].width = width(expected[i])
            }
            check(g == fixed, "only the artwork corrects once on sample five and again on return")
            check(initial.duration(to: g, reduced: true) == 0, "Reduce Motion applies to corrections")
        }
        let burst = sizing.layout(sample([150, 375, 900], time: 606), art: art, showsLabels: labels)
        check(burst.cells.map { Double($0.width) } == [150, 375, 900].map(width), "normal RAM resize is immediate")
    }
    print("PASS L15 three clouds, 600 polls, immediate labels, correction, return and large resize")

    var pending = PanelSizing()
    let base = pending.layout(sample([225], time: 0), art: art)
    for t in 1...4 {
        let s = sample([288], time: Double(t))
        for _ in 0..<12 {
            check(pending.layout(s, art: art) == base, "redrawing the same sample cannot count twice")
        }
    }
    func freshSequence(_ start: PanelSizing, at time: Double) {
        var sizing = start
        for i in 0..<5 {
            let g = sizing.layout(sample([288], time: time + Double(i)), art: art)
            check(g.cells[0].width == width(i == 4 ? 288 : 225), "five fresh complete samples required")
        }
    }
    for incomplete in [sample([nil], time: 5), sample([288], time: 5, partial: true),
                       sample([288], time: 5, failed: true), sample([240], time: 5)] {
        var sizing = pending
        check(sizing.layout(incomplete, art: art) == base, "unusable or negligible change interrupts settling")
        freshSequence(sizing, at: 6)
    }
    freshSequence(pending, at: 7)  // Exactly three seconds since the last sample.
    freshSequence(pending, at: 2)
    var wake = pending
    wake.didWake()
    freshSequence(wake, at: 5)
    var settled = pending
    let corrected = settled.layout(sample([288], time: 5), art: art)
    check(corrected.cells[0].width == width(288), "stable target becomes visible")
    check(settled.layout(sample([nil], time: 6), art: art) == corrected, "missing data holds the correction")
    let cpu = settled.layout(sample([288], time: 7), art: art, metric: .cpu)
    check(cpu.cells[0].width == capacity.width(0, metric: .cpu, base: 63.5), "CPU artwork stays independent")
    check(settled.layout(sample([288], time: 7), art: art) == corrected, "switching back preserves the correction")
    // 305 MiB clears 1 pt from the layout anchor but only 0.22 pt from the corrected artwork.
    let drift = settled.layout(sample([305], time: 8), art: art)
    check(drift.cells[0].width == width(305), "ordinary drift clears the prior artwork correction immediately")
    _ = pending.layout(sample([], time: 5), art: art)
    check(pending.layout(sample([288], time: 6), art: art).cells[0].width == width(288),
          "a departed session leaves no size history")

    var noise = PanelSizing()
    _ = noise.layout(sample([225], time: 0), art: art)
    for t in 1...20 {
        let value = t.isMultiple(of: 2) ? 288 : 266
        check(noise.layout(sample([value], time: Double(t)), art: art) == base,
              "alternating sub-point readings never qualify")
    }
    for (i, value) in [270, 277, 284, 284, 284, 284, 286].enumerated() {
        let g = noise.layout(sample([value], time: Double(i + 21)), art: art)
        check(g.cells[0].width == width(i == 6 ? 286 : 225), "compare to the first candidate and apply the latest")
    }
    print("PASS L15 distinct polls, gaps, wake, noise, unavailable RAM, CPU switch and drift")
}

func testRAMSilhouettes(_ art: Artwork) {
    // Count the visible artwork, discounting transparent gaps around the
    // crab's limbs. Equal canvas widths alone do not measure visual weight.
    func fill(_ sprite: Artwork.Sprite) -> Double {
        let image = sprite.image, w = image.width, h = image.height
        let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                space: nil, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.alphaOnly.rawValue))!
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let alpha = context.data!.assumingMemoryBound(to: UInt8.self)
        let total = UnsafeBufferPointer(start: alpha, count: w * h).reduce(0) { $0 + Int($1) }
        return Double(total) / (255 * Double(w * w))
    }
    let capacity = Capacity(physicalMemoryBytes: 16 << 30, activeLogicalCPUs: 8)
    let readings: [(Agent, UInt64)] = [(.codex, 200), (.claude, 500), (.codex, 100), (.codex, 500)]
    var smallestCrab = Double.infinity, largestCloud = 0.0
    for state in [Activity.active, .quiet] {
        for tint in Tint.allCases {
            let cloud = art.sprite(.cloud, tint, state), crab = art.sprite(.crab, tint, state)
            let crabFill = fill(crab), cloudFill = fill(cloud)
            smallestCrab = min(smallestCrab, crabFill)
            largestCloud = max(largestCloud, cloudFill)
            check(abs(cloudFill * pow(cloud.base, 2) / (crabFill * pow(crab.base, 2)) - 1) < 0.03,
                  "similar visible area at equal readings")
        }
        let heavy = capacity.width(1.6, metric: .ram, base: 68)
        let medium = capacity.width(417.0 / 1024, metric: .ram, base: 63.5)
        let tall = heavy / art.sprite(.crab, .sky, state).aspect
        let short = medium / art.sprite(.cloud, .mint, state).aspect
        check(tall - short >= 10 && heavy * heavy * smallestCrab > 1.60 * medium * medium * largestCloud,
              "1.6 GiB auditor reads larger than the 417 MiB ChatGPT cloud")
        let pets = readings.enumerated().map { index, reading in
            Session(id: ProcessID(pid: Int32(index + 1), start: 1), agent: reading.0, name: "pet", suffix: "",
                    tint: Tint.allCases[index], state: state,
                    readings: Readings(ramBytes: reading.1 << 20, cpuPercent: 0), processes: [])
        }
        let sample = Snapshot(capacity: capacity, sessions: pets)
        for labels in [true, false] {
            let layout = sample.layout(art: art, showsLabels: labels)
            let widths = layout.cells.map(\.width)
            let cloud = art.sprite(.cloud, .sky, state), crab = art.sprite(.crab, .coral, state)
            check(widths[1] / crab.aspect - widths[0] / cloud.aspect >= 9,
                  "500 MiB crab is visibly taller than a 200 MiB cloud")
            check(widths[1] * widths[1] * smallestCrab >= 1.6 * widths[0] * widths[0] * largestCloud,
                  "500 MiB crab has more visible area across tints and poses")
            check(widths[3] >= 1.6 * widths[2], "500 MiB cloud is at least 60% wider than a 100 MiB cloud")
        }
    }
    print("PASS 100/200/500 MiB comparisons, height and visible area across ten tints and both poses")
}
