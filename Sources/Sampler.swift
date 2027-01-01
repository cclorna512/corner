import Foundation

private extension ProcessRow {
    // A parent exit may be the only change between enumeration and a
    // direct read. A new process, group, terminal or name is not that race.
    func movedToLaunchd(from prior: ProcessRow) -> Bool {
        prior.parent > 1 && self == ProcessRow(id: prior.id, parent: 1, uid: prior.uid,
            terminal: prior.terminal, zombie: prior.zombie, name: prior.name, group: prior.group)
    }
}

// Owned by the serial sampling task. Only completed snapshots cross to the UI.
struct Sampler {
    private var roster = Roster()
    private var baselines: [ProcessID: Counters] = [:]
    private var previousMembers: [ProcessID: Set<ProcessID>] = [:]
    private var owners: [ProcessID: ProcessID] = [:]
    private var fallbackOwners = Set<ProcessID>()
    private var pendingTerminals = Set<ProcessID>()
    // The owner each independent terminal was split from. Used only to
    // finish that same release.
    private var promotedFrom: [ProcessID: ProcessID] = [:]
    // A listed worker whose measured parent's record has left the old
    // owner for such a terminal while that parent was unreadable. It stays
    // with the old owner until attribution sees the chain again. Once it
    // goes missing its CPU record is held apart, with everything below it,
    // and rejoins only the same live worker or, after its exit, the parent
    // whose wait will collect it. Deeper workers stay in the old owner's
    // ledger, which still measures their parent.
    private struct Stranded {
        let root: ProcessID
        let parent: ProcessID
        var record: Branch?
    }
    private var stranded: [ProcessID: Stranded] = [:]
    // Measured history taken out of one owner's ledger, with every
    // identity it covers. Nothing here is billed until it is attached.
    private struct Branch {
        var counters: Counters?
        var moved: Set<ProcessID>
        var points: [ProcessID: WorkerPoint] = [:]
    }
    private var groupMatches = Set<ProcessID>()
    // Classification only. A missed row cannot contribute usage or hold
    // a pet open. Direct recovery expires after two interrupted polls.
    private struct MissingOrigin {
        let owner: ProcessID
        let start: UInt64
        let estimated: Bool
        // Born under an already detached launcher. Neither a group guess
        // nor a nested client, so it may still open its own terminal.
        let provisional: Bool
        var misses = 1
        var canRestoreTerminal: Bool { misses <= 2 }
    }
    private var missingOrigins: [ProcessID: MissingOrigin] = [:]
    private var disputedLeaders = Set<ProcessID>()
    private var knownServers = Set<ProcessID>()
    private var workerClients: [ProcessID: ProcessID] = [:]
    private var last: [Session] = []
    private var lastTick: UInt64?
    // Warning only. This is never a source of ownership, usage or retry timing.
    private struct MissingTerminal {
        let start: UInt64
        let agent: Agent
        var misses = 0
    }
    private var missingTerminals: [ProcessID: MissingTerminal] = [:]
    // A verified launch is a fact about a live process identity. A thread
    // can be unloaded and reopened without that process being replaced.
    private var verifiedStandalone = Set<ProcessID>()
    private var claudeSources: [ProcessID: ProcessID] = [:]
    // Keep a provider's first verified path while that process lives, even
    // if a later exec disqualifies it and the registration file lingers.
    private var providerPaths: [ProcessID: String] = [:]
    private var serverHelpers = CodexServer.Helpers()
    private typealias Marker = (agent: Agent, time: UInt64, host: ProcessID?)
    private var confirmedMarkers: [ProcessID: Marker] = [:]
    // Two outages on one server may affect different jobs. Never replace a
    // newer verification or restart an old job's deadline with a new one.
    private var interruptedServers: [InterruptedServer] = []
    private var closedJobs: [ProcessID: ClosedJob] = [:]
    // A terminal can exit on the same poll that drops a worker's row.
    // Remember the link without keeping any RAM or elapsed CPU.
    private struct TerminalLink {
        let root: ProcessRow
        let helper: ProcessID?
        let row: ProcessRow
        let start: UInt64
        var missedPath = false
        var owner: ProcessID { root.id }
    }
    private var terminalLinks: [ProcessID: TerminalLink] = [:]
    // Scheduling only. These rows cannot reserve a pet, assign a process
    // or extend the single missed-path ownership check.
    private struct TerminalRetry {
        var roots: [ProcessID: ProcessRow] = [:]
        var children: [ProcessRow] = []
        var elapsed = 0
        var limit = 15
        // A peer or exec used to cancel fast checks. Preserve the next
        // poll that would have followed that cancellation as well.
        var idleDeadline: Int?
    }
    private var terminalRetry: TerminalRetry?
    // The child was directly verified under a new owner but was missing
    // from the tree walk. This is only a reason to warn, never a charge.
    private var unlistedTransfers: [ProcessID: (owner: ProcessID, job: ClosedJob)] = [:]
    private var scheduledDelay = 1
    private var busy: Set<ProcessID> = []
    // One follow-up only, for a busy new helper with a live child.
    private var launchChecks = Set<ProcessID>()
    private var workerPoints: [ProcessID: [ProcessID: WorkerPoint]] = [:]
    var needsWorkerSamples: Bool { !busy.isEmpty }
    private let source: any ProcessSource
    private let paths = Executables()
    private let uid: UInt32
    private let monitor: Int32

    init(source: any ProcessSource = MacProcesses(), uid: UInt32 = getuid(), monitor: Int32 = getpid()) {
        self.source = source
        self.uid = uid
        self.monitor = monitor
    }

    private struct Scan {
        let rows: [Int32: ProcessRow]
        let missingTerminalPaths: Set<ProcessID>
        let samples: [TreeSample]
        let attribution: Attribution
        let directories: [ProcessID: String]
        let threadCounts: [ProcessID: Int]
        let survivingStandalone: Set<ProcessID>
        let peers: [ProcessID: Snapshot.TerminalPeer]
        let serverOrigins: [ProcessID: Snapshot.ServerOrigin]
        var inconsistent: Bool {
            samples.contains { !$0.issues.isDisjoint(with: [.changed, .unreadable, .unlisted, .launcher]) }
        }
    }

    // Extra observations can establish when a short worker ran. They never
    // publish a snapshot or increment activity counters. Only inspect trees
    // which were busy at the last full poll, without reading paths or files.
    mutating func observeWorkers() {
        guard needsWorkerSamples else { return }
        // Small trees can be checked directly. For large builds bound the
        // number of kernel walks, then share one index across all busy roots.
        var probes = 0
        var indexByParent: [Int32: [ProcessRow]]?
        func children(of pid: Int32) -> [ProcessRow] {
            if let indexByParent { return indexByParent[pid] ?? [] }
            if probes < 16, let direct = source.directChildren(of: pid) {
                probes += 1
                return direct
            }
            indexByParent = Dictionary(grouping: source.rows() ?? [], by: \.parent)
            return indexByParent?[pid] ?? []
        }
        var remainingLookups = 128
        for root in busy {
            guard let baseline = baselines[root], let current = source.row(root.pid),
                  current.id == root, current.uid == uid else { continue }
            var queue = [root]
            var detached = Set<ProcessID>()
            var visited: Set<ProcessID> = [root]
            // A known detached server is another starting point. It can
            // launch short jobs between the regular whole-tree scans.
            for id in baseline.usage.keys where id != root && baseline.parents[id] == nil {
                guard remainingLookups >= 2 else { break }
                guard owners[id] == root, let prior = priorWorker(id, root: root), prior.parent == nil else { continue }
                remainingLookups -= 2
                guard let row = source.row(id.pid), row.id == id, row.uid == uid else { continue }
                refreshWorker(row, root: root, prior: prior)
                visited.insert(id)
                detached.insert(id)
                queue.append(id)
            }
            var index = 0
            while index < queue.count {
                let parent = queue[index]
                index += 1
                for row in children(of: parent.pid) {
                    let id = row.id
                    guard row.parent == parent.pid, row.uid == uid, id.pid != monitor,
                          id.start >= parent.start, visited.insert(id).inserted,
                          previousMembers[id] == nil, baseline.separate[id] == nil,
                          owners[id] == nil || owners[id] == root,
                          (workerPoints[root]?.count ?? 0) < 2048 || workerPoints[root]?[id] != nil,
                          let usage = source.usage(id.pid),
                          baseline.usage[id] != nil || usage.startTicks >= baseline.time,
                          source.row(id.pid) == row, source.row(parent.pid)?.id == parent else { continue }
                    if detached.contains(parent) {
                        // A fast checkpoint must not claim a fresh CLI before
                        // the next full discovery can verify it independently.
                        if owners[id] == nil, paths.identify(row, parent: source.row(parent.pid),
                                                              executable: source.executable) != nil { continue }
                        // A worker already measured as nested is not new
                        // after a missed row. Keep its earlier classification.
                        if owners[id] == nil && !row.zombie && missingOrigins[id]?.provisional != false {
                            pendingTerminals.insert(id)
                        }
                        detached.insert(id)
                    }
                    workerPoints[root, default: [:]][id] = WorkerPoint(parent: parent, usage: usage)
                    owners[id] = root
                    queue.append(id)
                }
            }
            // A launcher may have exited first, even if it is still listed
            // as a zombie. Check its missing descendants directly. The root
            // is still alive, so its own children need no extra lookup.
            var missing = Set(baseline.usage.keys)
            if let points = workerPoints[root] { missing.formUnion(points.keys) }
            missing.subtract(visited)
            for id in missing {
                // A detached worker can keep running after its transfer path
                // ends. Keep sampling the known identity across checkpoints.
                guard remainingLookups >= 2 else { break }
                guard let prior = priorWorker(id, root: root), prior.parent != root else { continue }
                remainingLookups -= 1
                guard let row = source.row(id.pid), row.id == id, row.uid == uid else { continue }
                remainingLookups -= 1 // Reserve the identity recheck around the counter read.
                refreshWorker(row, root: root, prior: prior)
            }
        }
    }

    private func priorWorker(_ id: ProcessID, root: ProcessID) -> WorkerPoint? {
        if let point = workerPoints[root]?[id] { return point }
        guard let baseline = baselines[root], let usage = baseline.usage[id] else { return nil }
        return WorkerPoint(parent: baseline.parents[id], usage: usage)
    }

    private mutating func refreshWorker(_ row: ProcessRow, root: ProcessID, prior: WorkerPoint) {
        // Preserve internal links in a detached branch. A verified change
        // breaks only the old edge, even if the counter read races with exit.
        let parent = prior.parent?.pid == row.parent ? prior.parent : nil
        var usage = prior.usage
        if let latest = source.usage(row.id.pid), latest.startTicks == usage.startTicks,
           source.row(row.id.pid) == row {
            usage = latest
        }
        workerPoints[root, default: [:]][row.id] = WorkerPoint(parent: parent, usage: usage)
    }

    // A full process listing can miss both a new helper and its first job.
    // Look for them while the original parent is still alive. Never infer
    // earlier CPU from a process first seen on a later poll.
    private func checkLaunches(before now: UInt64, rows: inout [ProcessRow],
                               byPID: inout [Int32: ProcessRow], skipped: Set<ProcessID>) {
        var roots = 16, helpers = 16, checks = 32
        for id in previousMembers.keys {
            guard roots > 0, checks > 0 else { break }
            guard !skipped.contains(id), let root = byPID[id.pid], root.id == id,
                  root.uid == uid, !root.zombie, let base = baselines[id],
                  !base.interrupted, base.usage[id] != nil else { continue }
            roots -= 1
            func children(_ parent: ProcessRow, descend: Bool) {
                guard let direct = source.directChildren(of: parent.id.pid, reusing: byPID) else { return }
                for child in direct where child.uid == uid && !child.zombie &&
                    child.parent == parent.id.pid && child.id.pid != monitor &&
                    child.id.start >= parent.id.start && base.usage[child.id] == nil {
                    if let owner = owners[child.id] {
                        // A checkpoint may have seen this helper before
                        // its first worker started. Keep the same link.
                        guard owner == id, workerPoints[id]?[child.id]?.parent == parent.id else { continue }
                    }
                    if let listed = byPID[child.id.pid] {
                        guard listed == child else { continue }
                    } else {
                        guard checks > 0 else { return }
                        checks -= 1
                        guard let usage = source.usage(child.id.pid), !usage.exited,
                              usage.startTicks >= base.time, usage.startTicks < now,
                              source.row(child.id.pid) == child, source.row(parent.id.pid) == parent else { continue }
                        byPID[child.id.pid] = child
                        rows.append(child)
                    }
                    if descend && helpers > 0 {
                        helpers -= 1
                        children(child, descend: false)
                    }
                }
            }
            children(root, descend: true)
        }
    }

    // Both walks of one poll share conclusive evidence. Closing the last
    // thread ends the display choice, but does not end the server's lifetime.
    private struct ServerChecks {
        var launches: Set<ProcessID>
        var readableTerminals = Set<ProcessID>()
        var unreadableTerminalPaths = Set<ProcessID>()
        var replacedTerminals = Set<ProcessID>()
        var denied = Set<ProcessID>()
        // A failed direct read disallows discovery for this scan, but
        // doesn't contradict a job's identity during re-verification.
        var unreadable = Set<ProcessID>()
        var closed = Set<ProcessID>()

        mutating func checkIdentity(_ id: ProcessID, _ row: ProcessRow, uid: UInt32) {
            if row.id != id || row.uid != uid || row.zombie || row.terminal || row.name != "codex" {
                launches.remove(id)
            }
        }
    }

