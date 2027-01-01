import Foundation

@main
struct Smoke {
    static func main() throws {
        guard let url = Bundle.main.resourceURL, Bundle.main.bundleIdentifier != nil else {
            throw CocoaError(.fileNoSuchFile)
        }
        _ = try Artwork(resources: url)
        guard PanelThemes(resources: url).choices == PanelAppearance.allCases else { throw CocoaError(.fileReadCorruptFile) }
        let mac = MacProcesses()
        guard let rows = mac.rows(), let this = mac.row(getpid()),
              rows.contains(this), mac.usage(getpid()) != nil else {
            throw CocoaError(.fileReadNoPermission)
        }
        print("PASS packaged artwork and libproc. Current-user processes readable: \(rows.count)")
        var sampler = Sampler(source: mac)
        let first = sampler.poll()
        Thread.sleep(forTimeInterval: 1)
        let next = sampler.poll()
        guard !first.scanFailed, !next.scanFailed else { throw CocoaError(.fileReadUnknown) }
        print("Detected \(next.sessions.count) local roots, \(next.leftBehind.count) left behind.")
        guard next.sessions.allSatisfy({ $0.agent != .codexShared }) else { throw CocoaError(.validationMultipleErrors) }
        print("Shared Codex footnote: \(next.sharedFootnote != nil)")
        for agent in [Agent.claude, .codex, .codexStandalone, .codexDesktop, .codexVSCode] {
            let sessions = next.sessions.filter { $0.agent == agent }
            print("\(agent.rawValue) roots: \(sessions.count), with RAM: \(sessions.filter { $0.readings.ramBytes != nil }.count), with CPU: \(sessions.filter { $0.readings.cpuPercent != nil }.count)")
            for session in sessions where agent.isGroupedServer {
                let workers = session.processes.filter { $0.pid != session.id.pid && $0.serverHelper != true }
                let memory = Readings.sum(workers.map { Readings(ramBytes: $0.ramBytes, cpuPercent: nil) })
                let workerRAM = workers.isEmpty ? "0 MiB" : Format.reading(memory, metric: .ram)
                print("\(agent.fallback) markers: \(session.desktopThreads ?? 0), processes: \(session.processes.count), \(Format.reading(session.readings, metric: .ram)), workers: \(workers.count) (\(workerRAM))")
            }
        }
    }
}
