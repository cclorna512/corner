import Foundation

// Keep fractional rates until the end. Compensated summation prevents
// rounding error from growing with the number of workers or trees.
struct CPUSum {
    private var total = 0.0
    private var correction = 0.0

    mutating func add(_ rate: Double) {
        let term = rate - correction
        let next = total + term
        correction = (next - total) - term
        total = next
    }

    var value: Double { Self.normalized(total) }

    // CPU capacity and its halfway mark are multiples of 50%. Four floating-
    // point steps at these boundaries are far smaller than a single CPU tick.
    static func normalized(_ rate: Double) -> Double {
        let boundary = (rate / 50).rounded() * 50
        return abs(rate - boundary) <= 4 * boundary.ulp ? boundary : rate
    }
}

struct Usage {
    let user: UInt64
    let system: UInt64
    let childUser: UInt64
    let childSystem: UInt64
    let footprint: UInt64
    let startTicks: UInt64
    // Absolute ticks. A live process has an exit time of zero. Sources
    // without these kernel counters fall back to the verified CPU balance.
    var childElapsed: UInt64?
    var exitTicks: UInt64?
    var readTicks: UInt64?

    var exited: Bool {
        guard let exitTicks else { return false }
        return exitTicks > 0 && exitTicks >= startTicks
    }

    var ticks: UInt64? {
        var total: UInt64 = 0
        for term in [user, system, childUser, childSystem] {
            let addition = total.addingReportingOverflow(term)
            guard !addition.overflow else { return nil }
            total = addition.partialValue
        }
        return total
    }
}

/// Only the latest verified observation of a worker is kept between display polls.
struct WorkerPoint {
    // nil records a verified break in the old transfer path.
    let parent: ProcessID?
    let usage: Usage
}

private extension UInt64 {
    mutating func addChecked(_ value: UInt64) -> Bool {
        let (sum, overflow) = addingReportingOverflow(value)
        guard !overflow else { return false }
        self = sum
        return true
    }
}

private extension Usage {
    // At collection the kernel transfers both CPU and elapsed lifetime,
    // including descendants. A process seen alive lived at least until
    // the start of the read. Never use the time of a later missing scan.
    var minimumElapsed: UInt64? {
        guard let end = exited ? exitTicks : readTicks, end >= startTicks,
              let childElapsed else { return nil }
        var amount = end - startTicks
        return amount.addChecked(childElapsed) ? amount : nil
    }

    // A receipt smaller than the required branch in either dimension
    // cannot contain that branch. The converse is not proof of a wait.
    func excludes(_ child: Usage, since prior: Usage, through helper: Usage? = nil,
                  otherCPU: UInt64, otherElapsed: UInt64) -> Bool {
        guard continues(prior) else { return false }
        if var cpu = child.ticks, cpu.addChecked(otherCPU), cpu.addChecked(helper?.ticks ?? 0) {
            var paid = childUser - prior.childUser
            if paid.addChecked(childSystem - prior.childSystem), paid < cpu { return true }
        }
        guard let current = childElapsed, let before = prior.childElapsed, current >= before,
              var floor = child.minimumElapsed, floor.addChecked(otherElapsed) else { return false }
        if let helper {
            guard let own = helper.minimumElapsed, floor.addChecked(own) else { return false }
        }
        return current - before < floor
    }

    func continues(_ before: Usage) -> Bool {
        startTicks == before.startTicks && user >= before.user && system >= before.system &&
            childUser >= before.childUser && childSystem >= before.childSystem
    }

    // Checkpoints can strengthen the floor for a launcher's own life.
    // Advancing its child counters here could already include the very
    // worker whose transfer we are testing.
    func includingOwnWork(at point: Usage?) -> Usage {
        guard let point, point.continues(self) else { return self }
        return Usage(user: point.user, system: point.system, childUser: childUser,
                     childSystem: childSystem, footprint: footprint, startTicks: startTicks,
                     childElapsed: childElapsed, exitTicks: point.exitTicks, readTicks: point.readTicks)
    }

    // An intermediate check verifies the parent again after the worker
    // read. A new launcher has no earlier child payments to include in
    // the floor. Its checkpoint could already include this worker.
    static func launcherFloor(baseline: Usage?, checkpoint: Usage?, worker: Usage) -> Usage? {
        var floor: Usage
        if let baseline {
            floor = baseline.includingOwnWork(at: checkpoint)
        } else if let checkpoint {
            floor = Usage(user: checkpoint.user, system: checkpoint.system, childUser: 0, childSystem: 0,
                          footprint: checkpoint.footprint, startTicks: checkpoint.startTicks,
                          childElapsed: 0, exitTicks: checkpoint.exitTicks, readTicks: checkpoint.readTicks)
        } else { return nil }
        if let read = worker.readTicks, !worker.exited {
            floor.readTicks = max(floor.readTicks ?? 0, read)
        }
        return floor
    }

    // Withhold at most the capacity of all CPUs between birth and the
    // previous timestamp. Work above that bound must be new.
    func startupLimit(before time: UInt64, cpus: Int) -> UInt64 {
        guard startTicks < time else { return 0 }
        let upper = (time - startTicks).multipliedReportingOverflow(by: UInt64(cpus))
        return upper.overflow ? .max : upper.partialValue
    }

    func ownDelta(from before: Usage?) -> UInt64? {
        let u = before?.user ?? 0, s = before?.system ?? 0
        guard user >= u, system >= s, before == nil || startTicks == before?.startTicks else { return nil }
        var delta = user - u
        return delta.addChecked(system - s) ? delta : nil
    }
}

struct Counters {
    let time: UInt64
    // The process list was read before the per-tree timestamp.
    private var listBegan: UInt64?
    // One clean poll of evidence only. Do not copy on a service split.
    private var newHelpers = Set<ProcessID>()
    // Direct exclusions affect the process rate. Total exclusions also
    // include any child work charged to this newly observed process.
    private var startupExcluded: [ProcessID: (direct: UInt64, total: UInt64)] = [:]
    private(set) var usage: [ProcessID: Usage]
    private(set) var parents: [ProcessID: ProcessID]
    // CPU already measured on vanished workers, awaiting transfer to this
    // specific parent. A busy sibling must never spend another parent's credit.
    private(set) var pending: [ProcessID: UInt64] = [:]
    // An intermediate reading can still identify the PID of a missing
    // collector. This is a cross-check only, never an ownership link.
    private var missingCollectors: [ProcessID: Int32] = [:]
    // The full interval can be unavailable when a worker changes trees.
    // This poll's independently verified exits still have an exact amount.
    private(set) var interruptedExits: UInt64 = 0
    // Direct children that could still transfer CPU, keyed by the collector.
    struct AwaitingChild {
        // A verified shell may have no readable counters. Keep its identity
        // in the dictionary until collection is confirmed by another means.
        var startTicks: UInt64?
        // This part of pending belongs to a specific child. A verified
        // exit, or the last verified live usage when the exit read races,
        // supplies the minimum that a future wait would have to contain.
        var held: UInt64 = 0
        var evidence: Usage?
        var ambiguous = false
        var earlier: UInt64 = 0
        // Workers that went missing below this child on the same poll,
        // each with its saved link, last verified reading and the amount
        // it added to this reservation.
        struct Hidden {
            let parent: ProcessID
            let floor: Usage
            var amount: UInt64
            // Part of the amount: payments this worker itself still
            // awaited, with the children it awaited them from.
            var owed: UInt64 = 0
            var owing: [ProcessID: AwaitingChild] = [:]
            // Already collected when the branch went missing. Its parent
            // can only have received it after that parent's last reading.
            var gone = false
        }
        var below: [ProcessID: Hidden] = [:]
        // The same for this child itself. Included in `held`.
        var owed: UInt64 = 0
        var owing: [ProcessID: AwaitingChild] = [:]
        // Doubt from any source other than whether this child, or a
        // worker below it, had already collected what it awaited.
        var otherDoubt = false
    }
    private(set) var outstanding: [ProcessID: [ProcessID: AwaitingChild]] = [:]

    struct PendingWait {
        let helper: Usage
        let worker: Usage
        let amount: UInt64
        var branch: ProcessID?
        var otherCPU: UInt64 = 0
        var otherElapsed: UInt64 = 0

        // Prefer a sealed record of the helper itself. If it disappeared,
        // the outer wait would need to contain both measured lifetimes.
        func skipped(final: Usage?, collector: Usage?, prior: Usage?,
                     siblings: (cpu: UInt64, elapsed: UInt64)) -> Bool {
            if let final, final.startTicks == helper.startTicks {
                // The helper cannot have collected its own siblings.
                return final.excludes(worker, since: helper, otherCPU: otherCPU, otherElapsed: otherElapsed)
            }
            guard let collector, let prior else { return false }
            var cpu = otherCPU, elapsed = otherElapsed
            guard cpu.addChecked(siblings.cpu), elapsed.addChecked(siblings.elapsed) else { return false }
            return collector.excludes(worker, since: prior, through: helper,
                                      otherCPU: cpu, otherElapsed: elapsed)
        }
    }

    // A grandchild payment would have to cross every link to reach the
    // outer collector. Add only those launchers, never parallel siblings.
    private func waitPath(from id: ProcessID, through root: ProcessID, amount: UInt64,
                          points: [ProcessID: WorkerPoint],
                          parent: (ProcessID) -> ProcessID?) -> PendingWait? {
        let exit = waitingAtEndpoint[id]
        guard !interrupted || exit != nil,
              let worker = exit ?? points[id]?.usage ?? usage[id], worker.minimumElapsed != nil,
              usage[id].map(worker.continues) ?? (worker.startTicks >= time) else { return nil }
        var current = id, child = worker
        var cpu: UInt64 = 0, elapsed: UInt64 = 0
        var seen = Set<ProcessID>()
        while seen.insert(current).inserted, let owner = parent(current) {
            let base = interrupted ? partialEndpoint?.usage[owner] : usage[owner]
            guard !interrupted || base != nil,
                  let helper = Usage.launcherFloor(baseline: base, checkpoint: points[owner]?.usage,
                                                   worker: child), helper.childElapsed != nil else { return nil }
            if owner == root {
                return PendingWait(helper: helper, worker: worker, amount: amount, branch: id,
                                   otherCPU: cpu, otherElapsed: elapsed)
            }
            guard let ticks = helper.ticks, let age = helper.minimumElapsed,
                  cpu.addChecked(ticks), elapsed.addChecked(age) else { return nil }
            current = owner
            child = helper
        }
        return nil
    }

    private func pendingWaits(of id: ProcessID, checkpoint: Usage? = nil) -> [PendingWait] {
        guard let children = outstanding[id], let helper = usage[id] else { return [] }
        return children.values.compactMap { child in
            guard child.held > 0, let worker = child.evidence else { return nil }
            return PendingWait(helper: helper.includingOwnWork(at: checkpoint),
                               worker: worker, amount: child.held)
        }
    }
    // An independently measured child is still a physical child. It cannot
    // deliver its lifetime to the parent until collection. Keeping it apart
    // from pending lets unrelated jobs finish in the meantime.
    struct SeparateChild {
        let parent: ProcessID
        let startTicks: UInt64?
        var ticks: UInt64
        // Unpaid CPU already visible before this service's final wait.
        var earlier: UInt64
        var serviceLifetime: UInt64
        var serviceOwnPaid: UInt64?
        fileprivate var descendants: [ProcessID: Payment]
        var pendingWaits: [PendingWait]
        var ambiguous = false
        var checkpointTicks: UInt64 = 0
        // A sealed service can transfer at most its final lifetime. Keep
        // the limit separate from the individual payments: a surviving
        // worker may reappear before the service's parent actually waits.
        var receiptLimits: [ProcessID: UInt64] = [:]

        // A verified service lifetime can include both a prior child
        // receipt and a final stretch of own work. Subtract the amount
        // already paid once, after bounding it and removing survivors.
        func unpaid(after paid: UInt64) -> UInt64 {
            return max(earlier, serviceLifetime - min(serviceLifetime, paid))
        }