    private func scan(now: UInt64, gap: Bool, retry: Bool = false,
                      checks: inout ServerChecks, clock: () -> UInt64) -> Scan? {
        guard var rows = source.rows() else { return nil }
        // Recheck a skipped root before attribution can turn its workers
        // into orphans. Discovery still checks its executable, host and markers.
        var byPID = Dictionary(uniqueKeysWithValues: rows.map { ($0.id.pid, $0) })
        var recovered = Set<ProcessID>()
        // A prior identity can still separate the tree during a missing
        // registration. Do not publish any measurements without registration.
        let registered = source.codexServer()
        for id in previousMembers.keys {
            guard let root = byPID[id.pid] ?? source.row(id.pid), root.id == id, root.uid == uid else { continue }
            if byPID[id.pid] == nil {
                rows.append(root)
                byPID[id.pid] = root
                recovered.insert(id)
            }
            // An editor or desktop helper may be the only missing row.
            // Restore only a known root's current parent. Discovery applies
            // the same executable and host checks as for a complete list.
            guard !root.terminal, !knownServers.contains(root.id), root.id != registered,
                  root.parent > 1, byPID[root.parent] == nil,
                  let host = source.row(root.parent), host.id.pid == root.parent, host.uid == uid,
                  !host.zombie, host.id.start <= root.id.start else { continue }
            byPID[root.parent] = host
            rows.append(host)
        }
        if !gap {
            checkLaunches(before: now, rows: &rows, byPID: &byPID, skipped: recovered)
        }
        // A skipped parent can hide an entire new branch. Restore only
        // links referenced by a listed child. A new parent must itself
        // connect to a known live member. Discovery and the second identity
        // check below still apply, and the sample remains incomplete.
        var restoredLinks = Set<ProcessID>()
        if !previousMembers.isEmpty || !owners.isEmpty {
            var checked = Set<Int32>()
            var probes = 0
            for child in rows where child.uid == uid && child.parent > 1 && child.parent != monitor &&
                byPID[child.parent] == nil && checked.insert(child.parent).inserted {
                let prior = owners.keys.first { $0.pid == child.parent }
                if prior == nil {
                    guard probes < 16 else { continue }
                    probes += 1
                }
                guard let parent = source.row(child.parent), parent.id.pid == child.parent,
                      parent.uid == uid, !parent.zombie, parent.id.start <= child.id.start else { continue }
                if let prior {
                    guard prior == parent.id else { continue }
                } else {
                    guard let ancestor = byPID[parent.parent], ancestor.uid == uid, !ancestor.zombie,
                          ancestor.id.start <= parent.id.start,
                          previousMembers[ancestor.id] != nil || owners[ancestor.id] != nil else { continue }
                }
                byPID[parent.id.pid] = parent
                rows.append(parent)
                restoredLinks.insert(parent.id)
            }
        }
        // Check thread ownership before resolving nested roots. A launcher
        // without an open thread must not hide an independent CLI below it.
        // Discovery may repeat after a missing parent is restored.
        for id in verifiedStandalone {
            if let row = byPID[id.pid] { checks.checkIdentity(id, row, uid: uid) }
        }
        var threadCounts: [ProcessID: Int] = [:]
        var admitted: [ProcessID: Bool] = [:]
        var survivingStandalone = Set<ProcessID>()
        var confirmedPaths = Set<ProcessID>()
        var launcherExited = false
        var peerMisses = Set<ProcessID>()
        var missedServerPaths = Set<ProcessID>()
        func admit(_ row: ProcessRow, _ agent: Agent) -> Bool {
            guard agent.requiresMarker else { return true }
            let id = row.id
            if let decision = admitted[id] { return decision }
            // Sleep resets marker grace. An already observed process can
            // still prove itself with a fresh lock after its launcher exits.
            if agent == .codexStandalone {
                if row.parent == 1 && !checks.launches.contains(id) { return false }
                if checks.launches.contains(id) { survivingStandalone.insert(id) }
            }
            if checks.closed.contains(id) {
                admitted[id] = false
                return false
            }
            let count = source.desktopThreadCount(id) ?? source.desktopThreadCount(id)
            if let count {
                // A valid zero unloads immediately. Only a failed read can
                // preserve an existing slot with its measurements blank.
                if count > 0 { threadCounts[id] = count } else { checks.closed.insert(id) }
                admitted[id] = count > 0
                return count > 0
            }
            let grace = confirmedMarkers[id].map { $0.agent == agent && now >= $0.time &&
                now - $0.time < UInt64((3 / MachClock.secondsPerTick).rounded()) &&
                source.row(id.pid) == row } ?? false
            admitted[id] = grace
            return grace
        }
        let terminals = Set(last.filter { $0.agent == .codex || $0.agent == .claude }.map(\.id))
        let servers = verifiedStandalone.union(last.lazy.filter { $0.agent.requiresMarker }.map(\.id))
        let hosted = last.compactMap { session -> ProcessRow? in
            guard session.agent.isGroupedServer, let row = byPID[session.id.pid],
                  row.id == session.id, row.uid == uid, !row.zombie, !row.terminal,
                  row.name == "codex", row.parent > 1 else { return nil }
            return row
        }
        var heldClaude = Set<ProcessID>()
        // A missing check can displace a verified launcher before any
        // sample can request the normal second scan. A changed identity
        // or confirmed exit is conclusive, even on the first scan.
        var retryClaude = false
        func missingClaudeEvidence(_ id: ProcessID) {
            if !retry && !source.gone(id.pid) { retryClaude = true }
        }
        func confirmClaude(_ expected: ProcessRow) -> Bool {
            if let current = source.row(expected.id.pid) { return current == expected }
            missingClaudeEvidence(expected.id)
            return false
        }
        func discover() -> [RootTree] {
            heldClaude.removeAll()
            var missingLaunchers = Set<ProcessID>()
            var launcherPaths: [Int32: String] = [:]
            func reserveClaude(_ root: ProcessRow) -> Executables.Match? {
                // One blank poll at most. A real path mismatch, a cold
                // ambiguity or a changed attachment cannot borrow this slot.
                guard !gap, missingLaunchers.contains(root.id), root.terminal, !root.zombie,
                      let prior = last.first(where: { $0.id == root.id && $0.agent == .claude }),
                      let provider = claudeSources[root.id], confirmClaude(root) else { return nil }
                if provider != root.id {
                    guard let path = providerPaths[provider] else { return nil }
                    guard let child = byPID[provider.pid] else {
                        missingClaudeEvidence(provider)
                        return nil
                    }
                    guard child.id == provider, child.uid == uid, !child.zombie,
                          child.parent == root.id.pid, child.name == "claude", confirmClaude(child) else { return nil }
                    guard let current = source.executable(provider.pid) else {
                        missingClaudeEvidence(provider)
                        return nil
                    }
                    guard current == path else { return nil }
                }
                // An interrupted previous poll prevents a blank hold, but
                // a fresh scan can still verify the launcher from scratch.
                guard prior.readings.issues.isDisjoint(with: [.unlisted, .changed, .launcher, .scan]) else {
                    retryClaude = true
                    return nil
                }
                heldClaude.insert(root.id)
                return Executables.Match(agent: .claude, suffixOnly: prior.suffixOnly)
            }
            func lookup(_ pid: Int32) -> String? {
                // Linked launcher classification must use the same path
                // as recognition. The final check after counters stays fresh.
                if let path = launcherPaths[pid] { return path }
                guard let row = byPID[pid], !checks.denied.contains(row.id) else { return nil }
                var path = source.executable(pid)
                if path == nil, !row.terminal, servers.contains(row.id) {
                    // Missing identity can be retried once. A contradiction
                    // retires launch proof even if the process changes back.
                    guard row.uid == uid, !row.zombie, row.name == "codex" else {
                        checks.denied.insert(row.id)
                        return nil
                    }
                    guard let current = source.row(pid) ?? source.row(pid) else {
                        checks.denied.insert(row.id)
                        checks.unreadable.insert(row.id)
                        return nil
                    }
                    if current != row {
                        // A launcher can exit between the list and the path
                        // check. Only an otherwise unchanged, previously
                        // verified standalone can make this move to launchd.
                        if checks.launches.contains(row.id), current.movedToLaunchd(from: row) {
                            launcherExited = true
                        } else {
                            checks.denied.insert(row.id)
                        }
                        return nil
                    }
                    path = source.executable(pid)
                } else if path == nil, row.uid == uid, !row.zombie,
                          hosted.contains(where: { $0.parent == pid && source.row($0.id.pid) == $0 }),
                          source.row(pid) == row {
                    path = source.executable(pid)
                } else if path == nil, (row.terminal && terminals.contains(row.id)) || row.id == registered {
                    path = source.executable(pid)
                }
                let watchedTerminal = row.terminal && (terminals.contains(row.id) || terminalRetry?.roots[row.id] != nil)
                if watchedTerminal || (row.terminal && missingTerminals[row.id] != nil) {
                    if let path {
                        checks.readableTerminals.insert(row.id)
                        if let agent = missingTerminals[row.id]?.agent ?? last.first(where: { $0.id == row.id })?.agent,
                           paths.identify(row, parent: nil, executable: { _ in path }) != agent {
                            checks.replacedTerminals.insert(row.id)
                        }
                    } else { checks.unreadableTerminalPaths.insert(row.id) }
                }
                if let path, checks.launches.contains(row.id) {
                    if paths.isStandaloneRelease(path) { confirmedPaths.insert(row.id) }
                    else { checks.launches.remove(row.id) }
                }
                if path == nil {
                    if watchedTerminal { peerMisses.insert(row.id) }
                    if servers.contains(row.id) { missedServerPaths.insert(row.id) }
                    for child in hosted where child.parent == pid { missedServerPaths.insert(child.id) }
                }
                if row.terminal, claudeSources[row.id] != nil {
                    if let path { launcherPaths[pid] = path } else { missingLaunchers.insert(row.id) }
                }
                return path
            }
            return Discovery.trees(rows, uid: uid, monitor: monitor, paths: paths, server: registered,
                                   priorServers: knownServers, priorTerminals: terminals,
                                   claude: source, priorClaude: claudeSources, providerPaths: providerPaths,
                                   reserveClaude: reserveClaude, admit: admit, executable: lookup)
        }
        var candidates = discover()
        // A skipped shell between two CLIs can turn the inner CLI into a
        // new root and pin its children to the wrong owner. Check that link
        // before establishing ownership on a newly discovered terminal.
        var restored = false
        for tree in candidates where tree.root.terminal && previousMembers[tree.root.id] == nil {
            let parent = tree.root.parent
            guard parent > 1, byPID[parent] == nil, let shell = source.row(parent),
                  shell.id.pid == parent, shell.uid == uid, !shell.zombie,
                  shell.id.start <= tree.root.id.start else { continue }
            rows.append(shell)
            byPID[parent] = shell
            restored = true
        }
        if restored { candidates = discover() }
        // Rebuild the tree with current paths and markers. If the change
        // occurred during the retry, withhold that server until the next
        // poll. The normal lifetime check below can still keep launch proof.
        if launcherExited && !retry { return nil }
        let trees = candidates.filter {
            if heldClaude.contains($0.root.id) { return confirmClaude($0.root) }
            return !recovered.contains($0.root.id) || source.row($0.root.id.pid) == $0.root
        }
        if !retry && retryClaude { return nil }
        var priorOwners = owners
        var priorMatches = groupMatches
        var provisionalTerminals = pendingTerminals
        // Both the list and the direct row can miss the same live worker.
        // On return, distinguish a detached member from a group estimate.
        // Never override a physical parent or restore an estimate as fact.
        for (id, origin) in missingOrigins where origin.canRestoreTerminal && priorOwners[id] == nil {
            guard let row = byPID[id.pid], row.id == id, row.uid == uid, !row.zombie,
                  row.terminal, row.group == id.pid,
                  trees.contains(where: { $0.root == row && ($0.agent == .claude || $0.agent == .codex) }),
                  origin.estimated || trees.contains(where: { $0.root.id == origin.owner }) else { continue }
            // A surviving detached launcher can still have the worker's
            // last measured CPU reserved. Restore the earlier classification
            // on the first terminal poll only under that exact launcher.
            // A new owner or a reused PID must start from fresh evidence.
            if row.parent != 1 {
                guard !origin.estimated, let launcher = byPID[row.parent],
                      launcher.parent == 1, launcher.uid == uid, !launcher.zombie,
                      priorOwners[launcher.id] == origin.owner,
                      let old = baselines[origin.owner],
                      old.outstanding[launcher.id]?[id]?.startTicks == origin.start,
                      let start = old.knownStart(of: launcher.id), start > 0,
                      let current = source.usage(launcher.id.pid), !current.exited,
                      current.startTicks == start, source.row(launcher.id.pid) == launcher else { continue }
            }
            guard let live = source.usage(id.pid), live.startTicks == origin.start,
                  !live.exited, source.row(id.pid) == row else { continue }
            priorOwners[id] = origin.owner
            if origin.estimated { priorMatches.insert(id) }
            if origin.provisional { provisionalTerminals.insert(id) }
        }
        // A helper can exit during the one poll without a terminal path.
        // Re-establish its measured child's detachment only on a verified
        // return of the original root. Sampling still checks both identities.
        for (id, link) in terminalLinks where link.missedPath && priorOwners[id] == nil {
            guard let helper = link.helper, let row = byPID[id.pid], row.movedToLaunchd(from: link.row),
                  trees.contains(where: { $0.root == link.root }),
                  source.gone(helper.pid), let live = source.usage(id.pid),
                  !live.exited, live.startTicks == link.start, source.row(id.pid) == row else { continue }
            priorOwners[id] = link.owner
        }
        // A lookup failure cannot re-admit an orphan. Preserve its launch
        // evidence only while the same process is still alive. An observed
        // incompatible executable, user, terminal or start time retires it.
        for id in verifiedStandalone where checks.launches.contains(id) &&
            !survivingStandalone.contains(id) && !checks.denied.contains(id) {
            // Retry a missing identity once, never a contradicting one.
            // This preserves launch history only. Admission still needs a marker.
            guard let row = source.row(id.pid) ?? source.row(id.pid) else { continue }
            checks.checkIdentity(id, row, uid: uid)
            guard checks.launches.contains(id) else { continue }
            // A launcher can disappear while a thread is unloaded. Validate
            // the surviving server independently, without admitting it here.
            if !confirmedPaths.contains(id), let path = source.executable(id.pid),
               !paths.isStandaloneRelease(path) {
                checks.launches.remove(id)
                continue
            }
            survivingStandalone.insert(id)
        }
        let priorRoots = Set(previousMembers.keys).union(baselines.keys).union(verifiedStandalone)
            .subtracting(knownServers)
        let registeredPresent = trees.contains { $0.agent == .codexShared && $0.root.id == registered }
        for daemon in trees where daemon.agent == .codexShared {
            // A checkpoint can precede daemon registration. The verified
            // tree now supersedes that provisional launcher association.
            for member in daemon.members { priorOwners.removeValue(forKey: member.id) }
        }
        // An immediate verified return after just one path miss still uses
        // ordinary group matching. Only block inferred claims across a
        // second missing identity or while the worker is being rechecked.
        var pendingWorkers = Set(closedJobs.keys)
        for id in terminalLinks.keys where owners[id] == nil { pendingWorkers.insert(id) }
        pendingWorkers.formUnion(unlistedTransfers.keys)
        for hold in interruptedServers where !hold.advisory && (!hold.awaitingMissingRow || threadCounts[hold.id] == nil) {
            pendingWorkers.formUnion(hold.workers.keys)
        }
        let attribution = Attribution(trees: trees, rows: rows, previous: priorOwners, uid: uid, monitor: monitor,
                                      previousMatches: priorMatches, previousDisputes: disputedLeaders,
                                      pendingTerminals: provisionalTerminals, fallbackOwners: fallbackOwners,
                                      priorRoots: priorRoots,
                                      released: verifiedStandalone.union(admitted.compactMap { $0.value ? nil : $0.key }),
                                      pendingWorkers: pendingWorkers, promotedFrom: promotedFrom,
                                      interruptedOwner: { id in
            guard previousMembers[id] != nil, let old = baselines[id], old.interrupted else { return nil }
            return old
        }) { pid in
            guard let listed = byPID[pid] else { return false }
            return source.row(pid) == listed
        }
        // Do not commit half a handoff. A transient identity miss would
        // strand connected workers under the previous owner and lose their
        // CPU credits. Retry the scan, keeping the old ledger if both fail.
        guard !attribution.handoffConflict else { return nil }
        // Both lookups can miss a middle process during a root change.
        // A worker still naming a missing link contradicts a handoff.
        // A missed counter is not evidence of collection. Retry unless
        // the kernel confirms exit or a different process identity.
        if !attribution.leftBehind.isEmpty {
            let joining = Set(attribution.absorbed.values.joined())
            let newRoot = trees.contains { previousMembers[$0.root.id] == nil }
            for child in attribution.leftBehind where child.parent > 1 && byPID[child.parent] == nil {
                guard let owner = priorOwners[child.id], previousMembers[owner] != nil,
                      joining.contains(owner) || (newRoot && byPID[owner.pid] == nil),
                      let previous = baselines[owner], let parent = previous.priorParent(of: child.id),
                      parent.pid == child.parent, let start = previous.knownStart(of: parent) else { continue }
                if let current = source.usage(child.parent) {
                    guard !current.exited, current.startTicks == start else { continue }
                } else if source.gone(child.parent) { continue }
                return nil
            }
        }
        // A persistent server alone should not keep the panel open. Keep its
        // ownership intact so closing a terminal does not orphan its workers.
        let clients = attribution.trees.filter { $0.agent == .codex }
        let matchFolders = (clients.count > 1 || clients.first?.suffixOnly == true) &&
            attribution.trees.contains { $0.agent == .codexShared }
        var directories: [ProcessID: String] = [:]
        var peerPaths: [ProcessID: String] = [:]
        let samples = attribution.trees.compactMap { candidate -> TreeSample? in
            var tree = candidate
            // A zombie loses executable-based recognition before its parent
            // waits. Keep that identity separate through the last list entry.
            if let previous = baselines[tree.root.id], !previous.separate.isEmpty {
                tree.members.removeAll { $0.zombie && previous.separate[$0.id] != nil }
            }
            if tree.agent == .codexShared {
                if clients.isEmpty { return nil }
                if !registeredPresent {
                    return TreeSample(tree: tree, time: clock(), usage: [:], issues: [.registration])
                }
            }
            if heldClaude.contains(tree.root.id) {
                return TreeSample(tree: tree, time: clock(), usage: [:], issues: [.launcher])
            }
            if recovered.contains(tree.root.id) {
                // Keep the slot without publishing any readings. A second
                // identity check after discovery can preserve continuity for
                // elapsed CPU seconds when the process list recovers.
                let verified = retry && (!tree.agent.requiresMarker || threadCounts[tree.root.id] != nil)
                    && source.row(tree.root.id.pid) == tree.root
                return TreeSample(tree: tree, time: clock(), usage: [:], issues: [.unlisted],
                                  verifiedLinks: verified ? [tree.root.id] : [])
            }
            if tree.agent.requiresMarker && threadCounts[tree.root.id] == nil {
                // Preserve the slot and ownership only. Evaluation suppresses
                // both metrics and resets the CPU rate on the next good read.
                return TreeSample(tree: tree, time: clock(), usage: [:], issues: [.markers])
            }
            var issues = Set<Issue>()
            if attribution.incompleteRoots.contains(tree.root.id) { issues.insert(.changed) }
            if !restoredLinks.isEmpty, tree.members.contains(where: { restoredLinks.contains($0.id) }) {
                issues.insert(.changed)
            }
            var usage: [ProcessID: Usage] = [:]
            // Check missing identities *before* the collector's counters.
            // A wait that races this check can then only delay reconciliation.
            let root = tree.root.id
            var collected = Set<ProcessID>()
            var awaiting: [ProcessID: Counters.AwaitingChild] = [:]
            // Registration can coincide with a wait. Check the launcher's
            // prior identities before reading the new service's counters.
            let origin = attribution.promotions[root] ??
                (tree.agent == .codexShared && baselines[root] == nil ? launcher(of: root) ?? root : root)
            // Even when the old shell never returned a counter, its
            // process row existed before that tree's last timestamp.
            // A later birth with the same PID cannot be its exit record.
            let latestBirth = baselines[origin]?.partialEndpoint?.time ?? baselines[origin]?.time ?? now
            func retired(_ id: ProcessID, start: UInt64?) -> Bool {
                if let start { return source.collected(id.pid, startTicks: start) }
                return source.waited(id.pid) || (source.usage(id.pid)?.startTicks ?? 0) > latestBirth
            }
            let origins = [origin] + (attribution.absorbed[root] ?? [])
            // Remember the exact endpoint for each live donor for this
            // poll only. An older enclosing root may have missed polls.
            var handoffTimes: [ProcessID: UInt64] = [:]
            var interruptedWorkers: [ProcessID: UInt64] = [:]
            func checkExit(_ id: ProcessID, _ start: UInt64? = nil) {
                guard byPID[id.pid]?.id != id, !collected.contains(id) else { return }
                if byPID[id.pid] != nil || retired(id, start: start) {
                    collected.insert(id)
                } else {
                    awaiting[id] = Counters.AwaitingChild(startTicks: start)
                }
            }
            for prior in origins {
                guard let previous = baselines[prior] else { continue }
                if origins.count > 1 && !previous.interrupted {
                    for id in previous.usage.keys { handoffTimes[id] = previous.time }
                } else if prior != origin, previous.interrupted, !gap {
                    // Keep a verified direct worker's own CPU separate
                    // from the parent's delayed collection counters.
                    for member in tree.members where owners[member.id] == prior && member.parent == prior.pid &&
                        !tree.detached.contains(member.id) && previous.priorParent(of: member.id) == prior {
                        interruptedWorkers[member.id] = previous.time
                    }
                }
                let points = workerPoints[prior] ?? [:]
                for (id, usage) in previous.usage { checkExit(id, usage.startTicks) }
                for (id, child) in previous.separate {
                    if let row = byPID[id.pid], row.id == id, row.zombie {
                        // This separately billed service was removed from the
                        // tree above. Its final usage can still prove which
                        // workers it collected. Read it after the parent.
                        awaiting[id] = Counters.AwaitingChild(startTicks: child.startTicks)
                    } else {
                        checkExit(id, child.startTicks)
                    }
                }
                for (id, point) in points where previous.usage[id] == nil { checkExit(id, point.usage.startTicks) }
                if previous.interrupted {
                    for id in previous.linksWithoutCounters(points) { checkExit(id) }
                }
                for children in previous.outstanding.values {
                    for (id, child) in children { checkExit(id, child.startTicks) }
                }
                for (id, child) in previous.unconfirmedChildren where awaiting[id] == nil {
                    checkExit(id, child.startTicks)
                }
            }
            // A record that joins this tree during the poll needs the same
            // exit evidence as the tree's own history. Without it a hidden
            // worker's lifetime would be reserved with nothing to cancel it.
            var joining: [Counters] = []
            var donor = attribution.rejoined[root]?.owner
            for link in stranded.values where link.root == root {
                if let counters = link.record?.counters { joining.append(counters) } else { donor = promotedFrom[root] }
            }
            if let donor, let counters = baselines[donor] { joining.append(counters) }
            for record in joining {
                for (id, usage) in record.usage { checkExit(id, usage.startTicks) }
                for children in record.outstanding.values {
                    for (id, child) in children { checkExit(id, child.startTicks) }
                }
            }
            let time = clock()
            if !retry, tree.agent == .codexShared, workerClients.keys.contains(where: {
                byPID[$0.pid] == nil && source.row($0.pid)?.id == $0
            }) {
                issues.insert(.changed)
            }
            for member in tree.members {
                if let counters = source.usage(member.id.pid) { usage[member.id] = counters }
            }
            for prior in origins {
                guard let previous = baselines[prior], !previous.separate.isEmpty else { continue }
                // A wait may finish between checkExit and the collector read.
                // Only reread that collector, and only after a newly confirmed
                // wait. A sibling may finish during the reread itself.
                var remaining: [ProcessID: [ProcessID: Counters.AwaitingChild]] = [:]
                for (child, credit) in previous.separate where !collected.contains(child) && usage[credit.parent] != nil {
                    remaining[credit.parent, default: [:]][child] = Counters.AwaitingChild(startTicks: credit.startTicks)
                }
                for (parent, var pending) in remaining {
                    guard let first = usage[parent], let row = byPID[parent.pid], row.id == parent else { continue }
                    while !pending.isEmpty {
                        let count = pending.count
                        for (child, item) in pending {
                            // A missing service counter can look like a wait
                            // even while the same PID and start time are live.
                            // The service still owns its worker checkpoints.
                            guard retired(child, start: item.startTicks),
                                  source.row(child.pid)?.id != child else { continue }
                            collected.insert(child)
                            pending[child] = nil
                        }
                        guard pending.count < count else { break }
                        // The ordinary row verification below also runs after
                        // the final read. Never substitute another process.
                        guard source.row(parent.pid) == row, let revised = source.usage(parent.pid),
                              revised.startTicks == first.startTicks else {
                            usage[parent] = nil
                            issues.insert(.changed)
                            break
                        }
                        usage[parent] = revised
                    }
                }
            }
            // Read the exited child's identity *after* its collector. If
            // its original exit record was still there, this collector's
            // latest increase has to belong to some other job. A live or
            // stale counter alone cannot establish that ordering.
            var exits: [ProcessID: Usage] = [:]
            var unconfirmed = Set<ProcessID>()
            for (id, pending) in awaiting where !collected.contains(id) {
                guard let last = source.usage(id.pid),
                      pending.startTicks.map({ $0 == last.startTicks }) ?? (last.startTicks <= latestBirth) else {
                    // Collection can occur between the parent read and
                    // this lookup. A replacement PID proves no ordering.
                    unconfirmed.insert(id)
                    continue
                }
                if last.exited || (last.exitTicks == nil && source.gone(id.pid)) {
                    exits[id] = last
                } else {
                    unconfirmed.insert(id)
                }
            }
            var verifiedTree = tree
            var verifiedLinks = Set<ProcessID>()
            for (index, member) in tree.members.enumerated() {
                let match = matchFolders && ((tree.agent == .codexShared && member.id != tree.root.id)
                    || (tree.agent == .codex && member.id == tree.root.id))
                let path = match ? source.directory(member.id.pid) : nil
                let after = source.row(member.id.pid)
                if member.id == root, tree.agent == .codexStandalone, let after {
                    checks.checkIdentity(root, after, uid: uid)
                }
                // A short leaf can disappear during both walks. If the kernel
                // confirms its exit, let the parent's counters cover it as
                // with any between-poll exit. Never use the unverified leaf
                // reading or backdate collection to before the parent read.
                if retry, after == nil, member.id != root,
                   !tree.members.contains(where: { $0.parent == member.id.pid }),
                   tree.members.contains(where: { $0.id.pid == member.parent }),
                   source.gone(member.id.pid) {
                    usage.removeValue(forKey: member.id)
                    if verifiedTree.registration?.source == member.id {
                        verifiedTree.registration = nil
                    }
                    continue
                }
                if usage[member.id] == nil {
                    issues.insert(.unreadable)
                    if after == member { verifiedLinks.insert(member.id) }
                }
                // exec can replace a shell with its command between reads.
                // Accept only a name change on the same non-root identity.
                if retry, member.id != root, let after, after.name != member.name,
                   after.id == member.id, after.uid == uid, after.parent == member.parent,
                   after.group == member.group, after.terminal == member.terminal,
                   after.zombie == member.zombie {
                    verifiedTree.members[index] = after
                    continue // A directory from before exec cannot select a client.
                }
                guard after == member else {
                    issues.insert(.changed)
                    if (member.id == root || member.id == verifiedTree.registration?.source),
                       after != nil || source.gone(member.id.pid) { verifiedTree.registration = nil }
                    usage.removeValue(forKey: member.id)
                    continue
                }
                if let path, path.hasPrefix("/") { directories[member.id] = path }
            }
            let host = tree.root.terminal ? nil : source.row(tree.root.parent)
            let server = tree.agent == .codexShared ? root : registered
            let expected = Executables.Match(agent: tree.agent, suffixOnly: tree.suffixOnly)
            var rootPath: String?
            let match = paths.match(tree.root, parent: host, server: server) { pid in
                let path = source.executable(pid)
                if pid == root.pid { rootPath = path }
                return path
            }
            if !gap, match == expected, tree.independentOf != nil, tree.agent == .codex,
               usage[root] != nil, !tree.suffixOnly {
                peerPaths[root] = rootPath
            }
            if match != expected {
                if tree.root.terminal, rootPath != nil, match?.agent != tree.agent {
                    checks.replacedTerminals.insert(root)
                }
                if tree.agent == .codexStandalone, let rootPath, !paths.isStandaloneRelease(rootPath) {
                    checks.launches.remove(root)
                }
                issues.insert(.changed)
                usage.removeAll()
            }
            return TreeSample(tree: verifiedTree, time: time, usage: usage, issues: issues,
                              collected: collected, verifiedLinks: verifiedLinks, exits: exits,
                              unconfirmed: unconfirmed, listBegan: now, handoffTimes: handoffTimes,
                              interruptedWorkers: interruptedWorkers)
        }
        // Keep just enough identity to reconcile display choices. These
        // checks run after admission and cannot publish a pet or usage.
        survivingStandalone.formIntersection(checks.launches)
        survivingStandalone.subtract(checks.denied)
        var origins: [ProcessID: Snapshot.ServerOrigin] = [:]
        func remember(_ row: ProcessRow, _ agent: Agent) {
            let host = row.parent == 1 ? nil : byPID[row.parent]?.id
            guard host != nil || (row.parent == 1 && agent == .codexStandalone) else { return }
            origins[row.id] = Snapshot.ServerOrigin(agent: agent, host: host)
        }
        for sample in samples where threadCounts[sample.tree.root.id] != nil {
            remember(sample.tree.root, sample.tree.agent)
        }
        for prior in last where prior.agent.requiresMarker {
            let id = prior.id
            guard admitted[id] == nil, !checks.denied.contains(id), !checks.closed.contains(id),
                  byPID[id.pid] == nil || missedServerPaths.contains(id),
                  let current = source.row(id.pid), current.id == id, current.uid == uid,
                  !current.terminal, !current.zombie, current.name == "codex" else { continue }
            if prior.agent == .codexStandalone {
                guard survivingStandalone.contains(id) else { continue }
            } else {
                guard let host = byPID[current.parent], source.row(current.parent) == host,
                      paths.match(current, parent: host, executable: source.executable)?.agent == prior.agent else { continue }
            }
            // The marker reader already checked the PID and start time.
            // A later row miss or launcher exit cannot undo a real close.
            guard let count = source.desktopThreadCount(id) else { continue }
            guard count > 0 else {
                checks.closed.insert(id)
                continue
            }
            guard source.row(id.pid) == current else { continue }
            remember(current, prior.agent)
        }
        var peers: [ProcessID: Snapshot.TerminalPeer] = [:]
        if !gap && (!peerPaths.isEmpty || !peerMisses.isEmpty) {
            for id in Set(peerPaths.keys).union(peerMisses) {
                guard let row = byPID[id.pid], row.id == id, row.uid == uid, !row.zombie, row.terminal,
                      let parent = byPID[row.parent], let owner = samples.first(where: { $0.tree.root == parent }),
                      let evidence = owner.tree.claude, evidence.session != nil, evidence.source != parent.id,
                      evidence.source != id, owner.usage[parent.id] != nil, owner.usage[evidence.source] != nil else { continue }
                if peerPaths[id] == nil {
                    guard last.contains(where: { $0.id == id && $0.agent == .codex }), owner.usage[id] != nil,
                          attribution.owners[id] == parent.id, owner.tree.members.contains(row) else { continue }
                }
                peers[id] = Snapshot.TerminalPeer(row: row, launcher: parent.id, provider: evidence.source, path: peerPaths[id])
            }
        }
        return Scan(rows: byPID,
                    missingTerminalPaths: peerMisses.subtracting(checks.readableTerminals),
                    samples: samples, attribution: attribution, directories: directories, threadCounts: threadCounts,
                    survivingStandalone: survivingStandalone, peers: peers, serverOrigins: origins)
    }

