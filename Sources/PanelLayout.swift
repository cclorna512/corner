import AppKit

enum ControlPosition: String, CaseIterable {
    case top, bottom
    static let key = "panelControlPosition"
    var title: String { self == .top ? "Top" : "Bottom" }

    static func saved(in defaults: UserDefaults = .standard) -> Self {
        defaults.string(forKey: key).flatMap(Self.init(rawValue:)) ?? .top
    }
}

/// One frame of the panel. AppKit and SwiftUI always use the same cells, including in motion.
struct PanelLayout: Equatable {
    struct Cell: Equatable {
        let id: ProcessID
        var frame: CGRect
        var width: CGFloat
        var foot: CGFloat
        let aspect: CGFloat
        let headroom: CGFloat
        var outline: Artwork.Outline?
        var lift: CGFloat = 0
        var hop: CGFloat = 0
        var label: CGFloat { foot + 13 }
        var reading: CGFloat { foot + 29 }

        func mark(height: CGFloat, float: CGFloat) -> CGPoint {
            let top = foot - float - height
            let offset = max(0, 21 - top) * 0.5
            return CGPoint(x: min(frame.width - 11, frame.width / 2 + width * 0.32 + offset),
                           y: max(12, top - 9))
        }
    }

    var cells: [Cell]
    var size: CGSize = .zero
    let metric: Metric
    let showsLabels: Bool
    let hasHidden: Bool
    let demo: Bool
    let top, bottom: CGFloat
    var panelSize: CGSize { CGSize(width: size.width, height: top + size.height + bottom) }
    // Sizing always works in the original top layout. Apply the preference
    // once to its output so changing it preserves the current reservations.
    private(set) var controlPosition: ControlPosition = .top
    var barBelow: Bool { controlPosition == .bottom }
    var barY: CGFloat { barBelow ? size.height - headerHeight : 0 }

    fileprivate func placingControls(_ position: ControlPosition) -> Self {
        guard count >= 2, position == .bottom else { return self }
        var result = self
        result.controlPosition = position
        // Replace the original bar, preserving the reserved grid and its padding.
        result.size.height += result.headerHeight - headerHeight
        for i in result.cells.indices { result.cells[i].frame.origin.y += Self.edgePadding - headerHeight }
        return result
    }