        func transferable(at root: ProcessID) -> UInt64 {
            guard !receiptLimits.isEmpty else { return ticks }
            var total = ticks
            // Resolve nested services inside out. Each capped subtotal
            // already includes its own previously paid CPU.
            if receiptLimits.count > (receiptLimits[root] == nil ? 0 : 1) {
                var subtotals = descendants.mapValues(\.ticks)
                var children: [ProcessID: Int] = [:]
                for entry in descendants.values {
                    if let parent = entry.parent { children[parent, default: 0] += 1 }
                }
                var leaves = descendants.keys.filter { children[$0] == nil }
                while let id = leaves.popLast(), let amount = subtotals[id] {
                    let bounded = min(amount, receiptLimits[id] ?? amount)
                    total -= amount - bounded
                    guard let parent = descendants[id]?.parent, parent != root else { continue }
                    subtotals[parent, default: 0] += bounded
                    children[parent, default: 0] -= 1
                    if children[parent] == 0 { leaves.append(parent) }
                }
            }
            return min(total, receiptLimits[root] ?? total)
        }

        // A dead service no longer has a display interval of its own.
        // Preserve direct worker measurements as seconds, then reconcile
        // exactly those ticks with the eventual wait on the launcher.
        mutating func includeCheckpoints(in previous: Counters, root: ProcessID,
                                         points: [ProcessID: WorkerPoint]) {
            var eligible = previous.interrupted ? [:] : points
            // No complete service sample will reconcile these final
            // worker counters. Their own CPU was measured before the
            // service stopped, including a possible tail after the last
            // visible checkpoint. Don't reconstruct descendant time.
            for (id, exit) in previous.waitingAtEndpoint where exit.exited &&
                previous.priorParent(of: id) == root {
                eligible[id] = WorkerPoint(parent: root, usage: exit)
            }
            for (id, point) in eligible where point.parent == root || point.parent == nil {
                let before = previous.usage[id]
                guard before != nil ? (point.parent == nil || descendants[id]?.parent == root)
                                    : point.usage.startTicks >= previous.time,
                      var extra = point.usage.ownDelta(from: before), extra > 0 else { continue }
                if let paid = previous.partialPaid[id] {
                    extra -= min(extra, paid.ticks - paid.fromChildren)
                    if extra == 0 { continue }
                }
                var amount = descendants[id]?.ticks ?? 0
                if point.parent == nil {
                    // The checkpoint is still valid after a verified
                    // escape, but the payment cannot follow this wait.
                    if !checkpointTicks.addChecked(extra) { ambiguous = true }
                    continue
                }
                guard amount.addChecked(extra), ticks.addChecked(extra) else {
                    ambiguous = true
                    continue
                }
                guard checkpointTicks.addChecked(extra) else {
                    ticks -= extra
                    ambiguous = true
                    continue
                }
                descendants[id] = Payment(ticks: amount, parent: root)
            }
        }

        // When a service and worker disappear between two scans, there
        // may be no intermediate sample showing the worker waiting.
        // Only consider surviving payments after removing escaped workers.
        mutating func checkLastWorkers(in previous: Counters, root: ProcessID,
                                       points: [ProcessID: WorkerPoint]) {
            for (id, payment) in descendants where payment.ticks > 0 {
                if let wait = previous.waitPath(from: id, through: root, amount: payment.ticks,
                                                points: points, parent: { descendants[$0]?.parent }) {
                    pendingWaits.append(wait)
                }
            }
        }

        // A verified escape (or a survivor at wait time) takes its entire
        // branch out of this wait. Keep the other branches for later polls.
        mutating func excludeSurvivors(_ survives: (ProcessID) -> Bool) {
            let live = Set(descendants.keys.filter(survives))
            guard !live.isEmpty else { return }
            var excluded: [ProcessID] = []
            for (id, payment) in descendants {
                var current = id
                while !live.contains(current), let parent = descendants[current]?.parent { current = parent }
                if live.contains(current) {
                    ticks -= payment.ticks
                    excluded.append(id)
                }
            }
            // Finish every walk before removing any intermediate parent.
            for id in excluded { descendants[id] = nil }
            // The survivor's work may have contributed to the surplus.
            // Even assigning every remaining payment to the service cannot
            // explain the part above it on the service's own counters.
            earlier = min(earlier, serviceLifetime - min(serviceLifetime, ticks))
        }
    }
    var separate: [ProcessID: SeparateChild] = [:]
    private(set) var interrupted = false
    // The last good tree remains intact for transfers. A separate endpoint
    // allows consecutive verified processes to contribute their own work
    // across a partial read without counting the same interval twice.
    private(set) var partialEndpoint: (time: UInt64, usage: [ProcessID: Usage])?
    // Workers from the last full tree whose collection preceded the
    // endpoint. A second job in the recovery poll cannot pay them again.
    private var retiredAtEndpoint = Set<ProcessID>()
    // A sealed exit still present after the endpoint cannot have been
    // included in that endpoint's child counters.
    private var waitingAtEndpoint: [ProcessID: Usage] = [:]
    // A stale worker counter cannot prove a wait or a cancellation. If
    // a collector was credited at the same time, flag its next transfer
    // without inventing an extra payment or keeping a dead PID around.
    struct UnconfirmedChild {
        let parent: ProcessID
        let startTicks: UInt64
        // A direct payment that could have been deducted from an
        // ambiguous receipt. The collector can also have unspent credit.
        var consumed: Usage?
    }
    private(set) var unconfirmedChildren: [ProcessID: UnconfirmedChild] = [:]

    mutating func noteUnconfirmed(_ missing: Set<ProcessID>, previous: Self,
                                  readings: [ProcessID: Usage]) {
        for id in missing {
            if unconfirmedChildren[id] != nil { continue }
            // A lower bound already proved that this payment is still
            // pending. A later confirmed wait can retire it cleanly.
            if let parent = previous.priorParent(of: id), (outstanding[parent]?[id]?.held ?? 0) > 0 {
                continue
            }
            if let record = previous.unconfirmedChildren[id], readings[record.parent] != nil {
                unconfirmedChildren[id] = record
                continue
            }
            guard let parent = previous.priorParent(of: id),
                  let before = previous.usage[parent], let now = readings[parent],
                  now.continues(before),
                  now.childUser > before.childUser || now.childSystem > before.childSystem,
                  let worker = previous.usage[id], (worker.ticks ?? 0) > 0 else { continue }
            unconfirmedChildren[id] = UnconfirmedChild(parent: parent, startTicks: worker.startTicks)
        }
    }
    // Once an actual gap breaks the chain, later partial endpoints can
    // measure fresh deltas again, but must never backfill across that gap.
    private var continuous = true
    // One incomplete sample can verify the parent-child link while missing
    // one or both counters. Keep the link without issuing a payment. Discard
    // it on a second interruption or an unverified ownership change.
    private var deferredBirths: [ProcessID: ProcessID] = [:]

    mutating func interrupt(endpoint: (time: UInt64, usage: [ProcessID: Usage])? = nil,
                            collected: Set<ProcessID> = [], exits: [ProcessID: Usage] = [:],
                            sample: TreeSample? = nil) {
        deferredBirths = sample.map(deferredEdges) ?? [:]
        // The totals can look monotonic again after a counter reset. Reject
        // backfill as soon as we see the bad observation, even if no process
        // on this partial poll earned a direct payment.
        if let endpoint, continuous {
            let last = partialEndpoint?.usage ?? usage
            for (id, value) in endpoint.usage {
                let prior = last[id] ?? usage[id]
                guard prior.map(value.continues) ?? (value.startTicks >= time || deferredBirths[id] != nil) else {
                    continuous = false
                    break
                }
            }
        } else { continuous = false }
        partialEndpoint = endpoint
        retiredAtEndpoint = collected.filter { usage[$0] != nil }
        waitingAtEndpoint = continuous ? exits.filter { usage[$0.key]?.startTicks == $0.value.startTicks } : [:]
        interrupted = true
    }

    // A service can be born and measured before its first registration,
    // while a missing peer is still keeping the full baseline open.
    func knownStart(of id: ProcessID) -> UInt64? {
        if let item = usage[id] { return item.startTicks }
        guard let item = partialEndpoint?.usage[id], item.startTicks >= time else { return nil }
        return item.startTicks
    }
    // Own CPU already included on incomplete polls since the last full
    // baseline. A separate collector can exit before that baseline recovers.
    fileprivate struct Payment {
        let ticks: UInt64
        let parent: ProcessID?
        // Included in ticks. The collector's own checkpoint cannot reconstruct
        // amounts already measured on children whose identities were retired.
        var fromChildren: UInt64 = 0
    }
    private var partialPaid: [ProcessID: Payment] = [:]
    fileprivate func unpaidOwnTicks(_ id: ProcessID, now: Usage) -> UInt64? {
        guard partialPaid[id] == nil, let before = usage[id], !before.exited, !now.exited,
              now.continues(before) else { return nil }
        return now.ownDelta(from: before)
    }

    mutating func recordPartial(_ ticks: UInt64, for id: ProcessID, parent: ProcessID?,
                                fromChild: Bool = false) -> Bool {
        var amount = partialPaid[id]?.ticks ?? 0
        var inherited = partialPaid[id]?.fromChildren ?? 0
        guard amount.addChecked(ticks) else { return false }
        if fromChild { inherited += ticks } // bounded by the checked total
        partialPaid[id] = Payment(ticks: amount, parent: parent, fromChildren: inherited)
        return true
    }

    func priorParent(of id: ProcessID) -> ProcessID? {
        // A verified move out of the tree must break the old edge even
        // when there was no new parent within the measured processes.
        if let payment = partialPaid[id] { return payment.parent }
        return parents[id]
    }

    // A shell may have a verified identity and parent but no readable
    // counters. Retain only links needed by a measured descendant, so its
    // payment can still reach the collector if both disappear together.
    mutating func recordPartial(_ paid: [ProcessID: UInt64], members: [ProcessRow],
                                readable: [ProcessID: Usage], links: Set<ProcessID>,
                                retainedParents: [ProcessID: ProcessID]) -> Bool {
        let rows = Dictionary(uniqueKeysWithValues: members.map { ($0.id.pid, $0) })
        var needed = Array(readable.keys)
        var visited = Set<ProcessID>()
        while let id = needed.popLast() {
            guard visited.insert(id).inserted, let row = rows[id.pid] else { continue }
            let parent = rows[row.parent]?.id ?? retainedParents[id]
            let link = parent.flatMap { $0.start <= id.start ? $0 : nil }
            guard recordPartial(paid[id] ?? 0, for: id, parent: link) else { return false }
            if let link, links.contains(link) { needed.append(link) }
        }
        return true
    }

    var trackedIdentities: Set<ProcessID> { Set(usage.keys).union(partialPaid.keys) }

    // A rechecked intermediary without counters has no start tick for
    // collected(). Require positive evidence it is gone before folding it.
    func linksWithoutCounters(_ points: [ProcessID: WorkerPoint]) -> [ProcessID] {
        partialPaid.keys.filter { usage[$0] == nil && points[$0] == nil }
    }

