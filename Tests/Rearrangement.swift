import AppKit

func testPetOrder(_ example: Example) {
    let original = example.snapshot(count: 11)
    var arranged = original
    let ids = original.sessions.map(\.id)
    arranged.swapPets(ids[1], ids[4])
    let expected = [ids[0], ids[4], ids[2], ids[3], ids[1]] + Array(ids.dropFirst(5))
    check(arranged.sessions.map(\.id) == expected, "swap exactly two slots")
    check(arranged.sessions[1].tint == original.sessions[4].tint &&
          arranged.sessions[1].readings.ramBytes == original.sessions[4].readings.ramBytes, "keep tint and RAM")
    check(arranged.total.ramBytes == original.total.ramBytes && arranged.next(ids[0], by: 1) == ids[4] &&
          arranged.firstHidden == original.firstHidden && arranged.hiddenTotal.cpuPercent == original.hiddenTotal.cpuPercent,
          "inspector follows order, totals and overflow unchanged")
    arranged.swapPets(ids[3], ids[10])
    arranged.swapPets(ids[0], ProcessID(pid: ids[1].pid, start: 999))
    check(arranged.sessions.map(\.id) == expected, "reject hidden or recycled drop target")

    var stepped = original
    stepped.setHidden(true, for: ids[4])
    check(stepped.neighbor(of: ids[0], offset: -1) == nil &&
          stepped.neighbor(of: ids[10], offset: 1) == nil &&
          stepped.neighbor(of: ids[4], offset: -1) == nil, "adjacent moves stop at the ends and ignore hidden sessions")
    check(stepped.neighbor(of: ids[3], offset: 1) == ids[5], "move past a hidden session")
    let later = stepped.neighbor(of: ids[5], offset: 1)!
    stepped.swapPets(ids[5], later)
    check(stepped.visible[5].id == ids[5] && stepped.neighbor(of: ids[5], offset: -1) == ids[6],
          "move across the row break in either direction")
    stepped.swapPets(ids[5], stepped.neighbor(of: ids[5], offset: -1)!)
    check(stepped.visible[4].id == ids[5] && stepped.hidden.map(\.id) == [ids[4]], "earlier undoes later")

    var mode = PanelMode()
    let demo = original
    mode.hide()
    let updated = example.stress().keepingOrder(of: arranged)
    check(updated.sessions[1].readings.cpuPercent == 800 && updated.sessions.map(\.id) == expected,
          "new measurements retain slots")
    mode.show()
    check(mode.visible(live: updated, example: demo)?.sessions.map(\.id) == expected, "order after show")
    mode.toggleDemo()
    check(mode.visible(live: updated, example: demo)?.sessions.map(\.id) == ids, "independent demo order")
    let exit = Snapshot(capacity: original.capacity, sessions: Array(original.sessions.dropFirst()))
        .keepingOrder(of: updated)
    check(exit.sessions.map(\.id) == Array(expected.dropFirst()), "exit compacts and promotes oldest hidden")
    check(original.keepingOrder(of: exit).visible.map(\.id) == Array(expected.dropFirst()),
          "fresh arrival joins after survivors")
    print("PASS pet swap, live refresh, overflow, inspector order, exit, Hide/Show and demo isolation")
}

