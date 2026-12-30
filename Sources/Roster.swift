import Foundation

struct ActivityTracker {
    private var ordinary: Activity = .neutral
    private var belowSince: Double?
    private var consecutiveHigh = 0
    private var consecutiveLow = 0
    private var cue = RecentlyQuiet()

    var state: Activity {
        if cue.visible { return .recentlyQuiet }
        if cue.armed && ordinary == .quiet { return .neutral }
        return ordinary
    }
    var enteredRecentlyQuiet: Bool { cue.entered }

    mutating func observe(cpu: Double?, confirmed: Double, working: Bool = false, at seconds: Double,
                          partial: Bool = false, woke: Bool = false) {
        // A partial total can still confirm work, but cannot establish
        // quiet or earn a new cue. Ignore late credit even below 1%.
        let measured = cpu != nil && !woke
        consecutiveHigh = measured && confirmed >= 2 ? min(2, consecutiveHigh + 1) : 0
        let low = !working && confirmed < 1 && cpu == confirmed
        consecutiveLow = measured && !partial && low ? min(3, consecutiveLow + 1) : 0
        // Let brief bursts settle without waiting out the sleep timer.
        // This does not arm a cue or change its quiet interval.
        if consecutiveLow == 3 && ordinary == .active { ordinary = .neutral }
        let wasVisible = cue.visible
        cue.observe(at: seconds, confirmed: confirmed, quiet: low, reliable: measured && !partial,
                    resumed: working || consecutiveHigh == 2, woke: woke)
        guard let cpu, !woke else {
            ordinary = .neutral
            belowSince = nil
            return
        }
        if cue.armed && confirmed < 2 { ordinary = .neutral }
        if working && confirmed < 1 {
            // A remote turn can continue long after local work winds down.
            belowSince = nil
            ordinary = .neutral
        } else if confirmed >= 1 {
            belowSince = nil
            // Waking up doesn't require enough sustained CPU for a hop.
            if ordinary == .quiet { ordinary = .neutral }
        } else if partial {
            belowSince = nil
            if ordinary == .active { ordinary = .neutral }
        } else if cpu < 1 {
            belowSince = belowSince ?? seconds
            if let belowSince, seconds - belowSince >= 15 { ordinary = .quiet }
            if wasVisible && !cue.visible && low { ordinary = .quiet }
        } else {
            belowSince = nil
        }
        if consecutiveHigh == 2 { ordinary = .active }
    }
}

struct Observation {
    let id: ProcessID
    let agent: Agent
    let folder: String?
    var readings: Readings
    var confirmedCPU: Double
    var processes: [ProcessLine]
    var sessionName: String?
    var nameUnavailable = false
    var working = false
    var desktopThreads: Int?
}

struct Roster {
    private struct Entry {
        let id: ProcessID
        let fallback: String
        var name = ""
        var suffix = ""
        var tint: Tint?
        var activity = ActivityTracker()
    }
    private var entries: [Entry] = []

    mutating func update(_ observations: [Observation], at seconds: Double, woke: Bool = false) -> [Session] {
        let current = Dictionary(uniqueKeysWithValues: observations.map { ($0.id, $0) })
        entries.removeAll { current[$0.id] == nil }
        let retained = Set(entries.map(\.id))
        for observation in observations where !retained.contains(observation.id) {
            let folder = observation.folder?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let fallback = folder.isEmpty || folder == "/" ? observation.agent.fallback : folder
            entries.append(Entry(id: observation.id, fallback: fallback))
        }
        // Reserve unchanged labels first. A rename must not renumber another
        // pet, move a slot or reset its activity.
        var labels = Set<String>()
        var changed: [Int] = []
        for i in entries.indices {
            guard let observation = current[entries[i].id] else { continue }
            let name = observation.sessionName ?? entries[i].fallback
            let missing = observation.nameUnavailable || observation.readings.issues.contains(.scan)
            if entries[i].name == name || (missing && !entries[i].name.isEmpty) {
                labels.insert(entries[i].name + entries[i].suffix)
            } else {
                entries[i].name = name
                changed.append(i)
            }
        }
        for i in changed {
            let name = entries[i].name
            var suffix = ""
            var number = 1
            while !labels.insert(name + suffix).inserted {
                number += 1
                suffix = "·\(number)"
            }
            entries[i].suffix = suffix
        }
        var used = Set(entries.compactMap(\.tint))
        var result: [Session] = []
        for i in entries.indices {
            guard let value = current[entries[i].id] else { continue }
            if i < Snapshot.sessionLimit, entries[i].tint == nil {
                if let tint = Tint.available(for: value.agent, excluding: used) {
                    entries[i].tint = tint
                    used.insert(tint)
                }
            }
            entries[i].activity.observe(cpu: value.readings.cpuPercent, confirmed: value.confirmedCPU,
                                        working: value.working, at: seconds,
                                        partial: value.readings.partialCPU, woke: woke)
            let entry = entries[i]
            result.append(Session(id: entry.id, agent: value.agent, name: entry.name, suffix: entry.suffix,
                tint: entry.tint, state: entry.activity.state, readings: value.readings, processes: value.processes,
                desktopThreads: value.desktopThreads, enteredRecentlyQuiet: entry.activity.enteredRecentlyQuiet))
        }
        return result
    }
}
