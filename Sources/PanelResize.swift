import Foundation

enum PanelCorner: CaseIterable {
    case topLeft, topRight, bottomLeft, bottomRight

    var left: Bool { self == .topLeft || self == .bottomLeft }
    var top: Bool { self == .topLeft || self == .topRight }

    // Logical coordinates start at the top left, just like the grid.
    static let side: CGFloat = 18

    func region(in size: CGSize) -> CGRect {
        let side = Self.side
        return CGRect(x: left ? 0 : size.width - side, y: top ? 0 : size.height - side,
                      width: side, height: side)
    }
}

extension PanelLayout {
    // Only this layout puts a pet's amount beside the bottom corners.
    var readingsAtBottomEdge: Bool { count > 1 && showsLabels && !barBelow && bottom == 0 }

    // With the controls below, the upper-right pet can put its sleep
    // mark or sparkle inside the resize square. Reserve just the part
    // inside its cell, keeping both outer margins available to resize.
    var upperRightPetOverlap: CGRect? {
        guard barBelow, top == 0 else { return nil }
        let corner = PanelCorner.topRight.region(in: panelSize)
        // The mark sits at least 11 pt inside the cell. Leave the outer
        // half point to the grip so a press on the seam stays a resize
        // even after converting to fractional zoom and back.
        guard let cell = cells.first(where: { $0.frame.intersects(corner) }) else { return nil }
        let overlap = cell.frame.insetBy(dx: 0.5, dy: 0).intersection(corner)
        return overlap.isEmpty ? nil : overlap
    }

    // Growth on one axis can force the other axis to shrink on a small
    // display. Move the window and its hit targets together in that case.
    func needsFrameSteps(to next: Self, preferredScale: CGFloat, available: CGSize?) -> Bool {
        func fitted(_ panel: CGSize) -> CGSize {
            let zoom = PanelResize.fit(preferredScale, base: panel, available: available)
            return PanelResize.size(panel, scale: zoom)
        }
        let before = fitted(panelSize), after = fitted(next.panelSize)
        return size.width > next.size.width || size.height > next.size.height ||
               before.width > after.width || before.height > after.height
    }

    // AppKit cursor rectangles and mouse-down must agree, including the
    // L-shaped space around a button near a corner. Use logical points here.
    func resizeRegions(_ corner: PanelCorner) -> [CGRect] {
        let bounds = corner.region(in: panelSize)
        if readingsAtBottomEdge && !corner.top {
            // Follow the grip in one-point steps. AppKit requires rectangles
            // for its cursors. Keep a continuous strip along either edge.
            return (0..<Int(PanelCorner.side)).map { row in
                let width = min(bounds.width, 22 - CGFloat(row))
                return CGRect(x: corner.left ? bounds.minX : bounds.maxX - width,
                              y: bounds.maxY - CGFloat(row + 1), width: width, height: 1)
            }
        }
        var pieces = [bounds]
        let pet = corner == .topRight ? upperRightPetOverlap : nil
        for target in [minimizeRect, overflowRect, switchRect, pet].compactMap({ $0 }) {
            pieces = pieces.flatMap { rect -> [CGRect] in
                let cut = rect.intersection(target)
                guard !cut.isEmpty else { return [rect] }
                return [
                    CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: cut.minY - rect.minY),
                    CGRect(x: rect.minX, y: cut.maxY, width: rect.width, height: rect.maxY - cut.maxY),
                    CGRect(x: rect.minX, y: cut.minY, width: cut.minX - rect.minX, height: cut.height),
                    CGRect(x: cut.maxX, y: cut.minY, width: rect.maxX - cut.maxX, height: cut.height)
                ].filter { !$0.isEmpty }
            }
        }
        return pieces
    }
}

extension PanelMotion {
    // Both endpoints can miss the corner while the cell crosses it midway.
    // Only watch motion whose swept bounds can reach that corner.
    func canMoveResizeBoundary(to end: PanelLayout) -> Bool {
        guard end.barBelow, end.top == 0, start.cells.count == end.cells.count else { return false }
        let corner = PanelCorner.topRight.region(in: end.panelSize)
        return zip(start.cells, end.cells).contains { a, b in
            a.frame != b.frame && a.frame.union(b.frame).intersects(corner)
        }
    }
}

/// One gesture, measured against the original frame in screen coordinates.
/// Changing the panel beneath the pointer must never feed back into its delta.
struct PanelResize {
    static let range: ClosedRange<CGFloat> = 0.85...1.75
    let corner: PanelCorner
    let original: CGRect
    let pointer: CGPoint
    let base: CGSize
    let scale: CGFloat
    let screen: CGRect?

    static func bounded(_ scale: CGFloat) -> CGFloat {
        guard scale.isFinite else { return 1 }
        return min(range.upperBound, max(range.lowerBound, scale))
    }

    static func fit(_ scale: CGFloat, base: CGSize, available: CGSize?) -> CGFloat {
        guard let available, available.width > 0, available.height > 0,
              base.width > 0, base.height > 0 else { return bounded(scale) }
        return min(bounded(scale), floor(available.width) / base.width, floor(available.height) / base.height)
    }

    static func size(_ base: CGSize, scale: CGFloat) -> CGSize {
        CGSize(width: (base.width * scale).rounded(), height: (base.height * scale).rounded())
    }

    func update(at location: CGPoint) -> (scale: CGFloat, frame: CGRect) {
        guard location != pointer else { return (scale, original) }
        // Project onto the diagonal. A small wobble perpendicular to the
        // drag cannot change the aspect ratio or reverse the direction.
        let dx = (location.x - pointer.x) * (corner.left ? -1 : 1)
        let dy = (location.y - pointer.y) * (corner.top ? 1 : -1)
        let change = (dx * base.width + dy * base.height) / (base.width * base.width + base.height * base.height)
        let room = screen.map {
            CGSize(width: corner.left ? original.maxX - $0.minX : $0.maxX - original.minX,
                   height: corner.top ? $0.maxY - original.minY : original.maxY - $0.minY)
        }
        let value = Self.fit(scale + change, base: base, available: room)
        // The original frame has already been rounded to screen points.
        // At a flush edge, fitting a fractional point can otherwise shrink
        // a panel on an outward pull and save a smaller preference.
        if change >= 0, value <= scale { return (scale, original) }
        let size = Self.size(base, scale: value)
        let origin = CGPoint(x: corner.left ? original.maxX - size.width : original.minX,
                             y: corner.top ? original.minY : original.maxY - size.height)
        return (value, CGRect(origin: origin, size: size))
    }
}