    // A one-poll loss of executable recognition can remove membership
    // without removing the physical launcher's verified counters.
    private func launcher(of service: ProcessID) -> ProcessID? {
        if let owner = owners[service], owner != service { return owner }
        return baselines.first { id, baseline in
            id != service && (baseline.usage[service] != nil || workerPoints[id]?[service] != nil)
        }?.key
    }

    // A service first seen at registration can start at a previously
    // measured ancestor's last reading. A missing peer needn't invalidate
    // that ancestor, but never reach back past an interrupted endpoint.
    private func registrationStart(_ tree: TreeSample, launcher: ProcessID?, scan: Scan) -> UInt64? {
        let daemon = tree.tree.root.id
        guard var parent = scan.rows[tree.tree.root.parent]?.id, parent.start <= daemon.start,
              let owner = scan.attribution.owners[parent] ?? (baselines[parent] == nil ? nil : parent),
              owner != daemon, launcher == nil || launcher == owner,
              let prior = baselines[owner], prior.separate[daemon] == nil,
              previousMembers[owner]?.contains(daemon) != true,
              !prior.trackedIdentities.contains(where: { $0.pid == daemon.pid }),
              let current = scan.samples.first(where: { $0.tree.root.id == owner }) else { return nil }
        let endpoint = prior.partialEndpoint
        guard !prior.interrupted || endpoint != nil,
              endpoint?.usage.keys.contains(where: { $0.pid == daemon.pid }) != true else { return nil }
        let time = endpoint?.time ?? prior.time
        let earlier = endpoint?.usage ?? prior.usage
        let service = tree.usage[daemon]
        let checkpoint = workerPoints[owner]?[daemon]
        guard service != nil || tree.verifiedLinks.contains(daemon),
              (service?.startTicks ?? time) >= time else { return nil }
        if let checkpoint {
            guard checkpoint.parent == parent, checkpoint.usage.startTicks >= time,
                  service.map({ $0.startTicks == checkpoint.usage.startTicks }) ?? true else { return nil }
        }
        // A new wrapper may have launched the service between polls. Require
        // a continuous physical path through verified, newly born wrappers.
        var latest = service?.startTicks ?? checkpoint?.usage.startTicks ?? UInt64.max
        for _ in 0...current.tree.members.count {
            let now = current.usage[parent]
            if let previous = earlier[parent] {
                guard previous.startTicks <= latest,
                      now.map({ $0.startTicks == previous.startTicks }) ?? current.verifiedLinks.contains(parent)
                else { return nil }
                return time
            }
            guard let now, now.startTicks >= time, now.startTicks <= latest,
                  let row = scan.rows[parent.pid], row.id == parent,
                  let next = scan.rows[row.parent]?.id, next.start <= parent.start else { return nil }
            latest = now.startTicks
            parent = next
        }
        return nil
    }

