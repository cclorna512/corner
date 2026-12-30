import AppKit

@MainActor
final class CornerPanel: NSPanel {
    var onKey: ((UInt16) -> Bool)?
    var onPreview: ((PetDrag?) -> Void)?
    var onAction: ((PetDrag.Action) -> Void)?
    var onDragMoved: ((PetDrag, CGPoint) -> Void)?
    var destinationFrame: (() -> CGRect?)?
    var onMinimize: (() -> Void)?
    var onMenu: ((NSEvent) -> Void)?
    var onShowHidden: (() -> Void)?
    var onListScroll: (() -> Void)?
    var onGridPress: (() -> Void)?
    var onResize: ((_ scale: CGFloat, _ finished: Bool) -> Void)?
    private var resize: PanelResize?
    private var releasedAt: Date?

    // A release can be lost to another window or Space. Give a queued
    // mouse-up a chance to arrive, even when a sample is already waiting.
    func recoverInterruptedPress(at poll: Date, buttons: Int = NSEvent.pressedMouseButtons) {
        guard pet != nil || pressed != nil || windowAnchor != nil, buttons & 1 == 0 else {
            releasedAt = nil
            return
        }
        guard let first = releasedAt else {
            releasedAt = poll
            return
        }
        guard first != poll else { return }
        releasedAt = nil
        windowAnchor = nil
        pressed = nil
        cancelPetDrag()
    }

    private(set) var gridScale: CGFloat = 1
    var resizingGrid: Bool { resize != nil }
    override var canBecomeKey: Bool { onKey != nil }

    private var grid: Snapshot?
    private var list: Snapshot?
    let rowTargets = NSHashTable<SessionRowTarget>.weakObjects()
    let eyeTargets = NSHashTable<SessionRowTarget>.weakObjects()
    private var layout: PanelLayout?
    private let cursorClock: () -> TimeInterval
    private var movingCorner: (timer: Timer, motion: PanelMotion, overlap: CGRect?)?
    private var pet: PetDrag?
    private var windowAnchor: CGPoint?
    private var minimizeRect: CGRect?
    private var overflowRect: CGRect?
    private enum PanelButton { case minimize, overflow, eye(ProcessID, hide: Bool) }
    private var pressed: PanelButton?
    var hasInteraction: Bool { pet != nil || pressed != nil || windowAnchor != nil || resizingGrid }
    var movingList: Bool { list != nil && windowAnchor != nil }
    var isDraggingPet: Bool { pet?.isDragging == true }

    init(petPanel: Bool = false, cursorClock: @escaping () -> TimeInterval = CACurrentMediaTime) {
        self.cursorClock = cursorClock
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        hidesOnDeactivate = false
        // The Window Server can start a background drag before sendEvent
        // sees the first movement. Grid windows handle movement explicitly.
        isMovableByWindowBackground = !petPanel
        isMovable = !petPanel
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isReleasedWhenClosed = false
    }

    func setGrid(_ snapshot: Snapshot?, layout: PanelLayout?, scale: CGFloat = 1, motion: PanelMotion? = nil) {
        if snapshot == nil { cancelResize() }
        let oldOverlap = cursorOverlap
        movingCorner?.timer.invalidate()
        movingCorner = nil
        if let layout, let motion, motion.canMoveResizeBoundary(to: layout) {
            let now = cursorClock()
            if now < motion.began + motion.duration {
                let timer = Timer(timeInterval: 1.0 / 60, target: self, selector: #selector(trackCorner(_:)),
                                  userInfo: nil, repeats: true)
                movingCorner = (timer, motion, motion.current(to: layout, at: now).upperRightPetOverlap)
                RunLoop.main.add(timer, forMode: .common)
            }
        }
        let previous = self.layout
        self.layout = layout
        let cursorChanged = gridScale != scale || previous?.panelSize != layout?.panelSize ||
            previous?.readingsAtBottomEdge != layout?.readingsAtBottomEdge || oldOverlap != cursorOverlap ||
            previous?.switchRect != layout?.switchRect || overflowRect != layout?.overflowRect ||
            minimizeRect != layout?.minimizeRect
        gridScale = scale
        let rect = layout?.minimizeRect
        let chip = layout?.overflowRect
        if minimizeRect != rect || overflowRect != chip { pressed = nil }
        minimizeRect = rect
        overflowRect = chip
        validateDrag(snapshot, showsLabels: layout?.showsLabels ?? true)
        let nativeMove = snapshot == nil || (snapshot?.visible.isEmpty == true && onResize == nil)
        if isMovable != nativeMove { isMovable = nativeMove }
        if isMovableByWindowBackground != nativeMove { isMovableByWindowBackground = nativeMove }
        grid = nativeMove ? nil : snapshot
        if nativeMove { windowAnchor = nil }
        if cursorChanged, let contentView { invalidateCursorRects(for: contentView) }
    }

