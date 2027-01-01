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

struct ClaudeEvidence {
    let source: ProcessID
    let session: ClaudeSession?
    var executable: String?
}

struct RootTree {
    let root: ProcessRow
    let agent: Agent
    var members: [ProcessRow]
    var suffixOnly = false
    var detached: Set<ProcessID> = []
    var groupMatches: Set<ProcessID> = []
    var registration: ClaudeEvidence?
    var independentOf: ProcessID?

    // Attribution and the second identity check can remove or change a
    // child after discovery. Only the same attached child can lend a name.
    var claude: ClaudeEvidence? {
        guard let registration else { return nil }
        let id = registration.source
        if id == root.id { return registration }
        guard !detached.contains(id), members.contains(where: {
            $0.id == id && $0.parent == root.id.pid && $0.name == "claude" && !$0.zombie
        }) else { return nil }
        return registration
    }
}

struct Executables {
    private let home: String
    private let installed: [String: Agent]
    // Compile each path pattern once per sampler. Every poll still checks
    // the current executable, its host and the process identity.
    private let codexRelease = #/[0-9]+\.[0-9]+\.[0-9]+(-[a-zA-Z0-9.]+)*-(aarch64|x86_64)-apple-darwin/bin/codex/#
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

    struct Match: Equatable {
        let agent: Agent
        var suffixOnly = false
    }

    func identify(_ row: ProcessRow, parent: ProcessRow?, server: ProcessID? = nil,
                  executable: (Int32) -> String?) -> Agent? {
        match(row, parent: parent, server: server, executable: executable)?.agent
    }

    // Discovery and the check after reading counters must agree on both
    // the client and the evidence used to assign shared workers.
    func match(_ row: ProcessRow, parent: ProcessRow?, server: ProcessID? = nil,
               executable: (Int32) -> String?) -> Match? {
        guard !row.zombie else { return nil }
        if row.terminal {
            guard let path = executable(row.id.pid), validPath(path) else { return nil }
            if let agent = knownInstallation(path) { return Match(agent: agent) }
            if path.hasSuffix("/bin/claude") { return Match(agent: .claude, suffixOnly: true) }
            if path.hasSuffix("/bin/codex") { return Match(agent: .codex, suffixOnly: true) }
            return nil
        }
        guard row.name == "codex" || row.name == "claude", let path = executable(row.id.pid) else { return nil }
        if row.id == server, row.name == "codex" {
            let directory = home + "/.codex/packages/app-server-daemon/releases/"
            guard path.hasPrefix(directory), path.dropFirst(directory.count).wholeMatch(of: codexRelease) != nil else { return nil }
            return Match(agent: .codexShared)
        }

        // A standalone build can run under any launcher. Its path is only
        // a candidate. Sampler verifies an open thread and any reparenting.
        let validParent = parent.map { $0.uid == row.uid && !$0.zombie &&
            $0.id.pid == row.parent && $0.id.start <= row.id.start } ?? false
        if row.name == "codex", (validParent || row.parent == 1), isStandaloneRelease(path) {
            return Match(agent: .codexStandalone)
        }
        guard validParent, let parent, let host = executable(parent.id.pid) else { return nil }
        if row.name == "codex", parent.name == "Codex (Aperitif)", !parent.terminal,
           isDesktopServer(path, host: host) {
            return Match(agent: .codexDesktop)
        }
        let plugin = "/Visual Studio Code.app/Contents/Frameworks/Code Helper (Plugin).app/Contents/MacOS/Code Helper (Plugin)"
        guard host.hasSuffix(plugin) else { return nil }
        if row.name == "claude", isClaudeExtension(path) { return Match(agent: .claude) }
        // The extension launches its own persistent server over pipes.
        // Require a matching open thread marker in Sampler just as for ChatGPT.
        let directory = home + "/.vscode/extensions/"
        guard row.name == "codex", path.hasPrefix(directory),
              host == "/Applications" + plugin || host == home + "/Applications" + plugin,
              path.dropFirst(directory.count).wholeMatch(of: codexExtension) != nil else { return nil }
        return Match(agent: .codexVSCode)
    }