    // A later wait can arrive after launchd has already reaped this worker.
    // Break the physical edge in every saved view of the branch, including
    // nested services. Missing rows, by themselves, prove nothing.
    private mutating func recordEscapes(_ escaped: Set<ProcessID>) {
        guard !escaped.isEmpty else { return }
        for id in escaped {
            guard let owner = owners[id] else { continue }
            if baselines[owner]?.priorParent(of: id) != nil {
                _ = baselines[owner]?.recordPartial(0, for: id, parent: nil)
            }
            if let point = workerPoints[owner]?[id], point.parent != nil {
                workerPoints[owner]?[id] = WorkerPoint(parent: nil, usage: point.usage)
            }
        }
        for owner in baselines.keys {
            guard let children = baselines[owner]?.separate.keys else { continue }
            for child in children {
                baselines[owner]?.separate[child]?.excludeSurvivors(escaped.contains)
            }
        }
    }

    // Transfer a physical branch, including descendants that vanished
    // since the last poll. Never copy an outstanding payment to both trees.
    private mutating func transfer(_ tree: TreeSample, from owner: ProcessID, joining: Bool, scan result: Scan) {
        let root = tree.tree.root.id
        let promotions = result.attribution.promotions
        let live = Set(tree.tree.members.map(\.id))
        var moved = live
        if let old = baselines[owner] {
            let established = joining || old.knownStart(of: root) != nil || old.trackedIdentities.contains(root) ||
                (previousMembers[owner]?.contains(root) == true &&
                    tree.usage[root].map { $0.startTicks >= old.time } == true)
            // A child already collected by the new root is absent
            // from the live tree. Move its history and checkpoints
            // along verified links. A newer broken edge wins.
            let points = workerPoints[owner] ?? [:]
            var children: [ProcessID: [ProcessID]] = [:]
            let tracked = established ? old.trackedIdentities.union(points.keys) : Set(points.keys)
            for id in tracked where result.rows[id.pid]?.id != id {
                let parent = points[id].map { $0.parent } ?? old.priorParent(of: id)
                if let parent { children[parent, default: []].append(id) }
            }
            var stack = Array(live)
            while let parent = stack.popLast() {
                for child in children[parent] ?? [] where moved.insert(child).inserted {
                    stack.append(child)
                }
            }
            if established, !joining, promotions[root] != nil {
                strand(below: moved.subtracting(live), excluding: moved, of: old, points: points,
                       root: root, scan: result)
            }
            // A checkpoint can precede the very first display poll.
            // Only transfer a baseline if the new root actually had one.
            if established {
                // Registration changes the billing boundary without
                // moving the process. Require the same physical parent.
                let registration: ProcessID?
                if tree.tree.agent == .codexShared, promotions[root] == nil,
                   let parent = old.priorParent(of: root), result.rows[tree.tree.root.parent]?.id == parent {
                    registration = root
                } else {
                    registration = nil
                }
                let branch = old.retaining(registering: registration, moved.contains)
                if joining && baselines[root] != nil {
                    baselines[root]?.join(branch)
                } else {
                    baselines[root] = branch
                }
                baselines[owner] = old.retaining(registering: registration) { !moved.contains($0) }
            }
            previousMembers[root, default: []].formUnion(moved.subtracting(live))
        }
        previousMembers[owner]?.subtract(moved)
        for id in moved {
            if let point = workerPoints[owner]?.removeValue(forKey: id), id != root {
                workerPoints[root, default: [:]][id] = point
            }
        }
    }

    // Listed workers that the old owner still measures directly below
    // records that just left its ledger. Only that first level needs a
    // mark. The owner's own ledger keeps every deeper link.
    private mutating func strand(below parents: Set<ProcessID>, excluding moved: Set<ProcessID>, of old: Counters,
                                 points: [ProcessID: WorkerPoint], root: ProcessID, scan result: Scan) {
        guard !parents.isEmpty else { return }
        for id in old.trackedIdentities where stranded[id] == nil && !moved.contains(id) {
            guard let row = result.rows[id.pid], row.id == id,
                  let parent = points[id].map({ $0.parent }) ?? old.priorParent(of: id),
                  parents.contains(parent), row.parent == parent.pid else { continue }
            stranded[id] = Stranded(root: root, parent: parent)
        }
    }

    // A worker released late to its physical tree brings its measured
    // lifetime and any payment it still owes. The old owner then has no
    // record left to bill, and the new parent's wait deducts the work once.
    // Unlisted descendants on saved links travel with it as one branch.
    private mutating func detach(_ members: Set<ProcessID>, from owner: ProcessID, scan result: Scan,
                                 holdingFor root: ProcessID? = nil) -> Branch {
        var branch = Branch(moved: members)
        if let old = baselines[owner] {
            let points = workerPoints[owner] ?? [:]
            var children: [ProcessID: [ProcessID]] = [:]
            for id in old.trackedIdentities.union(points.keys) where result.rows[id.pid]?.id != id {
                let parent = points[id].map { $0.parent } ?? old.priorParent(of: id)
                if let parent { children[parent, default: []].append(id) }
            }
            var stack = Array(members)
            while let parent = stack.popLast() {
                for child in children[parent] ?? [] where branch.moved.insert(child).inserted {
                    stack.append(child)
                }
            }
            let moved = branch.moved
            if let root {
                strand(below: moved, excluding: moved, of: old, points: points, root: root, scan: result)
            }
            branch.counters = old.retaining(moved.contains)
            baselines[owner] = old.retaining { !moved.contains($0) }
        }
        previousMembers[owner]?.subtract(branch.moved)
        for id in branch.moved {
            if let point = workerPoints[owner]?.removeValue(forKey: id) { branch.points[id] = point }
        }
        return branch
    }

    // An interrupted donor can still have a worker's CPU history after
    // its row fell out of the last ownership map. Move that history only
    // along the rejoining branch, with a complete, newly measured chain.
    private func returningBranch(_ members: Set<ProcessID>, from owner: ProcessID,
                                 to root: ProcessID, in scan: Scan) -> Set<ProcessID> {
        guard let old = baselines[owner], old.interrupted,
              let sample = scan.samples.first(where: { $0.tree.root.id == root }),
              sample.usage[root] != nil else { return members }
        var moving = members
        var connected: Set<ProcessID> = [root]
        for row in sample.tree.members.dropFirst() {
            let id = row.id
            guard let parent = scan.rows[row.parent]?.id, connected.contains(parent),
                  !sample.tree.detached.contains(id), !sample.tree.groupMatches.contains(id),
                  let live = sample.usage[id], !live.exited else { continue }
            connected.insert(id)
            guard moving.contains(parent), !moving.contains(id), owners[id] == nil,
                  stranded[id]?.record == nil, baselines[root]?.usage[id] == nil,
                  let point = priorWorker(id, root: owner), point.parent == parent,
                  old.priorParent(of: id) == parent, point.usage.startTicks > 0,
                  live.startTicks == point.usage.startTicks, !point.usage.exited else { continue }
            moving.insert(id)
        }
        return moving
    }

    private mutating func attach(_ branch: Branch, members: Set<ProcessID>, to root: ProcessID,
                                 scan result: Scan, links: [ProcessID: ProcessID] = [:]) {
        let present = members.filter { result.rows[$0.pid]?.id == $0 }
        if let counters = branch.counters {
            if baselines[root] != nil {
                // Only a confirmed exit in settleStranded supplies a link.
                let accepted: Bool
                if present.isEmpty, branch.moved.count == 1, let (id, parent) = links.first,
                   let point = branch.points[id] {
                    accepted = baselines[root]?.acceptExitedLeaf(id, under: parent, from: counters, point: point) == true
                } else {
                    accepted = false
                }
                if !accepted { baselines[root]?.join(counters, exited: present.isEmpty) }
            } else {
                baselines[root] = counters
            }
            // The old owner measured these workers without their parent.
            // Restore that one edge for the eventual wait. A clean sample
            // replaces it with the listed tree.
            for id in members {
                let listed = present.contains(id) ? result.rows[id.pid].flatMap { result.rows[$0.parent]?.id } : nil
                guard let parent = links[id] ?? listed, parent.start <= id.start,
                      baselines[root]?.priorParent(of: id) == nil else { continue }
                _ = baselines[root]?.recordPartial(0, for: id, parent: parent)
            }
        }
        previousMembers[root, default: []].formUnion(branch.moved.subtracting(present))
        for (id, point) in branch.points { workerPoints[root, default: [:]][id] = point }
    }

    // Settle the workers a promotion left behind. Ancestors go first, so a
    // branch is held, merged and attached as one unit whatever the
    // dictionary order. Each measured amount has exactly one place: the
    // old owner's ledger, a held record, or the promoted tree.
    private mutating func settleStranded(_ result: Scan) {
        guard !stranded.isEmpty else { return }
        func depth(_ id: ProcessID) -> Int {
            var count = 0, current = id
            while let link = stranded[current], stranded[link.parent] != nil, count <= stranded.count {
                count += 1
                current = link.parent
            }
            return count
        }
        var queue = stranded.keys.map { (id: $0, depth: depth($0)) }
            .sorted { ($0.depth, $0.id.pid, $0.id.start) < ($1.depth, $1.id.pid, $1.id.start) }.map(\.id)
        var scheduled = Set(queue)
        var index = 0
        while index < queue.count {
            let id = queue[index]
            index += 1
            guard var link = stranded[id] else { continue }
            guard let donor = promotedFrom[link.root] else {
                stranded[id] = nil
                continue
            }
            if let row = result.rows[id.pid], row.id == id {
                // Only launchd adopts a live process. Any other parent
                // than the saved one ends this link.
                let owner = result.attribution.owners[id]
                if row.parent != link.parent.pid || (owner != nil && owner != donor && owner != link.root) {
                    stranded[id] = nil
                } else if owner == link.root {
                    // It was only a missed row. Never place the older
                    // record over a reading the tree already took.
                    if let record = link.record, baselines[link.root]?.usage[id] == nil {
                        attach(record, members: [id], to: link.root, scan: result)
                    }
                    stranded[id] = nil
                } else if link.record == nil, owners[id] == donor,
                          !result.samples.contains(where: { $0.tree.root.id == donor }) {
                    // The old owner is gone while the chain is still
                    // broken. Its ledger ends with this poll, so hold the
                    // record until the worker can join its terminal.
                    link.record = detach([id], from: donor, scan: result, holdingFor: link.root)
                    stranded[id] = link
                    // Detaching a parent can expose its measured children.
                    // Visit those too before this donor's history expires.
                    let children = stranded.keys.filter { scheduled.insert($0).inserted }
                    queue += children.sorted { ($0.pid, $0.start) < ($1.pid, $1.start) }
                }
                // Otherwise the chain is not whole yet. Keep waiting.
                continue
            }
            if link.record == nil {
                // Take the record before the old owner's next interval
                // would retire it as unrelated detached work.
                guard owners[id] == donor, baselines[donor]?.trackedIdentities.contains(id) == true else {
                    stranded[id] = nil
                    continue
                }
                link.record = detach([id], from: donor, scan: result, holdingFor: link.root)
                stranded[id] = link
            }
            guard let record = link.record, let start = record.counters?.usage[id]?.startTicks else {
                stranded[id] = nil
                continue
            }
            // A hidden worker that is still alive keeps its record apart.
            // Attaching it now would reserve a wait that may never come.
            if let live = source.usage(id.pid) {
                if live.startTicks == start && !live.exited { continue }
            } else if !source.gone(id.pid) && !source.collected(id.pid, startTicks: start) {
                continue
            }
            if var above = stranded[link.parent], var held = above.record {
                // Its parent is held too. Keep the branch together.
                if let counters = record.counters {
                    if held.counters != nil { held.counters?.join(counters, exited: true) } else { held.counters = counters }
                    if held.counters?.priorParent(of: id) == nil {
                        _ = held.counters?.recordPartial(0, for: id, parent: link.parent)
                    }
                }
                held.moved.formUnion(record.moved)
                held.points.merge(record.points) { _, latest in latest }
                above.record = held
                stranded[link.parent] = above
                stranded[id] = nil
                continue
            }
            guard let sample = result.samples.first(where: { $0.tree.root.id == link.root }) else { continue }
            if baselines[link.root]?.usage[link.parent] != nil {
                attach(record, members: [id], to: link.root, scan: result, links: [id: link.parent])
                stranded[id] = nil
            } else if let first = sample.usage[link.parent], source.collected(id.pid, startTicks: start),
                      let again = source.usage(link.parent.pid), again.startTicks == first.startTicks,
                      again.childUser == first.childUser, again.childSystem == first.childSystem {
                // A parent on its first reading back has no baseline to
                // carry the payment yet. A wait that finished before that
                // reading is already inside it, so nothing is owed. The
                // second read places the wait before the reading.
                stranded[id] = nil
            } else if let counters = record.counters, source.collected(id.pid, startTicks: start),
                      baselines[link.root]?.reserveCollected(id, from: counters, under: link.parent) == true {
                // The terminal is still waiting for that parent. The wait
                // that took this worker reaches it inside the parent's
                // payment, so the measured part is deducted there.
                stranded[id] = nil
            }
        }
    }

    // A recently measured terminal may disappear while the rest of the
    // panel remains accurate. Warn for at most three consecutive samples.
    // A real exit, another owner or a readable replacement ends it at once.
    private mutating func missingTerminalWarning(_ scan: Scan, checks: ServerChecks, gap: Bool) -> Bool {
        guard !gap else { missingTerminals.removeAll(); return false }
        for session in last where session.agent == .claude || session.agent == .codex {
            let id = session.id
            guard scan.rows[id.pid] == nil || checks.unreadableTerminalPaths.contains(id),
                  let prior = baselines[id]?.usage[id], !prior.exited, prior.startTicks > 0 else { continue }
            missingTerminals[id] = MissingTerminal(start: prior.startTicks, agent: session.agent)
        }
        var next: [ProcessID: MissingTerminal] = [:]
        for (id, var prior) in missingTerminals {
            guard prior.misses < 3, scan.attribution.owners[id] == nil,
                  !checks.replacedTerminals.contains(id),
                  !scan.samples.contains(where: { $0.tree.root.id == id }) else { continue }
            if let row = scan.rows[id.pid] ?? source.row(id.pid) {
                guard row.id == id, row.uid == uid, row.terminal, !row.zombie else { continue }
                if scan.rows[id.pid] != nil {
                    guard checks.unreadableTerminalPaths.contains(id) else { continue }
                } else if let path = source.executable(id.pid) {
                    // A direct lookup can recover before the list does.
                    // Reject a different program, without restoring a pet.
                    guard paths.identify(row, parent: nil, executable: { _ in path }) == prior.agent else { continue }
                }
            }
            guard !source.gone(id.pid) else { continue }
            if let live = source.usage(id.pid) {
                guard !live.exited, live.startTicks == prior.start else { continue }
            } else if source.collected(id.pid, startTicks: prior.start) { continue }
            prior.misses += 1
            next[id] = prior
        }
        missingTerminals = next
        return !next.isEmpty
    }

