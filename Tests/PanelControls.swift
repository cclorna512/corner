import SwiftUI

func testPanelAppearance() {
    let themes = PanelThemes.project()
    check(themes.choices == [.glass, .pearlLight, .pearlDark, .meadow], "four bundled choices in menu order")
    let missing = PanelThemes(resources: nil)
    check(missing.choices == [.glass] && missing[.pearlDark].fixedScheme == nil &&
          !missing[.meadow].isMeadow, "missing artwork falls back to Glass")
    let suite = "corner-test-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    func launch(_ arguments: [String] = [], dark: Bool = false) -> PanelAppearance {
        PanelAppearance.launch(arguments: arguments, defaults: defaults, systemDark: dark)
    }
    check(launch() == .glass && defaults.string(forKey: PanelAppearance.key) == nil, "first launch")
    defaults.set("unknown", forKey: PanelAppearance.key)
    check(launch() == .glass, "invalid preference")
    for dark in [false, true] {
        defaults.set("pearl", forKey: PanelAppearance.key)
        let pinned: PanelAppearance = dark ? .pearlDark : .pearlLight
        check(launch(["--meadow"], dark: dark) == .meadow && launch(dark: !dark) == pinned,
              "freeze the old Pearl preference once, even during a preview")
        check(defaults.string(forKey: PanelAppearance.key) == pinned.rawValue, "persist former automatic choice")
    }
    for style in themes.choices {
        defaults.set(style.rawValue, forKey: PanelAppearance.key)
        check(launch(["--demo"]) == style && launch(dark: true) == style,
              "restore appearance on ordinary launch")
    }
    defaults.set("glass", forKey: PanelAppearance.key)
    for (flag, style) in [("--pearl", PanelAppearance.pearlLight), ("--pearl-light", .pearlLight),
                          ("--pearl-dark", .pearlDark), ("--meadow", .meadow)] {
        check(launch([flag], dark: true) == style && launch() == .glass, "one-run preview")
    }
    check(themes[.glass].fixedScheme == nil &&
          themes[.pearlDark].fixedScheme == .dark && themes[.pearlLight].fixedScheme == .light &&
          themes[.meadow].fixedScheme == .light, "only Glass follows the Mac")
    check(PanelSurface.meadowOpacity(strength: 0, reduced: false) <
          PanelSurface.meadowOpacity(strength: 1, reduced: false) &&
          PanelSurface.meadowOpacity(strength: 0, reduced: true) == 1, "Meadow opacity and Reduce Transparency")
    print("PASS four appearances, one-time Pearl migration, preview flags, transparency and artwork fallback")
}

func testVisibleLimit(_ example: Example, art: Artwork) {
    let all = example.snapshot(count: 12)
    let ids = all.sessions.map(\.id)
    for limit in 1...Snapshot.sessionLimit {
        var empty = example.snapshot(count: 0)
        empty.setVisibleLimit(limit)
        var panel = all.keepingOrder(of: empty)
        check(panel.visible.map(\.id) == Array(ids.prefix(limit)) && panel.hiddenCount == 12 - limit,
              "limit also applies to first discovery")
        panel.setHidden(true, for: ids[0])
        let shown = Array(ids.dropFirst().prefix(limit))
        check(panel.visible.map(\.id) == shown && panel.manuallyHidden == [ids[0]], "promote to chosen limit")
        let last = ids.last!
        panel.setHidden(false, for: last)
        check(panel.visible.last?.id == last && panel.hidden.contains { $0.id == shown.last! },
              "showing a waiting session at capacity replaces the last spot")
        let refresh = all.keepingOrder(of: panel)
        check(refresh.visible.map(\.id) == panel.visible.map(\.id) && refresh.visibleLimit == limit &&
              refresh.total.ramBytes == all.total.ramBytes && refresh.total.cpuPercent == all.total.cpuPercent,
              "order, limit and combined totals survive polls")
        let grid = refresh.layout(art: art)
        check(grid.overflowRect != nil && grid.count == limit, "chip opens at every configured limit")
        let order = panel.sessions.map(\.id)
        panel.setVisibleLimit(1)
        panel.setVisibleLimit(10)
        check(panel.manuallyHidden == [ids[0]] && panel.sessions.map(\.id) == order &&
              Set(panel.visible.compactMap(\.tint)).count == 10, "raising limit retains manual choices and distinct colors")
    }
    var clamped = all
    clamped.setVisibleLimit(-1)
    check(clamped.visible.count == 1, "minimum one automatic position")
    clamped.setVisibleLimit(30)
    check(clamped.visible.count == 10, "cap at the ten available colors")
    print("PASS all ten limits, first discovery, manual and waiting sessions, restoration, refresh and totals")
}