    private static let edgePadding: CGFloat = 6
    var count: Int { cells.count }
    var isPill: Bool { count == 1 }
    var stackedHeader: Bool { barBelow || (!isPill && columns <= 2 && hasHidden) }
    // In three columns the top bar keeps the chip under the total. An extra
    // column of controls would force wide empty margins around a short row.
    var chipUnderTotal: Bool { !barBelow && hasHidden && columns == 3 }
    private var columns: Int { count <= 3 ? count : (count + 1) / 2 }
    fileprivate var hasTwoRows: Bool { count > columns }
    private var pairedRows: Bool { hasTwoRows && count == 2 * columns }
    var staggeredRows: Bool { hasTwoRows && !pairedRows }
    var headerHeight: CGFloat { isPill ? 0 : (stackedHeader ? 62 : 40) }
    private var compactControls: Bool { (columns == 2 && !hasHidden) || count == 4 || count == 5 }
    // Center the lower controls as a group. Fill the space on small panels
    // but stop widening the switch when the grid grows to several columns.
    static let chipGap: CGFloat = 8
    private var besideSwitch: CGFloat {
        (hasHidden ? overflowWidth + Self.chipGap : 0) + controlGap + minimizeWidth
    }
    var horizontalInset: CGFloat {
        if barBelow { return max(12, (size.width - besideSwitch - 216) / 2) }
        return compactControls && !stackedHeader ? 10 : 12
    }
    var switchWidth: CGFloat {
        if barBelow { return size.width - 2 * horizontalInset - besideSwitch }
        return compactControls ? 84 : (columns >= 4 && !demo ? 108 : 96)
    }
    var controlGap: CGFloat { compactControls ? 4 : 6 }
    var minimizeWidth: CGFloat { 28 }
    var overflowWidth: CGFloat {
        if isPill { return demo ? 90 : switchWidth }
        return count == 3 || count == 4 ? 80 : 98
    }
    var totalInset: CGFloat {
        if barBelow { return max(0, PanelCorner.side - horizontalInset) }
        return chipUnderTotal ? 6 : 0
    }
    var controlsStart: CGFloat { size.width - horizontalInset - minimizeWidth - controlGap - switchWidth }
    // Reserve the same line before any readings arrive. Neither the metric
    // nor the length of the current number should move a control.
    var totalSpace: CGFloat {
        if isPill { return size.width - controlsStart - 10 }
        if stackedHeader { return size.width - 2 * (horizontalInset + totalInset) - (demo ? 42 : 0) }
        return size.width - inlineControls
    }
    private var inlineControls: CGFloat {
        let spacing: CGFloat = demo ? 4 : 6
        return 2 * horizontalInset + totalInset + switchWidth + controlGap + minimizeWidth + spacing
            + (hasHidden && !chipUnderTotal ? overflowWidth + spacing : 0) + (demo ? 34 + spacing : 0)
    }
    fileprivate var minimumBarWidth: CGFloat {
        stackedHeader ? 2 * horizontalInset + besideSwitch + switchWidth : inlineControls + 116
    }
    var controlsTop: CGFloat {
        if isPill { return size.height - (showsLabels || hasHidden ? 48 : 52) }
        if barBelow { return barY + 6 }
        return stackedHeader ? 26 : (headerHeight - 30) / 2
    }
    // In the horizontal layout the name, totals, optional hidden list
    // and controls share the same leading edge. Keep the full pet slot.
    var pillDetails: CGRect {
        if hasHidden {
            return CGRect(x: controlsStart, y: 4, width: totalSpace, height: controlsTop - 40)
        }
        return CGRect(x: controlsStart, y: showsLabels ? 6 : 2, width: totalSpace, height: 60)
    }
    var switchRect: CGRect {
        CGRect(x: controlsStart, y: minimizeRect.minY, width: switchWidth, height: minimizeRect.height)
    }
    var minimizeRect: CGRect {
        let y = count == 0 && !hasHidden ? (top - 30) / 2 : top + controlsTop
        return CGRect(x: size.width - horizontalInset - minimizeWidth, y: y, width: minimizeWidth, height: 30)
    }
    var overflowRect: CGRect? {
        guard hasHidden else { return nil }
        if isPill {
            return CGRect(x: controlsStart, y: top + controlsTop - 32, width: overflowWidth, height: 24)
        }
        if chipUnderTotal {
            return CGRect(x: horizontalInset, y: top + barY + 18, width: overflowWidth, height: 22)
        }
        return CGRect(x: horizontalInset, y: top + controlsTop + 3, width: overflowWidth, height: 24)
    }

    func center(_ index: Int) -> CGPoint {
        let frame = cells[index].frame
        return CGPoint(x: frame.midX, y: frame.midY)
    }

    fileprivate mutating func arrange(keeping prior: Self?, minimumWidths lowerBounds: [CGFloat],
                                      fivePetFit: CGFloat, alternateWidths: [CGFloat]) {
        if count == 0 {
            size = CGSize(width: 260, height: hasHidden ? headerHeight : 0)
            return
        }
        if isPill {
            let height: CGFloat = hasHidden ? (showsLabels ? 132 : 126) : (showsLabels ? 120 : 110)
            size = CGSize(width: 260, height: height)
            cells[0].frame = CGRect(x: 2, y: 0, width: 116, height: size.height)
            cells[0].foot = 104
            return
        }

        let rows = stride(from: 0, to: count, by: columns).map { $0..<min(count, $0 + columns) }
        var widest = rows.map { row in row.reduce(CGFloat.zero) { $0 + cells[$1].frame.width } }.max()!
        var minimumWidths = lowerBounds
        if pairedRows {
            // A vertical exchange preserves the two occupants of each column.
            // Both names and readings fit. Four-pet rows share the width
            // and can adjust their heights independently after release.
            for upper in 0..<columns {
                let lower = upper + columns
                let width = max(cells[upper].frame.width, cells[lower].frame.width)
                let foot = max(cells[upper].foot, cells[lower].foot)
                let floor = max(lowerBounds[upper], lowerBounds[lower])
                for index in [upper, lower] {
                    cells[index].frame.size.width = width
                    if count != 4 { cells[index].foot = foot }
                    minimumWidths[index] = floor
                }
            }
        } else if staggeredRows {
            // Keep a shared baseline so a swap only needs horizontal movement.
            // A five-pet grid already has a separate spacing budget for each row.
            let foot = cells.map(\.foot).max()!
            let average = ceil(cells.reduce(CGFloat.zero) { $0 + $1.frame.width } / CGFloat(count))
            let available = prior.map { floor(($0.size.width - 18) / CGFloat(columns)) } ?? average
            let padding = count == 5 ? 0 : min(average, available)
            for i in cells.indices {
                cells[i].frame.size.width = max(lowerBounds[i], padding)
                cells[i].foot = foot
            }
            widest = rows.map { row in CGFloat(row.count) * cells[row.lowerBound].frame.width }.max()!
        }
        let minimum = minimumBarWidth
        // Hold the window for this lineup. Spend spare padding across the row
        // before enlarging the glass, then keep that room for the next burst.
        let required = rows.map { minimumWidths[$0].reduce(0, +) + 18 }.max()!
        // Keep the compact width whenever it can accommodate the minimums.
        let preferred = max(minimum, widest + 18, required, fivePetFit)
        if let prior, prior.size.width >= max(minimum, required) {
            size.width = prior.size.width
        } else {
            size.width = preferred
        }
        let shift = count == 4 ? balanceColumns(alternateWidths) : 0
        if count == 3 {
            // Spend a little of the header's extra width between the pets.
            let padding = min(12, max(0, floor((size.width - 18 - widest) / 3)))
            for i in cells.indices { cells[i].frame.size.width += padding }
        }
        for row in rows {
            let width = row.reduce(CGFloat.zero) { $0 + cells[$1].frame.width }
            let available = size.width - 18
            if width > available {
                let spare = width - minimumWidths[row].reduce(0, +)
                let fraction = (width - available) / spare
                var taken: CGFloat = 0
                for i in row {
                    let amount = (cells[i].frame.width - minimumWidths[i]) * fraction
                    cells[i].frame.size.width -= (taken + amount).rounded() - taken.rounded()
                    taken += amount
                }
            }
            var x = (size.width - min(width, available)) / 2 + shift
            for i in row {
                cells[i].frame.origin.x = x
                x += cells[i].frame.width
            }
        }
        placeRows()
    }

