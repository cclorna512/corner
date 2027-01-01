import SwiftUI

struct InspectorView: View {
    static func size(demo: Bool, fromList: Bool = false) -> CGSize {
        CGSize(width: demo ? 274 : 310, height: (demo ? 298 : 382) + (fromList ? 28 : 0))
    }
    @Environment(\.colorScheme) private var scheme
    let session: Session
    let snapshot: Snapshot
    let metric: Metric
    let art: Artwork
    var still = false
    var back: (() -> Void)?
    var setHidden: (ProcessID, Bool) -> Void = { _, _ in }
    let close: () -> Void
    let step: (Int) -> Void

    private func control(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .bold))
                .frame(width: 24, height: 24).background(Cove(scheme).well, in: Circle())
        }
        .buttonStyle(.plain).accessibilityLabel(label).help(label)
    }

    private func formatted(_ value: Double?) -> String {
        guard let value else { return "—" }
        return Format.amount(value, metric: metric)
    }

    private func details(_ line: ProcessLine) -> String {
        let age = line.age(at: snapshot.sampledAt)
        var fields = [String]()
        if line.viaServer == true, let estimate = snapshot.estimate(for: session) {
            fields.append(estimate.rowLabel)
        }
        if line.viaGroup == true { fields.append("Group match") }
        else if line.detached == true { fields.append("Detached") }
        if let age { fields.append(age) }
        if let folder = line.folderDetail { fields.append(folder) }
        return fields.joined(separator: " · ")
    }

    @ViewBuilder private func processes(_ cove: Cove, spacing: CGFloat) -> some View {
        Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: spacing) {
            GridRow {
                Text("PROCESS").frame(maxWidth: .infinity, alignment: .leading)
                Text("PID")
                Text(metric.rawValue)
            }.font(.system(size: 10, weight: .bold)).foregroundStyle(cove.detail)
            ForEach(session.top(metric), id: \.pid) { line in
                GridRow(alignment: .top) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: line.name).fontWeight(.medium)
                        let info = details(line)
                        if !info.isEmpty {
                            Text(verbatim: info).font(.system(size: 10.5)).foregroundStyle(cove.detail)
                                .truncationMode(.middle).help(info)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Text(verbatim: String(line.pid))
                    Text(verbatim: formatted(line.value(metric)))
                }
            }
            if let other = session.other(metric) {
                GridRow {
                    Text(metric == .ram ? "Other" : "Other / exited")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("—")
                    Text(verbatim: formatted(other))
                }
                .help("Known usage outside the three displayed processes, including reaped CPU time.")
            }
        }
        .lineLimit(1).monospacedDigit()
    }

    var body: some View {
        let cove = Cove(scheme)
        let sprite = art.sprite(session.agent.species, session.tint ?? .sky, session.state)
        let notes = Format.explanationLines(session.readings)
        let explanation = notes.joined(separator: " ")
        let scope = snapshot.scope(of: session)
        let compact = scope != nil && session.processes.count >= 2
        let spacing: CGFloat = compact ? 3 : 8
        let size = Self.size(demo: session.id.start == 0, fromList: back != nil)
        Glass(offscreen: still, inspector: true) {
            // A warning can appear for a single poll. Reserve the same gaps
            // either way so the title and navigation controls stay put.
            VStack(alignment: .leading, spacing: spacing) {
                if let back {
                    Button(action: back) {
                        Label("Back to Hidden sessions", systemImage: "chevron.left")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .buttonStyle(.plain).help("Back to Hidden sessions (Escape)")
                    .padding(.bottom, 8 - spacing)
                }
                HStack(spacing: 10) {
                    PetImage(sprite: sprite, width: 42)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: session.label).font(.system(size: 16, weight: .bold))
                            .lineLimit(2).minimumScaleFactor(0.8).truncationMode(.middle)
                            .fixedSize(horizontal: false, vertical: true).help(session.label)
                        Text(verbatim: "\(session.agent.rawValue)  ·  PID \(session.id.pid)")
                            .foregroundStyle(cove.detail).font(.system(size: 11))
                            .lineLimit(1).minimumScaleFactor(0.9)
                    }
                    Spacer()
                    control("xmark", "Close inspector", close)
                }
                Divider()
                HStack {
                    Text(session.state.rawValue.capitalized).bold()
                    Spacer()
                    let age = max(0, Int(-snapshot.sampledAt.timeIntervalSinceNow))
                    Text(session.id.start == 0 ? "Demo sample" : (age == 0 ? "Sampled just now" : "Sampled \(age) s ago")).foregroundStyle(cove.detail)
                }
                HStack {
                    Text(Format.reading(session.readings, metric: .ram)).font(.system(size: 20, weight: .bold))
                    Spacer()
                    Text(Format.reading(session.readings, metric: .cpu) + " CPU").font(.system(size: 14, weight: .semibold))
                }.lineLimit(1).minimumScaleFactor(0.7)
                if session.processes.isEmpty {
                    Text(session.id.start == 0 ? "No process details in this demo sample." : "No process details available for this sample.")
                        .font(.system(size: 12)).foregroundStyle(cove.detail)
                        .frame(maxWidth: .infinity, alignment: .center).padding(.vertical, 12)
                } else {
                    processes(cove, spacing: compact ? 4 : 6)
                }
                if let scope {
                    Text(snapshot.shortScope(of: session) ?? scope)
                        .font(.system(size: 11)).foregroundStyle(cove.detail)
                        .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(scope).help(scope)
                }
                if !explanation.isEmpty {
                    // Let a short process list leave its spare lines to the
                    // explanation. A full list keeps a compact, explicit cue.
                    let summary = Format.inspectorWarning(session.readings)
                    ViewThatFits(in: .vertical) {
                        Text(verbatim: notes.joined(separator: "\n"))
                            .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                        Text(verbatim: explanation)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(verbatim: summary == explanation ? summary : summary + " Hover for details.")
                            .lineLimit(2).minimumScaleFactor(0.85)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.system(size: 11)).foregroundStyle(cove.detail)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(explanation).help(explanation)
                } else {
                    Spacer(minLength: 0)
                }
                Divider()
                HStack {
                    let shown = snapshot.visible.contains { $0.id == session.id }
                    Button { setHidden(session.id, shown) } label: {
                        Label(shown ? "Hide" : "Show", systemImage: shown ? "eye.slash" : "eye")
                            .font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 9).frame(height: 24)
                            .background(cove.well, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help(shown ? "Move this pet to the hidden list" : "Show this pet on the panel")
                    Spacer(minLength: 2)
                    let index = snapshot.sessions.firstIndex(where: { $0.id == session.id }) ?? 0
                    if snapshot.sessions.count > 1 {
                        if shown {
                            Text("\(index + 1) of \(snapshot.sessions.count) pets").foregroundStyle(cove.detail)
                        } else {
                            let manual = snapshot.manuallyHidden.contains(session.id)
                            Text(manual ? "Hidden by you" : "Off panel")
                                .foregroundStyle(cove.detail).lineLimit(1).minimumScaleFactor(0.85)
                                .help(manual ? "Hidden by you" : "Waiting for space")
                        }
                        Spacer()
                        control("chevron.left", "Previous pet") { step(-1) }
                        control("chevron.right", "Next pet") { step(1) }
                    } else {
                        Text(shown ? "1 pet" : "Hidden by you").foregroundStyle(cove.detail)
                        Spacer()
                    }
                }
                .frame(height: 24)
            }
            .font(.system(size: 12))
            .padding(18)
            .frame(width: size.width, height: size.height)
        }
    }
}
