import Foundation

struct Example: Decodable {
    struct Record: Decodable {
        let name: String
        let agent: Agent
        let species: Species
        let tint: Tint?
        let state: Activity
        let pid: Int32
        let ramBytes: UInt64
        let cpuPercent: Double
        let expectedWidthPt: [String: Double]?
        let processes: [ProcessLine]?

        var session: Session {
            Session(id: ProcessID(pid: pid, start: 0), agent: agent, name: name, suffix: "",
                    tint: tint, state: state, readings: Readings(ramBytes: ramBytes, cpuPercent: cpuPercent),
                    processes: processes ?? [])
        }
    }
    let physicalMemoryBytes: UInt64
    let activeLogicalCPUs: Int
    let sessions: [Record]
    let extraSession: Record

    static func load(from directory: URL) throws -> Self {
        try JSONDecoder().decode(Self.self, from: Data(contentsOf: directory.appendingPathComponent("Example.json")))
    }

    func snapshot(count: Int = 5) -> Snapshot {
        // Preserve the original six readings and extend the demo so hiding,
        // automatic promotion and restoring can be tried without extra CLIs.
        var pets = (sessions + [extraSession]).map(\.session)
        let extras: [(String, Agent, UInt64, Double)] = [
            ("studio", .claude, 88, 2.7), ("garden", .codex, 56, 0.2),
            ("parser", .claude, 152, 26), ("ocean", .codexStandalone, 116, 0.1),
            ("worker", .codex, 8192, 0.3), ("tools", .claude, 72, 3.5)
        ]
        for (index, item) in extras.enumerated() {
            let (name, agent, mib, cpu) = item
            let pid = Int32(7000 + index)
            let host = agent == .claude ? "claude" : "codex"
            let worker = ["node", "git", "swiftc", "node", "python", "rg"][index]
            let hostRAM = min(320, mib / 2) << 20
            let hostCPU = min(0.1, cpu)
            let rows = [ProcessLine(name: host, pid: pid, ramBytes: hostRAM, cpuPercent: hostCPU),
                        ProcessLine(name: worker, pid: pid + 100, ramBytes: (mib << 20) - hostRAM,
                                    cpuPercent: cpu - hostCPU)]
            pets.append(Session(id: ProcessID(pid: pid, start: 0), agent: agent, name: name,
                suffix: "", tint: nil, state: cpu >= 2 ? .active : .quiet,
                readings: Readings(ramBytes: mib << 20, cpuPercent: cpu), processes: rows))
        }
        return Snapshot(capacity: Capacity(physicalMemoryBytes: physicalMemoryBytes, activeLogicalCPUs: activeLogicalCPUs),
                        sessions: Array(pets.prefix(count)))
    }
}

extension Example {
    static func shortRow(cue: Activity) -> Snapshot {
        let capacity = Capacity(physicalMemoryBytes: 16 << 30, activeLogicalCPUs: 8)
        let names = ["web", "build", "tests", "docs"]
        let pets = [129, 3072, 64, 65].enumerated().map { i, mib in
            Session(id: ProcessID(pid: Int32(i + 1), start: 10), agent: i == 1 ? .codex : .claude,
                    name: names[i], suffix: "", tint: nil, state: i == 1 ? cue : .quiet,
                    readings: Readings(ramBytes: UInt64(mib) << 20, cpuPercent: i == 1 ? 180 : 0), processes: [])
        }
        return Snapshot(capacity: capacity, sessions: pets)
    }

    func stress() -> Snapshot {
        let sessions = snapshot(count: 11).sessions.map { item in
            Session(id: item.id, agent: .claude, name: item.name, suffix: "", tint: item.tint,
                    state: .active, readings: Readings(ramBytes: 30 << 30, cpuPercent: 800), processes: [])
        }
        return Snapshot(capacity: snapshot().capacity, sessions: sessions)
    }
}


/// Preview only. Begin 28 seconds into a known pause and use the live
/// tracker for entry and expiry. A slow demo poll may span several ticks.
struct QuietDemo {
    private var builder = ActivityTracker()
    private var tick = 0
    private let began = ContinuousClock.now

    init() {
        for t in -46...0 {
            let busy = (-30 ... -28).contains(t)
            builder.observe(cpu: busy ? 40 : 0, confirmed: busy ? 40 : 0, at: Double(t))
        }
    }

    // Only the explicit replay command may override a deliberate hide.
    // The normal sample path always keeps the user's current arrangement.
    mutating func replay(from previous: Snapshot) -> Snapshot {
        self = QuietDemo()
        let start = snapshot(after: 0)
        let builderID = start.sessions[0].id
        var order = previous
        order.setHidden(false, for: builderID)
        if let first = order.visible.first { order.swapPets(first.id, builderID) }
        return start.keepingOrder(of: order)
    }

    mutating func snapshot(after seconds: Int? = nil) -> Snapshot {
        let elapsed = seconds ?? Int(began.duration(to: .now).components.seconds)
        let before = builder.state
        while tick < min(122, elapsed) {
            tick += 1
            builder.observe(cpu: 0, confirmed: 0, at: Double(tick))
        }
        let pets: [(String, Agent, Tint, Activity, UInt64, Double)] = [
            ("builder", .codex, .apricot, builder.state, 312, 0),
            ("docs", .claude, .mint, .quiet, 123, 0),
            ("tests", .codex, .sky, .active, 165, 8)
        ]
        let sessions = pets.enumerated().map { index, pet in
            Session(id: ProcessID(pid: Int32(index + 1), start: 0), agent: pet.1, name: pet.0, suffix: "",
                    tint: pet.2, state: pet.3, readings: Readings(ramBytes: pet.4 << 20, cpuPercent: pet.5),
                    processes: pet.5 == 0 ? [] : [
                        ProcessLine(name: "pytest", pid: 34, ramBytes: 114 << 20, cpuPercent: 7.8),
                        ProcessLine(name: "codex", pid: 3, ramBytes: 51 << 20, cpuPercent: 0.2)
                    ], enteredRecentlyQuiet: pet.3 == .recentlyQuiet && before != .recentlyQuiet)
        }
        return Snapshot(capacity: Capacity(physicalMemoryBytes: 16 << 30, activeLogicalCPUs: 8), sessions: sessions)
    }
}
