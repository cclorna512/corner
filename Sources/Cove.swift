import AppKit
import SwiftUI

struct Cove {
    let dark: Bool
    init(_ scheme: ColorScheme) { dark = scheme == .dark }

    fileprivate static func rgb(_ hex: UInt32) -> Color {
        Color(red: Double(hex >> 16) / 255, green: Double((hex >> 8) & 255) / 255,
              blue: Double(hex & 255) / 255)
    }
    var ink: Color { Self.rgb(dark ? 0xF5F9FF : 0x142C48) }
    var detail: Color { Self.rgb(dark ? 0xDEEBFC : 0x2E4662) }
    var amber: Color { Self.rgb(dark ? 0xFFD08A : 0x893D00) }
    var fill: Color { Self.rgb(dark ? 0x1B2042 : 0xE7EDFF) }
    var card: Color { Self.rgb(dark ? 0x1C2542 : 0xF5F9FF) }
    var well: Color { Self.rgb(dark ? 0x56708E : 0x9AADC6).opacity(dark ? 0.52 : 0.30) }
    var selected: Color { Self.rgb(0x183453) }

    static let defaultOpacity = 0.45
    static let opacityKey = "backgroundOpacity"

    func tintOpacity(inspector: Bool, reduced: Bool, opacity: Double = defaultOpacity) -> Double {
        if reduced { return 1 }
        let strength = min(1, max(0, opacity))
        let tint = pow(strength, dark ? 2.1 : 2.4)
        return inspector ? 0.20 + 0.8 * tint : tint
    }
}

private struct Frost: NSViewRepresentable {
    let strength: Double

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.alphaValue = min(1, strength * 1.25)
    }
}

// Load both wave layers once. Keep decorations out of layout and hit testing.
struct PearlArtwork {
    let light: Image
    let dark: Image

    // At 70% the three sRGB stops match the RGBA values in the Pearl handoff.
    // Interpolate toward clear or opaque without changing their hue.
    static let referenceOpacity = 0.70
    static func colors(dark: Bool, strength: Double) -> [Color] {
        let stops: [UInt32] = dark
            ? [0x404966BC, 0x293047DD, 0x30344CD4]
            : [0xFFFFFFDB, 0xF5F8FFB5, 0xEFF3FFC2]
        let level = min(1, max(0, strength))
        return stops.map { rgba in
            let alpha = Double(rgba & 0xFF) / 255
            let opacity = level <= referenceOpacity
                ? alpha * level / referenceOpacity
                : 1 - (1 - alpha) * (1 - level) / (1 - referenceOpacity)
            return Cove.rgb(rgba >> 8).opacity(opacity)
        }
    }

    init?(resources: URL) {
        guard let light = NSImage(contentsOf: resources.appendingPathComponent("Pearl-light.svg")),
              let dark = NSImage(contentsOf: resources.appendingPathComponent("Pearl-dark.svg"))
        else { return nil }
        self.light = Image(nsImage: light)
        self.dark = Image(nsImage: dark)
    }
}