func testBalancedPanels(_ example: Example, art: Artwork) {
    let source = example.snapshot(count: 7)
    func fixture(_ mask: Int, longNames: Bool = false) -> [Session] {
        source.sessions.enumerated().map { i, pet in
            let big = mask & (1 << i) != 0
            let name = longNames && i == mask % 6 ? "project-with-a-long-name" : "pet"
            let usage = Readings(ramBytes: (big ? 825 : 22) << 20, cpuPercent: big ? 75 : 0.2)
            return Session(id: pet.id, agent: i.isMultiple(of: 2) ? .claude : .codex,
                           name: name, suffix: "", tint: pet.tint, state: .quiet, readings: usage, processes: [])
        }
    }
    var fits = 0
    for mask in 0..<64 {
        let pets = fixture(mask, longNames: mask.isMultiple(of: 3))
        for count in [6, 7] {
            var sample = Snapshot(capacity: source.capacity, sessions: Array(pets.prefix(count)))
            for demo in [true, false] {
                for labels in [true, false] {
                    for metric in Metric.allCases {
                        var sizing = PanelSizing()
                        func fit(_ limit: Int) -> PanelLayout {
                            sample.setVisibleLimit(limit)
                            return sizing.layout(sample, art: art, metric: metric, showsLabels: labels, demo: demo)
                        }
                        let five = fit(5), six = fit(6)
                        check(five.panelSize.width <= six.panelSize.width && five.panelSize.height <= six.panelSize.height,
                              "a sixth pet cannot make a fresh fit smaller")
                        check(five.cells.map(\.width) == Array(six.cells.prefix(5).map(\.width)),
                              "fitting the chip does not change pet sizes")
                        check(fit(5) == five && fit(6) == six, "limit changes are reversible")
                        fits += 1
                    }
                }
            }
        }
    }
    // Compare the visible artwork, including the case where both smaller
    // pets are on the same side. The two rows still share one set of columns.
    var balanced = 0
    for mask in 0..<32 {
        let pets = fixture(mask % 16, longNames: mask >= 16)
        let mirrored = [pets[1], pets[0], pets[3], pets[2], pets[4]]
        for count in [4, 5] {
            for labels in [true, false] {
                for metric in Metric.allCases {
                    func layout(_ items: [Session], start: Metric) -> PanelLayout {
                        var sample = Snapshot(capacity: source.capacity, sessions: Array(items.prefix(count)))
                        sample.setVisibleLimit(4)
                        var sizing = PanelSizing()
                        let grid = sizing.layout(sample, art: art, metric: start, showsLabels: labels)
                        let next = sizing.layout(sample, art: art, metric: start == .cpu ? .ram : .cpu, showsLabels: labels)
                        check(!grid.movesCells(to: next), "centering stays fixed on metric switches")
                        return grid
                    }
                    let grid = layout(pets, start: metric), mirror = layout(mirrored, start: metric)
                    let alternate = layout(pets, start: metric == .cpu ? .ram : .cpu)
                    check(!grid.movesCells(to: alternate), "centers independent of the initial metric")
                    func margin(_ i: Int) -> CGFloat {
                        let cell = grid.cells[i]
                        let x = i.isMultiple(of: 2) ? cell.frame.midX : grid.size.width - cell.frame.midX
                        return x - (cell.width + alternate.cells[i].width) / 4
                    }
                    let difference = (margin(0) + margin(2) - margin(1) - margin(3)) / 2
                    check(abs(difference) <= 1.01, "artwork margins \(difference), mask \(mask), \(count), \(labels), \(metric)")
                    for i in grid.cells.indices {
                        check(abs(grid.center(i).x + mirror.center(i ^ 1).x - grid.size.width) < 0.01,
                              "mirrored columns have mirrored centers")
                        check(grid.center(i).x == grid.center(i ^ 2).x, "paired rows keep the same targets")
                    }
                    balanced += 1
                }
            }
        }
    }
    let opposed = source.sessions.prefix(4).enumerated().map { i, pet in
        let left = i.isMultiple(of: 2)
        return Session(id: pet.id, agent: left ? .claude : .codex, name: ["web","api","tests","docs"][i],
                       suffix: "", tint: nil, state: left ? .quiet : .active,
                       readings: Readings(ramBytes: (left ? 500 : i == 1 ? 60 : 85) << 20, cpuPercent: left ? 0 : 80),
                       processes: [])
    }
    let mixed = Snapshot(capacity: Capacity(physicalMemoryBytes: 16 << 30, activeLogicalCPUs: 8), sessions: opposed)
    for metric in Metric.allCases {
        let grid = mixed.layout(art: art, metric: metric)
        check(grid.center(0).x == 75.5 && grid.center(1).x == 187, "moderate opposing loads share centers")
        let left = grid.center(0).x - (grid.cells[0].width + grid.cells[2].width) / 4
        let right = grid.size.width - grid.center(1).x - (grid.cells[1].width + grid.cells[3].width) / 4
        check(abs(left - right) <= 20, "halve the 38-point difference in mean artwork margins")
    }
    print("PASS \(fits) five/six fits and \(balanced) mirrored four-pet panels with fixed metric targets")
}

