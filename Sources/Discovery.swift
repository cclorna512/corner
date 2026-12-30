import Foundation

struct ProcessRow: Equatable {
    let id: ProcessID
    let parent: Int32
    let uid: UInt32
    let terminal: Bool
    let zombie: Bool
    let name: String
    var group: Int32 = 0
}

struct RootTree {
    let root: ProcessRow
    let agent: Agent
    var members: [ProcessRow]
    var detached: Set<ProcessID> = []
    var groupMatches: Set<ProcessID> = []
}

struct Executables {
    private let home: String
    private let installed: [String: Agent]
    // Compile each path pattern once per sampler. Every poll still checks
    // the current executable, its host and the process identity.
    private let daemonRelease = #/[0-9]+\.[0-9]+\.[0-9]+(-[a-zA-Z0-9.]+)*-(aarch64|x86_64)-apple-darwin/bin/codex/#
    private let codexExtension = #/openai\.chatgpt-[0-9]+\.[0-9]+\.[0-9]+(-darwin-(arm64|x64))?/bin/macos-(aarch64|x86_64)/codex/#
    private let desktopHost = #/[0-9]+(\.[0-9]+)*/Helpers/Codex \(Aperitif\)\.app/Contents/MacOS/Codex \(Aperitif\)/#
    private let claudeExtension = #/anthropic\.claude-code-[0-9]+\.[0-9]+\.[0-9]+(-darwin-(arm64|x64))?/resources/native-binary/claude/#
    private let claudeRelease = /[0-9]+\.[0-9]+\.[0-9]+([-+][a-zA-Z0-9.-]+)?/

    init(home: String = FileManager.default.homeDirectoryForCurrentUser.path) {
        self.home = home
        var paths = [String: Agent]()
        for dir in ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin",
                    "\(home)/.codex/packages/standalone/current/bin"] {
            for agent in [Agent.claude, .codex] {
                let url = URL(fileURLWithPath: dir + "/" + agent.fallback)
                if FileManager.default.isExecutableFile(atPath: url.path) {
                    paths[url.resolvingSymlinksInPath().path] = agent
                }
            }
        }
        installed = paths
    }

    // Only recognize terminal-less roots with a verified registration or host.
    func identify(_ row: ProcessRow, parent: ProcessRow?, server: ProcessID? = nil,
                  executable: (Int32) -> String?) -> Agent? {
        if row.id == server, row.name == "codex", !row.terminal, !row.zombie,
           let path = executable(row.id.pid) {
            let directory = home + "/.codex/packages/app-server-daemon/releases/"
            guard path.hasPrefix(directory), path.dropFirst(directory.count).wholeMatch(of: daemonRelease) != nil else { return nil }
            return .codexShared
        }
        guard !row.zombie else { return nil }
        if row.terminal { return executable(row.id.pid).flatMap { identify($0) } }
        guard let parent, parent.uid == row.uid, !parent.zombie,
              parent.id.pid == row.parent, parent.id.start <= row.id.start else { return nil }

        // ChatGPT's Codex server runs under the bundled helper. A second copy
        // of the same executable runs directly under ChatGPT without a thread.
        // The sampler separately requires a live thread marker for this PID.
        if row.name == "codex", parent.name == "Codex (Aperitif)", !parent.terminal,
           let path = executable(row.id.pid), let host = executable(parent.id.pid),
           isDesktopServer(path, host: host) {
            return .codexDesktop
        }

        // Orca starts a dedicated Codex tree over pipes. Its provider and the
        // rest of the editor stay outside this tree, even with several sessions.
        if parent.name == "orca-provider-exec" {
            let provider = "/Applications/Orca.app/Contents/MacOS/orca-provider-exec"
            guard let host = executable(parent.id.pid), host == provider || host == home + provider,
                  let path = executable(row.id.pid), identify(path) == .codex else { return nil }
            return .codexOrca
        }
        let plugin = "/Visual Studio Code.app/Contents/Frameworks/Code Helper (Plugin).app/Contents/MacOS/Code Helper (Plugin)"
        guard row.name == "claude" || row.name == "codex", let path = executable(row.id.pid),
              let host = executable(parent.id.pid), host.hasSuffix(plugin) else { return nil }
        if row.name == "claude", isClaudeExtension(path) { return .claude }
        // The extension launches its own persistent server over pipes.
        // Require a matching open thread marker in Sampler just as for ChatGPT.
        let directory = home + "/.vscode/extensions/"
        guard row.name == "codex", path.hasPrefix(directory),
              host == "/Applications" + plugin || host == home + "/Applications" + plugin,
              path.dropFirst(directory.count).wholeMatch(of: codexExtension) != nil else { return nil }
        return .codexVSCode
    }

    private func isDesktopServer(_ path: String, host: String) -> Bool {
        let suffix = "/Applications/ChatGPT.app/Contents/"
        for app in [suffix, home + suffix] {
            let cli = app + "Resources/codex-cli/"
            guard path == cli + "CodexCLI.app/Contents/MacOS/codex" || path == cli + "bin/codex" else { continue }
            let versions = app + "Frameworks/Codex Framework.framework/Versions/"
            guard host.hasPrefix(versions) else { return false }
            return host.dropFirst(versions.count).wholeMatch(of: desktopHost) != nil
        }
        return false
    }

    private func isClaudeExtension(_ path: String) -> Bool {
        let directory = home + "/.vscode/extensions/"
        guard path.hasPrefix(directory) else { return false }
        return path.dropFirst(directory.count).wholeMatch(of: claudeExtension) != nil
    }

    func identify(_ path: String) -> Agent? {
        guard path.first == "/", !path.contains("/../"), !path.contains(".app/") else { return nil }
        let leaf = (path as NSString).lastPathComponent
        guard !["node", "nodejs", "bun", "sh", "bash", "zsh"].contains(leaf) else { return nil }
        if isClaudeExtension(path) { return .claude }
        if let agent = installed[path] { return agent }
        let parent = (path as NSString).deletingLastPathComponent
        if parent == home + "/.local/share/claude/versions",
           leaf.wholeMatch(of: claudeRelease) != nil { return .claude }
        let rustBinary = ["codex-aarch64-apple-darwin", "codex-x86_64-apple-darwin"].contains(leaf)
        if [home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"].contains(parent) {
            if leaf == "claude" { return .claude }
            if leaf == "codex" || rustBinary { return .codex }
        }
        if path.hasPrefix(home + "/.codex/packages/standalone/releases/"),
           path.hasSuffix("/bin/codex") { return .codex }
        if path.contains("/node_modules/@openai/codex"), path.contains("/vendor/"),
           path.hasSuffix("-apple-darwin/codex/codex") || rustBinary { return .codex }
        if path.contains("/node_modules/@anthropic-ai/claude-code-darwin-"),
           leaf == "claude" { return .claude }
        for base in ["/opt/homebrew", "/usr/local"] {
            if path.hasPrefix(base + "/Caskroom/codex/"), rustBinary { return .codex }
            if path.hasPrefix(base + "/Caskroom/claude-code/"), leaf == "claude" { return .claude }
        }
        return nil
    }
}