private func testPreviewHeight(_ example: Example, art: Artwork) {
    let pets = [1220, 43].enumerated().map { i, mib in
        Session(id: ProcessID(pid: Int32(i + 1), start: 1), agent: i == 0 ? .claude : .codex,
                name: "pet", suffix: "", tint: nil, state: .quiet,
                readings: Readings(ramBytes: UInt64(mib) << 20, cpuPercent: 0), processes: [])
    }
    let pair = Snapshot(capacity: example.snapshot().capacity, sessions: pets)
    for controls in ControlPosition.allCases {
        for labels in [true, false] {
            let layout = pair.layout(art: art, showsLabels: labels, controls: controls)
            func face(_ slot: Int) -> CGPoint {
                let c = layout.cells[slot]
                return CGPoint(x: c.frame.midX, y: c.frame.minY + c.foot - c.lift - c.width / c.aspect / 2)
            }
            var drag = PetDrag(snapshot: pair, layout: layout, point: face(0))!
            drag.move(to: face(1))
            check(drag.action == .swap(pets[0].id, pets[1].id) && drag.offset.height == face(1).y - face(0).y &&
                  drag.offset.height > 5 && drag.previewY == (labels ? 0 : drag.offset.height),
                  "L156 clip only the labelled preview, keep pointer and swap")
            drag.move(to: CGPoint(x: face(0).x, y: face(1).y))
            check(drag.action == .cancel && drag.showsGridPreview && drag.previewY == (labels ? 0 : drag.offset.height),
                  "L156 moving back across a slot boundary keeps the same preview height")
            let edge = layout.cells[1].frame.maxY
            let target = CGPoint(x: face(1).x, y: edge - 1.5)
            drag.move(to: target)
            check(drag.showsGridPreview && drag.action == .swap(pets[0].id, pets[1].id),
                  "L161 keep a valid swap visible at the bottom edge")
            for y in [edge, edge + 1.5] {
                drag.move(to: CGPoint(x: target.x, y: y))
                check(!drag.outsideGrid && drag.action == .cancel && drag.showsGridPreview == !labels,
                      "L161 below the row, restore the labelled pair without stacking captions")
            }
            drag.move(to: target)
            check(drag.showsGridPreview && drag.action == .swap(pets[0].id, pets[1].id),
                  "L161 re-entering the row resumes the swap")
            for x in [layout.cells[0].frame.minX - 1.5, layout.cells[1].frame.maxX + 1.5] {
                drag.move(to: CGPoint(x: x, y: face(1).y))
                check(!drag.outsideGrid && drag.action == .cancel && drag.showsGridPreview == !labels,
                      "L167 an empty side margin cannot stack the lifted labels")
                drag.move(to: face(1))
                check(drag.showsGridPreview && drag.action == .swap(pets[0].id, pets[1].id),
                      "L167 returning from a side margin restores the swap")
            }
            drag.move(to: CGPoint(x: layout.switchRect.midX, y: layout.switchRect.midY))
            check(drag.action == .cancel && drag.showsGridPreview == !labels,
                  "L167 labelled pet rests in its slot over the controls")
        }
    }
    let five = example.snapshot(count: 5)
    let grid = five.layout(art: art)
    let seam = grid.cells[1].frame.maxY
    var drag = PetDrag(snapshot: five, layout: grid, point: grid.center(4))!
    drag.move(to: CGPoint(x: grid.center(1).x, y: seam + 0.5))
    let prior = drag.previewY
    drag.move(to: CGPoint(x: grid.center(1).x, y: seam - 0.5))
    check(drag.targetIndex == 1 && abs(prior - drag.previewY - 1) < 0.001,
          "L156 a one-point move across the row seam cannot snap to the upper row")
}