    mutating func poll(capacity: Capacity = .current, woke: Bool = false, inspecting: ProcessID? = nil) -> Snapshot {
        // Process start times use the absolute clock. A sparkle's deadline
        // must also include time asleep, without changing CPU accounting.
        poll(capacity: capacity, woke: woke, inspecting: inspecting,
             activityTime: mach_continuous_time(), clock: mach_absolute_time)
    }

    mutating func poll(capacity: Capacity = .current, woke: Bool = false, inspecting: ProcessID? = nil,
                       activityTime: UInt64? = nil, clock: () -> UInt64) -> Snapshot {
        let now = clock()
        let seconds = Double(activityTime ?? now) * MachClock.secondsPerTick
        let elapsed = lastTick.map { now > $0 ? Double(now - $0) * MachClock.secondsPerTick : 0 }
        let gap = woke || (elapsed.map { $0 > 3 || $0 <= 0 } ?? false)
        // The empty panel deliberately sleeps for five seconds. This exception
        // is for identity checks only. CPU rates still reset on a long gap.
        let scheduledRetry = scheduledDelay > 1 && elapsed.map {
            $0 >= Double(scheduledDelay) - 0.5 && $0 <= Double(scheduledDelay) + 2
        } == true
        if woke || (gap && !scheduledRetry) {
            missingOrigins.removeAll()
            terminalRetry = nil
            terminalLinks = terminalLinks.filter { !$0.value.missedPath }
            // Discard any possibility of resuming a measurement across a
            // gap. A known, unresolved worker still makes coverage partial.
            for i in interruptedServers.indices {
                if interruptedServers[i].awaitingMissingRow {
                    // If the server returns now, normal discovery wins.
                    // A second missed identity can still justify a warning.
                    interruptedServers[i].makeAdvisory()
                } else {
                    interruptedServers[i].checksRemaining = 0
                }
            }
            closedJobs = closedJobs.filter { $0.value.state != .checking }
        }
        scheduledDelay = 1
        lastTick = now
        busy.removeAll()
        let priorLaunches = launchChecks
        launchChecks.removeAll()
        if gap { confirmedMarkers.removeAll() }
        // A retry for a worker or another pet must not erase contradictory
        // server evidence observed during the first walk of this poll.
        var checks = ServerChecks(launches: verifiedStandalone)
        var result = scan(now: now, gap: gap, checks: &checks, clock: clock)
        if result == nil || result?.inconsistent == true {
            result = scan(now: now, gap: gap, retry: true, checks: &checks, clock: clock)
        }
        guard let result else {
            missingOrigins.removeAll()
            missingTerminals.removeAll()
            terminalRetry = nil
            terminalLinks = terminalLinks.filter { !$0.value.missedPath }
            // A failed list can't verify a worker. Charge the attempt, but
            // keep an existing warning until there is evidence of an exit.
            interruptedServers = interruptedServers.compactMap { hold in
                guard !hold.awaitingMissingRow, !checks.closed.contains(hold.id),
                      !checks.denied.contains(hold.id) || checks.unreadable.contains(hold.id) else { return nil }
                var next = hold
                next.consumeAttempt()
                return next
            }
            verifiedStandalone = checks.launches.subtracting(checks.denied)
            for id in checks.closed { confirmedMarkers[id] = nil }
            for id in baselines.keys {
                baselines[id]?.interrupt()
            }
            let observations = last.filter { !checks.closed.contains($0.id) }.map {
                Observation(id: $0.id, agent: $0.agent, folder: nil,
                            readings: Readings(ramBytes: nil, cpuPercent: nil, partialRAM: true,
                                               partialCPU: true, issues: [.scan]),
                            confirmedCPU: 0, processes: [], suffixOnly: $0.suffixOnly)
            }
            last = roster.update(observations, at: seconds, woke: woke)
            let snapshot = Snapshot(capacity: capacity, sessions: last, scanFailed: true,
                                    pendingHandoff: !interruptedServers.isEmpty)
            scheduledDelay = snapshot.pollSeconds
            return snapshot
        }

        let interruptedTerminals = updateTerminalLinks(result)
        let recovered = recoverWorkers(result, checks: checks, gap: gap)
        var escaped = Set<ProcessID>()
        let orphans = result.attribution.leftBehind
        var measuredOrphans: [Int32: (ProcessRow, UInt64)] = [:]
        var left = LeftBehind(count: orphans.count, processes: orphans.compactMap { row in
            let usage = source.usage(row.id.pid)
            let observed = source.row(row.id.pid)
            if row.parent == 1, !row.zombie, row.uid == uid,
               (observed ?? source.row(row.id.pid)) == row {
                escaped.insert(row.id)
            }
            guard observed == row, let usage else { return nil }
            if !terminalLinks.isEmpty, !row.terminal, !row.zombie, row.uid == uid,
               !result.attribution.groupMatches.contains(row.id), usage.startTicks > 0, !usage.exited {
                measuredOrphans[row.id.pid] = (row, usage.startTicks)
            }
            return ProcessLine(name: row.name, pid: row.id.pid, ramBytes: usage.footprint,
                               start: row.id.start, detached: true)
        })
        linkOrphanChildren(measuredOrphans, owners: result.attribution.owners)
        left.count += recovered.leftBehind.count
        left.processes += recovered.leftBehind.processes
        // Still-owned workers and service roots can also move to launchd.
        // Limit the extra identity check to previously attached processes.
        for row in result.rows.values where row.parent == 1 && !row.zombie && row.uid == uid {
            let owner = owners[row.id]
            guard knownServers.contains(row.id) ||
                    owner.flatMap({ baselines[$0]?.priorParent(of: row.id) }) != nil ||
                    owner.flatMap({ workerPoints[$0]?[row.id]?.parent }) != nil,
                  !escaped.contains(row.id), source.row(row.id.pid) == row else { continue }
            escaped.insert(row.id)
        }
        recordEscapes(escaped)
        knownServers = Set(result.attribution.trees.compactMap { $0.agent == .codexShared ? $0.root.id : nil })
        let promotions = result.attribution.promotions
        // Splitting a root and folding a measured subtree into a new
        // ancestor both require moving payments before calculating deltas.
        for tree in result.samples {
            let root = tree.tree.root.id
            if let prior = promotions[root] {
                transfer(tree, from: prior, joining: false, scan: result)
            } else if tree.tree.agent == .codexShared, baselines[root] == nil {
                let owner = launcher(of: root)
                if !gap, let start = registrationStart(tree, launcher: owner, scan: result) {
                    baselines[root] = Counters(time: start, usage: [:])
                }
                if let owner { transfer(tree, from: owner, joining: false, scan: result) }
            }
            for prior in result.attribution.absorbed[root] ?? [] {
                transfer(tree, from: prior, joining: true, scan: result)
            }
        }
        // Every promotion above has its baseline before a late member moves.
        for (root, owner) in promotions { promotedFrom[root] = owner }
        for (root, late) in result.attribution.rejoined {
            // A record already held apart joins on its own.
            let held = late.members.filter { stranded[$0]?.record != nil }
            for id in held {
                if let record = stranded[id]?.record, baselines[root]?.usage[id] == nil {
                    attach(record, members: [id], to: root, scan: result)
                }
            }
            let members = returningBranch(late.members.subtracting(held), from: late.owner, to: root, in: result)
            if !members.isEmpty {
                let branch = detach(members, from: late.owner, scan: result, holdingFor: root)
                attach(branch, members: members, to: root, scan: result)
            }
            for id in late.members { stranded[id] = nil }
        }
        settleStranded(result)
        var next: [ProcessID: Counters] = [:]
        var markers: [ProcessID: Marker] = [:]
        var nextClaudeSources: [ProcessID: ProcessID] = [:]
        verifiedStandalone = result.survivingStandalone
        var membership: [ProcessID: Set<ProcessID>] = [:]
        var retainedOwners = result.attribution.owners
        var nextMissing: [ProcessID: MissingOrigin] = [:]
        var observations: [Observation] = []
        var server: ServerLoad?
        var unresolvedWorkers = recovered.incomplete
        // A held record belongs to a worker this tree cannot read yet.
        for link in stranded.values where link.record != nil { unresolvedWorkers.insert(link.root) }
        var measured: [(TreeSample, TreeSample.Measurement)] = []
        for var sample in result.samples {
            let id = sample.tree.root.id
            if let workers = recovered.verified[id] {
                for (worker, usage) in workers {
                    sample.tree.members.append(worker)
                    sample.tree.detached.insert(worker.id)
                    sample.usage[worker.id] = usage
                    retainedOwners[worker.id] = id
                }
            }
            let members = Set(sample.tree.members.map(\.id))
            if result.attribution.absorbed[id] != nil {
                sample.newAtHandoff = baselines[id]?.enclose(sample, checkpoints: workerPoints[id] ?? [:]) ?? []
            }
            membership[id] = members
            // Both the list and direct identity check can miss a parent
            // while its previously measured worker still names that PID.
            // A detached baseline here would repay the worker at wait.
            // Carry only the existing payment edge, never a new owner.
            if !sample.tree.detached.isEmpty, let previous = baselines[id] {
                for row in sample.tree.members where row.parent > 1 &&
                    sample.tree.detached.contains(row.id) && sample.usage[row.id] != nil {
                    let prior = workerPoints[id]?[row.id].map(\.parent) ?? previous.priorParent(of: row.id)
                    guard let parent = prior, parent.pid == row.parent, !sample.collected.contains(parent) else { continue }
                    if let listed = result.rows[row.parent] {
                        // The parent can be back on the list while its own
                        // launcher is missing. A direct-only reading must
                        // not erase the child's verified payment edge.
                        guard previous.interrupted, listed.id == parent, !members.contains(parent),
                              listed.uid == uid, !listed.zombie, result.attribution.owners[parent] == nil,
                              let start = previous.knownStart(of: parent), start > 0,
                              let live = source.usage(parent.pid), live.startTicks == start,
                              !live.exited, source.row(parent.pid) == listed else { continue }
                    }
                    sample.issues.insert(.changed)
                    sample.retainedParents[row.id] = parent
                }
            }
            // A missed list entry is not an exit. Otherwise a worker which
            // reappears next poll could leave two transfers for one lifetime.
            var tracked = previousMembers[id] ?? []
            if let baseline = baselines[id], baseline.interrupted { tracked.formUnion(baseline.usage.keys) }
            if let points = workerPoints[id] { tracked.formUnion(points.keys) }
            for missing in tracked.subtracting(members) {
                if knownServers.contains(missing) ||
                    result.attribution.owners[missing].map({ $0 != id && knownServers.contains($0) }) == true {
                    // Do not bill the launcher for a tree now measured separately.
                    workerPoints[id]?.removeValue(forKey: missing)
                    continue
                }
                guard let row = result.rows[missing.pid] ?? source.row(missing.pid) else {
                    // The list and identity lookup can both miss a live worker.
                    // Remember only to check membership again. The unverified
                    // row supplies no ownership, activity or memory reading.
                    guard !sample.collected.contains(missing), sample.exits[missing] == nil,
                          !source.gone(missing.pid) else { continue }
                    if let current = source.usage(missing.pid) {
                        guard !current.exited else { continue }
                        // Keep only a lifetime and the kind of link. Even
                        // an idle worker can reappear with a real terminal.
                        // On a third miss remember prior nesting solely for
                        // a fresh group match under the same owner below.
                        // This cannot assign a returning terminal directly.
                        if var origin = missingOrigins[missing], origin.owner == id,
                           origin.start == current.startTicks, origin.misses < (origin.estimated ? 2 : 3) {
                            origin.misses += 1
                            nextMissing[missing] = origin
                        } else if owners[missing] == id, current.startTicks > 0,
                                  priorWorker(missing, root: id)?.usage.startTicks == current.startTicks {
                            nextMissing[missing] = MissingOrigin(owner: id, start: current.startTicks,
                                                               estimated: groupMatches.contains(missing),
                                                               provisional: pendingTerminals.contains(missing))
                        }
                        if let prior = priorWorker(missing, root: id) {
                            guard current.startTicks == prior.usage.startTicks else { continue }
                            // Without a kernel exit field an old record can
                            // outlive the worker. Require new attached work.
                            if current.exitTicks == nil,
                               prior.parent == nil || current.ticks == prior.usage.ticks { continue }
                        }
                    } else if var origin = missingOrigins[missing], origin.owner == id,
                              origin.misses < (origin.estimated ? 2 : 3) {
                        // The counter can miss a reading as well. The record
                        // charges nothing, and a return must still verify
                        // the same lifetime before it restores anything.
                        origin.misses += 1
                        nextMissing[missing] = origin
                    } else if owners[missing] == id, !groupMatches.contains(missing),
                              let prior = priorWorker(missing, root: id), prior.parent != nil,
                              prior.usage.startTicks > 0, !prior.usage.exited {
                        // The first missing row can also lack counters. Keep
                        // only the last verified physical classification.
                        // Reuse still requires a matching live start time.
                        nextMissing[missing] = MissingOrigin(owner: id, start: prior.usage.startTicks,
                            estimated: false, provisional: pendingTerminals.contains(missing))
                    }
                    unresolvedWorkers.insert(id)
                    membership[id, default: []].insert(missing)
                    continue
                }
                guard row.id == missing, row.uid == uid else { continue }
                sample.issues.insert(.changed)
                // A fresh physical assignment in this same scan supersedes
                // the old tree's missing-member check.
                if let current = result.attribution.owners[missing], current != id,
                   !result.attribution.groupMatches.contains(missing) { continue }
                // If a provisional child actually opened a terminal while
                // its counters were unreadable, do not reclaim that root
                // via the host's old interrupted membership on the next scan.
                if row.terminal, let origin = missingOrigins[missing], origin.owner == id,
                   origin.provisional, !origin.estimated,
                   result.samples.contains(where: { $0.tree.root.id == missing && $0.usage[missing] == nil &&
                       ($0.tree.agent == .claude || $0.tree.agent == .codex) }) { continue }
                membership[id, default: []].insert(missing)
                retainedOwners[missing] = id
                if let prior = priorWorker(missing, root: id) {
                    refreshWorker(row, root: id, prior: prior)
                }
            }
            if let separate = baselines[id]?.separate, !separate.isEmpty {
                for child in separate.keys where sample.collected.contains(child) || sample.exits[child] != nil {
                    let points = workerPoints[child]
                    let earlier = baselines[child]
                    let source = self.source, uid = self.uid
                    if let earlier {
                        baselines[id]?.separate[child]?.includeCheckpoints(in: earlier, root: child, points: points ?? [:])
                    }
                    baselines[id]?.separate[child]?.excludeSurvivors { member in
                        if let point = points?[member], point.parent == nil { return true }
                        guard let live = result.rows[member.pid] ?? source.row(member.pid) else { return false }
                        return live.id == member && live.uid == uid
                    }
                    if let earlier {
                        baselines[id]?.separate[child]?.checkLastWorkers(in: earlier, root: child, points: points ?? [:])
                    }
                }
            }
            if baselines[id]?.interrupted == true, workerPoints[id] != nil, !sample.collected.isEmpty {
                baselines[id]?.retireCollectedLeaves(sample.collected, live: sample.usage,
                                                     links: sample.verifiedLinks,
                                                     points: &workerPoints[id, default: [:]])
            }
            // As on a promotion, the returning terminal starts a fresh
            // baseline, while its already verified peers still have rates.
            let rejoined = !missingOrigins.isEmpty && sample.tree.members.contains {
                guard $0.terminal, $0.parent > 1, let origin = missingOrigins[$0.id],
                      origin.owner == id, origin.canRestoreTerminal, !origin.provisional, !origin.estimated,
                      sample.usage[$0.id]?.startTicks == origin.start,
                      let launcher = result.rows[$0.parent]?.id else { return false }
                return baselines[id]?.outstanding[launcher]?[$0.id]?.startTicks == origin.start
            }
            // A missing executable path can bring a previously separate
            // terminal back under its detached launcher for one scan.
            // Its baseline resets. Keep the host's own measured work.
            let returningTerminal = baselines[id]?.separate.isEmpty == false && sample.tree.members.contains {
                guard $0.terminal, $0.parent > 1, sample.tree.detached.contains($0.id),
                      let prior = baselines[id]?.separate[$0.id], !prior.ambiguous,
                      let start = prior.startTicks, start > 0, sample.usage[$0.id]?.startTicks == start,
                      result.rows[$0.parent]?.id == prior.parent else { return false }
                return true
            }
            let measurement = sample.measure(
                previous: baselines[id], cpus: capacity.activeLogicalCPUs, reset: gap || recovered.verified[id] != nil,
                workers: workerPoints[id] ?? [:], promoted: promotions[id] != nil || rejoined || returningTerminal)
            if measurement.issues.contains(.directOnly), measurement.counters?.interrupted == true {
                // A directly measured worker may exit before recovery. Carry
                // its last verified point into reconciliation so a later wait
                // cannot charge the partial interval a second time.
                for member in sample.tree.members where member.id != id {
                    guard let usage = sample.usage[member.id] else { continue }
                    let parent = result.rows[member.parent]?.id
                    let link = parent.flatMap { members.contains($0) && $0.start <= member.id.start ? $0 : nil }
                    workerPoints[id, default: [:]][member.id] = WorkerPoint(
                        parent: link ?? sample.retainedParents[member.id], usage: usage)
                }
            }
            measured.append((sample, measurement))
        }
        let policy = PollCPU(measured.compactMap { $0.1.interval }, cpus: capacity.activeLogicalCPUs)
        for (sample, measurement) in measured {
            let id = sample.tree.root.id
            let (measuredReadings, sampledLines, counters, confirmed) = measurement.resolve(policy)
            var readings = measuredReadings
            // Flag the display separately from the CPU payment ledger. A late
            // collection alone says nothing about the current RAM coverage.
            if unresolvedWorkers.contains(id) {
                readings.partialRAM = true
                readings.partialCPU = true
                readings.issues.insert(.missingWorker)
            }
            var lines = sampledLines
            if inspecting == id || (sample.tree.agent == .codexShared && inspecting != nil) {
                for i in lines.indices {
                    let folder = source.folder(lines[i].pid)
                    if let row = source.row(lines[i].pid), row.uid == uid, row.id.start == lines[i].start {
                        lines[i].folder = folder
                        lines[i].folderLookupFailed = folder == nil
                    }
                }
            }
            next[id] = counters
            let churn = previousMembers[id].map { $0 != membership[id] } ?? false
            if !gap, !readings.partialCPU, measurement.interval != nil,
               sample.tree.agent == .claude || sample.tree.agent == .codex,
               let previous = baselines[id], let counters {
                if churn {
                    next[id]?.rememberNewHelpers(root: id, since: previous, workers: workerPoints[id] ?? [:])
                    if (readings.observedCPU ?? 0) >= 2, counters.parents.contains(where: { worker, helper in
                        counters.parents[helper] == id && previous.usage[helper] == nil &&
                        previous.usage[worker] == nil && counters.usage[worker]?.exited == false &&
                        counters.usage[helper]?.exited == false
                    }) {
                        launchChecks.insert(id)
                    }
                } else if priorLaunches.contains(id) {
                    // The worker can settle just before the helper cancels
                    // it and collects a sibling. One more round can observe
                    // that wait. This never changes the activity thresholds.
                    busy.insert(id)
                }
            }
            if counters != nil && ((readings.cpuPercent ?? 0) >= 2 || churn || readings.issues.contains(.changed)) { busy.insert(id) }
            if sample.tree.agent == .codexShared || sample.tree.agent.isGroupedServer {
                serverHelpers.mark(&lines, server: id, source: source)
            }
            if sample.tree.agent == .codexShared {
                let load = ServerLoad(id: id, readings: readings, processes: lines, confirmedCPU: confirmed)
                server = server?.including(load) ?? load
                continue
            }
            let threads = result.threadCounts[id]
            if sample.tree.agent.requiresMarker && !sample.issues.contains(.changed) {
                markers[id] = threads == nil ? confirmedMarkers[id] : (sample.tree.agent, now, result.serverOrigins[id]?.host)
                if sample.tree.agent == .codexStandalone, threads != nil, sample.tree.root.parent != 1,
                   sample.usage[id] != nil || sample.verifiedLinks.contains(id) {
                    verifiedStandalone.insert(id)
                }
            }
            let needsName = previousMembers[id] == nil || promotions[id] != nil
            let folder = !sample.tree.agent.isGroupedServer && needsName ? source.folder(id.pid) : nil
            let evidence = sample.tree.claude.flatMap { candidate -> ClaudeEvidence? in
                guard !sample.issues.contains(.changed) else { return nil }
                // Only lend a name and activity after the same child has
                // passed the post-read identity check in this scan.
                guard candidate.source == id || sample.usage[candidate.source] != nil ||
                        sample.verifiedLinks.contains(candidate.source) else { return nil }
                return candidate
            }
            let claude = evidence?.session
            let keepName = sample.tree.agent == .claude && evidence == nil && claudeSources[id] == id
            if let evidence {
                nextClaudeSources[id] = evidence.source
                if let path = evidence.executable { providerPaths[evidence.source] = path }
            } else if keepName {
                nextClaudeSources[id] = id
            } else if let old = claudeSources[id], old != id, sample.tree.claude?.source == old,
                      let provider = sample.tree.members.first(where: { $0.id == old }) {
                // A listed attachment can survive one inconclusive identity
                // check. A contradiction immediately retires it. The next
                // scan must prove the branch again before using its signals.
                let hold = !gap && last.contains {
                    $0.id == id && $0.readings.issues.isDisjoint(with: [.changed, .unlisted, .launcher, .scan])
                }
                func attached(_ row: ProcessRow) -> Bool {
                    if let current = source.row(row.id.pid) { return current == row }
                    return hold && !source.gone(row.id.pid)
                }
                if attached(sample.tree.root), attached(provider) { nextClaudeSources[id] = old }
            }
            if claude?.working == true && counters?.interrupted == false { busy.insert(id) }
            // The server may retain several markers after every command ends.
            // Keep the label stable and explain the count in the inspector.
            let desktopName = sample.tree.agent.isGroupedServer ? sample.tree.agent.fallback : nil
            observations.append(Observation(id: id, agent: sample.tree.agent, folder: folder,
                readings: readings, confirmedCPU: confirmed, processes: lines, sessionName: desktopName ?? claude?.name,
                nameUnavailable: keepName,
                working: claude?.working == true, desktopThreads: desktopName == nil ? nil : threads,
                suffixOnly: sample.tree.suffixOnly,
                acceptsWorkers: sample.usage[id] != nil || !sample.issues.contains(.changed)))
        }
        // A worker between owners can still name its old parent. Keep
        // this distinct from an exited worker or a real detachment.
        let pendingOwners = Set(orphans.compactMap { row -> ProcessID? in
            guard row.parent > 1, let owner = retainedOwners[row.id], membership[owner] == nil,
                  let parent = baselines[owner]?.priorParent(of: row.id), parent.pid == row.parent,
                  result.rows[row.parent].map({ $0.id == parent }) ?? true else { return nil }
            return owner
        })
        let missingTerminal = missingTerminalWarning(result, checks: checks, gap: gap)
        // A live parent can collect an already measured worker far later.
        // Reconcile across a client/marker gap, but never display a gap rate
        // or preserve a balance across PID reuse or exit.
        for (id, var prior) in baselines where membership[id] == nil {
            // The old owner may have paid for children that are still live.
            // A verified row can bridge a missed usage read. Without a
            // row, hold only a pending branch and reject any indication
            // of exit or replacement. This never transfers ownership.
            // Attribution rechecks the full path before any later handoff.
            guard let previous = prior.usage[id], !previous.exited else { continue }
            let listed = result.rows[id.pid] ?? source.row(id.pid)
            if let listed {
                guard listed.id == id, listed.uid == uid, !listed.zombie else { continue }
            } else if !pendingOwners.contains(id) { continue }
            let current = source.usage(id.pid)
            if let current {
                guard !current.exited, current.startTicks == previous.startTicks else { continue }
            }
            let after = source.row(id.pid)
            if let after {
                guard after.id == id, after.uid == uid, !after.zombie,
                      listed == nil || listed == after else { continue }
            }
            if listed == nil || after == nil {
                guard pendingOwners.contains(id), previous.startTicks > 0,
                      current != nil || !source.gone(id.pid) else { continue }
            }
            prior.interrupt()
            next[id] = prior
        }
        // Save a verified physical edge independently of logical billing.
        // A move to launchd, a different owner or PID reuse breaks the edge.
        for id in next.keys {
            guard let separate = next[id]?.separate, !separate.isEmpty else { continue }
            let credits = separate.filter { child, credit in
                guard let row = result.rows[child.pid], row.id == child else { return true }
                return row.parent == credit.parent.pid && result.rows[row.parent]?.id == credit.parent
            }
            next[id]?.separate = credits
        }
        // Propagate from leaves to roots. Neither start times nor PIDs order
        // nested services reliably. Visit each verified edge at most once.
        var edges: [ProcessID: (owner: ProcessID, parent: ProcessID)] = [:]
        var children: [ProcessID: Int] = [:]
        for (sample, _) in measured {
            let row = sample.tree.root
            guard let parent = result.rows[row.parent]?.id, parent.start <= row.id.start,
                  let owner = result.attribution.owners[parent] ?? (next[parent] == nil ? nil : parent),
                  owner != row.id, next[owner]?.knownStart(of: parent) != nil,
                  next[row.id] != nil, sample.usage[row.id] != nil || source.row(row.id.pid) == row else { continue }
            edges[row.id] = (owner, parent)
            children[owner, default: 0] += 1
        }
        var ready = edges.keys.filter { children[$0] == nil }
        while let id = ready.popLast() {
            guard let edge = edges[id] else { continue }
            if let credit = next[id]?.childCredit(root: id, parent: edge.parent) {
                next[edge.owner]?.separate[id] = credit
            }
            children[edge.owner, default: 0] -= 1
            if children[edge.owner] == 0 && edges[edge.owner] != nil { ready.append(edge.owner) }
        }
        let shared = server?.distribute(to: &observations, directories: result.directories)
        let recoveredEscapes = updateWorkerClients(&observations, result: result, shared: shared)
        // Omitted bytes affect the aggregate, not an independent pet's cue.
        let bridged = bridgeTerminalPaths(interruptedTerminals, baselines: next)
        // Only a visible subtotal needs the additional terminal warning.
        // An empty panel follows the existing handoff and retry rules.
        let pendingHandoff = (missingTerminal && !observations.isEmpty) || bridged ||
            recovered.incomplete.contains { membership[$0] == nil } ||
            closedJobs.values.contains { $0.state != .confirmed } ||
            pendingOwners.contains { next[$0] != nil } ||
            result.serverOrigins.keys.contains { result.threadCounts[$0] == nil }
        previousMembers = membership
        confirmedMarkers = markers
        claudeSources = nextClaudeSources
        providerPaths = providerPaths.filter { id, _ in
            guard let row = result.rows[id.pid] ?? source.row(id.pid) else { return !source.gone(id.pid) }
            return row.id == id && row.uid == uid && !row.zombie
        }
        // Once the old server exits there is no sample for it to report
        // missing members. A surviving child can still be in Left Behind
        // when its previously estimated parent returns as a real terminal.
        let absentParents = Set(orphans.lazy.map(\.parent).filter { $0 > 1 && result.rows[$0] == nil })
        for id in groupMatches where absentParents.contains(id.pid) && retainedOwners[id] == nil {
            guard let owner = owners[id], membership[owner] == nil,
                  let live = source.usage(id.pid), live.startTicks > 0, !live.exited,
                  priorWorker(id, root: owner).map({ $0.usage.startTicks == live.startTicks }) ?? true else { continue }
            nextMissing[id] = MissingOrigin(owner: owner, start: live.startTicks, estimated: true,
                                            provisional: pendingTerminals.contains(id))
        }
        for (id, var origin) in missingOrigins where origin.estimated && origin.misses < 2 &&
            membership[origin.owner] == nil && absentParents.contains(id.pid) && retainedOwners[id] == nil {
            guard let live = source.usage(id.pid), !live.exited, live.startTicks == origin.start else { continue }
            origin.misses += 1
            nextMissing[id] = origin
        }
        groupMatches = result.attribution.groupMatches.union(groupMatches.filter {
            retainedOwners[$0] != nil && result.rows[$0.pid] == nil
        })
        // For an ordinary worker, let discovery decide ownership first.
        // Only if the same tree independently measured it again can we
        // restore the distinction between prior nesting and a group guess.
        for (id, origin) in missingOrigins where !origin.estimated && groupMatches.contains(id) {
            guard retainedOwners[id] == origin.owner,
                  let sample = result.samples.first(where: { $0.tree.root.id == origin.owner }),
                  sample.usage[id]?.startTicks == origin.start else { continue }
            groupMatches.remove(id)
        }
        disputedLeaders = result.attribution.disputedLeaders.union(disputedLeaders.filter { id in
            if let row = result.rows[id.pid] ?? source.row(id.pid) {
                return row.id == id && row.uid == uid && !row.zombie
            }
            return !source.gone(id.pid)
        })
        // An owner may exit before its detached launcher starts a client.
        // Keep the provisional identity through Left Behind, but never
        // across an ownership change, PID reuse or a successful promotion.
        pendingTerminals = pendingTerminals.filter {
            retainedOwners[$0] != nil && retainedOwners[$0] == owners[$0]
        }
        // A missed row ends the provisional identity along with its owner.
        // Once this scan has verified the same lifetime under the same
        // owner, the earlier classification stands in both directions. A
        // worker born after its launcher detached keeps its eligibility.
        // One already measured as nested is not new when it is found again
        // under that launcher. The terminal, executable and identity
        // checks for promotion are unchanged.
        var newChildren = result.attribution.newDetachedChildren
        for (id, origin) in missingOrigins where retainedOwners[id] == origin.owner &&
            (origin.provisional || newChildren.contains(id)) {
            guard let row = result.rows[id.pid], row.id == id, row.uid == uid, !row.zombie,
                  let live = result.samples.first(where: { $0.tree.root.id == origin.owner })?.usage[id]
                    ?? source.usage(id.pid),
                  live.startTicks == origin.start, !live.exited, source.row(id.pid) == row else { continue }
            if origin.provisional { pendingTerminals.insert(id) } else { newChildren.remove(id) }
        }
        pendingTerminals.formUnion(newChildren)
        // Keep launcher provenance only while one of its exact process
        // identities survives. A newly verified root replaces that evidence.
        fallbackOwners.formIntersection(retainedOwners.values)
        for tree in result.attribution.trees {
            if tree.suffixOnly { fallbackOwners.insert(tree.root.id) }
            else { fallbackOwners.remove(tree.root.id) }
        }
        let waiting = stranded
        // Remember the split while both sessions are on the roster, and
        // after the old owner leaves for as long as a worker of that
        // terminal is still attributed to it.
        promotedFrom = promotedFrom.filter { root, donor in
            membership[root] != nil && (membership[donor] != nil || waiting.values.contains { $0.root == root } ||
                retainedOwners.values.contains(donor))
        }
        stranded = waiting.filter { id, link in
            guard let donor = promotedFrom[link.root] else { return false }
            // Without a held record the old owner must still measure it.
            guard link.record != nil else { return retainedOwners[id] == donor }
            // A held record waits only while its parent could still
            // collect it: tracked by the tree, or held itself.
            return membership[link.root]?.contains(link.parent) == true || waiting[link.parent] != nil
        }
        missingOrigins = nextMissing
        owners = retainedOwners
        serverHelpers.retain(owners: owners)
        // An interrupted baseline still needs its verified checkpoints,
        // including any changes of parent, until it can be reconciled.
        workerPoints = workerPoints.filter { next[$0.key]?.interrupted == true }
        baselines = next
        recordEscapes(recoveredEscapes)
        last = roster.update(observations, at: seconds, woke: woke, serverOrigins: result.serverOrigins)
        let retryTerminal = scheduleTerminalRetry(result, bridged: bridged, empty: last.isEmpty && left.count == 0)
        let snapshot = Snapshot(capacity: capacity, sessions: last, leftBehind: left, sharedCodex: shared,
                                pendingHandoff: pendingHandoff, serverOrigins: result.serverOrigins, peers: result.peers,
                                retryTerminal: retryTerminal)
        scheduledDelay = snapshot.pollSeconds
        return snapshot
    }