    // A leaf first seen during an interruption has no full baseline to
    // reconcile. If it earned a partial delta, preserve that exact payment
    // on its verified collector before retiring the identity.
    mutating func retireCollectedLeaves(_ collected: Set<ProcessID>, live: [ProcessID: Usage],
                                        links: Set<ProcessID>,
                                        points: inout [ProcessID: WorkerPoint]) {
        guard interrupted, !collected.isEmpty else { return }
        var parentsNeeded = Set(points.values.compactMap(\.parent))
        parentsNeeded.formUnion(partialPaid.values.compactMap(\.parent))
        parentsNeeded.formUnion(separate.values.map(\.parent))
        for id in collected where usage[id] == nil && !parentsNeeded.contains(id) &&
            pending[id] == nil && outstanding[id] == nil && separate[id] == nil {
            if let paid = partialPaid[id], paid.ticks > 0 {
                guard let parent = paid.parent else { continue }
                if let point = points[id] {
                    guard point.parent == parent else { continue }
                } else if paid.ticks != paid.fromChildren { continue }
                let prior = usage[parent] ?? partialEndpoint?.usage[parent] ?? points[parent]?.usage
                // A wrapper first observed mid-gap needs a verified checkpoint
                // and the same physical parent before it can take the payment.
                if usage[parent] == nil {
                    guard partialPaid[parent] != nil else { continue }
                    if let prior {
                        guard let point = points[parent], point.usage.startTicks == prior.startTicks,
                              point.parent == priorParent(of: parent) else { continue }
                    }
                }
                let stillHere = prior.map { live[parent]?.startTicks == $0.startTicks } ?? links.contains(parent)
                if !stillHere {
                    // Both a short-lived wrapper and its leaf may be gone.
                    // Merge only their already-paid amounts on the same saved
                    // edge. Keep the wrapper itself until the next poll. A
                    // missing listing or an unverified ancestor isn't enough.
                    guard usage[parent] == nil, live[parent] == nil, collected.contains(parent),
                          let collector = priorParent(of: parent),
                          let start = (usage[collector] ?? partialEndpoint?.usage[collector])?.startTicks,
                          live[collector]?.startTicks == start else { continue }
                }
                guard recordPartial(paid.ticks, for: parent, parent: priorParent(of: parent),
                                    fromChild: true) else { continue }
            }
            partialPaid[id] = nil
            points[id] = nil
        }
    }

    init?(time: UInt64, usage: [ProcessID: Usage], members: [ProcessRow] = [], listBegan: UInt64? = nil) {
        var total: UInt64 = 0
        for item in usage.values {
            guard let ticks = item.ticks, total.addChecked(ticks) else { return nil }
        }
        self.time = time
        self.listBegan = listBegan
        self.usage = usage
        let ids = Dictionary(uniqueKeysWithValues: members.map { ($0.id.pid, $0.id) })
        var parents: [ProcessID: ProcessID] = [:]
        for row in members {
            if let parent = ids[row.parent], parent.start <= row.id.start { parents[row.id] = parent }
        }
        self.parents = parents
    }

    // Partition a baseline on a change of measurement ownership. Both sides
    // keep their own collection history and the original sample time.
    func retaining(registering service: ProcessID? = nil, _ keep: (ProcessID) -> Bool) -> Self {
        let retained = usage.filter { keep($0.key) }
        var result = Self(time: time, usage: retained, parents: parents.filter {
            retained[$0.key] != nil && retained[$0.value] != nil
        })
        result.pending = pending.filter { keep($0.key) }
        result.listBegan = listBegan
        result.outstanding = outstanding.filter { keep($0.key) }
        result.separate = separate.filter { keep($0.value.parent) }
        result.partialPaid = partialPaid.filter { keep($0.key) }
        // Only a known service splitting from its measured parent can
        // transfer a pending birth. Both ends of that link must stay
        // together, and recovery still checks the entire path.
        if let service, let parent = parents[service],
           usage[service] != nil, usage[parent] != nil,
           (retained[service] != nil) != (retained[parent] != nil) {
            result.deferredBirths = deferredBirths.filter { keep($0.key) && keep($0.value) }
        }
        result.interrupted = interrupted
        result.retiredAtEndpoint = retiredAtEndpoint.filter(keep)
        result.waitingAtEndpoint = waitingAtEndpoint.filter { keep($0.key) }
        result.unconfirmedChildren = unconfirmedChildren.filter { keep($0.value.parent) }
        result.continuous = continuous
        if let partialEndpoint {
            result.partialEndpoint = (partialEndpoint.time, partialEndpoint.usage.filter { keep($0.key) })
        }
        return result
    }

    // One interval only. A stranded leaf can have a newer checkpoint
    // than its last payment. Any difference predates the handoff.
    private var lateCollectors: [ProcessID: UInt64] = [:]

    // Preserve a live terminal's clock when it receives an exited worker
    // from an interrupted owner. Only a single verified leaf can transfer
    // this way. A broken link or a mixed branch still takes the reset.
    mutating func acceptExitedLeaf(_ id: ProcessID, under parent: ProcessID, from branch: Self,
                                   point: WorkerPoint) -> Bool {
        guard !interrupted, branch.interrupted, point.parent == parent, parent.start <= id.start,
              usage[parent] != nil, usage[id] == nil, branch.trackedIdentities == [id],
              branch.pending.isEmpty, branch.outstanding.isEmpty,
              branch.separate.isEmpty, branch.unconfirmedChildren.isEmpty,
              let before = branch.usage[id], before.startTicks > 0, point.usage.continues(before),
              point.usage.childUser == before.childUser, point.usage.childSystem == before.childSystem,
              (branch.partialPaid[id]?.fromChildren ?? 0) == 0,
              let delta = point.usage.ownDelta(from: before) else { return false }
        let paid = branch.partialPaid[id]?.ticks ?? 0
        guard delta >= paid, lateCollectors[parent, default: 0].addChecked(delta - paid) else { return false }
        // Its whole checkpoint will be deducted at collection. Only the
        // part not yet paid by the donor is due as recovered seconds.
        usage[id] = point.usage
        parents[id] = parent
        return true
    }

    // Rejoin independently measured branches without treating either
    // lifetime as new CPU. If the endpoints differ, reconcile receipts
    // but do not publish a rate spanning two different intervals.
    // A branch of exited workers has only lifetimes left to deduct at a
    // later wait. Its older timestamp cannot stretch any live interval.
    mutating func join(_ branch: Self, exited: Bool = false) {
        usage.merge(branch.usage) { _, latest in latest }
        parents.merge(branch.parents) { _, latest in latest }
        pending.merge(branch.pending) { _, latest in latest }
        outstanding.merge(branch.outstanding) { _, latest in latest }
        partialPaid.merge(branch.partialPaid) { _, latest in latest }
        separate.merge(branch.separate) { _, latest in latest }
        unconfirmedChildren.merge(branch.unconfirmedChildren) { _, latest in latest }
        if interrupted || branch.interrupted || (time != branch.time && !exited) { interrupt() }
    }

    // A worker measured in another ledger was collected while this one
    // still awaits its parent. The worker's lifetime arrives inside that
    // parent's payment, so the measured part joins the parent's
    // reservation, wherever this ledger holds it. False when the record
    // is more than one plain reading or there is no such reservation.
    mutating func reserveCollected(_ worker: ProcessID, from record: Self, under parent: ProcessID) -> Bool {
        guard record.usage.count == 1, record.pending.isEmpty, record.outstanding.isEmpty,
              let reading = record.usage[worker], reading.startTicks > 0, let amount = reading.ticks,
              (record.partialPaid[worker]?.ticks ?? 0) == 0, usage[worker] == nil else { return false }
        func add(_ balance: inout AwaitingChild, _ child: ProcessID) -> Bool {
            let timed = balance.evidence?.minimumElapsed != nil
            if child == parent || balance.below[parent] != nil {
                guard child != worker, balance.below[worker] == nil,
                      !timed || balance.held.addChecked(amount) else { return false }
                balance.below[worker] = AwaitingChild.Hidden(parent: parent, floor: reading, amount: amount, gone: true)
                balance.ambiguous = true
                return true
            }
            // Or inside what this child, or a worker below it, awaited.
            for deeper in balance.owing.keys.sorted(by: { ($0.pid, $0.start) < ($1.pid, $1.start) }) {
                guard var entry = balance.owing[deeper], add(&entry, deeper) else { continue }
                guard balance.owed.addChecked(amount), !timed || balance.held.addChecked(amount) else { return false }
                balance.owing[deeper] = entry
                return true
            }
            for id in balance.below.keys.sorted(by: { ($0.pid, $0.start) < ($1.pid, $1.start) }) {
                guard var hidden = balance.below[id] else { continue }
                for deeper in hidden.owing.keys.sorted(by: { ($0.pid, $0.start) < ($1.pid, $1.start) }) {
                    guard var entry = hidden.owing[deeper], add(&entry, deeper) else { continue }
                    guard hidden.owed.addChecked(amount), hidden.amount.addChecked(amount),
                          !timed || balance.held.addChecked(amount) else { return false }
                    hidden.owing[deeper] = entry
                    balance.below[id] = hidden
                    return true
                }
            }
            return false
        }
        for collector in outstanding.keys.sorted(by: { ($0.pid, $0.start) < ($1.pid, $1.start) }) {
            for child in (outstanding[collector] ?? [:]).keys.sorted(by: { ($0.pid, $0.start) < ($1.pid, $1.start) }) {
                guard var balance = outstanding[collector]?[child], add(&balance, child) else { continue }
                var total = pending[collector] ?? 0
                guard total.addChecked(amount) else { return false }
                outstanding[collector]?[child] = balance
                pending[collector] = total
                return true
            }
        }
        return false
    }

    // An enclosing launcher and its other children may never have been
    // sampled before. Start their counters here. Only the measured branch
    // can supply a rate for the handoff interval.
    mutating func enclose(_ sample: TreeSample, checkpoints: [ProcessID: WorkerPoint]) -> Set<ProcessID> {
        var added = Set<ProcessID>()
        for (id, current) in sample.usage {
            separate.removeValue(forKey: id)
            guard usage[id] == nil, partialPaid[id] == nil, checkpoints[id] == nil,
                  current.startTicks < time else { continue }
            usage[id] = current
            added.insert(id)
        }
        // A verified process can lack counters on the last poll before
        // collection. Its old root had no parent in the old measurement.
        // Keep the newly verified edge so that the enclosing parent can
        // deduct the work already seen, even if both child and worker exit.
        if !sample.verifiedLinks.isEmpty {
            let attached = sample.tree.members.filter {
                !sample.tree.detached.contains($0.id) &&
                    (sample.usage[$0.id] != nil || sample.verifiedLinks.contains($0.id))
            }
            let ids = Dictionary(uniqueKeysWithValues: attached.map { ($0.id.pid, $0.id) })
            for row in attached where sample.verifiedLinks.contains(row.id) && row.id != sample.tree.root.id {
                guard let parent = ids[row.parent], parent.start <= row.id.start else { continue }
                separate.removeValue(forKey: row.id)
                _ = recordPartial(0, for: row.id, parent: parent)
            }
        }
        return added
    }

    private init(time: UInt64, usage: [ProcessID: Usage], parents: [ProcessID: ProcessID]) {
        self.time = time
        self.usage = usage
        self.parents = parents
    }