@MainActor
func testPetDrag(_ example: Example, art: Artwork) {
    testPreviewHeight(example, art: art)
    let screen = CGRect(x: 0, y: 0, width: 1280, height: 680)
    let list = CGSize(width: 300, height: 176)
    let grid = CGRect(x: 308, y: 18, width: 954, height: 644)
    let first = CGRect(x: 0, y: 18, width: 300, height: 176)
    func placed(_ panel: CGRect, _ previous: CGRect?, _ pointer: CGPoint, in area: CGRect) -> CGRect? {
        HideTarget.openList(list, grid: panel, screen: area, previous: previous, pointer: pointer)
    }
    let pointer = CGPoint(x: 95, y: 100)
    let narrower = CGRect(x: 327, y: 18, width: 935, height: 644)
    check(placed(grid, nil, pointer, in: screen) == first &&
          placed(narrower, first, pointer, in: screen) == first &&
          placed(narrower, first, .zero, in: screen)?.minX == 17,
          "L83 a clear 8 pt gap works and the hovered list remains fixed until pointer exit")
    check(placed(grid.offsetBy(dx: -16, dy: 0), first, pointer, in: screen) == first &&
          placed(narrower, first, pointer, in: screen.offsetBy(dx: 10, dy: 0)) != first &&
          HideTarget.adjacent(list, grid: grid, screen: screen) == nil,
          "L101 hold overlapping open lists, recheck screen boundaries and keep temporary targets clear")
    let tall = CGRect(x: 294, y: 18, width: 968, height: 539)
    let tight = placed(tall, nil, pointer, in: CGRect(x: 0, y: 0, width: 1280, height: 740))
    check(tight?.maxX == tall.minX - 4 && tight?.width == 290 &&
          placed(tall.offsetBy(dx: 10, dy: 0), tight, pointer, in: screen) == tight,
          "L83 use side padding on a crowded screen and keep the corner grip clear")
    let taller = HiddenSessionsView.size(count: 3)
    let held = HideTarget.openList(taller, grid: grid, screen: screen, previous: first, pointer: pointer)
    let released = HideTarget.openList(taller, grid: grid, screen: screen, previous: held, pointer: .zero)
    check(held == first && HiddenSessionsView.rows(in: held!.height) == 2 && released?.size == taller,
          "L88 scroll the third row until the pointer leaves the list")
    let raised = first.offsetBy(dx: 0, dy: 140)
    let growth = HideTarget.openList(taller, grid: grid, screen: screen, previous: raised,
                                     pointer: CGPoint(x: raised.midX, y: raised.midY))
    check(growth == raised && HideTarget.openList(taller, grid: grid, screen: screen, previous: raised,
                                                  pointer: .zero)?.size == taller,
          "L101 keep the complete viewport even with room below, then grow on departure")
    var approach = ListApproach()
    let edge = CGPoint(x: first.maxX + 18, y: first.midY)
    check(approach.protects(first, pointer: edge, now: 1) &&
          !approach.protects(first, pointer: edge, now: 2) &&
          approach.protects(first, pointer: pointer, now: 3) &&
          approach.protects(first, pointer: pointer, now: 600) &&
          !approach.protects(first, pointer: CGPoint(x: first.maxX + 30, y: first.midY), now: 601) &&
          !HideTarget.displaced(first, by: grid) &&
          HideTarget.displaced(first, by: grid.offsetBy(dx: -89, dy: 0)),
          "L83 include the approach over the grid edge and hold only growth into the open list")
    let regular = example.snapshot(count: 11).layout(art: art)
    let busy = example.stress().layout(art: art)
    let fit = busy.fittingSlots(of: regular)!
    check(fit.panelSize == regular.panelSize && fit.cells.map(\.frame) == regular.cells.map(\.frame) &&
          fit.cells.enumerated().allSatisfy { index, cell in
              fit.petIndex(at: fit.center(index)) == index &&
                  cell.width <= cell.frame.width - 2 && cell.width / cell.aspect + cell.headroom <= cell.foot + 0.001
          } && busy.fittingSlots(of: example.snapshot(count: 11).layout(art: art, metric: .cpu)) == nil,
          "L83 busy artwork and native hit targets fit retained slots, explicit metric change releases them")
    let aim = regular.cells[0].id
    let pair = [aim, regular.cells[1].id]
    let viewport = HiddenSessionsView.size(count: 4)
    let padding = HiddenListPosition(id: aim, index: 1, rowTop: 54, viewport: viewport, hidden: pair)
    let above = HiddenListPosition(id: aim, index: 0, rowTop: 0, viewport: viewport, hidden: pair.reversed())
    check(!padding.hasOffscreenSessions(count: 2) && above.hasOffscreenSessions(count: 2) &&
          !above.hasOffscreenSessions(count: 0), "L101 only offer scrolling for real offscreen sessions")
    for style: NSScroller.Style in [.legacy, .overlay] {
        let native = style == .legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: style) : 0
        let fixed = HiddenSessionsView.reservedScrollerWidth(scrolls: false, still: false, style: style)
        let scrolling = HiddenSessionsView.reservedScrollerWidth(scrolls: true, still: false, style: style)
        check(fixed == native && scrolling == 0,
              "L107 the row and eye keep the same trailing edge when a scrollbar appears or disappears")
        for scrolls in [false, true] {
            check(HiddenSessionsView.reservedScrollerWidth(scrolls: scrolls, still: true, style: style) == 0,
                  "L107 static renders stay independent of scrollbar preference")
        }
    }
    for removed in [1, 12, 1_000] {
        for y: CGFloat in [-12, 0, 27, 54, 270, 301] {
            for survivors in [[aim], [regular.cells[1].id], []] {
                let pin = HiddenListPosition(id: aim, index: removed, rowTop: y,
                                             viewport: HiddenSessionsView.size(count: 6), hidden: survivors)
                let after = CGFloat(pin.leading + pin.index) * HiddenSessionsView.rowHeight - pin.scroll
                check(after == y && pin.leading <= 6 && pin.trailing <= 6 && pin.scroll < 108 &&
                      pin.vacant == !survivors.contains(aim), "L88 preserve fractional row offsets with bounded space")
            }
        }
    }
    var swaps = 0
    for count in 2...10 {
        let sample = example.snapshot(count: count)
        for metric in Metric.allCases {
            for labels in [true, false] {
                let layout = sample.layout(art: art, metric: metric, showsLabels: labels)
                let first = layout.center(0)
                func press(_ point: CGPoint) -> PetDrag? {
                    PetDrag(snapshot: sample, layout: layout, point: point)
                }
                check(press(CGPoint(x: 64, y: 18)) == nil && press(CGPoint(x: 2, y: first.y)) == nil,
                      "header and margins still handle window movement")
                var click = press(first)!
                click.move(to: CGPoint(x: first.x + 3, y: first.y - 2))
                check(click.action == .inspect(sample.sessions[0].id), "click with slight movement opens inspector")
                check(!click.matches(sample, showsLabels: !labels) &&
                      !click.matches(example.snapshot(count: count - 1), showsLabels: labels),
                      "layout or roster changes invalidate drag")
                for from in 0..<count {
                    for to in 0..<count where from != to {
                        var drag = press(layout.center(from))!
                        drag.move(to: layout.center(to))
                        check(drag.previewX == drag.offset.width, "drops at cell centers track the pointer exactly")
                        if !layout.staggeredRows || layout.center(from).y == layout.center(to).y {
                            check(drag.guidedTarget == nil, "only cross-row drags on staggered rows use a guide")
                        }
                        check(drag.action == .swap(sample.sessions[from].id, sample.sessions[to].id),
                              "drop on another pet")
                        drag.move(to: layout.center(from))
                        check(drag.action == .cancel, "drag back does not open inspector")
                        drag.move(to: CGPoint(x: -10, y: 45))
                        check(drag.action == .cancel, "outside cancels")
                        swaps += 1
                    }
                }
            }
        }
    }
    let five = example.snapshot()
    let snapshot = Snapshot(capacity: five.capacity, sessions: five.sessions, leftBehind: LeftBehind(count: 1))
    let layout = snapshot.layout(art: art)
    var drag = PetDrag(snapshot: snapshot, layout: layout,
                       point: CGPoint(x: layout.center(1).x, y: layout.headerHeight + snapshot.leftBehindHeight + 1))!
    drag.move(to: CGPoint(x: layout.center(4).x, y: snapshot.leftBehindHeight + layout.size.height - 10))
    check(drag.action == .swap(five.sessions[1].id, five.sessions[4].id), "adjust for left-behind header")
    check(!drag.matches(five, showsLabels: true), "changed header cancels preview")
    let one = example.snapshot(count: 1)
    var single = PetDrag(snapshot: one, layout: one.layout(art: art), point: CGPoint(x: 60, y: 60))!
    check(single.action == .inspect(one.sessions[0].id), "click a single pet")
    check(PetDrag(snapshot: one, layout: one.layout(art: art), point: CGPoint(x: 160, y: 85)) == nil,
          "pill keeps metric switch")
    single.move(to: CGPoint(x: 60, y: 95))
    check(single.isDragging && !single.outsideGrid && !single.showsGridPreview && single.action == .cancel,
          "L167 a single pet has no swap target and keeps its text stationary")
    single.move(to: CGPoint(x: -55, y: 30))
    check(single.outsideGrid && single.action == .cancel, "leaving a single pet without dropping cancels")
    single.overDestination = true
    check(single.action == .setHidden(one.sessions[0].id, true), "drag a single pet to the list")
    check(swaps == 1320, "all ordered pairs in both metrics and label modes")
    print("PASS 1320 drag paths, click threshold, cancellation, headers and single pet")
}