    // Remember identity only. Never restore old bytes or infer an idle worker
    // from a missing row, missing directory or interrupted registration.
    private mutating func updateWorkerClients(_ observations: inout [Observation], result: Scan,
                                              shared: ServerLoad?) -> Set<ProcessID> {
        var escaped = Set<ProcessID>()
        var current: [ProcessID: ProcessID] = [:]
        var clients: [ProcessID: Int] = [:]
        for (index, session) in observations.enumerated() where session.agent == .codex {
            clients[session.id] = index
            for line in session.processes where line.viaServer == true {
                if let start = line.start { current[ProcessID(pid: line.pid, start: start)] = session.id }
            }
        }
        var sharedLines: [ProcessID: ProcessLine]?
        for (id, client) in workerClients where current[id] == nil {
            guard let index = clients[client] else { continue }
            if let row = result.rows[id.pid] ?? source.row(id.pid) {
                guard row.id == id, row.uid == uid, !row.zombie else { continue }
                if result.rows[id.pid] == nil && row.parent == 1 { escaped.insert(id) }
            } else if source.gone(id.pid) { continue }
            if let path = result.directories[id], let folder = result.directories[client],
               !ServerLoad.couldBelong(path, to: folder),
               result.samples.contains(where: { $0.usage[id] != nil }) { continue }
            if sharedLines == nil {
                sharedLines = [:]
                for line in shared?.processes ?? [] {
                    if let start = line.start { sharedLines?[ProcessID(pid: line.pid, start: start)] = line }
                }
            }
            if let line = sharedLines?[id] {
                guard line.serverHelper != true, id != shared?.id else { continue }
                current[id] = client
                observations[index].readings.issues.insert(.unmatched)
                continue
            }
            current[id] = client
            observations[index].readings.partialRAM = true
            observations[index].readings.partialCPU = true
            observations[index].readings.issues.insert(.changed)
        }
        workerClients = current
        return escaped
    }
}

