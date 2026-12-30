import SwiftUI
import ImageIO
import UniformTypeIdentifiers

// Compare the live Pearl panel in both appearances on simulated desktops.
@main @MainActor
struct PearlPreview {
    struct Reference: Decodable {
        struct Item: Decodable {
            let name: String
            let agent: Agent
            let tint: Tint
            let pose: String
            let ramBytes: UInt64
        }
        let memoryCapacityBytes: UInt64
        let totalMiB: UInt64
        let sessions: [Item]
    }

    static func main() throws {
        let kit = URL(fileURLWithPath: "Agent_Corner_Design_Kit")
        let art = try Artwork.project()
        let data = try Data(contentsOf: kit.appendingPathComponent("spec/preview.json"))
        let reference = try JSONDecoder().decode(Reference.self, from: data)
        let sessions = reference.sessions.enumerated().map { index, item in
            Session(id: ProcessID(pid: Int32(index + 1), start: 1), agent: item.agent, name: item.name,
                    suffix: "", tint: item.tint, state: item.pose == "quiet" ? .quiet : .neutral,
                    readings: Readings(ramBytes: item.ramBytes, cpuPercent: nil), processes: [])
        }
        let capacity = Capacity(physicalMemoryBytes: reference.memoryCapacityBytes, activeLogicalCPUs: 8)
        let snapshot = Snapshot(capacity: capacity, sessions: sessions)
        precondition(snapshot.total.ramBytes == reference.totalMiB << 20)
        guard let pearl = PearlArtwork(resources: URL(fileURLWithPath: "App/Pearl"))
        else { throw CocoaError(.fileReadCorruptFile) }

        func panel(_ scheme: ColorScheme) -> some View {
            // Simulate the blurred editor behind the window without applying Pearl twice.
            let editor = scheme == .dark ? Color(red: 0.16, green: 0.17, blue: 0.21) : Color(white: 0.97)
            return PanelView(snapshot: snapshot, art: art, metric: .constant(.ram), still: true,
                             surface: .pearl(pearl, fixed: scheme), inspect: { _ in })
                .environment(\.colorScheme, scheme)
                .background(editor, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                .compositingGroup()
                .shadow(color: .black.opacity(0.18), radius: 12, y: 7)
        }
        let comparison = HStack(spacing: 26) {
            panel(.light)
            panel(.dark)
        }
        .padding(34)
        .background(LinearGradient(colors: [Color(red: 0.87, green: 0.88, blue: 0.97),
                                            Color(red: 0.56, green: 0.66, blue: 0.83),
                                            Color(red: 0.28, green: 0.32, blue: 0.48)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
        let renderer = ImageRenderer(content: comparison)
        renderer.scale = 2
        let output = URL(fileURLWithPath: "Build/Pearl.png")
        guard let image = renderer.cgImage,
              image.width == Int(snapshot.layout(art: art).panelSize.width * 2 + 94) * 2,
              image.height == Int(snapshot.layout(art: art).panelSize.height + 68) * 2,
              let writer = CGImageDestinationCreateWithURL(output as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(writer, image, nil)
        guard CGImageDestinationFinalize(writer) else { throw CocoaError(.fileWriteUnknown) }
        print("PASS Pearl light and dark with \(reference.totalMiB) MiB in the live panel layout")
    }
}