func testMachineReadings() {
    let cap = Capacity(physicalMemoryBytes: 16 << 30, activeLogicalCPUs: 8)
    var monitor = MachineMonitor()
    var counters = ACMachine()
    counters.pageSize = 16384
    counters.anonymous = 10 * 65536
    counters.purgeable = 32768
    counters.wired = 2 * 65536
    counters.compressed = 65536
    counters.hasMemory = true
    counters.hasCPU = true
    counters.user = .max - 1
    let first = monitor.sample(counters, capacity: cap, woke: false)
    check(first.ramBytes == 25 << 29 && first.cpuPercent == nil, "physical memory and no first CPU delta")
    counters.user = 1
    counters.system = 1
    counters.nice = 1
    counters.idle = 15
    let next = monitor.sample(counters, capacity: cap, woke: false)
    check(next.cpuPercent == 200, "two full cores including nice ticks and an independent counter wrap")
    let pet = Session(id: ProcessID(pid: 42, start: 1), agent: .claude, name: "test", suffix: "", tint: .coral,
                      state: .quiet, readings: Readings(ramBytes: 1331 << 20, cpuPercent: 12), processes: [])
    var panel = Snapshot(capacity: cap, sessions: [pet])
    panel.machine = next
    check(Format.reading(panel.total, metric: .ram) == "1.3 GiB" && panel.machineAmount(.ram) == "12.5 GiB" &&
          panel.capacityAmount(.ram) == "16 GiB" && panel.machineAmount(.cpu) == "200%" &&
          panel.capacityAmount(.cpu) == "800%" && panel.totalHelp(.cpu).contains("one logical CPU"),
          "separate agent, Mac and capacity values in common units")
    check(monitor.sample(counters, capacity: cap, woke: false).cpuPercent == nil, "no elapsed ticks")
    counters.idle += 80
    check(monitor.sample(counters, capacity: cap, woke: false).cpuPercent == 0, "genuine idle interval")
    counters.system += 80
    check(monitor.sample(counters, capacity: cap, woke: true).cpuPercent == nil, "wake replaces baseline")
    counters.hasCPU = false
    counters.hasMemory = false
    let failed = monitor.sample(counters, capacity: cap, woke: false)
    check(failed.cpuPercent == nil && failed.ramBytes == nil, "independent unavailable readings")
    counters.hasCPU = true
    counters.hasMemory = true
    counters.anonymous = 1
    counters.idle += 1
    let reset = monitor.sample(counters, capacity: cap, woke: false)
    check(reset.cpuPercent == nil && reset.ramBytes == nil, "fresh baseline and impossible memory counter")
    print("PASS Mac totals, first sample, counter wrap, wake, errors and agent / Mac / capacity formatting")
}

func testPanelResize(_ example: Example, art: Artwork) {
    let screen = CGRect(x: -1920, y: 30, width: 1920, height: 1020)
    var cases = 0
    for limit in 1...10 {
        for labels in [true, false] {
            var sample = example.snapshot(count: 12)
            sample.setVisibleLimit(limit)
            let base = sample.layout(art: art, showsLabels: labels).panelSize
            let original = CGRect(x: -1300, y: 365, width: base.width, height: base.height)
            for corner in PanelCorner.allCases {
                let pointer = CGPoint(x: corner.left ? original.minX : original.maxX,
                                      y: corner.top ? original.maxY : original.minY)
                let gesture = PanelResize(corner: corner, original: original, pointer: pointer, base: base,
                                          scale: 1, screen: screen)
                check(gesture.update(at: pointer).frame == original, "pressing a corner does not move the window")
                for requested: CGFloat in [-2, 0.85, 0.95, 1, 1.2, 1.75, 4] {
                    let next = gesture.update(at: CGPoint(
                        x: pointer.x + (requested - 1) * base.width * (corner.left ? -1 : 1),
                        y: pointer.y + (requested - 1) * base.height * (corner.top ? 1 : -1)))
                    check(abs(next.scale - PanelResize.bounded(requested)) < 0.0001, "clamp proportionally")
                    check(screen.contains(next.frame), "bounded by secondary display")
                    check((corner.left ? next.frame.maxX == original.maxX : next.frame.minX == original.minX) &&
                          (corner.top ? next.frame.minY == original.minY : next.frame.maxY == original.maxY),
                          "opposite corner stays still")
                    check(abs(next.frame.width - next.scale * base.width) <= 0.501 &&
                          abs(next.frame.height - next.scale * base.height) <= 0.501, "rounding stays within half a point")
                    cases += 1
                }
            }
            let pinned = CGRect(x: screen.maxX - base.width - 8, y: screen.minY + 8, width: base.width, height: base.height)
            let tight = PanelResize(corner: .bottomRight, original: pinned, pointer: .zero, base: base,
                                    scale: 1, screen: screen)
            let grown = tight.update(at: CGPoint(x: 1500, y: -1500))
            check(screen.contains(grown.frame) && grown.scale >= 1 && grown.scale < 1.1, "stop at the screen edge")
        }
    }
    let edge = CGRect(x: 828, y: 0, width: 452, height: 306)
    let flush = PanelResize(corner: .bottomRight, original: edge, pointer: .zero,
                            base: CGSize(width: 258, height: 175), scale: 1.75,
                            screen: CGRect(x: 0, y: 0, width: 1280, height: 800))
    let pull = flush.update(at: CGPoint(x: 1, y: -1))
    check(pull.frame == edge && pull.scale == 1.75, "outward pull on a flush rounded corner cannot shrink")
    check(PanelResize.bounded(.nan) == 1 && PanelResize.bounded(0.1) == 0.85 &&
          PanelResize.bounded(8) == 1.75, "sanitize saved scale")
    print("PASS \(cases) proportional resize paths, all four anchors, negative screen coordinates and limits")
}

