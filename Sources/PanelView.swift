import SwiftUI

private struct FourPointStar: Shape {
    func path(in rect: CGRect) -> Path {
        let x = rect.midX, y = rect.midY, inset = rect.width * 0.09
        var path = Path()
        path.move(to: CGPoint(x: x, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: y), control: CGPoint(x: x + inset, y: y - inset))
        path.addQuadCurve(to: CGPoint(x: x, y: rect.maxY), control: CGPoint(x: x + inset, y: y + inset))
        path.addQuadCurve(to: CGPoint(x: rect.minX, y: y), control: CGPoint(x: x - inset, y: y + inset))
        path.addQuadCurve(to: CGPoint(x: x, y: rect.minY), control: CGPoint(x: x - inset, y: y - inset))
        path.closeSubpath()
        return path
    }
}

struct PetMark: View {
    @Environment(\.colorScheme) private var scheme
    let state: Activity

    private func star(_ size: CGFloat) -> some View {
        let dark = scheme == .dark
        let highlight = dark ? Color(red: 1, green: 0.92, blue: 0.58)
                             : Color(red: 217/255, green: 146/255, blue: 22/255)
        let gold = dark ? Color(red: 1, green: 0.70, blue: 0.11) : Color(red: 0.71, green: 0.36, blue: 0)
        let edge = Color(red: 0.55, green: 0.28, blue: 0).opacity(dark ? 0 : 0.58)
        return FourPointStar()
            .fill(LinearGradient(colors: [highlight, gold], startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay(FourPointStar().stroke(edge, lineWidth: 0.45))
            .frame(width: size, height: size * 1.14)
            .shadow(color: .orange.opacity(0.37), radius: 0.6)
    }

    var body: some View {
        switch state {
        case .recentlyQuiet:
            ZStack {
                star(13).offset(x: -2.7, y: 1.2)
                star(7.4).offset(x: 5.3, y: -4.5)
            }.frame(width: 22, height: 22)
        case .quiet:
            HStack(alignment: .bottom, spacing: 1) {
                Text("z").font(.system(size: 12, weight: .bold))
                Text("z").font(.system(size: 15, weight: .bold)).offset(y: -5)
            }
            .padding(.vertical, 5)
            .foregroundStyle(Cove(scheme).detail)
        case .active:
            Circle().fill(Cove(scheme).detail).frame(width: 7, height: 7)
        case .neutral:
            EmptyView()
        }
    }
}

struct PetCaption: View, Equatable {
    let name: String
    let suffix: String
    let reading: String
    let estimate: ServerEstimate?
    var docker = false
    let above: Bool
    var width: CGFloat
    @Environment(\.colorScheme) private var scheme

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.name == rhs.name && lhs.suffix == rhs.suffix && lhs.reading == rhs.reading &&
            lhs.estimate == rhs.estimate && lhs.docker == rhs.docker && lhs.above == rhs.above && lhs.width == rhs.width
    }

    // During a swap or growth the old slot can still be only 68 pt.
    // Tighten just the separator before the warning arrow, never the units.
    nonisolated func fittedReading(narrow: Bool) -> String {
        guard narrow, above, reading.suffix(2).first == " " else { return reading }
        return String(reading.dropLast(2)) + "\u{2009}" + reading.suffix(1)
    }

    var body: some View {
        let cove = Cove(scheme)
        // A large pet can briefly occupy a much smaller slot during a drag.
        // Reserve space for the icon before fitting the entire number.
        let room = width - 8 - (docker || estimate != nil ? 18 : 0)
        let font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: above ? .semibold : .regular)
        let narrow = (reading as NSString).size(withAttributes: [.font: font]).width * 0.72 > room
        ZStack(alignment: .topLeading) {
            SessionName(name: name, suffix: suffix)
                .foregroundStyle(cove.ink)
                .frame(width: width - 8)
                .position(x: width / 2, y: 10)
            PetReading(reading: fittedReading(narrow: narrow), estimate: estimate, docker: docker)
                .foregroundStyle(above ? cove.amber : cove.detail)
                .font(.system(size: 13, weight: above ? .semibold : .regular))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(narrow ? 0.65 : 0.72)
                .fontWidth(narrow ? .compressed : .standard).allowsTightening(narrow)
                .frame(width: width - 6)
                .position(x: width / 2, y: 26)
        }
        .frame(width: width, height: 36)
    }
}

