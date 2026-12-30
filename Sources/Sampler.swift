import Foundation

// Owned by the serial sampling task. Only completed snapshots cross to the UI.
struct Sampler {
    private var roster = Roster()
    private var baselines: [ProcessID: Counters] = [:]
    private var previousMembers: [ProcessID: Set<ProcessID>] = [:]
    private var owners: [ProcessID: ProcessID] = [:]
    private var pendingTerminals = Set<ProcessID>()
    private var groupMatches = Set<ProcessID>()
    private var disputedLeaders = Set<ProcessID>()
    private var knownServers = Set<ProcessID>()
    private var workerClients: [ProcessID: ProcessID] = [:]
    private var last: [Session] = []
    private var lastTick: UInt64?
    private var confirmedMarkers: [ProcessID: (agent: Agent, time: UInt64)] = [:]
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
        let samples: [TreeSample]
        let attribution: Attribution
        let directories: [ProcessID: String]
        let desktopThreads: [ProcessID: Int]
        var inconsistent: Bool {
            samples.contains { !$0.issues.isDisjoint(with: [.changed, .unreadable, .unlisted]) }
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
                        if owners[id] == nil && !row.zombie { pendingTerminals.insert(id) }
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

    private func scan(now: UInt64, gap: Bool, retry: Bool = false, clock: () -> UInt64) -> Scan? {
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
        func discover() -> [RootTree] {
            Discovery.trees(rows, uid: uid, monitor: monitor, paths: paths, server: registered,
                            priorServers: knownServers,
                            executable: source.executable)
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
        var desktopThreads: [ProcessID: Int] = [:]
        var priorOwners = owners
        let trees = candidates.filter { tree in
            if recovered.contains(tree.root.id), source.row(tree.root.id.pid) != tree.root { return false }
            guard tree.agent.usesThreadMarkers else { return true }
            let id = tree.root.id
            // Retry an unavailable lookup once. A valid zero means the
            // server unloaded its last thread, even during the grace period.
            let count = source.desktopThreadCount(id) ?? source.desktopThreadCount(id)
            if let count {
                if count > 0 {
                    desktopThreads[id] = count
                    return true
                }
            } else if let last = confirmedMarkers[id], last.agent == tree.agent,
                      now >= last.time, now - last.time < UInt64((3 / MachClock.secondsPerTick).rounded()),
                      source.row(id.pid) == tree.root {
                return true
            }
            // The server may stay up after the last thread unloads. Its
            // attached helpers are not abandoned processes. Detached workers
            // still follow the usual left-behind path.
            for member in tree.members where priorOwners[member.id] == id {
                priorOwners.removeValue(forKey: member.id)
            }
            return false
        }
        let registeredPresent = trees.contains { $0.agent == .codexShared && $0.root.id == registered }
        for daemon in trees where daemon.agent == .codexShared {
            // A checkpoint can precede daemon registration. The verified
            // tree now supersedes that provisional launcher association.
            for member in daemon.members { priorOwners.removeValue(forKey: member.id) }
        }
        let attribution = Attribution(trees: trees, rows: rows, previous: priorOwners, uid: uid, monitor: monitor,
                                      previousMatches: groupMatches, previousDisputes: disputedLeaders,
                                      pendingTerminals: pendingTerminals) { pid in
            guard let listed = byPID[pid] else { return false }
            return source.row(pid) == listed
        }
        // A persistent server alone should not keep the panel open. Keep its
        // ownership intact so closing a terminal does not orphan its workers.
        let clientCount = attribution.trees.filter { $0.agent == .codex }.count
        let matchFolders = clientCount > 1 && attribution.trees.contains { $0.agent == .codexShared }
        var directories: [ProcessID: String] = [:]
        let samples = attribution.trees.compactMap { candidate -> TreeSample? in
            var tree = candidate
            // A zombie loses executable-based recognition before its parent
            // waits. Keep that identity separate through the last list entry.
            if let previous = baselines[tree.root.id], !previous.separate.isEmpty {
                tree.members.removeAll { $0.zombie && previous.separate[$0.id] != nil }
            }
            if tree.agent == .codexShared {
                if clientCount == 0 { return nil }
                if !registeredPresent {
                    return TreeSample(tree: tree, time: clock(), usage: [:], issues: [.registration])
                }
            }
            if recovered.contains(tree.root.id) {
                // Keep the slot without publishing any readings. A second
                // identity check after discovery can preserve continuity for
                // elapsed CPU seconds when the process list recovers.
                let verified = retry && (!tree.agent.usesThreadMarkers || desktopThreads[tree.root.id] != nil)
                    && source.row(tree.root.id.pid) == tree.root
                return TreeSample(tree: tree, time: clock(), usage: [:], issues: [.unlisted],
                                  verifiedLinks: verified ? [tree.root.id] : [])
            }
            if tree.agent.usesThreadMarkers && desktopThreads[tree.root.id] == nil {
                // Preserve the slot and ownership only. Evaluation suppresses
                // both metrics and resets the CPU rate on the next good read.
                return TreeSample(tree: tree, time: clock(), usage: [:], issues: [.markers])
            }
            var issues = Set<Issue>()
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
            if let previous = baselines[origin] {
                let points = workerPoints[origin] ?? [:]
                func checkExit(_ id: ProcessID, _ start: UInt64? = nil) {
                    guard byPID[id.pid]?.id != id, !collected.contains(id) else { return }
                    if byPID[id.pid] != nil || retired(id, start: start) {
                        collected.insert(id)
                    } else {
                        awaiting[id] = Counters.AwaitingChild(startTicks: start)
                    }
                }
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
            let time = clock()
            if !retry, tree.agent == .codexShared, workerClients.keys.contains(where: {
                byPID[$0.pid] == nil && source.row($0.pid)?.id == $0
            }) {
                issues.insert(.changed)
            }
            for member in tree.members {
                if let counters = source.usage(member.id.pid) { usage[member.id] = counters }
            }
            if let previous = baselines[origin], !previous.separate.isEmpty {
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
                // A short leaf can disappear during both walks. If the kernel
                // confirms its exit, let the parent's counters cover it as
                // with any between-poll exit. Never use the unverified leaf
                // reading or backdate collection to before the parent read.
                if retry, after == nil, member.id != root,
                   !tree.members.contains(where: { $0.parent == member.id.pid }),
                   tree.members.contains(where: { $0.id.pid == member.parent }),
                   source.gone(member.id.pid) {
                    usage.removeValue(forKey: member.id)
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
                    usage.removeValue(forKey: member.id)
                    continue
                }
                if let path, path.hasPrefix("/") { directories[member.id] = path }
            }
            let host = tree.root.terminal ? nil : source.row(tree.root.parent)
            let server = tree.agent == .codexShared ? root : registered
            if paths.identify(tree.root, parent: host, server: server, executable: source.executable) != tree.agent {
                issues.insert(.changed)
                usage.removeAll()
            }
            return TreeSample(tree: verifiedTree, time: time, usage: usage, issues: issues,
                              collected: collected, verifiedLinks: verifiedLinks, exits: exits,
                              unconfirmed: unconfirmed, listBegan: now)
        }
        return Scan(rows: byPID,
                    samples: samples, attribution: attribution, directories: directories, desktopThreads: desktopThreads)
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
        lastTick = now
        busy.removeAll()
        let priorLaunches = launchChecks
        launchChecks.removeAll()
        if gap { confirmedMarkers.removeAll() }
        var result = scan(now: now, gap: gap, clock: clock)
        if result == nil || result?.inconsistent == true { result = scan(now: now, gap: gap, retry: true, clock: clock) }
        guard let result else {
            for id in baselines.keys {
                baselines[id]?.interrupt()
            }
            let observations = last.map {
                Observation(id: $0.id, agent: $0.agent, folder: nil,
                            readings: Readings(ramBytes: nil, cpuPercent: nil, partialRAM: true,
                                               partialCPU: true, issues: [.scan]),
                            confirmedCPU: 0, processes: [])
            }
            last = roster.update(observations, at: seconds, woke: woke)
            return Snapshot(capacity: capacity, sessions: last, scanFailed: true)
        }

        var escaped = Set<ProcessID>()
        let orphans = result.attribution.leftBehind
        let left = LeftBehind(count: orphans.count, processes: orphans.compactMap { row in
            let usage = source.usage(row.id.pid)
            let observed = source.row(row.id.pid)
            if row.parent == 1, !row.zombie, row.uid == uid,
               (observed ?? source.row(row.id.pid)) == row {
                escaped.insert(row.id)
            }
            guard observed == row, let usage else { return nil }
            return ProcessLine(name: row.name, pid: row.id.pid, ramBytes: usage.footprint,
                               start: row.id.start, detached: true)
        })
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
        // A shell that execs a CLI has the same identity and counters.
        // Split its physical branch just as for a newly registered server,
        // including workers that have already disappeared from the list.
        for tree in result.samples {
            let root = tree.tree.root.id
            let owner: ProcessID?
            if let prior = promotions[root] {
                owner = prior
            } else {
                guard tree.tree.agent == .codexShared, baselines[root] == nil else { continue }
                owner = launcher(of: root)
                if !gap, let start = registrationStart(tree, launcher: owner, scan: result) {
                    baselines[root] = Counters(time: start, usage: [:])
                }
            }
            guard let owner else { continue }
            let live = Set(tree.tree.members.map(\.id))
            var moved = live
            if let old = baselines[owner] {
                let established = old.knownStart(of: root) != nil || old.trackedIdentities.contains(root) ||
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
                    baselines[root] = old.retaining(registering: registration, moved.contains)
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
        var next: [ProcessID: Counters] = [:]
        var markers: [ProcessID: (agent: Agent, time: UInt64)] = [:]
        var membership: [ProcessID: Set<ProcessID>] = [:]
        var retainedOwners = result.attribution.owners
        var observations: [Observation] = []
        var server: ServerLoad?
        var measured: [(TreeSample, TreeSample.Measurement)] = []
        for var sample in result.samples {
            let id = sample.tree.root.id
            let members = Set(sample.tree.members.map(\.id))
            membership[id] = members
            // Both the list and direct identity check can miss a parent
            // while its previously measured worker still names that PID.
            // A detached baseline here would repay the worker at wait.
            // Carry only the existing payment edge, never a new owner.
            if !sample.tree.detached.isEmpty, let previous = baselines[id] {
                for row in sample.tree.members where row.parent > 1 && result.rows[row.parent] == nil &&
                    sample.tree.detached.contains(row.id) && sample.usage[row.id] != nil {
                    let prior = workerPoints[id]?[row.id].map(\.parent) ?? previous.priorParent(of: row.id)
                    guard let parent = prior, parent.pid == row.parent, !sample.collected.contains(parent) else { continue }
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
                guard let row = result.rows[missing.pid] ?? source.row(missing.pid),
                      row.id == missing, row.uid == uid else { continue }
                sample.issues.insert(.changed)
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
            let measurement = sample.measure(
                previous: baselines[id], cpus: capacity.activeLogicalCPUs, reset: gap,
                workers: workerPoints[id] ?? [:], promoted: promotions[id] != nil)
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
            let (readings, sampledLines, counters, confirmed) = measurement.resolve(policy)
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
            if sample.tree.agent == .codexShared || sample.tree.agent.usesThreadMarkers {
                if let path = source.executable(id.pid) {
                    for i in lines.indices where lines[i].name == "codex-code-mode-host" || lines[i].name == "node_repl" {
                        let pid = lines[i].pid
                        if let binary = source.executable(pid),
                           CodexServer.isHelper(lines[i].name, path: binary, serverPath: path),
                           source.row(pid)?.id.start == lines[i].start {
                            lines[i].serverHelper = true
                        }
                    }
                }
            }
            if sample.tree.agent == .codexShared {
                let load = ServerLoad(id: id, readings: readings, processes: lines, confirmedCPU: confirmed)
                server = server?.including(load) ?? load
                continue
            }
            let threads = result.desktopThreads[id]
            if sample.tree.agent.usesThreadMarkers && !sample.issues.contains(.changed) {
                markers[id] = threads == nil ? confirmedMarkers[id] : (sample.tree.agent, now)
            }
            let needsName = previousMembers[id] == nil || promotions[id] != nil
            let folder = threads == nil && needsName ? source.folder(id.pid) : nil
            let claude = sample.tree.agent == .claude && !sample.issues.contains(.changed)
                ? source.claudeSession(id) : nil
            if claude?.working == true && counters?.interrupted == false { busy.insert(id) }
            // The server may retain several markers after every command ends.
            // Keep the label stable and explain the count in the inspector.
            let desktopName = sample.tree.agent.usesThreadMarkers ? sample.tree.agent.fallback : nil
            observations.append(Observation(id: id, agent: sample.tree.agent, folder: folder,
                readings: readings, confirmedCPU: confirmed, processes: lines, sessionName: desktopName ?? claude?.name,
                nameUnavailable: sample.tree.agent == .claude && claude == nil,
                working: claude?.working == true, desktopThreads: threads))
        }
        // A live parent can collect an already measured worker far later.
        // Reconcile across a client/marker gap, but never display a gap rate
        // or preserve a balance across PID reuse or exit.
        for (id, var prior) in baselines where membership[id] == nil {
            // After the first gap poll this root is no longer in previousMembers.
            // A missing bulk row still needs the same direct identity check.
            guard let row = result.rows[id.pid] ?? source.row(id.pid),
                  row.id == id, row.uid == uid, !row.zombie,
                  let previous = prior.usage[id], let current = source.usage(id.pid),
                  current.startTicks == previous.startTicks, source.row(id.pid) == row else { continue }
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
        previousMembers = membership
        confirmedMarkers = markers
        groupMatches = result.attribution.groupMatches.union(groupMatches.filter {
            retainedOwners[$0] != nil && result.rows[$0.pid] == nil
        })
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
        pendingTerminals.formUnion(result.attribution.newDetachedChildren)
        owners = retainedOwners
        // An interrupted baseline still needs its verified checkpoints,
        // including any changes of parent, until it can be reconciled.
        workerPoints = workerPoints.filter { next[$0.key]?.interrupted == true }
        baselines = next
        recordEscapes(recoveredEscapes)
        last = roster.update(observations, at: seconds, woke: woke)
        return Snapshot(capacity: capacity, sessions: last, leftBehind: left, sharedCodex: shared)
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