func testPanelReadouts(_ example: Example, art: Artwork) {
    var lines = 0
    for count in 1...12 {
        for limit in 0...10 {
            var sample = example.snapshot(count: count)
            if limit == 0 {
                for pet in sample.visible + sample.hidden { sample.setHidden(true, for: pet.id) }
            } else { sample.setVisibleLimit(limit) }
            for demo in [true, false] {
                for labels in [true, false] {
                    let ram = sample.layout(art: art, showsLabels: labels, demo: demo)
                    let cpu = sample.layout(art: art, metric: .cpu, showsLabels: labels, demo: demo)
                    check(ram.totalSpace >= 116 && cpu.totalSpace == ram.totalSpace && ram.controlsStart == cpu.controlsStart,
                          "one reserved line stays clear of controls and overflow")
                    lines += 1
                }
            }
        }
    }
    let session = example.sessions[0].session
    func summary(_ metric: Metric, _ load: Double, _ bytes: UInt64, _ state: Activity = .quiet) -> PetSummary {
        let pet = Session(id: session.id, agent: session.agent, name: session.name, suffix: "", tint: .sky, state: state,
                          readings: Readings(ramBytes: bytes, cpuPercent: load), processes: [])
        let snapshot = Snapshot(capacity: example.snapshot().capacity, sessions: [pet])
        return PetSummary(pet, in: snapshot, metric: metric, single: false)
    }
    let first = summary(.ram, 0, 28 << 20)
    check(first == summary(.ram, 1, (28 << 20) + 16), "invisible counter changes leave the grid alone")
    check(first != summary(.ram, 0, 29 << 20) && first != summary(.ram, 0, 28 << 20, .active) &&
          summary(.cpu, 1, 1) != summary(.cpu, 1.1, 1), "readable changes and activity refresh the pet")
    print("PASS \(lines) single-line header reservations in both metrics and visible pet changes")
}

private func testObservedCPUWarnings(_ art: Artwork) {
    let capacity = Capacity(physicalMemoryBytes: 16 << 30, activeLogicalCPUs: 2)
    func session(_ pid: Int32, _ readings: Readings) -> Session {
        Session(id: ProcessID(pid: pid, start: 5), agent: .codex, name: "work", suffix: "", tint: .sky,
                state: .quiet, readings: readings, processes: [])
    }
    let other = session(2, Readings(ramBytes: 1, cpuPercent: 0))
    // Same displayed total in every case. The warning boundary must remain
    // strict even when one extra tick makes no visible change to the digits.
    for observed in [0.0, 93.75, 100, 100 + 1.0 / 240_000, 101.25] {
        let rate = Readings(ramBytes: 5 << 30, cpuPercent: 106.25, partialCPU: true,
                            uncertainCPU: 106.25 - observed, issues: [.timing, .recovered])
        let pet = session(1, rate)
        let warn = observed > 100
        var solo = Snapshot(capacity: capacity, sessions: [pet])
        solo.machine = MachineUsage(ramBytes: 6 << 30, cpuPercent: 100)
        let label = Format.reading(rate, metric: .cpu)
        check(label.hasPrefix("≈") && label.hasSuffix("*") && solo.agentAmount(.cpu) == label &&
              rate.cpuPercent == 106.25 && solo.exceedsMacCPU == (observed > 100.05),
              "L05 preserve the full approximate total but compare observed CPU with the Mac at display precision")
        for single in [false, true] {
            let summary = PetSummary(pet, in: solo, metric: .cpu, single: single)
            check(summary.above == warn && summary.reading == label + (warn ? " ↑" : "") &&
                  summary.detail.contains(Format.sizeWarning(.cpu)) == warn &&
                  summary.detail.contains("CPU observed") && summary.detail.contains("timing uncertain"),
                  "L05 only observed CPU can trigger a pet warning")
            let ram = PetSummary(pet, in: solo, metric: .ram, single: single)
            check(ram.above && ram.reading.hasSuffix("↑") && !ram.detail.contains(Issue.recovered.rawValue),
                  "L05 RAM warnings are independent of interrupted CPU readings")
        }
        var pair = Snapshot(capacity: capacity, sessions: [other, pet])
        for manual in [false, true] {
            if manual { pair.setHidden(true, for: pet.id) }
            else { pair.setVisibleLimit(1) }
            let panel = PanelReadout(pair, layout: pair.layout(art: art, metric: .cpu))
            check(pair.hiddenAbove(.cpu) == warn && panel.hiddenAmount == label + (warn ? " ↑" : "") &&
                  panel.hiddenHelp?.contains(Format.sizeWarning(.cpu)) == warn && pair.hiddenAbove(.ram),
                  "L05 hidden warning uses observed CPU for both overflow and manual hiding")
        }
        check(Format.inspectorWarning(rate).contains("gap") && Format.explanation(rate).contains("Only observed CPU"),
              "L06 explain uncertain recovery in the inspector and help")
    }
    let large = Readings(ramBytes: 5 << 30, cpuPercent: 1111.1, partialCPU: true,
                         uncertainCPU: 412.1, issues: [.timing, .recovered])
    var shared = Snapshot(capacity: Capacity(physicalMemoryBytes: 32 << 30, activeLogicalCPUs: 12),
                          sessions: [session(1, large), other])
    shared.setVisibleLimit(1)
    let summary = PanelReadout(shared, layout: shared.layout(art: art, metric: .cpu)).pets[0]
    check(summary.separateTotal == "≈1,111.1%*" && summary.reading == "≈1,111.1%* ↑" &&
          summary.detail.contains("699% CPU observed"), "L89 preserve all marks when confirmed CPU alone is high")
    let caption = PetCaption(name: "", suffix: "", reading: summary.reading, estimate: nil, above: true, width: 68)
    check(caption.fittedReading(narrow: true) == "≈1,111.1%*\u{2009}↑" &&
          caption.fittedReading(narrow: false) == summary.reading, "L79 fit the arrow during growth and drag")
    let excluded = Readings(ramBytes: 1, cpuPercent: 0, partialCPU: true, unplacedCPUSeconds: 0.5, issues: [.recovered])
    check(Format.reading(excluded, metric: .cpu) == "0%*" && Format.inspectorWarning(excluded).contains("0.5 CPU s") &&
          !Format.explanation(excluded).contains(Issue.recovered.rawValue),
          "L06 excluded work is reported separately from the displayed rate")
    for (seconds, text) in [(0.0004, "<0.001"), (0.001, "0.001"), (0.041, "0.041"),
                            (0.187, "0.187"), (0.250, "0.25"), (1.0, "1")] {
        var gap = excluded
        gap.unplacedCPUSeconds = seconds
        let amount = "Excluded \(text) CPU s"
        check(Format.inspectorWarning(gap).contains(amount) && Format.explanation(gap).contains(amount)
              && Format.reading(gap, metric: .cpu) == "0%*",
              "L06 short excluded amounts retain millisecond precision in both explanations")
    }
    var mixed = large
    mixed.unplacedCPUSeconds = 5.125
    let note = Format.inspectorWarning(mixed)
    let reasons = Format.explanationLines(mixed)
    check(note.contains("5.1 CPU s") && note.contains("412.1%") && !note.contains("699%") &&
          reasons.contains("699% CPU observed · 412.1% timing uncertain.") &&
          reasons.contains("Excluded 5.1 CPU s with unknown timing.") &&
          reasons.joined(separator: " ") == Format.explanation(mixed),
          "L06 the inspector distinguishes excluded seconds from the approximate part of the displayed rate")
    print("PASS L05 and L06 observed CPU warnings on pets, hidden sessions and Mac comparisons")
}

