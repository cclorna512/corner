import AppKit
import SwiftUI

private actor Poller {
    var sampler = Sampler()
    private var machine = MachineMonitor()
    func poll(woke: Bool, inspecting: ProcessID?) -> (Snapshot, Bool) {
        var value = sampler.poll(woke: woke, inspecting: inspecting)
        value.machine = machine.sample(capacity: value.capacity, woke: woke)
        return (value, sampler.needsWorkerSamples)
    }
    func observeWorkers() { sampler.observeWorkers() }
}

@MainActor
private final class Display: ObservableObject {
    static let hideLabelsKey = "hidePetLabels"
    static let limitKey = "maximumVisiblePets"
    static let scaleKey = "panelScale"
    let themes = PanelThemes(resources: Bundle.main.resourceURL)
    @Published var appearance: PanelAppearance
    var surface: PanelSurface { themes[appearance] }
    @Published var showsLabels = !UserDefaults.standard.bool(forKey: hideLabelsKey)
    private(set) var snapshot: Snapshot
    private(set) var readout: PanelReadout?
    let currentTotals = CurrentTotals()

    func receive(_ value: Snapshot, layout: PanelLayout, inspecting: Bool) -> Bool {
        let next = PanelReadout(value, layout: layout)
        let separate = layout.metric == .cpu && !layout.isPill
        if separate && currentTotals.value != next.totals { currentTotals.value = next.totals }
        let redraw = inspecting || (separate ? !next.matchesOutsideTotals(readout) : next != readout)
        if redraw { objectWillChange.send() }
        snapshot = value
        readout = next
        return redraw
    }
    var onMetricChange: (() -> Void)?
    @Published var metric: Metric = .ram {
        didSet { if metric != oldValue { onMetricChange?() } }
    }
    @Published var demo = false
    @Published var selected: ProcessID?
    @Published var drag: PetDrag?
    @Published var listViewport: CGSize?
    @Published var listPosition: HiddenListPosition?
    init(_ snapshot: Snapshot) {
        self.snapshot = snapshot
        let systemDark = NSApplication.shared.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let requested = PanelAppearance.launch(arguments: CommandLine.arguments, defaults: .standard,
                                               systemDark: systemDark)
        appearance = themes.choices.contains(requested) ? requested : .glass
    }
}

private struct OpacityControl: View {
    @AppStorage(Cove.opacityKey) private var opacity = Cove.defaultOpacity
    @Environment(\.accessibilityReduceTransparency) private var reduced

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("Opacity")
                Spacer()
                Text(reduced ? "Solid" : opacity.formatted(.percent.precision(.fractionLength(0))))
                    .foregroundStyle(.secondary).monospacedDigit()
            }
            Slider(value: $opacity, in: 0.15...1, step: 0.05)
                .accessibilityLabel("Opacity")
                .disabled(reduced)
        }
        .padding(.horizontal, 15)
        .frame(width: 220, height: 54)
    }
}

// Keep movement updates out of the inspector and Hidden sessions list.
@MainActor
private final class PanelGeometry: ObservableObject {
    @Published var layout: PanelLayout?
    @Published var scale: CGFloat = 1
    var motion: PanelMotion?
}

private struct LivePanel: View {
    @ObservedObject var geometry: PanelGeometry
    @ObservedObject var display: Display
    let art: Artwork
    let minimize: () -> Void
    let showHidden: () -> Void
    let hidePet: (ProcessID) -> Void
    let swap: (ProcessID, ProcessID) -> Void
    let inspect: (ProcessID) -> Void
    var body: some View {
        PanelView(snapshot: display.snapshot, art: art, metric: $display.metric,
                  demo: display.demo, showsLabels: display.showsLabels,
                  geometry: geometry.layout, readout: display.readout, currentTotals: display.currentTotals,
                  panelScale: geometry.scale, motion: geometry.motion,
                  surface: display.surface,
                  drag: display.drag, minimize: minimize, showHidden: showHidden,
                  hidePet: hidePet, swap: swap, inspect: inspect)
    }
}

private final class PanelHost: NSHostingView<LivePanel> {
    override func resetCursorRects() {
        super.resetCursorRects()
        guard let panel = window as? CornerPanel else { return }
        for corner in PanelCorner.allCases {
            let scale = panel.gridScale
            let cursor: NSCursor
            if #available(macOS 15.0, *) {
                let position: NSCursor.FrameResizePosition = switch corner {
                case .topLeft: .topLeft
                case .topRight: .topRight
                case .bottomLeft: .bottomLeft
                case .bottomRight: .bottomRight
                }
                cursor = .frameResize(position: position, directions: .all)
            } else { cursor = .crosshair }
            for region in panel.resizeRegions(corner) {
                var area = region.applying(CGAffineTransform(scaleX: scale, y: scale))
                if !isFlipped { area.origin.y = bounds.height - area.maxY }
                addCursorRect(area, cursor: cursor)
            }
        }
    }
}

