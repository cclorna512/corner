import Foundation

struct SizeTarget {
    private(set) var width: Double
    private(set) var reservedWidth: Double
    private(set) var measuredWidth: Double?
    private(set) var metric: Metric
    private(set) var duration: Double = 0

    init(base: Double, metric: Metric, value: Double?, capacity: Capacity) {
        width = capacity.width(value, metric: metric, base: base)
        measuredWidth = value == nil ? nil : width
        reservedWidth = Self.reservation(width, base: base, metric: metric, value: value, capacity: capacity)
        self.metric = metric
    }

    private static func reservation(_ width: Double, base: Double, metric: Metric,
                                    value: Double?, capacity: Capacity) -> Double {
        guard metric == .ram else { return width }
        let factor = RAMScale.reservationFactor(value ?? 0, ceiling: capacity.warningThreshold(.ram))
        return max(width, base * factor)
    }

    mutating func update(base: Double, metric next: Metric, value: Double?, capacity: Capacity, reduced: Bool) {
        let switched = metric != next
        metric = next
        guard let value else {
            measuredWidth = nil
            return
        }
        let newWidth = capacity.width(value, metric: next, base: base)
        measuredWidth = newWidth
        // Artwork can settle within this slot. Keep measuring drift from
        // the last accepted layout width so the normal threshold still works.
        let threshold: Double = next == .cpu ? 3 : 1
        guard switched || abs(newWidth - width) >= threshold else { return }
        duration = reduced ? 0 : Self.duration(switched: switched, grows: newWidth > width)
        width = newWidth
        // A missing or sub-point reading must hold both the pet and its slot.
        reservedWidth = Self.reservation(width, base: base, metric: next, value: value, capacity: capacity)
    }

    static let switchDuration = 0.26

    static func duration(switched: Bool, grows: Bool) -> Double {
        switched ? switchDuration : (grows ? 0.42 : 0.72)
    }
}

extension PanelLayout {
    static func frame(size: CGSize, previous: CGRect?, screen: CGRect) -> CGRect {
        let right = previous?.maxX ?? screen.maxX - 18
        let bottom = previous?.minY ?? screen.minY + 18
        let origin = CGPoint(x: max(screen.minX, min(right, screen.maxX) - size.width),
                             y: max(screen.minY, min(bottom, screen.maxY - size.height)))
        return CGRect(origin: origin, size: size)
    }
}

struct PanelPlacement {
    // A temporary fit against a screen edge is not a new user placement.
    private var lastFrame: CGRect?
    private var fittedFrame: CGRect?

    mutating func remember(_ visibleFrame: CGRect?) {
        guard let visibleFrame, !visibleFrame.isEmpty, visibleFrame != fittedFrame else { return }
        lastFrame = visibleFrame
        fittedFrame = nil
    }

    mutating func frame(size: CGSize, screens: [CGRect], fallback: CGRect) -> CGRect {
        var screen = fallback
        var best: CGFloat = 0
        if let lastFrame {
            for candidate in screens {
                let overlap = candidate.intersection(lastFrame)
                let area = overlap.isNull ? 0 : overlap.width * overlap.height
                if area > best {
                    screen = candidate
                    best = area
                }
            }
        }
        let fitted = PanelLayout.frame(size: size, previous: lastFrame, screen: screen)
        if lastFrame == nil { lastFrame = fitted }
        fittedFrame = fitted
        return fitted
    }
}

enum Format {
    static func decimal(_ number: Double) -> String { String(format: "%.1f", number) }

    static func compact(_ number: Double) -> String {
        number.formatted(.number.locale(Locale(identifier: "en_US")).precision(.fractionLength(0...1)))
    }

    static func amount(_ value: Double, metric: Metric, capacity: Capacity? = nil) -> String {
        let denominator = capacity.map { " / " + compact($0.maximum(metric)) } ?? ""
        if metric == .cpu {
            let number = value > 0 && value < 0.1 ? "<0.1" : compact(value)
            return number + "%" + denominator + (capacity == nil ? "" : "%")
        }
        if value < 1 {
            let mib = value * 1024
            let number = mib > 0 && mib < 1 ? "<1" : String(Int(mib.rounded()))
            return number + " MiB" + denominator + (capacity == nil ? "" : " GiB")
        }
        return decimal(value) + denominator + " GiB"
    }