    private var cursorOverlap: CGRect? {
        if let movingCorner { return movingCorner.overlap }
        return layout?.upperRightPetOverlap
    }

    // Core Animation moves the pets without relaying out the window. Ask
    // AppKit to refresh only when the visible cutout actually changes.
    @objc private func trackCorner(_ timer: Timer) {
        guard let movingCorner, timer === movingCorner.timer, let layout else { timer.invalidate(); return }
        let now = cursorClock()
        if now >= movingCorner.motion.began + movingCorner.motion.duration {
            timer.invalidate()
            self.movingCorner = nil
        } else {
            self.movingCorner?.overlap = movingCorner.motion.current(to: layout, at: now).upperRightPetOverlap
        }
        if movingCorner.overlap != cursorOverlap, let contentView { invalidateCursorRects(for: contentView) }
    }

    func resizeRegions(_ corner: PanelCorner) -> [CGRect] {
        guard onResize != nil, let layout else { return [] }
        // AppKit can re-register between ticks. Remember the cutout it
        // actually received so even a delayed final tick can clear it.
        if corner == .topRight, let movingCorner {
            let shown = movingCorner.motion.current(to: layout, at: cursorClock())
            self.movingCorner?.overlap = shown.upperRightPetOverlap
            return shown.resizeRegions(corner)
        }
        return layout.resizeRegions(corner)
    }

    // A Space change or another window can take the release. Check only
    // at refresh time, never infer completion from a slow or stationary drag.
    func holdResize(buttons: Int = NSEvent.pressedMouseButtons, interrupted: Bool = false) -> Bool {
        guard resizingGrid else { return false }
        if !interrupted && buttons & 1 != 0 { return true }
        cancelResize()
        return false
    }

    func setList(_ snapshot: Snapshot?) {
        validateDrag(snapshot, showsLabels: true)
        if case .eye = pressed, list?.hidden.map(\.id) != snapshot?.hidden.map(\.id) ||
            list?.visible.map(\.id) != snapshot?.visible.map(\.id) {
            pressed = nil
        }
        list = snapshot
        let nativeMove = snapshot == nil
        if isMovableByWindowBackground != nativeMove { isMovableByWindowBackground = nativeMove }
        if isMovable != nativeMove { isMovable = nativeMove }
        if nativeMove { windowAnchor = nil }
    }

    // A bulk exit can remove every marker in a scrolled viewport. The
    // remaining inert space still needs the actual offset until release.
    private var listScroll: NSScrollView? {
        func find(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            for child in view.subviews {
                if let scroll = find(child) { return scroll }
            }
            return nil
        }
        return rowTargets.anyObject?.enclosingScrollView ?? contentView.flatMap(find)
    }

    // Capture from the same clipped row bounds as a press. Include the eye
    // button and approaches from either side, not just the inspect button.
    func listPosition(keeping prior: HiddenListPosition?, at pointer: CGPoint,
                      next: Snapshot) -> HiddenListPosition? {
        guard let list else { return nil }
        let before = list.hidden.map(\.id), after = next.hidden.map(\.id)
        if prior == nil && before == after { return nil }
        let scroll = listScroll?.documentVisibleRect.minY ?? 0
        // A scrollbar drag or keyboard scroll also releases a previous hold.
        if let prior, abs(scroll - prior.scroll) > 0.5 { return nil }
        guard before != after else { return prior }
        let y = convertPoint(fromScreen: pointer).y
        let target = rowTargets.allObjects.first { row in
            row.contains(windowPoint: CGPoint(x: row.convert(row.bounds, to: nil).midX, y: y))
        }
        let height = HiddenSessionsView.rowHeight
        let id: ProcessID, index: Int, slot: Int
        if let target, let original = before.firstIndex(of: target.id) {
            id = target.id
            index = original
            slot = prior?.slot(for: original) ?? original
        } else if let prior, prior.vacant {
            // A second arrival must not fill the vacancy under the pointer.
            id = prior.id
            index = prior.index
            slot = prior.leading + prior.index
        } else { return nil }
        let top = CGFloat(slot) * height - scroll
        let held = HiddenListPosition(id: id, index: index, rowTop: top, viewport: frame.size, hidden: after)
        // The window itself stays pinned independently of row adjustments.
        if !held.vacant, held.leading == 0, held.trailing == 0, held.scroll == scroll { return nil }
        return held
    }