private struct LiveInspector: View {
    @ObservedObject var display: Display
    let art: Artwork
    let target: HideTarget?
    let inspect: (ProcessID) -> Void
    let setHidden: (ProcessID, Bool) -> Void
    let close: () -> Void
    let keepsList: Bool
    let back: () -> Void

    // A menu or accessibility callback can outlive the SwiftUI button.
    // Recheck the full identity on the page that offered the action.
    private func canActOnRow(_ id: ProcessID) -> Bool {
        target == nil && display.selected == nil && display.snapshot.hidden.contains { $0.id == id }
    }

    var body: some View {
        if case .compact = target {
            HidePetTarget(highlighted: display.drag?.overDestination == true && display.drag?.outsideGrid == true)
        } else {
            let listing = target != nil || display.selected == nil
            ZStack {
                // Keep the same scroll view mounted at its own size while
                // reading details. Only the front page accepts input.
                if keepsList || listing {
                    HiddenSessionsView(snapshot: display.snapshot, metric: display.metric, art: art,
                                       drag: display.drag, viewport: target == nil ? display.listViewport : nil,
                                       position: target == nil ? display.listPosition : nil,
                                       inspect: { id in if canActOnRow(id) { inspect(id) } },
                                       setHidden: { id, flag in if canActOnRow(id) { setHidden(id, flag) } },
                                       close: close)
                        .opacity(listing ? 1 : 0).allowsHitTesting(listing).accessibilityHidden(!listing)
                }
                if !listing, let id = display.selected,
                   let session = display.snapshot.sessions.first(where: { $0.id == id }) {
                    InspectorView(session: session, snapshot: display.snapshot, metric: display.metric,
                                  art: art, back: keepsList ? back : nil, setHidden: setHidden, close: close) { delta in
                        display.selected = display.snapshot.next(id, by: delta)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

@main @MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let poller = Poller()
    private var item: NSStatusItem!
    private var art: Artwork!
    private let panel = CornerPanel(petPanel: true)
    private let inspector = CornerPanel()
    private let dragImage = PetDragImage()
    private var restoreInspector: (() -> Void)?
    private var browsingHidden = false
    private let display = Display(Snapshot(capacity: .current, sessions: []))
    private var live = Snapshot(capacity: .current, sessions: [])
    private var demo: Snapshot?
    private var visitedDemo = false
    // Capture once at launch. A rebuild can replace the bundle while the
    // previous executable is still running.
    private let buildID = Bundle.main.object(forInfoDictionaryKey: "CornerBuildID") as? String ?? "development"
    #if PREVIEW
    private var quietDemo: QuietDemo?
    #endif
    private var mode = PanelMode()
    private var placement = PanelPlacement()
    private var sizing = PanelSizing()
    private var controlPosition = ControlPosition.saved()
    private var preferredScale = PanelResize.bounded(UserDefaults.standard.object(forKey: Display.scaleKey) as? Double ?? 1)
    private let geometry = PanelGeometry()
    private var frameTransition: (timer: Timer, motion: PanelMotion, end: PanelLayout)?
    private var heldGridSize: CGSize?
    private var listApproach = ListApproach()
    private var listPlacementPending = false
    private var metricSwitchUntil: CFTimeInterval = 0
    private var interacting: Bool { panel.hasInteraction || inspector.hasInteraction }
    private var woke = false
    private var task: Task<Void, Never>?

    static func main() throws {
        #if PREVIEW
        if CommandLine.arguments.contains("--verify-demo") {
            guard let resources = Bundle.main.resourceURL else { throw CocoaError(.fileNoSuchFile) }
            _ = try Artwork(resources: resources)
            let example = try Example.load(from: resources)
            var quiet = QuietDemo()
            guard (Bundle.main.object(forInfoDictionaryKey: "CornerBuildID") as? String)?.count == 12,
                  example.snapshot().sessions[1].top(.cpu).first?.cpuPercent == 96,
                  PanelThemes(resources: resources).choices == PanelAppearance.allCases,
                  quiet.snapshot(after: 0).sessions.first?.state == .neutral,
                  quiet.snapshot(after: 2).sessions.first?.enteredRecentlyQuiet == true,
                  quiet.snapshot(after: 122).sessions.first?.state == .quiet,
                  example.snapshot().sessions.count == 5, example.snapshot(count: 12).hiddenCount == 2,
                  example.snapshot().sessions.first?.top(.ram).first?.pid == 4980 else {
                throw CocoaError(.fileReadCorruptFile)
            }
            print("PASS standalone preview artwork, five-session example, inspector and twelve-session demo")
            return
        }
        #endif
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            guard let resources = Bundle.main.resourceURL else { throw CocoaError(.fileNoSuchFile) }
            art = try Artwork(resources: resources)
            #if PREVIEW
            let five = CommandLine.arguments.contains("--demo-five")
            if CommandLine.arguments.contains("--demo-quiet") {
                quietDemo = QuietDemo()
                demo = quietDemo?.snapshot(after: 0)
            } else {
                demo = try Example.load(from: resources).snapshot(count: five ? 5 : 12)
            }
            if five || quietDemo != nil { mode.toggleDemo() }
            #endif
        }
        catch {
            NSAlert(error: error).runModal()
            NSApp.terminate(nil)
            return
        }
        applyAppearance()
        let limit = UserDefaults.standard.object(forKey: Display.limitKey) as? Int ?? Snapshot.sessionLimit
        live.setVisibleLimit(limit)
        demo?.setVisibleLimit(limit)
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = CloudMark.menuImage()
        item.button?.toolTip = "Agent Corner"
        item.button?.setAccessibilityLabel("Agent Corner")
        display.onMetricChange = { [weak self] in self?.render(releaseList: true) }
        panel.onMinimize = { [weak self] in self?.hidePanel() }
        panel.onGridPress = { [weak self] in self?.freezeGrid() }
        inspector.onGridPress = panel.onGridPress
        inspector.onListScroll = { [weak self] in self?.releaseListPosition() }
        panel.onResize = { [weak self] scale, finished in
            guard let self else { return }
            self.geometry.scale = scale
            if finished {
                self.heldGridSize = nil
                // Dragging against a screen edge can leave the fitted size
                // unchanged. Keep the requested zoom for a roomier layout.
                if let layout = self.geometry.layout, scale != self.fittedScale(for: layout) {
                    self.saveScale(scale)
                }
                self.render(releaseList: true)
                if self.inspector.isVisible { self.positionInspector(allowHold: false) }
            }
        }
        panel.onMenu = { [weak self] event in
            guard let self, let content = self.panel.contentView else { return }
            NSMenu.popUpContextMenu(self.makeMenu(), with: event, for: content)
        }
        panel.onShowHidden = { [weak self] in
            guard let self else { return }
            // A control press holds the panel just like a pet press. Apply
            // queued readings before building the list on release.
            if !self.mode.demo && self.display.snapshot.sampledAt != self.live.sampledAt { self.render() }
            if !self.display.snapshot.hidden.isEmpty { self.inspect(nil) }
        }
        panel.destinationFrame = { [weak self] in
            guard let self, self.inspector.isVisible,
                  self.restoreInspector != nil || self.display.selected == nil else { return nil }
            return self.inspector.frame
        }
        inspector.destinationFrame = { [weak self] in
            guard let self, self.panel.isVisible else { return nil }
            return self.panel.frame
        }
        for window in [panel, inspector] {
            window.onDragMoved = { [weak self] drag, point in self?.trackTransfer(drag, at: point) }
            window.onPreview = { [weak self] drag in
                guard let self else { return }
                self.display.drag = drag
                if drag == nil {
                    self.dragImage.hide()
                    self.restoreInspector?()
                    self.restoreInspector = nil
                }
            }
            window.onAction = { [weak self] action in self?.handle(action) }
        }
        updateMenu()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(wake),
            name: NSWorkspace.didWakeNotification, object: nil)
        task = Task { [weak self] in
            while !Task.isCancelled, let self {
                let start = ContinuousClock.now
                let reset = self.woke
                self.woke = false
                let (value, refine) = await self.poller.poll(woke: reset, inspecting: self.display.selected)
                self.receive(value)
                let deadline = start.advanced(by: .seconds(value.pollSeconds))
                if refine {
                    for ms in [250, 500, 750] {
                        let when = start.advanced(by: .milliseconds(ms))
                        guard when > ContinuousClock.now else { continue }
                        try? await Task.sleep(until: when, clock: .continuous)
                        guard !Task.isCancelled, !self.woke, ContinuousClock.now < deadline else { break }
                        await self.poller.observeWorkers()
                    }
                }
                try? await Task.sleep(until: deadline, clock: .continuous)
            }
        }
    }

    @objc private func wake() {
        woke = true
        sizing.didWake()
        if panel.resizingGrid { render(reposition: true) }
    }

    func applicationDidResignActive(_ notification: Notification) {
        if panel.resizingGrid { render(reposition: true) }
    }

    private func receive(_ snapshot: Snapshot) {
        panel.recoverInterruptedPress(at: snapshot.sampledAt)
        inspector.recoverInterruptedPress(at: snapshot.sampledAt)
        let changed = live.isEmpty != snapshot.isEmpty || live.scanFailed != snapshot.scanFailed ||
                      live.sessions.isEmpty != snapshot.sessions.isEmpty
        if !mode.demo { sizing.replacingSample(live.sampledAt, with: snapshot.sampledAt) }
        live = snapshot.keepingOrder(of: live)
        #if PREVIEW
        if let previous = demo, let sample = quietDemo?.snapshot() {
            demo = sample.keepingOrder(of: previous)
        }
        #endif
        mode.received(snapshot, hasDemo: demo != nil)
        if mode.demo { visitedDemo = true }
        if changed || display.demo != mode.demo {
            display.demo = mode.demo
            updateMenu()
        }
        if !panel.isVisible && (mode.hidden || (!mode.demo && live.isEmpty)) { return }
        // A poll can straddle mouse-up. Keep its readings for the end of
        // the short resize unless the visible roster has changed.
        if let frameTransition, !changed, !mode.demo,
           CACurrentMediaTime() < frameTransition.motion.began + frameTransition.motion.duration,
           (!inspector.isVisible || display.selected != nil || live.hidden.map(\.id) == display.snapshot.hidden.map(\.id)),
           live.visible.map(\.id) == frameTransition.end.cells.map(\.id) { return }
        render()
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        if panel.isVisible { render(reposition: true) }
    }

    // A second Finder launch delivers a reopen event to the existing app.
    // Its status item or the inspector can count as visible while the grid is hidden.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard item != nil else { return true }
        if sender.isHidden { sender.unhideWithoutActivation() }
        showPanel()
        if !panel.isVisible {
            // The live build normally has no panel between sessions.
            makeMenu().popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        }
        return false
    }

    private func render(reposition: Bool = false, drop: PanelLayout? = nil, releaseList: Bool = false) {
        stopFrameTransition()
        if reposition {
            panel.cancelPetDrag()
            inspector.cancelPetDrag()
        }
        // Capture the user's drag before ordering out or replacing the content.
        placement.remember(panel.isVisible ? panel.frame : nil)
        guard let snapshot = mode.visible(live: live, example: demo) else {
            heldGridSize = nil
            geometry.motion = nil
            panel.setGrid(nil, layout: nil)
            geometry.layout = nil
            closeInspector()
            panel.orderOut(nil)
            panel.contentView = nil
            return
        }
        // Freeze both layout and roster while the drag uses its original
        // diagonal. The latest sample is already in live for mouse-up.
        let interruptedResize = panel.resizingGrid
        if interruptedResize, panel.holdResize(interrupted: reposition) { return }
        // Stop on mouse-down, including the distance before drag recognition.
        // A changed roster invalidates the gesture instead of retargeting it.
        if interacting && !reposition && display.showsLabels == geometry.layout?.showsLabels {
            if snapshot.visible.map(\.id) == display.snapshot.visible.map(\.id) &&
                snapshot.hidden.map(\.id) == display.snapshot.hidden.map(\.id) { return }
            panel.cancelPetDrag()
            inspector.cancelPetDrag()
        }
        let available = (panel.screen ?? NSScreen.main)?.visibleFrame.size
        // A second poll may retarget the pet animation, but the original
        // metric transition still owns its full time on screen.
        let switching = CACurrentMediaTime() < metricSwitchUntil
        var next = sizing.layout(snapshot, art: art, metric: display.metric,
                                 showsLabels: display.showsLabels, demo: display.demo, controls: controlPosition,
                                 preferredScale: preferredScale, available: available,
                                 allowRefit: !switching && !interacting && !inspector.isVisible && !reposition && drop == nil &&
                                     !interruptedResize && !panel.frame.contains(NSEvent.mouseLocation))
        // A fresh reading can move the row under a stationary cursor before
        // mouse-down. Keep only the conflicting geometry, never the sample.
        let previousPosition = display.listPosition
        let pointer = inspector.isVisible ? NSEvent.mouseLocation : .zero
        let aiming = inspector.isVisible && browsingHidden && display.selected == nil && !reposition && !releaseList &&
            drop == nil && !interruptedResize && (!interacting || inspector.movingList) &&
            listApproach.protects(inspector.frame, pointer: pointer, now: CACurrentMediaTime())
        let position = aiming ? inspector.listPosition(keeping: previousPosition, at: pointer,
                                                       next: snapshot) : nil
        if previousPosition != position { display.listPosition = position }
        heldGridSize = nil
        if aiming, let old = geometry.layout, wouldDisplaceList(next) {
            // Fit a changed lineup beside the list without changing saved zoom.
            heldGridSize = HideTarget.gridRoom(panel.frame, keeping: inspector.frame, available: available)
            next = next.fittingSlots(of: old) ?? next
        }
        let redraw = display.receive(snapshot, layout: next, inspecting: inspector.isVisible)
        if !redraw && !interruptedResize && !reposition && drop == nil && panel.isVisible &&
            next == geometry.layout && geometry.scale == fittedScale(for: next) {
            // The native button geometry and identities are unchanged. Let
            // ongoing Core Animation transitions finish without retargeting.
            panel.setGrid(snapshot, layout: next, scale: geometry.scale, motion: geometry.motion)
            return
        }
        let start = drop ?? displayedGrid() ?? next
        let duration = start.duration(to: next, reduced: reposition || !panel.isVisible ||
                                     NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        if start.metric != next.metric {
            metricSwitchUntil = CACurrentMediaTime() + duration
        }
        if let selected = display.selected, !snapshot.sessions.contains(where: { $0.id == selected }) {
            closeInspector()
        } else if inspector.isVisible && display.selected == nil {
            if snapshot.sessions.isEmpty { closeInspector() }
            else {
                inspector.setList(snapshot)
                if let position {
                    // SwiftUI can follow a different row after a second
                    // departure even when our desired offset is unchanged.
                    inspector.alignList(to: position)
                } else if previousPosition != nil || (listPlacementPending && !aiming) ||
                            inspector.frame.size != HiddenSessionsView.size(count: snapshot.hiddenCount) {
                    positionInspector(allowHold: aiming)
                }
            }
        }
        if panel.contentView == nil || !panel.isVisible {
            geometry.layout = next
            let host = PanelHost(rootView: LivePanel(geometry: geometry, display: display, art: art,
                minimize: { [weak self] in self?.panel.onMinimize?() },
                showHidden: { [weak self] in self?.panel.onShowHidden?() },
                hidePet: { [weak self] id in self?.setHidden(id, true) },
                swap: { [weak self] a, b in self?.swapPets(a, b) },
                inspect: { [weak self] id in self?.inspect(id) }))
            host.sizingOptions = []
            panel.contentView = host
        }
        // Move the glass, row boundaries and hit targets together. A
        // smaller frame applied before the artwork moves can clip a pet.
        let contracts = start.needsFrameSteps(to: next, preferredScale: preferredScale, available: available)
        let reflowsOnSwap = drop != nil && ((start.count == 5 && start.size.width < next.size.width) ||
            (start.count == 4 && start.movesCells(to: next)))
        if duration > 0, contracts || reflowsOnSwap {
            // A window display link can pause while the window is occluded.
            // Run only during the transition, using elapsed time if a frame is late.
            let timer = Timer(timeInterval: 1.0 / 60, target: self, selector: #selector(stepFrameTransition(_:)),
                              userInfo: nil, repeats: true)
            let motion = PanelMotion(start: start, began: CACurrentMediaTime(), duration: 0.30)
            frameTransition = (timer, motion, next)
            geometry.motion = nil
            updateGrid(start)
            RunLoop.main.add(timer, forMode: .common)
        } else {
            apply(next, from: start, duration: duration, reposition: reposition)
        }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    private func stopFrameTransition() {
        frameTransition?.timer.invalidate()
        frameTransition = nil
    }

    @objc private func stepFrameTransition(_ timer: Timer) {
        guard let frameTransition, timer === frameTransition.timer else { return }
        let now = CACurrentMediaTime()
        let layout = frameTransition.motion.current(to: frameTransition.end, at: now)
        apply(layout, from: layout, duration: 0, reposition: false)
        if now >= frameTransition.motion.began + frameTransition.motion.duration {
            stopFrameTransition()
            render()
        }
    }

    private func displayedGrid() -> PanelLayout? {
        guard let end = geometry.layout, let motion = geometry.motion else { return geometry.layout }
        return motion.current(to: end, at: CACurrentMediaTime())
    }

    private func freezeGrid() {
        stopFrameTransition()
        guard geometry.motion != nil, let current = displayedGrid() else { return }
        geometry.motion = nil
        updateGrid(current)
    }

    private func updateGrid(_ layout: PanelLayout) {
        panel.setGrid(display.snapshot, layout: layout, scale: geometry.scale, motion: geometry.motion)
        if geometry.layout != layout { geometry.layout = layout }
    }

    private func fittedScale(for layout: PanelLayout) -> CGFloat {
        let available = (panel.screen ?? NSScreen.main)?.visibleFrame.size
        let scale = PanelResize.fit(preferredScale, base: layout.panelSize, available: available)
        guard let heldGridSize else { return scale }
        let size = PanelResize.size(layout.panelSize, scale: scale)
        guard size.width > heldGridSize.width || size.height > heldGridSize.height else { return scale }
        return min(scale, PanelResize.fit(preferredScale, base: layout.panelSize, available: heldGridSize))
    }

    private func wouldDisplaceList(_ layout: PanelLayout) -> Bool {
        guard !panel.frame.intersects(inspector.frame) else { return false }
        let size = PanelResize.size(layout.panelSize, scale: fittedScale(for: layout))
        guard size != panel.frame.size else { return false }
        // Predict through a copy so probing a fit can't move the saved corner.
        var probe = placement
        let frame = probe.frame(size: size, screens: NSScreen.screens.map(\.visibleFrame),
                                fallback: NSScreen.main?.visibleFrame ?? .zero)
        return HideTarget.displaced(inspector.frame, by: frame)
    }

    private func apply(_ layout: PanelLayout, from start: PanelLayout, duration: TimeInterval, reposition: Bool) {
        let scale = fittedScale(for: layout)
        let size = PanelResize.size(layout.panelSize, scale: scale)
        let resize = reposition || panel.frame.size != size || !panel.isVisible
        let frame = resize ? placement.frame(size: size, screens: NSScreen.screens.map(\.visibleFrame),
                                             fallback: NSScreen.main?.visibleFrame ?? .zero) : panel.frame
        if duration > 0 {
            let first = start.projected(from: panel.frame, scale: geometry.scale,
                                        into: frame, scale: scale, size: layout.size)
            geometry.motion = PanelMotion(start: first, began: CACurrentMediaTime(), duration: duration)
        } else {
            geometry.motion = nil
        }
        if geometry.scale != scale { geometry.scale = scale }
        updateGrid(layout)
        if resize {
            panel.setFrame(frame, display: true)
            if inspector.isVisible { positionInspector(allowHold: !reposition) }
        }
    }

    private func swapPets(_ a: ProcessID, _ b: ProcessID) {
        if mode.demo { demo?.swapPets(a, b) }
        else { live.swapPets(a, b) }
        render(drop: geometry.layout?.swapLanding(a, b))
    }

    private func handle(_ action: PetDrag.Action) {
        switch action {
        case .inspect(let id):
            render()
            inspect(id)
        case .swap(let a, let b): swapPets(a, b)
        case .setHidden(let id, let hidden): setHidden(id, hidden)
        case .cancel: render()
        }
    }

    // The initiating panel owns the pointer through mouse-up. Both windows
    // report screen coordinates so this also works on a secondary display.
    private func trackTransfer(_ drag: PetDrag, at point: CGPoint) {
        if !drag.fromList && restoreInspector == nil,
           let target = HideTarget.temporary(grid: panel.frame, screen: panel.screen?.visibleFrame ?? .zero,
                                             listSize: HiddenSessionsView.size(count: display.snapshot.hiddenCount),
                                             inspector: inspector.isVisible ? inspector.frame : nil,
                                             showingList: display.selected == nil, outside: drag.outsideGrid) {
            presentTarget(target)
        }
        if drag.fromList || drag.outsideGrid || drag.overDestination {
            if let session = display.snapshot.sessions.first(where: { $0.id == drag.sourceID }) {
                dragImage.show(session, art: art, at: point)
            }
        } else {
            dragImage.hide()
        }
    }

    // Borrow the inspector window for this gesture. Preserve a previously
    // opened list (including its scroll position) or detail view on cancel
    // and mouse-up. The window's actual frame is also the hit rectangle.
    private func presentTarget(_ target: HideTarget) {
        let original = inspector.isVisible ? inspector.contentView : nil
        let frame = inspector.frame
        let wasKey = inspector.isKeyWindow
        restoreInspector = { [inspector] in
            if original == nil { inspector.orderOut(nil) }
            inspector.contentView = original
            if original != nil {
                inspector.setFrame(frame, display: true)
                if wasKey { inspector.makeKeyAndOrderFront(nil) }
                else { inspector.orderFrontRegardless() }
            }
        }
        guard let rect = target.frame else {
            inspector.orderOut(nil)
            return
        }
        inspector.contentView = inspectorHost(target: target)
        inspector.setFrame(rect, display: true)
        inspector.orderFrontRegardless()
    }

    private func setHidden(_ id: ProcessID, _ hidden: Bool) {
        if mode.demo { demo?.setHidden(hidden, for: id) }
        else { live.setHidden(hidden, for: id) }
        render()
    }

    // A nil selection opens the hidden list in the same floating window.
    private func inspect(_ id: ProcessID?) {
        if let id {
            guard display.snapshot.sessions.contains(where: { $0.id == id }) else { return }
        } else if display.snapshot.sessions.isEmpty { return }
        let reuseList = browsingHidden && inspector.isVisible &&
            (id == nil || display.snapshot.hidden.contains { $0.id == id })
        browsingHidden = id == nil || reuseList
        display.selected = id
        if display.listPosition != nil { display.listPosition = nil }
        inspector.setList(id == nil ? display.snapshot : nil)
        if !reuseList { inspector.contentView = inspectorHost() }
        inspector.onKey = { [weak self] key in
            guard let self else { return false }
            switch InspectorCommand(keyCode: key) {
            case .close:
                self.panel.cancelPetDrag()
                if self.browsingHidden && self.display.selected != nil { self.inspect(nil) }
                else { self.closeInspector() }
            case .step(let delta):
                guard let current = self.display.selected else { return false }
                self.display.selected = self.display.snapshot.next(current, by: delta)
            case nil: return false
            }
            return true
        }
        if heldGridSize != nil, id != nil { render() }
        positionInspector(allowHold: false)
        inspector.makeKeyAndOrderFront(nil)
    }

    private func inspectorHost(target: HideTarget? = nil) -> NSView {
        let host = NSHostingView(rootView: LiveInspector(display: display, art: art, target: target,
            inspect: { [weak self] id in
                guard let self, self.inspector.isVisible else { return }
                self.inspect(id)
            },
            setHidden: { [weak self] id, hidden in
                guard let self, self.inspector.isVisible else { return }
                self.setHidden(id, hidden)
            },
            close: { [weak self] in self?.closeInspector() },
            keepsList: target == nil && browsingHidden, back: { [weak self] in self?.inspect(nil) }))
        host.sizingOptions = []
        return host
    }

    private func positionInspector(allowHold: Bool = true) {
        if display.listPosition != nil { return }
        let screen = panel.screen?.visibleFrame ?? .zero
        let size = display.selected == nil ? HiddenSessionsView.size(count: display.snapshot.hiddenCount)
                                          : InspectorView.size(demo: display.demo, fromList: browsingHidden)
        let pointer = NSEvent.mouseLocation
        let keep = allowHold && display.selected == nil && inspector.isVisible &&
            listApproach.protects(inspector.frame, pointer: pointer, now: CACurrentMediaTime())
        let placement = display.selected == nil
            ? HideTarget.openList(size, grid: panel.frame, screen: screen,
                                  previous: keep ? inspector.frame : nil, pointer: pointer)
            : HideTarget.adjacent(size, grid: panel.frame, screen: screen)
        // A shrinking grid can free a better side with no change in list
        // size. Reconsider that placement once the pointer leaves.
        listPlacementPending = keep && placement == inspector.frame
        if display.selected == nil {
            let viewport = placement?.size == size ? nil : placement?.size
            if display.listViewport != viewport { display.listViewport = viewport }
        }
        if let rect = placement {
            if inspector.frame == rect { return }
            inspector.setFrame(rect, display: true)
            return
        }
        // An explicitly opened inspector must remain usable on small screens.
        let x = max(screen.minX, min(screen.maxX - size.width, panel.frame.maxX + 10))
        let y = max(screen.minY, min(panel.frame.minY, screen.maxY - size.height))
        inspector.setFrame(NSRect(origin: CGPoint(x: x, y: y), size: size), display: true)
    }

    private func releaseListPosition() {
        guard display.listPosition != nil else { return }
        display.listPosition = nil
        positionInspector()
        inspector.contentView?.layoutSubtreeIfNeeded()
    }

    private func closeInspector() {
        guard inspector.isVisible || display.selected != nil else { return }
        inspector.setList(nil)
        browsingHidden = false
        listApproach = ListApproach()
        listPlacementPending = false
        display.listPosition = nil
        display.selected = nil
        inspector.orderOut(nil)
        inspector.contentView = nil
        if heldGridSize != nil { render() }
    }

    private func updateMenu() {
        item.menu = makeMenu()
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector?, key: String = "") {
            let entry = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            entry.target = self
        }
        if live.scanFailed {
            add("Process access unavailable. Retrying…", nil)
        } else if live.sessions.isEmpty {
            add("No supported local sessions.", nil)
            add("This view excludes remote jobs, CloudDesk,", nil)
            add("Docker workloads and ordinary chats.", nil)
        }
        if menu.numberOfItems > 0 { menu.addItem(.separator()) }
        add("Show", #selector(showPanel))
        add("Hide", #selector(hidePanel))
        if display.demo || !live.sessions.isEmpty {
            add("Hidden sessions", #selector(showSessions))
        }
        let limitItem = menu.addItem(withTitle: "Maximum Visible Pets", action: nil, keyEquivalent: "")
        let limits = NSMenu()
        for value in 1...Snapshot.sessionLimit {
            let option = limits.addItem(withTitle: String(value), action: #selector(changeLimit(_:)), keyEquivalent: "")
            option.target = self
            option.tag = value
            option.state = live.visibleLimit == value ? .on : .off
        }
        limitItem.submenu = limits
        add("Reset Panel Size", #selector(resetScale))
        let labels = menu.addItem(withTitle: "Show Labels", action: #selector(toggleLabels), keyEquivalent: "")
        labels.target = self
        labels.state = display.showsLabels ? .on : .off
        let placement = menu.addItem(withTitle: "Totals and Controls", action: nil, keyEquivalent: "")
        placement.toolTip = "Applies when two or more pets are visible."
        let positions = NSMenu()
        for position in ControlPosition.allCases {
            let option = positions.addItem(withTitle: position.title, action: #selector(changeControlPosition(_:)),
                                           keyEquivalent: "")
            option.target = self
            option.representedObject = position.rawValue
            option.state = position == controlPosition ? .on : .off
        }
        placement.submenu = positions
        let appearance = menu.addItem(withTitle: "Appearance", action: nil, keyEquivalent: "")
        let choices = NSMenu()
        for style in display.themes.choices {
            let option = choices.addItem(withTitle: style.title, action: #selector(changeAppearance(_:)), keyEquivalent: "")
            option.target = self
            option.representedObject = style.rawValue
            option.state = style == display.appearance ? .on : .off
        }
        appearance.submenu = choices
        let opacity = NSMenuItem()
        let control = NSHostingView(rootView: OpacityControl())
        control.frame.size = control.fittingSize
        opacity.view = control
        menu.addItem(opacity)
        if demo != nil {
            var action = visitedDemo ? "Return to Demo" : "Show Demo"
            #if PREVIEW
            if quietDemo != nil { action = "Replay Quiet Demo" }
            #endif
            add(display.demo ? "Return to Live" : action, #selector(toggleDemo))
        }
        menu.addItem(.separator())
        #if PREVIEW
        add("Preview · \(buildID)", nil)
        #else
        add("Live · \(buildID)", nil)
        #endif
        add("Quit Agent Corner", #selector(quit), key: "q")
        return menu
    }

    @objc private func showPanel() {
        mode.show()
        render(reposition: true)
        if panel.isVisible { panel.orderFrontRegardless() }
    }
    @objc private func hidePanel() {
        mode.hide()
        render()
    }
    @objc private func showSessions() {
        showPanel()
        inspect(nil)
    }
    private func saveScale(_ value: CGFloat) {
        preferredScale = PanelResize.bounded(value)
        UserDefaults.standard.set(Double(preferredScale), forKey: Display.scaleKey)
    }
    @objc private func resetScale() {
        saveScale(1)
        render(reposition: true)
    }
    @objc private func changeLimit(_ sender: NSMenuItem) {
        live.setVisibleLimit(sender.tag)
        demo?.setVisibleLimit(sender.tag)
        UserDefaults.standard.set(live.visibleLimit, forKey: Display.limitKey)
        updateMenu()
        render(releaseList: true)
    }
    @objc private func changeControlPosition(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let position = ControlPosition(rawValue: raw),
              position != controlPosition else { return }
        controlPosition = position
        UserDefaults.standard.set(raw, forKey: ControlPosition.key)
        updateMenu()
        render(reposition: true)
    }
    @objc private func toggleLabels() {
        display.showsLabels.toggle()
        UserDefaults.standard.set(!display.showsLabels, forKey: Display.hideLabelsKey)
        updateMenu()
        render(releaseList: true)
    }
    private func applyAppearance() {
        // Pin the native blur, inspector and hidden list to the same palette.
        // Returning to Glass clears both window overrides.
        let appearance = display.surface.nativeAppearance
        panel.appearance = appearance
        inspector.appearance = appearance
    }
    @objc private func changeAppearance(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let choice = PanelAppearance(rawValue: raw),
              display.themes.choices.contains(choice) else { return }
        UserDefaults.standard.set(raw, forKey: PanelAppearance.key)
        display.appearance = choice
        applyAppearance()
        updateMenu()
    }
    @objc private func toggleDemo() {
        closeInspector()
        mode.toggleDemo()
        if mode.demo {
            visitedDemo = true
            #if PREVIEW
            if quietDemo != nil, let previous = demo {
                demo = quietDemo?.replay(from: previous)
            }
            #endif
        }
        display.demo = mode.demo
        updateMenu()
        render()
    }
    @objc private func quit() {
        task?.cancel()
        NSApp.terminate(nil)
    }
}