    static func reading(_ data: Readings, metric: Metric, capacity: Capacity? = nil, above: Bool = false) -> String {
        guard let value = data.value(metric) else { return "—" }
        let mark = data.partial(metric) ? "*" : ""
        let prefix = metric == .cpu && data.approximate ? "≈" : ""
        return prefix + amount(value, metric: metric, capacity: capacity) + mark + (above ? " ↑" : "")
    }

    // The inspector shows both metrics. A RAM label does not need to
    // rebuild its tooltip whenever delayed CPU credit changes.
    static func sizeWarning(_ metric: Metric) -> String {
        metric == .ram ? "↑ A session uses more than 25% of installed RAM." :
                         "↑ A session’s observed CPU exceeds half the Mac’s capacity."
    }

    static func panelExplanation(_ data: Readings, metric: Metric, above: Bool = false) -> String {
        let warning = above ? sizeWarning(metric) : ""
        guard metric == .ram else { return explanation(data, warning: warning, includeRAM: false) }
        let ram = Readings(ramBytes: data.ramBytes, cpuPercent: nil, partialRAM: data.partialRAM,
                           issues: data.issues.subtracting([.timing, .recovered, .startup, .waiting, .shortfall, .directOnly, .baseline, .reset]))
        return explanation(ram, warning: warning)
    }

    static let partialNote = "* Incomplete reading."

    static func timingBreakdown(_ data: Readings) -> String? {
        guard data.approximate, let observed = data.observedCPU else { return nil }
        return "\(amount(observed, metric: .cpu)) CPU observed · \(amount(data.uncertainCPU, metric: .cpu)) timing uncertain."
    }

    private static func excludedCPU(_ seconds: Double, uncertain: Double = 0) -> String {
        // These are measured amounts, separately excluded from the rate.
        // Preserve millisecond differences for short gaps such as 0.25 s.
        let value: String
        if seconds < 0.001 {
            value = "<0.001"
        } else if seconds < 1 {
            value = seconds.formatted(.number.locale(Locale(identifier: "en_US")).precision(.fractionLength(0...3)))
        } else {
            value = compact(seconds)
        }
        if uncertain > 0 {
            return "Excluded \(value) CPU s. ≈\(amount(uncertain, metric: .cpu)) timing uncertain."
        }
        return "Excluded \(value) CPU s with unknown timing."
    }

    // A crowded inspector has room for two lines. Keep the diagnostic
    // separate so a shorter summary can never replace it in help or VoiceOver.
    static func inspectorWarning(_ data: Readings) -> String {
        if data.issues.contains(.unmatched) {
            if data.hasMissingMeasurements {
                return "* Unmatched worker in shared usage. Other readings are incomplete."
            }
            return "* Worker match unclear. See shared usage."
        }
        if data.unplacedCPUSeconds > 0 {
            return partialNote + " " + excludedCPU(data.unplacedCPUSeconds, uncertain: data.uncertainCPU)
        }
        if data.approximate && data.issues.contains(.recovered) {
            return "\(partialNote) ≈\(amount(data.uncertainCPU, metric: .cpu)) CPU timing uncertain after a gap."
        }
        if data.approximate && (data.partialRAM || data.partialCPU) {
            return "\(partialNote) ≈\(amount(data.uncertainCPU, metric: .cpu)) CPU timing uncertain."
        }
        if data.issues.contains(.missingWorker) { return partialNote + " " + Issue.missingWorker.rawValue }
        if data.issues.contains(.directOnly) { return partialNote + " " + Issue.directOnly.rawValue }
        if data.issues.contains(.shortfall) { return partialNote + " " + Issue.shortfall.rawValue }
        if data.issues.contains(.waiting) { return partialNote + " " + Issue.waiting.rawValue }
        if let breakdown = timingBreakdown(data) { return breakdown }
        if data.partialCPU || data.partialRAM, data.issues.count > 1 {
            return partialNote
        }
        return explanation(data)
    }