private func testReadoutExplanations() {
    let capacity = Capacity(physicalMemoryBytes: 16 << 30, activeLogicalCPUs: 8)
    func pet(_ pid: Int32, _ readings: Readings) -> Session {
        Session(id: ProcessID(pid: pid, start: 1), agent: .codex, name: "build", suffix: "",
                state: .quiet, readings: readings, processes: [])
    }
    // The two exact decimal ties in L98 fail in opposite directions. The
    // observed component still controls the warning when the total is higher.
    for (observed, mac, expected) in [(25.05, 25.0, false), (6.3, 6.25, true),
                                      (25.049, 25, false), (25.051, 25, true),
                                      (0.09, 0, false), (0.09, 0.01, false),
                                      (0.1, 0.09, true), (0.1, 0, true)] {
        for late in observed < 1 ? [0.0] : [0.0, 12.5] {
            let item = pet(1, Readings(ramBytes: 1, cpuPercent: observed + late, uncertainCPU: late))
            var sample = Snapshot(capacity: capacity, sessions: [item])
            sample.machine = MachineUsage(cpuPercent: mac)
            let summary = PetSummary(item, in: sample, metric: .cpu, single: true)
            check(sample.exceedsMacCPU == expected && summary.exceedsMac == expected &&
                  sample.agentAmount(.cpu).hasPrefix("≈") == (expected || late > 0) &&
                  summary.detail.contains("different time windows") == expected &&
                  summary.detail.contains("only when it includes") == (!expected && late > 0),
                  "L98 compare what the Mac and observed CPU actually display, including tiny readings")
        }
    }
    let peer = pet(2, Readings(ramBytes: 1, cpuPercent: 0))
    for metric in Metric.allCases {
        let data = Readings(ramBytes: 90 << 20, cpuPercent: 80, partialRAM: metric == .ram,
                            partialCPU: metric == .cpu, issues: [.unreadable])
        let item = pet(1, data)
        let other: Metric = metric == .cpu ? .ram : .cpu
        let note = Format.panelExplanation(data, metric: metric)
        check(Format.reading(data, metric: metric).hasSuffix("*") && note.hasPrefix(Format.partialNote) &&
              note.contains(Issue.unreadable.rawValue) && Format.inspectorWarning(data) == note &&
              !Format.panelExplanation(data, metric: other).contains(Format.partialNote),
              "L99 give an incomplete value one explanation, specific to the selected metric")
        var panel = Snapshot(capacity: capacity, sessions: [peer, item])
        for single in [false, true] {
            check(PetSummary(item, in: panel, metric: metric, single: single).detail.contains(note),
                  "L99 explain a partial reading on a visible pet and in the combined amount")
        }
        panel.setVisibleLimit(1)
        for manual in [false, true] {
            if manual { panel.setHidden(true, for: item.id) }
            check(panel.hidden.first?.id == item.id && panel.hiddenHelp(metric).contains(note) &&
                  panel.totalHelp(metric).contains(note), "L99 waiting and manually hidden readings use the same note")
        }
    }
    let interrupted = Readings(ramBytes: 1, cpuPercent: 35, partialCPU: true, unplacedCPUSeconds: 0.8,
                               issues: [.waiting, .shortfall, .startup])
    let full = Format.explanation(interrupted)
    check(full.hasPrefix("* Incomplete reading.") && full.filter { $0 == "*" }.count == 1 &&
          full.contains(Issue.startup.rawValue) && full.contains(Issue.waiting.rawValue) &&
          full.contains(Issue.shortfall.rawValue) && Format.inspectorWarning(interrupted).contains("0.8 CPU s") &&
          Format.panelExplanation(interrupted, metric: .ram).isEmpty,
          "L99 one asterisk explains a combined CPU interruption without a warning on complete RAM")
    print("PASS L98 displayed CPU comparisons and L99 per-metric partial explanations")
}

