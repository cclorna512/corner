import Foundation

// Time actual polling and the optional worker observations separately. Probe
// individual stages after the timed run so they don't inflate the polling cost.
@main
struct SamplerCost {
    static let source = MacProcesses()
    static func cpu() throws -> Double {
        guard let usage = source.usage(getpid()) else { throw CocoaError(.fileReadUnknown) }
        return Double(usage.user + usage.system) * MachClock.secondsPerTick
    }

    static func main() throws {
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--app",
           let seconds = Int(CommandLine.arguments[2]), seconds > 0 {
            try measureApp(seconds: seconds)
            return
        }
        guard CommandLine.arguments.count == 1 else { throw CocoaError(.validationMultipleErrors) }
        let paths = Executables()
        var sampler = Sampler()
        var sample = sampler.poll()
        let duration = 24
        var polls = 0, extra = 0, sessions = 0
        var pollCPU = 0.0, extraCPU = 0.0
        let start = ProcessInfo.processInfo.systemUptime
        let before = try cpu()
        for second in 0..<duration {
            let deadline = start + Double(second)
            if second % sample.pollSeconds == 0 {
                let t = try cpu()
                sample = sampler.poll()
                pollCPU += try cpu() - t
                guard !sample.scanFailed else { throw CocoaError(.fileReadUnknown) }
                sessions += sample.sessions.count
                polls += 1
                if sampler.needsWorkerSamples {
                    for offset in [0.25, 0.50, 0.75] {
                        wait(until: deadline + offset)
                        let t = try cpu()
                        sampler.observeWorkers()
                        extraCPU += try cpu() - t
                        extra += 1
                    }
                }
            }
            wait(until: deadline + 1)
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        let cost = try cpu() - before
        print(String(format: "%d polls, %.1f sessions on average, %.3f ms CPU/poll, %d extra observations (%.2f ms total)",
                     polls, Double(sessions)/Double(polls), 1000*pollCPU/Double(polls), extra, 1000*extraCPU))
        print(String(format: "Optimized sampler only, %.4f CPU seconds over %.2f s (%.3f%% of one core)",
                     cost, elapsed, 100*cost/elapsed))
        guard let rows = source.rows() else { throw CocoaError(.fileReadUnknown) }
        let server = source.codexServer()
        func discover() -> [RootTree] {
            Discovery.trees(rows, uid: getuid(), monitor: getpid(), paths: paths,
                            server: server, admit: { _, _ in true }, executable: source.executable)
        }
        let trees = discover()
        try measure("List same-user processes") { _ = source.rows() }
        try measure("Identify trees from fixed process list") { _ = discover() }
        try measure("Check open thread markers") {
            for tree in trees where tree.agent.requiresMarker { _ = source.desktopThreadCount(tree.root.id) }
        }
        try measure("Read registrations") {
            _ = source.codexServer()
            for tree in trees where tree.agent == .claude { _ = source.claudeSession(tree.root.id) }
        }
    }

    // Sample an existing app from outside the process. Do not start a second
    // monitor, change panel visibility, or include our own CPU in its usage.
    static func measureApp(seconds: Int) throws {
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Build").resolvingSymlinksInPath()
        let paths = ["Agent Corner", "Agent Corner Preview"].map {
            directory.appendingPathComponent("\($0).app/Contents/MacOS/AgentCorner").path
        }
        let matches = (source.rows() ?? []).filter { row in
            row.name == "AgentCorner" && !row.zombie && paths.contains(source.executable(row.id.pid) ?? "")
        }
        guard matches.count == 1, let app = matches.first else {
            print("Open exactly one app from this project's Build folder before measuring.")
            throw CocoaError(.fileNoSuchFile)
        }
        let pid = app.id.pid
        func usage() throws -> Usage {
            guard let value = source.usage(pid), source.row(pid)?.id == app.id else {
                print("The app exited or restarted during measurement.")
                throw CocoaError(.fileReadUnknown)
            }
            return value
        }
        var sampler = Sampler()
        let initial = sampler.poll()
        print("Measuring \(source.executable(pid) ?? "Agent Corner") over \(seconds) seconds.")
        let before = try usage()
        let start = ProcessInfo.processInfo.systemUptime
        wait(until: start + Double(seconds))
        let after = try usage()
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        let cost = Double(after.user - before.user + after.system - before.system) * MachClock.secondsPerTick
        let final = sampler.poll()
        print(String(format: "App %.4f CPU seconds over %.2f s (%.3f%% of one core), footprint %.1f to %.1f MiB",
                     cost, elapsed, 100*cost/elapsed, Double(before.footprint)/1048576, Double(after.footprint)/1048576))
        if !initial.scanFailed && !final.scanFailed {
            print("Detected sessions at start and end: \(initial.sessions.count) and \(final.sessions.count)")
        }
    }

    static func wait(until deadline: TimeInterval) {
        let remaining = deadline - ProcessInfo.processInfo.systemUptime
        if remaining > 0 { Thread.sleep(forTimeInterval: remaining) }
    }

    static func measure(_ label: String, _ run: () -> Void) throws {
        let t = try cpu()
        for _ in 0..<20 { run() }
        print(label, String(format: "%.3f ms CPU/run", (try cpu()-t)*1000/20))
    }
}