    func childCredit(root: ProcessID, parent: ProcessID) -> SeparateChild? {
        let start = knownStart(of: root)
        guard start != nil || partialPaid[root] != nil else { return nil }
        var lastSeen: UInt64 = 0
        var serviceLifetime: UInt64 = 0
        // Detached branches can no longer transfer to this collector.
        var total: UInt64 = 0
        var descendants: [ProcessID: Payment] = [:]
        for id in trackedIdentities {
            var current = id
            var depth = 0
            while current != root, let next = priorParent(of: current),
                  depth < parents.count + partialPaid.count {
                current = next
                depth += 1
            }
            guard current == root else { continue }
            if let item = partialEndpoint?.usage[id],
               usage[id].map(item.continues) ?? (item.startTicks >= time),
               let ticks = item.ticks {
                guard lastSeen.addChecked(ticks) else { return nil }
                if id == root { serviceLifetime = ticks }
            }
            var amount = usage[id]?.ticks ?? 0
            guard amount.addChecked(partialPaid[id]?.ticks ?? 0), amount.addChecked(pending[id] ?? 0),
                  total.addChecked(amount) else { return nil }
            if waitingAtEndpoint[id] != nil, partialEndpoint?.usage[id] == nil {
                guard lastSeen.addChecked(amount) else { return nil }
            }
            if id != root { descendants[id] = Payment(ticks: amount, parent: priorParent(of: id)) }
        }
        // A separately sampled service still transfers through its physical
        // parent. Keep its descendants distinct so a survivor can be removed
        // even if every intermediate service exits between these two polls.
        // The latest endpoint can omit peers. Only the amount above the
        // entire branch's paid lifetime is provably older than its wait.
        var earlier = lastSeen - min(lastSeen, total)
        var receiptLimits: [ProcessID: UInt64] = [:]
        for (id, branch) in separate where branch.parent == root || descendants[branch.parent] != nil {
            if !branch.receiptLimits.isEmpty { receiptLimits.merge(branch.receiptLimits, uniquingKeysWith: min) }
            guard earlier.addChecked(branch.unpaid(after: branch.transferable(at: id))) else { return nil }
            guard id != root, descendants[id] == nil, total.addChecked(branch.ticks) else { return nil }
            var own = branch.ticks
            for (member, payment) in branch.descendants {
                guard member != root, member != id, descendants[member] == nil,
                      payment.ticks <= own else { return nil }
                descendants[member] = payment
                own -= payment.ticks
            }
            descendants[id] = Payment(ticks: own, parent: branch.parent)
        }
        var ownPaid = usage[root]?.ownDelta(from: nil)
        if let paid = partialPaid[root], ownPaid != nil {
            guard ownPaid?.addChecked(paid.ticks - paid.fromChildren) == true else { return nil }
        }
        return SeparateChild(parent: parent, startTicks: start, ticks: total,
                             earlier: earlier, serviceLifetime: serviceLifetime, serviceOwnPaid: ownPaid,
                             descendants: descendants,
                             pendingWaits: pendingWaits(of: root),
                             ambiguous: unconfirmedChildren.values.contains { $0.parent == root },
                             receiptLimits: receiptLimits)
    }

    struct Interval {
        let confirmed: Double
        let uncertain: Double
        let uncertainSeconds: Double
        var transferShortfall = false
        var untimedTicks: UInt64 = 0
        var startupTicks: UInt64 = 0
        var handoffReceipts: UInt64 = 0
        var startup: Bool { startupTicks > 0 }
        var unplacedSeconds: Double { (Double(untimedTicks) + Double(startupTicks)) * MachClock.secondsPerTick }
        // Only set while reconciling the first clean reading.
        var recovery: Recovery?
    }

    struct Recovery {
        let unpaid: UInt64
        let latestChild: UInt64
        let latestExits: UInt64

        // Direct work appearing after a multi-poll absence and child CPU
        // already visible at the last endpoint have no one-second rate.
        // Report those as seconds, separate from this interval and its cap.
        func split(direct: UInt64) -> (exited: UInt64, recent: UInt64, older: UInt64) {
            guard unpaid >= direct else { return (0, 0, 0) }
            let exited = min(unpaid - direct, latestExits)
            let amount = unpaid - direct - exited
            let recent = min(amount, latestChild)
            return (exited, recent, amount - recent)
        }
    }

    // The full-tree calculation includes each retained process's own delta
    // since the last complete poll. Remove what we already displayed on
    // partial polls, in ticks. Retired children were reconciled against the
    // collector below and must not be deducted a second time here.
    private func recovery(observed: UInt64, unmatched: UInt64, latestChild: UInt64,
                          latestExits: UInt64) -> Recovery? {
        guard interrupted, continuous, partialEndpoint != nil else { return nil }
        var remaining = observed
        for payment in partialPaid.values {
            let own = payment.ticks - payment.fromChildren
            guard remaining >= own else { return nil }
            remaining -= own
        }
        guard remaining.addChecked(unmatched) else { return nil }
        return Recovery(unpaid: remaining, latestChild: latestChild, latestExits: latestExits)
    }

    func startupTicks(for id: ProcessID) -> UInt64? {
        startupExcluded[id]?.total
    }

    func processCPU(_ id: ProcessID, since old: Self) -> Double? {
        guard time > old.time, let ticks = usage[id]?.ownDelta(from: old.usage[id]) else { return nil }
        let withheld = startupExcluded[id]?.direct ?? 0
        guard withheld <= ticks else { return nil }
        return 100 * Double(ticks - withheld) / Double(time - old.time)
    }

    // Recheck the complete physical chain in the current verified rows.
    // A detached worker, a reused PID, or one that predates enumeration
    // cannot acquire its lifetime as new work on this path.
    private func bornDuringList(_ id: ProcessID, since old: Self) -> Bool {
        guard let begin = old.listBegan, begin < old.time, !old.interrupted else { return false }
        var current = id
        for _ in 0..<parents.count {
            guard let member = usage[current], member.startTicks >= begin,
                  !old.usage.keys.contains(where: { $0.pid == current.pid }),
                  let parent = parents[current], let owner = usage[parent],
                  owner.startTicks <= member.startTicks else { return false }
            if let previous = old.usage[parent] { return owner.continues(previous) }
            current = parent
        }
        return false
    }

    // A birth during the preceding clean enumeration has a known zero
    // point. Preserve it before interrupt() checks continuity so a missing
    // sibling cannot discard the whole tree. Validate every chain against
    // the original baseline first, independent of dictionary order.
    fileprivate mutating func includeBoundaryBirths(in sample: TreeSample, cpus: Int) -> [ProcessID: UInt64] {
        let live = sample.usage
        guard !interrupted, let begin = listBegan, begin < time, time < sample.time,
              live.contains(where: { usage[$0.key] == nil && (begin..<time).contains($0.value.startTicks) }),
              let now = Self(time: sample.time, usage: live, members: sample.tree.members) else { return [:] }
        var withheld: [ProcessID: UInt64] = [:]
        for (id, item) in live where item.startTicks < time && usage[id] == nil {
            guard now.bornDuringList(id, since: self), let ticks = item.ownDelta(from: nil) else { continue }
            withheld[id] = min(item.startupLimit(before: time, cpus: cpus), ticks)
        }
        for id in withheld.keys {
            guard let birth = live[id]?.startTicks else { continue }
            usage[id] = Usage(user: 0, system: 0, childUser: 0, childSystem: 0, footprint: 0,
                              startTicks: birth, childElapsed: 0, readTicks: birth)
            parents[id] = now.parents[id]
        }
        return withheld
    }

    // A helper and its descendants can all arrive inside the same enumeration.
    // Walk the physical tree twice. On the partial poll require a verified
    // identity for every missing counter. On recovery require the same edges
    // and ordered start ticks all the way back to a measured ancestor.
    private func birthEdges(in tree: RootTree, live: [ProcessID: Usage],
                            missing: Set<ProcessID>? = nil) -> [ProcessID: ProcessID] {
        let root = tree.root.id
        guard let begin = listBegan, begin < time, parents[root] == nil,
              let prior = usage[root], !prior.exited, !tree.root.zombie,
              !tree.detached.contains(root), !tree.groupMatches.contains(root),
              live[root].map({ !$0.exited && $0.continues(prior) }) ?? (missing?.contains(root) == true),
              tree.members.contains(where: { usage[$0.id] == nil }) else { return [:] }
        let children = Dictionary(grouping: tree.members, by: \.parent)
        let knownPIDs = Set(usage.keys.map(\.pid))
        var seen: Set<ProcessID> = [root]
        var stack = [(root, prior.startTicks, live[root] == nil)]
        var edges: [ProcessID: ProcessID] = [:]
        while let (owner, start, interruptedPath) = stack.popLast() {
            for row in children[owner.pid] ?? [] {
                let id = row.id
                guard id.start >= owner.start, !row.zombie, !tree.detached.contains(id),
                      !tree.groupMatches.contains(id), seen.insert(id).inserted else { continue }
                let now = live[id]
                let deferred = interruptedPath || now == nil
                guard now.map({ !$0.exited }) ?? (missing?.contains(id) == true) else { continue }
                if let before = usage[id] {
                    // Cross an unreadable helper only when it is the single
                    // missing counter. Avoid joining two holes in a chain.
                    guard parents[id] == owner, before.startTicks >= start, !before.exited,
                          now?.continues(before) ?? (missing?.count == 1) else { continue }
                    stack.append((id, before.startTicks, deferred))
                } else {
                    guard !knownPIDs.contains(id.pid) else { continue }
                    if let now {
                        guard now.startTicks >= start, (begin..<time).contains(now.startTicks) else { continue }
                    }
                    if missing != nil {
                        guard deferred, partialPaid[id] == nil, separate[id] == nil, pending[id] == nil,
                              outstanding[root]?[id] == nil, outstanding[owner]?[id] == nil,
                              unconfirmedChildren[id] == nil else { continue }
                    } else {
                        guard deferredBirths[id] == owner else { continue }
                        if let payment = partialPaid[id] {
                            // A retired child's payment can sit on a new
                            // shell whose own CPU has never been counted.
                            guard payment.parent == owner, payment.ticks == payment.fromChildren else { continue }
                            if payment.fromChildren > 0 {
                                // Require fresh child credit since the gap.
                                // interval() deducts this transfer exactly once.
                                guard let prior = partialEndpoint?.usage[id], let now, now.continues(prior),
                                      (now.childUser - prior.childUser) + (now.childSystem - prior.childSystem)
                                        >= payment.fromChildren else { continue }
                            }
                        }
                    }
                    edges[id] = owner
                    if let now {
                        stack.append((id, now.startTicks, deferred))
                    } else if missing?.count == 1 {
                        stack.append((id, start, deferred))
                    }
                }
            }
        }
        return edges
    }

    private func deferredEdges(in sample: TreeSample) -> [ProcessID: ProcessID] {
        guard !interrupted, sample.issues == [.unreadable], !sample.verifiedLinks.isEmpty,
              time < sample.time else { return [:] }
        return birthEdges(in: sample.tree, live: sample.usage, missing: sample.verifiedLinks)
    }

    // A matching clean poll can prove lifetime work, never its current rate.
    private func confirmsBirth(_ id: ProcessID, since old: Self, rechecked: ProcessID?,
                               point: WorkerPoint?) -> Bool {
        guard let owner = rechecked, parents[id] == owner, old.continuous,
              let last = old.partialEndpoint, last.time < time, let item = usage[id] else { return false }
        if let point, point.parent != owner || !item.continues(point.usage) { return false }
        return true
    }

    // A new helper can already be visible while both kernel lists still
    // omit its first worker. Record only direct helpers whose whole lifetime
    // began in the clean interval just accepted by the poll.
    mutating func rememberNewHelpers(root: ProcessID, since old: Self, workers: [ProcessID: WorkerPoint]) {
        guard let begin = listBegan, old.time <= begin, !old.interrupted,
              old.separate.isEmpty, let prior = old.usage[root], usage[root]?.continues(prior) == true else { return }
        for (id, parent) in parents where parent == root && old.usage[id] == nil {
            guard let helper = usage[id], !helper.exited, helper.startTicks >= old.time,
                  helper.startTicks < begin, helper.childUser == 0, helper.childSystem == 0,
                  (helper.childElapsed ?? 0) == 0, pending[id] == nil, outstanding[id] == nil,
                  workers[id] == nil else { continue }
            newHelpers.insert(id)
        }
        // Filter once for the whole launch, even for a wide fan-out.
        guard !newHelpers.isEmpty else { return }
        newHelpers.subtract(parents.values)
        for point in workers.values {
            if let parent = point.parent { newHelpers.remove(parent) }
        }
        let previousPIDs = Set(old.usage.keys.map(\.pid))
        newHelpers = newHelpers.filter { !previousPIDs.contains($0.pid) }
    }

