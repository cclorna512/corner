import Foundation

// L134. A helper's counters remain usable when only the evidence for its
// role goes missing. Keep the uncertainty on the server portion alone.
func testServerEvidence() {
    let bin = FileManager.default.homeDirectoryForCurrentUser.path +
        "/.codex/packages/app-server-daemon/releases/0.180.0-aarch64-apple-darwin/bin/"
    let mib: UInt64 = 1 << 20
    let tick = UInt64((1 / MachClock.secondsPerTick).rounded())
    let helper = "codex-code-mode-host"
    for client in ["/opt/homebrew/bin/codex", "/custom/bin/codex"] {
        for delayed in [false, true] {
            let source = FakeProcesses()
            let daemon = fakeRow(6, 2, tty: false, start: 6, name: "codex")
            source.processes = [fakeRow(2, 1, start: 2, name: "codex"), daemon,
                                fakeRow(7, 6, tty: false, start: 7, name: "rustc"),
                                fakeRow(8, 6, tty: false, start: 8, name: helper)]
            source.paths = [2: client, 6: bin + "codex", 7: "/usr/bin/rustc", 8: bin + helper]
            source.directories = [2: "/project", 7: "/project", 8: "/project"]
            source.counters = [2: fakeUsage(0, ram: 4 * mib, start: 2), 6: fakeUsage(0, ram: mib, start: 6),
                               7: fakeUsage(0, ram: 32 * mib, start: 7)]
            var sampler = Sampler(source: source, uid: 501, monitor: 99)
            var n: UInt64 = 0
            func poll(miss pid: Int32 = 0, times: Int = 0) -> Snapshot {
                n += 1
                var misses = 0
                var helperCheck = false
                source.readPath = { current, path in
                    if current == 8 { helperCheck = true }
                    if helperCheck && current == pid && misses < times { misses += 1; return nil }
                    return path
                }
                source.counters[8] = fakeUsage(n * tick / 2, ram: (256 + n) * mib,
                                               start: source.processes[3].id.start)
                let snap = sampler.poll(clock: { n * tick })
                check(misses == times && snap.sessions.count == 1 && snap.total.ramBytes == (293 + n) * mib,
                      "injected late lookup failures, complete current RAM")
                return snap
            }
            if delayed {
                let early = poll()
                check(early.serverNote == nil, "no separate server before registration")
            }
            source.server = daemon.id
            let split = poll(miss: 8, times: 1)
            check(split.sessions[0].readings.ramBytes == 36 * mib && split.leftBehind.count == 0,
                  "retry a helper read on the first registered sample")
            for pid: Int32 in [8, 6] {
                for misses in [0, 1, 2, 2, 0] {
                    let snap = poll(miss: pid, times: misses)
                    let pet = snap.sessions[0]
                    guard let note = snap.serverNote else { fatalError("server overhead missing") }
                    check(pet.readings.ramBytes == 36 * mib && pet.readings.cpuPercent == 0 &&
                          note.readings.ramBytes == (257 + n) * mib && note.readings.cpuPercent == 50 &&
                          snap.sharedFootnote == nil && snap.total.cpuPercent == 50,
                          "helper remains overhead with current CPU and RAM")
                    for metric in Metric.allCases {
                        check(!snap.total.partial(metric) && !pet.readings.partial(metric) &&
                              note.readings.partial(metric) == (misses > 1) &&
                              note.help(metric).contains(Issue.helper.rawValue) == (misses > 1),
                              "uncertainty applies only to unresolved helper classification")
                    }
                }
            }
            source.paths[8] = "/project/bin/" + helper
            let changed = poll(miss: 6, times: 2)
            check(changed.sessions[0].readings.cpuPercent == 50 && changed.serverNote?.readings.ramBytes == mib,
                  "readable unrelated command wins over previous helper evidence")
            source.paths[8] = bin + helper
            _ = poll()
            source.processes[3] = fakeRow(8, 6, tty: false, start: 19, name: helper)
            let reused = poll(miss: 8, times: 2)
            check(reused.serverNote?.readings.ramBytes == mib && reused.sessions[0].processes.contains { $0.pid == 8 },
                  "reused helper PID cannot inherit a bundled role")
        }
    }
    print("PASS L134 helper retry, unresolved server share, recovery, late registration, changed path and PID reuse")
}