private func testShorterRow(_ art: Artwork) {
    var swaps = 0
    for cue in [Activity.active, .quiet, .recentlyQuiet] {
        for labels in [true, false] {
            for controls in ControlPosition.allCases {
                for metric in Metric.allCases {
                    var sample = Example.shortRow(cue: cue)
                    var sizing = PanelSizing()
                    func grid(_ time: Double) -> PanelLayout {
                        sizing.layout(sample, art: art, metric: metric, showsLabels: labels, controls: controls, now: time)
                    }
                    let initial = grid(0)
                    let height: CGFloat = (labels ? 288 : 230) + (controls == .top ? 0 : 22)
                    check(initial.panelSize == CGSize(width: 258, height: height) &&
                          initial.cells[0].foot - initial.cells[2].foot == 32, "balanced four-pet spacing")
                    let centers = initial.cells.map { $0.frame.midX }
                    check(centers == [69.5, 180, 69.5, 180], "balanced rows preserve columns")
                    for (turn, source) in [1, 3].enumerated() {
                        let time = Double(3 * turn)
                        let target = source ^ 2
                        let start = grid(time)
                        let a = start.cells[source].id, b = start.cells[target].id
                        var drag = PetDrag(snapshot: sample, layout: start, point: start.center(source))!
                        drag.move(to: start.center(target))
                        let landing = start.swapLanding(a, b)!
                        check(drag.action == .swap(a, b) && !start.movesCells(to: landing),
                              "the live outline and preview keep the original drop slot")
                        sample.swapPets(a, b)
                        let end = grid(time + 1)
                        check(end.cells.map { $0.frame.midX } == centers && end.cells[target].width == start.cells[source].width,
                              "the destination restores full size in the same column")
                        check(landing.canAnimate(to: end) && landing.duration(to: end, reduced: true) == 0,
                              "balanced drops respect Reduce Motion")
                        for step in 0...30 {
                            let frame = landing.interpolated(to: end, progress: Double(step) / 30)
                            for i in frame.cells.indices {
                                let cell = frame.cells[i]
                                let pet = sample.visible[i]
                                let sprite = art.sprite(pet.agent.species, pet.tint!, pet.state)
                                let lift: CGFloat = pet.agent.species == .cloud ? 2 : 0
                                let h = cell.width / sprite.aspect
                                let mark = cell.mark(height: h, float: lift)
                                check(cell.foot >= h + lift + 2.5 && mark.y >= 12 && mark.x <= cell.frame.width - 11,
                                      "the hop and both quiet marks stay inside the moving row")
                                check(frame.petIndex(at: frame.center(i)) == i &&
                                      (i < 2 || abs(cell.frame.minY - frame.cells[i-2].frame.maxY) < 0.001),
                                      "moving hit targets share a seam")
                            }
                        }
                        check(grid(time + 2) == end, "no second movement")
                        if source == 3 { check(end == initial, "reverse drop restores height and centers") }
                        swaps += 1
                    }
                }
            }
        }
    }
    print("PASS \(swaps) balanced four-pet swaps, both directions, hop and quiet cue clearance")
}