    func isStandaloneRelease(_ path: String) -> Bool {
        let releases = home + "/.codex/packages/standalone/releases/"
        return path.hasPrefix(releases) && path.dropFirst(releases.count).wholeMatch(of: codexRelease) != nil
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

    private func validPath(_ path: String) -> Bool {
        path.first == "/" && !path.contains("/../") && !path.contains(".app/") &&
            !path.contains("/.codex/packages/app-server-daemon/releases/")
    }

    func identify(_ path: String) -> Agent? {
        validPath(path) ? knownInstallation(path) : nil
    }

    // A link to the custom launcher must not disable the native child's
    // signal or let an ordinary known installation borrow a nested session.
    func isLinkedClaudeLauncher(_ path: String) -> Bool {
        path.hasSuffix("/bin/claude") && installed[path] == .claude &&
            knownInstallation(path, aliases: false) == nil
    }

    private func knownInstallation(_ path: String, aliases: Bool = true) -> Agent? {
        let leaf = (path as NSString).lastPathComponent
        guard !["node", "nodejs", "bun", "sh", "bash", "zsh"].contains(leaf) else { return nil }
        if isClaudeExtension(path) { return .claude }
        if aliases, let agent = installed[path] { return agent }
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
                      priorTerminals: Set<ProcessID> = [],
                      claude: (any ProcessSource)? = nil, priorClaude: [ProcessID: ProcessID] = [:],
                      providerPaths: [ProcessID: String] = [:],
                      reserveClaude: (ProcessRow) -> Executables.Match? = { _ in nil },
                      admit: (ProcessRow, Agent) -> Bool = { _, agent in agent != .codexStandalone },
                      executable: (Int32) -> String?) -> [RootTree] {
        let allowed = rows.filter { $0.uid == uid && $0.id.pid != monitor }
        let byPID = Dictionary(uniqueKeysWithValues: allowed.map { ($0.id.pid, $0) })
        var children: [Int32: [ProcessRow]] = [:]
        var candidates: [Int32: Agent] = [:]
        var suffixOnly = Set<Int32>()
        var registrations: [Int32: ClaudeEvidence] = [:]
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
            } else if let match = paths.match(row, parent: byPID[row.parent], server: server, executable: executable),
                      admit(row, match.agent) {
                candidates[row.id.pid] = match.agent
                if match.suffixOnly { suffixOnly.insert(row.id.pid) }
            } else if let provider = priorClaude[row.id], let reserved = reserveClaude(row) {
                // Keep only the established branch during a missing read.
                // The sampler blanks both metrics and requires new proof.
                candidates[row.id.pid] = .claude
                if reserved.suffixOnly { suffixOnly.insert(row.id.pid) }
                registrations[row.id.pid] = ClaudeEvidence(source: provider, session: nil)
            }
        }
        // A registered Claude session can run another CLI as a tool. Check
        // registration before deciding that an ancestor is just a launcher.
        // Previous own evidence protects the name on a failed read, but it
        // never supplies activity. Borrowed evidence needs a fresh source.
        var launchers = suffixOnly
        launchers.subtract(registrations.keys)
        if let claude {
            for (pid, agent) in candidates where agent == .claude && registrations[pid] == nil {
                guard let root = byPID[pid] else { continue }
                if let session = claude.claudeSession(root.id) {
                    registrations[pid] = ClaudeEvidence(source: root.id, session: session)
                    launchers.remove(pid)
                    continue
                }
                if priorClaude[root.id] == root.id {
                    launchers.remove(pid)
                    continue
                }
                guard root.terminal, let direct = children[pid] else { continue }
                let native = direct.filter { $0.name == "claude" && !$0.zombie }
                // A second child makes the signal ambiguous. Only a previously
                // verified, still attached source can protect the branch then.
                let prior = priorClaude[root.id]
                let child = native.count == 1 ? native.first : native.first { $0.id == prior }
                guard let child else { continue }
                if let agent = candidates[child.id.pid],
                   agent != .claude || !suffixOnly.contains(child.id.pid) { continue }
                if !suffixOnly.contains(pid) {
                    guard let path = executable(pid), paths.isLinkedClaudeLauncher(path) else { continue }
                }
                // exec can change the binary without changing PID, birth
                // time or process name. Compare with the observed binary,
                // allowing custom installations with versioned filenames.
                let previousSource = prior == child.id
                let path = executable(child.id.pid)
                if let known = providerPaths[child.id], known != path,
                   path != nil || !previousSource { continue }
                let canBorrow = native.count == 1 && (path != nil || providerPaths[child.id] == nil)
                let session = canBorrow ? claude.claudeSession(child.id) : nil
                guard session != nil || previousSource else { continue }
                // A transient lookup miss for an established source cannot
                // promote a nested CLI. The sampler rechecks after reading.
                if let current = claude.row(child.id.pid) {
                    guard current == child else { continue }
                } else if !previousSource { continue }
                registrations[pid] = ClaudeEvidence(source: child.id, session: session, executable: path)
                launchers.remove(pid)
            }
        }
        func candidateAncestors(of pid: Int32) -> [Int32] {
            guard var child = byPID[pid] else { return [] }
            var ancestors: [Int32] = []
            var seen: Set<Int32> = [pid]
            while let parent = byPID[child.parent], parent.id.start <= child.id.start,
                  seen.insert(parent.id.pid).inserted {
                if let agent = candidates[parent.id.pid] {
                    ancestors.append(parent.id.pid)
                    if agent == .codexShared { break }
                }
                child = parent
            }
            return ancestors
        }
        // First remove plain dispatchers above recognized clients.
        if !launchers.isEmpty {
            var superseded = Set<Int32>()
            for (pid, agent) in candidates where agent != .codexShared && !launchers.contains(pid) {
                for ancestor in candidateAncestors(of: pid) where launchers.contains(ancestor) {
                    superseded.insert(ancestor)
                }
            }
            for pid in superseded { candidates.removeValue(forKey: pid) }
        }
        // A newly loaded standalone parent cannot take an existing terminal.
        // Only protect a terminal that still qualifies in this scan. A
        // superseded launcher must not displace the outer tree for one poll.
        if !priorTerminals.isEmpty && candidates.values.contains(.codexStandalone) {
            for id in priorTerminals {
                guard let row = byPID[id.pid], row.id == id, row.terminal, candidates[id.pid] != nil else { continue }
                let ancestors = candidateAncestors(of: id.pid)
                guard ancestors.allSatisfy({ candidates[$0] == .codexStandalone }) else { continue }
                for pid in ancestors { candidates.removeValue(forKey: pid) }
            }
        }
        var roots: [(ProcessRow, Agent, ProcessID?)] = []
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
            roots.append((root, agent, nil))
        }
        var result: [RootTree] = []
        while let (root, agent, launcher) = roots.popLast() {
            let pid = root.id.pid
            // Breadth-first traversal keeps every parent ahead of its children.
            var tree = RootTree(root: root, agent: agent, members: [root], suffixOnly: suffixOnly.contains(pid))
            tree.registration = registrations[pid]
            tree.independentOf = launcher
            var index = 0
            while index < tree.members.count {
                let row = tree.members[index]
                for child in children[row.id.pid] ?? [] where candidates[child.id.pid] != .codexShared {
                    // Only a recognized terminal beside the provider is a
                    // separate client. Tools below it stay with this tree.
                    if index == 0, let provider = tree.registration?.source, provider != root.id,
                       child.id != provider, child.terminal, let peer = candidates[child.id.pid],
                       !suffixOnly.contains(child.id.pid) {
                        roots.append((child, peer, root.id))
                    } else {
                        tree.members.append(child)
                    }
                }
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