    // A four-pet swap can redistribute the available height without
    // changing either column. The hit rectangles follow the same seam.
    fileprivate mutating func placeRows() {
        var y = headerHeight
        for start in stride(from: 0, to: count, by: columns) {
            let row = start..<min(count, start + columns)
            let foot = cells[row].reduce(CGFloat.zero) { max($0, $1.foot) }
            let height = foot + (showsLabels ? 37 : 8)
            for i in row {
                cells[i].frame.origin.y = y
                cells[i].frame.size.height = height
                cells[i].foot = foot
            }
            y += height
        }
        size.height = y + Self.edgePadding
    }

    // Each column has half its spare slot width on the outside. Moving
    // both columns changes the two margins in opposite directions, so
    // a quarter of the difference balances the mean edges of the pets.
    // Use only leftover space for extra padding between columns.
    private mutating func balanceColumns(_ alternateWidths: [CGFloat]) -> CGFloat {
        func offset(_ widths: [CGFloat]) -> CGFloat {
            let left = cells[0].frame.width - (widths[0] + widths[2]) / 2
            let right = cells[1].frame.width - (widths[1] + widths[3]) / 2
            return ((right - left) / 4).rounded()
        }
        // Share the centering correction equally. Identical readings now
        // produce the same targets whichever metric was opened first.
        let average = (offset(cells.map(\.width)) + offset(alternateWidths)) / 2
        let spare = size.width - cells[0].frame.width - cells[1].frame.width
        let room = max(0, floor(spare / 2) - 6)
        let shift = min(room, max(-room, average))
        let padding = min(22, max(0, floor((spare - 18) / 3)), room - abs(shift))
        for i in cells.indices { cells[i].frame.size.width += padding }
        return shift
    }

    // The preview and the first frame after release use the same artwork
    // and label bounds. Only a genuinely narrow destination needs a smaller pet.
    func previewCell(_ index: Int, in slot: Int) -> Cell {
        var cell = cells[index]
        guard index != slot else { return cell }
        let destination = cells[slot]
        cell.frame = destination.frame
        cell.foot = destination.foot
        if !staggeredRows {
            cell.width = min(cell.width, destination.frame.width - 2)
            if count == 4 {
                // The destination stays frozen during a drag. Fit the
                // preview inside it until release gives the row more room.
                cell.width = min(cell.width, (destination.foot - cell.headroom) * cell.aspect)
            }
        } else if count == 5 && cells[index].frame.minY != destination.frame.minY {
            // The top row stays frozen until release. Borrow up to six points
            // per side, stopping two points short of each actual neighbor.
            cell.width = min(cell.width, destination.frame.width + 12)
            for i in [slot - 1, slot + 1] where cells.indices.contains(i) &&
                    cells[i].frame.minY == destination.frame.minY {
                let distance = abs(destination.frame.midX - cells[i].frame.midX)
                cell.width = min(cell.width, 2 * (distance - 2) - cells[i].width)
            }
        }
        return cell
    }