// L202. Check the actual string used by the pill. The host and inspector
// must keep their own reading even when the panel total is incomplete.
private func testCompactTotal(_ art: Artwork) {
    let capacity = Capacity(physicalMemoryBytes: 16 << 30, activeLogicalCPUs: 8)
    func pet(_ pid: Int32, _ readings: Readings) -> Session {
        Session(id: ProcessID(pid: pid, start: 5), agent: .codex, name: "work", suffix: "",
                tint: .sky, state: .quiet, readings: readings, processes: [])
    }
    let host = pet(3, Readings(ramBytes: 3 << 20, cpuPercent: 0.3))
    let peer = pet(8, Readings(ramBytes: 8 << 20, cpuPercent: 28))
    let high = pet(4, Readings(ramBytes: 5 << 30, cpuPercent: 580.1))
    let unavailable = pet(5, Readings(ramBytes: nil, cpuPercent: nil, partialRAM: true, partialCPU: true))
    for labels in [false, true] {
        for metric in Metric.allCases {
            func panel(_ snapshot: Snapshot) -> PanelReadout {
                PanelReadout(snapshot, layout: snapshot.layout(art: art, metric: metric, showsLabels: labels))
            }
            let clean = metric == .cpu ? "0.3%" : "3 MiB"
            let partial = panel(Snapshot(capacity: capacity, sessions: [host], pendingHandoff: true)).pets[0]
            check(partial.reading == clean && partial.compactAmount == clean + "*" && partial.separateTotal == nil,
                  "L202 show incomplete total in place of the complete host amount")
            let busy = panel(Snapshot(capacity: capacity, sessions: [high], pendingHandoff: true)).pets[0]
            check(busy.compactAmount == (metric == .cpu ? "580.1%* ↑" : "5.0 GiB* ↑"),
                  "L202 preserve the high-usage arrow after the asterisk")
            let absent = panel(Snapshot(capacity: capacity, sessions: [unavailable], pendingHandoff: true)).pets[0]
            check(absent.compactAmount == "—", "L202 no invented subtotal")
            let exited = panel(Snapshot(capacity: capacity, sessions: [host])).pets[0]
            check(exited.compactAmount == clean, "L202 clear immediately on confirmed exit")
            var pair = Snapshot(capacity: capacity, sessions: [host, peer], pendingHandoff: true)
            let amount = metric == .cpu ? "28.3%*" : "11 MiB*"
            check(panel(pair).totals.amount == amount && panel(pair).pets[0].reading == clean,
                  "L202 separate header retains the warning")
            pair.setVisibleLimit(1)
            let limited = panel(pair).pets[0]
            check(limited.separateTotal == amount && limited.compactAmount == amount && limited.reading == clean,
                  "L202 hidden peer still contributes to the separate total")
        }
    }
    print("PASS L202 compact CPU and RAM warnings, arrows, missing data and separate totals")
}

