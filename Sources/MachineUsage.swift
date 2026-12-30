import Foundation

struct MachineUsage: Sendable {
    var ramBytes: UInt64?
    var cpuPercent: Double?

    func value(_ metric: Metric) -> Double? {
        metric == .ram ? ramBytes.map { Double($0) / gibibyte } : cpuPercent
    }
}

struct MachineMonitor {
    private var previous: ACMachine?

    mutating func sample(_ current: ACMachine = ac_machine(), capacity: Capacity, woke: Bool) -> MachineUsage {
        var usage = MachineUsage()
        // Estimate physical memory in use. File-backed pages and purgeable
        // memory are reclaimable. Count the actual size of the compressor.
        if current.hasMemory, current.pageSize > 0, current.anonymous >= current.purgeable {
            let pages = current.anonymous - current.purgeable + current.wired + current.compressed
            if pages <= capacity.physicalMemoryBytes / current.pageSize {
                usage.ramBytes = pages * current.pageSize
            }
        }

        defer { previous = current.hasCPU ? current : nil }
        guard !woke, current.hasCPU, let previous else { return usage }
        // Darwin returns cumulative 32-bit counters. Subtract each before
        // summing so a tick counter can wrap independently of its peers.
        let busy = UInt64(current.user &- previous.user) + UInt64(current.system &- previous.system)
                 + UInt64(current.nice &- previous.nice)
        let total = busy + UInt64(current.idle &- previous.idle)
        if total > 0 {
            usage.cpuPercent = capacity.maximum(.cpu) * Double(busy) / Double(total)
        }
        return usage
    }
}
