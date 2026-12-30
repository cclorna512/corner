import SwiftUI
import ImageIO
import UniformTypeIdentifiers

/// Replay the same geometry and timing as the live panel without starting a workload.
@main @MainActor
struct MotionPreview {
    static func main() throws {
        let art = try Artwork.project()
        guard let pearl = PearlArtwork(resources: URL(fileURLWithPath: "App/Pearl")) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        func load(_ cpu: Double) -> Snapshot {
            let pets: [(String, Agent, Double)] = [
                ("web", .claude, 8), ("builder", .codex, cpu), ("docs", .claude, 5),
                ("api", .codex, 0), ("tests", .claude, 0), ("sync", .codex, 0)
            ]
            let memory: [UInt64] = [68, 111, 106, 38, 23, 115]
            let sessions = pets.enumerated().map { index, pet in
                Session(id: ProcessID(pid: Int32(index + 1), start: 1), agent: pet.1, name: pet.0,
                        suffix: "", tint: Tint.allCases[index], state: pet.2 == 0 ? .quiet : .active,
                        readings: Readings(ramBytes: memory[index] << 20, cpuPercent: pet.2), processes: [])
            }
            return Snapshot(capacity: Capacity(physicalMemoryBytes: 16 << 30, activeLogicalCPUs: 8),
                            sessions: sessions)
        }

        var sizing = PanelSizing()
        var frames: [(Snapshot, PanelLayout, Double)] = []
        let timeline: [(Double, Metric, Double, Double)] = [
            (0, .ram, 0, 1), (1, .cpu, 0, 1), (2, .cpu, 350, 1.5),
            (3.5, .cpu, 0, 2), (5.5, .cpu, 0, 1), (6.5, .ram, 0, 1)
        ]
        for (second, metric, value, hold) in timeline {
            let snapshot = load(value)
            let end = sizing.layout(snapshot, art: art, metric: metric, now: second)
            let previous = frames.last?.1 ?? end
            if previous.metric != metric { precondition(!previous.movesCells(to: end)) }
            if previous.size != end.size {
                precondition(value == 350 && end.size.width >= previous.size.width &&
                             end.size.height >= previous.size.height, "Only the burst can enlarge the glass")
            }
            let start = previous.anchored(in: end.size)
            let duration = start.duration(to: end, reduced: false)
            let steps = Int((duration * 50).rounded())
            for i in 0..<steps {
                let progress = Double(i + 1) / Double(steps)
                frames.append((snapshot, start.interpolated(to: end, progress: progress), duration / Double(steps)))
            }
            frames.append((snapshot, end, hold - duration))
        }
        let width = frames.map { $0.1.panelSize.width }.max()! + 56
        let height = frames.map { $0.1.panelSize.height }.max()! + 56
        let output = URL(fileURLWithPath: "Build/Compact.gif")
        guard let writer = CGImageDestinationCreateWithURL(output as CFURL, UTType.gif.identifier as CFString,
                                                            frames.count, nil) else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationSetProperties(writer, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        for (sample, layout, delay) in frames {
            let view = PanelView(snapshot: sample, art: art, metric: .constant(layout.metric), still: true,
                                 geometry: layout, surface: .pearl(pearl, fixed: .light), inspect: { _ in })
                .environment(\.colorScheme, .light)
                .background(Color(white: 0.97), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                .compositingGroup()
                .shadow(color: .black.opacity(0.16), radius: 10, y: 5)
                .padding(28)
                .frame(width: width, height: height, alignment: .bottomTrailing)
                .background(Color(red: 0.79, green: 0.84, blue: 0.93))
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            guard let image = renderer.cgImage else { throw CocoaError(.fileWriteUnknown) }
            let options = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]]
            CGImageDestinationAddImage(writer, image, options as CFDictionary)
        }
        guard CGImageDestinationFinalize(writer),
              let reader = CGImageSourceCreateWithURL(output as CFURL, nil),
              CGImageSourceGetCount(reader) == frames.count else { throw CocoaError(.fileWriteUnknown) }
        print("PASS Pearl motion preview with \(frames.count) frames in Build/Compact.gif")
    }
}