    // Change identities before interpolating. Reflow and any queued readings
    // then animate on the right pets, even if the window needs to grow.
    func swapLanding(_ first: ProcessID, _ second: ProcessID) -> Self? {
        guard let a = cells.firstIndex(where: { $0.id == first }),
              let b = cells.firstIndex(where: { $0.id == second }), a != b else { return nil }
        var drop = self
        drop.cells[a] = previewCell(b, in: a)
        drop.cells[b] = previewCell(a, in: b)
        return drop
    }

    func canAnimate(to next: Self) -> Bool {
        showsLabels == next.showsLabels && demo == next.demo && hasHidden == next.hasHidden &&
            controlPosition == next.controlPosition && top == next.top && bottom == next.bottom && cells.map(\.id) == next.cells.map(\.id)
    }

    func movesCells(to next: Self) -> Bool {
        size != next.size || cells.map(\.frame) != next.cells.map(\.frame)
    }

    // A list under the pointer can leave no room for growth. Keep the old
    // slots temporarily but still draw the current occupants and readings.
    // Staggered rows may already be borrowing from the neighboring slots.
    func fittingSlots(of old: Self) -> Self? {
        guard count == old.count, metric == old.metric, showsLabels == old.showsLabels,
              controlPosition == old.controlPosition, demo == old.demo,
              hasHidden == old.hasHidden, top == old.top, bottom == old.bottom else { return nil }
        var result = self
        result.size = old.size
        for i in cells.indices {
            let slot = old.cells[i]
            result.cells[i].frame = slot.frame
            result.cells[i].foot = slot.foot
            let horizontal = staggeredRows ? max(slot.width, slot.frame.width - 16) : slot.frame.width - 2
            let vertical = (slot.foot - cells[i].headroom) * cells[i].aspect
            result.cells[i].width = min(cells[i].width, horizontal, vertical)
        }
        return result
    }

    func duration(to next: Self, reduced: Bool) -> Double {
        guard !reduced, self != next, canAnimate(to: next) else { return 0 }
        let grows = next.size.width > size.width || next.size.height > size.height ||
            zip(cells, next.cells).contains { $0.width < $1.width }
        return SizeTarget.duration(switched: metric != next.metric, grows: grows)
    }

    // Expand the native window once. Keep the old pets in their screen
    // positions until their motion inside the new bounds begins.
    func anchored(in bounds: CGSize) -> Self {
        guard bounds != size else { return self }
        var start = self
        start.size = bounds
        for i in cells.indices {
            start.cells[i].frame = cells[i].frame.offsetBy(dx: bounds.width - size.width, dy: bounds.height - size.height)
        }
        return start
    }

    /// Blend both edges of each cell with the same progress to preserve shared boundaries.
    func interpolated(to next: Self, progress: Double) -> Self {
        if progress >= 1 { return next }
        if progress <= 0 { return self }
        let t = progress * progress * (3 - 2 * progress)
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * t }
        var result = next
        // Round once, after applying screen scale in PanelResize.size.
        result.size = CGSize(width: mix(size.width, next.size.width),
                             height: mix(size.height, next.size.height))
        for i in cells.indices {
            let a = cells[i], b = next.cells[i]
            let x = mix(a.frame.minX, b.frame.minX), y = mix(a.frame.minY, b.frame.minY)
            result.cells[i].frame = CGRect(x: x, y: y, width: mix(a.frame.maxX, b.frame.maxX) - x,
                                           height: mix(a.frame.maxY, b.frame.maxY) - y)
            result.cells[i].foot = mix(a.foot, b.foot)
            result.cells[i].width = mix(a.width, b.width)
        }
        return result
    }
}

struct PanelSizing {
    // A growing pet can spend the spare space first. Release unused space only
    // after a sustained dip, so a brief stop between commands doesn't move the row.
    private struct Allowance {
        var points: CGFloat = 0
        var smallerSince: TimeInterval?

        mutating func fit(_ ideal: CGFloat, minimum: CGFloat, now: TimeInterval, switching: Bool) -> CGFloat {
            if points < minimum {
                points = ideal
                smallerSince = nil
            } else if switching {
                return points
            } else if points - ideal >= 5 {
                let since = smallerSince ?? now
                smallerSince = since
                if now - since >= 2 {
                    points = ideal
                    smallerSince = nil
                }
            } else {
                smallerSince = nil
            }
            return points
        }
    }

