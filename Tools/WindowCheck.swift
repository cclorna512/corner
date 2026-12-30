import AppKit
import SwiftUI

/// Exercise actual NSPanel dispatch without showing a window or posting system events.
@main @MainActor
struct WindowCheck {
    // Center clicks miss L114. Measure the visible ink against the same
    // interpolated seam that receives a press during a widening transition.
    private static func checkCaptionGrowth(_ layout: PanelLayout, art: Artwork) {
        let canvas = PetCanvas()
        let sprite = art.sprite(.crab, .coral, .neutral)
        var start = layout, end = layout
        start.cells[0].frame.size.width = 68
        end.cells[0].frame.size.width = 108
        let movement = PanelMotion(start: start, began: CACurrentMediaTime(), duration: 4)
        func show(_ motion: PanelMotion?, reduced: Bool = false, labels: Bool = true) -> CALayer {
            let caption = PetCaption(name: "asset-pipeline", suffix: "", reading: "512 MiB",
                                     estimate: nil, above: false, width: end.cells[0].frame.width)
            canvas.show(MovingPet(sprite: sprite, cell: end.cells[0], cloud: false, state: .neutral,
                                  reduced: reduced, dark: false, caption: labels ? caption : nil,
                                  motion: motion, index: 0, resolution: 2))
            return canvas.layer!.sublayers!.first!.sublayers![2]
        }
        func inkRadius(_ image: CGImage) -> CGFloat {
            let w = image.width, h = image.height
            let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                    space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return withExtendedLifetime(context) {
                let pixels = context.data!.assumingMemoryBound(to: UInt8.self)
                var edge: CGFloat = 0
                for i in 0..<(w * h) where pixels[4 * i + 3] > 100 {
                    edge = max(edge, abs(CGFloat(i % w) + 0.5 - CGFloat(w) / 2))
                }
                return edge / 2
            }
        }
        let label = show(movement)
        let hold = label.animation(forKey: "reading") as! CABasicAnimation
        let fitted = hold.fromValue as! CGImage
        let final = label.contents as! CGImage
        precondition(hold.keyPath == "contents" && hold.toValue as! CGImage === fitted)
        precondition(hold.duration == movement.duration && hold.isRemovedOnCompletion)
        precondition(fitted.width == final.width && fitted.height == final.height)
        let edge = inkRadius(fitted)
        precondition(edge > 10 && edge < 34 && inkRadius(final) > 34)
        for elapsed in [0.0, 0.1, 0.3, 3.99] {
            let cell = movement.current(to: end, at: movement.began + elapsed).cells[0]
            precondition(cell.frame.midX + edge < cell.frame.maxX)
        }
        precondition(show(nil).animation(forKey: "reading") == nil && label.contents as! CGImage === final)
        precondition(show(movement, reduced: true).animation(forKey: "reading") == nil)
        precondition(show(movement).animation(forKey: "reading") != nil)
        precondition(show(movement, labels: false).animation(forKey: "reading") == nil && label.contents == nil)
        print("PASS L114 widening name stays inside its moving slot, interruption, Reduce Motion and hidden labels")
    }

    // L121. A taller left cloud changes the shared baseline without scaling
    // the right cloud. Its mark must move from the previous local offset.
    private static func checkMarkGrowth(_ art: Artwork) {
        let canvas = PetCanvas()
        let parts = canvas.layer!.sublayers!.first!.sublayers!
        let body = parts[1], mark = parts[3]
        let index = 2
        for state in [Activity.quiet, .recentlyQuiet] {
            func sample(_ left: UInt64) -> Snapshot {
                let sessions = (0..<5).map { i in
                    Session(id: ProcessID(pid: Int32(5100+i), start: 1), agent: .codex,
                            name: "cloud", suffix: "", tint: .sky, state: state,
                            readings: Readings(ramBytes: (i == 0 ? left : 1024) << 20, cpuPercent: 0), processes: [])
                }
                return Snapshot(capacity: Capacity(physicalMemoryBytes: 32 << 30, activeLogicalCPUs: 10),
                                sessions: sessions)
            }
            func show(_ grid: PanelLayout, motion: PanelMotion? = nil, reduced: Bool = false) {
                canvas.show(MovingPet(sprite: art.sprite(.cloud, .sky, state), cell: grid.cells[index],
                                      cloud: true, state: state, reduced: reduced, dark: false, caption: nil,
                                      motion: motion, index: index, resolution: 2))
            }
            for controls in [ControlPosition.bottom, .top] {
                var sizing = PanelSizing()
                let small = sizing.layout(sample(1024), art: art, controls: controls, now: 1)
                let end = sizing.layout(sample(8000), art: art, controls: controls, now: 2)
                let start = small.anchored(in: end.size)
                let interrupted = start.interpolated(to: end, progress: 0.2)
                for (from, to) in [(start, end), (interrupted, start)] {
                    show(from)
                    let origin = mark.position
                    let motion = PanelMotion(start: from, began: CACurrentMediaTime(), duration: 4)
                    show(to, motion: motion)
                    precondition(mark.contents != nil && origin != mark.position)
                    precondition(body.animation(forKey: "reading") == nil)
                    let change = mark.animation(forKey: "reading") as! CABasicAnimation
                    precondition(change.keyPath == "position" && change.duration == motion.duration)
                    precondition((change.fromValue as! NSValue).pointValue == origin)
                    precondition((change.toValue as! NSValue).pointValue == mark.position)
                    let destination = mark.position
                    show(to, motion: motion, reduced: true)
                    precondition(mark.animation(forKey: "reading") == nil && mark.position == destination)
                }
            }
        }
        print("PASS L121 fixed-size cloud marks follow row growth, interruption and Reduce Motion")
    }

    // L122. A press freezes the displayed grid. Resize cursors must
    // already agree with that grid before the press, including mid-flight.
    private static func checkCornerMotion(_ art: Artwork) {
        var now = 0.0
        let panel = CornerPanel(petPanel: true, cursorClock: { now })
        panel.onResize = { _,_ in }
        func sample(_ ram: [UInt64]) -> Snapshot {
            let sessions = ram.enumerated().map { i, mib in
                Session(id: ProcessID(pid: Int32(2000+i), start: 100), agent: .codex, name: "a",
                        suffix: "", state: .quiet, readings: Readings(ramBytes: mib << 20, cpuPercent: 0),
                        processes: [])
            }
            return Snapshot(capacity: Capacity(physicalMemoryBytes: 32 << 30, activeLogicalCPUs: 10),
                            sessions: sessions)
        }
        func exercise(_ small: [UInt64], _ large: [UInt64], labels: Bool, probe: CGPoint) {
            let end = sample(large)
            var sizing = PanelSizing()
            let a = sizing.layout(sample(small), art: art, showsLabels: labels, controls: .bottom, now: 2)
            let b = sizing.layout(end, art: art, showsLabels: labels, controls: .bottom, now: 3)
            let old = CGRect(origin: .zero, size: a.panelSize), frame = CGRect(origin: .zero, size: b.panelSize)
            let start = a.projected(from: old, scale: 1, into: frame, scale: 1, size: b.size)
            let motion = PanelMotion(start: start, began: 0, duration: 0.42)
            panel.setFrame(frame, display: false)
            now = 0
            panel.setGrid(end, layout: b, motion: motion)
            var hits = [Bool]()
            for time in [0.0, 0.15, 0.21, 0.42] {
                now = time
                let regions = panel.resizeRegions(.topRight)
                precondition(regions == motion.current(to: b, at: time).resizeRegions(.topRight))
                precondition(regions.contains { $0.contains(CGPoint(x: b.panelSize.width - 4, y: 14)) })
                hits.append(regions.contains { $0.contains(probe) })
            }
            if labels {
                precondition(hits[1] && !hits[3])
            } else {
                precondition(hits[0] && !hits[2] && hits[3])
            }
            // Freeze and cancel the transition. A later tick must not
            // replace the frozen corner with the old destination.
            now = 0.15
            let frozen = motion.current(to: b, at: now)
            panel.setGrid(end, layout: frozen)
            now = 1
            precondition(panel.resizeRegions(.topRight) == frozen.resizeRegions(.topRight))
        }
        exercise([52, 52, 52], [52, 52, 1024], labels: true, probe: CGPoint(x: 262, y: 14))
        exercise([160, 3000, 70, 160], [70, 3000, 70, 3000], labels: false, probe: CGPoint(x: 240.625, y: 15))
        panel.close()
        print("PASS L122 resize cursor tracks growth, transient corner crossings and freeze")
    }

