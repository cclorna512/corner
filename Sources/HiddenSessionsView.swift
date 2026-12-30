import SwiftUI

// Record actual row bounds, including the scroll view's clip and offset.
// AppKit still routes scrolling, context menus and accessibility to SwiftUI.
final class SessionRowTarget: NSView {
    var id: ProcessID
    private let eye: Bool

    init(id: ProcessID, eye: Bool) {
        self.id = id
        self.eye = eye
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private var targets: NSHashTable<SessionRowTarget>? {
        guard let panel = window as? CornerPanel else { return nil }
        return eye ? panel.eyeTargets : panel.rowTargets
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        targets?.remove(self)
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        targets?.add(self)
    }

    func contains(windowPoint: CGPoint) -> Bool {
        // SwiftUI's host can leave subview clipping disabled. In that case
        // visibleRect spans the entire viewport, even for an individual row.
        !isHiddenOrHasHiddenAncestor && bounds.intersection(visibleRect).contains(convert(windowPoint, from: nil))
    }
}

private struct RowMarker: NSViewRepresentable {
    let id: ProcessID
    var eye = false
    func makeNSView(context: Context) -> SessionRowTarget { SessionRowTarget(id: id, eye: eye) }
    func updateNSView(_ view: SessionRowTarget, context: Context) { view.id = id }
}

// Retain only the row being aimed at. Keep its offset within the viewport
// (including a fractionally scrolled row), never a copy of an old reading.
// Removing rows above it spends scroll distance first. Any padding left
// over is local to this page, even after hundreds of simultaneous exits.
struct HiddenListPosition: Hashable {
    let id: ProcessID
    let index: Int
    let vacant: Bool
    let viewport: CGSize
    let leading, trailing: Int
    let scroll: CGFloat

    func slot(for liveIndex: Int) -> Int {
        leading + liveIndex + (vacant && liveIndex >= index ? 1 : 0)
    }

    // Padding can keep a scroller alive even when all sessions are in view.
    func hasOffscreenSessions(count: Int) -> Bool {
        guard count > 0 else { return false }
        let height = HiddenSessionsView.rowHeight
        let bottom = scroll + CGFloat(HiddenSessionsView.rows(in: viewport.height)) * height
        return CGFloat(slot(for: 0)) * height < scroll - 0.5 ||
            CGFloat(slot(for: count - 1) + 1) * height > bottom + 0.5
    }

    init(id: ProcessID, index original: Int, rowTop: CGFloat, viewport: CGSize, hidden: [ProcessID]) {
        self.id = id
        self.viewport = viewport
        let current = hidden.firstIndex(of: id)
        let height = HiddenSessionsView.rowHeight
        let page = HiddenSessionsView.rows(in: viewport.height)
        // With the entire visible page gone, place the vacancy among the
        // last survivors rather than creating a page of empty slots below it.
        let row = max(0, Int(floor(rowTop / height)))
        let lastPage = max(0, hidden.count + 1 - page)
        index = current ?? min(original, hidden.count, lastPage + row)
        vacant = current == nil
        leading = max(0, Int(ceil(rowTop / height)) - index)
        scroll = max(0, CGFloat(index + leading) * height - rowTop)
        let end = Int(ceil(scroll / height)) + page
        trailing = max(0, end - leading - hidden.count - (vacant ? 1 : 0))
    }
}

struct HiddenSessionsView: View {
    @Environment(\.colorScheme) private var scheme
    let snapshot: Snapshot
    let metric: Metric
    let art: Artwork
    var still = false
    var drag: PetDrag?
    var viewport: CGSize?
    var position: HiddenListPosition?
    let inspect: (ProcessID) -> Void
    let setHidden: (ProcessID, Bool) -> Void
    let close: () -> Void

    nonisolated static let rowHeight: CGFloat = 54
    nonisolated private static let pageSize = 6
    nonisolated private static let chrome: CGFloat = 68
    nonisolated private static let listWidth: CGFloat = 300

    nonisolated static func size(count: Int) -> CGSize {
        CGSize(width: listWidth, height: chrome + rowHeight * CGFloat(max(1, min(pageSize, count))))
    }

    nonisolated static func rows(in height: CGFloat) -> Int {
        max(1, min(pageSize, Int(floor((height - chrome) / rowHeight))))
    }

