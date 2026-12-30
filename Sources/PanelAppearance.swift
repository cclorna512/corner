import SwiftUI

/// Stable preference values, independent of the menu's display names.
enum PanelAppearance: String, CaseIterable {
    case glass, pearlLight, pearlDark, meadow
    static let key = "panelAppearance"

    var title: String {
        switch self {
        case .glass: "Glass"
        case .pearlLight: "Pearl Light"
        case .pearlDark: "Pearl Dark"
        case .meadow: "Meadow"
        }
    }

    static func launch(arguments: [String], defaults: UserDefaults, systemDark: Bool) -> Self {
        // Freeze the old automatic preference once, independently of any
        // command-line preview selected for this launch.
        let saved = defaults.string(forKey: key)
        let preferred: Self
        if saved == "pearl" {
            preferred = systemDark ? .pearlDark : .pearlLight
            defaults.set(preferred.rawValue, forKey: key)
        } else {
            preferred = saved.flatMap(Self.init(rawValue:)) ?? .glass
        }
        for argument in arguments.reversed() {
            switch argument {
            case "--pearl", "--pearl-light": return .pearlLight
            case "--pearl-dark": return .pearlDark
            case "--meadow": return .meadow
            default: continue
            }
        }
        return preferred
    }
}

/// Only the background and the palette depend on the appearance. Grid
/// measurements, pointer routing and artwork animation are shared.
enum PanelSurface {
    case glass
    case pearl(PearlArtwork, fixed: ColorScheme)
    case meadow(Image)

    var fixedScheme: ColorScheme? {
        switch self {
        case .glass: nil
        case .pearl(_, let fixed): fixed
        case .meadow: .light
        }
    }

    @MainActor var nativeAppearance: NSAppearance? {
        guard let fixedScheme else { return nil }
        return NSAppearance(named: fixedScheme == .dark ? .darkAqua : .aqua)
    }

    var isMeadow: Bool {
        if case .meadow = self { return true }
        return false
    }

    // Keep the landscape visible at low opacity and fully opaque when
    // Reduce Transparency is on. A pale veil softens the felt behind text.
    static func meadowOpacity(strength: Double, reduced: Bool) -> Double {
        reduced ? 1 : 0.72 + 0.28 * min(1, max(0, strength))
    }
}

struct PanelThemes {
    private var surfaces: [PanelAppearance: PanelSurface] = [.glass: .glass]

    init(resources: URL?, waves: URL? = nil) {
        guard let resources else { return }
        if let pearl = PearlArtwork(resources: waves ?? resources) {
            surfaces[.pearlLight] = .pearl(pearl, fixed: .light)
            surfaces[.pearlDark] = .pearl(pearl, fixed: .dark)
        }
        if let landscape = NSImage(contentsOf: resources.appendingPathComponent("Meadow.png")) {
            surfaces[.meadow] = .meadow(Image(nsImage: landscape))
        }
    }

    static func project() -> Self {
        let app = URL(fileURLWithPath: "App")
        return Self(resources: app, waves: app.appendingPathComponent("Pearl"))
    }

    var choices: [PanelAppearance] { PanelAppearance.allCases.filter { surfaces[$0] != nil } }
    subscript(_ choice: PanelAppearance) -> PanelSurface { surfaces[choice] ?? .glass }
}
