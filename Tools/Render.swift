import SwiftUI
import ImageIO
import UniformTypeIdentifiers

@main @MainActor
struct Render {
    static func main() throws {
        let folder = URL(fileURLWithPath: "Agent_Corner_Plush_Assets")
        let artwork = try Artwork.project()
        let example = try Example.load(from: folder)
        guard let pearl = PearlArtwork(resources: URL(fileURLWithPath: "App/Pearl")) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        for scale in [1, 2] {
            try checkQuietCue(artwork, scale: scale)
            try checkHiddenPets(artwork, example: example, pearl: pearl, scale: scale)
            try checkCompactPanels(artwork, scale: scale)
            try checkRAMComparison(artwork, scale: scale)
            try checkPanelControls(artwork, example: example, scale: scale)
            try checkAppearances(artwork, example: example, scale: scale)
            try checkSharedWork(artwork, example, scale: scale)
            try checkDesktopExamples(artwork, scale: scale)
            try checkSwap(artwork, example: example, scale: scale)
            for count in 1...12 {
                let snapshot = example.snapshot(count: count)
                for metric in Metric.allCases {
                    let panel = PanelView(snapshot: snapshot, art: artwork, metric: .constant(metric),
                                          still: true, inspect: { _ in })
                        .environment(\.colorScheme, metric == .ram ? .light : .dark)
                    try save(panel, name: "panel-\(count)-\(metric.rawValue)", scale: scale,
                             size: snapshot.layout(art: artwork, metric: metric).panelSize)
                    let labels = metric == .ram
                    let pearlPanel = PanelView(snapshot: snapshot, art: artwork, metric: .constant(metric),
                        still: true, showsLabels: labels, surface: .pearl(pearl, fixed: labels ? .light : .dark), inspect: { _ in })
                        .environment(\.colorScheme, labels ? .light : .dark)
                        .background(Color(white: labels ? 0.97 : 0.18),
                                    in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                    try save(pearlPanel, name: "pearl-\(count)-\(metric.rawValue)", scale: scale,
                             size: snapshot.layout(art: artwork, metric: metric, showsLabels: labels).panelSize)
                }
            }
            for metric in Metric.allCases {
                let stress = example.stress()
                let panel = PanelView(snapshot: stress, art: artwork, metric: .constant(metric),
                                      still: true, inspect: { _ in })
                try save(panel, name: "stress-\(metric.rawValue)", scale: scale, size: stress.layout(art: artwork, metric: metric).panelSize)
            }
            let preview = PanelView(snapshot: example.snapshot(count: 12), art: artwork,
                                    metric: .constant(.cpu), still: true, demo: true, inspect: { _ in })
            try save(preview, name: "demo", scale: scale, size: example.snapshot(count: 12).layout(art: artwork, metric: .cpu, demo: true).panelSize)
            let snapshot = example.snapshot()
            let inspector = InspectorView(session: snapshot.sessions[0], snapshot: snapshot, metric: .ram,
                art: artwork, still: true, close: {}, step: { _ in })
            try save(inspector, name: "inspector", scale: scale, size: InspectorView.size(demo: true))
            let leader = InspectorView(session: snapshot.sessions[1], snapshot: snapshot, metric: .cpu,
                                       art: artwork, still: true, close: {}, step: { _ in })
            try save(leader, name: "demo-cpu", scale: scale, size: InspectorView.size(demo: true))
            var scene = QuietDemo()
            var waiting = scene.snapshot(after: 2)
            waiting.swapPets(waiting.sessions[0].id, waiting.sessions[1].id)
            waiting.setVisibleLimit(1)
            precondition(waiting.hiddenHelp(.ram).contains(RecentlyQuiet.explanation))
            let list = HiddenSessionsView(snapshot: waiting, metric: .ram, art: artwork, still: true,
                                          inspect: { _ in }, setHidden: { _, _ in }, close: {})
            try save(list, name: "quiet-waiting", scale: scale, size: HiddenSessionsView.size(count: waiting.hiddenCount))
            let builder = waiting.sessions.first { $0.state == .recentlyQuiet }!
            let paused = InspectorView(session: builder, snapshot: waiting, metric: .cpu, art: artwork,
                                       still: true, back: {}, close: {}, step: { _ in })
            try save(paused, name: "quiet-empty", scale: scale, size: InspectorView.size(demo: true, fromList: true))
            waiting.setHidden(true, for: builder.id)
            precondition(!waiting.hiddenHelp(.cpu).contains(RecentlyQuiet.explanation))
            let project = Session(id: ProcessID(pid: 218, start: 100), agent: .claude,
                                  name: "frontend-accounts-west-release", suffix: "", tint: .sky, state: .quiet,
                                  readings: snapshot.sessions[0].readings, processes: snapshot.sessions[0].processes)
            let longTitle = InspectorView(session: project, snapshot: Snapshot(capacity: waiting.capacity, sessions: [project]),
                                          metric: .ram, art: artwork, still: true, close: {}, step: { _ in })
            try save(longTitle, name: "long-title", scale: scale, size: InspectorView.size(demo: false))
            let details = [
                ProcessLine(name: "rustc", pid: 89311, ramBytes: 12 << 20, cpuPercent: 132.4,
                            start: UInt64(Date.now.addingTimeInterval(-3600).timeIntervalSince1970 * 1e6), folder: "src"),
                ProcessLine(name: "node", pid: 64107, ramBytes: 1 << 30, cpuPercent: 31.3,
                            start: UInt64(Date.now.addingTimeInterval(-120).timeIntervalSince1970 * 1e6), folder: "web", detached: true),
                ProcessLine(name: "claude", pid: 53112, ramBytes: 500 << 20, cpuPercent: 8.1,
                            start: UInt64(Date.now.addingTimeInterval(-3600).timeIntervalSince1970 * 1e6), folder: "my-project")
            ]
            let process = Session(id: ProcessID(pid: 53112, start: 1000000), agent: .claude,
                name: "web", suffix: "·2", tint: .coral, state: .active,
                readings: Readings(ramBytes: 2 << 30, cpuPercent: 176, uncertainCPU: 4.2,
                                   issues: [.timing, .detached]), processes: details)
            let sample = Snapshot(capacity: snapshot.capacity, sessions: [process],
                                  sampledAt: .now)
            let detail = InspectorView(session: process, snapshot: sample, metric: .cpu, art: artwork,
                                       still: true, close: {}, step: { _ in })
            try save(detail, name: "processes", scale: scale, size: InspectorView.size(demo: false))
            let docker = Session(id: process.id, agent: .claude, name: "auditor", suffix: "", tint: .sky,
                                 state: .neutral, readings: Readings(ramBytes: 129 << 20, cpuPercent: 2),
                                 processes: [ProcessLine(name: "claude", pid: 53112, ramBytes: 115 << 20, cpuPercent: 1.7),
                                             ProcessLine(name: "docker", pid: 53118, ramBytes: 14 << 20, cpuPercent: 0.3)])
            let second = Session(id: ProcessID(pid: 100, start: 1), agent: .codex, name: "tmp", suffix: "",
                                 tint: .mint, state: .quiet, readings: Readings(ramBytes: 70 << 20, cpuPercent: 0),
                                 processes: [])
            var local = Snapshot(capacity: snapshot.capacity, sessions: [docker,second])
            local.machine = MachineUsage(ramBytes: 11 << 30, cpuPercent: 309)
            let localView = PanelView(snapshot: local, art: artwork, metric: .constant(.cpu), still: true,
                                      surface: PanelThemes.project()[.pearlDark], inspect: { _ in })
            try save(localView, name: "docker-grid", scale: scale, size: local.layout(art: artwork, metric: .cpu).panelSize)
            let dockerDetails = InspectorView(session: docker, snapshot: local, metric: .cpu, art: artwork,
                                              still: true, close: {}, step: { _ in })
            try save(dockerDetails, name: "docker-detail", scale: scale, size: InspectorView.size(demo: false))
            let standalone = Session(id: ProcessID(pid: 50123, start: 1), agent: .codexStandalone,
                name: "example", suffix: "", tint: nil, state: .quiet,
                readings: Readings(ramBytes: 115 << 20, cpuPercent: 0.1),
                processes: [ProcessLine(name: "codex", pid: 50123, ramBytes: 115 << 20,
                                        cpuPercent: 0.1, start: details[0].start, folder: "example")])
            let eleven = Snapshot(capacity: snapshot.capacity, sessions: example.snapshot(count: 10).sessions + [standalone])
            let overflow = InspectorView(session: standalone, snapshot: eleven, metric: .ram, art: artwork,
                                         still: true, close: {}, step: { _ in })
            try save(overflow, name: "standalone-detail", scale: scale, size: InspectorView.size(demo: false))
            let server = ProcessLine(name: "codex", pid: 81234, ramBytes: 500 << 20, cpuPercent: 8.1,
                                     start: details[2].start, folder: "/")
            let desktop = Session(id: ProcessID(pid: server.pid, start: 1), agent: .codexDesktop,
                name: "ChatGPT", suffix: "", tint: .rose, state: .active,
                readings: process.readings, processes: [server] + details.prefix(2), desktopThreads: 5)
            let mixed = Snapshot(capacity: snapshot.capacity, sessions: snapshot.sessions + [desktop])
            let desktopDetail = InspectorView(session: desktop, snapshot: mixed, metric: .cpu, art: artwork,
                                              still: true, close: {}, step: { _ in })
            try save(desktopDetail, name: "chatgpt-detail", scale: scale, size: InspectorView.size(demo: false))
            let desktopPanel = PanelView(snapshot: mixed, art: artwork, metric: .constant(.ram),
                                         still: true, surface: .pearl(pearl, fixed: .light), inspect: { _ in })
                .environment(\.colorScheme, .light)
                .background(Color(white: 0.97), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            try save(desktopPanel, name: "chatgpt-grid", scale: scale, size: mixed.layout(art: artwork).panelSize)
            let code = Session(id: ProcessID(pid: 81235, start: 1), agent: .codexVSCode,
                name: "VS Code", suffix: "", tint: .lagoon, state: .quiet,
                readings: Readings(ramBytes: 598 << 20, cpuPercent: 0.1),
                processes: [
                    ProcessLine(name: "codex", pid: 81235, ramBytes: 92 << 20, cpuPercent: 0.1,
                                start: details[2].start, folder: "/"),
                    ProcessLine(name: "Python", pid: 81236, ramBytes: 483 << 20, cpuPercent: 0,
                                start: details[1].start, folder: "tmp"),
                    ProcessLine(name: "codex-code-mode-host", pid: 81237, ramBytes: 8 << 20,
                                start: details[1].start, serverHelper: true),
                    ProcessLine(name: "node_repl", pid: 81238, ramBytes: 8 << 20, serverHelper: true),
                    ProcessLine(name: "node_repl", pid: 81239, ramBytes: 7 << 20, serverHelper: true)
                ], desktopThreads: 2)
            let both = Snapshot(capacity: snapshot.capacity, sessions: mixed.sessions + [code])
            let codeDetail = InspectorView(session: code, snapshot: both, metric: .ram, art: artwork,
                                           still: true, close: {}, step: { _ in })
            try save(codeDetail, name: "vscode-detail", scale: scale, size: InspectorView.size(demo: false))
        }
        print("PASS panel and inspector renders at 1× and 2×")
    }

    static func checkQuietCue(_ art: Artwork, scale: Int) throws {
        var demo = QuietDemo()
        let before = demo.snapshot(after: 0)
        let sample = demo.snapshot(after: 2)
        let asleep = demo.snapshot(after: 122)
        let themes = PanelThemes.project()
        precondition(sample.sessions[0].state == .recentlyQuiet)
        for count in [1, 3] {
            func limited(_ snapshot: Snapshot) -> Snapshot {
                Snapshot(capacity: sample.capacity, sessions: Array(snapshot.sessions.prefix(count)))
            }
            let pets = limited(sample)
            let layout = pets.layout(art: art)
            precondition(layout == limited(before).layout(art: art) && layout == limited(asleep).layout(art: art))
            let factor: CGFloat = count == 1 ? PanelResize.range.lowerBound : 1
            for style in PanelAppearance.allCases {
                let panel = PanelView(snapshot: pets, art: art, metric: .constant(.ram), still: true,
                                      panelScale: factor, surface: themes[style], inspect: { _ in })
                    .environment(\.colorScheme, style == .glass ? .dark : .light)
                    .background(Color(white: style == .pearlLight ? 0.96 : 0.16),
                                in: RoundedRectangle(cornerRadius: 28 * factor, style: .continuous))
                try save(panel, name: "quiet-\(style.rawValue)-\(count)", scale: scale,
                         size: PanelResize.size(layout.panelSize, scale: factor))
            }
        }
    }

    static func checkHiddenPets(_ art: Artwork, example: Example, pearl: PearlArtwork, scale: Int) throws {
        var single = example.snapshot(count: 1)
        let id = single.visible[0].id
        var hide = PetDrag(snapshot: single, layout: single.layout(art: art), point: CGPoint(x: 60, y: 60))!
        hide.move(to: CGPoint(x: -94, y: 60))
        hide.overDestination = true
        let empty = HiddenSessionsView(snapshot: single, metric: .ram, art: art, still: true, drag: hide,
                                       inspect: { _ in }, setHidden: { _, _ in }, close: {})
            .environment(\.colorScheme, .light)
            .background(Color(white: 0.97), in: RoundedRectangle(cornerRadius: 23, style: .continuous))
        try save(empty, name: "drag-to-empty-list", scale: scale, size: HiddenSessionsView.size(count: 0))
        single.setHidden(true, for: id)
        var restore = PetDrag(snapshot: single, layout: nil, point: CGPoint(x: 40, y: 85), hidden: id)!
        restore.move(to: CGPoint(x: 410, y: 85))
        restore.overDestination = true
        let bar = PanelView(snapshot: single, art: art, metric: .constant(.ram), still: true, surface: .pearl(pearl, fixed: .dark),
                            drag: restore, inspect: { _ in })
            .environment(\.colorScheme, .dark)
            .background(Color(white: 0.16), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        try save(bar, name: "drag-to-bar", scale: scale, size: single.layout(art: art).panelSize)
        var sample = example.snapshot(count: 12)
        let fixtures = sample.sessions
        for count in 1...fixtures.count {
            for item in fixtures.prefix(count) { sample.setHidden(true, for: item.id) }
            let dark = count == 10 || count == 12
            let backdrop = Color(white: dark ? 0.16 : 0.97)
            let panel = PanelView(snapshot: sample, art: art, metric: .constant(.ram), still: true,
                                  demo: true, surface: .pearl(pearl, fixed: dark ? .dark : .light), inspect: { _ in })
                .environment(\.colorScheme, dark ? .dark : .light)
                .background(backdrop, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            try save(panel, name: "manual-\(count)", scale: scale, size: sample.layout(art: art, demo: true).panelSize)
            if count == 1 || count == 12 {
                let list = HiddenSessionsView(snapshot: sample, metric: .ram, art: art, still: true,
                    inspect: { _ in }, setHidden: { _,_ in }, close: {})
                    .environment(\.colorScheme, dark ? .dark : .light)
                    .background(backdrop, in: RoundedRectangle(cornerRadius: 23, style: .continuous))
                try save(list, name: "hidden-list-\(count)", scale: scale,
                         size: HiddenSessionsView.size(count: sample.hiddenCount))
                if count == 1 {
                    let pair = HStack(alignment: .bottom, spacing: 10) {
                        list.compositingGroup().shadow(color: .black.opacity(0.15), radius: 10, y: 6)
                        panel.compositingGroup().shadow(color: .black.opacity(0.15), radius: 10, y: 6)
                    }
                    .padding(32)
                    .background(LinearGradient(colors: [
                        Color(red: 0.90, green: 0.89, blue: 0.98),
                        Color(red: 0.63, green: 0.77, blue: 0.89),
                        Color(red: 0.45, green: 0.52, blue: 0.70)
                    ], startPoint: .topLeading, endPoint: .bottomTrailing))
                    let width = HiddenSessionsView.size(count: sample.hiddenCount).width + sample.layout(art: art, demo: true).panelSize.width + 74
                    try save(pair, name: "pearl-ten", scale: scale,
                             size: CGSize(width: width, height: sample.layout(art: art, demo: true).panelSize.height + 64))
                }
            }
        }
    }

    static func checkSwap(_ artwork: Artwork, example: Example, scale: Int) throws {
        for labels in [true, false] {
            var sample = example.snapshot()
            let layout = sample.layout(art: artwork, showsLabels: labels)
            var drag = PetDrag(snapshot: sample, layout: layout, point: layout.center(0))!
            drag.move(to: layout.center(3))
            for preview in [true, false] {
                if !preview { sample.swapPets(sample.sessions[0].id, sample.sessions[3].id) }
                let view = PanelView(snapshot: sample, art: artwork, metric: .constant(.ram),
                                     still: true, showsLabels: labels, drag: preview ? drag : nil,
                                     inspect: { _ in })
                    .environment(\.colorScheme, .dark)
                    .background(Color(red: 0.14, green: 0.18, blue: 0.29),
                                in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                let name = "swap-\(preview ? "drag" : "done")-\(labels ? "labels" : "hidden")"
                try save(view, name: name, scale: scale, size: sample.layout(art: artwork, showsLabels: labels).panelSize)
            }
        }
    }

    // Reproduce the reported lineups with synthetic usage and no desktop content.
    static func checkDesktopExamples(_ art: Artwork, scale: Int) throws {
        let capacity = Capacity(physicalMemoryBytes: 16 << 30, activeLogicalCPUs: 8)
        let names = ["builder", "auditor", "ChatGPT", "Cusp", "corner", "tmp"]
        let tints: [Tint] = [.coral, .sky, .mint, .lilac, .apricot, .buttercup]
        let themes = PanelThemes.project()
        for limit in [3, 4, 6] {
            let values: [UInt64] = limit == 3 ? [225,103,252,62,70,116] :
                (limit == 4 ? [216,103,373,62,69,900] : [128,1638,417,62,69,150])
            var pets = names.indices.map { i in
                Session(id: ProcessID(pid: Int32(200 + i), start: 1),
                        agent: i == 2 ? .codexDesktop : (i == 5 ? .codex : .claude),
                        name: names[i], suffix: "", tint: tints[i],
                        state: i == 0 || i == 2 || (limit == 6 && i == 1) ? .neutral : .quiet,
                        readings: Readings(ramBytes: values[i] << 20, cpuPercent: 0), processes: [])
            }
            if limit == 6 { pets.swapAt(1, 2) }
            var sample = Snapshot(capacity: capacity, sessions: pets)
            sample.setVisibleLimit(limit)
            sample.machine = MachineUsage(ramBytes: 11 << 30, cpuPercent: 125)
            let panel = PanelView(snapshot: sample, art: art, metric: .constant(.ram), still: true,
                                  surface: themes[.pearlDark], inspect: { _ in })
            try save(panel, name: "desktop-\(limit)", scale: scale, size: sample.layout(art: art).panelSize)
        }
    }

    static func checkSharedWork(_ artwork: Artwork, _ example: Example, scale: Int) throws {
        let capacity = Capacity(physicalMemoryBytes: 16 << 30, activeLogicalCPUs: 8)
        let names = ["web", "cusp", "builder", "docs", "tmp"]
        let tints: [Tint] = [.sky, .coral, .mint, .lilac, .apricot]
        var sessions = names.indices.map { i in
            Session(id: ProcessID(pid: Int32(i + 1), start: 1), agent: i == 1 || i == 2 ? .claude : .codex,
                    name: names[i], suffix: "", tint: tints[i], state: i == 4 ? .quiet : .neutral,
                    readings: Readings(ramBytes: [68, 107, 115, 35, 22][i] << 20, cpuPercent: 0),
                    processes: [])
        }
        let start = UInt64(Date.now.addingTimeInterval(-10).timeIntervalSince1970 * 1e6)
        let shared = ServerLoad(id: ProcessID(pid: 800, start: start),
            readings: Readings(ramBytes: 165 << 20, cpuPercent: 0.2, uncertainCPU: 0.1, issues: [.timing]),
            processes: [ProcessLine(name: "codex", pid: 800, ramBytes: 165 << 20, start: start)], confirmedCPU: 0.1)
        let tmp = Session(id: sessions[4].id, agent: .codex, name: "tmp", suffix: "", tint: tints[4], state: .neutral,
            readings: Readings(ramBytes: 506 << 20, cpuPercent: 0.5),
            processes: [
                ProcessLine(name: "Python", pid: 810, ramBytes: 476 << 20, cpuPercent: 0.4, start: start, folder: "tmp", viaServer: true),
                ProcessLine(name: "codex", pid: 5, ramBytes: 30 << 20, cpuPercent: 0.1, start: start, folder: "tmp")
            ])
        sessions[4] = tmp
        let snapshot = Snapshot(capacity: capacity, sessions: sessions, sharedCodex: shared)
        let ambiguous = ServerLoad(id: shared.id, readings: Readings(ramBytes: 197 << 20, cpuPercent: 2.5),
            processes: shared.processes + [ProcessLine(name: "node", pid: 811, ramBytes: 32 << 20, cpuPercent: 2.3)],
            confirmedCPU: 2.4)
        for labels in [true, false] {
            let sample = labels ? snapshot : Snapshot(capacity: capacity, sessions: [sessions[0], tmp], sharedCodex: ambiguous)
            let panel = PanelView(snapshot: sample, art: artwork, metric: .constant(labels ? .ram : .cpu), still: true,
                                  showsLabels: labels, inspect: { _ in })
                .environment(\.colorScheme, .dark).background(Color(red: 0.14, green: 0.18, blue: 0.29),
                    in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            try save(panel, name: labels ? "shared" : "shared-hidden", scale: scale,
                     size: sample.layout(art: artwork, metric: labels ? .ram : .cpu, showsLabels: labels).panelSize)
        }
        let inspector = InspectorView(session: tmp, snapshot: snapshot, metric: .ram, art: artwork,
                                      still: true, close: {}, step: { _ in })
        try save(inspector, name: "shared-detail", scale: scale, size: InspectorView.size(demo: false))
        let runtime = ServerLoad(id: shared.id, readings: Readings(ramBytes: 827 << 20, cpuPercent: 2.4),
            processes: [ProcessLine(name: "codex", pid: 800, ramBytes: 807 << 20, cpuPercent: 2),
                        ProcessLine(name: "node_repl", pid: 801, ramBytes: 20 << 20, cpuPercent: 0.4, serverHelper: true)],
            confirmedCPU: 2.4)
        for scene in [Snapshot(capacity: capacity, sessions: [tmp], sharedCodex: runtime), snapshot] {
            let method = scene.estimate(for: tmp)!.symbol
            for metric in Metric.allCases {
                let detail = InspectorView(session: tmp, snapshot: scene, metric: metric, art: artwork,
                                           still: true, close: {}, step: { _ in })
                try save(detail, name: "server-\(method)-\(metric.rawValue)", scale: scale, size: InspectorView.size(demo: false))
            }
        }
        let cli = Session(id: tmp.id, agent: .codex, name: "tmp", suffix: "", tint: .apricot, state: .quiet,
                          readings: Readings(ramBytes: 27 << 20, cpuPercent: 0.1), processes: [])
        let themes = PanelThemes.project()
        // Compare the 111 MiB reference with a lone visible pet while
        // other sessions and server work still contribute to the total.
        let api = Session(id: tmp.id, agent: .codex, name: "api", suffix: "", tint: .coral, state: .quiet,
                          readings: Readings(ramBytes: 111 << 20, cpuPercent: 0.1), processes: [])
        let worker = ProcessLine(name: "docker", pid: 813, ramBytes: 32 << 20, cpuPercent: 2.3)
        let onlyWorkers = ServerLoad(id: shared.id,
            readings: Readings(ramBytes: 32 << 20, cpuPercent: 2.3), processes: [worker], confirmedCPU: 2.3)
        let large = ServerLoad(id: shared.id,
            readings: Readings(ramBytes: 258 << 30, cpuPercent: 0, partialRAM: true),
            processes: [ProcessLine(name: "codex", pid: 800, ramBytes: 128 << 30),
                        ProcessLine(name: "docker-compose", pid: 814, ramBytes: 130 << 30)], confirmedCPU: 0)
        let examples: [(String, [Session], ServerLoad?, Bool, PanelAppearance)] = [
            ("solo-stress", [api, sessions[0]], large, true, .pearlLight),
            ("solo", [api], nil, true, .pearlLight),
            ("solo-hidden", [api, sessions[1]], nil, true, .pearlLight),
            ("solo-combined", [api, sessions[0]], ambiguous, true, .pearlDark),
            ("solo-names-off", [api, sessions[0]], onlyWorkers, false, .meadow),
            ("solo-server", [api], runtime, true, .pearlLight)
        ]
        for (name, pets, load, labels, style) in examples {
            var shot = Snapshot(capacity: capacity, sessions: pets, sharedCodex: load)
            shot.setVisibleLimit(1)
            shot.machine = MachineUsage(ramBytes: 25 << 29, cpuPercent: 163)
            let grid = shot.layout(art: artwork, showsLabels: labels)
            let panel = PanelView(snapshot: shot, art: artwork, metric: .constant(.ram), still: true,
                                  showsLabels: labels, surface: themes[style], inspect: { _ in })
                .background(Color(white: style == .pearlDark ? 0.16 : 0.96),
                            in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            try save(panel, name: name, scale: scale, size: grid.panelSize)
        }
        let builder = Session(id: sessions[2].id, agent: .claude, name: "builder", suffix: "", tint: .mint,
                              state: .recentlyQuiet, readings: Readings(ramBytes: 389 << 20, cpuPercent: 0.2), processes: [])
        let cases: [(String, [Session], Int, ServerLoad?, Bool, PanelAppearance)] = [
            ("pair", [api, builder], 2, nil, true, .pearlLight),
            ("server", [api, builder], 2, runtime, true, .pearlLight),
            ("both", [api, builder, sessions[0]], 3, ambiguous, true, .pearlDark),
            ("hidden", [api, builder, sessions[0]], 2, ambiguous, true, .pearlDark),
            ("workers", sessions, 3, onlyWorkers, true, .meadow),
            ("compact", sessions, 4, runtime, false, .glass),
            ("wide", example.snapshot(count: 8).sessions, 8, nil, true, .pearlLight)
        ]
        for (name, pets, limit, load, labels, style) in cases {
            var shot = Snapshot(capacity: capacity, sessions: pets, sharedCodex: load)
            shot.setVisibleLimit(limit)
            shot.machine = MachineUsage(ramBytes: 25 << 29, cpuPercent: 163)
            let metric: Metric = labels ? .ram : .cpu
            for position in ControlPosition.allCases {
                let grid = shot.layout(art: artwork, metric: metric, showsLabels: labels, controls: position)
                let panel = PanelView(snapshot: shot, art: artwork, metric: .constant(metric), still: true,
                                      showsLabels: labels, geometry: grid, surface: themes[style], inspect: { _ in })
                    .environment(\.colorScheme, style == .pearlDark ? .dark : .light)
                    .background(Color(white: style == .pearlDark ? 0.16 : 0.96),
                                in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                try save(panel, name: "controls-\(position.rawValue)-\(name)", scale: scale, size: grid.panelSize)
            }
        }
        for (index, pets) in [[cli], [cli, sessions[1], sessions[2]], [tmp]].enumerated() {
            var shot = Snapshot(capacity: capacity, sessions: pets, sharedCodex: runtime)
            shot.machine = MachineUsage(ramBytes: 25 << 29, cpuPercent: 163)
            for labels in [true, false] {
                let metric: Metric = labels ? .ram : .cpu
                let style: PanelAppearance = [.pearlLight, .pearlDark, .meadow][index]
                let grid = shot.layout(art: artwork, metric: metric, showsLabels: labels)
                let panel = PanelView(snapshot: shot, art: artwork, metric: .constant(metric), still: true,
                                      showsLabels: labels, surface: themes[style], inspect: { _ in })
                    .background(Color(white: style == .pearlDark ? 0.16 : 0.96),
                                in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                try save(panel, name: "server-\(index)-\(metric.rawValue)", scale: scale, size: grid.panelSize)
            }
        }
    }

    static func checkCompactPanels(_ artwork: Artwork, scale: Int) throws {
        let capacity = Capacity(physicalMemoryBytes: 16 << 30, activeLogicalCPUs: 8)
        let sessions = [0, 10, 400, 0].enumerated().map { index, cpu in
            Session(id: ProcessID(pid: Int32(index + 1), start: 1), agent: .codex,
                    name: ["web", "api", "docs", "tests"][index], suffix: "", tint: Tint.allCases[index],
                    state: cpu == 0 ? .quiet : .active,
                    readings: Readings(ramBytes: [34, 128, 4096, 4096][index] << 20, cpuPercent: Double(cpu)),
                    processes: [])
        }
        for count in [1, 2, 4] {
            let snapshot = Snapshot(capacity: capacity, sessions: Array(sessions.prefix(count)))
            for metric in Metric.allCases {
                let dark = metric == .ram
                let panel = PanelView(snapshot: snapshot, art: artwork, metric: .constant(metric),
                                      still: true, inspect: { _ in })
                    .environment(\.colorScheme, dark ? .dark : .light)
                // ImageRenderer has no window behind it. A gradient stands in for
                // the blurred desktop so the real tint and label contrast can be reviewed.
                let backdrop = LinearGradient(
                    colors: dark ? [Color(red: 0.15, green: 0.27, blue: 0.48), Color(red: 0.28, green: 0.18, blue: 0.35)]
                                 : [Color(red: 0.69, green: 0.84, blue: 0.94), Color(red: 1, green: 0.88, blue: 0.82)],
                    startPoint: .topLeading, endPoint: .bottomTrailing)
                let sample = panel.background(backdrop, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                try save(sample, name: "compact-\(count)-\(metric.rawValue)", scale: scale, size: snapshot.layout(art: artwork, metric: metric).panelSize)
            }
        }
    }

    static func checkRAMComparison(_ artwork: Artwork, scale: Int) throws {
        // Reproduce the mixed-species report and the former high-memory tie
        // with fixed readings. No live allocation or sampling is involved.
        let cases: [(String, UInt64, UInt64, [UInt64], [Agent])] = [
            ("mixed", 16, 11, [430, 288, 64, 67], [.claude, .codexDesktop, .claude, .codex]),
            ("large", 32, 29, [1024, 8192, 16384], [.claude, .claude, .claude]),
            ("extreme", 64, 41, [32768, 50], [.claude, .codexDesktop])
        ]
        for (name, installed, used, mib, agents) in cases {
            let names = name == "large" ? ["web", "api", "build"] : ["builder", "ChatGPT", "Cusp", "docs"]
            let colors: [Tint] = [.coral, .sky, .mint, .lilac]
            let pets = mib.indices.map { i in
                Session(id: ProcessID(pid: Int32(i + 1), start: 1), agent: agents[i], name: names[i],
                        suffix: "", tint: colors[i], state: name != "large" && i > 0 ? .quiet : .neutral,
                        readings: Readings(ramBytes: mib[i] << 20, cpuPercent: 0), processes: [])
            }
            let cap = Capacity(physicalMemoryBytes: installed << 30, activeLogicalCPUs: 8)
            var sample = Snapshot(capacity: cap, sessions: pets)
            sample.setVisibleLimit(3)
            sample.machine = MachineUsage(ramBytes: used << 30, cpuPercent: 5)
            let panel = PanelView(snapshot: sample, art: artwork, metric: .constant(.ram),
                                  still: true, inspect: { _ in })
                .environment(\.colorScheme, .light)
                .background(Color(red: 0.86, green: 0.88, blue: 0.94),
                            in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            try save(panel, name: "memory-\(name)", scale: scale, size: sample.layout(art: artwork).panelSize)
        }
        let names = ["web", "builder", "docs", "api"]
        let tints: [Tint] = [.sky, .coral, .mint, .lilac]
        let memory: [UInt64] = [68, 115, 107, 35]
        let sessions = memory.indices.map { i in
            Session(id: ProcessID(pid: Int32(i + 1), start: 1), agent: i == 0 || i == 3 ? .codex : .claude,
                    name: names[i], suffix: "", tint: tints[i], state: i == 3 ? .quiet : .neutral,
                    readings: Readings(ramBytes: memory[i] << 20, cpuPercent: 0), processes: [])
        }
        let capacity = Capacity(physicalMemoryBytes: 16 << 30, activeLogicalCPUs: 8)
        let backdrop = LinearGradient(colors: [
            Color(red: 0.11, green: 0.16, blue: 0.35),
            Color(red: 0.29, green: 0.22, blue: 0.39),
            Color(red: 0.47, green: 0.29, blue: 0.39),
            Color(red: 0.12, green: 0.18, blue: 0.34),
            Color(red: 0.07, green: 0.12, blue: 0.23)
        ], startPoint: .topLeading, endPoint: .bottomTrailing)
        for count in [1, 4] {
            let snapshot = Snapshot(capacity: capacity, sessions: Array(sessions.prefix(count)))
            for labels in [true, false] {
                let view = PanelView(snapshot: snapshot, art: artwork, metric: .constant(.ram),
                                     still: true, showsLabels: labels, inspect: { _ in })
                    .environment(\.colorScheme, .dark)
                    .background(backdrop, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                try save(view, name: "memory-\(count)-\(labels ? "labels" : "hidden")", scale: scale,
                         size: snapshot.layout(art: artwork, showsLabels: labels).panelSize)
            }
        }
    }

    static func checkPanelControls(_ artwork: Artwork, example: Example, scale: Int) throws {
        let capacity = Capacity(physicalMemoryBytes: 32 << 30, activeLogicalCPUs: 8)
        for (count, limit) in [(1, 1), (7, 0), (7, 1), (7, 3), (6, 4), (6, 5), (6, 6), (7, 6), (7, 7)] {
            var snapshot = Snapshot(capacity: capacity, sessions: example.snapshot(count: count).sessions)
            snapshot.machine = MachineUsage(ramBytes: 26 << 30, cpuPercent: 654.1)
            if limit == 0 {
                for session in snapshot.sessions { snapshot.setHidden(true, for: session.id) }
            } else {
                snapshot.setVisibleLimit(limit)
            }
            for metric in Metric.allCases {
                let factor = metric == .ram ? PanelResize.range.lowerBound : PanelResize.range.upperBound
                let base = snapshot.layout(art: artwork, metric: metric).panelSize
                let panel = PanelView(snapshot: snapshot, art: artwork, metric: .constant(metric),
                                      still: true, panelScale: factor, inspect: { _ in })
                try save(panel, name: "controls-\(count)-\(limit)-\(metric.rawValue)", scale: scale,
                         size: PanelResize.size(base, scale: factor))
            }
        }
    }

    static func checkAppearances(_ art: Artwork, example: Example, scale: Int) throws {
        let themes = PanelThemes.project()
        for highlighted in [false, true] {
            let target = HidePetTarget(highlighted: highlighted, still: true)
                .environment(\.colorScheme, highlighted ? .dark : .light)
            try save(target, name: "hide-target-\(highlighted ? "active" : "idle")",
                     scale: scale, size: HideTarget.compactSize)
        }
        let cases: [(Int, Int, CGFloat, Bool, Metric)] = [
            (1, 1, 1, true, .ram), (7, 3, PanelResize.range.lowerBound, true, .cpu),
            (7, 7, PanelResize.range.lowerBound, true, .ram),
            (10, 10, PanelResize.range.upperBound, false, .ram), (12, 10, 1, true, .ram),
            (7, 0, 1, true, .cpu)
        ]
        for (count, limit, factor, labels, metric) in cases {
            var snapshot = example.snapshot(count: count)
            snapshot.machine = MachineUsage(ramBytes: 26 << 30, cpuPercent: 654.1)
            if limit == 0 {
                for session in snapshot.sessions { snapshot.setHidden(true, for: session.id) }
            } else {
                snapshot.setVisibleLimit(limit)
            }
            let base = snapshot.layout(art: art, metric: metric, showsLabels: labels).panelSize
            for style in [PanelAppearance.pearlLight, .pearlDark, .meadow] {
                // Deliberately use an opposite appearance and desktop behind the panel.
                let panel = PanelView(snapshot: snapshot, art: art, metric: .constant(metric), still: true,
                                      showsLabels: labels, panelScale: factor, surface: themes[style], inspect: { _ in })
                    .environment(\.colorScheme, style == .pearlDark ? .light : .dark)
                    .background(Color(white: style == .pearlDark ? 0.97 : 0.12),
                                in: RoundedRectangle(cornerRadius: 28 * factor, style: .continuous))
                try save(panel, name: "appearance-\(style.rawValue)-\(count)-\(limit)", scale: scale,
                         size: PanelResize.size(base, scale: factor))
            }
        }
    }

    static func save(_ view: some View, name: String, scale: Int, size: CGSize) throws {
        let renderer = ImageRenderer(content: view)
        renderer.scale = CGFloat(scale)
        let destination = URL(fileURLWithPath: ".build/renders/\(name)@\(scale)x.png")
        guard let image = renderer.cgImage,
              image.width == Int(size.width) * scale, image.height == Int(size.height) * scale,
              let writer = CGImageDestinationCreateWithURL(destination as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(writer, image, nil)
        guard CGImageDestinationFinalize(writer) else { throw CocoaError(.fileWriteUnknown) }
    }
}