    // A pre-list birth alone proves nothing. Require an unchanged helper
    // and root and an unpaid live leaf. Only the leaf's own time qualifies.
    private func firstLeaf(_ id: ProcessID, since old: Self, workers: [ProcessID: WorkerPoint]) -> Bool {
        guard !old.newHelpers.isEmpty, !old.interrupted, old.separate.isEmpty,
              let helper = parents[id], old.newHelpers.contains(helper),
              let root = old.parents[helper], parents[helper] == root,
              let prior = old.usage[root], usage[root]?.continues(prior) == true,
              let launch = old.usage[helper], let live = usage[helper], !live.exited, live.continues(launch),
              let leaf = usage[id], !leaf.exited, leaf.startTicks >= launch.startTicks,
              leaf.childUser == 0, leaf.childSystem == 0, (leaf.childElapsed ?? 0) == 0,
              !parents.values.contains(id), workers[id] == nil,
              !old.usage.keys.contains(where: { $0.pid == id.pid }) else { return false }
        if let checkpoint = workers[helper] {
            guard checkpoint.parent == root, checkpoint.usage.continues(launch),
                  live.continues(checkpoint.usage) else { return false }
        }
        return true
    }

    mutating func interval(since old: Self, cpus: Int, workers: [ProcessID: WorkerPoint] = [:],
                           collected: Set<ProcessID> = [], exits: [ProcessID: Usage] = [:],
                           unconfirmed: Set<ProcessID> = [], tree: RootTree? = nil,
                           handoffTimes: [ProcessID: UInt64] = [:]) -> Interval? {
        guard time > old.time else { return nil }
        var observed: UInt64 = 0
        var unmatched: UInt64 = 0
        var handoffReceipts: UInt64 = 0
        var latestChild: UInt64 = 0
        var latestExits: UInt64 = 0
        var exitWork: [ProcessID: UInt64] = [:]
        var due: [ProcessID: UInt64] = [:]
        var final: [ProcessID: UInt64] = [:]
        var earlierWaits: [ProcessID: UInt64] = [:]
        var open: [ProcessID: [ProcessID: AwaitingChild]] = [:]
        var shortfall = false
        // Count direct receipts before evaluating any possible wait. The
        // worker walk is unordered, and the branch under test must never
        // serve as its own sibling. Never roll descendants into this floor.
        var known: [ProcessID: (cpu: UInt64, elapsed: UInt64)] = [:]
        var counted: [ProcessID: (parent: ProcessID, cpu: UInt64, elapsed: UInt64)] = [:]
        func includeCollected(_ child: ProcessID, _ item: Usage, by parent: ProcessID) {
            guard !old.interrupted, counted[child] == nil, let ticks = item.ticks,
                  let elapsed = item.minimumElapsed else { return }
            var lower = known[parent] ?? (cpu: 0, elapsed: 0)
            guard lower.cpu.addChecked(ticks), lower.elapsed.addChecked(elapsed) else { return }
            known[parent] = lower
            counted[child] = (parent, ticks, elapsed)
        }
        func siblings(of child: ProcessID, at parent: ProcessID) -> (cpu: UInt64, elapsed: UInt64) {
            guard let all = known[parent] else { return (0, 0) }
            guard let own = counted[child], own.parent == parent else { return all }
            return (all.cpu - own.cpu, all.elapsed - own.elapsed)
        }
        // Another failed lookup can coincide with the actual wait. Keep
        // that receipt marked even if the first one used the whole payment.
        let uncertainCollectors = Set(old.unconfirmedChildren.compactMap { id, record -> ProcessID? in
            guard let current = usage[record.parent], !collected.contains(id) else { return record.parent }
            guard unconfirmed.contains(id), let paid = record.consumed,
                  let prior = old.usage[record.parent] else { return nil }
            return current.excludes(paid, since: prior, otherCPU: 0, otherElapsed: 0) ? nil : record.parent
        })
        var restored: [ProcessID: (amount: UInt64, children: [ProcessID: AwaitingChild])] = [:]
        // A hidden worker's reservation can also cover payments it awaited
        // and workers below it. The only doubt then is what it had
        // collected unseen. Its verified live return settles that: nothing
        // had passed through it yet. Returns the whole amount reserved for
        // the branch when the worker, and every worker below it that is
        // listed again, is the same live process on its saved link.
        func returned(_ child: ProcessID, _ balance: AwaitingChild, under parent: ProcessID) -> UInt64? {
            guard !balance.ambiguous || (!balance.otherDoubt && (!balance.below.isEmpty || balance.owed > 0)),
                  balance.earlier == 0,
                  !collected.contains(child), exits[child] == nil,
                  parents[child] == parent,
                  let floor = balance.evidence, !floor.exited, floor.startTicks > 0,
                  floor.startTicks == balance.startTicks, var total = floor.ticks,
                  let live = usage[child], !live.exited, live.continues(floor),
                  total.addChecked(balance.owed) else { return nil }
            // A worker can be measured before the collector returns. Retire its
            // nested reservation only if that intermediate reading still fits
            // between the saved and current live counters of the same process.
            if let prior = old.usage[child] {
                guard old.usage[parent] == nil, old.priorParent(of: child) == nil,
                      old.missingCollectors[child] == parent.pid,
                      old.partialPaid[child] == nil,
                      balance.owed == 0, balance.owing.isEmpty, !prior.exited,
                      prior.continues(floor), live.continues(prior) else { return nil }
            }
            // A checkpoint may already include children collected during
            // the interruption. Match the exact reservation before treating
            // those transfers as part of this live worker's lifetime.
            if !balance.below.isEmpty, balance.owed == 0, balance.owing.isEmpty,
               balance.held > 0, balance.held <= total, var paid = floor.ownDelta(from: nil) {
                let settled = balance.below.allSatisfy { id, hidden in
                    hidden.parent == child && hidden.gone && hidden.owed == 0 && hidden.owing.isEmpty &&
                        usage[id] == nil && old.usage[id] == nil && paid.addChecked(hidden.amount)
                }
                if settled, paid == balance.held { return paid }
            }
            if old.usage[child] != nil && !balance.below.isEmpty { return nil }
            for (id, hidden) in balance.below {
                guard hidden.parent == child || balance.below[hidden.parent] != nil,
                      total.addChecked(hidden.amount) else { return nil }
                guard let now = usage[id] else { continue }
                guard !collected.contains(id), exits[id] == nil, old.usage[id] == nil,
                      parents[id] == hidden.parent, usage[hidden.parent] != nil,
                      !now.exited, !hidden.floor.exited, !hidden.gone, now.continues(hidden.floor) else { return nil }
            }
            return total
        }
        // Only the returned workers' own lifetimes are back in usage.
        // Whatever they awaited, and every worker still missing below
        // them, is reserved again one level down, under the worker whose
        // wait will actually collect it. A worker that was already
        // collected is inside its parent's first reading back. Under a
        // parent that is still missing it has not arrived anywhere yet,
        // so it stays in that parent's reservation.
        func restore(_ child: ProcessID, _ balance: AwaitingChild, timed: Bool) {
            var back = [child: (owed: balance.owed, owing: balance.owing)]
            for (id, hidden) in balance.below where usage[id] != nil { back[id] = (hidden.owed, hidden.owing) }
            let away = balance.below.keys.filter { usage[$0] == nil }
            for (worker, item) in back {
                var amount = item.owed
                var children = item.owing
                for id in away {
                    guard let top = balance.below[id], top.parent == worker, !top.gone else { continue }
                    var entry = AwaitingChild(startTicks: top.floor.startTicks)
                    var subtotal = top.amount
                    var stack = [id]
                    while let next = stack.popLast() {
                        for deeper in away {
                            guard let hidden = balance.below[deeper], hidden.parent == next,
                                  subtotal.addChecked(hidden.amount) else { continue }
                            entry.below[deeper] = hidden
                            stack.append(deeper)
                        }
                    }
                    guard amount.addChecked(subtotal) else { continue }
                    entry.evidence = top.floor
                    entry.held = timed ? subtotal : 0
                    entry.owed = top.owed
                    entry.owing = top.owing
                    entry.ambiguous = !entry.below.isEmpty || top.owed > 0
                    children[id] = entry
                }
                // A worker it awaited may be back on this same poll.
                for (id, entry) in children where usage[id] != nil {
                    guard let total = returned(id, entry, under: worker),
                          entry.held == total || (!timed && entry.held == 0 && children.count == 1 && amount == total),
                          total <= amount else { continue }
                    amount -= total
                    children[id] = nil
                    restore(id, entry, timed: timed)
                }
                if amount > 0 { restored[worker] = (amount, children) }
            }
        }
        for (parent, ticks) in old.pending where usage[parent] != nil {
            var unresolved = old.outstanding[parent] ?? [:]
            var remaining = ticks
            // A missed lookup can look like an exit. Once the same live
            // child is measured under the same collector, its lifetime is
            // back in usage. Cancel only its reservation. Charging final
            // here would swallow a sibling's wait, and leaving it pending
            // would deduct the child twice when it eventually exits.
            for (child, balance) in unresolved where usage[child] != nil {
                guard let prior = old.usage[parent], prior.startTicks > 0, !prior.exited,
                      let collector = usage[parent], !collector.exited, collector.continues(prior),
                      let floor = balance.evidence,
                      let total = returned(child, balance, under: parent) else { continue }
                // Without elapsed counters the payment is pooled. Only an
                // intact balance for one branch identifies its entire share.
                let sole = floor.minimumElapsed == nil && balance.held == 0 &&
                    old.outstanding[parent]?.count == 1 && ticks == total
                guard (balance.held == total || sole), total <= remaining else { continue }
                remaining -= total
                unresolved[child] = nil
                restore(child, balance, timed: floor.minimumElapsed != nil)
            }
            // A missing worker that became a separate terminal under
            // its original launcher is now covered by that terminal's
            // verified payment. Retire just the identical direct portion
            // before processing a wait, leaving sibling reservations intact.
            for (child, balance) in unresolved where old.separate[child] != nil {
                guard !balance.ambiguous, balance.earlier == 0, balance.below.isEmpty,
                      balance.owed == 0, let floor = balance.evidence, !floor.exited,
                      floor.startTicks > 0, floor.startTicks == balance.startTicks,
                      floor.ticks == balance.held, balance.held > 0, balance.held <= remaining,
                      let service = old.separate[child], service.parent == parent,
                      !service.ambiguous, service.startTicks == floor.startTicks,
                      let paid = service.serviceOwnPaid, paid >= balance.held,
                      let prior = old.usage[parent], prior.startTicks > 0, !prior.exited,
                      let collector = usage[parent], !collector.exited, collector.continues(prior) else { continue }
                remaining -= balance.held
                unresolved[child] = nil
            }
            for (child, balance) in unresolved where collected.contains(child) {
                guard balance.held <= remaining else { return nil }
                remaining -= balance.held
                guard final[parent, default: 0].addChecked(balance.held) else { return nil }
                if balance.earlier > 0 {
                    guard earlierWaits[parent, default: 0].addChecked(balance.earlier) else { return nil }
                }
                if !balance.ambiguous, balance.held > 0, let item = balance.evidence,
                   item.startTicks == balance.startTicks, old.usage[child] == nil,
                   workers[child] == nil {
                    includeCollected(child, item, by: parent)
                }
                shortfall = shortfall || balance.ambiguous
                unresolved[child] = nil
            }
            if unresolved.isEmpty && old.outstanding[parent] != nil {
                guard final[parent, default: 0].addChecked(remaining) else { return nil }
            } else {
                due[parent] = remaining
                open[parent] = unresolved
            }
        }
        var valid = true
        func transferParent(of id: ProcessID) -> ProcessID? {
            if let point = workers[id] { return point.parent }
            return old.priorParent(of: id)
        }
        for id in collected where usage[id] == nil && !uncertainCollectors.contains(id) {
            guard let before = old.usage[id], let parent = old.priorParent(of: id),
                  transferParent(of: id) == parent, usage[parent] != nil else { continue }
            includeCollected(id, before, by: parent)
        }

        var collectedBelow: [ProcessID: UInt64] = [:]
        var untimed: UInt64 = 0
        for amount in old.lateCollectors.values {
            guard unmatched.addChecked(amount), untimed.addChecked(amount) else { return nil }
        }
        var startup: UInt64 = 0
        var provisional: [ProcessID: UnconfirmedChild] = [:]
        var unassigned: [ProcessID: UInt64] = [:]
        for (child, record) in old.unconfirmedChildren {
            // The worker is still awaiting collection after another parent
            // read. Restore its payment for the real wait, and return the
            // earlier deduction as seconds, never as a new burst.
            guard !old.interrupted, let paid = record.consumed, let amount = paid.ticks,
                  let exit = exits[child], exit.exited, exit.continues(paid),
                  let start = paid.exited ? paid.exitTicks : paid.readTicks, let end = exit.exitTicks, end >= start,
                  let prior = old.usage[record.parent], let parent = usage[record.parent],
                  parent.continues(prior), !collected.contains(child), usage[child] == nil,
                  old.usage[child] == nil, (open[record.parent]?[child]?.held ?? 0) == 0 else { continue }
            // Several unreadable workers can fit one receipt individually
            // but not together. First reassign any unspent group credit.
            // Only the excess proves an earlier deduction. Never take a
            // sibling's sealed payment, or spend the same balance twice.
            if unassigned[record.parent] == nil {
                var unused = due[record.parent] ?? 0
                if let children = open[record.parent] {
                    for balance in children.values {
                        guard balance.held <= unused else { return nil }
                        unused -= balance.held
                    }
                }
                unassigned[record.parent] = unused
            }
            let available = min(amount, unassigned[record.parent] ?? 0)
            unassigned[record.parent, default: 0] -= available
            let restored = amount - available
            guard unmatched.addChecked(restored), untimed.addChecked(restored),
                  due[record.parent, default: 0].addChecked(restored) else { return nil }
            open[record.parent, default: [:]][child] = AwaitingChild(
                startTicks: paid.startTicks, held: amount, evidence: paid)
        }
        for (child, var prior) in old.separate where usage[child] == nil {
            if prior.checkpointTicks > 0 {
                guard unmatched.addChecked(prior.checkpointTicks),
                      untimed.addChecked(prior.checkpointTicks) else { return nil }
                prior.checkpointTicks = 0
            }
            if !prior.pendingWaits.isEmpty, collected.contains(child) || exits[child] != nil {
                var skipped = Set<ProcessID>()
                for wait in prior.pendingWaits {
                    if wait.skipped(final: exits[child], collector: usage[prior.parent],
                                    prior: old.usage[prior.parent], siblings: siblings(of: child, at: prior.parent)) {
                        if let branch = wait.branch {
                            skipped.insert(branch)
                        } else {
                            guard prior.ticks >= wait.amount else { return nil }
                            prior.ticks -= wait.amount
                        }
                    } else {
                        prior.ambiguous = true
                    }
                }
                // Remove the identity and its attached subtree together.
                // A later reappearance must not remove it a second time.
                if !skipped.isEmpty { prior.excludeSurvivors(skipped.contains) }
                prior.pendingWaits.removeAll()
            }
            if let exit = exits[child], exit.exited, exit.startTicks == prior.startTicks,
               var limit = exit.ticks {
                prior.serviceLifetime = max(prior.serviceLifetime, limit)
                // A service that has left the roster has no current rate.
                // Return its verified last work as seconds at the first
                // sealed read. Reserve the same amount for the real wait.
                if let paid = prior.serviceOwnPaid, let own = exit.ownDelta(from: nil), own > paid {
                    let extra = own - paid
                    if !old.interrupted, usage[prior.parent] != nil {
                        guard unmatched.addChecked(extra), untimed.addChecked(extra),
                              prior.ticks.addChecked(extra) else { return nil }
                        prior.serviceOwnPaid = own
                    } else {
                        limit -= extra
                    }
                }
                if prior.ticks > limit {
                    prior.receiptLimits[child] = limit
                    prior.ambiguous = true
                }
            }
            if collected.contains(child) {
                let payment = prior.transferable(at: child)
                shortfall = shortfall || prior.ambiguous || payment < prior.ticks
                let earlier = prior.unpaid(after: payment)
                if earlier > 0 {
                    guard earlierWaits[prior.parent, default: 0].addChecked(earlier) else { return nil }
                }
                if usage[prior.parent] != nil {
                    guard final[prior.parent, default: 0].addChecked(payment) else { return nil }
                } else {
                    guard collectedBelow[prior.parent, default: 0].addChecked(payment) else { return nil }
                }
            } else if usage[prior.parent] != nil {
                separate[child] = prior
            }
        }

        // A collector seen at the partial endpoint can itself disappear
        // before recovery. Its increase in child CPU was already there.
        // Remove any payments that could explain that increase, including
        // absent descendants in the walk below. Never use own CPU here,
        // which is accounted for separately by the worker checkpoints.
        var receipts: [ProcessID: UInt64] = [:]
        var settled: [ProcessID: UInt64] = [:]
        if let endpoint = old.partialEndpoint {
            for (id, last) in endpoint.usage where usage[id] == nil && (collected.contains(id) || exits[id] != nil) {
                guard let before = old.usage[id], last.continues(before) else { continue }
                var amount = last.childUser - before.childUser
                guard amount.addChecked(last.childSystem - before.childSystem) else { return nil }
                for debt in [old.pending[id], old.partialPaid[id]?.fromChildren, collectedBelow[id]] {
                    amount -= min(amount, debt ?? 0)
                }
                if amount > 0 { receipts[id] = amount }
            }
        }

        // An entire branch may exit between reads. Roll each vanished process's
        // old lifetime plus any outstanding transfers up to its surviving parent.
        // Child counters already included in the old lifetime must not reappear.
        for id in old.trackedIdentities.union(workers.keys) where usage[id] == nil {
            let previous = old.usage[id]
            var covered = previous?.ticks ?? 0
            guard covered.addChecked(old.pending[id] ?? 0),
                  covered.addChecked(old.partialPaid[id]?.fromChildren ?? 0),
                  covered.addChecked(collectedBelow[id] ?? 0) else { return nil }
            if let point = workers[id], previous != nil || point.usage.startTicks >= old.time,
               let delta = point.usage.ownDelta(from: previous) {
                guard observed.addChecked(delta), covered.addChecked(delta) else { return nil }
            }
            // A matching exit record can contain CPU spent after the
            // worker's last live checkpoint. Account once, even if its
            // parent will never wait. Only the process's own increase
            // between a verified live reading and an exit inside this
            // interval is direct. Older CPU stays separate.
            if let previous, let parent = transferParent(of: id),
               let exit = old.waitingAtEndpoint[id] ?? (usage[parent] != nil ? exits[id] : nil),
               exit.exited, exit.continues(previous), let end = exit.exitTicks, end >= old.time,
               let extra = exit.ownDelta(from: workers[id]?.usage ?? previous), extra > 0 {
                var fresh: UInt64 = 0
                if end <= time {
                    if let endpoint = old.partialEndpoint {
                        if end >= endpoint.time, let start = endpoint.usage[id],
                           let recent = exit.ownDelta(from: start) {
                            fresh = min(extra, recent)
                        }
                    } else if !old.interrupted {
                        fresh = extra
                    }
                }
                guard covered.addChecked(extra), observed.addChecked(fresh), latestExits.addChecked(fresh),
                      unmatched.addChecked(extra - fresh), untimed.addChecked(extra - fresh) else { return nil }
                // A handoff can break the tree's clock without invalidating
                // this worker's own two readings. Save only unpaid CPU that
                // fits between the verified reading and the matching exit.
                if old.interrupted, !old.continuous, old.partialPaid[id]?.ticks == 0,
                   let read = previous.readTicks, read <= end, end <= time,
                   Double(extra) <= Double(end - read) * Double(cpus) {
                    exitWork[id] = extra
                }
            }
            var branch = id
            var ancestor = transferParent(of: id)
            var seen: Set<ProcessID> = [id]
            while let parent = ancestor, seen.insert(parent).inserted {
                if let amount = receipts[parent], old.partialEndpoint?.usage[branch] == nil,
                   old.waitingAtEndpoint[branch] == nil {
                    receipts[parent] = amount - min(amount, covered)
                }
                if usage[parent] != nil {
                    var ambiguous = uncertainCollectors.contains(id)
                    let uncertain = ambiguous
                    if old.pending[id] != nil {
                        for wait in old.pendingWaits(of: id, checkpoint: workers[id]?.usage) {
                            let receiver = collected.contains(branch) ? usage[parent] : nil
                            if wait.skipped(final: exits[id], collector: receiver, prior: old.usage[parent],
                                            siblings: siblings(of: branch, at: parent)) {
                                guard covered >= wait.amount else { return nil }
                                covered -= wait.amount
                            } else {
                                ambiguous = true
                            }
                        }
                    }
                    // Both processes may have disappeared without a poll
                    // in between. An exit record, or a collection too small
                    // for both lifetimes, can still prove a skipped wait.
                    if id != branch, covered > 0,
                       let wait = old.waitPath(from: id, through: branch, amount: covered, points: workers,
                                               parent: transferParent) {
                        let receiver = collected.contains(branch) ? usage[parent] : nil
                        if wait.skipped(final: exits[branch], collector: receiver, prior: old.usage[parent],
                                        siblings: siblings(of: branch, at: parent)) {
                            covered = 0
                            ambiguous = false
                        } else {
                            ambiguous = true
                        }
                    }
                    // Only this direct child can deliver the branch to its
                    // surviving parent. Once collected, any shortfall went
                    // elsewhere (for example, launchd after a cancellation).
                    if collected.contains(branch) {
                        if let earlier = earlierWaits[id] {
                            guard earlierWaits[parent, default: 0].addChecked(earlier) else { return nil }
                        }
                        if id == branch, old.retiredAtEndpoint.contains(id),
                           let prior = previous?.ticks, old.priorParent(of: id) == parent {
                            guard settled[parent, default: 0].addChecked(min(covered, prior)) else { return nil }
                        }
                        shortfall = shortfall || ambiguous
                        guard final[parent, default: 0].addChecked(covered) else { return nil }
                    } else {
                        guard due[parent, default: 0].addChecked(covered) else { return nil }
                        let start = workers[branch]?.usage.startTicks ?? old.usage[branch]?.startTicks
                        var balance = open[parent]?[branch] ?? AwaitingChild(startTicks: start)
                        var itemized = false
                        // The wrapper has yet to transfer the service.
                        // Leave independent jobs at the parent untouched.
                        if let earlier = earlierWaits[id], !balance.earlier.addChecked(earlier) { return nil }
                        if let exit = exits[branch] {
                            guard balance.held.addChecked(covered) else { return nil }
                            balance.evidence = exit
                            balance.startTicks = exit.startTicks
                        } else if unconfirmed.contains(branch),
                                  let floor = workers[branch]?.usage ?? old.usage[branch],
                                  floor.startTicks == start {
                            // Itemize each part only when it is exactly the
                            // worker's last reading plus what it awaited.
                            // Anything else stays unresolved.
                            let owed = old.pending[id] ?? 0
                            var exact = false
                            let own = workers[id]?.usage ?? previous
                            if covered > 0, let own, own.startTicks > 0, var sum = own.ticks, sum.addChecked(owed) {
                                exact = sum == covered
                            }
                            if floor.minimumElapsed != nil {
                                guard balance.held.addChecked(covered) else { return nil }
                                balance.evidence = floor
                            } else if id == branch, exact, balance.held == 0 {
                                // Enough to recognize a live return, never
                                // grounds to reserve a wait receipt.
                                balance.evidence = floor
                            }
                            if exact, id == branch {
                                if owed > 0 {
                                    balance.owed = owed
                                    balance.owing = old.outstanding[id] ?? [:]
                                    itemized = !uncertain
                                }
                            } else if exact, let own, let link = transferParent(of: id) {
                                balance.below[id] = AwaitingChild.Hidden(parent: link, floor: own, amount: covered, owed: owed,
                                                                         owing: old.outstanding[id] ?? [:],
                                                                         gone: collected.contains(id))
                                itemized = !uncertain
                            }
                        }
                        if ambiguous && !itemized { balance.otherDoubt = true }
                        balance.ambiguous = balance.ambiguous || ambiguous
                        open[parent, default: [:]][branch] = balance
                    }
                    break
                }
                branch = parent
                ancestor = transferParent(of: parent)
            }
        }

        for (id, amount) in receipts where amount > 0 {
            if let parent = transferParent(of: id), usage[parent] != nil {
                if collected.contains(id) {
                    guard earlierWaits[parent, default: 0].addChecked(amount) else { return nil }
                } else {
                    if let prior = open[parent]?[id]?.earlier {
                        open[parent]?[id]?.earlier = max(prior, amount)
                    }
                }
            }
        }

        let rechecked: [ProcessID: ProcessID]
        if !old.deferredBirths.isEmpty, let tree {
            rechecked = old.birthEdges(in: tree, live: usage)
        } else { rechecked = [:] }
        var remaining: [ProcessID: UInt64] = [:]
        for (id, item) in usage {
            let previous = old.usage[id]
            let last = old.partialEndpoint?.usage[id]
            if let last, !item.continues(last) { valid = false }
            var allowance: UInt64 = 0
            if previous == nil && item.startTicks < old.time &&
               !confirmsBirth(id, since: old, rechecked: rechecked[id], point: workers[id]) {
                guard bornDuringList(id, since: old) || firstLeaf(id, since: old, workers: workers) else {
                    // The parent's older counters are unknown. Its current
                    // reading cannot include a child still waiting at this
                    // endpoint. Keep only those exact, verified exit payments.
                    if old.interrupted, let children = open[id] {
                        var waits: [ProcessID: AwaitingChild] = [:]
                        var amount: UInt64 = 0
                        for (child, balance) in children {
                            guard let exit = exits[child], exit.exited, exit.startTicks == balance.startTicks,
                                  old.partialPaid[child]?.parent == id, old.usage[child]?.startTicks == exit.startTicks,
                                  balance.held > 0, balance.held == exit.ticks, !balance.ambiguous else { continue }
                            guard amount.addChecked(balance.held) else { return nil }
                            waits[child] = balance
                        }
                        if amount > 0 {
                            remaining[id] = amount
                            open[id] = waits
                        }
                    }
                    valid = false
                    continue
                }
                allowance = item.startupLimit(before: old.time, cpus: cpus)
            }
            if let ticks = item.ownDelta(from: previous) {
                let withheld = min(allowance, ticks)
                if withheld > 0 {
                    startupExcluded[id] = (withheld, withheld)
                    allowance -= withheld
                    guard startup.addChecked(withheld) else { return nil }
                }
                guard observed.addChecked(ticks - withheld) else { return nil }
            } else { valid = false }
            let user = previous?.childUser ?? 0, system = previous?.childSystem ?? 0
            guard item.childUser >= user, item.childSystem >= system else {
                valid = false
                continue
            }
            let total = (item.childUser - user) + (item.childSystem - system)
            // A collected launcher may have exited before its workers. If
            // less arrived than we saw, this same counter could also include
            // unrelated short jobs. Retire the debt, keep the measured lower
            // bound and flag only this poll. Never add back a guessed amount.
            var transferred = final[id] ?? 0
            // Workers retired during a partial run may have been paid while
            // this collector was still alive. Its child counter includes them.
            guard transferred.addChecked(old.partialPaid[id]?.fromChildren ?? 0) else { return nil }
            if total < transferred { shortfall = true }
            let credit = total - min(total, transferred)
            var covered = due[id] ?? 0
            var reserved: UInt64 = 0
            if let children = open[id] {
                let lower = known[id] ?? (cpu: 0, elapsed: 0)
                let comparable: Bool
                if let elapsed = item.childElapsed, let last = previous?.childElapsed, elapsed >= last {
                    comparable = total >= lower.cpu && elapsed - last >= lower.elapsed
                } else {
                    comparable = false
                }
                for (child, balance) in children where balance.held > 0 {
                    if let exit = exits[child] {
                        var held = balance.held
                        // A lost final read may resolve a poll later. Pay
                        // only verified extra own work, once, as seconds.
                        if !old.interrupted, !balance.ambiguous, let floor = balance.evidence,
                           !floor.exited, floor.ticks == held, let began = floor.readTicks,
                           exit.startTicks == balance.startTicks, exit.continues(floor),
                           let ended = exit.exitTicks, ended >= began, exit.exited,
                           let extra = exit.ownDelta(from: floor), extra > 0 {
                            guard covered.addChecked(extra), held.addChecked(extra),
                                  unmatched.addChecked(extra), untimed.addChecked(extra) else { return nil }
                            open[id]?[child]?.held = held
                        }
                        // Several workers may each fit this receipt while
                        // their sum cannot. Cap once for the whole branch.
                        if exit.exited, exit.startTicks == balance.startTicks,
                           let limit = exit.ticks, held > limit {
                            guard covered >= held else { return nil }
                            covered -= held - limit
                            held = limit
                            open[id]?[child]?.held = held
                            open[id]?[child]?.ambiguous = true
                            open[id]?[child]?.otherDoubt = true
                        }
                        open[id]?[child]?.evidence = exit
                        guard reserved.addChecked(held) else { return nil }
                    } else if balance.owed > 0, !balance.otherDoubt,
                              let previous, item.continues(previous),
                              let floor = balance.evidence, !floor.exited, floor.startTicks > 0,
                              balance.owing.contains(where: { worker, payment in
                                  guard payment.held > 0, let prior = payment.evidence, !prior.exited,
                                        let live = usage[worker], !live.exited, live.continues(prior) else { return false }
                                  return tree?.members.contains { $0.id == worker && $0.parent == child.pid } == true
                              }) {
                        // A still-live worker names this absent collector as
                        // its parent. The collector cannot have exited into
                        // this receipt. Retain its branch for its real wait.
                        guard reserved.addChecked(balance.held) else { return nil }
                    } else if let previous, let floor = balance.evidence, floor.minimumElapsed != nil,
                              item.excludes(floor, since: previous, otherCPU: comparable ? lower.cpu : 0,
                                            otherElapsed: comparable ? lower.elapsed : 0) {
                        // A wait racing the post-parent lookup can make
                        // the worker unreadable. Neither a smaller CPU
                        // receipt nor a shorter lifetime can include it.
                        guard reserved.addChecked(balance.held) else { return nil }
                    } else {
                        if unconfirmed.contains(child), !old.interrupted, !balance.ambiguous,
                           let floor = balance.evidence, floor.minimumElapsed != nil, floor.ticks == balance.held,
                           let previous, item.continues(previous) {
                            let prior = old.outstanding[id]?[child]
                            let pending = prior?.held == balance.held && prior?.startTicks == floor.startTicks
                            let direct = old.priorParent(of: child) == id && old.usage[child].map(floor.continues) == true
                            let checkpoint = workers[child]?.parent == id && old.usage[child] == nil &&
                                floor.startTicks >= old.time
                            if direct || pending || checkpoint {
                                provisional[child] = UnconfirmedChild(parent: id, startTicks: floor.startTicks,
                                                                      consumed: floor)
                            }
                        }
                        open[id]?[child]?.held = 0
                        open[id]?[child]?.evidence = nil
                        open[id]?[child]?.below = [:]
                        shortfall = true
                    }
                }
            }
            guard reserved <= covered else { return nil }
            let used = min(credit, covered - reserved)
            if used < covered || open[id]?.values.contains(where: { $0.earlier > 0 }) == true {
                remaining[id] = covered - used
            }
            if credit > used {
                if uncertainCollectors.contains(id) { shortfall = true }
                let excluded = min(allowance, credit - used)
                guard startup.addChecked(excluded) else { return nil }
                if excluded > 0 {
                    startupExcluded[id, default: (0, 0)].total += excluded
                }
                let excess = credit - used - excluded
                guard unmatched.addChecked(excess) else { return nil }
                // On a mixed-clock handoff, reserve only the remainder after
                // all previous work was deducted on a real, fresh collector.
                if handoffTimes[id] != nil, previous != nil, !uncertainCollectors.contains(id) {
                    guard handoffReceipts.addChecked(excess) else { return nil }
                }
                // Keep earlier service work out of the current percentage.
                // A simultaneous independent job can still contribute.
                // A late leaf can also have run after its checkpoint.
                // Its collector's surplus has no reliable start time.
                let carried = old.lateCollectors[id] != nil ? excess : min(excess, earlierWaits[id] ?? 0)
                guard untimed.addChecked(carried) else { return nil }
                if excess > 0, let endpoint = old.partialEndpoint {
                    // Limit each collector independently. A recent wait on
                    // one branch cannot make another branch's old work new.
                    guard last != nil || item.startTicks >= endpoint.time else { continue }
                    guard last.map(item.continues) ?? true else { continue }
                    let delta = (item.childUser - (last?.childUser ?? 0)) +
                        (item.childSystem - (last?.childSystem ?? 0))
                    // The latest wait may consist entirely of a worker we
                    // paid earlier. Only its surplus over all outstanding
                    // payments is guaranteed to have arrived this poll.
                    var earlier = total - min(total, delta)
                    earlier -= min(earlier, settled[id] ?? 0)
                    let recent = excess - min(excess, earlier)
                    guard latestChild.addChecked(recent - min(recent, carried)) else { return nil }
                }
            }
        }
        for (worker, item) in restored {
            guard remaining[worker, default: 0].addChecked(item.amount) else { return nil }
            open[worker, default: [:]].merge(item.children) { current, _ in current }
        }
        // Keep transfer balances across a display gap even when the CPU rate
        // must reset. A later wait must not resurrect already observed work.
        pending = remaining
        if !remaining.isEmpty, let tree {
            for row in tree.members where row.id != tree.root.id && usage[row.id] != nil &&
                parents[row.id] == nil && row.parent > 1 {
                missingCollectors[row.id] = row.parent
            }
        }
        outstanding = open.filter { remaining[$0.key] != nil }
        // Only report recovered time if the very same exit is also
        // reserved against its parent's next wait.
        for (id, extra) in exitWork {
            guard let parent = transferParent(of: id), let held = outstanding[parent]?[id],
                  let exit = exits[id], exit.startTicks == held.startTicks,
                  exit.ticks == held.held, !held.ambiguous else { continue }
            guard interruptedExits.addChecked(extra) else { return nil }
        }
        let elapsed = Double(time - old.time)
        let direct = 100 * Double(observed) / elapsed
        let unknown = 100 * Double(unmatched - untimed) / elapsed
        let limit = Double(cpus) * 100
        guard valid, direct <= limit else { return nil }
        unconfirmedChildren = provisional
        return Interval(confirmed: direct, uncertain: unknown,
                        uncertainSeconds: Double(unmatched - untimed) * MachClock.secondsPerTick,
                        transferShortfall: shortfall,
                        untimedTicks: untimed,
                        startupTicks: startup,
                        handoffReceipts: handoffReceipts,
                        recovery: old.recovery(observed: observed, unmatched: unmatched, latestChild: latestChild,
                                               latestExits: latestExits))
    }
}

