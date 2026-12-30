import Foundation

func testPetVisibility(_ example: Example, art: Artwork) {
    let full = example.snapshot(count: 12)
    let ids = full.sessions.map(\.id)
    check(full.visible.map(\.id) == Array(ids.prefix(10)) && full.hidden.map(\.id) == Array(ids.suffix(2)),
          "ten slots, two waiting pets")
    check(Tint.allCases.count == Snapshot.sessionLimit &&
          Tint.allCases.prefix(5) == [.coral, .sky, .mint, .lilac, .apricot], "original colors first")

    // Exercise every combination of visible, waiting and manually hidden pets.
    for mask in 0..<(1 << ids.count) {
        var sample = full
        let excluded = Set(ids.indices.filter { mask & (1 << $0) != 0 }.map { ids[$0] })
        for id in excluded { sample.setHidden(true, for: id) }
        let shown = Array(ids.filter { !excluded.contains($0) }.prefix(10))
        let hidden = ids.filter { !shown.contains($0) }
        check(sample.visible.map(\.id) == shown && sample.hidden.map(\.id) == hidden, "skip manual before cap")
        check(sample.manuallyHidden == excluded && sample.hiddenCount == hidden.count, "count each pet once")
        let layout = sample.layout(art: art)
        check(layout.stackedHeader == (shown.isEmpty || shown.count == 2 || shown.count == 4), "room for the chip on every two-column grid")
        let chip = layout.overflowRect!
        if shown.count == 1 {
            check(layout.isPill && chip.minX == layout.controlsStart && chip.maxY + 8 <= layout.controlsTop &&
                  chip.minY > layout.pillDetails.maxY && !chip.intersects(layout.cells[0].frame),
                  "one visible pet keeps the chip above the switch, clear of the pet and totals")
        } else {
            check(chip.maxX + 8 <= layout.controlsStart && chip.maxY <= layout.headerHeight,
                  "chip fits beside controls, above all pets")
        }
        if [3, 5, 6].contains(shown.count) {
            check(layout.chipUnderTotal && chip.minY >= 18 && chip.height >= 22,
                  "hidden total stays below the single-line reading in three columns")
        } else if !layout.isPill {
            check(chip.midY == layout.minimizeRect.midY, "other chips align with the controls")
        }
        check(Set(sample.visible.compactMap(\.tint)).count == shown.count, "distinct visible colors")
        check(sample.total.ramBytes == full.total.ramBytes && sample.total.cpuPercent == full.total.cpuPercent,
              "hiding changes neither total")
        let poll = full.keepingOrder(of: sample)
        check(poll.visible.map(\.id) == shown && poll.manuallyHidden == excluded &&
              poll.visible.map(\.tint) == sample.visible.map(\.tint), "poll keeps hidden choices and tints")
    }

    var sample = full
    let initial = full.layout(art: art)
    let oldDrag = PetDrag(snapshot: full, layout: initial, point: initial.center(0))!
    sample.setHidden(true, for: ids[0])
    check(sample.visible.last?.id == ids[10] && sample.hidden.map(\.id) == [ids[0], ids[11]], "fill oldest vacancy")
    check(sample.visible.dropLast().map(\.tint) == full.visible.dropFirst().map(\.tint) &&
          sample.visible.last?.tint == full.visible.first?.tint, "remaining colors stay in place")
    check(!oldDrag.matches(sample, showsLabels: true), "cancel when a slot changes")
    check(sample.hiddenTotal.ramBytes == full.sessions[0].readings.ramBytes! + full.sessions[11].readings.ramBytes! &&
          sample.hiddenHelp(.ram).contains("web") && sample.hiddenHelp(.cpu).contains("tools"),
          "chip covers manual and automatic overflow in both metrics")
    sample.setHidden(false, for: ids[0])
    check(sample.visible.map(\.id) == full.visible.map(\.id) && sample.manuallyHidden.isEmpty, "restore old position")
    sample.setHidden(true, for: ids[10])
    sample.setHidden(true, for: ids[2])
    check(sample.visible.last?.id == ids[11] && sample.hidden.map(\.id) == [ids[2], ids[10]],
          "explicitly hide an already waiting pet")
    sample.setHidden(false, for: ids[10])
    check(sample.visible.last?.id == ids[10] && sample.manuallyHidden == [ids[2]] &&
          sample.hidden.map(\.id) == [ids[2], ids[11]], "returning pet sends last slot back to queue")
    sample.setHidden(false, for: ids[11])
    check(sample.visible.last?.id == ids[11] && sample.hidden.map(\.id) == [ids[2], ids[10]],
          "show a waiting pet on a full panel")
    sample.swapPets(ids[0], ids[11])
    check(sample.visible.first?.id == ids[11] && sample.visible.last?.id == ids[0] &&
          sample.sessions[2].id == ids[2], "swap across manual holes")
    let survivors = full.sessions.filter { $0.id != ids[3] }
    let afterExit = Snapshot(capacity: full.capacity, sessions: survivors).keepingOrder(of: sample)
    check(afterExit.visible.last?.id == ids[10] && afterExit.hidden.map(\.id) == [ids[2]],
          "visible exit promotes the next automatic pet only")
    var updated = example.stress().keepingOrder(of: afterExit)
    check(updated.hiddenTotal.cpuPercent == 800 && updated.hiddenAbove(.ram) && updated.hiddenAbove(.cpu),
          "hidden pets still receive live readings and warnings")
    let next = ProcessID(pid: ids[2].pid, start: 99)
    let reused = Session(id: next, agent: .claude, name: "new", suffix: "", tint: nil, state: .neutral,
                         readings: Readings(ramBytes: 0, cpuPercent: 0), processes: [])
    let newPoll = Snapshot(capacity: full.capacity, sessions: [reused])
    updated = newPoll.keepingOrder(of: updated)
    updated.setHidden(true, for: ids[2])
    check(updated.manuallyHidden.isEmpty && updated.visible.first?.id == next, "PID reuse and stale hide action")

    var single = example.snapshot(count: 1)
    single.setHidden(true, for: ids[0])
    check(!single.isEmpty && single.pollSeconds == 1 && single.visible.isEmpty, "all hidden is still live")
    for labels in [true, false] {
        let layout = single.layout(art: art, showsLabels: labels)
        let bar = layout.panelSize
        check(bar == CGSize(width: 260, height: 62) &&
              CGRect(origin: .zero, size: bar).contains(layout.minimizeRect),
              "compact header and controls survive hiding the last pet")
    }
    let arriving = full.keepingOrder(of: single)
    check(arriving.visible.count == 10 && arriving.visible.first?.id == ids[1] &&
          arriving.manuallyHidden == [ids[0]], "new arrivals may fill the grid")
    var mode = PanelMode()
    mode.hide()
    mode.show()
    check(mode.visible(live: single, example: full)?.manuallyHidden == [ids[0]], "hidden across panel restore")
    mode.toggleDemo()
    check(mode.visible(live: single, example: full)?.manuallyHidden == [], "independent demo")
    single.setHidden(false, for: ids[0])
    check(single.layout(art: art).isPill && single.hiddenCount == 0, "last restoration removes chip")
    print("PASS 4096 hidden sets, promotion, restore, swaps, readings, exits, PID reuse and all-hidden controls")
}
