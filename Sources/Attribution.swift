import Foundation

/// Only a PID and matching start time observed under a verified CLI can outlive its parent.
struct Attribution {
    var trees: [RootTree]
    var owners: [ProcessID: ProcessID] = [:]
    var leftBehind: [ProcessRow] = []
    var groupMatches = Set<ProcessID>()
    var disputedLeaders = Set<ProcessID>()
    // A new child of a detached launcher might still be a shell, or
    // might not have acquired its terminal yet. Remember that origin
    // separately from clients already nested at the time of detachment.
    var newDetachedChildren = Set<ProcessID>()
    var promotions: [ProcessID: ProcessID] = [:]
    // The inverse of a promotion. One newly selected ancestor can absorb
    // several previously billed subtrees in a single poll.
    var absorbed: [ProcessID: [ProcessID]] = [:]
    var handoffConflict = false
    var incompleteRoots = Set<ProcessID>()
    // Members released late to a promoted tree, with the live owner that
    // was still measuring them.
    var rejoined: [ProcessID: (owner: ProcessID, members: Set<ProcessID>)] = [:]

    init(trees: [RootTree], rows: [ProcessRow], previous: [ProcessID: ProcessID],
         uid: UInt32, monitor: Int32, previousMatches: Set<ProcessID> = [],
         previousDisputes: Set<ProcessID> = [],
         pendingTerminals: Set<ProcessID> = [], fallbackOwners: Set<ProcessID> = [],
         priorRoots: Set<ProcessID> = [], released: Set<ProcessID> = [],
         pendingWorkers: Set<ProcessID> = [], promotedFrom: [ProcessID: ProcessID] = [:],
         interruptedOwner: (ProcessID) -> Counters? = { _ in nil },
         stillPresent: (Int32) -> Bool = { _ in true }) {
        // A CLI can become recognizable after its launcher. A detached
        // shell needs a real terminal. Under a suffix-only launcher, a known
        // installation or a marked server can also establish its own root.
        var previous = previous
        let roots = Set(trees.map { $0.root.id })
        let displaced = priorRoots.subtracting(roots)
        var split = Set<ProcessID>()
        if !displaced.isEmpty {
            // Recheck each physical edge once. A matching PID, group,
            // executable or folder alone cannot move an older payment.
            let listed = Dictionary(uniqueKeysWithValues: rows.map { ($0.id.pid, $0) })
            var checked: [ProcessID: Bool] = [:]
            var conflict = false
            func connected(_ child: ProcessID, to owner: ProcessID, stopAtRoot: Bool = false,
                           history: Counters? = nil) -> Bool {
                guard var row = listed[child.pid], row.id == child else { return false }
                var seen = Set<ProcessID>()
                while seen.insert(row.id).inserted, row.uid == uid, row.id.pid != monitor {
                    if row.id == owner {
                        guard !row.zombie else { return false }
                        // Only a conflict on a listed path to this owner can
                        // invalidate the scan. An actual detachment is final.
                        for id in seen {
                            let ok = checked[id] ?? stillPresent(id.pid)
                            checked[id] = ok
                            if !ok { conflict = true; return false }
                        }
                        return true
                    }
                    if stopAtRoot && roots.contains(row.id) { break }
                    guard let parent = listed[row.parent], parent.id.start <= row.id.start else { break }
                    if let history {
                        guard !row.zombie, history.priorParent(of: row.id) == parent.id,
                              previous[row.id] == nil || previous[row.id] == owner else { return false }
                    }
                    row = parent
                }
                return false
            }
            // The new root and even its direct children can disappear
            // through every checkpoint. Require one former owner among
            // all surviving members before moving an earlier payment.
            func interruptedDonor(_ tree: RootTree) -> ProcessID? {
                let root = tree.root.id
                let members = tree.members.dropFirst()
                var owner: ProcessID?
                for row in members where !row.zombie {
                    guard let known = previous[row.id] else { continue }
                    if let owner, owner != known { return nil }
                    owner = known
                }
                guard let owner, displaced.contains(owner), let old = interruptedOwner(owner),
                      old.knownStart(of: root) != nil else { return nil }
                if let child = members.first(where: {
                    !$0.zombie && $0.parent == root.pid && previous[$0.id] == owner &&
                        old.priorParent(of: $0.id) == root
                }) {
                    return connected(child.id, to: owner, history: old) ? owner : nil
                }
                // Discovery visits parents first. Check each edge once
                // in memory, then re-read just one proven path. A broken
                // link to any surviving worker vetoes the deeper handoff.
                var linked = [root.pid: root]
                var witness: ProcessID?
                for row in members where !row.zombie {
                    guard let parent = linked[row.parent], row.uid == uid, row.id.pid != monitor,
                          parent.start <= row.id.start, old.priorParent(of: row.id) == parent else {
                        if previous[row.id] != nil { return nil }
                        continue
                    }
                    linked[row.id.pid] = row.id
                    if witness == nil, previous[row.id] == owner { witness = row.id }
                }
                guard let witness, connected(witness, to: owner, history: old) else { return nil }
                return owner
            }
            for tree in trees where tree.agent != .codexShared {
                let id = tree.root.id
                if let prior = previous[id] {
                    if displaced.contains(prior), connected(id, to: prior) { split.insert(id) }
                } else if !priorRoots.contains(id), let donor = interruptedDonor(tree) {
                    previous[id] = donor
                    split.insert(id)
                }
                // The old root is now inside this tree. Only the connected
                // part moves. Genuine detached work stays with the old owner.
                for row in tree.members.dropFirst() where displaced.contains(row.id) &&
                    previous[row.id] == nil && connected(row.id, to: id) {
                    absorbed[id, default: []].append(row.id)
                }
            }
            let joined = Set(absorbed.values.joined())
            for (child, owner) in previous where displaced.contains(owner) {
                if joined.contains(owner) || released.contains(owner) || fallbackOwners.contains(owner),
                   connected(child, to: owner, stopAtRoot: true) {
                    previous.removeValue(forKey: child)
                }
            }
            handoffConflict = conflict
        }
        for tree in trees {
            guard let owner = previous[tree.root.id] else { continue }
            // A group estimate can precede a worker acquiring its own
            // terminal. A previously nested client has no such estimate.
            let independent = previousMatches.contains(tree.root.id) &&
                tree.root.parent == 1 && tree.root.group == tree.root.id.pid
            let terminal = tree.root.terminal && (pendingTerminals.contains(tree.root.id) || independent) &&
                (tree.agent == .codex || tree.agent == .claude)
            let stronger = tree.independentOf == owner ||
                (fallbackOwners.contains(owner) && !tree.suffixOnly && tree.agent != .codexShared)
            guard split.contains(tree.root.id) || ((terminal || stronger) && stillPresent(tree.root.id.pid)) else { continue }
            promotions[tree.root.id] = owner
            for member in tree.members where previous[member.id] == owner {
                previous.removeValue(forKey: member.id)
            }
        }
        // A promotion can release only the members it sees. One missed
        // parent leaves a deeper worker with the old owner, which keeps
        // measuring work that the promoted tree later collects. Once the
        // listed chain below that same terminal is whole again, the worker
        // follows it, whether or not the old owner is still there. Require
        // the owner this root was promoted from and a fresh identity check
        // of the worker and its parent. A process reported under any other
        // tree, such as a moved or traced parent, keeps its explicit
        // previous owner.
        for tree in trees where tree.agent != .codexShared && previous[tree.root.id] == nil {
            let root = tree.root.id
            guard let owner = promotedFrom[root], owner != root else { continue }
            var inside: Set<Int32> = [root.pid]
            var members = Set<ProcessID>()
            for member in tree.members.dropFirst() where inside.contains(member.parent) {
                if let held = previous[member.id], held != root {
                    guard held == owner else { continue }
                    guard stillPresent(member.id.pid), stillPresent(member.parent) else {
                        // Keep this reading explicitly incomplete and retry.
                        incompleteRoots.insert(root)
                        continue
                    }
                    previous.removeValue(forKey: member.id)
                    members.insert(member.id)
                }
                inside.insert(member.id.pid)
            }
            if !members.isEmpty { rejoined[root] = (owner, members) }
        }
        // Walk from previously verified identities that no longer sit under
        // their original root. A newly discovered independent session starts
        // its own branch. An explicit previous owner still takes precedence.
        var retained = previous
        var detached: [ProcessRow] = []
        // A shell can exit before our first read. Only use its inherited
        // process group when the actual leader is still in one verified tree.
        // Never infer from a matching terminal, name, folder or historical PID.
        var leaders: [Int32: (ProcessRow, ProcessID)] = [:]
        var conflicts = Set<Int32>()
        for tree in trees {
            for member in tree.members where member.group > 1 {
                let group = member.group
                if let old = previous[member.id], old != tree.root.id { conflicts.insert(group) }
                if member.id.pid == group && !member.zombie && member.id.start > 0 {
                    leaders[group] = (member, tree.root.id)
                }
            }
        }
        if !leaders.isEmpty {
            for tree in trees {
                for row in tree.members where row.group > 1 {
                    if let (_, owner) = leaders[row.group], owner != tree.root.id { conflicts.insert(row.group) }
                }
            }
            // A shell can start a pipeline alongside a CLI. Once the shell
            // or the second agent exits, the shared group still cannot prove
            // which process started a survivor. Remember only live identities.
            for row in rows where row.parent > 1 && row.group > 1 && row.id.pid != row.group {
                if let (leader, _) = leaders[row.group], leader.parent == row.parent {
                    conflicts.insert(row.group)
                }
            }
            for (group, pair) in leaders where conflicts.contains(group) || previousDisputes.contains(pair.0.id) {
                disputedLeaders.insert(pair.0.id)
            }
            for row in rows where row.parent == 1 && row.group > 1 && row.id.pid != row.group {
                guard row.uid == uid, row.id.pid != monitor, !row.zombie, !roots.contains(row.id),
                      previous[row.id] == nil, !pendingWorkers.contains(row.id),
                      let (head, owner) = leaders[row.group],
                      !disputedLeaders.contains(head.id), row.id.start > head.id.start,
                      stillPresent(row.id.pid), stillPresent(head.id.pid),
                      head.id == owner || stillPresent(owner.pid) else { continue }
                retained[row.id] = owner
                groupMatches.insert(row.id)
            }
        }
        if !retained.isEmpty {
            var connected = Set<ProcessID>()
            for tree in trees {
                for row in tree.members where previous[row.id] == tree.root.id { connected.insert(row.id) }
            }
            let seeds = rows.filter {
                retained[$0.id] != nil && !connected.contains($0.id) && $0.uid == uid && $0.id.pid != monitor
            }
            if !seeds.isEmpty {
                groupMatches.formUnion(seeds.lazy.map(\.id).filter(previousMatches.contains))
                let children = Dictionary(grouping: rows, by: \.parent)
                let starts = Dictionary(uniqueKeysWithValues: seeds.map { ($0.id.pid, $0.id.start) })
                detached = seeds.filter { row in
                    guard let start = starts[row.parent] else { return true }
                    return start > row.id.start
                }
                var seen = Set(detached.map(\.id))
                var offset = 0
                while offset < detached.count {
                    let row = detached[offset]
                    offset += 1
                    guard let owner = retained[row.id] else { continue }
                    for child in children[row.id.pid] ?? [] {
                        guard (!row.zombie || previous[child.id] != nil), child.uid == uid, child.id.pid != monitor, child.id.start >= row.id.start,
                              (!roots.contains(child.id) || previous[child.id] != nil),
                              !connected.contains(child.id), seen.insert(child.id).inserted else { continue }
                        if retained[child.id] == nil {
                            retained[child.id] = owner
                            if !child.zombie { newDetachedChildren.insert(child.id) }
                            if groupMatches.contains(row.id) { groupMatches.insert(child.id) }
                        }
                        detached.append(child)
                    }
                }
            }
        }
        // A CLI that used to be nested can itself become detached. It stays with
        // the original owner until it exits, even when it still has a terminal.
        self.trees = trees.filter { retained[$0.root.id] == nil }
        let indices = Dictionary(uniqueKeysWithValues: self.trees.indices.map { (self.trees[$0].root.id, $0) })
        var claimed = Set<ProcessID>()
        for index in self.trees.indices {
            let owner = self.trees[index].root.id
            self.trees[index].members = self.trees[index].members.filter { member in
                guard retained[member.id] == nil || retained[member.id] == owner else { return false }
                claimed.insert(member.id)
                if member.id != owner { owners[member.id] = owner }
                return true
            }
        }
        for row in detached {
            guard !claimed.contains(row.id), let owner = retained[row.id] else { continue }
            if let index = indices[owner] {
                self.trees[index].members.append(row)
                self.trees[index].detached.insert(row.id)
                if groupMatches.contains(row.id) { self.trees[index].groupMatches.insert(row.id) }
            } else if !row.zombie {
                leftBehind.append(row)
            } else { continue }
            owners[row.id] = owner
        }
        // A retained worker can still be physically inside a selected tree.
        // If its ownership cannot be resolved, the pet's totals are partial.
        if !leftBehind.isEmpty {
            let excluded = Set(leftBehind.map(\.id))
            for tree in trees where indices[tree.root.id] != nil &&
                tree.members.contains(where: { excluded.contains($0.id) }) {
                incompleteRoots.insert(tree.root.id)
            }
            // Intervening shells are still launching a visible CLI. Keep
            // their ownership for a later reunion or a genuine detachment,
            // but don't label them as abandoned while that link is intact.
            let listed = Dictionary(uniqueKeysWithValues: rows.map { ($0.id.pid, $0) })
            var launchers = Set<ProcessID>()
            for tree in self.trees {
                var row = tree.root
                guard let first = listed[row.parent], excluded.contains(first.id),
                      let owner = owners[first.id], displaced.contains(owner) else { continue }
                var chain = Set<ProcessID>()
                while let parent = listed[row.parent], parent.uid == uid, !parent.zombie,
                      parent.id.pid != monitor, parent.id.start <= row.id.start,
                      chain.insert(row.id).inserted {
                    if parent.id == owner {
                        if stillPresent(parent.id.pid), chain.allSatisfy({ stillPresent($0.pid) }) {
                            launchers.formUnion(chain)
                        }
                        break
                    }
                    guard !roots.contains(parent.id), owners[parent.id] == nil || owners[parent.id] == owner else { break }
                    row = parent
                }
            }
            leftBehind.removeAll { launchers.contains($0.id) }
        }
    }
}
