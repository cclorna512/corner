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

    init(trees: [RootTree], rows: [ProcessRow], previous: [ProcessID: ProcessID],
         uid: UInt32, monitor: Int32, previousMatches: Set<ProcessID> = [],
         previousDisputes: Set<ProcessID> = [],
         pendingTerminals: Set<ProcessID> = [],
         stillPresent: (Int32) -> Bool = { _ in true }) {
        // Discovery has verified the current executable and excluded nested
        // roots. Recheck the terminal before releasing this owner's branch.
        var previous = previous
        for tree in trees where tree.root.terminal && pendingTerminals.contains(tree.root.id) {
            guard tree.agent == .codex || tree.agent == .claude,
                  let owner = previous[tree.root.id], stillPresent(tree.root.id.pid) else { continue }
            promotions[tree.root.id] = owner
            for member in tree.members where previous[member.id] == owner {
                previous.removeValue(forKey: member.id)
            }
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
        let roots = Set(trees.map { $0.root.id })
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
                      previous[row.id] == nil, let (head, owner) = leaders[row.group],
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
    }
}