func testVerticalSwaps(_ example: Example, art: Artwork) {
    testShorterRow(art)
    var drops = 0
    for count in [4, 5, 6, 7, 8, 9, 10, 12] {
        let sample = example.snapshot(count: count)
        let pets = sample.visible
        let columns = (pets.count + 1) / 2
        let staggered = !pets.count.isMultiple(of: 2)
        let pairs = pets.indices.flatMap { a in
            pets.indices.compactMap { b -> (Int, Int)? in
                let crosses = (a < columns) != (b < columns)
                return crosses && (staggered || abs(a - b) == columns) ? (a, b) : nil
            }
        }
        for labels in [true, false] {
            for metric in Metric.allCases {
                var sizing = PanelSizing()
                let initial = sizing.layout(sample, art: art, metric: metric, showsLabels: labels, now: 0)
                if staggered {
                    let left = initial.cells[columns].frame.minX
                    let right = initial.cells.last!.frame.maxX
                    check(left + right == initial.size.width && left == initial.center(0).x,
                          "the shorter row stays centered half a slot in")
                }
                for (a, b) in pairs {
                    let source = pets[a].id, target = pets[b].id
                    let before = initial.cells[a], destination = initial.cells[b]
                    check(before.frame.size == destination.frame.size &&
                          (staggered || before.frame.midX == destination.frame.midX),
                          "preview fits at full size and equal rows align vertically")
                    var drag = PetDrag(snapshot: sample, layout: initial, point: initial.center(a))!
                    drag.move(to: initial.center(b))
                    check(drag.action == .swap(source, target), "vertical drag has the right pair")
                    var swapped = sample, local = sizing
                    swapped.swapPets(source, target)
                    let preview = initial.swapLanding(source, target)!
                    for second in [1.0, 2, 4, 30] {
                        let next = local.layout(swapped, art: art, metric: metric, showsLabels: labels, now: second)
                        check(next == preview && next.panelSize == initial.panelSize, "drop exactly matches preview through polls")
                        check(!initial.movesCells(to: next) && initial.cells.map(\.foot) == next.cells.map(\.foot),
                              "same baselines, labels and hit boxes on both rows")
                        for i in pets.indices {
                            let old = i == a ? b : (i == b ? a : i)
                            check(initial.cells[old].id == next.cells[i].id && initial.cells[old].width == next.cells[i].width,
                                  "only two identities move, each with its own size")
                            let hit = PetDrag(snapshot: swapped, layout: next, point: next.center(i))
                            check(hit?.action == .inspect(next.cells[i].id), "post-drop click inspects the new occupant")
                        }
                    }
                    swapped.swapPets(target, source)
                    check(local.layout(swapped, art: art, metric: metric, showsLabels: labels, now: 31) == initial,
                          "reverse vertical drag restores exact geometry")
                    drops += 1
                }
                check(initial.swapLanding(pets[0].id, pets[0].id) == nil, "reject a drop onto the source")
            }
        }
    }
    let eight = example.snapshot(count: 8)
    var sizing = PanelSizing()
    let start = sizing.layout(eight, art: art, now: 0)
    // In this example the first two columns have room for either occupant.
    for (a, b) in [(0, 1), (4, 5), (0, 5)] {
        var changed = eight, copy = sizing
        changed.swapPets(eight.visible[a].id, eight.visible[b].id)
        let next = copy.layout(changed, art: art, now: 1)
        check(!start.movesCells(to: next) && next.cells[a].id == start.cells[b].id &&
              next.cells[b].id == start.cells[a].id, "fitting horizontal and diagonal swaps preserve both rows")
        check(copy.layout(changed, art: art, now: 4) == next, "no delayed reflow after a fitting swap")
    }
    let a = eight.visible[0].id, b = eight.visible[4].id
    let landing = start.swapLanding(a, b)!
    let enlarged = eight.visible.enumerated().map { i, pet in
        Session(id: pet.id, agent: pet.agent, name: pet.name, suffix: pet.suffix, tint: pet.tint, state: pet.state,
                readings: i == 4 ? Readings(ramBytes: 8 << 30, cpuPercent: 0) : pet.readings, processes: [])
    }
    var fresh = Snapshot(capacity: eight.capacity, sessions: enlarged)
    fresh.swapPets(a, b)
    let updated = sizing.layout(fresh, art: art)
    check(landing.canAnimate(to: updated) && landing.duration(to: updated, reduced: false) > 0 &&
          landing.duration(to: updated, reduced: true) == 0, "queued reading animates after landing unless motion is reduced")
    check(drops == 152 + 304, "equal-column and staggered pairs in all modes")
    print("PASS \(drops) vertical drops, stable preview, delayed polls, reverse drag, click identity and queued readings")
}