    static func explanation(_ data: Readings, warning: String = "", includeRAM: Bool = true) -> String {
        explanationLines(data, warning: warning, includeRAM: includeRAM).joined(separator: " ")
    }

    static func explanationLines(_ data: Readings, warning: String = "", includeRAM: Bool = true) -> [String] {
        // The specific gap note replaces the generic timing note. Excluded
        // seconds are listed separately and never presented as a recovered rate.
        var notes = data.issues.subtracting([.timing, .waiting])
        if !data.approximate && data.unplacedCPUSeconds > 0 { notes.remove(.recovered) }
        var lines = notes.map(\.rawValue).sorted()
        if data.issues.contains(.waiting) { lines.insert(Issue.waiting.rawValue, at: 0) }
        if data.unplacedCPUSeconds > 0 { lines.insert(excludedCPU(data.unplacedCPUSeconds), at: 0) }
        if let breakdown = timingBreakdown(data) {
            lines.insert(contentsOf: [breakdown, "Only observed CPU counts toward warnings."], at: 0)
        }
        if (includeRAM && data.partialRAM && data.ramBytes != nil) || (data.partialCPU && data.cpuPercent != nil) {
            lines.insert(partialNote, at: 0)
        }
        if data.issues.contains(.timing) && !data.issues.contains(.recovered) { lines.append(Issue.timing.rawValue) }
        if !warning.isEmpty { lines.append(warning) }
        return lines
    }
}


extension Snapshot {
    var hiddenActionLabel: String {
        hiddenCount == 1 ? "Show 1 hidden session" : "Show \(hiddenCount) hidden sessions"
    }

    func hiddenHelp(_ metric: Metric) -> String {
        let entries = hidden
        func recentlyQuiet(_ session: Session) -> Bool {
            session.state == .recentlyQuiet && !manuallyHidden.contains(session.id)
        }
        // Put waiting cues within the five-line preview, even at a low limit.
        let ordered = entries.filter(recentlyQuiet) + entries.filter { !recentlyQuiet($0) }
        var lines = ordered.prefix(5).map {
            let detail = "\($0.label) · \($0.agent.rawValue) · " + Format.reading($0.readings, metric: metric)
            return recentlyQuiet($0) ? detail + " · " + RecentlyQuiet.explanation : detail
        }
        if entries.count > lines.count { lines.append("And \(entries.count - lines.count) more") }
        let detail = Format.panelExplanation(hiddenTotal, metric: metric, above: hiddenAbove(metric))
        if !detail.isEmpty { lines.append(detail) }
        return lines.joined(separator: "\n")
    }

    func machineAmount(_ metric: Metric) -> String {
        machine.value(metric).map { Format.amount($0, metric: metric) } ?? "—"
    }

    func capacityAmount(_ metric: Metric) -> String {
        Format.compact(capacity.maximum(metric)) + (metric == .ram ? " GiB" : "%")
    }

    func macAndCapacity(_ metric: Metric) -> String {
        machineAmount(metric) + " / " + capacityAmount(metric)
    }

    // Keep a missing session out of the comparison instead of presenting
    // the surviving pets' subtotal as the whole panel's CPU.
    var missingCPU: [String] {
        var names = sessions.compactMap { $0.readings.cpuPercent == nil ? $0.label : nil }
        if let sharedCodex, sharedCodex.readings.cpuPercent == nil { names.append(ServerLoad.serverTitle) }
        return names
    }

    private func exceedsMac(_ value: Double?) -> Bool {
        guard let cpu = value, let mac = machine.cpuPercent else { return false }
        // Use the same formatting as the displayed amounts, including ties.
        // "<0.1%" is below our display precision even against an idle Mac.
        return cpu >= 0.1 && cpu > mac && Format.amount(cpu, metric: .cpu) != Format.amount(mac, metric: .cpu)
    }

    var exceedsMacCPU: Bool { exceedsMac(total.observedCPU) }

    func agentAmount(_ metric: Metric) -> String {
        let amount = Format.reading(total, metric: metric)
        guard metric == .cpu, total.cpuPercent != nil else { return amount }
        if !missingCPU.isEmpty { return "—*" }
        return exceedsMacCPU && !total.approximate ? "≈" + amount : amount
    }