    // Keep small, stable corrections separate from layout and hit testing.
    // All widths are in unscaled points, even during a panel resize.
    private struct RAMCorrection {
        var applied: Double?
        var lastPoll: TimeInterval?
        var pending: (first: Double, count: Int)?

        mutating func update(_ target: SizeTarget, in cell: PanelLayout.Cell,
                             poll: TimeInterval, complete: Bool) {
            func fits(_ width: Double) -> Bool {
                width <= target.width || (width <= cell.frame.width - 2 &&
                    width <= (cell.foot - cell.headroom) * cell.aspect)
            }
            // A previously corrected pet may have moved to a tighter slot.
            if let applied, !fits(applied) {
                self.applied = nil
                pending = nil
            }
            guard complete, let measured = target.measuredWidth else {
                pending = nil
                lastPoll = poll
                return
            }
            if let lastPoll {
                guard poll != lastPoll else { return }
                if poll < lastPoll || poll - lastPoll >= 3 { pending = nil }
            }
            lastPoll = poll
            guard abs(measured - (applied ?? target.width)) >= 0.4 else {
                pending = nil
                return
            }
            guard let candidate = pending, abs(measured - candidate.first) <= 0.1 else {
                pending = (measured, 1)
                return
            }
            pending = (candidate.first, candidate.count + 1)
            guard candidate.count + 1 == 5 else { return }
            pending = nil
            if fits(measured) { applied = measured == target.width ? nil : measured }
        }
    }

    private struct Reservation {
        var ram: SizeTarget
        var cpu: SizeTarget
        var horizontal = Allowance()
        var correction = RAMCorrection()
    }
    private var previous: [ProcessID: Reservation] = [:]
    private var lastLayout: PanelLayout?
    private struct PendingRefit {
        let since: TimeInterval
        var firstCompletePoll: TimeInterval?
        // nil means a full refit. A single row keeps the tallest safe
        // baseline observed over the entire qualifying minute.
        var foot: CGFloat?

        // A partial number can suggest spare space, but cannot confirm it.
        // Require two distinct complete polls since the last partial one.
        mutating func confirm(poll: TimeInterval, complete: Bool) -> Bool {
            guard complete else {
                firstCompletePoll = nil
                return false
            }
            if let firstCompletePoll { return firstCompletePoll != poll }
            firstCompletePoll = poll
            return false
        }
    }
    private var pendingRefit: PendingRefit?
    private var lastPoll: TimeInterval?
    private var lastControls: ControlPosition?

    // A held gesture can skip a poll even within the normal time gap.
    // Mouse-up may still use the latest value if it was the only queued poll.
    mutating func replacingSample(_ old: Date, with new: Date) {
        guard old != new, lastPoll != old.timeIntervalSinceReferenceDate else { return }
        pendingRefit = nil
        for id in previous.keys { previous[id]?.correction.pending = nil }
    }

    mutating func didWake() {
        pendingRefit = nil
        for id in previous.keys { previous[id]?.correction.pending = nil }
    }