func testPanelReadout(_ art: Artwork) {
    testCompactTotal(art)
    testObservedCPUWarnings(art)
    testReadoutExplanations()
    let direct = Readings(ramBytes: 1, cpuPercent: 95.6, partialRAM: true, partialCPU: true,
                          issues: [.unreadable, .directOnly])
    let timing = Readings(ramBytes: 1, cpuPercent: 1126.2, partialRAM: true, partialCPU: true,
                          uncertainCPU: 38.9, issues: [.unreadable, .timing])
    check(Format.inspectorWarning(direct).contains(Issue.directOnly.rawValue) &&
          Format.inspectorWarning(timing).contains("38.9%") &&
          Format.explanation(timing).contains(Issue.unreadable.rawValue),
          "L63 concise warning retains the full diagnostic in help")
    let capacity = Capacity(physicalMemoryBytes: 16 << 30, activeLogicalCPUs: 8)
    func pet(_ pid: Int32, _ cpu: Double?, name: String, command: String = "shell", extra: UInt64 = 0) -> Session {
        let lines = ["clang", "swift", "node", command].enumerated().map { i, task in
            ProcessLine(name: task, pid: 200+Int32(i), ramBytes: UInt64(40-i*10) << 20, cpuPercent: 0)
        }
        return Session(id: ProcessID(pid: pid, start: 5), agent: .claude, name: name, suffix: "",
                       tint: pid == 2 ? .sky : .coral, state: .quiet,
                       readings: Readings(ramBytes: (100 << 20) + extra, cpuPercent: cpu, partialCPU: cpu == nil),
                       processes: lines)
    }
    let other = pet(3,9,name:"corner")
    var ambiguous = Readings(ramBytes: 512, cpuPercent: 1, issues: [.unmatched])
    let matchOnly = Format.inspectorWarning(ambiguous)
    let example = pet(2, 1, name: "project", command: "docker")
    let local = Session(id: example.id, agent: .codex, name: example.name, suffix: "",
                        tint: .sky, state: .quiet, readings: ambiguous, processes: example.processes)
    let single = Snapshot(capacity: capacity, sessions: [local])
    let detail = PetSummary(local, in: single, metric: .ram, single: true).detail
    ambiguous.partialRAM = true
    check(Format.inspectorWarning(ambiguous) != matchOnly &&
          detail.contains(Issue.unmatched.rawValue) && detail.components(separatedBy: Session.dockerNote).count == 2,
          "L80 distinguish missing readings and explain unmatched work and Docker once")
    func panel(_ item: Session) -> Snapshot {
        var snapshot = Snapshot(capacity: capacity, sessions: [item,other])
        snapshot.machine = MachineUsage(ramBytes: 11 << 30, cpuPercent: 462)
        return snapshot
    }
    let low = panel(pet(2,2,name:"auditor"))
    let layout = low.layout(art: art)
    let base = PanelReadout(low, layout: layout)
    let docker = panel(pet(2,2,name:"auditor",command:"docker"))
    let changed = PanelReadout(docker, layout: layout)
    check(base != changed && changed.pets[0].docker && !changed.pets[1].docker &&
          !docker.sessions[0].top(.ram).contains { $0.name == "docker" } &&
          changed.pets[0].detail.contains(Session.dockerNote) && docker.total.cpuPercent == 11,
          "Docker below the top three, only on owning pet, no VM usage added")
    check(PanelReadout(panel(pet(2,20,name:"auditor",extra:99)), layout: layout) == base,
          "no redraw for identical visible readings in RAM")
    check(PanelReadout(panel(pet(2,2,name:"renamed")), layout: layout) != base &&
          PanelReadout(panel(pet(2,2,name:"auditor",extra:1<<20)),layout: layout) != base,
          "refresh for a rename or visible memory change")
    let missing = panel(pet(2,nil,name:"auditor"))
    check(missing.agentAmount(.cpu) == "—*" && missing.totalHelp(.cpu).contains("auditor") &&
          missing.totalHelp(.cpu).contains("9%*") && missing.agentAmount(.ram) == "200 MiB",
          "missing CPU is not a 9% headline")
    let higher = panel(pet(2,670,name:"auditor"))
    check(higher.total.cpuPercent == 679 && higher.machine.cpuPercent == 462 &&
          higher.agentAmount(.cpu) == "≈679%" && higher.totalHelp(.cpu).contains("different time windows"),
          "incompatible sample windows are explained without clipping")
    let cpuLayout = higher.layout(art: art, metric: .cpu)
    let original = PanelReadout(higher, layout: cpuLayout)
    for cpu: Double? in [nil, 100, 679, 700] {
        var next = higher
        next.machine = MachineUsage(ramBytes: 11 << 30, cpuPercent: cpu)
        let update = PanelReadout(next, layout: cpuLayout)
        check(update != original && update.matchesOutsideTotals(original) &&
              update.totals.amount == next.agentAmount(.cpu) &&
              update.totals.mac == next.macAndCapacity(.cpu) &&
              update.totals.help == next.totalHelp(.cpu) && update.totals.above == next.exceedsMacCPU,
              "L16 independent totals must use one fresh comparison including warning and tooltip")
    }
    check(!original.matchesOutsideTotals(nil) &&
          !PanelReadout(low, layout: cpuLayout).matchesOutsideTotals(original) &&
          !changed.matchesOutsideTotals(base), "L16 initial, changed pet and Docker indicator still redraw")
    print("PASS L16 isolated CPU totals, missing Mac reading, warning crossings and pet changes")
    print("PASS Docker visibility, display precision, missing subtotals and independent Mac intervals")
}

func testSoloPanel(_ art: Artwork) {
    let pet = Session(id: ProcessID(pid: 1, start: 1), agent: .codex, name: "api", suffix: "", tint: .coral,
                      state: .quiet, readings: Readings(ramBytes: 111 << 20, cpuPercent: 0.1), processes: [])
    let other = Session(id: ProcessID(pid: 2, start: 1), agent: .claude, name: "second", suffix: "", tint: .mint,
                        state: .active, readings: Readings(ramBytes: 107 << 20, cpuPercent: 25), processes: [])
    let capacity = Capacity(physicalMemoryBytes: 16 << 30, activeLogicalCPUs: 8)
    let solo = Snapshot(capacity: capacity, sessions: [pet])
    let reference = solo.layout(art: art)
    check(reference.isPill && reference.size == CGSize(width: 260, height: 120) &&
          reference.pillDetails.minX == reference.controlsStart && reference.controlsTop == 72 &&
          reference.cells[0].frame.midX == 60 && reference.overflowRect == nil,
          "single pet keeps the reference proportions and left-aligned column")
    for manual in [true, false] {
        var sample = Snapshot(capacity: capacity, sessions: [pet, other], leftBehind: LeftBehind(count: 1))
        if manual { sample.setHidden(true, for: other.id) } else { sample.setVisibleLimit(1) }
        for labels in [true, false] {
            for metric in Metric.allCases {
                let grid = sample.layout(art: art, metric: metric, showsLabels: labels)
                let readout = PanelReadout(sample, layout: grid)
                let chip = grid.overflowRect!
                let summary = readout.pets[0]
                check(grid.isPill && grid.size.height <= 132 && chip.maxY < grid.minimizeRect.minY &&
                      chip.minY >= grid.top + grid.pillDetails.maxY &&
                      grid.petIndex(at: CGPoint(x: chip.midX, y: chip.midY - grid.top)) == nil,
                      "all chip coordinates respect a left-behind header and native hits")
                check(summary.separateTotal == readout.totals.amount && summary.separateTotal != summary.reading &&
                      readout.hiddenCount == 1 && (metric == .cpu ||
                        (summary.reading == "111 MiB" && readout.totals.amount == "218 MiB" && readout.hiddenAmount == "107 MiB")),
                      "lone visible pet, total and hidden amount stay distinct")
                for corner in PanelCorner.allCases {
                    let target = corner.region(in: grid.panelSize)
                    check(!target.intersects(chip) && !target.intersects(grid.minimizeRect), "reserve resize corners")
                }
            }
        }
    }
    print("PASS horizontal api panel, manual hide and visible limit, totals, controls and resize corners")
}