enum Discovery {
    static func trees(_ rows: [ProcessRow], uid: UInt32, monitor: Int32,
                      paths: Executables, server: ProcessID? = nil, priorServers: Set<ProcessID> = [],
                      executable: (Int32) -> String?) -> [RootTree] {
        let allowed = rows.filter { $0.uid == uid && $0.id.pid != monitor }
        let byPID = Dictionary(uniqueKeysWithValues: allowed.map { ($0.id.pid, $0) })
        var children: [Int32: [ProcessRow]] = [:]
        var candidates: [Int32: Agent] = [:]
        for row in allowed {
            // A debugger can become the reported parent of an older process.
            // Such a link cannot describe a launch.
            if let parent = byPID[row.parent], parent.id.start <= row.id.start {
                children[row.parent, default: []].append(row)
            }
            // A replacement can start before the previous server finishes
            // its last job. Keep that physical branch separate until exit.
            // The sampler rechecks the executable before publishing usage.
            if priorServers.contains(row.id), row.name == "codex", !row.terminal, !row.zombie {
                candidates[row.id.pid] = .codexShared
            } else if let agent = paths.identify(row, parent: byPID[row.parent], server: server, executable: executable) {
                candidates[row.id.pid] = agent
            }
        }
        var result: [RootTree] = []
        for (pid, agent) in candidates {
            guard let root = byPID[pid] else { continue }
            var parent = root.parent
            var seen: Set<Int32> = [pid]
            var nested = false
            var childStart = root.id.start
            while let ancestor = byPID[parent], ancestor.id.start <= childStart {
                // A registered terminal server owns its workers even in the
                // brief interval when its launcher is still the parent.
                if !seen.insert(parent).inserted || (agent != .codexShared && candidates[parent] != nil) {
                    nested = true
                    break
                }
                childStart = ancestor.id.start
                parent = ancestor.parent
            }
            guard !nested, parent != monitor else { continue }
            // Breadth-first traversal keeps every parent ahead of its children.
            var tree = RootTree(root: root, agent: agent, members: [root])
            var index = 0
            while index < tree.members.count {
                let row = tree.members[index]
                tree.members.append(contentsOf: (children[row.id.pid] ?? []).filter { candidates[$0.id.pid] != .codexShared })
                index += 1
            }
            result.append(tree)
        }
        return result.sorted {
            ($0.root.id.start, $0.root.id.pid) < ($1.root.id.start, $1.root.id.pid)
        }
    }
}