    static func main() throws {
        _ = NSApplication.shared
        let example = try Example.load(from: URL(fileURLWithPath: "Agent_Corner_Plush_Assets"))
        let art = try Artwork.project()
        checkCornerMotion(art)
        let panel = CornerPanel(petPanel: true)
        var preview: PetDrag?
        var actions: [PetDrag.Action] = []
        var mode = PanelMode()
        var minimizes = 0
        var menus = 0
        panel.onMenu = { _ in menus += 1 }
        panel.onMinimize = {
            mode.hide()
            minimizes += 1
        }
        panel.onPreview = { preview = $0 }
        panel.onAction = { actions.append($0) }
        func send(_ type: NSEvent.EventType, _ point: CGPoint, in source: CornerPanel? = nil,
                  flags: NSEvent.ModifierFlags = []) {
            let window = source ?? panel
            let local = CGPoint(x: point.x, y: window.frame.height - point.y)
            let event = NSEvent.mouseEvent(with: type, location: local, modifierFlags: flags, timestamp: 1,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            window.sendEvent(event)
        }
        let one = example.snapshot(count: 1)
        panel.setGrid(one, layout: one.layout(art: art))
        precondition(!panel.isMovable && !panel.isMovableByWindowBackground)
        let themes = PanelThemes.project()
        precondition(themes.choices == PanelAppearance.allCases)
        for (labels, style) in themes.choices.flatMap({ [(true, $0), (false, $0)] }) {
            panel.appearance = themes[style].nativeAppearance
            let sample = example.snapshot(count: 10)
            let layout = sample.layout(art: art, showsLabels: labels)
            let host = NSHostingView(rootView: PanelView(snapshot: sample, art: art, metric: .constant(.ram),
                                                        showsLabels: labels, surface: themes[style], inspect: { _ in }))
            host.sizingOptions = []
            panel.contentView = host
            let visible = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
            panel.setFrame(CGRect(origin: CGPoint(x: visible.minX + 50, y: visible.minY + 50), size: layout.size), display: false)
            panel.setGrid(sample, layout: layout)
            host.layoutSubtreeIfNeeded()
            precondition(!panel.isMovable && !panel.isMovableByWindowBackground)
            let origin = panel.frame.origin
            let start = layout.center(0), end = layout.center(9)
            send(.leftMouseDown, start)
            send(.leftMouseDragged, layout.center(1))
            precondition(panel.isDraggingPet)
            panel.setGrid(sample, layout: layout)
            send(.leftMouseDragged, end)
            precondition(preview?.offset == CGSize(width: end.x - start.x, height: end.y - start.y))
            send(.leftMouseUp, end)
            precondition(actions.last == .swap(sample.sessions[0].id, sample.sessions[9].id))
            precondition(!panel.isDraggingPet && preview == nil && panel.frame.origin == origin)
            send(.leftMouseDown, start)
            send(.leftMouseUp, start)
            precondition(actions.last == .inspect(sample.sessions[0].id))
            send(.leftMouseDown, CGPoint(x: 40, y: 18))
            send(.leftMouseDragged, CGPoint(x: 80, y: 28))
            send(.leftMouseUp, CGPoint(x: 40, y: 18))
            precondition(panel.frame.origin == CGPoint(x: origin.x + 40, y: origin.y - 10))
            send(.leftMouseDown, start)
            send(.leftMouseDragged, CGPoint(x: -50, y: 10))
            send(.leftMouseUp, CGPoint(x: -50, y: 10))
            precondition(actions.last == .cancel)
            send(.leftMouseDown, start)
            send(.leftMouseDragged, end)
            send(.leftMouseDown, CGPoint(x: 40, y: 18))
            precondition(preview == nil && !panel.isDraggingPet)
            send(.leftMouseDragged, CGPoint(x: -100, y: panel.frame.height + 100))
            send(.leftMouseUp, CGPoint(x: 40, y: 18))
            precondition((NSScreen.main == nil || visible.contains(panel.frame)) && !panel.hasInteraction)
        }
        panel.appearance = nil
        precondition(!panel.isVisible && actions.count == 6 * themes.choices.count)
        print("PASS native hidden panel in all four appearances, long pet drags, fixed window origin, header movement, clicks and cancellation")
        // Switch between very different pet sizes without moving the native controls.
        let ten = example.snapshot(count: 10)
        let start = ten.layout(art: art, metric: .cpu)
        let finish = ten.layout(art: art, metric: .ram)
        precondition(!start.movesCells(to: finish) && start.cells[0].width != finish.cells[0].width)
        let screen = CGRect(x: 0, y: 0, width: 1280, height: 850)
        var previous = PanelLayout.frame(size: start.panelSize, previous: nil, screen: screen)
        for step in 0...12 {
            let frame = start.interpolated(to: finish, progress: Double(step) / 12)
            let source = frame.center(0), destination = frame.center(9)
            let bounds = PanelLayout.frame(size: frame.panelSize, previous: previous, screen: screen)
            panel.setGrid(ten, layout: frame)
            panel.setFrame(bounds, display: false)
            precondition(panel.frame.maxX == previous.maxX && panel.frame.minY == previous.minY)
            previous = panel.frame
            send(.leftMouseDown, source)
            precondition(panel.hasInteraction && !panel.isDraggingPet)
            send(.leftMouseDragged, destination)
            precondition(panel.hasInteraction && preview?.targetIndex == 9)
            send(.leftMouseUp, destination)
            precondition(!panel.hasInteraction && panel.frame == previous)
            precondition(actions.last == .swap(ten.visible[0].id, ten.visible[9].id))
        }
        send(.leftMouseDown, finish.center(0))
        send(.leftMouseDragged, finish.center(9))
        panel.setGrid(one, layout: one.layout(art: art))
        let completed = actions.count
        send(.leftMouseUp, finish.center(9))
        precondition(!panel.hasInteraction && preview == nil && actions.count == completed)
        print("PASS mouse-down, unequal swaps and fixed anchor across 13 intermediate frames, stale grid cancellation")
        let five = example.snapshot()
        let left = LeftBehind(count: 1)
        var cases = (1...12).map { example.snapshot(count: $0) } + [
            Snapshot(capacity: five.capacity, sessions: five.sessions, leftBehind: left),
            Snapshot(capacity: five.capacity, sessions: [], leftBehind: left)
        ]
        var compact = example.snapshot(count: 12)
        for item in compact.sessions {
            compact.setHidden(true, for: item.id)
            cases.append(compact)
        }
        for sample in cases {
            for labels in [true, false] {
                let layout = sample.layout(art: art, showsLabels: labels)
                let size = layout.panelSize
                panel.setFrame(CGRect(origin: panel.frame.origin, size: size), display: false)
                panel.setGrid(sample, layout: layout)
                let area = layout.minimizeRect
                let button = CGPoint(x: area.midX, y: area.midY)
                precondition(CGRect(origin: .zero, size: size).contains(area))
                let before = panel.frame
                let prior = minimizes
                let priorMenus = menus
                send(.rightMouseDown, button)
                send(.leftMouseDown, button, flags: .control)
                precondition(menus == priorMenus + 2 && minimizes == prior && !mode.hidden)
                send(.leftMouseDown, button)
                send(.leftMouseUp, .zero)
                precondition(minimizes == prior)
                send(.leftMouseDown, button)
                send(.leftMouseUp, button)
                precondition(minimizes == prior + 1 && mode.visible(live: sample, example: nil) == nil)
                mode.show()
                let restored = mode.visible(live: sample, example: nil)
                precondition(restored?.visible.map(\.id) == sample.visible.map(\.id) &&
                             restored?.manuallyHidden == sample.manuallyHidden && panel.frame == before)
            }
        }
        precondition(actions.count == completed)
        print("PASS \(menus) right-click and Control-click panel menu activations without minimizing")
        print("PASS minimize, cancel and restore across \(cases.count * 2) panel layouts without a pet click or window move")
        let seven = example.snapshot(count: 7)
        let grid = seven.layout(art: art)
        panel.setGrid(seven, layout: grid)
        panel.setContentSize(grid.panelSize)
        let fixed = panel.frame
        for (source, left, right) in [(1, 4, 5), (4, 0, 1)] {
            func seam(_ dx: CGFloat) -> CGPoint {
                CGPoint(x: grid.center(source).x + dx, y: grid.center(left).y)
            }
            send(.leftMouseDown, grid.center(source))
            for dx: CGFloat in [-3, 1, -1, 4] {
                send(.leftMouseDragged, seam(dx))
                precondition(preview?.targetIndex == left)
                let x = grid.center(source).x + preview!.previewX
                precondition(abs(x - grid.center(left).x) <= 6 && preview?.offset.width == dx)
            }
            send(.leftMouseDragged, seam(8))
            precondition(preview?.targetIndex == right)
            precondition(abs(grid.center(source).x + preview!.previewX - grid.center(right).x) <= 6)
            send(.leftMouseUp, seam(-2))
            precondition(actions.last == .swap(seven.visible[source].id, seven.visible[right].id))
            precondition(panel.frame == fixed && !panel.hasInteraction)
        }
        for (source, target) in [(0, 4), (3, 6)] {
            let edge = CGPoint(x: grid.center(source).x, y: grid.center(target).y)
            send(.leftMouseDown, grid.center(source))
            send(.leftMouseDragged, edge)
            precondition(preview?.targetIndex == target)
            send(.leftMouseUp, grid.center(source))
            precondition(actions.last == .cancel)
        }
        print("PASS seven-pet staggered boundaries, deliberate retargeting, release, outer edges and cancellation")
        var lists = 0
        panel.onShowHidden = { lists += 1 }
        for sample in cases where sample.hiddenCount > 0 {
            let layout = sample.layout(art: art)
            let host = NSHostingView(rootView: PanelView(snapshot: sample, art: art, metric: .constant(.ram),
                                                        showHidden: { panel.onShowHidden?() }, inspect: { _ in }))
            host.sizingOptions = []
            panel.contentView = host
            panel.setContentSize(layout.panelSize)
            panel.setGrid(sample, layout: layout)
            host.layoutSubtreeIfNeeded()
            let rect = layout.overflowRect!
            let chip = CGPoint(x: rect.midX, y: rect.midY)
            let prior = lists
            let frame = panel.frame
            send(.leftMouseDown, chip)
            send(.leftMouseDragged, .zero)
            send(.leftMouseUp, .zero)
            precondition(lists == prior && panel.frame == frame)
            send(.leftMouseDown, chip)
            send(.leftMouseUp, chip)
            precondition(lists == prior + 1, "Tap +N with \(sample.visible.count) pets")
        }
        print("PASS +N opens the hidden list on \(lists) grids")
        for limit in [1, 4, 5, 6] {
            var sample = example.snapshot(count: 7)
            sample.setVisibleLimit(limit)
            for factor in [PanelResize.range.lowerBound, PanelResize.range.upperBound] {
                let grid = sample.layout(art: art)
                let host = NSHostingView(rootView: PanelView(snapshot: sample, art: art, metric: .constant(.ram),
                                                            panelScale: factor, surface: themes[.meadow], inspect: { _ in }))
                host.sizingOptions = []
                panel.contentView = host
                panel.setContentSize(PanelResize.size(grid.panelSize, scale: factor))
                panel.setGrid(sample, layout: grid, scale: factor)
                host.layoutSubtreeIfNeeded()
                let rect = grid.overflowRect!
                let chip = CGPoint(x: rect.midX * factor, y: rect.midY * factor)
                let start = CGPoint(x: grid.center(0).x * factor, y: grid.center(0).y * factor)
                let before = lists
                send(.leftMouseDown, chip)
                send(.leftMouseUp, chip)
                precondition(lists == before + 1)
                send(.leftMouseDown, start)
                send(.leftMouseDragged, chip)
                send(.leftMouseUp, chip)
                precondition(actions.last == .setHidden(sample.visible[0].id, true))
            }
        }
        print("PASS small panel +N clicks and drops at 85% and 175% with one, four, five and six pets")
        let list = HiddenSessionsView(snapshot: compact, metric: .ram, art: art,
                                  inspect: { _ in }, setHidden: { _, _ in }, close: {})
        let host = NSHostingView(rootView: list)
        host.sizingOptions = []
        let inspector = CornerPanel()
        inspector.setList(compact)
        inspector.contentView = host
        inspector.setContentSize(HiddenSessionsView.size(count: compact.hiddenCount))
        inspector.setFrameOrigin(CGPoint(x: -450, y: 25))
        inspector.onAction = { actions.append($0) }
        inspector.onPreview = { preview = $0 }
        inspector.destinationFrame = { [weak panel] in panel?.frame }
        panel.destinationFrame = { [weak inspector] in inspector?.frame }
        host.layoutSubtreeIfNeeded()
        func rowPoint(_ index: Int) -> CGPoint {
            CGPoint(x: 60, y: 58 + 54 * CGFloat(index) + 27)
        }
        func destination(from source: CornerPanel, to target: CornerPanel) -> CGPoint {
            let center = source.convertPoint(fromScreen: CGPoint(x: target.frame.midX, y: target.frame.midY))
            return CGPoint(x: center.x, y: source.frame.height - center.y)
        }
        let firstID = compact.hidden[0].id
        send(.leftMouseDown, rowPoint(0), in: inspector)
        send(.leftMouseUp, rowPoint(0), in: inspector)
        precondition(actions.last == .inspect(firstID), "Click first hidden row")
        func findScroll(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            for child in view.subviews {
                if let scroll = findScroll(in: child) { return scroll }
            }
            return nil
        }
        guard let scroll = findScroll(in: host), let document = scroll.documentView else {
            throw CocoaError(.coderValueNotFound)
        }
        let clip = scroll.contentView
        let end = document.bounds.height - clip.bounds.height
        precondition(!inspector.isVisible && end >= 320 && clip.bounds.height >= 320)
        clip.scroll(to: CGPoint(x: 0, y: end))
        scroll.reflectScrolledClipView(clip)
        host.layoutSubtreeIfNeeded()
        precondition(clip.bounds.maxY >= document.bounds.maxY - 1)
        let lastID = compact.hidden.last!.id
        send(.leftMouseDown, rowPoint(5), in: inspector)
        send(.leftMouseDragged, rowPoint(1), in: inspector)
        precondition(preview?.sourceID == lastID, "Grab the last row after scrolling")
        send(.leftMouseUp, rowPoint(1), in: inspector)
        precondition(actions.last == .cancel)
        let bar = destination(from: inspector, to: panel)
        send(.leftMouseDown, rowPoint(5), in: inspector)
        send(.leftMouseDragged, bar, in: inspector)
        precondition(preview?.overDestination == true && preview?.fromList == true)
        send(.leftMouseUp, bar, in: inspector)
        precondition(actions.last == .setHidden(lastID, false))
        print("PASS native scroll, click, cancellation and restore from row 12 to the empty bar")
        func loadList(_ sample: Snapshot, viewport: CGSize? = nil, position: HiddenListPosition? = nil) {
            inspector.setList(sample)
            host.rootView = HiddenSessionsView(snapshot: sample, metric: .ram, art: art,
                                               viewport: viewport, position: position,
                                               inspect: { _ in }, setHidden: { _, _ in }, close: {})
            inspector.setContentSize(position?.viewport ?? viewport ?? HiddenSessionsView.size(count: sample.hiddenCount))
            host.layoutSubtreeIfNeeded()
            if let position { inspector.alignList(to: position) }
        }
        // New arrivals can turn a short, all-hidden bar into a full grid.
        // A list to the side must not constrain its height to that of the bar.
        do {
            var parked = one
            let id = parked.sessions[0].id
            parked.setHidden(true, for: id)
            let full = example.snapshot(count: 11).keepingOrder(of: parked)
            let bar = parked.layout(art: art), grid = full.layout(art: art)
            precondition(grid.count == 10 && grid.fittingSlots(of: bar) == nil)
            loadList(parked)
            let list = inspector.frame
            let screen = CGRect(x: list.minX - 570, y: list.minY, width: 1440, height: 850)
            for x in [list.minX - bar.panelSize.width - 10, list.maxX + 10] {
                let prior = CGRect(origin: CGPoint(x: x, y: list.minY), size: bar.panelSize)
                let room = HideTarget.gridRoom(prior, keeping: list, available: screen.size)
                let factor = PanelResize.fit(1, base: grid.panelSize, available: room)
                let size = PanelResize.size(grid.panelSize, scale: factor)
                let frame = PanelLayout.frame(size: size, previous: prior, screen: screen)
                precondition(size.width == prior.width && size.height > prior.height &&
                             !HideTarget.displaced(list, by: frame))
            }
            let below = CGRect(origin: CGPoint(x: list.minX, y: list.minY - bar.panelSize.height - 10),
                               size: bar.panelSize)
            let room = HideTarget.gridRoom(below, keeping: list, available: screen.size)
            precondition(room.height == below.height && room.width == screen.width)
            loadList(full)
            send(.leftMouseDown, rowPoint(0), in: inspector)
            send(.leftMouseUp, rowPoint(0), in: inspector)
            precondition(inspector.frame == list && actions.last == .inspect(id))
            print("PASS L83 filling an all-hidden bar uses available height and preserves the hidden row")
        }
        // A third arrival at the bottom of the screen should start scrolling
        // without moving the eye button over the right edge of the row.
        let twoRows = HiddenSessionsView.size(count: 2)
        for count in [5, 6] {
            var sample = example.snapshot(count: count)
            sample.setVisibleLimit(3)
            loadList(sample, viewport: count == 5 ? nil : twoRows)
            let edge = CGPoint(x: 246, y: rowPoint(0).y)
            let before = actions.count
            send(.leftMouseDown, edge, in: inspector)
            send(.leftMouseUp, edge, in: inspector)
            precondition(actions.count == before + 1 && actions.last == .inspect(sample.hidden[0].id),
                         "L88 preserve the right edge of a hidden row when scrolling starts")
        }
        print("PASS L88 native row edge before and after a third hidden session arrives")
        // An automatic promotion plus a replacement leaves the count and
        // frame identical. Check both the surviving row and the vacated one.
        var waiting = example.snapshot(count: 7)
        waiting.setVisibleLimit(5)
        let replaced = Snapshot(capacity: waiting.capacity, sessions: Array(example.snapshot(count: 8).sessions.dropFirst()))
            .keepingOrder(of: waiting)
        func aim(_ index: Int, x: CGFloat = 60) -> CGPoint {
            inspector.convertPoint(toScreen: CGPoint(x: x, y: inspector.frame.height - rowPoint(index).y))
        }
        // Growing upward by one row in a constrained placement used to put
        // the next session under the pointer even at an unchanged index.
        for count in [2, 4] {
            var initial = example.snapshot(count: 5 + count)
            initial.setVisibleLimit(5)
            let arrival = example.snapshot(count: 6 + count).keepingOrder(of: initial)
            loadList(initial)
            let title = CGPoint(x: 95, y: 34)
            send(.leftMouseDown, title, in: inspector)
            loadList(arrival, viewport: inspector.frame.size)
            precondition(inspector.movingList && !inspector.isDraggingPet)
            send(.leftMouseUp, title, in: inspector)
            precondition(!inspector.hasInteraction)
            for index in 0...1 {
                loadList(initial)
                let original = inspector.frame
                let id = initial.hidden[index].id
                let eye = CGPoint(x: 272, y: rowPoint(index).y)
                let point = aim(index, x: eye.x)
                let screen = original.insetBy(dx: -250, dy: -30)
                let grid = screen.insetBy(dx: 20, dy: 20)
                let nextSize = HiddenSessionsView.size(count: arrival.hiddenCount)
                let held = HideTarget.openList(nextSize, grid: grid, screen: screen,
                                               previous: original, pointer: point)
                precondition(held == original && inspector.listPosition(keeping: nil, at: point, next: arrival) == nil)
                loadList(arrival, viewport: held?.size)
                precondition(inspector.frame == original && findScroll(in: host) != nil)
                let before = actions.count
                for point in [rowPoint(index), eye] {
                    send(.leftMouseDown, point, in: inspector)
                    send(.leftMouseUp, point, in: inspector)
                }
                precondition(Array(actions.dropFirst(before)) == [.inspect(id), .setHidden(id, true)])

                var manual = arrival
                manual.setHidden(true, for: id)
                loadList(manual, viewport: held?.size)
                send(.leftMouseDown, eye, in: inspector)
                send(.leftMouseUp, eye, in: inspector)
                precondition(actions.last == .setHidden(id, false))
                // Neither leaving the eye nor changing the roster during
                // a press can activate a different control on mouse-up.
                send(.leftMouseDown, eye, in: inspector)
                send(.leftMouseUp, rowPoint(index), in: inspector)
                send(.leftMouseDown, eye, in: inspector)
                precondition(inspector.hasInteraction && !inspector.isDraggingPet)
                loadList(initial)
                send(.leftMouseUp, eye, in: inspector)
                precondition(!inspector.hasInteraction && actions.count == before + 3)
                loadList(arrival)
                precondition(inspector.frame.height == original.height + HiddenSessionsView.rowHeight)
            }
        }
        print("PASS L101 fixed hidden row and eye on arrival, grid resize, show, cancel and release")
        for index in 0...1 {
            loadList(waiting)
            let point = aim(index, x: 272) // over the eye, outside the row's inspect button
            let held = inspector.listPosition(keeping: nil, at: point, next: replaced)!
            precondition(held.id == waiting.hidden[index].id && held.vacant == (index == 0))
            loadList(replaced, position: held)
            let before = actions.count
            send(.leftMouseDown, rowPoint(index), in: inspector)
            send(.leftMouseUp, rowPoint(index), in: inspector)
            if index == 1 {
                precondition(actions.count == before + 1 && actions.last == .inspect(held.id))
            } else {
                precondition(inspector.listPosition(keeping: held, at: point, next: replaced) == held)
                let eye = CGPoint(x: 272, y: rowPoint(index).y)
                send(.leftMouseDown, eye, in: inspector)
                send(.leftMouseUp, eye, in: inspector)
                send(.leftMouseDown, rowPoint(index), in: inspector)
                precondition(!inspector.hasInteraction)
                send(.leftMouseDragged, bar, in: inspector)
                send(.leftMouseUp, bar, in: inspector)
                precondition(actions.count == before && !inspector.hasInteraction && preview == nil)
            }
        }
        // Seven waiting to six normally removes the scroller. Reserve one
        // trailing row until a deliberate scroll or exit instead.
        var sevenWaiting = example.snapshot(count: 12)
        sevenWaiting.setVisibleLimit(5)
        let six = example.snapshot(count: 11).keepingOrder(of: sevenWaiting)
        loadList(sevenWaiting)
        let scroller = findScroll(in: host)!
        scroller.contentView.scroll(to: CGPoint(x: 0, y: 54))
        scroller.reflectScrolledClipView(scroller.contentView)
        host.layoutSubtreeIfNeeded()
        let held = inspector.listPosition(keeping: nil, at: aim(0), next: six)!
        precondition(held.id == sevenWaiting.hidden[1].id && held.scroll == 54 && held.trailing == 1)
        precondition(held.hasOffscreenSessions(count: six.hiddenCount))
        loadList(six, position: held)
        send(.leftMouseDown, rowPoint(0), in: inspector)
        send(.leftMouseUp, rowPoint(0), in: inspector)
        precondition(actions.last == .inspect(held.id))
        let retained = findScroll(in: host)!
        retained.contentView.scroll(to: .zero)
        retained.reflectScrolledClipView(retained.contentView)
        host.layoutSubtreeIfNeeded()
        precondition(inspector.listPosition(keeping: held, at: aim(0), next: six) == nil)
        loadList(six)
        send(.leftMouseDown, rowPoint(5), in: inspector)
        send(.leftMouseUp, rowPoint(5), in: inspector)
        precondition(actions.last == .inspect(six.hidden.last!.id) && !inspector.isVisible)
        // A jump into a page that then disappears can leave SwiftUI's lazy
        // height estimate off by one. Exercise the real clipped buttons.
        let extra = (0..<16).map { index in
            Session(id: ProcessID(pid: 20_000 + Int32(index), start: 1), agent: .codex,
                    name: "Extra", suffix: "", tint: nil, state: .quiet,
                    readings: Readings(ramBytes: 1 << 20, cpuPercent: 0), processes: [])
        }
        var many = Snapshot(capacity: sevenWaiting.capacity, sessions: sevenWaiting.sessions + extra)
        many.setVisibleLimit(1)
        let eleven = example.snapshot(count: 12).keepingOrder(of: many)
        loadList(many)
        let deep = findScroll(in: host)!
        deep.contentView.scroll(to: CGPoint(x: 0, y: 20 * 54))
        deep.reflectScrolledClipView(deep.contentView)
        host.layoutSubtreeIfNeeded()
        let vacancy = inspector.listPosition(keeping: nil, at: aim(0), next: eleven)!
        precondition(vacancy.id == many.hidden[20].id && vacancy.vacant && vacancy.trailing == 0)
        loadList(eleven, position: vacancy)
        let priorActions = actions.count
        send(.leftMouseDown, rowPoint(0), in: inspector)
        send(.leftMouseUp, rowPoint(0), in: inspector)
        precondition(actions.count == priorActions && !inspector.hasInteraction)
        send(.leftMouseDown, rowPoint(5), in: inspector)
        send(.leftMouseUp, rowPoint(5), in: inspector)
        precondition(actions.last == .inspect(eleven.hidden.last!.id))
        // A second burst of exits can make SwiftUI follow a surviving row
        // by 54 pt even when the target's requested offset hasn't changed.
        loadList(eleven)
        let partial = findScroll(in: host)!
        partial.contentView.scroll(to: CGPoint(x: 0, y: 73))
        partial.reflectScrolledClipView(partial.contentView)
        host.layoutSubtreeIfNeeded()
        let rows = eleven.hidden + extra
        var prior: HiddenListPosition?
        for indices in [[1, 2, 3, 4, 5, 7, 8, 9], [1, 3, 5, 7, 11, 12, 13]] {
            var next = Snapshot(capacity: eleven.capacity, sessions: eleven.visible + indices.map { rows[$0] })
            next.setVisibleLimit(1)
            let pin = inspector.listPosition(keeping: prior, at: aim(5), next: next)!
            precondition(pin.id == rows[6].id && pin.vacant && pin.scroll == 73 && (prior == nil || prior == pin))
            loadList(next, position: pin)
            let before = actions.count
            send(.leftMouseDown, rowPoint(5), in: inspector)
            send(.leftMouseUp, rowPoint(5), in: inspector)
            precondition(actions.count == before && !inspector.hasInteraction)
            prior = pin
        }
        print("PASS L88 hidden promotion, inert vacancy, scroll anchor, repeated exits, deliberate release and final row")
        for count in [1, 2, 5, 10, 12] {
            for labels in [true, false] {
                var sample = example.snapshot(count: count)
                let original = sample.visible.map(\.id)
                let layout = sample.layout(art: art, showsLabels: labels)
                let first = layout.isPill ? CGPoint(x: 60, y: 60) : layout.center(0)
                panel.setGrid(sample, layout: layout)
                panel.setFrame(CGRect(origin: CGPoint(x: 100, y: 25), size: layout.size), display: false)
                loadList(sample)
                let listCenter = destination(from: panel, to: inspector)
                let originalGrid = panel.frame, originalList = inspector.frame
                send(.leftMouseDown, first)
                send(.leftMouseDragged, listCenter)
                precondition(preview?.overDestination == true && preview?.outsideGrid == true)
                send(.leftMouseUp, listCenter)
                precondition(actions.last == .setHidden(original[0], true))
                precondition(originalGrid == panel.frame && originalList == inspector.frame)
                sample.setHidden(true, for: original[0])
                if count > 10 { precondition(sample.visible.last?.id == sample.sessions[10].id) }
                let bar = sample.layout(art: art, showsLabels: labels)
                panel.setGrid(sample, layout: bar)
                panel.setContentSize(bar.panelSize)
                loadList(sample)
                let gridCenter = destination(from: inspector, to: panel)
                for (index, session) in sample.hidden.enumerated() {
                    let row = rowPoint(index)
                    send(.leftMouseDown, row, in: inspector)
                    send(.leftMouseDragged, gridCenter, in: inspector)
                    precondition(preview?.sourceID == session.id && preview?.overDestination == true)
                    send(.leftMouseUp, gridCenter, in: inspector)
                    precondition(actions.last == .setHidden(session.id, false))
                }
                if let shown = sample.visible.first {
                    let slot = bar.center(0)
                    let chip = bar.overflowRect!
                    let point = CGPoint(x: chip.midX, y: chip.midY)
                    send(.leftMouseDown, slot)
                    send(.leftMouseDragged, point)
                    send(.leftMouseUp, point)
                    precondition(actions.last == .setHidden(shown.id, true))
                }
                send(.leftMouseDown, rowPoint(0), in: inspector)
                send(.leftMouseDragged, gridCenter, in: inspector)
                sample.setHidden(false, for: original[0])
                inspector.setList(sample)
                precondition(!inspector.isDraggingPet && preview == nil, "Cancel a stale restore")
                precondition(original == sample.visible.map(\.id))
            }
        }
        print("PASS cross-window hide, +N drop, promotion, restore and stale drag cancellation in both label modes")
        checkHideTargets(example.snapshot(count: 12), art: art)

        // Drive the real panel with screen coordinates so the event location
        // is recomputed after the frame changes under the pointer.
        var limited = example.snapshot(count: 7)
        limited.setVisibleLimit(3)
        loadList(limited)
        let logical = limited.layout(art: art)
        let display = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        var committed: CGFloat?
        panel.onResize = { scale, ended in if ended { committed = scale } }
        for corner in PanelCorner.allCases {
            let size = logical.panelSize
            panel.setGrid(limited, layout: logical)
            panel.setFrame(CGRect(x: display.midX - size.width / 2, y: display.midY - size.height / 2,
                                  width: size.width, height: size.height), display: false)
            let before = panel.frame
            let local = CGPoint(x: corner.left ? 10 : size.width - 10, y: corner.top ? 10 : size.height - 10)
            let press = panel.convertPoint(toScreen: CGPoint(x: local.x, y: size.height - local.y))
            let point = CGPoint(x: press.x + 0.3 * size.width * (corner.left ? 1 : -1),
                                y: press.y + 0.3 * size.height * (corner.top ? -1 : 1))
            committed = nil
            send(.leftMouseDown, local)
            precondition(panel.resizingGrid && panel.hasInteraction && !panel.isDraggingPet)
            for event in [NSEvent.EventType.leftMouseDragged, .leftMouseUp] {
                let position = panel.convertPoint(fromScreen: point)
                send(event, CGPoint(x: position.x, y: panel.frame.height - position.y))
            }
            precondition(committed == 0.85 && !panel.hasInteraction && panel.gridScale == 0.85)
            precondition(corner.left ? panel.frame.maxX == before.maxX : panel.frame.minX == before.minX)
            precondition(corner.top ? panel.frame.minY == before.minY : panel.frame.maxY == before.maxY)
        }
        for factor: CGFloat in [0.85, 1, 1.375, 1.75] {
            let size = PanelResize.size(logical.panelSize, scale: factor)
            panel.setGrid(limited, layout: logical, scale: factor)
            panel.setContentSize(size)
            let bounds = panel.frame
            func scaled(_ point: CGPoint) -> CGPoint {
                CGPoint(x: point.x * factor, y: point.y * factor)
            }
            let a = scaled(logical.center(0)), b = scaled(logical.center(2))
            send(.leftMouseDown, a)
            send(.leftMouseUp, a)
            precondition(actions.last == .inspect(limited.visible[0].id))
            send(.leftMouseDown, a)
            send(.leftMouseDragged, b)
            precondition(preview?.targetIndex == 2)
            send(.leftMouseUp, b)
            precondition(actions.last == .swap(limited.visible[0].id, limited.visible[2].id))
            let chip = logical.overflowRect!
            let chipPoint = scaled(CGPoint(x: chip.midX, y: chip.midY))
            send(.leftMouseDown, b)
            send(.leftMouseDragged, chipPoint)
            send(.leftMouseUp, chipPoint)
            precondition(actions.last == .setHidden(limited.visible[2].id, true))
            let listCenter = destination(from: panel, to: inspector)
            send(.leftMouseDown, a)
            send(.leftMouseDragged, listCenter)
            send(.leftMouseUp, listCenter)
            precondition(actions.last == .setHidden(limited.visible[0].id, true))
            let gridCenter = destination(from: inspector, to: panel)
            let beforeInterruption = actions.count
            func release(_ window: CornerPanel) {
                let t = Date(timeIntervalSinceReferenceDate: 100)
                window.recoverInterruptedPress(at: t, buttons: 1)
                window.recoverInterruptedPress(at: t, buttons: 0)
                window.recoverInterruptedPress(at: t, buttons: 0)
                precondition(window.hasInteraction)
                window.recoverInterruptedPress(at: t.addingTimeInterval(1), buttons: 0)
                precondition(!window.hasInteraction && actions.count == beforeInterruption && preview == nil)
            }
            send(.leftMouseDown, rowPoint(0), in: inspector)
            send(.leftMouseDragged, gridCenter, in: inspector)
            release(inspector)
            send(.leftMouseDown, a)
            send(.leftMouseDragged, chipPoint)
            release(panel)
            send(.leftMouseDown, a)
            send(.leftMouseDragged, b)
            release(panel)
            send(.leftMouseDown, a)
            release(panel)
            send(.leftMouseDown, scaled(CGPoint(x: 55, y: 18)))
            release(panel)
            send(.leftMouseDown, rowPoint(0), in: inspector)
            send(.leftMouseDragged, gridCenter, in: inspector)
            send(.leftMouseUp, gridCenter, in: inspector)
            precondition(actions.last == .setHidden(limited.hidden[0].id, false))
            let listBefore = lists, minimizedBefore = minimizes, menuBefore = menus
            send(.leftMouseDown, chipPoint)
            send(.leftMouseUp, chipPoint)
            let minus = scaled(CGPoint(x: logical.minimizeRect.midX, y: logical.minimizeRect.midY))
            send(.leftMouseDown, minus)
            panel.recoverInterruptedPress(at: Date(timeIntervalSinceReferenceDate: 101), buttons: 0)
            panel.recoverInterruptedPress(at: Date(timeIntervalSinceReferenceDate: 102), buttons: 0)
            precondition(!panel.hasInteraction && minimizes == minimizedBefore)
            send(.rightMouseDown, minus)
            send(.leftMouseDown, minus)
            panel.recoverInterruptedPress(at: Date(timeIntervalSinceReferenceDate: 103), buttons: 0)
            send(.leftMouseUp, minus)
            precondition(lists == listBefore + 1 && minimizes == minimizedBefore + 1 && menus == menuBefore + 1)
            precondition(panel.frame == bounds && !panel.hasInteraction)
            committed = nil
            send(.leftMouseDown, scaled(CGPoint(x: 10, y: 10)))
            precondition(panel.resizingGrid)
            panel.setGrid(nil, layout: nil)
            precondition(!panel.hasInteraction && committed == nil)
        }
        print("PASS native corner resize and cancellation, scaled inspect, swap, transfers, +N, right-click and minimize")

        let runtime = ServerLoad(id: ProcessID(pid: 900, start: 1),
            readings: Readings(ramBytes: 827 << 20, cpuPercent: 0),
            processes: [ProcessLine(name: "codex", pid: 900, ramBytes: 827 << 20)], confirmedCPU: 0)
        for labels in [true, false] {
            for factor: CGFloat in [0.85, 1.75] {
                var sample = Snapshot(capacity: limited.capacity, sessions: limited.sessions,
                                      leftBehind: LeftBehind(count: labels ? 1 : 0), sharedCodex: runtime)
                sample.setVisibleLimit(3)
                let grid = sample.layout(art: art, showsLabels: labels)
                precondition(grid.top == (labels ? 34 : 0) && grid.bottom == 26)
                panel.setContentSize(PanelResize.size(grid.panelSize, scale: factor))
                panel.setGrid(sample, layout: grid, scale: factor)
                func hit(_ point: CGPoint) -> CGPoint {
                    CGPoint(x: factor * point.x, y: factor * (point.y + grid.top))
                }
                let a = hit(grid.center(0)), b = hit(grid.center(2))
                send(.leftMouseDown, a)
                send(.leftMouseDragged, b)
                send(.leftMouseUp, b)
                precondition(actions.last == .swap(sample.visible[0].id, sample.visible[2].id))
                let before = lists, old = minimizes
                for rect in [grid.overflowRect!, grid.minimizeRect] {
                    let point = CGPoint(x: factor * rect.midX, y: factor * rect.midY)
                    send(.leftMouseDown, point)
                    send(.leftMouseUp, point)
                }
                precondition(lists == before + 1 && minimizes == old + 1)
            }
        }
        print("PASS server footer with and without left-behind row, scaled swaps, +N and minimize")

        for factor: CGFloat in [0.85, 1, 1.75] {
            for labels in [false, true] {
                for count in [1, 5] {
                    for extras in 0..<4 {
                        var sample = Snapshot(capacity: limited.capacity, sessions: example.snapshot(count: count).sessions,
                                              leftBehind: LeftBehind(count: extras & 1),
                                              sharedCodex: extras & 2 == 0 ? nil : runtime)
                        sample.setVisibleLimit(1)
                        let grid = sample.layout(art: art, showsLabels: labels)
                        let size = PanelResize.size(grid.panelSize, scale: factor)
                        panel.setFrame(CGRect(x: display.midX - size.width/2, y: display.midY - size.height/2,
                                              width: size.width, height: size.height), display: false)
                        panel.setGrid(sample, layout: grid, scale: factor)
                        let before = panel.frame, actionCount = actions.count
                        let total = CGPoint(x: 184 * factor, y: (grid.top + grid.pillDetails.midY + 9) * factor)
                        send(.leftMouseDown, total)
                        precondition(panel.hasInteraction && !panel.resizingGrid)
                        send(.leftMouseDragged, CGPoint(x: total.x + 43, y: total.y))
                        send(.leftMouseUp, total)
                        precondition(abs(panel.frame.minX - before.minX - 43) < 1 && actions.count == actionCount)
                        let toggle = CGPoint(x: grid.switchRect.midX * factor, y: grid.switchRect.midY * factor)
                        send(.leftMouseDown, toggle)
                        precondition(!panel.hasInteraction)
                        send(.leftMouseUp, toggle)
                        let face = CGPoint(x: 56 * factor, y: (grid.top + 60) * factor)
                        send(.leftMouseDown, face)
                        send(.leftMouseUp, face)
                        precondition(actions.last == .inspect(sample.visible[0].id))
                    }
                }
            }
        }
        print("PASS 48 one-pet total drags, switches and pet clicks including hidden, server and left-behind rows")
        for limit in [3, 4, 8] {
            var sample = example.snapshot(count: 12)
            sample.setVisibleLimit(limit)
            let grid = sample.layout(art: art)
            panel.setContentSize(grid.panelSize)
            panel.setGrid(sample, layout: grid)
            for corner in PanelCorner.allCases {
                let regions = panel.resizeRegions(corner)
                precondition(!regions.isEmpty)
                for button in [grid.minimizeRect, grid.overflowRect!, grid.switchRect] {
                    precondition(regions.allSatisfy { $0.intersection(button).isEmpty })
                    let overlap = button.intersection(corner.region(in: grid.panelSize))
                    if !overlap.isEmpty {
                        let hit = CGPoint(x: overlap.midX, y: overlap.midY)
                        send(.leftMouseDown, hit)
                        precondition(!panel.resizingGrid)
                        send(.leftMouseUp, hit)
                    }
                }
                for region in regions {
                    let hit = CGPoint(x: region.midX, y: region.midY)
                    send(.leftMouseDown, hit)
                    precondition(panel.resizingGrid && panel.holdResize(buttons: 1))
                    precondition(!panel.holdResize(buttons: 0) && !panel.hasInteraction)
                }
            }
        }
        print("PASS cursor and press regions agree around minus and +N, held resize and missing release")
        print("PASS L61 lost releases cancel on both panels, duplicate polls defer, queued release commits once")

        // L115. Press the cube and the last letter of the two outside
        // amounts after a worker arrives. A center press misses this bug.
        do {
            let names = ["api", "docs", "ops", "db", "cli", "qa", "kit", "app"]
            func sample(_ loaded: Bool) -> Snapshot {
                let sessions = names.indices.map { i in
                    let marked = loaded && (i == 4 || i == 7)
                    let docker = ProcessLine(name: "docker", pid: Int32(5200+i),
                                             ramBytes: 48 << 20, cpuPercent: 0)
                    return Session(id: ProcessID(pid: Int32(4100+i), start: 1), agent: .claude,
                                   name: names[i], suffix: "", state: .neutral,
                                   readings: Readings(ramBytes: (marked ? 100 : 52) << 20, cpuPercent: 0),
                                   processes: marked ? [docker] : [])
                }
                return Snapshot(capacity: Capacity(physicalMemoryBytes: 32 << 30, activeLogicalCPUs: 10),
                                sessions: sessions)
            }
            let loaded = sample(true)
            for controls in [ControlPosition.top, .bottom] {
                var sizing = PanelSizing()
                _ = sizing.layout(sample(false), art: art, controls: controls, now: 0)
                let grid = sizing.layout(loaded, art: art, controls: controls, now: 1)
                for scale: CGFloat in [0.85, 1, 1.75] {
                    panel.setContentSize(PanelResize.size(grid.panelSize, scale: scale))
                    panel.setGrid(loaded, layout: grid, scale: scale)
                    for i in [4, 7] {
                        let corner: PanelCorner = i == 4 ? .bottomLeft : .bottomRight
                        let cell = grid.cells[i]
                        let edge = CGPoint(x: i == 4 ? 13 : grid.panelSize.width - 14,
                                           y: cell.frame.minY + cell.foot + 29.75)
                        let target = i == 4 ? 5 : 6
                        let regions = panel.resizeRegions(corner)
                        precondition(!regions.contains { $0.contains(edge) })
                        let press = CGPoint(x: edge.x * scale, y: edge.y * scale)
                        let drop = CGPoint(x: grid.center(target).x * scale, y: grid.center(target).y * scale)
                        let before = actions.count
                        send(.leftMouseDown, press)
                        send(.leftMouseUp, press)
                        precondition(actions.last == .inspect(loaded.visible[i].id))
                        send(.leftMouseDown, press)
                        send(.leftMouseDragged, drop)
                        send(.leftMouseUp, drop)
                        precondition(actions.count == before + 2)
                        precondition(actions.last == .swap(loaded.visible[i].id, loaded.visible[target].id))
                        for dx: CGFloat in [5.25, 10.25, 15.25] {
                            let grip = CGPoint(x: corner.left ? dx : grid.panelSize.width - dx,
                                               y: grid.panelSize.height - (20.5 - dx))
                            precondition(regions.contains { $0.contains(grip) })
                            let point = CGPoint(x: grip.x * scale, y: grip.y * scale)
                            send(.leftMouseDown, point)
                            precondition(panel.resizingGrid)
                            send(.leftMouseUp, point)
                        }
                    }
                }
            }
        }
        print("PASS L115 outer readings inspect and swap, grip resizes at three scales and both control positions")

        // L119. The small star and the upper z can meet the upper-right
        // resize square. Use points from the rendered eight-cloud panel.
        for state in [Activity.recentlyQuiet, .quiet] {
            let clouds = (0..<8).map { i in
                Session(id: ProcessID(pid: Int32(4200+i), start: 1), agent: .codex,
                        name: "pet\(i)", suffix: "", state: state,
                        readings: Readings(ramBytes: 1 << 30, cpuPercent: 0), processes: [])
            }
            let sample = Snapshot(capacity: Capacity(physicalMemoryBytes: 32 << 30, activeLogicalCPUs: 10),
                                  sessions: clouds)
            for labels in [true, false] {
                for scale: CGFloat in [0.85, 1, 1.75] {
                    for controls in [ControlPosition.bottom, .top] {
                        let grid = sample.layout(art: art, showsLabels: labels, controls: controls)
                        panel.setContentSize(PanelResize.size(grid.panelSize, scale: scale))
                        panel.setGrid(sample, layout: grid, scale: scale)
                        let cell = grid.cells[3].frame
                        let mark = state == .recentlyQuiet
                            ? CGPoint(x: cell.maxX - 4.25, y: cell.minY + 7.25)
                            : CGPoint(x: cell.maxX - 5.75, y: cell.minY + 4.75)
                        let regions = panel.resizeRegions(.topRight)
                        precondition(!regions.contains { $0.contains(mark) })
                        let press = CGPoint(x: mark.x * scale, y: mark.y * scale)
                        let drop = CGPoint(x: grid.center(2).x * scale, y: grid.center(2).y * scale)
                        let before = actions.count
                        send(.leftMouseDown, press)
                        send(.leftMouseUp, press)
                        precondition(actions.last == .inspect(clouds[3].id))
                        send(.leftMouseDown, press)
                        send(.leftMouseDragged, drop)
                        send(.leftMouseUp, drop)
                        precondition(actions.count == before + 2 && actions.last == .swap(clouds[3].id, clouds[2].id))
                        for edge in [CGPoint(x: grid.panelSize.width - 4, y: 16),
                                     CGPoint(x: grid.panelSize.width - 16, y: 4)] {
                            precondition(regions.contains { $0.contains(edge) })
                            let point = CGPoint(x: edge.x * scale, y: edge.y * scale)
                            send(.leftMouseDown, point)
                            precondition(panel.resizingGrid)
                            send(.leftMouseUp, point)
                        }
                    }
                }
            }
        }
        print("PASS L119 upper sparkle and sleep mark inspect and swap, outer edges resize with labels on or off")

        for state in [Activity.neutral, .active, .quiet] {
            let names = ["api", "build", "web", "review", "tests"]
            let ram: [UInt64] = [72, 1450, 68, 52, 78]
            let pets = names.indices.map { i in
                Session(id: ProcessID(pid: Int32(i + 11), start: 1), agent: i == 3 ? .claude : .codex,
                        name: names[i], suffix: "", state: state,
                        readings: Readings(ramBytes: ram[i] << 20, cpuPercent: 0), processes: [])
            }
            let snapshot = Snapshot(capacity: Capacity(physicalMemoryBytes: 16 << 30, activeLogicalCPUs: 8),
                                    sessions: pets)
            let grid = snapshot.layout(art: art)
            panel.setContentSize(grid.panelSize)
            panel.setGrid(snapshot, layout: grid)
            let point = CGPoint(x: 183, y: 94)
            precondition(grid.cells[2].frame.contains(point) && grid.petIndex(at: point) == 1)
            precondition(grid.petIndex(at: CGPoint(x: 183, y: 45)) == 2)
            let menu = panel.edgeMenu(at: point)
            precondition(menu?.items.first?.representedObject as? PetDrag.Action == .setHidden(pets[1].id, true))
            send(.leftMouseDown, point)
            send(.leftMouseUp, point)
            precondition(actions.last == .inspect(pets[1].id))
            send(.leftMouseDown, point)
            send(.leftMouseDragged, grid.center(2))
            precondition(preview?.sourceID == pets[1].id)
            send(.leftMouseUp, grid.center(2))
            send(.leftMouseDown, grid.center(4))
            send(.leftMouseDragged, grid.center(2))
            send(.leftMouseDragged, point)
            send(.leftMouseUp, point)
            precondition(actions.last == .swap(pets[4].id, pets[1].id))
        }
        print("PASS L65 visible fur, transparent corner, menu, lift and drop across a previous target")

        // Opposing RAM and CPU loads share centers even after a switch.
        // Exercise real scaled hits, including a name wider than the slot.
        var hits = 0
        for mirrored in [false, true] {
            let pets = limited.sessions.prefix(4).enumerated().map { i, item in
                let large = i.isMultiple(of: 2) != mirrored
                return Session(id: item.id, agent: large ? .claude : .codex,
                               name: i == 0 ? "frontend-accounts-east-release" : item.name, suffix: "",
                               tint: nil, state: .quiet,
                               readings: Readings(ramBytes: (large ? 500 : 60) << 20, cpuPercent: large ? 0 : 80),
                               processes: [])
            }
            let opposing = Snapshot(capacity: Capacity(physicalMemoryBytes: 16 << 30, activeLogicalCPUs: 8),
                                    sessions: pets)
            for scale: CGFloat in [0.85, 1.75] {
                for controls in ControlPosition.allCases {
                    var sizing = PanelSizing()
                    for metric in Metric.allCases {
                        let grid = sizing.layout(opposing, art: art, metric: metric, controls: controls)
                        panel.setContentSize(PanelResize.size(grid.panelSize, scale: scale))
                        panel.setGrid(opposing, layout: grid, scale: scale)
                        func center(_ i: Int) -> CGPoint {
                            CGPoint(x: grid.center(i).x * scale, y: (grid.center(i).y + grid.top) * scale)
                        }
                        for i in 0..<4 {
                            send(.leftMouseDown, center(i))
                            send(.leftMouseUp, center(i))
                            precondition(actions.last == .inspect(pets[i].id))
                            let j = i ^ (metric == .ram ? 1 : 2)
                            send(.leftMouseDown, center(i))
                            send(.leftMouseDragged, center(j))
                            send(.leftMouseUp, center(j))
                            precondition(actions.last == .swap(pets[i].id, pets[j].id))
                            hits += 1
                        }
                    }
                }
            }
        }
        print("PASS \(hits) four-pet clicks and swaps, mirrored CPU and RAM loads, long names and scale limits")

        var shortDrops = 0
        for scale: CGFloat in [0.85, 1.75] {
            for controls in ControlPosition.allCases {
                for labels in [false, true] {
                    for cue in [Activity.active, .quiet, .recentlyQuiet] {
                        var sample = Example.shortRow(cue: cue)
                        var sizing = PanelSizing()
                        for i in [1, 3] {
                            let j = i ^ 2
                            let grid = sizing.layout(sample, art: art, showsLabels: labels, controls: controls)
                            precondition(grid.cells[i].foot > grid.cells[j].foot)
                            panel.setContentSize(PanelResize.size(grid.panelSize, scale: scale))
                            panel.setGrid(sample, layout: grid, scale: scale)
                            let frame = panel.frame
                            let a = grid.cells[i].id, b = grid.cells[j].id
                            func point(_ index: Int) -> CGPoint {
                                let p = grid.center(index)
                                return CGPoint(x: p.x * scale, y: p.y * scale)
                            }
                            send(.leftMouseDown, point(i))
                            send(.leftMouseDragged, point(j))
                            precondition(preview?.targetIndex == j && panel.frame == frame)
                            send(.leftMouseUp, point(j))
                            precondition(actions.last == .swap(a, b) && panel.frame == frame)
                            sample.swapPets(a, b)
                            shortDrops += 1
                        }
                    }
                }
            }
        }
        print("PASS \(shortDrops) scaled four-pet drops into the shorter row with a fixed target")
        checkSettlingDuringDrag(art)

        // Test narrow and wide control rows with and without a hidden list.
        for (count, limit) in [(2, 2), (7, 2), (7, 3), (7, 4), (7, 7), (10, 8)] {
            for factor: CGFloat in [0.85, 1.75] {
                for footer in [false, true] {
                    var sample = Snapshot(capacity: limited.capacity, sessions: example.snapshot(count: count).sessions,
                                          leftBehind: LeftBehind(count: footer ? 1 : 0),
                                          sharedCodex: footer ? runtime : nil)
                    sample.setVisibleLimit(limit)
                    let grid = sample.layout(art: art, controls: .bottom)
                    let view = PanelView(snapshot: sample, art: art, metric: .constant(.ram),
                                         geometry: grid, panelScale: factor, inspect: { _ in })
                    let host = NSHostingView(rootView: view)
                    host.sizingOptions = []
                    panel.contentView = host
                    panel.setContentSize(PanelResize.size(grid.panelSize, scale: factor))
                    panel.setGrid(sample, layout: grid, scale: factor)
                    host.layoutSubtreeIfNeeded()
                    let original = panel.frame
                    func scaled(_ point: CGPoint) -> CGPoint {
                        CGPoint(x: point.x * factor, y: point.y * factor)
                    }
                    func pet(_ i: Int) -> CGPoint {
                        scaled(CGPoint(x: grid.center(i).x, y: grid.center(i).y + grid.top))
                    }
                    let a = pet(0), b = pet(limit - 1)
                    send(.leftMouseDown, a)
                    send(.leftMouseDragged, b)
                    send(.leftMouseUp, b)
                    precondition(actions.last == .swap(sample.visible[0].id, sample.visible.last!.id))
                    if let chip = grid.overflowRect {
                        let target = scaled(CGPoint(x: chip.midX, y: chip.midY))
                        let before = lists
                        send(.leftMouseDown, target)
                        send(.leftMouseUp, target)
                        precondition(lists == before + 1)
                        send(.leftMouseDown, a)
                        send(.leftMouseDragged, target)
                        send(.leftMouseUp, target)
                        precondition(actions.last == .setHidden(sample.visible[0].id, true))
                    }
                    let minus = scaled(CGPoint(x: grid.minimizeRect.midX, y: grid.minimizeRect.midY))
                    let before = minimizes, oldMenus = menus
                    send(.rightMouseDown, minus)
                    send(.leftMouseDown, minus)
                    send(.leftMouseUp, minus)
                    precondition(minimizes == before + 1 && menus == oldMenus + 1)
                    let toggle = scaled(CGPoint(x: grid.controlsStart + grid.switchWidth * 0.75,
                                                y: grid.minimizeRect.midY))
                    send(.leftMouseDown, toggle)
                    precondition(!panel.hasInteraction, "Metric switch must reach SwiftUI without starting a drag")
                    send(.leftMouseUp, toggle)
                    // The same x coordinate, one row lower, must move the panel.
                    let number = CGPoint(x: toggle.x, y: toggle.y + 26 * factor)
                    send(.leftMouseDown, number)
                    precondition(panel.hasInteraction && !panel.isDraggingPet && !panel.resizingGrid)
                    send(.leftMouseDragged, CGPoint(x: number.x + 12, y: number.y - 10))
                    send(.leftMouseUp, number)
                    precondition(panel.frame.origin != original.origin && !panel.hasInteraction)
                    panel.setFrameOrigin(original.origin)
                    for corner in PanelCorner.allCases {
                        let rect = corner.region(in: grid.panelSize)
                        let p = scaled(CGPoint(x: rect.midX, y: rect.midY))
                        send(.leftMouseDown, p)
                        precondition(panel.resizingGrid)
                        send(.leftMouseUp, p)
                    }
                    precondition(!panel.hasInteraction && panel.frame == original)
                }
            }
        }
        print("PASS bottom controls, server, scaled swaps, +N, switch routing, dragging totals, minimize, menu and resize")

        // Exercise the same layers the visible app uses. Offscreen SwiftUI
        // previews use the still path and cannot detect a missing live label.
        func canvases(_ root: NSView) -> [PetCanvas] {
            if let canvas = root as? PetCanvas { return [canvas] }
            return root.subviews.flatMap { canvases($0) }
        }
        let initial = limited.layout(art: art, metric: .cpu)
        func scene(_ sample: Snapshot, _ motion: PanelMotion?, style: PanelAppearance = .pearlLight) -> some View {
            PanelView(snapshot: sample, art: art, metric: .constant(.ram), geometry: logical,
                      motion: motion, surface: themes[style], inspect: { _ in })
        }
        let view = NSHostingView(rootView: scene(limited, nil))
        view.sizingOptions = []
        panel.contentView = view
        panel.setContentSize(logical.panelSize)
        panel.setGrid(limited, layout: logical)
        view.layoutSubtreeIfNeeded()
        let livePets = canvases(view)
        precondition(livePets.count == 3)
        func layers(_ pet: PetCanvas) -> [CALayer] {
            pet.layer!.sublayers!.first!.sublayers!
        }
        let captions = livePets.map { layers($0)[2].contents as! CGImage }
        var revised = limited
        revised.machine = MachineUsage(ramBytes: 25 << 29, cpuPercent: 87)
        view.rootView = scene(revised, nil)
        view.layoutSubtreeIfNeeded()
        let refreshed = canvases(view)
        precondition(refreshed.count == captions.count)
        for (index, pet) in refreshed.enumerated() {
            let parts = layers(pet)
            precondition(parts[1].contents != nil && parts[2].contents as! CGImage === captions[index])
        }
        // With identical data the caption cache still has to respect palette changes.
        let frame = panel.frame
        var previousCaption: CGImage?
        for style in [PanelAppearance.pearlLight, .pearlDark, .meadow, .glass] {
            panel.appearance = themes[style].nativeAppearance
            view.rootView = scene(revised, nil, style: style)
            view.layoutSubtreeIfNeeded()
            let pets = canvases(view)
            precondition(panel.frame == frame && pets.count == 3)
            let caption = layers(pets[0])[2].contents as! CGImage
            if style == .pearlDark || style == .meadow { precondition(caption !== previousCaption) }
            previousCaption = caption
        }
        precondition(panel.appearance == nil)
        print("PASS live palette switches refresh cached captions and preserve panel frame")
        let transition = PanelMotion(start: initial, began: CACurrentMediaTime(), duration: 4)
        view.rootView = scene(revised, transition)
        view.layoutSubtreeIfNeeded()
        let halfway = transition.current(to: logical, at: transition.began + 2)
        panel.onGridPress = {
            panel.setGrid(revised, layout: halfway)
            view.rootView = scene(revised, nil)
        }
        send(.leftMouseDown, halfway.center(1))
        send(.leftMouseUp, halfway.center(1))
        precondition(actions.last == .inspect(revised.visible[1].id))
        panel.onGridPress = nil
        let testPet = PetCanvas()
        for reduced in [false, true] {
            let pet = MovingPet(sprite: art.sprite(.cloud, .sky, .active), cell: logical.cells[0], cloud: true,
                                state: .active, reduced: reduced, dark: false, caption: nil,
                                motion: transition, index: 0, resolution: 2)
            testPet.show(pet)
            let parts = layers(testPet)
            precondition((parts[1].animation(forKey: "hop") == nil) == reduced)
            precondition((parts[1].animation(forKey: "reading") == nil) == reduced)
            precondition((parts[3].contents != nil) == reduced)
        }
        print("PASS live sprite and caption layers, isolated Mac updates, motion interruption and Reduce Motion")
        checkCaptionGrowth(logical, art: art)
        checkMarkGrowth(art)
        func markTest(_ state: Activity, entry: Bool = false, dark: Bool = false, reduced: Bool = false) -> MovingPet {
            MovingPet(sprite: art.sprite(.cloud, .apricot, state), cell: logical.cells[0], cloud: true,
                      state: state, reduced: reduced, dark: dark, caption: nil, motion: nil,
                      index: 0, resolution: 2, enteredRecentlyQuiet: entry)
        }
        let mark = layers(testPet)[3]
        testPet.show(markTest(.quiet))
        let zz = mark.position
        testPet.show(markTest(.recentlyQuiet, entry: true))
        let animation = mark.animation(forKey: "shimmer") as! CAAnimationGroup
        let pulses = animation.animations!.first as! CAKeyframeAnimation
        precondition(mark.position == zz && mark.contents != nil && animation.duration == 1.9)
        precondition(animation.repeatCount == 0 && animation.isRemovedOnCompletion)
        let peaks = pulses.values!.compactMap { ($0 as? NSNumber)?.doubleValue }
        precondition(peaks.count == 5 && peaks.filter { $0 > 1 }.count == 2)
        precondition(layers(testPet)[1].animation(forKey: "hop") == nil)
        mark.removeAnimation(forKey: "shimmer")
        testPet.show(markTest(.recentlyQuiet, entry: true, dark: true))
        precondition(mark.animation(forKey: "shimmer") == nil)
        testPet.show(markTest(.neutral))
        testPet.show(markTest(.recentlyQuiet))
        precondition(mark.contents != nil && mark.animation(forKey: "shimmer") == nil)
        testPet.show(markTest(.neutral))
        testPet.show(markTest(.recentlyQuiet, entry: true))
        precondition(mark.animation(forKey: "shimmer") != nil)
        testPet.show(markTest(.recentlyQuiet, entry: true, reduced: true))
        precondition(mark.contents != nil && mark.animation(forKey: "shimmer") == nil)
        testPet.show(markTest(.recentlyQuiet))
        precondition(mark.animation(forKey: "shimmer") == nil)
        testPet.show(markTest(.active))
        precondition(mark.contents == nil && layers(testPet)[1].animation(forKey: "hop") != nil)
        let recreated = PetCanvas()
        recreated.show(markTest(.recentlyQuiet, entry: true))
        precondition(layers(recreated)[3].animation(forKey: "shimmer") == nil)
        print("PASS Recently quiet live zz anchor, two finite pulses, no replay, Reduce Motion and hop handoff")
    }

    // Hold poll five until mouse-up, as Main.render does during a live drag.
    // A correction belongs to the session even when it lands in another row.
    static func checkSettlingDuringDrag(_ art: Artwork) {
        let panel = CornerPanel(petPanel: true)
        var action: PetDrag.Action?
        var preview: PetDrag?
        panel.onAction = { action = $0 }
        panel.onPreview = { preview = $0 }
        let cap = Capacity(physicalMemoryBytes: 16 << 30, activeLogicalCPUs: 8)
        func sample(_ count: Int, _ t: Int) -> Snapshot {
            let pets = (0..<count).map { i in
                let mib = i == 0 && t > 0 ? 288 : 225
                return Session(id: ProcessID(pid: Int32(i+1), start: 1), agent: .codex, name: "pet",
                               suffix: "", tint: .sky, state: .quiet,
                               readings: Readings(ramBytes: UInt64(mib) << 20, cpuPercent: 0), processes: [])
            }
            return Snapshot(capacity: cap, sessions: pets, sampledAt: Date(timeIntervalSinceReferenceDate: Double(t)))
        }
        func send(_ type: NSEvent.EventType, _ point: CGPoint, _ scale: CGFloat) {
            let p = CGPoint(x: point.x * scale, y: panel.frame.height - point.y * scale)
            panel.sendEvent(NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: 1,
                windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
        }
        var drops = 0
        for count in [4, 5] {
            let dest = (count + 1) / 2
            for scale: CGFloat in [0.85, 1, 1.75] {
                for labels in [true, false] {
                    var sizing = PanelSizing()
                    for t in 0...3 { _ = sizing.layout(sample(count, t), art: art, showsLabels: labels) }
                    let fourth = sample(count, 4)
                    let grid = sizing.layout(fourth, art: art, showsLabels: labels)
                    panel.setContentSize(PanelResize.size(grid.panelSize, scale: scale))
                    panel.setGrid(fourth, layout: grid, scale: scale)
                    let frame = panel.frame
                    let a = grid.cells[0].id, b = grid.cells[dest].id
                    send(.leftMouseDown, grid.center(0), scale)
                    send(.leftMouseDragged, grid.center(dest), scale)
                    let frozen = preview
                    var fifth = sample(count, 5)
                    precondition(panel.isDraggingPet && frozen?.action == .swap(a, b))
                    let landing = grid.swapLanding(a, b)!
                    send(.leftMouseUp, grid.center(dest), scale)
                    precondition(action == frozen?.action && !panel.isDraggingPet)
                    fifth.swapPets(a, b)
                    let end = sizing.layout(fifth, art: art, showsLabels: labels)
                    var expected = landing
                    expected.cells[dest].width = cap.width(288.0/1024, metric: .ram, base: 63.5)
                    precondition(end == expected && end != landing && end.cells[dest].id == a)
                    precondition(landing.duration(to: end, reduced: true) == 0)
                    precondition(landing.duration(to: end, reduced: false) > 0)
                    let sprite = art.sprite(.cloud, .sky, .quiet)
                    let canvas = PetCanvas()
                    let motion = PanelMotion(start: landing, began: CACurrentMediaTime(), duration: 1)
                    for reduced in [false, true] {
                        canvas.show(MovingPet(sprite: sprite, cell: end.cells[dest], cloud: true,
                            state: .quiet, reduced: reduced, dark: false, caption: nil,
                            motion: motion, index: dest, resolution: scale))
                        let group = canvas.layer!.sublayers!.first!
                        let body = group.sublayers![1]
                        precondition(group.animation(forKey: "reading") == nil)
                        precondition((body.animation(forKey: "reading") == nil) == reduced)
                        precondition(abs(body.transform.m11 * sprite.base - end.cells[dest].width) < 0.001)
                    }
                    panel.setGrid(fifth, layout: end, scale: scale)
                    send(.leftMouseDown, grid.center(dest), scale)
                    send(.leftMouseUp, grid.center(dest), scale)
                    precondition(action == .inspect(a) && panel.frame == frame)
                    let cpu = sizing.layout(fifth, art: art, metric: .cpu, showsLabels: labels)
                    precondition(!end.movesCells(to: cpu))
                    precondition(sizing.layout(fifth, art: art, showsLabels: labels) == end)
                    let toggled = sizing.layout(fifth, art: art, showsLabels: !labels)
                    precondition(toggled.cells[dest].width == end.cells[dest].width)
                    drops += 1
                }
            }
        }
        print("PASS L15 \(drops) native cross-row drops on correction, immediate clicks, metric and label switches")
    }

    // Evaluation 7. Simulate work areas independently of the test Mac's
    // display, but use native events and actual AppKit window coordinates.
    static func checkHideTargets(_ sample: Snapshot, art: Artwork) {
        let panel = CornerPanel(petPanel: true), inspector = CornerPanel()
        let layout = sample.layout(art: art)
        let scale = PanelResize.range.upperBound
        let size = PanelResize.size(layout.panelSize, scale: scale)
        let listSize = HiddenSessionsView.size(count: sample.hiddenCount)
        panel.setGrid(sample, layout: layout, scale: scale)
        let sync = sample.visible.firstIndex { $0.name == "sync" }!
        let ocean = sample.visible.firstIndex { $0.name == "ocean" }!
        let source = sample.visible[sync].id
        let swap = PetDrag.Action.swap(source, sample.visible[ocean].id)
        var action: PetDrag.Action?
        var preview: PetDrag?
        var destination: CGRect?
        panel.onAction = { action = $0 }
        panel.onPreview = { preview = $0 }
        panel.destinationFrame = { destination }
        func send(_ type: NSEvent.EventType, _ point: CGPoint) {
            let local = panel.convertPoint(fromScreen: point)
            panel.sendEvent(NSEvent.mouseEvent(with: type, location: local, modifierFlags: [], timestamp: 1,
                windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
        }
        func screenPoint(_ p: CGPoint) -> CGPoint {
            CGPoint(x: panel.frame.minX + p.x * scale, y: panel.frame.maxY - p.y * scale)
        }
        var full = 0, compact = 0
        for height: CGFloat in [800, 720] {
            let screen = CGRect(x: 0, y: 0, width: 1280, height: height)
            for y in [0, (height - size.height) / 2, height - size.height] {
                panel.setFrame(CGRect(x: screen.midX - size.width / 2, y: y, width: size.width,
                                      height: size.height), display: false)
                let start = screenPoint(layout.center(sync)), end = screenPoint(layout.center(ocean))
                let outside = CGPoint(x: panel.frame.minX - 5, y: panel.frame.midY)
                let overlap = CGRect(origin: CGPoint(x: screen.maxX - listSize.width, y: y), size: listSize)
                precondition(overlap.contains(end))
                for open in [false, true] {
                    for path in ["return", "direct", "hide"] {
                        action = nil
                        destination = open ? overlap : nil
                        var prepared = false
                        panel.onDragMoved = { drag, _ in
                            guard !prepared, let target = HideTarget.temporary(grid: panel.frame, screen: screen,
                                listSize: listSize, inspector: destination, showingList: open,
                                outside: drag.outsideGrid) else { return }
                            prepared = true
                            inspector.setFrame(target.frame!, display: false)
                            destination = inspector.frame
                            precondition(screen.contains(inspector.frame) && !panel.frame.intersects(inspector.frame))
                            if !open && path == "return" {
                                if case .list = target { full += 1 }
                                if case .compact = target { compact += 1 }
                            }
                        }
                        send(.leftMouseDown, start)
                        if path != "direct" { send(.leftMouseDragged, outside) }
                        let hide = path == "hide"
                        let point = hide ? CGPoint(x: destination!.midX, y: destination!.midY) : end
                        send(.leftMouseDragged, point)
                        precondition(preview?.overDestination == hide && preview?.targetIndex == (hide ? nil : ocean))
                        send(.leftMouseUp, point)
                        precondition(action == (hide ? .setHidden(source, true) : swap) && !panel.hasInteraction)
                        precondition(prepared == (open || path != "direct"))
                        panel.onDragMoved = nil
                    }
                }
                // A stale or manually moved window must never steal a grid drop.
                destination = overlap
                send(.leftMouseDown, start)
                send(.leftMouseDragged, outside)
                send(.leftMouseUp, end)
                precondition(action == swap)
            }
        }
        precondition(full == 2 && compact == 4)
        print("PASS L31 return, direct swap and deliberate hide at six positions, list closed and already open")

        let grid = panel.frame
        let clear = CGRect(x: grid.maxX + 20, y: grid.minY, width: listSize.width, height: listSize.height)
        precondition(HideTarget.temporary(grid: grid, screen: grid.union(clear), listSize: listSize,
                                         inspector: clear, showingList: true, outside: true) == nil)
        precondition(HideTarget.temporary(grid: grid, screen: grid, listSize: listSize,
                                         inspector: nil, showingList: false, outside: true) == .unavailable)
        destination = nil
        let chip = layout.overflowRect!
        let start = screenPoint(layout.center(sync)), outside = CGPoint(x: grid.minX - 4, y: grid.midY)
        for hide in [false, true] {
            send(.leftMouseDown, start)
            send(.leftMouseDragged, outside)
            send(.leftMouseUp, hide ? screenPoint(CGPoint(x: chip.midX, y: chip.midY)) : outside)
            precondition(action == (hide ? .setHidden(source, true) : .cancel))
        }
        print("PASS L31 existing clear list, overlapping mouse-up, no space, cancellation and +N fallback")
    }
}