    // A permanent bar takes width from the scrolling document. Give the
    // fixed rows the same space so a reading cannot turn into an eye under
    // a stationary pointer when the first offscreen session arrives.
    static func reservedScrollerWidth(scrolls: Bool, still: Bool, style: NSScroller.Style) -> CGFloat {
        guard !scrolls, !still, style == .legacy else { return 0 }
        return NSScroller.scrollerWidth(for: .regular, scrollerStyle: style)
    }

    private func row(_ session: Session) -> some View {
        let manual = snapshot.manuallyHidden.contains(session.id)
        let cove = Cove(scheme)
        let amount = Format.reading(session.readings, metric: metric)
        let above = session.readings.aboveWarning(metric, capacity: snapshot.capacity)
        let warning = Format.panelExplanation(session.readings, metric: metric, above: above)
        let sprite = art.sprite(session.agent.species, session.tint ?? .sky, session.state)
        return HStack(spacing: 6) {
            Button { inspect(session.id) } label: {
                HStack(spacing: 8) {
                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(cove.detail.opacity(0.55))
                        .accessibilityHidden(true)
                    PetImage(sprite: sprite, width: 36)
                        .overlay(alignment: .topTrailing) {
                            if session.state == .recentlyQuiet {
                                PetMark(state: .recentlyQuiet).scaleEffect(0.78).offset(x: 7, y: -11)
                                    .accessibilityHidden(true)
                            }
                        }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: session.label).font(.system(size: 13, weight: .semibold))
                            .truncationMode(.middle)
                        ViewThatFits(in: .horizontal) {
                            Text(manual ? "Hidden by you" : "Waiting for space")
                            Text(manual ? "Hidden" : "Waiting")
                        }
                        .font(.system(size: 10.5)).foregroundStyle(cove.detail)
                    }
                    Spacer(minLength: 0)
                    PetReading(reading: amount, estimate: snapshot.estimate(for: session), docker: session.hasDockerClient)
                        .font(.system(size: 12, weight: .medium))
                        .monospacedDigit().minimumScaleFactor(0.8)
                        .layoutPriority(1)
                        .foregroundStyle(above ? cove.amber : cove.detail)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .background { if !still { RowMarker(id: session.id) } }
            .accessibilityLabel([session.label, manual ? "Hidden by you" : "Waiting for space", amount, warning,
                                 session.state == .recentlyQuiet ? RecentlyQuiet.explanation : nil,
                                 snapshot.scope(of: session)]
                .compactMap { $0 }.filter { !$0.isEmpty }
                .map { $0.hasSuffix(".") ? $0 : $0 + "." }.joined(separator: " "))
            .opacity(drag?.fromList == true && drag?.sourceID == session.id ? 0.45 : 1)
            .contextMenu {
                Button("Show on Panel") { setHidden(session.id, false) }
            }
            .accessibilityAction(named: "Show on panel") { setHidden(session.id, false) }
            .help(["Drag onto the panel to show \(session.label), or click to inspect.",
                   warning,
                   session.state == .recentlyQuiet ? RecentlyQuiet.explanation : nil,
                   "\(session.agent.rawValue) · PID \(session.id.pid)", snapshot.scope(of: session)]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n"))
            Button { setHidden(session.id, !manual) } label: {
                Image(systemName: manual ? "eye" : "eye.slash").frame(width: 24, height: 26)
                    .contentShape(Rectangle())
            }
            .background { if !still { RowMarker(id: session.id, eye: true) } }
            .accessibilityLabel(manual ? "Show \(session.label) on panel" : "Keep \(session.label) hidden")
            .help(manual ? "Show on panel" : "Keep hidden even when space opens")
        }
        .lineLimit(1).buttonStyle(.plain)
        .frame(height: Self.rowHeight)
    }

    private struct Entry: Identifiable {
        let session: Session?
        var id: ProcessID? { session?.id }
    }

    private var entries: (items: [Entry], leading: Int, trailing: Int) {
        var rows = snapshot.hidden.map { Entry(session: $0) }
        // Use one quiet note in the reserved space, even after bulk exits.
        guard let position else { return (rows, 0, 0) }
        var leading = position.leading, trailing = position.trailing
        if position.vacant {
            rows.insert(Entry(session: nil), at: min(position.index, rows.count))
        } else if leading > 0 {
            rows.insert(Entry(session: nil), at: 0)
            leading -= 1
        } else if trailing > 0 {
            rows.append(Entry(session: nil))
            trailing -= 1
        }
        return (rows, leading, trailing)
    }

    @ViewBuilder private func entry(_ item: Entry, more: Bool) -> some View {
        if let session = item.session {
            row(session)
        } else {
            // No marker, SwiftUI buttons, accessibility actions or stale PID.
            let promoted = snapshot.visible.contains { $0.id == position?.id }
            let notice = promoted ? "Now on panel" : "No longer listed"
            VStack(spacing: 2) {
                Text(position?.vacant == true ? notice : "Keeping your place")
                    .font(.system(size: 12, weight: .medium))
                Text(more ? "Scroll to see more sessions" : "Move the pointer off the list to close the gap")
                    .font(.system(size: 11))
            }
            .foregroundStyle(Cove(scheme).detail)
            .frame(maxWidth: .infinity).frame(height: Self.rowHeight)
            .allowsHitTesting(false).accessibilityHidden(true)
        }
    }

    var body: some View {
        let cove = Cove(scheme)
        let size = position?.viewport ?? viewport ?? Self.size(count: snapshot.hiddenCount)
        let slots = Self.rows(in: size.height)
        let (items, leading, trailing) = entries
        let gutter: CGFloat = 8
        let scrolls = leading + items.count + trailing > slots
        let more = position?.hasOffscreenSessions(count: snapshot.hiddenCount) ?? scrolls
        let reserved = Self.reservedScrollerWidth(scrolls: scrolls, still: still, style: NSScroller.preferredScrollerStyle)
        let padding = EdgeInsets(top: CGFloat(leading) * Self.rowHeight, leading: 0,
                                 bottom: CGFloat(trailing) * Self.rowHeight, trailing: gutter + reserved)
        let inset = 16 - (Self.listWidth - size.width) / 2
        Glass(offscreen: still, inspector: true) {
            VStack(spacing: 0) {
                HStack {
                    Text("Hidden sessions").font(.system(size: 15, weight: .semibold))
                    Text(verbatim: "\(snapshot.hiddenCount)").foregroundStyle(cove.detail)
                    Spacer()
                    if more {
                        Label("Scroll", systemImage: "arrow.up.arrow.down")
                            .font(.system(size: 11, weight: .medium)).foregroundStyle(cove.detail)
                    }
                    Button(action: close) {
                        Image(systemName: "xmark").font(.system(size: 11, weight: .bold))
                            .frame(width: 24, height: 24).background(cove.well, in: Circle())
                    }
                    .buttonStyle(.plain).accessibilityLabel("Close hidden sessions")
                }
                .frame(height: 48).padding(.trailing, gutter)
                Divider().padding(.trailing, gutter)
                if items.isEmpty {
                    Label("Drag a pet here to hide it", systemImage: "eye.slash")
                        .font(.system(size: 13, weight: .medium)).foregroundStyle(cove.detail)
                        .frame(height: Self.rowHeight * CGFloat(slots)).padding(.trailing, gutter)
                } else if scrolls && !still {
                    // ImageRenderer cannot draw the AppKit-backed scroll view.
                    ScrollView {
                        // Keep the native scroller but discard lazy estimates
                        // from the old lineup when its anchor changes.
                        LazyVStack(spacing: 0) {
                            ForEach(items) { item in entry(item, more: more) }
                        }.id(position).padding(padding)
                    }.frame(height: Self.rowHeight * CGFloat(slots))
                } else {
                    // Keep the eye and row hit areas still when scrolling starts.
                    VStack(spacing: 0) {
                        ForEach(items.prefix(slots)) { item in entry(item, more: more) }
                    }.padding(padding)
                        .frame(height: Self.rowHeight * CGFloat(slots), alignment: .top)
                }
            }
            // Give overlay scrollbars space inside the existing margin.
            .padding(.leading, inset)
            .padding(.trailing, inset - gutter)
            .frame(width: size.width, height: size.height)
        }
        .overlay {
            if let drag, !drag.fromList && drag.overDestination && drag.outsideGrid {
                DropOutline(radius: 23)
            }
        }
    }
}
