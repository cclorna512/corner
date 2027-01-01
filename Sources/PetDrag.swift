import Foundation

/// All hit testing uses the original grid, even while the two pets preview
/// their new positions. Points are measured from the top left of the panel.
struct PetDrag: Equatable {
    enum Action: Equatable {
        case inspect(ProcessID)
        case swap(ProcessID, ProcessID)
        case setHidden(ProcessID, Bool)
        case cancel
    }

    private let ids: [ProcessID]
    private let layout: PanelLayout?
    private let top: CGFloat
    private let bottom: CGFloat
    private let start: CGPoint
    let sourceIndex: Int?
    let sourceID: ProcessID
    var fromList: Bool { sourceIndex == nil }
    // Returning to the source and moving over empty space both cancel the
    // swap, but only the first still has a slot for the lifted caption.
    private var hoveredIndex: Int?
    var targetIndex: Int? { hoveredIndex == sourceIndex ? nil : hoveredIndex }
    private(set) var offset = CGSize.zero
    private(set) var isDragging = false
    private(set) var outsideGrid = false
    var overDestination = false

    var showsGridPreview: Bool {
        guard isDragging, !outsideGrid, !overDestination, let layout, !fromList, !layout.isPill else { return false }
        return !layout.showsLabels || hoveredIndex != nil
    }

    // In a staggered grid, a straight drag would straddle two pets until
    // release. Guide the artwork sideways without changing pointer hit tests.
    var guidedTarget: Int? {
        guard let layout, layout.staggeredRows, let sourceIndex, let targetIndex,
              layout.cells[sourceIndex].frame.minY != layout.cells[targetIndex].frame.minY else { return nil }
        return targetIndex
    }

    var previewX: CGFloat {
        guard let layout, let sourceIndex, let guidedTarget else { return offset.width }
        let distance = layout.center(guidedTarget).x - layout.center(sourceIndex).x
        // A swollen pet can already be close to the next one. Only allow
        // sideways motion that leaves their artwork clear of each other.
        let drift = (offset.width - distance) * 0.2
        let neighbor = guidedTarget + (drift < 0 ? -1 : 1)
        let width = layout.previewCell(sourceIndex, in: guidedTarget).width
        let center = layout.center(guidedTarget).x
        let edge = drift < 0 ? center : layout.size.width - center
        var room: CGFloat = min(6, max(0, edge - width / 2 - 3))
        if layout.cells.indices.contains(neighbor), layout.center(neighbor).y == layout.center(guidedTarget).y {
            let spacing = abs(layout.center(neighbor).x - layout.center(guidedTarget).x)
            let occupied = (width + layout.cells[neighbor].width) / 2
            room = min(room, max(0, spacing - occupied - 2))
        }
        return distance + min(room, max(-room, drift))
    }

    // Constrain only the lifted preview, using the bottom of the whole grid
    // even between targets. Four-pet rows can have different slot heights.
    var previewY: CGFloat {
        guard let layout, layout.showsLabels, !layout.isPill, let sourceIndex,
              let last = layout.cells.last else { return offset.height }
        let height = layout.cells[targetIndex ?? sourceIndex].frame.height
        return min(offset.height, last.frame.maxY - layout.center(sourceIndex).y - height / 2)
    }

    init?(snapshot: Snapshot, layout: PanelLayout?, point: CGPoint, hidden: ProcessID? = nil) {
        ids = snapshot.visible.map(\.id)
        self.layout = layout
        top = snapshot.gridTop
        bottom = snapshot.sharedFootnoteHeight
        start = point
        if let hidden {
            guard snapshot.hidden.contains(where: { $0.id == hidden }) else { return nil }
            sourceIndex = nil
            sourceID = hidden
        } else {
            guard let layout, layout.cells.map(\.id) == ids,
                  let index = layout.petIndex(at: CGPoint(x: point.x, y: point.y - top)) else { return nil }
            sourceIndex = index
            sourceID = ids[index]
        }
    }

    func matches(_ snapshot: Snapshot, showsLabels: Bool) -> Bool {
        guard ids == snapshot.visible.map(\.id), top == snapshot.gridTop,
              bottom == snapshot.sharedFootnoteHeight else { return false }
        if fromList { return snapshot.hidden.contains { $0.id == sourceID } }
        return layout?.showsLabels == showsLabels && layout?.hasHidden == (snapshot.hiddenCount > 0)
    }

    mutating func move(to point: CGPoint) {
        let delta = CGSize(width: point.x - start.x, height: point.y - start.y)
        if !isDragging && hypot(delta.width, delta.height) < 5 { return }
        isDragging = true
        offset = delta
        guard let sourceIndex, let layout else { return }
        outsideGrid = !CGRect(x: 0, y: 0, width: layout.size.width,
                              height: layout.size.height + top + bottom).contains(point)
        if outsideGrid {
            hoveredIndex = nil
            return
        }
        hoveredIndex = layout.dropIndex(at: CGPoint(x: point.x, y: point.y - top),
                                        from: sourceIndex, previous: targetIndex)
    }

    var action: Action {
        guard isDragging else { return .inspect(sourceID) }
        if overDestination { return .setHidden(sourceID, !fromList) }
        guard let targetIndex else { return .cancel }
        return .swap(sourceID, ids[targetIndex])
    }
}

extension PanelLayout {
    fileprivate func dropIndex(at point: CGPoint, from source: Int, previous: Int?) -> Int? {
        if let edge = overhang(at: point) { return edge }
        let hit = cells.firstIndex { $0.frame.contains(point) }
        // A straight vertical drag in staggered rows lands right on a seam.
        // Keep the highlighted neighbor through small sideways hand movements.
        let row = cells[source].frame
        guard staggeredRows, point.y < row.minY || point.y >= row.maxY else { return hit }
        let tolerance: CGFloat = 6
        if let previous, cells[previous].frame.insetBy(dx: -tolerance, dy: 0).contains(point) {
            return previous
        }
        // The two outer upper centers are on the edges of the shorter row.
        guard hit == nil, point.y >= row.maxY else { return hit }
        return cells.indices.first { cells[$0].frame.insetBy(dx: -tolerance, dy: 0).contains(point) }
    }

    func overhang(at point: CGPoint) -> Int? {
        guard staggeredRows else { return nil }
        for (index, cell) in cells.enumerated() where cell.width > cell.frame.width && !cell.frame.contains(point) {
            let height = cell.width / cell.aspect
            let body = CGRect(x: cell.frame.midX - cell.width / 2,
                              y: cell.frame.minY + cell.foot - cell.lift - height, width: cell.width, height: height)
            if point.x >= body.minX - 0.5, point.x <= body.maxX + 0.5,
               cell.outline?.contains(point, in: body, hop: cell.hop) == true { return index }
        }
        return nil
    }

    func petIndex(at point: CGPoint) -> Int? {
        if isPill {
            // The label, switch and margins retain their normal behavior.
            return CGRect(x: 6, y: 6, width: 108, height: size.height - 12).contains(point) ? 0 : nil
        }
        return overhang(at: point) ?? cells.firstIndex { $0.frame.contains(point) }
    }
}