protocol ProcessSource {
    func rows() -> [ProcessRow]?
    func directChildren(of pid: Int32) -> [ProcessRow]?
    func directChildren(of pid: Int32, reusing listed: [Int32: ProcessRow]) -> [ProcessRow]?
    func row(_ pid: Int32) -> ProcessRow?
    func executable(_ pid: Int32) -> String?
    func directory(_ pid: Int32) -> String?
    func claudeSession(_ id: ProcessID) -> ClaudeSession?
    func codexServer() -> ProcessID?
    func desktopThreadCount(_ id: ProcessID) -> Int?
    func usage(_ pid: Int32) -> Usage?
    func collected(_ pid: Int32, startTicks: UInt64) -> Bool
    func gone(_ pid: Int32) -> Bool
    func waited(_ pid: Int32) -> Bool
}

extension ProcessSource {
    func gone(_ pid: Int32) -> Bool { row(pid) == nil && usage(pid) == nil }
    func waited(_ pid: Int32) -> Bool { gone(pid) && usage(pid) == nil }

    // Replay sources can keep returning counters for a hidden child until wait.
    func collected(_ pid: Int32, startTicks: UInt64) -> Bool {
        usage(pid)?.startTicks != startTicks
    }

    // nil requests a complete list instead, including for large child sets.
    func directChildren(of pid: Int32) -> [ProcessRow]? { nil }
    func directChildren(of pid: Int32, reusing listed: [Int32: ProcessRow]) -> [ProcessRow]? {
        directChildren(of: pid)
    }

    func folder(_ pid: Int32) -> String? {
        directory(pid).map { ($0 as NSString).lastPathComponent }
    }
}

struct MacProcesses: ProcessSource {
    func gone(_ pid: Int32) -> Bool { ac_gone(pid) }
    func waited(_ pid: Int32) -> Bool { ac_waited(pid) }
    func collected(_ pid: Int32, startTicks: UInt64) -> Bool { ac_collected(pid, startTicks) }

    func directChildren(of pid: Int32) -> [ProcessRow]? {
        directChildren(of: pid, reusing: [:])
    }

    func directChildren(of pid: Int32, reusing listed: [Int32: ProcessRow]) -> [ProcessRow]? {
        var children = [Int32](repeating: 0, count: 64)
        let n = Int(ac_children(pid, &children, Int32(children.count)))
        guard n >= 0, n < children.count else { return nil }
        // The full scan verifies identities again after reading counters.
        // Only missing rows need another kernel lookup on this pass.
        return children.prefix(n).compactMap { $0 > 0 ? listed[$0] ?? row($0) : nil }
    }

    func claudeSession(_ id: ProcessID) -> ClaudeSession? { ClaudeSession.lookup(id) }
    func codexServer() -> ProcessID? { CodexServer.lookup() }

    private static let markerDirectory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".codex/thread-writer-locks").path

    func desktopThreadCount(_ id: ProcessID) -> Int? {
        let count = ac_open_thread_locks(id.pid, Self.markerDirectory)
        guard count >= 0, row(id.pid)?.id == id else { return nil }
        return Int(count)
    }

    func rows() -> [ProcessRow]? {
        var capacity = 1024
        while capacity <= 131072 {
            var pids = [Int32](repeating: 0, count: capacity)
            let count = Int(ac_list(getuid(), &pids, Int32(capacity)))
            guard count > 0 else { return nil }
            if count < capacity {
                var seen = Set<Int32>()
                return pids.prefix(count).compactMap { pid in
                    guard pid > 0, seen.insert(pid).inserted else { return nil }
                    return row(pid)
                }
            }
            capacity *= 2
        }
        return nil
    }

    func row(_ pid: Int32) -> ProcessRow? {
        var info = ACProcess()
        guard ac_process(pid, &info) else { return nil }
        let name = withUnsafeBytes(of: &info.name) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
        return ProcessRow(id: ProcessID(pid: pid, start: info.start), parent: info.parent,
                          uid: info.uid, terminal: info.terminal, zombie: info.zombie, name: name, group: info.group)
    }

    func executable(_ pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        guard ac_executable(pid, &buffer, 4096) else { return nil }
        return buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }

    func directory(_ pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        guard ac_directory(pid, &buffer, 4096) else { return nil }
        return buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }

    func usage(_ pid: Int32) -> Usage? {
        var info = ACUsage()
        guard ac_usage(pid, &info) else { return nil }
        return Usage(user: info.user, system: info.system, childUser: info.childUser,
                     childSystem: info.childSystem, footprint: info.footprint, startTicks: info.startTicks,
                     childElapsed: info.childElapsed, exitTicks: info.exitTicks, readTicks: info.readTicks)
    }
}