struct Glass<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduced
    @AppStorage(Cove.opacityKey) private var opacity = Cove.defaultOpacity
    var offscreen = false
    var inspector = false
    var surface: PanelSurface = .glass
    var panelScale: CGFloat = 1
    @ViewBuilder let content: Content

    var body: some View {
        let cove = Cove(scheme)
        let shape = RoundedRectangle(cornerRadius: inspector ? 23 : 28 * panelScale, style: .continuous)
        let tint = inspector ? cove.card : cove.fill
        let reference: Double = switch surface {
        case .pearl: PearlArtwork.referenceOpacity
        case .meadow: 1
        case .glass: Cove.defaultOpacity
        }
        let strength = offscreen ? reference : opacity
        content
            .foregroundStyle(cove.ink)
            .background {
                if !reduced && !offscreen {
                    Frost(strength: inspector ? max(0.56, strength) : strength)
                }
                switch surface {
                case .pearl(let pearl, let fixed):
                    // Keep pinned Pearl legible even on an opposite-colour desktop.
                    if !reduced {
                        (fixed == .dark ? Cove.rgb(0x12192C) : .white)
                            .opacity(fixed == .dark ? 0.66 : 0.55)
                    }
                    LinearGradient(colors: PearlArtwork.colors(dark: cove.dark, strength: reduced ? 1 : strength),
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    (cove.dark ? pearl.dark : pearl.light).resizable()
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                case .meadow(let landscape):
                    // Draw once behind the entire panel. Neither the photo's
                    // intrinsic size nor the crop participates in grid sizing.
                    GeometryReader { proxy in
                        landscape.resizable().scaledToFill()
                            .frame(width: proxy.size.width, height: proxy.size.height)
                            .clipped()
                            .opacity(PanelSurface.meadowOpacity(strength: strength, reduced: reduced))
                            .overlay(Color.white.opacity(0.07))
                            .overlay(alignment: .bottomTrailing) {
                                // Soften just the flowers under the resize grip.
                                let edge = 30 * panelScale
                                RadialGradient(colors: [.white.opacity(0.95), .white.opacity(0.78), .clear],
                                               center: .bottomTrailing, startRadius: 8 * panelScale, endRadius: edge)
                                    .frame(width: edge, height: edge)
                            }
                    }
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
                case .glass:
                    tint.opacity(cove.tintOpacity(inspector: inspector, reduced: reduced, opacity: strength))
                    if !reduced {
                        LinearGradient(colors: [.white.opacity(0.13), .indigo.opacity(0.05),
                                                .pink.opacity(0.06), .blue.opacity(0.04)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
                    }
                }
            }
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(LinearGradient(
                    colors: [.white.opacity(cove.dark ? 0.52 : 0.78), .white.opacity(0.12),
                             .white.opacity(cove.dark ? 0.21 : 0.46)],
                    startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }
}

struct DropOutline: View {
    let radius: CGFloat
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        shape.fill(Color.accentColor.opacity(0.08))
            .overlay(shape.strokeBorder(Color.accentColor.opacity(0.85), lineWidth: 2))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct SessionName: View {
    let name: String
    let suffix: String
    var size: CGFloat = 14
    var alignment: Alignment = .center

    init(name: String, suffix: String, size: CGFloat = 14, alignment: Alignment = .center) {
        self.name = name
        self.suffix = suffix
        self.size = size
        self.alignment = alignment
    }

    init(session: Session, size: CGFloat = 14, alignment: Alignment = .center) {
        self.init(name: session.name, suffix: session.suffix, size: size, alignment: alignment)
    }

    var body: some View {
        HStack(spacing: 0) {
            Text(verbatim: name).truncationMode(.middle)
            if !suffix.isEmpty { Text(verbatim: suffix).fixedSize() }
        }
        .lineLimit(1)
        .font(.system(size: size, weight: .semibold))
        .minimumScaleFactor(14 / size)
        .frame(maxWidth: 100, alignment: alignment)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name + suffix)
    }
}

struct MetricSwitch: View {
    @Environment(\.colorScheme) private var scheme
    @Binding var selection: Metric
    let width: CGFloat

    var body: some View {
        let cove = Cove(scheme)
        HStack(spacing: 0) {
            ForEach(Metric.allCases, id: \.self) { item in
                Button {
                    selection = item
                } label: {
                    Text(item.rawValue)
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(selection == item ? cove.selected : cove.detail)
                        .frame(width: (width - 6) / 2, height: 24)
                        .background(selection == item ? Color.white : Color.clear, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == item ? .isSelected : [])
            }
        }
        .padding(3)
        .background(cove.well, in: Capsule())
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Size pets by")
    }
}

struct PetImage: View {
    let sprite: Artwork.Sprite
    let width: Double

    var body: some View {
        Image(decorative: sprite.image, scale: 1, orientation: .up)
            .resizable()
            .interpolation(.high)
            .frame(width: width, height: width / sprite.aspect)
            .accessibilityHidden(true)
    }
}