    mutating func layout(_ snapshot: Snapshot, art: Artwork, metric: Metric = .ram,
                         showsLabels: Bool = true, demo: Bool = false, controls: ControlPosition = .top,
                         now simulatedTime: TimeInterval? = nil,
                         preferredScale: CGFloat = 1, available: CGSize? = nil,
                         allowRefit: @autoclosure () -> Bool = true) -> PanelLayout {
        // Replaying a fixture advances both clocks. In the app a redraw
        // advances uptime but cannot turn the same snapshot into a new poll.
        let now = simulatedTime ?? ProcessInfo.processInfo.systemUptime
        let poll = simulatedTime ?? snapshot.sampledAt.timeIntervalSinceReferenceDate
        let visible = snapshot.visible
        let hidden = snapshot.hiddenCount > 0
        let sameLineup = lastLayout?.demo == demo && lastLayout?.showsLabels == showsLabels &&
            lastLayout?.hasHidden == hidden && previous.count == visible.count &&
            visible.allSatisfy { previous[$0.id] != nil }
        let prior = sameLineup ? lastLayout : nil
        if let lastPoll, poll < lastPoll || poll - lastPoll >= 3 { pendingRefit = nil }
        if lastControls != controls || prior?.top != snapshot.gridTop || prior?.bottom != snapshot.sharedFootnoteHeight {
            pendingRefit = nil
        }
        let newPoll = lastPoll != poll
        lastPoll = poll
        lastControls = controls
        let switching = prior != nil && prior?.metric != metric
        var current: [ProcessID: Reservation] = [:]
        var minimumWidths: [CGFloat] = []
        // On small two-row grids, leave room for centering instead of
        // widening a whole column to accommodate a single long name.
        let nameLimit: CGFloat = (4...6).contains(visible.count) ? 74 : 100
        var edgeMinimums: [CGFloat] = []
        var freshCells: [PanelLayout.Cell] = []
        var alternateWidths: [CGFloat] = []
        var cells = visible.enumerated().map { index, session -> PanelLayout.Cell in
            let sprite = art.sprite(session.agent.species, session.tint ?? .sky, session.state)
            let ram = session.readings.value(.ram), cpu = session.readings.value(.cpu)
            var item: Reservation
            if let last = previous[session.id] {
                item = last
                if !sameLineup { item.horizontal = Allowance() }
                item.ram.update(base: sprite.base, metric: .ram, value: ram, capacity: snapshot.capacity, reduced: false)
                if item.ram.width != last.ram.width { item.correction = RAMCorrection() }
                item.cpu.update(base: sprite.base, metric: .cpu, value: cpu, capacity: snapshot.capacity, reduced: false)
            } else {
                item = Reservation(ram: SizeTarget(base: sprite.base, metric: .ram, value: ram, capacity: snapshot.capacity),
                                   cpu: SizeTarget(base: sprite.base, metric: .cpu, value: cpu, capacity: snapshot.capacity))
            }
            // Both readings share a place, but only the selected reading sizes the artwork.
            let width = metric == .ram ? item.ram.width : item.cpu.width
            if visible.count == 4 {
                alternateWidths.append(metric == .ram ? item.cpu.width : item.ram.width)
            }
            let reserved = max(item.ram.reservedWidth, item.cpu.width)
            let height: CGFloat = reserved / sprite.aspect
            var floor: CGFloat = 56
            if showsLabels {
                let font = NSFont.systemFont(ofSize: 14, weight: .semibold)
                let name = (session.label as NSString).size(withAttributes: [.font: font]).width
                floor = max(snapshot.estimate(for: session) == nil ? 68 : 80, min(nameLimit, ceil(name)) + 12)
            }
            // Spend the padding progressively between 120 MiB and 1 GiB.
            // Reserve both metrics so a switch never needs to move a target.
            let growth = RAMScale.growth(item.ram.reservedWidth / sprite.base)
            let minimum = max(floor, ceil(reserved + 6 - 4 * growth))
            minimumWidths.append(minimum)
            // At most six points of artwork beyond each side of the slot,
            // leaving three points of the outer inset at the panel edge.
            edgeMinimums.append(max(floor, minimum - (14 * growth).rounded(.down)))
            let ideal = max(floor, ceil(reserved + 14 - 10 * growth))
            let space = item.horizontal.fit(ideal, minimum: minimum, now: now, switching: switching)
            let priorFoot = prior?.cells[index].foot ?? 0
            // A cloud's mark sits beside its head. A crab needs room for
            // the mark above its raised claw, even when it falls asleep.
            let lift: CGFloat = session.agent.species == .cloud ? 2 : 0
            let clearance: CGFloat = session.agent.species == .crab ? 17 : 4.5
            let tightFoot = ceil((height + lift + clearance) / 4) * 4
            let comfortable: CGFloat = visible.count <= 4 ? max(clearance, 13) : 20
            let naturalFoot: CGFloat = min(max(88, tightFoot), ceil((height + lift + comfortable) / 4) * 4)
            var cell = PanelLayout.Cell(id: session.id, frame: CGRect(x: 0, y: 0, width: ideal, height: 0),
                                        width: width, foot: naturalFoot, aspect: sprite.aspect, headroom: lift + clearance)
            if visible.count >= 5 && !visible.count.isMultiple(of: 2) {
                cell.outline = sprite.outline
                cell.lift = lift
                cell.hop = session.state == .active ? 2.5 : 0
            }
            freshCells.append(cell)
            current[session.id] = item
            cell.frame.size.width = space
            if priorFoot >= height + cell.headroom { cell.foot = priorFoot }
            return cell
        }
        if cells.count == 4 {
            // Give a shorter row up to 12 pt above its marks. Only exchange
            // height on a cross-row drop. Ordinary dips wait for the refit.
            let tallest = freshCells.map(\.foot).max()!
            let crossed = prior.map { old in
                cells.prefix(2).contains { pet in old.cells.suffix(2).contains { $0.id == pet.id } }
            } ?? false
            let grew = prior.map { old in cells.indices.contains { cells[$0].foot > old.cells[$0].foot } } ?? false
            for i in cells.indices {
                let foot = min(tallest, freshCells[i].foot + 12)
                freshCells[i].foot = foot
                if prior == nil || crossed { cells[i].foot = foot }
                else if grew { cells[i].foot = max(cells[i].foot, foot) }
            }
        }
        var input = PanelLayout(cells: cells, metric: metric, showsLabels: showsLabels, hasHidden: hidden,
                                demo: demo, top: snapshot.gridTop, bottom: snapshot.sharedFootnoteHeight)
        var result = fitted(input, keeping: prior, minimums: minimumWidths, edgeMinimums: edgeMinimums,
                            alternateWidths: alternateWidths)

        // The two-second slot allowance is independent of the window. Compare
        // against a fresh fit using the same measured artwork, names,
        // both metrics and all current bars. No extra samples or timer.
        if let prior, cells.count > 1, prior.cells.map(\.id) == cells.map(\.id),
           !snapshot.scanFailed, visible.allSatisfy({ $0.readings.ramBytes != nil && $0.readings.cpuPercent != nil }) {
            input.cells = freshCells
            let fresh = fitted(input, keeping: nil, minimums: minimumWidths, edgeMinimums: edgeMinimums,
                               alternateWidths: alternateWidths)
            let small = fresh.placingControls(controls).panelSize
            let held = result.placingControls(controls).panelSize
            let full = small.width <= held.width && small.height <= held.height &&
                small.width * small.height <= held.width * held.height * 0.85
            let heightOnly = !full && cells.count <= 3 && held.height - small.height >= 24 &&
                result.cells[0].foot <= prior.cells[0].foot
            // One clock, one decision. Even a full refit that is still
            // waiting for confirmation takes precedence over spare height.
            if full || heightOnly {
                var pending = pendingRefit ?? PendingRefit(since: poll)
                if (pending.foot != nil) != heightOnly { pending = PendingRefit(since: poll) }
                if heightOnly { pending.foot = max(pending.foot ?? 0, fresh.cells[0].foot) }
                let complete = visible.allSatisfy { !$0.readings.partialRAM && !$0.readings.partialCPU }
                let confirmed = pending.confirm(poll: poll, complete: complete)
                pendingRefit = pending
                if newPoll, confirmed, poll - pending.since >= 60, !switching, allowRefit() {
                    if let foot = pending.foot {
                        var reduced = result
                        for i in reduced.cells.indices { reduced.cells[i].foot = foot }
                        reduced.placeRows()
                        let size = reduced.placingControls(controls).panelSize
                        let scale = PanelResize.fit(preferredScale, base: held, available: available)
                        if prior.cells.map(\.frame.midX) == result.cells.map(\.frame.midX),
                           prior.size.width == result.size.width, held.height - size.height >= 24,
                           scale == PanelResize.fit(preferredScale, base: size, available: available),
                           reduced.cells.allSatisfy({ $0.width / $0.aspect + $0.headroom <= foot }) {
                            result = reduced
                            pendingRefit = nil
                        }
                    } else {
                        result = fresh
                        for cell in freshCells {
                            current[cell.id]?.horizontal = Allowance(points: cell.frame.width)
                        }
                        pendingRefit = nil
                    }
                }
            } else { pendingRefit = nil }
        } else { pendingRefit = nil }
        // Staggered rows pool padding, so an individual reservation can be
        // wider than its slot. Keep it intact for the next reading.
        for cell in result.cells where !result.staggeredRows {
            if let reserved = current[cell.id]?.horizontal.points, reserved > cell.frame.width {
                current[cell.id]?.horizontal.points = cell.frame.width
            }
        }
        // Save the uncorrected layout first. Only the returned artwork can
        // change, never a later reservation, centering pass or drop slot.
        lastLayout = result
        for (i, session) in visible.enumerated() {
            guard var item = current[session.id] else { continue }
            item.correction.update(item.ram, in: result.cells[i], poll: poll,
                                   complete: !snapshot.scanFailed && !session.readings.partialRAM)
            if metric == .ram, let applied = item.correction.applied {
                result.cells[i].width = applied
            }
            current[session.id] = item
        }
        previous = current
        return result.placingControls(controls)
    }