func testFivePetSwap(_ art: Artwork) {
    let cap = Capacity(physicalMemoryBytes: 16 << 30, activeLogicalCPUs: 8)
    for agent in [Agent.claude, .codex] {
        let ram: [UInt64] = [1024, 32, 32, 1024, 32]
        let pets = ram.indices.map { i in
            Session(id: ProcessID(pid: Int32(i+1), start: 1), agent: agent, name: "pet", suffix: "",
                    state: .quiet, readings: Readings(ramBytes: ram[i] << 20, cpuPercent: 0), processes: [])
        }
        let sample = Snapshot(capacity: cap, sessions: pets)
        let grid = sample.layout(art: art)
        let landing = grid.swapLanding(pets[3].id, pets[1].id)!
        let a = landing.cells[0], b = landing.cells[1]
        check(b == grid.previewCell(3, in: 1) && b.frame.midX - a.frame.midX - (a.width + b.width)/2 >= 1.99,
              "L62 large neighbors clear one another on preview and landing")
    }
    func sample(_ large: UInt64, extra: Bool) -> Snapshot {
        let load: [UInt64] = [32, 105, 57, 280, large, 32]
        let pets = load.indices.map { i in
            Session(id: ProcessID(pid: Int32(i + 1), start: 1), agent: [1,2,4].contains(i) ? .claude : .codex,
                    name: "pet", suffix: "", tint: Tint.allCases[i], state: .quiet,
                    readings: Readings(ramBytes: load[i] << 20, cpuPercent: 0.3), processes: [])
        }
        let server = ServerLoad(id: ProcessID(pid: 800, start: 1), readings: Readings(ramBytes: 32 << 20, cpuPercent: 0),
                                processes: [ProcessLine(name: "codex", pid: 800, ramBytes: 32 << 20)], confirmedCPU: 0)
        var s = Snapshot(capacity: cap, sessions: Array(pets.prefix(extra ? 6 : 5)), sharedCodex: extra ? server : nil)
        s.setVisibleLimit(5)
        return s
    }
    var swaps = 0
    for extra in [false, true] {
        let light = sample(115, extra: extra), heavy = sample(1536, extra: extra)
        for labels in [false, true] {
            for position in ControlPosition.allCases {
                for metric in Metric.allCases {
                    func fit(_ s: Snapshot, _ sizing: inout PanelSizing, _ time: Double) -> PanelLayout {
                        sizing.layout(s, art: art, metric: metric, showsLabels: labels, controls: position, now: time)
                    }
                    var base = PanelSizing()
                    let small = fit(light, &base, 0)
                    let compact = fit(heavy, &base, 1)
                    check(small.size.width == compact.size.width && compact.cells[4].frame.width > compact.cells[0].frame.width &&
                          (0..<3).allSatisfy { small.center($0).x == compact.center($0).x },
                          "growth uses spare lower width and leaves upper centers alone")
                    check(compact.cells[3].frame.minX + compact.cells[4].frame.maxX == compact.size.width,
                          "lower pair stays centered")
                    check(compact.bottom == (extra ? 26 : 0), "optional server line remains last")
                    for upper in 0..<3 {
                        for origin in [upper, 4] {
                            let target = origin == upper ? 4 : upper
                            let a = compact.cells[origin].id, b = compact.cells[target].id
                            var drag = PetDrag(snapshot: heavy, layout: compact, point: compact.center(origin))!
                            drag.move(to: compact.center(target))
                            check(drag.action == .swap(a, b), "both drag directions select the intended pair")
                            drag.move(to: compact.center(origin))
                            check(drag.action == .cancel, "returning to the original slot cancels")
                            var sizing = base, changed = heavy
                            changed.swapPets(a, b)
                            let wide = fit(changed, &sizing, 2)
                            check(wide.size.width > compact.size.width && wide.size.height == compact.size.height &&
                                  wide.cells[upper].width == compact.cells[4].width, "expand only on placement, restore full size")
                            check(fit(changed, &sizing, 6) == wide, "no later shift")
                            changed.swapPets(a, b)
                            check(fit(changed, &sizing, 7) == compact, "return to compact size")
                            for (start, end) in [(compact, wide), (wide, compact)] {
                                let landing = start.swapLanding(a, b)!
                                check(!landing.movesCells(to: start) && landing.canAnimate(to: end) &&
                                      landing.duration(to: end, reduced: true) == 0, "first frame and Reduce Motion")
                                for i in 0...18 {
                                    let frame = landing.interpolated(to: end, progress: Double(i) / 18)
                                    for j in frame.cells.indices {
                                        let c = frame.cells[j]
                                        check(frame.petIndex(at: frame.center(j)) == j && c.id == end.cells[j].id,
                                              "visible occupants keep their click targets")
                                        check(c.frame.midX >= c.width/2 + 2 && frame.size.width - c.frame.midX >= c.width/2 + 2,
                                              "keep the whole pet inside the changing glass")
                                        if j > 0 && j != 3 {
                                            let left = frame.cells[j-1]
                                            check(c.frame.midX - left.frame.midX >= (c.width + left.width)/2 + 1.99,
                                                  "clear neighbors through preview, resize and reverse")
                                        }
                                    }
                                }
                            }
                            swaps += 1
                        }
                    }
                }
            }
        }
    }
    print("PASS L44 \(swaps) five-pet swaps, compact lower growth, forward and reverse frames, hit targets and clearance")
}