private struct PetBody: View {
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme
    let session: PetSummary
    let sprite: Artwork.Sprite
    let caption: PetCaption?
    let layout: PanelLayout
    let cell: PanelLayout.Cell
    let still: Bool
    let motion: PanelMotion?
    let index: Int
    let resolution: CGFloat

    var body: some View {
        let cloud = session.agent.species == .cloud
        let width = cell.width
        let scale = width / sprite.base
        let height = width / sprite.aspect
        let mark = cell.mark(height: height, float: cloud ? 2 : 0)
        Group {
            if still {
                ZStack(alignment: .bottom) {
                    Ellipse()
                        .fill(Color.black.opacity(scheme == .dark ? 0.22 : 0.13))
                        .frame(width: width * 0.76, height: 3.5)
                        .blur(radius: 2)
                        .offset(y: 2)
                    PetImage(sprite: sprite, width: sprite.base)
                        .scaleEffect(scale, anchor: .bottom)
                        .offset(y: cloud ? -2 : 0)
                }
                .frame(width: cell.frame.width, height: cell.foot, alignment: .bottom)
                .overlay(alignment: .topLeading) {
                    if session.state.showsMark(reduced: reduced) {
                        PetMark(state: session.state).position(mark)
                    }
                    if let caption { caption.position(x: cell.frame.width / 2, y: cell.foot + 21) }
                }
            } else {
                MovingPet(sprite: sprite, cell: cell, cloud: cloud, state: session.state,
                          reduced: reduced, dark: scheme == .dark, caption: caption,
                          motion: motion, index: index, resolution: resolution,
                          enteredRecentlyQuiet: session.enteredRecentlyQuiet)
                    .frame(width: cell.frame.width, height: cell.foot)
                    .allowsHitTesting(false)
            }
        }
        // The pill has no labels below the pet, so center small bodies there.
        .offset(y: layout.isPill ? min(0, layout.size.height / 2 + 4 + height / 2 - cell.foot) : 0)
        .accessibilityHidden(true)
    }
}

struct PetReading: View {
    let reading: String
    let estimate: ServerEstimate?
    var docker = false

    var body: some View {
        HStack(spacing: 3) {
            if docker {
                Image(systemName: "cube").font(.system(size: 10, weight: .medium))
                    .accessibilityLabel(Session.dockerNote)
            } else if let estimate {
                Image(systemName: estimate.symbol)
                    .font(.system(size: 10, weight: .medium))
                    .accessibilityLabel(estimate.explanation)
            }
            Text(verbatim: reading)
        }
    }
}

// Measure at the smallest permitted scale. Only condense a number that
// would otherwise lose its unit or status mark. Keep all controls fixed.
private func textWidth(_ text: String, size: CGFloat, weight: NSFont.Weight,
                       condensed: Bool = false) -> CGFloat {
    let font = NSFont.systemFont(ofSize: size, weight: weight, width: condensed ? .condensed : .standard)
    return (text as NSString).size(withAttributes: [.font: font]).width
}

private struct UsageLine: View {
    @Environment(\.colorScheme) private var scheme
    let amount: String
    let mac: String
    let space: CGFloat
    var above = false
    var centered = false

    private var width: Font.Width {
        guard space < 150 else { return .standard }
        let total = textWidth(amount, size: 13, weight: .semibold, condensed: true)
            + textWidth(" / " + mac, size: 12, weight: .medium, condensed: true)
        return total * 0.65 > space - 2 ? .compressed : .condensed
    }

    var body: some View {
        let cove = Cove(scheme)
        let used = Text(verbatim: amount)
            .font(.system(size: space >= 182 ? 15 : 13, weight: .semibold))
            .foregroundColor(above ? cove.amber : cove.ink)
        let rest = Text(verbatim: " / " + mac)
            .font(.system(size: space >= 182 ? 13 : 12, weight: .medium))
            .foregroundColor(cove.detail)
        Text("\(used)\(rest)")
            .fontWidth(width).allowsTightening(true)
            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)
            .frame(maxWidth: .infinity, alignment: centered ? .center : .leading)
    }
}