func testControlPosition(_ example: Example, art: Artwork) {
    let suite = "corner-bar-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    check(ControlPosition.saved(in: defaults) == .top, "default controls above pets")
    defaults.set("obsolete", forKey: ControlPosition.key)
    check(ControlPosition.saved(in: defaults) == .top, "ignore invalid saved preference")
    for position in [ControlPosition.bottom, .top] {
        defaults.set(position.rawValue, forKey: ControlPosition.key)
        check(ControlPosition.saved(in: UserDefaults(suiteName: suite)!) == position, "restore selected position")
    }

    let source = example.snapshot(count: 12)
    let server = ProcessLine(name: "codex", pid: 890, ramBytes: 827 << 20, cpuPercent: 0)
    let worker = ProcessLine(name: "node", pid: 891, ramBytes: 40 << 20, cpuPercent: 0.4)
    let loads: [ServerLoad?] = [nil] + [[server], [worker], [server, worker]].map { lines in
        ServerLoad(id: ProcessID(pid: server.pid, start: 1),
                   readings: Readings.sum(lines.map { Readings(ramBytes: $0.ramBytes, cpuPercent: $0.cpuPercent) }),
                   processes: lines, confirmedCPU: 0)
    }
    for count in [0, 1] {
        var panel = example.snapshot(count: count)
        for sample in [panel, source] {
            panel = sample
            for pet in panel.sessions.dropFirst(count) { panel.setHidden(true, for: pet.id) }
            check(panel.layout(art: art) == panel.layout(art: art, controls: .bottom),
                  "leave the empty, hidden-only and one-pet layouts alone")
        }
    }
    var cases = 0
    for count in 2...10 {
        for hidden in [false, true] {
            let sessions = Array(source.sessions.prefix(hidden ? 12 : count))
            for labels in [true, false] {
                for demo in [true, false] {
                    for metric in Metric.allCases {
                        var sizing = PanelSizing()
                        var first: PanelLayout?
                        // The server and unmatched workers can appear and go
                        // away without changing the grid or bar coordinates.
                        for (index, load) in (loads + [nil]).enumerated() {
                            var sample = Snapshot(capacity: source.capacity, sessions: sessions,
                                                  leftBehind: LeftBehind(count: labels ? 1 : 0), sharedCodex: load)
                            sample.setVisibleLimit(count)
                            let top = sizing.layout(sample, art: art, metric: metric, showsLabels: labels, demo: demo)
                            let below = sizing.layout(sample, art: art, metric: metric, showsLabels: labels,
                                                      demo: demo, controls: .bottom)
                            check(top.controlPosition == .top && below.controlPosition == .bottom &&
                                  top.panelSize.width == below.panelSize.width && below.headerHeight == 62 &&
                                  below.panelSize.height == top.panelSize.height + 62 - top.headerHeight &&
                                  !top.canAnimate(to: below), "only the extra row changes the panel dimensions")
                            check((sample.serverNote != nil) == (index == 1 || index == 3) &&
                                  (sample.sharedFootnote != nil) == (index == 2 || index == 3) &&
                                  below.bottom == (load == nil ? 0 : 26), "exact footer cases")
                            if let first {
                                check(first.cells == below.cells && first.minimizeRect == below.minimizeRect &&
                                      first.overflowRect == below.overflowRect && first.barY == below.barY,
                                      "stable grid across footer changes")
                            } else { first = below }
                            let bar = CGRect(x: 0, y: below.top + below.barY, width: below.size.width,
                                             height: below.headerHeight)
                            check(bar.maxY + below.bottom == below.panelSize.height &&
                                  bar.contains(below.minimizeRect), "bar ends before the optional footer")
                            let toggle = below.switchRect
                            check(toggle.minY == bar.minY + 6 && toggle.maxY + 2 + 18 + 6 == bar.maxY &&
                                  (84...216).contains(toggle.width) && below.totalSpace >= 116 &&
                                  toggle.maxX + below.controlGap == below.minimizeRect.minX,
                                  "controls sit above one full usage line")
                            let leading = below.overflowRect?.minX ?? toggle.minX
                            check(leading == bar.maxX - below.minimizeRect.maxX,
                                  "center the controls together")
                            if let chip = below.overflowRect {
                                check(chip.midY == toggle.midY && chip.maxX + PanelLayout.chipGap == toggle.minX,
                                      "hidden sessions share the control row")
                            }
                            for rect in [toggle, below.minimizeRect, below.overflowRect].compactMap({ $0 }) {
                                check(bar.contains(rect) && PanelCorner.allCases.allSatisfy {
                                    !$0.region(in: below.panelSize).intersects(rect)
                                }, "all bottom targets stay out of resize corners")
                            }
                            for (a, b) in zip(top.cells, below.cells) {
                                check(b.frame.minY >= 6 && b.frame.maxY <= below.barY && a.width == b.width &&
                                      a.foot == b.foot && a.frame.offsetBy(dx: 0, dy: 6 - top.headerHeight) == b.frame,
                                      "preserve pet size, spacing and order above the bar")
                            }
                            check(sizing.layout(sample, art: art, metric: metric, showsLabels: labels, demo: demo) == top,
                                  "return to top without drift")
                            cases += 1
                        }
                    }
                }
            }
        }
    }
    print("PASS stored controls position and \(cases) top/bottom layouts across server and unmatched footer changes")
}