func testSwapReflow(_ example: Example, art: Artwork) {
    var trials = 0, reflows = 0
    func verify(_ sample: Snapshot, _ sizing: PanelSizing, _ initial: PanelLayout, _ i: Int, _ j: Int) -> PanelLayout {
        var swapped = sample, local = sizing
        let a = initial.cells[i].id, b = initial.cells[j].id
        swapped.swapPets(a, b)
        func frame(_ t: Double) -> PanelLayout {
            local.layout(swapped, art: art, metric: initial.metric, showsLabels: initial.showsLabels, now: t)
        }
        let drop = initial.swapLanding(a, b)!
        let end = frame(1)
        check(drop.cells[i] == initial.previewCell(j, in: i) && drop.cells[j] == initial.previewCell(i, in: j),
              "landing matches both previews")
        check(!initial.movesCells(to: drop) && drop.canAnimate(to: end) && drop.duration(to: end, reduced: true) == 0,
              "begin at preview geometry with swapped identities and respect Reduce Motion")
        if initial.movesCells(to: end) {
            reflows += 1
            check(drop.duration(to: end, reduced: false) > 0, "animate any necessary reflow")
            let start = drop.anchored(in: end.size)
            for k in initial.cells.indices {
                check(start.center(k).x - start.size.width == initial.center(k).x - initial.size.width &&
                      start.center(k).y - start.size.height == initial.center(k).y - initial.size.height,
                      "an expansion preserves every initial screen position")
            }
            for fraction in [0.0, 0.25, 0.5, 0.75, 1.0] {
                let live = start.interpolated(to: end, progress: fraction)
                for k in [i, j] {
                    let hit = PetDrag(snapshot: swapped, layout: live, point: live.center(k))
                    check(hit?.action == .inspect(swapped.visible[k].id), "click tracks the moving occupant")
                }
            }
        }
        check(frame(2) == end && frame(4) == end, "no delayed shift after a tight exchange")
        trials += 1
        return end
    }
    for count in 4...10 {
        let sample = example.snapshot(count: count)
        for labels in [true, false] {
            for metric in Metric.allCases {
                var sizing = PanelSizing()
                let start = sizing.layout(sample, art: art, metric: metric, showsLabels: labels, now: 0)
                for i in start.cells.indices {
                    for j in start.cells.indices where i != j {
                        _ = verify(sample, sizing, start, i, j)
                    }
                }
            }
        }
    }
    check(trials == 1288 && reflows > 0, "exercised tight and fitting swaps")
    let eight = example.snapshot(count: 8)
    let pets = eight.visible.enumerated().map { i, pet in
        Session(id: pet.id, agent: pet.agent, name: pet.name, suffix: pet.suffix, tint: pet.tint,
                state: .quiet, readings: Readings(ramBytes: i == 0 || i == 4 ? 8 << 30 : 32 << 20,
                                                 cpuPercent: 0.1), processes: [])
    }
    let mixed = Snapshot(capacity: eight.capacity, sessions: pets)
    var sizing = PanelSizing()
    let initial = sizing.layout(mixed, art: art, now: 0)
    for (i,j) in [(0,1), (1,0)] {
        let end = verify(mixed, sizing, initial, i, j)
        check(end.size.width > initial.size.width, "separating two 8 GiB pets requires wider columns")
    }
    var paths = 0
    var swapped = mixed
    let web = pets[0].id, cusp = pets[1].id
    swapped.swapPets(web, cusp)
    let drop = initial.swapLanding(web, cusp)!
    let end = sizing.layout(swapped, art: art, now: 1)
    for scale: CGFloat in [0.85, 1, 1.375, 1.75] {
        for inset: CGFloat in [0, 18, 100] {
            for constrained in [false, true] {
                let screen = CGRect(x: -1280, y: 0, width: 1280, height: 800)
                let oldSize = PanelResize.size(initial.panelSize, scale: scale)
                let old = CGRect(x: screen.minX + inset, y: screen.maxY - oldSize.height,
                                 width: oldSize.width, height: oldSize.height)
                let factor = constrained ? scale * 0.95 : scale
                var target = end
                if constrained { target.size.height += 56 }
                let frame = PanelLayout.frame(size: PanelResize.size(target.panelSize, scale: factor),
                                              previous: old, screen: screen)
                let first = drop.projected(from: old, scale: scale, into: frame, scale: factor, size: target.size)
                let motion = PanelMotion(start: first, began: 10, duration: 0.42)
                for index in drop.cells.indices {
                    let point = CGPoint(x: old.minX + drop.center(index).x * scale,
                                        y: old.maxY - drop.center(index).y * scale)
                    let expected = CGPoint(x: (point.x - frame.minX) / factor, y: (frame.maxY - point.y) / factor)
                    check(hypot(first.center(index).x - expected.x, first.center(index).y - expected.y) < 0.001,
                          "project the first frame through both real windows at the top and left edges")
                    if index == 1 {
                        check(PetDrag(snapshot: swapped, layout: first, point: expected)?.action == .inspect(web),
                              "the original drop point belongs to web")
                    }
                }
                for fraction in [0.0, 0.1, 0.5, 0.9, 1.1] {
                    let grid = motion.current(to: target, at: 10 + fraction * motion.duration)
                    check(PetDrag(snapshot: swapped, layout: grid, point: grid.center(1))?.action == .inspect(web),
                          "motion can be interrupted at the visible pet")
                }
                paths += 1
            }
        }
    }
    print("PASS \(paths) edge-constrained swaps, projected scale changes and immediate clicks")
    print("PASS \(trials) swap landings, \(reflows) animated reflows, clicks during motion, reverse direction and subsequent polls")
}