    func totalHelp(_ metric: Metric, includeDocker: Bool = true) -> String {
        let amount = Format.reading(total, metric: metric)
        var parts = ["Agents including hidden sessions  \(amount)",
                     "Mac in use  \(machineAmount(metric))",
                     "Capacity  \(capacityAmount(metric))",
                     metric == .ram ? "Mac usage is estimated from physical memory counters." :
                                      "100% represents one logical CPU.",
                     Format.panelExplanation(total, metric: metric)]
        if metric == .cpu {
            let missing = missingCPU
            if !missing.isEmpty {
                parts[0] = "Known agent subtotal  " + amount
                parts.append("CPU unavailable for " + missing.joined(separator: ", ") + ".")
            }
            if exceedsMacCPU {
                parts.append("Agent CPU exceeds the Mac estimate. The counters cover different time windows. Exited workers can be credited late.")
            } else if exceedsMac(total.cpuPercent) {
                parts.append("The total exceeds the Mac estimate only when it includes CPU with uncertain timing.")
            }
        }
        if includeDocker, sessions.contains(where: \.hasDockerClient) || sharedFootnote?.hasDockerClient == true {
            parts.append(Session.dockerNote)
        }
        if let serverNote {
            parts.append("Includes \(Format.reading(serverNote.readings, metric: metric)) for the Codex shared server and helpers.")
        }
        if let sharedFootnote {
            parts.append("Includes \(Format.reading(sharedFootnote.readings, metric: metric)) for unmatched Codex workers.")
        }
        return parts.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    // A new unmatched worker should never move the grid or its drag targets.
    var sharedFootnoteHeight: CGFloat { serverNote == nil && sharedFootnote == nil ? 0 : 26 }
    var gridTop: CGFloat { leftBehindHeight }
    var leftBehindHeight: CGFloat { leftBehind.count == 0 ? 0 : (sessions.isEmpty ? 48 : 34) }
}

enum InspectorCommand: Equatable {
    case close, step(Int)

    init?(keyCode: UInt16) {
        switch keyCode {
        case 53: self = .close
        case 123: self = .step(-1)
        case 124: self = .step(1)
        default: return nil
        }
    }
}

struct PanelMode {
    private(set) var demo = false
    private(set) var hidden = false
    private var firstPoll = true
    private var waitingForLive = false

    mutating func received(_ live: Snapshot, hasDemo: Bool) {
        if firstPoll {
            firstPoll = false
            waitingForLive = hasDemo && live.isEmpty
            demo = waitingForLive
        }
        if waitingForLive && !live.isEmpty {
            waitingForLive = false
            demo = false
        }
    }

    mutating func show() { hidden = false }
    mutating func hide() { hidden = true }

    mutating func toggleDemo() {
        firstPoll = false
        waitingForLive = false
        demo.toggle()
        show()
    }

    func visible(live: Snapshot, example: Snapshot?) -> Snapshot? {
        let snapshot = demo ? example ?? live : live
        return hidden || snapshot.isEmpty ? nil : snapshot
    }
}


extension Activity {
    func showsMark(reduced: Bool) -> Bool {
        self == .quiet || self == .recentlyQuiet || (self == .active && reduced)
    }
}

/// Display precision is enough for the grid. Keep the full current snapshot
/// for the inspector and for any change to the selected metric.
struct PetSummary: Equatable, Identifiable {
    let id: ProcessID
    let agent: Agent
    let name: String
    let suffix: String
    let tint: Tint?
    let state: Activity
    let enteredRecentlyQuiet: Bool
    let reading: String
    let above: Bool
    let detail: String
    let estimate: ServerEstimate?
    let docker: Bool
    let mac: String?
    let separateTotal: String?
    let singleAmount: String?
    let exceedsMac: Bool
    var label: String { name + suffix }
    var compactAmount: String { separateTotal ?? singleAmount ?? reading }

