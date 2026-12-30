import SwiftUI

/// The approach strip protects a cursor moving onto the list. A cursor parked
/// outside it should not reserve space indefinitely. Check at render time,
/// without a mouse monitor or a timer.
struct ListApproach {
    private var edge: (point: CGPoint, began: TimeInterval)?

    static func near(_ list: CGRect, pointer: CGPoint) -> Bool {
        list.insetBy(dx: -24, dy: -10).contains(pointer)
    }

    mutating func protects(_ list: CGRect, pointer: CGPoint, now: TimeInterval) -> Bool {
        if list.contains(pointer) {
            edge = nil
            return true
        }
        guard Self.near(list, pointer: pointer) else {
            edge = nil
            return false
        }
        if let edge, hypot(pointer.x - edge.point.x, pointer.y - edge.point.y) < 3 {
            return now - edge.began < 0.5
        }
        edge = (pointer, now)
        return true
    }
}

/// A temporary destination never shares screen space with the pet grid.
/// A list opened explicitly can still be moved by the user.
enum HideTarget: Equatable {
    case list(CGRect)
    case compact(CGRect)
    case unavailable

    static let compactSize = CGSize(width: 120, height: 44)
    private static let clearance: CGFloat = 4

    static func displaced(_ list: CGRect, by grid: CGRect) -> Bool {
        grid.insetBy(dx: -clearance, dy: 0).intersects(list)
    }

    // When a new lineup replaces a short bar, only the axis facing the
    // list is constrained. The grid can grow along the other screen axis.
    static func gridRoom(_ grid: CGRect, keeping list: CGRect, available: CGSize?) -> CGSize {
        guard let available else { return grid.size }
        if grid.maxX <= list.minX || list.maxX <= grid.minX {
            return CGSize(width: grid.width, height: available.height)
        }
        return CGSize(width: available.width, height: grid.height)
    }

    var frame: CGRect? {
        switch self {
        case .list(let rect), .compact(let rect): rect
        case .unavailable: nil
        }
    }

    /// nil leaves an existing, unobstructed list alone. If the inspector
    /// covers pets, move it out of the way even for a direct swap.
    static func temporary(grid: CGRect, screen: CGRect, listSize: CGSize,
                          inspector: CGRect?, showingList: Bool, outside: Bool) -> Self? {
        let overlaps = inspector?.intersects(grid) == true
        guard overlaps || (outside && !(showingList && inspector != nil)) else { return nil }
        if let rect = adjacent(listSize, grid: grid, screen: screen) { return .list(rect) }
        if let rect = adjacent(compactSize, grid: grid, screen: screen) { return .compact(rect) }
        return .unavailable
    }

    // Only for the user-opened list. A temporary drag destination must
    // always use the current grid and the ordinary clearance.
    static func openList(_ size: CGSize, grid: CGRect, screen: CGRect,
                         previous: CGRect?, pointer: CGPoint) -> CGRect? {
        let minimumWidth = size.width - 16 // can borrow 8 pt of padding per side
        if let previous, (minimumWidth...size.width).contains(previous.width),
           ListApproach.near(previous, pointer: pointer), screen.contains(previous) {
            // Even an overlapping fallback is already a live click target.
            // Scroll new rows inside it. Growing from the bottom, borrowing
            // side padding or switching sides can retarget a row or its eye.
            return previous
        }
        // Prefer a clear side even when the normal 10 pt gap won't fit.
        // Never put the inspector over a grip to gain the last few points.
        let y = max(screen.minY, min(grid.minY, screen.maxY - size.height))
        for left in [true, false] {
            let room = left ? grid.minX - screen.minX : screen.maxX - grid.maxX
            let width = min(size.width, floor(room - clearance))
            guard width >= minimumWidth else { continue }
            let gap = min(10, room - width)
            let x = left ? grid.minX - width - gap : grid.maxX + gap
            let rect = CGRect(x: x, y: y, width: width, height: size.height)
            if screen.contains(rect) { return rect }
        }
        return adjacent(size, grid: grid, screen: screen)
    }

    static func adjacent(_ size: CGSize, grid: CGRect, screen: CGRect) -> CGRect? {
        let gap: CGFloat = 10
        let x = max(screen.minX, min(grid.minX, screen.maxX - size.width))
        let y = max(screen.minY, min(grid.minY, screen.maxY - size.height))
        let origins = [
            CGPoint(x: grid.minX - size.width - gap, y: y),
            CGPoint(x: grid.maxX + gap, y: y),
            CGPoint(x: x, y: grid.maxY + gap),
            CGPoint(x: x, y: grid.minY - size.height - gap)
        ]
        return origins.lazy.map { CGRect(origin: $0, size: size) }.first { screen.contains($0) }
    }
}

struct HidePetTarget: View {
    let highlighted: Bool
    var still = false

    var body: some View {
        Glass(offscreen: still, inspector: true) {
            Label("Hide Pet", systemImage: "eye.slash")
                .font(.system(size: 13, weight: .semibold))
                .frame(width: HideTarget.compactSize.width, height: HideTarget.compactSize.height)
        }
        .overlay { if highlighted { DropOutline(radius: 22) } }
    }
}
