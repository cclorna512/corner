import Foundation

private func testSettledFit(_ art: Artwork) {
    let memory: [UInt64] = [115,60,110,85,125,90,160,210,120,70,90,123]
    let names = ["web","api","tests","docs","design","garden","worker","parser","studio","tools","demo","build"]
    func sample(_ count: Int, overflow: Bool, cpu: Double, partial: Metric? = nil,
                uncertain: Double = 0) -> Snapshot {
        let pets = (0..<(overflow ? 12 : count)).map { i in
            let data = Readings(ramBytes: memory[i] << 20, cpuPercent: i == 0 ? cpu : 0,
                                partialRAM: i == 1 && partial == .ram, partialCPU: i == 1 && partial == .cpu,
                                uncertainCPU: i == 0 ? uncertain : 0)
            return Session(id: ProcessID(pid: Int32(100 + i), start: 10), agent: i.isMultiple(of: 2) ? .claude : .codex,
                    name: names[i], suffix: "", tint: nil, state: i == 0 && cpu > 0 ? .active : .quiet,
                    readings: data, processes: [])
        }
        var result = Snapshot(capacity: Capacity(physicalMemoryBytes: 16 << 30, activeLogicalCPUs: 8), sessions: pets)
        result.setVisibleLimit(count)
        return result
    }
    func area(_ l: PanelLayout) -> CGFloat { l.panelSize.width * l.panelSize.height }
    var reclaimed = 0, retained = 0
    for count in 2...10 {
        for overflow in [false, true] {
            let light = sample(count, overflow: overflow, cpu: 0)
            for spike: Double in [80, 380] {
                let heavy = sample(count, overflow: overflow, cpu: spike)
                for labels in [true, false] {
                    for controls in ControlPosition.allCases {
                        var sizing = PanelSizing()
                        func fit(_ s: Snapshot, _ t: Double, metric: Metric = .ram, allowed: Bool = true) -> PanelLayout {
                            sizing.layout(s, art: art, metric: metric, showsLabels: labels,
                                          controls: controls, now: t, allowRefit: allowed)
                        }
                        let base = fit(light, 0), large = fit(heavy, 1)
                        let dip = fit(light, 2)
                        for second in 3...61 { _ = fit(light, Double(second)) }
                        check(large.panelSize == dip.panelSize && fit(light, 61.99).panelSize == large.panelSize,
                              "one burst and a short pause cannot contract the panel")
                        check(fit(light, 62, allowed: false).panelSize == large.panelSize, "interaction defers refit")
                        let switched = fit(light, 63, metric: .cpu)
                        check(switched.panelSize == large.panelSize && !switched.movesCells(to: fit(light, 64)),
                              "never spend a pending refit on a metric switch")
                        let settled = fit(light, 65)
                        if area(base) <= 0.85 * area(large) {
                            check(settled == base, "refit matches fresh \(count) pets with \(controls), \(spike)%")
                            reclaimed += 1
                        } else if count <= 3 && large.panelSize.height - base.panelSize.height >= 24 {
                            check(settled.size.width == large.size.width && settled.size.height == base.size.height,
                                  "single row recovers height and preserves width")
                        } else {
                            check(settled.panelSize == large.panelSize, "keep the glass for small savings")
                            retained += 1
                        }
                        check(settled == fit(light, 601), "no further movement while readings stay settled")
                        if count == 5 && !overflow && labels && controls == .top {
                            check(base.panelSize == CGSize(width: 258, height: 256) && settled == base,
                                  "return to the centered 3 + 2 panel after either spike")
                            for step in 0...30 {
                                let frame = switched.interpolated(to: settled, progress: Double(step)/30)
                                for i in frame.cells.indices {
                                    check(frame.petIndex(at: frame.center(i)) == i, "refit target follows the pet")
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    // A small partial number can come from a different pet than the one
    // that enlarged the grid. Both readings matter even in RAM view.
    let small = sample(5, overflow: false, cpu: 0)
    let peak = sample(5, overflow: false, cpu: 380)
    let approximate = sample(5, overflow: false, cpu: 0.2, uncertain: 0.1)
    for metric in Metric.allCases {
        let partial = sample(5, overflow: false, cpu: 0, partial: metric)
        var sizing = PanelSizing()
        let base = sizing.layout(small, art: art, now: 0).panelSize
        let large = sizing.layout(peak, art: art, now: 1).panelSize
        for tick in 2...62 {
            let sample = tick % 10 == 2 ? partial : small
            check(sizing.layout(sample, art: art, now: Double(tick)).panelSize == large,
                  "a partial reading at the deadline blocks contraction")
        }
        var rebound = sizing
        check(rebound.layout(peak, art: art, now: 63).panelSize == large &&
              rebound.layout(small, art: art, now: 64).panelSize == large, "a real peak restarts the minute")
        var persistent = sizing
        for tick in 63...130 {
            check(persistent.layout(partial, art: art, now: Double(tick)).panelSize == large,
                  "a minute of partial readings cannot confirm a refit")
        }
        check(sizing.layout(small, art: art, now: 63).panelSize == large &&
              sizing.layout(small, art: art, now: 63).panelSize == large,
              "drawing one complete poll twice is not confirmation")
        check(sizing.layout(approximate, art: art, now: 64).panelSize == base,
              "two complete polls confirm the held saving even with uncertain timing")
    }
    print("PASS partial CPU and RAM, persistent and intermittent gaps, repeated redraw and approximate confirmation")
    check(reclaimed > 0 && retained > 0, "exercise both branches")
    print("PASS \(reclaimed) settled refits, \(retained) small savings retained, interaction and metric deferral")
}

private func testOvernightSpacing(_ art: Artwork) {
    func sample(_ mib: UInt64 = 168, cpu: Double = 0, outer: UInt64? = nil, partial: Bool = false) -> Snapshot {
        let ram: [UInt64] = [outer ?? 65, mib, outer ?? 95, 320, 216]
        let names = ["Cusp", "builder", "auditor", "docs", "server"]
        let pets = ram.indices.map { i in
            Session(id: ProcessID(pid: Int32(i + 1), start: 1), agent: .claude, name: names[i], suffix: "",
                    state: .quiet, readings: Readings(ramBytes: ram[i] << 20, cpuPercent: i == 1 ? cpu : 0,
                                                     partialCPU: partial && i == 2), processes: [])
        }
        var s = Snapshot(capacity: Capacity(physicalMemoryBytes: 16 << 30, activeLogicalCPUs: 8), sessions: pets)
        s.setVisibleLimit(3)
        return s
    }
    let low = sample(), burst = sample(cpu: 400)
    for controls in ControlPosition.allCases {
        let extra: CGFloat = controls == .bottom ? 22 : 0
        for (peak, after, from, to) in [(burst, low, 175, 151), (sample(4096), low, 183, 151),
                                       (sample(4096), sample(cpu: 50), 183, 159)] {
            var grid = PanelSizing()
            func draw(_ s: Snapshot, _ t: Double, allowed: Bool = true) -> PanelLayout {
                grid.layout(s, art: art, controls: controls, now: t, allowRefit: allowed)
            }
            _ = draw(low, -2)
            _ = draw(peak, -1)
            let held = draw(after, 0)
            check(held.panelSize == CGSize(width: 282, height: CGFloat(from) + extra), "reproduce L44 peak")
            for t in 1...59 { check(draw(after, Double(t)).size == held.size, "hold for the full minute") }
            // Neighbors may use spare width after two seconds. Compare
            // against their settled positions immediately before the trim.
            let before = draw(after, 59.99)
            check(before.size == held.size, "hold before deadline")
            func date(_ t: Double) -> Date { Date(timeIntervalSinceReferenceDate: t) }
            var queued = grid
            queued.replacingSample(date(59.99), with: date(60))
            var single = queued
            single.replacingSample(date(60), with: date(60))
            check(single.layout(after, art: art, controls: controls, now: 60).size.height == CGFloat(to) + extra,
                  "a single queued poll or duplicate needs no new wait")
            queued.replacingSample(date(60), with: date(61))
            for t in 61...120 {
                check(queued.layout(after, art: art, controls: controls, now: Double(t)).size == held.size,
                      "L70 a dropped poll during a hold invalidates the pending contraction")
            }
            check(queued.layout(after, art: art, controls: controls, now: 121).size.height == CGFloat(to) + extra,
                  "a fresh uninterrupted minute restores eligibility")
            var wake = grid, gap = grid, zoom = grid, partial = grid
            wake.didWake()
            check(wake.layout(after, art: art, controls: controls, now: 60).size == held.size &&
                  gap.layout(after, art: art, controls: controls, now: 63).size == held.size, "wake and gap reset both clocks")
            if from == 175 {
                let screen = CGSize(width: 800, height: 280)
                check(zoom.layout(after, art: art, controls: controls, now: 60, preferredScale: 1.75,
                                  available: screen).size == held.size, "height trim must not change fitted zoom")
                for t in [60.0, 61.0, 61.0] {
                    let frame = partial.layout(t == 60 ? sample(partial: true) : low, art: art, controls: controls, now: t)
                    check(frame.size == held.size, "two distinct complete samples after partial")
                }
                check(partial.layout(low, art: art, controls: controls, now: 62).size.height == 151 + extra,
                      "second complete sample restores eligibility")
            }
            var eligible = grid
            check(eligible.layout(after, art: art, controls: controls, now: 60).size.height == CGFloat(to) + extra,
                  "accept at exactly one minute")
            check(draw(after, 60, allowed: false).size == held.size && draw(after, 60).size == held.size,
                  "no resizing during interaction or duplicate draw")
            let fitted = draw(after, 61)
            check(fitted.panelSize == CGSize(width: 282, height: CGFloat(to) + extra), "recover space once")
            for i in fitted.cells.indices {
                let a = before.cells[i], b = fitted.cells[i]
                check(a.frame.midX == b.frame.midX && before.size.height - a.foot == fitted.size.height - b.foot,
                      "keep the horizontal centers and screen baseline")
            }
            for t in 62...661 { check(draw(after, Double(t)).size == fitted.size, "no second contraction") }
        }
    }
    var grid = PanelSizing()
    let base = grid.layout(low, art: art, now: -2)
    let high = grid.layout(sample(outer: 2048), art: art, now: -1)
    check(high.size.width > base.size.width, "outer pets widen the frame")
    for t in 0...90 {
        let frame = grid.layout(low, art: art, now: Double(t))
        check(frame.size == (t < 60 ? high.size : base.size), "pending full reduction keeps priority")
    }
    var start = base, end = base
    start.size = CGSize(width: 548, height: 344)
    end.size = CGSize(width: 553, height: 368)
    check(start.needsFrameSteps(to: end, preferredScale: 1.75, available: CGSize(width: 1136, height: 600)) &&
          !start.needsFrameSteps(to: end, preferredScale: 1, available: nil), "physical shrink during logical growth")
    print("PASS L44 and L66, one minute of safe height, full resize priority, gaps, fit and interaction")
}

func testCompactMotion(_ example: Example, art: Artwork) {
    testOvernightSpacing(art)
    testSettledFit(art)
    let ten = example.snapshot(count: 10)
    func reading(_ cpu: Double?) -> Snapshot {
        let pets = ten.visible.enumerated().map { i, pet in
            Session(id: pet.id, agent: i == 2 ? .claude : .codex, name: "pet", suffix: "",
                    tint: pet.tint, state: .quiet,
                    readings: Readings(ramBytes: 20 << 20, cpuPercent: i == 2 ? cpu : 0), processes: [])
        }
        return Snapshot(capacity: ten.capacity, sessions: pets)
    }
    let idle = reading(0), burst = reading(800)
    for labels in [true, false] {
        var sizing = PanelSizing()
        func frame(_ snapshot: Snapshot, at seconds: Double) -> PanelLayout {
            sizing.layout(snapshot, art: art, metric: .cpu, showsLabels: labels, now: seconds)
        }
        let small = frame(idle, at: 0)
        let mild = frame(reading(2), at: 1)
        check(small.cells[2].width < mild.cells[2].width && !small.movesCells(to: mild),
              "use the spare gap without shifting neighbors")
        let large = frame(burst, at: 2)
        check(mild.movesCells(to: large) && large.center(3).x > mild.center(3).x && large.size.width > mild.size.width &&
              large.size.height > mild.size.height, "neighbors make room for growth")
        check(frame(reading(nil), at: 3) == large, "missing data retains width")
        let dip = frame(idle, at: 4)
        check(dip.cells[2].width == small.cells[2].width && dip.cells.map(\.frame) == large.cells.map(\.frame),
              "pet shrinks before neighbors")
        check(frame(burst, at: 5) == large, "rebound cancels contraction")
        check(frame(idle, at: 6) == dip && frame(idle, at: 7.99) == dip, "wait two seconds after rebound")
        let settled = frame(idle, at: 8)
        check(settled.panelSize == large.panelSize && settled.cells.map(\.frame.width) == small.cells.map(\.frame.width),
              "close gaps inside the existing window")
        let ram = sizing.layout(idle, art: art, metric: .ram, showsLabels: labels, now: 9)
        check(!settled.movesCells(to: ram) && ram.panelSize == settled.panelSize, "switch preserves the reservations")
        let expanded = small.anchored(in: large.size)
        check(expanded.panelSize == large.panelSize &&
              expanded.center(2).x - expanded.size.width == small.center(2).x - small.size.width &&
              expanded.center(2).y - expanded.size.height == small.center(2).y - small.size.height,
              "one native expansion leaves old artwork at its screen position")
        for second in 10...90 {
            let sample = second % 5 == 0 ? burst : idle
            let held = frame(sample, at: Double(second))
            check(held.panelSize == large.panelSize, "repeated bursts never pump the window")
        }
        let fewer = Snapshot(capacity: idle.capacity, sessions: Array(idle.visible.prefix(3)))
        check(frame(fewer, at: 91) == fewer.layout(art: art, metric: .cpu, showsLabels: labels),
              "visible roster changes refit the panel")
        check(small.duration(to: large, reduced: false) == 0.42 && large.duration(to: dip, reduced: false) == 0.72 &&
              settled.duration(to: ram, reduced: false) == 0.26 && small.duration(to: large, reduced: true) == 0,
              "motion timing and Reduce Motion")
        check(small.duration(to: small, reduced: false) == 0, "no idle animation")
        var swapped = idle
        swapped.swapPets(idle.visible[0].id, idle.visible[1].id)
        check(!small.canAnimate(to: swapped.layout(art: art, metric: .cpu, showsLabels: labels)),
              "never blend different pets after a swap")
        for (start, end) in [(expanded, large), (large, dip), (dip, settled), (settled, ram)] {
            let screen = CGRect(x: 0, y: 0, width: 1024, height: 768)
            var anchor = PanelLayout.frame(size: start.panelSize, previous: nil, screen: screen)
            for step in 0...30 {
                let layout = start.interpolated(to: end, progress: Double(step) / 30)
                check(layout.panelSize == large.panelSize, "in-flight frames never resize the glass")
                let panel = PanelLayout.frame(size: layout.panelSize, previous: anchor, screen: screen)
                check(panel.maxX == anchor.maxX && panel.minY == anchor.minY, "fixed lower-right corner in motion")
                anchor = panel
                for (i, cell) in layout.cells.enumerated() {
                    let pet = idle.visible[i]
                    let sprite = art.sprite(pet.agent.species, pet.tint!, .quiet)
                    let height = cell.width / sprite.aspect
                    let float: CGFloat = pet.agent.species == .cloud ? 2 : 0
                    let mark = cell.mark(height: height, float: float)
                    check(mark.x <= cell.frame.width - 10 && mark.y >= 12 &&
                          abs(cell.foot - height - float - mark.y) <= 10, "mark tracks the head during motion")
                    check(cell.frame.width >= cell.width + 5.99 && cell.foot >= height + float + 2.5,
                          "hop and edge clearance")
                    check(layout.petIndex(at: layout.center(i)) == i, "hit matches the drawn position")
                    if i % 5 != 0 {
                        check(abs(layout.cells[i-1].frame.maxX - cell.frame.minX) < 0.001, "slots share one boundary")
                    }
                }
            }
        }
    }
    for count in 1...12 {
        let sample = example.snapshot(count: count)
        for labels in [true, false] {
            var sizing = PanelSizing()
            let baseline = sizing.layout(sample, art: art, showsLabels: labels)
            for i in 1...20 {
                let metric: Metric = i.isMultiple(of: 2) ? .ram : .cpu
                let switched = sizing.layout(sample, art: art, metric: metric, showsLabels: labels)
                check(!baseline.movesCells(to: switched) && baseline.panelSize == switched.panelSize &&
                      baseline.minimizeRect == switched.minimizeRect && baseline.overflowRect == switched.overflowRect,
                      "no frame, header or hit target movement when toggling")
                for (index, pet) in sample.visible.enumerated() {
                    let sprite = art.sprite(pet.agent.species, pet.tint!, pet.state)
                    let expected = sample.capacity.width(pet.readings.value(metric), metric: metric, base: sprite.base)
                    check(switched.cells[index].width == expected, "pet uses exactly the selected metric")
                }
            }
        }
    }
    print("PASS 480 metric switches without moving controls or drop targets, repeated bursts and roster refit")
    print("PASS compact spacing, burst, rebound, delayed contraction, metric switch, 248 motion frames and Reduce Motion")
}

func testRAMCorrectionFit(_ art: Artwork, alternating: Bool) {
    let cap = Capacity(physicalMemoryBytes: 16 << 30, activeLogicalCPUs: 8)
    var checked = 0, skipped = 0, skippedMedium = 0
    let transitions = [(265, 200), (225, 288), (512, 640), (640, 512), (8192, 10000), (150, 210)]
    func exercise(_ count: Int, _ index: Int, _ agent: Agent, _ labels: Bool, _ other: Int) {
        let base = art.sprite(agent.species, .sky, .neutral).base
        func sample(_ mib: Int) -> Snapshot {
            let pets = (0..<count).map { i in
                let neighbor: Agent = i.isMultiple(of: 2) ? .claude : .codex
                return Session(id: ProcessID(pid: Int32(i + 1), start: 1),
                        agent: alternating && i != index ? neighbor : agent, name: "pet", suffix: "",
                        tint: .sky, state: .neutral,
                        readings: Readings(ramBytes: UInt64(i == index ? mib : other) << 20, cpuPercent: 0),
                        processes: [])
            }
            return Snapshot(capacity: cap, sessions: pets)
        }
        for (from, to) in transitions {
            var sizing = PanelSizing()
            let old = sample(from), new = sample(to)
            var grid = sizing.layout(old, art: art, showsLabels: labels, now: 0)
            for t in 1...4 { grid = sizing.layout(new, art: art, showsLabels: labels, now: Double(t)) }
            let cell = grid.cells[index]
            let target = cap.width(Double(to)/1024, metric: .ram, base: base)
            let fits = target < cell.width || (target <= cell.frame.width - 2 &&
                       target / cell.aspect + cell.headroom <= cell.foot)
            var expected = grid
            if fits {
                expected.cells[index].width = target
            } else {
                skipped += 1
                if from == 512 { skippedMedium += 1 }
                check(from == 512 || from == 8192, "only tight growing slots need deferral")
            }
            if fits && grid != expected && checked == 0 {
                var held = sizing
                let fifth = Date(timeIntervalSinceReferenceDate: 5)
                held.replacingSample(fifth, with: fifth.addingTimeInterval(1))
                for t in 6...10 {
                    let frame = held.layout(new, art: art, showsLabels: labels, now: Double(t))
                    check(frame == (t < 10 ? grid : expected), "L78 restart on an unseen overwritten sample")
                }
                sizing.replacingSample(fifth.addingTimeInterval(-1), with: fifth)
            }
            let next = sizing.layout(new, art: art, showsLabels: labels, now: 5)
            check(next == expected, "settling cannot change the frame, baseline, neighbors or hit areas")
            check(next.petIndex(at: next.center(index)) == index, "corrected pet retains its click target")
            if !fits {
                let held = sizing.layout(new, art: art, showsLabels: labels, now: 6)
                check(held == grid, "failed growth keeps the visible and stored widths consistent")
                let resized = sizing.layout(sample(120), art: art, showsLabels: labels, now: 7)
                check(resized.cells[index].width == cap.width(120.0/1024, metric: .ram, base: base),
                      "a blocked correction does not block the next ordinary update")
            }
            checked += 1
        }
    }
    for count in 1...10 {
        for index in 0..<count {
            for agent in [Agent.claude, .codex] {
                for labels in [false, true] {
                    for other in [35, 190, 420, 550, 900, 3200] { exercise(count, index, agent, labels, other) }
                }
            }
        }
    }
    check(checked == 7920 && skippedMedium == (alternating ? 220 : 252) && skipped - skippedMedium == 420,
          "only the expected tight slots defer a stable correction")
    let neighbors = alternating ? "alternating" : "same-species"
    print("PASS L15 \(neighbors) neighbors, \(checked - skipped) corrections, \(skipped) held, \(checked) unchanged layouts")
}

func testMemoryContrast(_ example: Example, art: Artwork) {
    for gib in [8, 16, 32, 64, 128] {
        let cap = Capacity(physicalMemoryBytes: UInt64(gib) << 30, activeLogicalCPUs: 8)
        for base in [63.5, 68.0] {
            func width(_ mb: Double) -> Double { cap.width(mb / 1024, metric: .ram, base: base) }
            check(width(1024) > 1.30 * width(120) && width(512) > width(120) + 12 &&
                  width(1024) > width(512) + 6, "room for medium and heavy RAM loads")
            check(abs(width(1024.001) - width(1023.999)) < 0.001 &&
                  width(1536) > width(1024) && width(256 * Double(gib)) < width(512 * Double(gib)) &&
                  width(512 * Double(gib)) < width(1024 * Double(gib)) &&
                  width(1024 * Double(gib)) == width(2048 * Double(gib)),
                  "continuous at 1 GiB, growing past the amber threshold until installed RAM")
        }
    }

    let sample = example.snapshot(count: 7)
    for agent in [Agent.claude, .codex] {
        func load(_ first: UInt64, _ second: UInt64) -> Snapshot {
            let sessions = sample.visible.enumerated().map { i, pet in
                let mib: UInt64 = i == 1 ? first : (i == 2 ? second : 120)
                return Session(id: pet.id, agent: agent, name: "pet", suffix: "", tint: pet.tint, state: .quiet,
                               readings: Readings(ramBytes: mib << 20, cpuPercent: 0), processes: [])
            }
            return Snapshot(capacity: sample.capacity, sessions: sessions)
        }
        for labels in [true, false] {
            var sizing = PanelSizing()
            let light = load(120, 120), one = load(1024, 120), two = load(1024, 1024)
            let peak = load(8192, 8192)
            func frame(_ snapshot: Snapshot, _ time: Double, _ metric: Metric = .ram) -> PanelLayout {
                sizing.layout(snapshot, art: art, metric: metric, showsLabels: labels, now: time)
            }
            func gap(_ grid: PanelLayout) -> CGFloat {
                grid.center(2).x - grid.center(1).x - (grid.cells[1].width + grid.cells[2].width) / 2
            }
            let idle = frame(light, 0)
            let single = frame(one, 1)
            check(single.cells[1].width > single.cells[1].frame.width && gap(single) < 6,
                  "one heavy pet borrows padding without pushing every spot to full width")
            let both = frame(two, 2)
            check(gap(both) >= 2 && gap(both) <= 4, "two large neighbors almost touch")
            let full = frame(peak, 3)
            let cpu = frame(peak, 4, .cpu)
            check(!full.movesCells(to: cpu) && frame(peak, 5) == full, "full load keeps one grid for both metrics")
            for (a,b) in [(idle,single), (single,both), (both,full), (full,cpu)] {
                for step in 0...20 {
                    let grid = a.anchored(in: b.size).interpolated(to: b, progress: Double(step) / 20)
                    check(gap(grid) >= 1.99, "preserve clearance during motion")
                    let pet = grid.cells[1]
                    let height = pet.width / art.sprite(agent.species, .coral, .quiet).aspect
                    check(pet.foot - height >= (agent == .claude ? 16.99 : 6.49), "room above claws or cloud")
                }
            }
            // Swap the heavy pet to the outside edge, then back across a seam
            // toward the other heavy pet. The guided preview also needs a gap.
            let a = peak.visible[1].id, b = peak.visible[4].id
            var swapped = peak
            swapped.swapPets(a, b)
            let next = frame(swapped, 6)
            check(next == full.swapLanding(a, b), "heavy swap stays local")
            var drag = PetDrag(snapshot: swapped, layout: next, point: next.center(4))!
            drag.move(to: CGPoint(x: next.cells[1].frame.maxX - 1, y: next.center(1).y))
            let right = next.center(4).x + drag.previewX + next.cells[4].width / 2
            check(drag.targetIndex == 1 && next.center(2).x - next.cells[2].width / 2 - right >= 1.99,
                  "guide avoids the large neighbor")
            let dip = frame(light, 7)
            check(!full.movesCells(to: dip) && !dip.movesCells(to: frame(light, 8)), "brief dip keeps room")
            let settled = frame(light, 9)
            check(settled.size == full.size && settled.cells[0].frame.width == idle.cells[0].frame.width,
                  "close the gaps without resizing the glass")
        }
    }
    print("PASS RAM contrast, borrowed space, two simultaneous peaks, guided drag, switching and delayed contraction")
}