// Decide once for the disjoint physical trees, before any server split or
// merge. Each interval keeps its actual seconds even if read times differ.
enum PollCPU {
    case include, excludeUncertain, reset

    init(_ intervals: [Counters.Interval], cpus: Int) {
        let limit = Double(cpus) * 100
        var confirmed = CPUSum(), combined = CPUSum()
        for interval in intervals {
            confirmed.add(interval.confirmed)
            combined.add(interval.confirmed)
            combined.add(interval.uncertain)
        }
        if confirmed.value > limit { self = .reset }
        else if combined.value > limit { self = .excludeUncertain }
        else { self = .include }
    }
}

struct TreeSample {
    var tree: RootTree
    let time: UInt64
    var usage: [ProcessID: Usage]
    var issues: Set<Issue>
    var collected: Set<ProcessID> = []
    var verifiedLinks: Set<ProcessID> = []
    var exits: [ProcessID: Usage] = [:]
    var unconfirmed: Set<ProcessID> = []
    var listBegan: UInt64?
    var retainedParents: [ProcessID: ProcessID] = [:]
    var handoffTimes: [ProcessID: UInt64] = [:]
    var interruptedWorkers: [ProcessID: UInt64] = [:]
    var newAtHandoff = Set<ProcessID>()

    struct Measurement {
        let ramBytes: UInt64?
        let partialRAM: Bool
        let interval: Counters.Interval?
        let counters: Counters?
        let lines: [ProcessLine]
        let issues: Set<Issue>
        var unplacedSeconds = 0.0