// Losing the server path can release its connected children. If the server
// itself then goes missing, an exiting shell can leave no edge to rediscover.
// Keep identities outside the ownership and CPU ledgers during that gap.
private extension Sampler {
    struct InterruptedServer {
        struct Worker {
            enum Status { case unverified, checked, warningOnly }
            let start: UInt64
            var parent: ProcessID?
            var name: String?
            var group: Int32?
            var status = Status.unverified
        }
        let id: ProcessID
        let host: ProcessID
        let start: UInt64
        var awaitingMissingRow = true
        // Two positive reads, with room for one inconclusive reading.
        // Later observations can clear a warning but cannot revive the link.
        var checksRemaining = 3
        // A weak first observation may warn but cannot block ordinary
        // attribution or supply a positive verification.
        private(set) var advisory = false
        var workers: [ProcessID: Worker] = [:]

        mutating func makeAdvisory() {
            advisory = true
            checksRemaining = 0
        }

        mutating func consumeAttempt() {
            if checksRemaining > 0 { checksRemaining -= 1 }
        }
    }

    struct Recovery {
        var verified: [ProcessID: [(ProcessRow, Usage)]] = [:]
        var incomplete = Set<ProcessID>()
        var leftBehind = LeftBehind()
    }

    // A closed thread or departed terminal cannot supply a current owner.
    // Keep its worker out of group estimates until the lifetime is resolved.
    struct ClosedJob {
        enum State { case checking, awaitingSurvivor, confirmed, warningOnly }
        let server: ProcessID
        var proof: InterruptedServer.Worker
        var attempts = 2
        var checked = false
        var state = State.checking
    }

    private mutating func updateTerminalLinks(_ scan: Scan) -> [ProcessID: [TerminalLink]] {
        // Listed jobs, including ordinary Left Behind entries, still use
        // the normal tree walk. A fresh physical owner always wins.
        var next: [ProcessID: TerminalLink] = [:]
        var interrupted: [ProcessID: [TerminalLink]] = [:]
        var departed: [ProcessID: Bool] = [:]
        for (id, var link) in terminalLinks {
            if let owner = scan.attribution.owners[id] {
                if owner == link.owner && !link.missedPath { next[id] = link }
                continue
            }
            if let row = scan.rows[id.pid] {
                guard row.id == id, row.uid == uid, !row.zombie,
                      !scan.attribution.trees.contains(where: { $0.root.id == id }) else { continue }
            }
            // A later birth at the same PID proves the old terminal exited.
            // An absent row alone cannot establish this. Check once per root.
            let owner = scan.rows[link.owner.pid]
            let exited = departed[link.owner] ?? (owner.map {
                $0.id.start > link.owner.start || ($0.id == link.owner && $0.zombie)
            } ?? source.gone(link.owner.pid))
            departed[link.owner] = exited
            if !exited {
                guard !link.missedPath else { continue }
                // A worker miss can precede the terminal exit by a poll.
                // Ordinary membership checks still handle the live tree.
                if scan.rows[id.pid] == nil, !source.gone(id.pid),
                   !source.collected(id.pid, startTicks: link.start) { next[id] = link }
                // Reuse discovery's path result. Wait for the terminal's
                // lifetime check before retaining any of its children.
                if scan.missingTerminalPaths.contains(link.owner), owner == link.root,
                   let parent = scan.rows[link.row.parent], parent.id == (link.helper ?? link.owner),
                   scan.rows[id.pid] == link.row {
                    link.missedPath = true
                    interrupted[parent.id, default: []].append(link)
                }
                continue
            }
            let proof = InterruptedServer.Worker(start: link.start, parent: link.helper,
                                                 name: link.row.name, group: link.row.group)
            closedJobs[id] = ClosedJob(server: link.owner, proof: proof, checked: true, state: .awaitingSurvivor)
        }
        for sample in scan.samples where sample.tree.agent == .claude || sample.tree.agent == .codex {
            guard sample.tree.root.terminal else { continue }
            let owner = sample.tree.root.id
            for row in sample.tree.members.dropFirst() where !row.terminal && !row.zombie &&
                !scan.attribution.groupMatches.contains(row.id) {
                guard let usage = sample.usage[row.id], usage.startTicks > 0, !usage.exited else { continue }
                var helper: ProcessID?
                if row.parent != owner.pid && row.parent != 1 {
                    guard let parent = scan.rows[row.parent], parent.uid == uid, !parent.zombie,
                          parent.id.start <= row.id.start, scan.attribution.owners[parent.id] == owner,
                          !scan.attribution.groupMatches.contains(parent.id),
                          let live = sample.usage[parent.id], live.startTicks > 0, !live.exited else { continue }
                    helper = parent.id
                }
                next[row.id] = TerminalLink(root: sample.tree.root, helper: helper, row: row, start: usage.startTicks)
            }
        }
        terminalLinks = next
        return interrupted
    }

    // Use the fresh measurements already made for Left Behind, independent
    // of enumeration order. Each edge needs two verified endpoints.
    private mutating func linkOrphanChildren(_ measured: [Int32: (ProcessRow, UInt64)],
                                             owners: [ProcessID: ProcessID]) {
        guard measured.count > 1 else { return }
        var children: [Int32: [(ProcessRow, UInt64)]] = [:]
        var parents: [TerminalLink] = []
        for (row, start) in measured.values {
            if let link = terminalLinks[row.id] {
                // A live parent can exec or change process group before
                // forking. Both endpoints were just verified under the same
                // owner without group inference. Keep the original recovery
                // proof unchanged and use this only to learn the new edge.
                guard !link.missedPath, link.start == start, owners[row.id] == link.owner,
                      row.uid == link.row.uid,
                      row.terminal == link.row.terminal, row.zombie == link.row.zombie,
                      row.parent == link.row.parent || row.parent == 1 else { continue }
                parents.append(link)
            } else if row.parent > 1 {
                children[row.parent, default: []].append((row, start))
            }
        }
        while let parent = parents.popLast() {
            for (row, start) in children[parent.row.id.pid] ?? [] {
                guard row.id.start >= parent.row.id.start, owners[row.id] == parent.owner else { continue }
                let link = TerminalLink(root: parent.root, helper: parent.row.id, row: row, start: start)
                terminalLinks[row.id] = link
                parents.append(link)
            }
        }
    }

    // Cover three complete idle intervals. Only the verified terminal
    // can keep this clock running. Child changes affect its phase alone.
    private mutating func scheduleTerminalRetry(_ scan: Scan, bridged: Bool, empty: Bool) -> Bool {
        if bridged {
            guard empty else { terminalRetry = nil; return false }
            var watch = TerminalRetry()
            for link in terminalLinks.values where link.missedPath && link.helper == nil {
                watch.roots[link.owner] = link.root
                watch.children.append(link.row)
            }
            terminalRetry = watch
            return true
        }
        guard var watch = terminalRetry else { return false }
        var unchanged = false
        // A temporary updater seen only on an extra poll must not
        // displace the next scheduled check of this same lifetime.
        // Neither can another pet that happens to be visible on that
        // poll. Once this terminal is a session again, nothing is pending.
        let pending = watch.elapsed < (watch.idleDeadline ?? 0)
        watch.roots = watch.roots.filter { id, root in
            // An omitted list row can cost the last check before exit.
            // A direct match can schedule a poll, never restore a session.
            let listed = scan.rows[id.pid]
            let awaitingDeadline = pending &&
                (empty || !scan.attribution.trees.contains { $0.root.id == id })
            guard listed == nil || scan.missingTerminalPaths.contains(id) || awaitingDeadline,
                  let row = listed ?? source.row(id.pid) else { return false }
            if row == root { unchanged = true; return true }
            // An exec can change the name without ending this lifetime.
            return row.id == id && row.uid == root.uid && row.parent == root.parent &&
                row.terminal == root.terminal && row.group == root.group && !row.zombie
        }
        // The previous ten-second retry went idle when its last original
        // pair changed. Keep those five-second deadlines even after the
        // faster checks end. Adjust once, by at most four seconds.
        if watch.elapsed < 10 && !watch.children.isEmpty {
            watch.children.removeAll { child in
                guard let root = scan.rows[child.parent], watch.roots[root.id] != nil else { return true }
                return scan.rows[child.id.pid] != child
            }
            if watch.children.isEmpty { watch.limit += watch.elapsed % 5 }
        }
        // A short-lived peer or launcher exec can move the normal idle
        // deadline past the last chance to see a worker. Cover one more
        // idle interval in this case, then rejoin the previous cadence
        // (at most four more checks). Extra polls never move that deadline.
        if watch.idleDeadline == nil && (!empty || !unchanged) {
            watch.idleDeadline = watch.elapsed
        }
        if watch.elapsed >= watch.limit {
            guard let deadline = watch.idleDeadline,
                  watch.elapsed < watch.limit + 5 || watch.elapsed < deadline else {
                terminalRetry = nil
                return false
            }
        }
        if watch.idleDeadline == watch.elapsed {
            watch.idleDeadline = watch.elapsed + (empty ? 5 : 1)
        }
        watch.elapsed += 1
        terminalRetry = watch.roots.isEmpty ? nil : watch
        return terminalRetry != nil
    }

    // One path-only miss can preserve a measured chain, never its bytes.
    // Start at a rechecked terminal. A failed intermediate check cuts its branch.
    private mutating func bridgeTerminalPaths(_ children: [ProcessID: [TerminalLink]],
                                              baselines: [ProcessID: Counters]) -> Bool {
        guard !children.isEmpty else { return false }
        var retained = false
        for owner in children.keys where baselines[owner] != nil {
            var parents = [owner]
            while let parent = parents.popLast() {
                for link in children[parent] ?? [] where link.owner == owner {
                    let id = link.row.id
                    guard terminalLinks[id] == nil, let live = source.usage(id.pid), !live.exited,
                          live.startTicks == link.start, source.row(id.pid) == link.row else { continue }
                    terminalLinks[id] = link
                    parents.append(id)
                    retained = true
                }
            }
        }
        return retained
    }

    private mutating func checkClosedJobs(_ scan: Scan, roots: Set<ProcessID>,
                                          groups: [Int32: Set<ProcessID>],
                                          incomplete: inout Set<ProcessID>) -> LeftBehind {
        var left = LeftBehind()
        let pending = closedJobs
        closedJobs.removeAll(keepingCapacity: true)
        var ready: [ProcessID: (ProcessRow, Usage)] = [:]
        // A single warning on the transfer poll is insufficient if the
        // list keeps missing this child. The normal tree takes over as
        // soon as it sees the worker, including under a different owner.
        for (id, transfer) in unlistedTransfers {
            guard !roots.contains(id), scan.attribution.owners[id] == nil else {
                unlistedTransfers[id] = nil
                continue
            }
            let row = scan.rows[id.pid] ?? source.row(id.pid)
            let job = transfer.job
            let usage = source.usage(id.pid)
            // Losing the owner before the worker is listed does not make
            // the old process group trustworthy again. Only a verified
            // owner, worker exit or different identity clears that risk.
            guard row.map({ $0.id == id && !$0.zombie && $0.uid == uid }) ?? !source.gone(id.pid),
                  usage.map({ !$0.exited && $0.startTicks == job.proof.start })
                    ?? !source.collected(id.pid, startTicks: job.proof.start) else {
                unlistedTransfers[id] = nil
                continue
            }
            // An exec or group change invalidates the old link, but the
            // same live process still makes the transfer uncertain.
            if let row, row.terminal || row.name != job.proof.name || row.group != job.proof.group ||
                (row.parent != 1 && row.parent != job.proof.parent?.pid) {
                unlistedTransfers[id]?.job.proof.status = .warningOnly
            } else if let row, let usage, job.proof.status != .warningOnly,
                      row.parent == 1, let parent = job.proof.parent, source.gone(parent.pid),
                      groups[row.group]?.contains(where: { $0 != job.server }) != true,
                      source.row(id.pid) == row {
                // The immediate helper can exit while its CLI remains alive.
                // Rejoin Left Behind only with a stable, uncontested survivor.
                unlistedTransfers[id] = nil
                var detached = job.proof
                detached.parent = nil
                closedJobs[id] = ClosedJob(server: job.server, proof: detached, checked: true)
                ready[id] = (row, usage)
                continue
            }
            if !roots.contains(transfer.owner) || scan.samples.contains(where: { $0.tree.root.id == transfer.owner }) {
                incomplete.insert(transfer.owner)
            }
        }
        for (id, var job) in pending {
            guard scan.attribution.owners[id] == nil, !roots.contains(id),
                  job.state != .checking || job.attempts > 0 else { continue }
            if job.state == .checking { job.attempts -= 1 }
            let row = scan.rows[id.pid] ?? source.row(id.pid)
            var disputed = false
            if let row {
                guard row.id == id, row.uid == uid, !row.zombie else { continue }
                if row.terminal || row.name != job.proof.name || row.group != job.proof.group ||
                    (row.parent != 1 && row.parent != job.proof.parent?.pid) {
                    guard job.state != .checking else { continue }
                    job.state = .warningOnly
                }
                // A conflicting group vetoes orphan status. Check first
                // whether that conflict is a verified physical transfer.
                disputed = job.state == .checking && groups[row.group]?.contains(where: { $0 != job.server }) == true
                if row.parent != 1 && job.state != .warningOnly {
                    guard let parent = job.proof.parent, parent.pid == row.parent else { continue }
                    // The helper can outlive the terminal. It may already be
                    // listed under Left Behind by the ordinary tree walk.
                    if let helper = scan.rows[row.parent], helper.id != parent || helper.uid != uid {
                        guard job.state != .checking else { continue }
                        job.state = .warningOnly
                    } else if pending[parent]?.server != job.server && job.state == .checking {
                        continue
                    }
                }
            }
            let usage = source.usage(id.pid)
            if let usage {
                guard !usage.exited, usage.startTicks == job.proof.start else { continue }
            } else if source.gone(id.pid) || source.collected(id.pid, startTicks: job.proof.start) { continue }
            // A different program can have the same process lifetime.
            // Block group inference but warn only on the aggregate.
            if job.state == .warningOnly {
                closedJobs[id] = job
                continue
            }
            if let row, let usage, let after = source.row(id.pid) {
                guard row == after else {
                    // Keep the identity through a mid-read helper exit.
                    // Neither this reading nor its bytes are a verification.
                    if !disputed && after.movedToLaunchd(from: row) { closedJobs[id] = job }
                    else if job.state != .checking && after.id == id && after.uid == uid && !after.zombie {
                        job.state = .warningOnly
                        closedJobs[id] = job
                    }
                    continue
                }
                if row.parent > 1, let helper = scan.rows[row.parent],
                   let owner = physicalOwner(of: helper, scan: scan, roots: roots) {
                    if scan.samples.contains(where: { $0.tree.root.id == owner }) {
                        incomplete.insert(owner)
                    }
                    unlistedTransfers[id] = (owner, job)
                    continue
                }
                guard !disputed else { continue }
                if row.parent == 1 { job.proof.parent = nil }
                if job.checked { ready[id] = (row, usage) }
                job.checked = true
            }
            if !disputed { closedJobs[id] = job }
        }
        // A surviving helper can still have children. Only follow previously
        // measured links that were all verified twice and end under launchd.
        var survivors: [ProcessRow] = []
        for (id, (row, usage)) in ready {
            var current = row
            var visited = Set<ProcessID>()
            while current.parent != 1, visited.insert(current.id).inserted,
                  let parent = pending[current.id]?.proof.parent, let (helper, _) = ready[parent] {
                current = helper
            }
            guard current.parent == 1 else { continue }
            closedJobs[id]?.state = .confirmed
            survivors.append(row)
            left.processes.append(ProcessLine(name: row.name, pid: id.pid, ramBytes: usage.footprint,
                                              start: id.start, detached: true))
        }
        // Recovered jobs are outside the ordinary detached tree walk.
        // Follow their new children while both ends are still observable.
        if !survivors.isEmpty {
            let children = Dictionary(grouping: scan.rows.values, by: \.parent)
            var index = 0
            while index < survivors.count {
                let parent = survivors[index]
                index += 1
                guard let owner = closedJobs[parent.id]?.server else { continue }
                for row in children[parent.id.pid] ?? [] {
                    let id = row.id
                    guard row.uid == uid, !row.zombie, !row.terminal, id.pid != monitor,
                          id.start >= parent.id.start, !roots.contains(id), scan.attribution.owners[id] == nil,
                          pending[id] == nil, closedJobs[id] == nil, unlistedTransfers[id] == nil,
                          let usage = source.usage(id.pid), usage.startTicks > 0, !usage.exited,
                          source.row(id.pid) == row, source.row(parent.id.pid) == parent else { continue }
                    let proof = InterruptedServer.Worker(start: usage.startTicks, parent: parent.id,
                                                         name: row.name, group: row.group)
                    closedJobs[id] = ClosedJob(server: owner, proof: proof, checked: true, state: .confirmed)
                    survivors.append(row)
                    left.processes.append(ProcessLine(name: row.name, pid: id.pid, ramBytes: usage.footprint,
                                                      start: id.start, detached: true))
                }
            }
        }
        // A later miss keeps only the count and marks RAM partial.
        left.count = closedJobs.values.filter { $0.state == .confirmed }.count
        return left
    }

