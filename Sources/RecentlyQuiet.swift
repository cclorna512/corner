/// Per process identity. Only fresh, measured intervals can earn a mark.
/// The ordinary hop and sleep thresholds stay independent of this history.
struct RecentlyQuiet {
    static let explanation = "Recently active, now quiet."

    private var last: Double?
    private var allowWorkAt = 0.0
    private var burst = Burst()
    private var quiet: [Range<Double>] = []
    private var expires: Double?
    private var needsQuietReading = false
    private(set) var armed = false
    private(set) var entered = false

    var visible: Bool { expires != nil && !needsQuietReading }

    private struct Burst {
        var samples = 0
        var seconds = 0.0
        var cpuSeconds = 0.0

        mutating func qualifies(duration: Double, cpu: Double, tolerance: Double) -> Bool {
            samples += 1
            seconds += duration
            cpuSeconds += duration * cpu / 100
            return samples >= 2 && (seconds + tolerance >= 6 ||
                (seconds + tolerance >= 3 && cpuSeconds + tolerance >= 1))
        }
    }

    mutating func observe(at now: Double, confirmed: Double, quiet low: Bool,
                          reliable: Bool, resumed: Bool, woke: Bool) {
        entered = false
        // Allow only the rounding error of subtracting converted clock
        // readings. On Apple silicon, 97 s minus 67 s can be 29.999999999999986.
        let tolerance = 2 * now.ulp
        if last == nil || woke { allowWorkAt = now + 15 }
        if resumed || (expires.map { now + tolerance >= $0 } ?? false) { expires = nil }
        defer { last = now }

        guard let start = last, reliable, !woke, now > start, now - start <= 3 + tolerance else {
            armed = false
            burst = Burst()
            quiet.removeAll()
            needsQuietReading = true
            return
        }
        if low { needsQuietReading = false }
        if resumed { quiet.removeAll() }

        // Include the first two high readings of resumed work. They may
        // mature into a new burst even though the old mark was still visible.
        if !armed, confirmed >= 2, now > allowWorkAt + tolerance {
            armed = burst.qualifies(duration: now - max(start, allowWorkAt), cpu: confirmed, tolerance: tolerance)
        } else {
            burst = Burst()
        }
        guard armed, low else { return }

        // Keep only the quiet portions of the last 33 seconds. Coalesce
        // adjacent intervals so a long, uninterrupted pause costs one range.
        let cutoff = now - 33
        quiet.removeAll { $0.upperBound <= cutoff }
        if let previous = quiet.last, previous.upperBound == start {
            quiet[quiet.count - 1] = previous.lowerBound..<now
        } else {
            quiet.append(start..<now)
        }
        let seconds = quiet.reduce(0.0) { $0 + ($1.upperBound - max(cutoff, $1.lowerBound)) }
        if seconds + tolerance >= 30 {
            armed = false
            quiet.removeAll()
            expires = now + 120
            entered = true
        }
    }
}