    func alignList(to position: HiddenListPosition) {
        guard let contentView else { return }
        contentView.layoutSubtreeIfNeeded()
        guard let scroll = listScroll,
              abs(scroll.documentVisibleRect.minY - position.scroll) > 0.5 else { return }
        scroll.contentView.scroll(to: CGPoint(x: 0, y: position.scroll))
        scroll.reflectScrolledClipView(scroll.contentView)
        contentView.layoutSubtreeIfNeeded()
    }

    private func validateDrag(_ snapshot: Snapshot?, showsLabels: Bool) {
        if let pet, snapshot.map({ pet.matches($0, showsLabels: showsLabels) }) != true {
            cancelPetDrag()
        }
    }

    func cancelPetDrag() {
        if case .eye = pressed { pressed = nil }
        guard pet != nil else { return }
        pet = nil
        onPreview?(nil)
    }

    func cancelResize() {
        resize = nil
    }

    // SwiftUI supplies the normal cell menus. Outside the cell its neighbor
    // would receive the click, so use the same IDs as the drag hit test.
    func edgeMenu(at point: CGPoint) -> NSMenu? {
        guard let layout, let index = layout.overhang(at: CGPoint(x: point.x, y: point.y - layout.top)) else { return nil }
        let id = layout.cells[index].id
        let menu = NSMenu()
        func append(_ title: String, _ action: PetDrag.Action) {
            let item = menu.addItem(withTitle: title, action: #selector(choosePetAction), keyEquivalent: "")
            item.target = self
            item.representedObject = action
        }
        append("Hide Pet", .setHidden(id, true))
        menu.addItem(.separator())
        if index > 0 { append("Move Earlier", .swap(id, layout.cells[index - 1].id)) }
        if index + 1 < layout.count { append("Move Later", .swap(id, layout.cells[index + 1].id)) }
        return menu
    }

    @objc private func choosePetAction(_ item: NSMenuItem) {
        if let action = item.representedObject as? PetDrag.Action { onAction?(action) }
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown: releasedAt = nil
        case .scrollWheel where list != nil && !hasInteraction: onListScroll?()
        default: break
        }
        if event.type == .leftMouseDown || event.type == .rightMouseDown {
            // A release can be lost to another window or Space.
            cancelPetDrag()
            cancelResize()
            windowAnchor = nil
            pressed = nil
            onGridPress?()
        }
        if event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control)),
           let onMenu, minimizeRect?.contains(topLeftPoint(event)) == true {
            onMenu(event)
            return
        }
        if event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control)),
           let contentView, let menu = edgeMenu(at: topLeftPoint(event)) {
            NSMenu.popUpContextMenu(menu, with: event, for: contentView)
            return
        }
        switch event.type {
        case .leftMouseDown, .leftMouseDragged, .leftMouseUp:
            if handlePointer(event) { return }
        case .keyDown:
            if event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
               onKey?(event.keyCode) == true { return }
        default: break
        }
        super.sendEvent(event)
    }

    private func topLeftPoint(_ event: NSEvent) -> CGPoint {
        let local = event.locationInWindow
        return CGPoint(x: local.x / gridScale, y: (frame.height - local.y) / gridScale)
    }

    private func handlePointer(_ event: NSEvent) -> Bool {
        let local = event.locationInWindow
        let point = topLeftPoint(event)
        if let resize {
            let location = convertPoint(toScreen: local)
            let finished = event.type == .leftMouseUp
            if finished { self.resize = nil }
            if location == resize.pointer && frame == resize.original && gridScale == resize.scale { return true }
            let result = resize.update(at: location)
            gridScale = result.scale
            if frame != result.frame { setFrame(result.frame, display: false) }
            onResize?(result.scale, finished)
            return true
        }
        // Keep buttons separate from both pet and background drags.
        // The SwiftUI buttons also provide keyboard and accessibility activation.
        if event.type == .leftMouseDown {
            pressed = nil
            if !event.modifierFlags.contains(.control) {
                if onMinimize != nil && minimizeRect?.contains(point) == true { pressed = .minimize }
                if onShowHidden != nil && overflowRect?.contains(point) == true { pressed = .overflow }
                if let list, let eye = eyeTargets.allObjects.first(where: { $0.contains(windowPoint: local) }),
                   list.hidden.contains(where: { $0.id == eye.id }) {
                    pressed = .eye(eye.id, hide: !list.manuallyHidden.contains(eye.id))
                }
                if pressed == nil, onResize != nil, let layout,
                   let corner = PanelCorner.allCases.first(where: { resizeRegions($0).contains { $0.contains(point) } }) {
                    resize = PanelResize(corner: corner, original: frame, pointer: convertPoint(toScreen: local),
                                         base: layout.panelSize, scale: gridScale, screen: screen?.visibleFrame)
                    return true
                }
            }
        }
        if let pressed {
            if event.type == .leftMouseUp {
                self.pressed = nil
                switch pressed {
                case .minimize:
                    if minimizeRect?.contains(point) == true { onMinimize?() }
                case .overflow:
                    if overflowRect?.contains(point) == true { onShowHidden?() }
                case .eye(let id, let hide):
                    if let list, list.manuallyHidden.contains(id) != hide,
                       eyeTargets.allObjects.contains(where: { $0.id == id && $0.contains(windowPoint: local) }) {
                        onAction?(.setHidden(id, hide))
                    }
                }
            }
            return true
        }
        if event.type == .leftMouseDown {
            windowAnchor = nil
            guard !event.modifierFlags.contains(.control) else { return false }
            if let list {
                // Use the actual row bounds, including the scroll view's clip
                // and scroll offset. The eye has its own target above.
                guard let row = rowTargets.allObjects.first(where: { $0.contains(windowPoint: local) }) else {
                    if point.y < 54 && point.x < frame.width - 48 {
                        windowAnchor = local
                        return true
                    }
                    return false
                }
                pet = PetDrag(snapshot: list, layout: nil, point: point, hidden: row.id)
                return pet != nil
            }
            guard let grid, let layout else { return false }
            pet = PetDrag(snapshot: grid, layout: layout, point: point)
            if pet != nil { return true }
            // Only the switch belongs to SwiftUI. The total below it is a drag handle.
            if (layout.count > 0 || layout.hasHidden), layout.switchRect.contains(point) { return false }
            windowAnchor = local
            return true
        }
        // Ownership stays with the original down event, even outside the grid.
        if let anchor = windowAnchor {
            if event.type == .leftMouseUp {
                windowAnchor = nil
            } else {
                let pointer = convertPoint(toScreen: local)
                var proposed = CGRect(origin: CGPoint(x: pointer.x - anchor.x, y: pointer.y - anchor.y), size: frame.size)
                // Follow the pointer onto another display, including when the
                // pointer itself is in the Dock strip or the menu bar.
                if let display = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? screen {
                    proposed = PanelLayout.frame(size: frame.size, previous: proposed, screen: display.visibleFrame)
                }
                setFrameOrigin(proposed.origin)
            }
            return true
        }
        guard var drag = pet else { return false }
        drag.move(to: point)
        if drag.isDragging {
            let screenPoint = convertPoint(toScreen: local)
            drag.overDestination = overflowRect?.contains(point) == true
            // Only present a new drop target while the user can still see it
            // and change direction. Mouse-up only tests existing targets.
            if event.type == .leftMouseDragged { onDragMoved?(drag, screenPoint) }
            // A window may already overlap the grid, or move between
            // events. Inside the source, only its own controls can win.
            let leftSource = drag.fromList ? !frame.contains(screenPoint) : drag.outsideGrid
            if leftSource && destinationFrame?()?.contains(screenPoint) == true { drag.overDestination = true }
        }
        if event.type == .leftMouseDragged {
            pet = drag
            onPreview?(drag)
        } else {
            pet = nil
            onPreview?(nil)
            onAction?(drag.action)
        }
        return true
    }
}