    // A retained link or a group estimate cannot retire an orphan.
    // Verify the current physical path, including an unbilled daemon.
    private func physicalOwner(of helper: ProcessRow, scan: Scan, roots: Set<ProcessID>) -> ProcessID? {
        var row = helper
        var visited = Set<ProcessID>()
        while visited.insert(row.id).inserted, row.uid == uid, !row.zombie, source.row(row.id.pid) == row {
            if roots.contains(row.id) { return row.id }
            guard let parent = scan.rows[row.parent], parent.id.start <= row.id.start else { return nil }
            row = parent
        }
        return nil
    }

    // An absent reading spends one of the existing attempts. Only a
    // contradictory identity, an observed close or an exit ends the link.
    enum ServerCheck { case unavailable, open, closed }

    private func checkServer(_ id: ProcessID, hold: InterruptedServer, scan: Scan,
                             sample: TreeSample?, checks: ServerChecks) -> ServerCheck? {
        guard !checks.denied.contains(id) || checks.unreadable.contains(id),
              scan.attribution.owners[id] == nil else { return nil }
        let closed = checks.closed.contains(id)
        let host = scan.rows[hold.host.pid]
        if let host {
            guard host.id == hold.host, host.uid == uid, !host.zombie else { return nil }
        } else if source.gone(hold.host.pid) { return nil }
        let root = scan.rows[id.pid]
        if let root {
            guard root.id == id, root.parent == hold.host.pid, root.uid == uid, !root.terminal,
                  !root.zombie, root.name == "codex" else { return nil }
        } else if source.gone(id.pid) { return nil }

        let live = sample?.usage[id] ?? source.usage(id.pid)
        if let live {
            guard !live.exited, live.startTicks == hold.start else { return nil }
        } else if root == nil && source.collected(id.pid, startTicks: hold.start) { return nil }
        if sample?.usage[id] == nil {
            if let path = source.executable(id.pid) {
                guard paths.isStandaloneRelease(path) else { return nil }
            } else if closed { return nil }
        }
        let currentHost = source.row(hold.host.pid)
        let current = source.row(id.pid)
        if let currentHost, currentHost.id != hold.host || currentHost.uid != uid || currentHost.zombie { return nil }
        if let current, current.id != id || current.parent != hold.host.pid || current.uid != uid ||
            current.terminal || current.zombie || current.name != "codex" { return nil }
        guard let root, let host, currentHost == host, current == root, live != nil else {
            return closed ? nil : .unavailable
        }
        if closed { return .closed }
        guard sample?.usage[id] != nil, scan.threadCounts[id] != nil,
              scan.serverOrigins[id]?.host == hold.host else { return .unavailable }
        return .open
    }

    // Validate the entire chain from this poll. Merely being on last
    // poll's candidate list is insufficient evidence for a helper.
    private func hasVerifiedChain(_ child: ProcessID, root: ProcessID, scan: Scan,
                                  candidates: [ProcessID: InterruptedServer.Worker],
                                  observed: Set<ProcessID>,
                                  fresh: [ProcessID: (ProcessRow, Usage)]) -> Bool {
        var current = child
        var visited = Set<ProcessID>()
        while visited.insert(current).inserted {
            let row = fresh[current]?.0
            let attached = row.map { $0.parent != 1 } ?? false
            guard let parent = candidates[current]?.parent else { return !attached }
            guard !attached || row?.parent == parent.pid else { return false }
            if parent == root { return true }
            if let owner = scan.attribution.owners[parent] { return owner == root }
            // A child can be unreadable precisely when its parent changes
            // owner. Don't forget that conflict if the parent exits next.
            // An exited helper can explain detachment, but cannot erase
            // a higher ancestor that is now a different physical owner.
            if fresh[parent] == nil && (attached || scan.rows[parent.pid] != nil || observed.contains(parent)) {
                return false
            }
            current = parent
        }
        return false
    }

    private mutating func recoverWorkers(_ scan: Scan, checks: ServerChecks, gap: Bool) -> Recovery {
        var recovery = Recovery()
        let pending = interruptedServers
        interruptedServers.removeAll()
        // Arm only on a verified open server that just missed discovery.
        // A marker alone, a cold start or an inferred process group cannot
        // supply a link to a previously unobserved job.
        if !gap {
            for (id, marker) in confirmedMarkers where marker.agent == .codexStandalone && scan.threadCounts[id] == nil {
                guard let host = marker.host,
                      verifiedStandalone.contains(id), let baseline = baselines[id],
                      let root = baseline.usage[id], root.startTicks > 0, !root.exited else { continue }
                var hold = InterruptedServer(id: id, host: host, start: root.startTicks)
                if let origin = scan.serverOrigins[id] {
                    guard origin.agent == .codexStandalone, origin.host == host else { continue }
                } else {
                    // A missed host or marker can prevent a display slot
                    // from forming. Only remember previously measured jobs.
                    guard scan.survivingStandalone.contains(id), !checks.closed.contains(id),
                          !checks.denied.contains(id), !scan.samples.contains(where: { $0.tree.root.id == id }),
                          let row = scan.rows[id.pid], row.id == id, row.parent == host.pid,
                          row.uid == uid, !row.terminal, !row.zombie, row.name == "codex",
                          source.row(id.pid) == row else { continue }
                    if let current = scan.rows[host.pid] ?? source.row(host.pid) {
                        guard current.id == host, current.uid == uid, !current.zombie else { continue }
                    } else if source.gone(host.pid) { continue }
                    hold.makeAdvisory()
                }
                for (child, usage) in baseline.usage where owners[child] == id && !groupMatches.contains(child) &&
                    usage.startTicks > 0 && !usage.exited {
                    if let owner = scan.attribution.owners[child], owner != id { continue }
                    let row = scan.rows[child.pid] ?? source.row(child.pid)
                    if let row, row.id != child || row.uid != uid || row.zombie || row.terminal { continue }
                    hold.workers[child] = .init(start: usage.startTicks, parent: baseline.priorParent(of: child),
                                                name: row?.name, group: row?.group)
                }
                if !hold.workers.isEmpty { interruptedServers.append(hold) }
            }
        }
        guard !pending.isEmpty || !closedJobs.isEmpty || !unlistedTransfers.isEmpty else { return recovery }
        // Include the registered daemon even when it has no terminal and
        // therefore no measurement. It is still a separate physical root.
        let roots = Set(scan.attribution.trees.map { $0.root.id })
        let samples = Dictionary(uniqueKeysWithValues: scan.samples.map { ($0.tree.root.id, $0) })
        var groups: [Int32: Set<ProcessID>] = [:]
        for tree in scan.attribution.trees {
            for row in tree.members where row.group > 1 {
                groups[row.group, default: []].insert(tree.root.id)
            }
        }
        recovery.leftBehind = checkClosedJobs(scan, roots: roots, groups: groups, incomplete: &recovery.incomplete)
        for var hold in pending {
            let id = hold.id
            guard !roots.contains(id) || samples[id]?.tree.agent == .codexStandalone else { continue }
            let missing = hold.awaitingMissingRow
            let check: ServerCheck
            if missing {
                if let row = scan.rows[id.pid] {
                    guard checks.unreadable.contains(id), row.id == id, row.parent == hold.host.pid,
                          row.uid == uid, !row.terminal, !row.zombie, row.name == "codex" else { continue }
                    hold.makeAdvisory()
                }
                // An interrupted first check cannot establish ownership.
                guard (!gap || hold.advisory), !checks.closed.contains(id),
                      !checks.denied.contains(id) || checks.unreadable.contains(id), !source.gone(id.pid),
                      !source.collected(id.pid, startTicks: hold.start) else { continue }
                if let host = scan.rows[hold.host.pid] ?? source.row(hold.host.pid) {
                    guard host.id == hold.host, host.uid == uid, !host.zombie else { continue }
                } else if source.gone(hold.host.pid) { continue }
                if let live = source.usage(id.pid), live.exited || live.startTicks != hold.start { continue }
                hold.awaitingMissingRow = false
                check = .unavailable
            } else {
                guard let result = checkServer(id, hold: hold, scan: scan, sample: samples[id], checks: checks) else { continue }
                check = result
            }
            // Look up every worker before considering any child. A helper
            // can exit between checks, or be disqualified after its child
            // was enumerated. Neither case depends on dictionary order.
            let candidates = hold.workers
            hold.workers.removeAll()
            var observed = Set<ProcessID>()
            var orphanedDuringClose = Set<ProcessID>()
            var fresh: [ProcessID: (ProcessRow, Usage)] = [:]
            for (child, var proof) in candidates {
                guard !roots.contains(child), closedJobs[child] == nil else { continue }
                if let owner = scan.attribution.owners[child], !missing || owner != id { continue }
                let row = scan.rows[child.pid] ?? source.row(child.pid)
                if let row {
                    // The direct lookup can contradict a parent even when
                    // neither it nor the child appeared in the process list.
                    observed.insert(child)
                    guard row.id == child, row.uid == uid, !row.zombie else { continue }
                    if row.terminal || (row.parent != 1 && row.parent != proof.parent?.pid) ||
                        proof.name.map({ $0 != row.name }) == true ||
                        proof.group.map({ $0 != row.group }) == true ||
                        groups[row.group]?.contains(where: { $0 != id }) == true {
                        proof.status = .warningOnly
                    }
                    proof.name = row.name
                    proof.group = row.group
                }
                let usage = source.usage(child.pid)
                if let usage {
                    if !usage.exited || usage.startTicks != proof.start { observed.insert(child) }
                    guard !usage.exited, usage.startTicks == proof.start else { continue }
                } else if source.gone(child.pid) || source.collected(child.pid, startTicks: proof.start) {
                    continue
                }
                if hold.checksRemaining > 0, proof.status != .warningOnly, let row, let usage,
                   let after = source.row(child.pid) {
                    guard after.id == child, after.uid == uid, !after.zombie else { continue }
                    if after == row {
                        fresh[child] = (row, usage)
                    } else if check == .closed, after.movedToLaunchd(from: row),
                              let parent = proof.parent, row.parent == parent.pid,
                              let helper = scan.rows[parent.pid], helper.id == parent, helper.parent == 1,
                              helper.uid == uid, !helper.terminal, !helper.zombie,
                              let known = candidates[parent], known.status != .warningOnly,
                              helper.name == known.name, helper.group == known.group,
                              !roots.contains(parent), scan.attribution.owners[parent] == nil,
                              source.gone(parent.pid) {
                        // The detached helper died during the first zero
                        // reading. Require two fresh checks after this move.
                        proof.parent = nil
                        orphanedDuringClose.insert(child)
                    } else if after.terminal || after.name != row.name || after.group != row.group || after.parent != 1 {
                        proof.status = .warningOnly
                    }
                }
                hold.workers[child] = proof
            }
            for child in hold.workers.keys where !orphanedDuringClose.contains(child) {
                guard hasVerifiedChain(child, root: id, scan: scan, candidates: candidates,
                                       observed: observed, fresh: fresh) else {
                    hold.workers[child]?.status = .warningOnly
                    continue
                }
                guard let (row, usage) = fresh[child] else { continue }
                if row.parent == 1 { hold.workers[child]?.parent = nil }
                guard check == .open else { continue }
                if candidates[child]?.status == .checked && row.parent == 1 {
                    recovery.verified[id, default: []].append((row, usage))
                    hold.workers[child] = nil
                } else {
                    hold.workers[child]?.status = .checked
                }
            }
            if check == .closed {
                if hold.checksRemaining > 0 {
                    for (child, proof) in hold.workers where proof.status != .warningOnly {
                        closedJobs[child] = ClosedJob(server: id, proof: proof, checked: fresh[child] != nil)
                    }
                }
            } else if !hold.workers.isEmpty {
                if !missing { hold.consumeAttempt() }
                recovery.incomplete.insert(id)
                interruptedServers.append(hold)
            }
        }
        // Attribution ran before the detached worker was restored. A new
        // child below it will need the next ordinary tree walk.
        if !recovery.verified.isEmpty {
            var restored: [Int32: (ProcessID, ProcessID)] = [:]
            for (owner, entries) in recovery.verified {
                for (row, _) in entries { restored[row.id.pid] = (row.id, owner) }
            }
            for row in scan.rows.values {
                guard let (parent, owner) = restored[row.parent], row.id.start >= parent.start,
                      row.uid == uid, !row.zombie, row.id.pid != monitor, !roots.contains(row.id),
                      scan.attribution.owners[row.id] == nil else { continue }
                recovery.incomplete.insert(owner)
            }
        }
        return recovery
    }
}