        func resolve(_ policy: PollCPU) -> (Readings, [ProcessLine], Counters?, Double) {
            var issues = issues
            var lines = lines
            let waiting = interval != nil && counters?.pending.isEmpty == false
            if waiting { issues.insert(.waiting) }
            if interval?.transferShortfall == true { issues.insert(.shortfall) }
            let confirmed = policy == .reset ? nil : interval?.confirmed
            if policy == .reset, interval != nil {
                issues.insert(.reset)
                for index in lines.indices { lines[index].cpuPercent = nil }
            }
            let uncertain = policy == .include ? interval?.uncertain ?? 0 : 0
            let excluded = unplacedSeconds +
                (policy == .include ? 0 : interval?.uncertainSeconds ?? 0)
            if uncertain > 0 { issues.insert(.timing) }
            let readings = Readings(ramBytes: ramBytes, cpuPercent: confirmed.map { CPUSum.normalized($0 + uncertain) },
                                    partialRAM: partialRAM, partialCPU: confirmed == nil || waiting || excluded > 0 ||
                                      issues.contains(.directOnly) || issues.contains(.recovered) || issues.contains(.shortfall),
                                    uncertainCPU: uncertain, unplacedCPUSeconds: excluded, issues: issues)
            return (readings, lines, counters, confirmed ?? 0)
        }
    }