private struct PetSlot: View, Equatable {
    @Environment(\.colorScheme) private var scheme
    let session: PetSummary
    let art: Artwork
    let layout: PanelLayout
    let cell: PanelLayout.Cell
    let dimmed: Bool
    let still: Bool
    let motion: PanelMotion?
    let index: Int
    let resolution: CGFloat
    let inspect: (ProcessID) -> Void

    private var readingWidth: Font.Width {
        // Match the tabular digits below. Reserve the label and its gap,
        // plus a single status symbol and its spacing when present.
        let font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        let width = (session.reading as NSString).size(withAttributes: [.font: font]).width
        let room = layout.totalSpace - (layout.showsLabels ? 48 + 5 : 0)
            - (session.docker || session.estimate != nil ? 16 + 3 : 0)
        return width * 0.75 > room ? .condensed : .standard
    }

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.session == b.session && a.cell == b.cell && a.index == b.index && a.resolution == b.resolution &&
            a.dimmed == b.dimmed && a.still == b.still && a.layout.metric == b.layout.metric &&
            a.layout.showsLabels == b.layout.showsLabels && a.layout.isPill == b.layout.isPill &&
            a.layout.size == b.layout.size && a.motion?.began == b.motion?.began
    }

    var body: some View {
        let cove = Cove(scheme)
        let single = layout.isPill
        let above = session.above
        let reading = session.reading
        let detail = session.detail
        let sprite = art.sprite(session.agent.species, session.tint ?? .sky, session.state)
        let caption = layout.showsLabels && !single ? PetCaption(
            name: session.name, suffix: session.suffix, reading: reading, estimate: session.estimate, docker: session.docker,
            above: above, width: cell.frame.width) : nil
        // The pill's readings belong to the panel and stay at full contrast.
        let pet = PetBody(session: session, sprite: sprite, caption: caption, layout: layout, cell: cell,
                          still: still, motion: motion, index: index, resolution: resolution)
            .opacity(dimmed ? 0.45 : 1)
        Button {
            inspect(session.id)
        } label: {
            if single {
                ZStack(alignment: .topLeading) {
                    pet.position(x: cell.frame.midX, y: cell.foot / 2)
                    VStack(alignment: .leading, spacing: 2) {
                        if session.separateTotal != nil {
                            HStack(spacing: 5) {
                                if layout.showsLabels {
                                    Text(verbatim: session.label)
                                        .font(.system(size: 14, weight: .semibold))
                                        .fontWidth(textWidth(session.label, size: 14, weight: .semibold) > 48
                                                   ? .condensed : .standard)
                                        .lineLimit(1).minimumScaleFactor(0.76).truncationMode(.middle)
                                        .frame(minWidth: 48, maxWidth: 100, alignment: .leading)
                                }
                                PetReading(reading: reading, estimate: session.estimate, docker: session.docker)
                                    .font(.system(size: 13, weight: .semibold)).monospacedDigit()
                                    .fontWidth(readingWidth)
                                    .foregroundStyle(above ? cove.amber : cove.ink)
                                    .lineLimit(1).minimumScaleFactor(0.75).layoutPriority(1)
                            }
                        } else if layout.showsLabels {
                            SessionName(name: session.name, suffix: session.suffix, size: 17, alignment: .leading)
                        }
                        HStack(spacing: 3) {
                            if session.separateTotal == nil && session.docker {
                                Image(systemName: "cube").font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(cove.detail).accessibilityLabel(Session.dockerNote)
                            } else if session.separateTotal == nil, let estimate = session.estimate {
                                Image(systemName: estimate.symbol).font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(cove.detail).accessibilityLabel(estimate.explanation)
                            }
                            UsageLine(amount: session.compactAmount, mac: session.mac ?? "—",
                                      space: layout.totalSpace - (session.separateTotal == nil &&
                                          (session.docker || session.estimate != nil) ? 16 : 0),
                                      above: session.exceedsMac || (session.separateTotal == nil && above))
                        }
                    }
                    .frame(width: layout.pillDetails.width, height: layout.pillDetails.height, alignment: .leading)
                    .offset(x: layout.pillDetails.minX, y: layout.pillDetails.minY)
                }
                .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
                .contentShape(Rectangle())
            } else {
                pet
                    .frame(width: cell.frame.width, height: cell.frame.height, alignment: .topLeading)
                    .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(session.label), \(session.agent.rawValue), \(session.state.rawValue), \(layout.metric.rawValue) \(reading)")
        .accessibilityHint("Inspect pet. " + detail)
        .help(["\(session.label) · \(reading)", detail,
               single ? "Drag outside the panel to hide, or right-click for options."
                   : "Drag onto another pet to swap or into Hidden sessions to hide."]
            .filter { !$0.isEmpty }.joined(separator: "\n"))
    }
}

private struct MinimizeButton: View {
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false
    let width: CGFloat
    let minimize: () -> Void

    var body: some View {
        let cove = Cove(scheme)
        Button(action: minimize) {
            Image(systemName: "minus")
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .foregroundStyle(cove.ink)
                .frame(width: 24, height: 24)
                .background(hovering ? cove.card : cove.well, in: Circle())
                .frame(width: width, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel("Minimize panel")
        .accessibilityHint("Open Agent Corner again to restore the panel.")
        .help("Hide panel · Reopen the app to restore\nRight-click for the Agent Corner menu")
    }
}

// Observe machine-wide CPU changes only in the row that displays them.
@MainActor final class CurrentTotals: ObservableObject {
    static let fixed = CurrentTotals()
    @Published var value: PanelTotals?
}

private struct TotalsRow: View {
    let layout: PanelLayout
    let scheme: ColorScheme
    let metric: Metric
    let fallback: PanelTotals
    @ObservedObject var current: CurrentTotals

    var body: some View {
        let data = current.value ?? fallback
        let iconSpace = layout.hasHidden || layout.barBelow ? 0 : min(28, max(0, layout.totalSpace - 200))
        return HStack(spacing: 0) {
            if iconSpace > 0 {
                Image(systemName: metric == .ram ? "memorychip" : "cpu")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Cove(scheme).detail)
                    .frame(width: 22)
                    .padding(.trailing, 6)
                    .opacity(max(0, (Double(iconSpace) - 10) / 18))
                    .frame(width: iconSpace, alignment: .trailing)
                    .accessibilityHidden(true)
            }
            UsageLine(amount: data.amount,
                      mac: data.mac, space: layout.totalSpace - iconSpace,
                      above: data.above, centered: layout.barBelow)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(data.help)
        .help(data.help)
    }
}

struct PanelView: View {
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var systemScheme
    private var scheme: ColorScheme { surface.fixedScheme ?? systemScheme }
    let snapshot: Snapshot
    let art: Artwork
    @Binding var metric: Metric
    var still = false
    var demo = false
    var showsLabels = true
    var geometry: PanelLayout?
    var readout: PanelReadout?
    var currentTotals: CurrentTotals?
    var panelScale: CGFloat = 1
    var motion: PanelMotion?
    var surface: PanelSurface = .glass
    var drag: PetDrag?
    var minimize: () -> Void = {}
    var showHidden: () -> Void = {}
    var hidePet: (ProcessID) -> Void = { _ in }
    var swap: (ProcessID, ProcessID) -> Void = { _, _ in }
    let inspect: (ProcessID) -> Void

    private func controls(_ layout: PanelLayout) -> some View {
        HStack(spacing: layout.controlGap) {
            MetricSwitch(selection: $metric, width: layout.switchWidth)
            MinimizeButton(width: layout.minimizeWidth, minimize: minimize)
        }
        .fixedSize()
    }

    @ViewBuilder private var demoLabel: some View {
        if demo {
            Text("Demo").font(.system(size: 11, weight: .semibold)).fixedSize()
        }
    }

    @ViewBuilder private func overflow(_ layout: PanelLayout) -> some View {
        if snapshot.hiddenCount > 0 {
            let above = snapshot.hiddenAbove(metric)
            let hidden = readout?.hiddenAmount ?? Format.reading(snapshot.hiddenTotal, metric: metric, above: above)
            let cove = Cove(scheme)
            let label = "+\(snapshot.hiddenCount) · " + hidden
            // Fit the complete amount, including both warning marks. Allow
            // for the two 5 pt insets and for rounding at the fitted scale.
            let room = layout.overflowWidth - 12
            let width: Font.Width = textWidth(label, size: 11, weight: .bold) * 0.72 <= room ? .standard :
                (textWidth(label, size: 11, weight: .bold, condensed: true) * 0.72 <= room ? .condensed : .compressed)
            Button(action: showHidden) {
                Text(verbatim: label)
                    .font(.system(size: 11, weight: .bold))
                    .fontWidth(width)
                    .allowsTightening(true)
                    .foregroundStyle(above ? cove.amber : cove.ink)
                    .lineLimit(1).minimumScaleFactor(0.72)
                    .padding(.horizontal, 5).frame(width: layout.overflowWidth, height: layout.chipUnderTotal ? 18 : 24)
                    .background(above ? Color.orange.opacity(0.18) : cove.well, in: Capsule())
                    .overlay {
                        if let drag, !drag.fromList && drag.overDestination && !drag.outsideGrid {
                            DropOutline(radius: 12)
                        }
                    }
                    .frame(height: layout.overflowRect?.height)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(snapshot.hiddenActionLabel), \(hidden)")
            .help(readout?.hiddenHelp ?? snapshot.hiddenHelp(metric))
        }
    }

    private func total(_ layout: PanelLayout) -> some View {
        TotalsRow(layout: layout, scheme: scheme, metric: metric,
                  fallback: readout?.totals ?? PanelTotals(snapshot, metric: metric),
                  current: metric == .cpu ? currentTotals ?? .fixed : .fixed)
    }

    @ViewBuilder private func header(_ layout: PanelLayout) -> some View {
        if layout.barBelow {
            VStack(spacing: 2) {
                HStack(spacing: PanelLayout.chipGap) {
                    overflow(layout)
                    controls(layout)
                }
                HStack {
                    total(layout)
                    demoLabel
                }
                .padding(.horizontal, layout.totalInset)
                .frame(height: 18)
            }
        } else if layout.stackedHeader {
            VStack(spacing: 2) {
                HStack {
                    total(layout)
                    demoLabel
                }.frame(height: 18)
                HStack(spacing: 4) {
                    overflow(layout)
                    Spacer(minLength: 0)
                    controls(layout)
                }
            }
        } else if layout.chipUnderTotal {
            HStack(spacing: demo ? 4 : 6) {
                VStack(alignment: .leading, spacing: 0) {
                    total(layout).padding(.leading, layout.totalInset).frame(height: 18).offset(y: 3)
                    overflow(layout)
                }
                demoLabel
                controls(layout)
            }
        } else {
            HStack(spacing: demo ? 4 : 6) {
                overflow(layout)
                demoLabel
                total(layout)
                controls(layout)
            }
        }
    }

    var body: some View {
        let layout = geometry ?? snapshot.layout(art: art, metric: metric, showsLabels: showsLabels, demo: demo)
        let size = PanelResize.size(layout.panelSize, scale: panelScale)
        Glass(offscreen: still, surface: surface, panelScale: panelScale) {
            VStack(spacing: 0) {
                if snapshot.leftBehind.count > 0 {
                    let left = snapshot.leftBehind
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.turn.up.right")
                        Text(verbatim: left.summary).lineLimit(1).minimumScaleFactor(0.8)
                        if snapshot.sessions.isEmpty {
                            Spacer(minLength: 0)
                            MinimizeButton(width: layout.minimizeWidth, minimize: minimize)
                        }
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, layout.horizontalInset)
                    .frame(width: layout.size.width, height: snapshot.gridTop)
                    .help(left.processes.map { "\($0.name) · PID \($0.pid) · " +
                        Format.amount(Double($0.ramBytes) / gibibyte, metric: .ram) }.joined(separator: "\n"))
                }
                if !snapshot.sessions.isEmpty { grid(layout) }
                if snapshot.sharedFootnoteHeight > 0 {
                    footer
                    .font(.system(size: 12, weight: .medium)).monospacedDigit()
                    .foregroundStyle(Cove(scheme).detail)
                    .lineLimit(1).minimumScaleFactor(0.75)
                    .padding(.horizontal, 18)
                    .frame(width: layout.size.width, height: snapshot.sharedFootnoteHeight, alignment: .top)
                }
            }
            .frame(width: layout.panelSize.width, height: layout.panelSize.height)
            .overlay(alignment: .bottomTrailing) {
                Path { path in
                    if layout.readingsAtBottomEdge {
                        // One stroke centered between the rounded edge and the last digit.
                        path.move(to: CGPoint(x: 2.75, y: 12.75))
                        path.addLine(to: CGPoint(x: 12.75, y: 2.75))
                    } else {
                        path.move(to: CGPoint(x: 1, y: 11))
                        path.addLine(to: CGPoint(x: 11, y: 1))
                        path.move(to: CGPoint(x: 6, y: 11))
                        path.addLine(to: CGPoint(x: 11, y: 6))
                    }
                }
                .stroke(Cove(scheme).detail.opacity(surface.isMeadow ? 0.9 : 0.48),
                        style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
                .frame(width: PanelCorner.side, height: PanelCorner.side)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            // Keep the native backdrop at window size. Only the logical
            // contents scale, using the same origin as AppKit hit testing.
            .scaleEffect(panelScale, anchor: .topLeading)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
        }
        .overlay {
            if let drag, drag.fromList && drag.overDestination { DropOutline(radius: 28 * panelScale) }
        }
        .environment(\.colorScheme, scheme)
    }

    @ViewBuilder private var footer: some View {
        if let server = snapshot.serverNote, let workers = snapshot.sharedFootnote {
            // Independent shrinking can ellipsize one value while the other
            // still has space. Fit a single string on narrow panels.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 7) {
                    footerItem(ServerLoad.serverTitle, icon: "server.rack", load: server)
                    Text("·")
                    footerItem(ServerLoad.workersTitle, icon: "square.stack.3d.up.fill", load: workers)
                }.fixedSize(horizontal: true, vertical: false)
                let overhead = ServerLoad.serverTitle + " " + Format.reading(server.readings, metric: metric)
                let amount = Format.reading(workers.readings, metric: metric)
                let compact = "Server " + Format.reading(server.readings, metric: metric)
                ViewThatFits(in: .horizontal) {
                    Text(verbatim: "\(overhead)  ·  Unmatched \(amount)").fontWidth(.condensed)
                    Text(verbatim: "\(compact) · Unmatched \(amount)")
                        .fontWidth(.condensed).allowsTightening(true)
                }
                    .accessibilityLabel("\(overhead), \(ServerLoad.workersTitle) \(amount)")
                    .help("\(overhead)\n\(server.help(metric))\n\n\(ServerLoad.workersTitle) \(amount)\n\(workers.help(metric))")
            }
        } else if let server = snapshot.serverNote {
            footerItem(ServerLoad.serverTitle, icon: "server.rack", load: server)
        } else if let workers = snapshot.sharedFootnote {
            footerItem("Unmatched Codex workers", icon: "square.stack.3d.up.fill", load: workers)
        }
    }

    private func footerItem(_ title: String, icon: String, load: ServerLoad) -> some View {
        let combined = snapshot.serverNote != nil && snapshot.sharedFootnote != nil
        let help = load.help(metric)
        let amount = Format.reading(load.readings, metric: metric)
        return HStack(spacing: 5) {
            if !combined { Image(systemName: icon) }
            Text(verbatim: title + (combined ? " " : " · ") + amount)
                .allowsTightening(true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint(help)
        .help(help)
    }

    private func grid(_ layout: PanelLayout) -> some View {
        return ZStack(alignment: .topLeading) {
            if !layout.isPill {
                header(layout)
                    .padding(.horizontal, layout.horizontalInset)
                    .frame(width: layout.size.width, height: layout.headerHeight)
                    .background {
                        if surface.isMeadow {
                            let shape = RoundedRectangle(cornerRadius: 17, style: .continuous)
                            shape.fill(.white.opacity(0.60))
                                .overlay(shape.strokeBorder(.white.opacity(0.78)))
                                .padding(.horizontal, 6).padding(.vertical, 3)
                                .allowsHitTesting(false)
                        }
                    }
                    .offset(y: layout.barY)
            }
            PetGrid(pets: readout?.pets ?? snapshot.visible.map { PetSummary($0, in: snapshot, metric: metric, single: layout.isPill) },
                    layout: layout, art: art, motion: motion, still: still, drag: drag,
                    resolution: max(2, ceil(displayScale * panelScale)),
                    hidePet: hidePet, swap: swap, inspect: inspect)
                .equatable()
            if layout.isPill {
                if let chip = layout.overflowRect {
                    HStack(spacing: 5) {
                        overflow(layout)
                        demoLabel
                    }
                    .offset(x: chip.minX, y: chip.minY - layout.top)
                }
                controls(layout).offset(x: layout.controlsStart, y: layout.controlsTop)
            }
        }
        .frame(width: layout.size.width, height: layout.size.height)
    }
}

// A new machine total or an inspector-only process change should not rebuild
// the pet buttons, context menus and artwork. Drag updates always pass through.
private struct PetGrid: View, Equatable {
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme
    let pets: [PetSummary]
    let layout: PanelLayout
    let art: Artwork
    let motion: PanelMotion?
    let still: Bool
    let drag: PetDrag?
    let resolution: CGFloat
    let hidePet: (ProcessID) -> Void
    let swap: (ProcessID, ProcessID) -> Void
    let inspect: (ProcessID) -> Void

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.drag == b.drag && a.layout == b.layout && a.pets == b.pets &&
            a.resolution == b.resolution && a.still == b.still
    }

    @ViewBuilder private func petActions(_ i: Int) -> some View {
        let id = pets[i].id
        Button { hidePet(id) } label: { Label("Hide Pet", systemImage: "eye.slash") }
        if pets.count > 1 { Divider() }
        if i > 0 { Button("Move Earlier") { swap(id, pets[i - 1].id) } }
        if i + 1 < pets.count { Button("Move Later") { swap(id, pets[i + 1].id) } }
    }

    var body: some View {
        let active = drag.flatMap { preview -> PetDrag? in
            guard preview.showsGridPreview,
                  let source = preview.sourceIndex, layout.cells.indices.contains(source),
                  layout.cells[source].id == preview.sourceID,
                  preview.targetIndex.map(layout.cells.indices.contains) ?? true else { return nil }
            return preview
        }
        let animation: Animation? = reduced || still ? nil : .easeOut(duration: 0.16)
        return ZStack(alignment: .topLeading) {
            if let target = active?.targetIndex {
                let cell = layout.cells[target]
                let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
                shape.fill(Cove(scheme).well)
                    .overlay(shape.strokeBorder(Cove(scheme).detail.opacity(0.7), lineWidth: 1.5))
                    .frame(width: cell.frame.width - 6, height: cell.frame.height + 2)
                    .position(layout.center(target))
                    .allowsHitTesting(false)
            }
            ForEach(Array(pets.enumerated()), id: \.element.id) { index, session in
                let lifted = active?.sourceIndex == index
                let slotIndex = active?.targetIndex == index ? active?.sourceIndex ?? index : index
                let previewIndex = lifted ? active?.targetIndex ?? index : slotIndex
                let cell = layout.previewCell(index, in: previewIndex)
                let point = layout.isPill ? CGPoint(x: layout.size.width / 2, y: layout.size.height / 2)
                    : layout.center(slotIndex)
                PetSlot(session: session, art: art, layout: layout, cell: cell,
                        dimmed: drag?.isDragging == true && drag?.sourceID == session.id && active == nil,
                        still: still, motion: active == nil ? motion : nil, index: index,
                        resolution: resolution, inspect: inspect)
                    .equatable()
                    .contextMenu { petActions(index) }
                    .accessibilityActions { petActions(index) }
                    .shadow(color: .black.opacity(lifted ? 0.25 : 0), radius: 5, y: 3)
                    .animation(animation, value: previewIndex)
                    .position(point)
                    .offset(x: lifted ? active?.previewX ?? 0 : 0)
                    .animation(animation, value: lifted ? active?.guidedTarget : nil)
                    .offset(y: lifted ? active?.previewY ?? 0 : 0)
                    .animation(animation, value: slotIndex)
                    .zIndex(lifted ? 1 : 0)
            }
        }
        .frame(width: layout.size.width, height: layout.size.height)
    }
}