    init(_ session: Session, in snapshot: Snapshot, metric: Metric, single: Bool) {
        id = session.id
        agent = session.agent
        name = session.name
        suffix = session.suffix
        tint = session.tint
        state = session.state
        enteredRecentlyQuiet = session.enteredRecentlyQuiet
        estimate = snapshot.estimate(for: session)
        docker = session.hasDockerClient
        above = session.readings.aboveWarning(metric, capacity: snapshot.capacity)
        reading = Format.reading(session.readings, metric: metric, above: above)
        let hasOtherCosts = snapshot.hiddenCount > 0 || snapshot.serverNote != nil || snapshot.sharedFootnote != nil
        separateTotal = single && hasOtherCosts ? snapshot.agentAmount(metric) : nil
        exceedsMac = single && metric == .cpu && snapshot.exceedsMacCPU
        if single && !hasOtherCosts && metric == .cpu && !snapshot.missingCPU.isEmpty {
            singleAmount = snapshot.agentAmount(metric)
        } else if single && !hasOtherCosts && snapshot.total.partial(metric) && !session.readings.partial(metric) {
            // The only usage line doubles as the total. A missing peer can
            // make that total incomplete while this pet is fully measured.
            singleAmount = snapshot.agentAmount(metric) + (above ? " ↑" : "")
        } else {
            singleAmount = exceedsMac && !hasOtherCosts && !reading.hasPrefix("≈") ? "≈" + reading : nil
        }
        let info = single ? snapshot.totalHelp(metric, includeDocker: !docker)
                          : Format.panelExplanation(session.readings, metric: metric, above: above)
        let ownCPU = single && hasOtherCosts && metric == .cpu
            ? Format.timingBreakdown(session.readings).map { "This session · " + $0 } : nil
        // A shared worker makes the pet partial even if the total includes
        // it. Explain the pet's asterisk separately from the combined total.
        let local = single && session.readings.issues.contains(.unmatched) && !snapshot.total.issues.contains(.unmatched)
            ? Format.partialNote + " " + Issue.unmatched.rawValue : nil
        let activity = state == .recentlyQuiet ? RecentlyQuiet.explanation : nil
        let singleWarning = single && above ? Format.sizeWarning(metric) : nil
        detail = [activity, snapshot.scope(of: session), local, ownCPU, info, singleWarning].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        mac = single ? snapshot.macAndCapacity(metric) : nil
    }
}

// Publish both readings, the comparison and its explanation together.
struct PanelTotals: Equatable {
    let amount: String
    let mac: String
    let above: Bool
    let help: String

    init(_ snapshot: Snapshot, metric: Metric) {
        amount = snapshot.agentAmount(metric)
        mac = snapshot.macAndCapacity(metric)
        above = metric == .cpu && snapshot.exceedsMacCPU
        help = snapshot.totalHelp(metric)
    }
}

/// Only values consumed by the panel, at the precision users see. The full
/// snapshot is still replaced every poll for the inspector and metric switch.
struct PanelReadout: Equatable {
    let pets: [PetSummary]
    private(set) var totals: PanelTotals
    // Compare every other field, including future additions.
    func matchesOutsideTotals(_ prior: Self?) -> Bool {
        guard var prior else { return false }
        prior.totals = totals
        return self == prior
    }

    let hiddenCount: Int
    let hiddenAmount: String?
    let hiddenHelp: String?
    let leftCount: Int
    let leftProcesses: [ProcessLine]
    let server: [String]
    let shared: [String]

    init(_ snapshot: Snapshot, layout: PanelLayout) {
        let metric = layout.metric
        pets = snapshot.visible.map { PetSummary($0, in: snapshot, metric: metric, single: layout.isPill) }
        totals = PanelTotals(snapshot, metric: metric)
        hiddenCount = snapshot.hiddenCount
        hiddenAmount = hiddenCount == 0 ? nil :
            Format.reading(snapshot.hiddenTotal, metric: metric, above: snapshot.hiddenAbove(metric))
        hiddenHelp = hiddenCount == 0 ? nil : snapshot.hiddenHelp(metric)
        leftCount = snapshot.leftBehind.count
        leftProcesses = snapshot.leftBehind.processes
        func footer(_ item: ServerLoad?) -> [String] {
            guard let item else { return [] }
            return [Format.reading(item.readings, metric: metric), item.help(metric)]
        }
        server = footer(snapshot.serverNote)
        shared = footer(snapshot.sharedFootnote)
    }
}