    func measure(previous: Counters?, cpus: Int, reset: Bool,
                 workers: [ProcessID: WorkerPoint] = [:], promoted: Bool = false) -> Measurement {
        var issues = issues
        var lines: [ProcessLine] = []
        var bytes: UInt64 = 0
        var overflow = false
        for member in tree.members where !member.zombie {
            guard let counter = usage[member.id] else { continue }
            lines.append(ProcessLine(name: member.name, pid: member.id.pid, ramBytes: counter.footprint,
                                     start: member.id.start, detached: tree.detached.contains(member.id),
                                     viaGroup: tree.groupMatches.contains(member.id) ? true : nil))
            let sum = bytes.addingReportingOverflow(counter.footprint)
            overflow = overflow || sum.overflow
            bytes = sum.partialValue
        }
        if overflow { issues.insert(.overflow) }
        let partial = !issues.isEmpty
        if !tree.detached.isEmpty { issues.insert(.detached) }
        var current = partial ? nil : Counters(time: time, usage: usage, members: tree.members, listBegan: listBegan)
        var interval: Counters.Interval?
        var reconciled: Counters.Interval?
        var unseenAtTransfer = false
        var unplacedSeconds = 0.0
        var boundary: [ProcessID: UInt64] = [:]
        let churn = partial && issues.isSubset(of: [.unreadable, .changed, .detached])
        let verified = usage[tree.root.id] != nil && !overflow
        if current == nil {
            if !partial { issues.insert(.overflow) }
            current = previous
            // With a rechecked identity but missing root counters we can
            // still account for seconds between two complete readings.
            // A failed identity check, wake or scan gap breaks that proof.
            let identityOnly = verifiedLinks.contains(tree.root.id) &&
                issues.isSubset(of: [.unreadable, .unlisted, .detached])
            let continuous = ((churn && verified) || identityOnly) && !reset
            if continuous, churn, verified {
                boundary = current?.includeBoundaryBirths(in: self, cpus: cpus) ?? [:]
            }
            current?.interrupt(endpoint: continuous ? (time, usage) : nil, collected: collected, exits: exits,
                               sample: continuous ? self : nil)
        } else {
            if let previous {
                let rate = current?.interval(since: previous, cpus: cpus, workers: workers,
                                             collected: collected, exits: exits, unconfirmed: reset ? [] : unconfirmed, tree: tree,
                                             handoffTimes: handoffTimes)
                if !reset, !previous.interrupted, var rate {
                    for index in lines.indices {
                        let id = ProcessID(pid: lines[index].pid, start: lines[index].start ?? 0)
                        if !newAtHandoff.contains(id) {
                            lines[index].cpuPercent = current?.processCPU(id, since: previous)
                        }
                        // A shared server is split later. Defer only the
                        // startup time tied to a verified live row.
                        if rate.startup, tree.agent == .codexShared, let ticks = current?.startupTicks(for: id) {
                            lines[index].startupTicks = ticks
                            rate.startupTicks -= ticks
                        }
                    }
                    interval = rate
                    if rate.unplacedSeconds > 0 {
                        unplacedSeconds = rate.unplacedSeconds
                        issues.insert(rate.startup ? .startup : .recovered)
                    }
                } else {
                    issues.insert(.reset)
                    if !reset, previous.interrupted { reconciled = rate }
                    // An older, previously unlisted descendant can have no
                    // baseline when a shell becomes an independent terminal.
                    // Keep verified direct deltas and start that child here.
                    if promoted, !previous.interrupted, let prior = previous.usage[tree.root.id],
                       usage[tree.root.id]?.continues(prior) == true {
                        unseenAtTransfer = usage.contains {
                            previous.usage[$0.key] == nil && $0.value.startTicks < previous.time
                        }
                    }
                }
            } else {
                issues.insert(reset ? .reset : .baseline)
            }
        }
        // While a peer is unreadable, only use measurements that fit the
        // latest interval. On recovery, the full-tree ledger may additionally
        // prove an amount whose timing within the interruption is unknown.
        if !reset, verified, interval == nil, let previous,
           churn || unseenAtTransfer || (!partial && previous.partialEndpoint != nil) {
            let before = previous.interrupted ? previous.partialEndpoint : (time: previous.time, usage: previous.usage)
            if let before, time > before.time, before.usage[tree.root.id] != nil {
                var rates = CPUSum()
                var directTicks: UInt64 = 0
                var direct: [Int: (cpu: Double, startup: UInt64)] = [:]
                var paid: [ProcessID: UInt64] = [:]
                var startup: UInt64 = 0
                for index in lines.indices {
                    let id = ProcessID(pid: lines[index].pid, start: lines[index].start ?? 0)
                    let last = before.usage[id]
                    guard let item = usage[id],
                          last != nil || boundary[id] != nil || (item.startTicks >= before.time && item.startTicks <= time),
                          let delta = item.ownDelta(from: last) else { continue }
                    let withheld = boundary[id] ?? 0
                    let ticks = delta - withheld
                    startup += withheld // bounded by the checked live total above
                    guard directTicks.addChecked(ticks) else {
                        issues.insert(.overflow)
                        current?.interrupt()
                        break
                    }
                    let cpu = 100 * Double(ticks) / Double(time - before.time)
                    direct[index] = (cpu, withheld)
                    // Include the startup seconds in the payment so a
                    // later clean reading or wait cannot return them again.
                    if partial { paid[id] = delta }
                    rates.add(cpu)
                }
                let (exited, extra, older) = reconciled?.recovery?.split(direct: directTicks) ?? (0, 0, 0)
                rates.add(100 * Double(exited) / Double(time - before.time))
                let observed = rates.value
                let recovered = extra > 0 || older > 0
                if !issues.contains(.overflow), observed <= Double(cpus) * 100,
                   observed > 0 || recovered || startup > 0 || (tree.agent == .codexShared && !direct.isEmpty) {
                    for (index, amount) in direct {
                        lines[index].cpuPercent = amount.cpu
                        if tree.agent == .codexShared, amount.startup > 0 {
                            lines[index].startupTicks = amount.startup
                        }
                    }
                    if partial, current?.recordPartial(paid, members: tree.members, readable: usage,
                                                       links: verifiedLinks, retainedParents: retainedParents) == false {
                        issues.insert(.overflow)
                        current?.interrupt()
                    }
                    unplacedSeconds = Double(older) * MachClock.secondsPerTick
                    if startup > 0, tree.agent != .codexShared {
                        issues.insert(.startup)
                        unplacedSeconds += Double(startup) * MachClock.secondsPerTick
                    }
                    interval = Counters.Interval(confirmed: observed,
                        uncertain: 100 * Double(extra) / Double(time - before.time),
                        uncertainSeconds: Double(extra) * MachClock.secondsPerTick,
                        transferShortfall: reconciled?.transferShortfall == true)
                    issues.remove(.reset)
                    issues.insert(recovered ? .recovered : .directOnly)
                }
            } else if let amount = reconciled?.recovery?.unpaid, amount > 0 {
                // No rate across an unreadable root. Retain the verified
                // lifetime difference only as a separately itemized amount.
                unplacedSeconds = Double(amount) * MachClock.secondsPerTick
                issues.insert(.recovered)
            }
        }
        // An interrupted launcher or different per-tree clocks prevent a
        // combined rate. The continuously measured processes can still
        // report their own verified CPU since their respective readings.
        if !reset, !partial, verified, interval == nil, let previous, !handoffTimes.isEmpty {
            var sum = CPUSum()
            var direct: [Int: Double] = [:]
            for i in lines.indices {
                let id = ProcessID(pid: lines[i].pid, start: lines[i].start ?? 0)
                guard let began = handoffTimes[id], began < time, !newAtHandoff.contains(id),
                      let prior = previous.usage[id], let ticks = usage[id]?.ownDelta(from: prior) else { continue }
                let rate = 100 * Double(ticks) / Double(time - began)
                direct[i] = rate
                sum.add(rate)
            }
            if !direct.isEmpty, sum.value <= Double(cpus) * 100 {
                for (i, rate) in direct { lines[i].cpuPercent = rate }
                interval = Counters.Interval(confirmed: sum.value, uncertain: 0, uncertainSeconds: 0,
                                             transferShortfall: reconciled?.transferShortfall == true)
                issues.remove(.reset)
                issues.insert(.directOnly)
                if let extra = reconciled?.handoffReceipts, extra > 0 {
                    unplacedSeconds += Double(extra) * MachClock.secondsPerTick
                    issues.insert(.recovered)
                }
            }
        }
        // Across a brief gap only the amount is known. A live direct
        // worker cannot yet be in a parent's wait receipt. Never backfill
        // a paid interval or turn this amount into a current rate.
        if !reset, verified, !partial, let previous, previous.interrupted, reconciled?.recovery == nil {
            if let final = current?.interruptedExits, final > 0 {
                unplacedSeconds += Double(final) * MachClock.secondsPerTick
                issues.insert(.recovered)
            }
            for (id, began) in interruptedWorkers where time > began && handoffTimes[id] == nil {
                let duration = time - began
                guard Double(duration) * MachClock.secondsPerTick <= 3,
                      let item = usage[id], let ticks = previous.unpaidOwnTicks(id, now: item),
                      ticks > 0, Double(ticks) <= Double(duration) * Double(cpus) else { continue }
                unplacedSeconds += Double(ticks) * MachClock.secondsPerTick
                issues.insert(.recovered)
            }
        }
        if !unconfirmed.isEmpty, let previous, !reset {
            current?.noteUnconfirmed(unconfirmed, previous: previous, readings: usage)
        }
        if !newAtHandoff.isEmpty { issues.insert(.directOnly) }
        return Measurement(ramBytes: lines.isEmpty || overflow ? nil : bytes, partialRAM: partial,
                           interval: interval, counters: current, lines: lines, issues: issues,
                           unplacedSeconds: unplacedSeconds)
    }
}

enum MachClock {
    static let secondsPerTick: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom) / 1e9
    }()
}