    private func fitted(_ input: PanelLayout, keeping prior: PanelLayout?,
                        minimums: [CGFloat], edgeMinimums: [CGFloat], alternateWidths: [CGFloat]) -> PanelLayout {
        var result = input
        let cells = input.cells
        var minimumWidths = minimums
        // Within a row any two pets can become neighbors. Reserve their
        // combined half-widths, plus room for the outer artwork and labels.
        func spacing(_ row: Range<Int>) -> CGFloat {
            let pair = minimumWidths[row].sorted(by: >).prefix(2)
            return max(edgeMinimums[row].max()!, ceil(pair.reduce(0, +) / 2))
        }
        var fivePetFit: CGFloat = 0
        var fitting = prior
        if cells.count == 5 {
            // Two lower slots can spread into the spare third column. The
            // upper row alone decides whether three slots need more width.
            let free = floor((result.minimumBarWidth - 18) / 3)
            let upper = max(spacing(0..<3), free)
            let lower = max(upper, spacing(3..<5))
            minimumWidths = [upper, upper, upper, lower, lower]
            // Undo an expansion when the large pet moves back down. A mere
            // dip in readings still keeps the window at its existing width.
            if let prior, lower > upper, prior.cells[0].frame.width - upper >= 5,
               cells.suffix(2).contains(where: { pet in prior.cells.prefix(3).contains { $0.id == pet.id } }) {
                fitting = nil
            }
        } else if result.staggeredRows || (cells.count == 6 && prior == nil) {
            let distance = spacing(cells.indices)
            if result.staggeredRows {
                minimumWidths = Array(repeating: distance, count: cells.count)
            } else {
                // A newly filled sixth slot must not make the window narrower
                // than a five-pet grid. Do not re-fit on ordinary samples.
                let five = cells.map(\.frame.width).sorted(by: >).prefix(5)
                fivePetFit = 18 + 3 * max(distance, ceil(five.reduce(0, +) / 5))
            }
        }
        // Keep a fitting set of columns across reorders. Same-row moves
        // should not disturb the opposite row just to redistribute padding.
        if let prior = fitting, prior.hasTwoRows, cells.indices.allSatisfy({ i in
            previous[cells[i].id]?.horizontal.points == cells[i].frame.width &&
                minimumWidths[i] <= prior.cells[i].frame.width &&
                (cells.count == 4 || cells[i].foot <= prior.cells[i].foot)
        }) {
            result.size = prior.size
            for i in cells.indices { result.cells[i].frame = prior.cells[i].frame }
            if cells.count == 4 { result.placeRows() }
        } else {
            result.arrange(keeping: fitting, minimumWidths: minimumWidths, fivePetFit: fivePetFit,
                           alternateWidths: alternateWidths)
        }
        return result
    }
}

extension Snapshot {
    func layout(art: Artwork, metric: Metric = .ram, showsLabels: Bool = true, demo: Bool = false,
                controls: ControlPosition = .top) -> PanelLayout {
        var sizing = PanelSizing()
        return sizing.layout(self, art: art, metric: metric, showsLabels: showsLabels, demo: demo, controls: controls)
    }
}

/// Core Animation and pointer hit testing share this smoothstep curve. Sample
/// the in-flight grid only when an event or another reading interrupts it.
struct PanelMotion {
    let start: PanelLayout
    let began: TimeInterval
    let duration: TimeInterval

    func current(to end: PanelLayout, at now: TimeInterval) -> PanelLayout {
        start.interpolated(to: end, progress: (now - began) / duration)
    }
}

extension PanelLayout {
    // The system can clamp either edge and can shrink a large panel to fit.
    // Convert through the actual frames instead of assuming an anchored edge.
    func projected(from old: CGRect, scale oldScale: CGFloat,
                   into frame: CGRect, scale newScale: CGFloat, size: CGSize) -> Self {
        var start = self
        start.size = size
        let ratio = oldScale / newScale
        let dx = (old.minX - frame.minX) / newScale
        let dy = (frame.maxY - old.maxY) / newScale + top * (ratio - 1)
        for i in cells.indices {
            let cell = cells[i]
            start.cells[i].frame = cell.frame.applying(CGAffineTransform(scaleX: ratio, y: ratio))
                .offsetBy(dx: dx, dy: dy)
            start.cells[i].width = cell.width * ratio
            start.cells[i].foot = cell.foot * ratio
        }
        return start
    }
}
