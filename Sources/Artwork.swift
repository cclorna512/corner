import Foundation
import ImageIO

struct Artwork {
    struct Frame: Decodable {
        let species: Species
        let tint: Tint
        let x, y, w, h: Int
        let widthAtOne: Double
    }
    struct Sprite {
        let image: CGImage
        let base: Double
        let outline: Outline
        init(image: CGImage, base: Double) {
            self.image = image
            self.base = base
            outline = Outline(image)
        }
        var aspect: CGFloat { CGFloat(image.width) / CGFloat(image.height) }
    }

    // Only the outside edges can borrow another slot. Cache the left and
    // right fur limits per scanline once instead of reading pixels on drag.
    struct Outline: Equatable {
        private static let side = 128
        private let edges: [Range<Int>]
        init(_ image: CGImage) {
            let n = Self.side
            var pixels = [UInt8](repeating: 0, count: n * n * 4)
            pixels.withUnsafeMutableBytes { bytes in
                let context = CGContext(data: bytes.baseAddress, width: n, height: n, bitsPerComponent: 8,
                                        bytesPerRow: n * 4, space: CGColorSpaceCreateDeviceRGB(),
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                context?.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n))
            }
            let alpha = stride(from: 3, to: pixels.count, by: 4).map { pixels[$0] }
            edges = (0..<n).map { y in
                let start = y * n
                let row = alpha[start..<(start + n)]
                guard let left = row.firstIndex(where: { $0 >= 24 }),
                      let right = row.lastIndex(where: { $0 >= 24 }) else { return 0..<0 }
                return (left - start)..<(right - start + 1)
            }
        }

        func contains(_ point: CGPoint, in body: CGRect, hop: CGFloat) -> Bool {
            let n = CGFloat(Self.side)
            let x = (point.x - body.minX) * n / body.width
            let low = max(0, Int((point.y - body.minY - 1) * n / body.height))
            let high = min(Self.side - 1, Int((point.y - body.minY + hop + 1) * n / body.height))
            guard low <= high else { return false }
            return edges[low...high].contains { !$0.isEmpty &&
                x >= CGFloat($0.lowerBound) - 1 && x <= CGFloat($0.upperBound) + 1 }
        }
    }
    private struct Manifest: Decodable {
        let images: [String: String]
        let width, height: Int
        let origin: String
        let frames: [Frame]
    }
    private struct Key: Hashable {
        let species: Species
        let tint: Tint
        let state: Activity
    }
    enum LoadError: Error { case invalidSheet(String), invalidFrame, invalidManifest }

    private let cache: [Key: Sprite]

    // Local tests read the original image sets. The packaged apps contain
    // only the twenty additional PNGs alongside the two original atlases.
    static func project() throws -> Self {
        try Self(resources: URL(fileURLWithPath: "Agent_Corner_Plush_Assets"),
                 catalog: URL(fileURLWithPath: "Plush_10/Plush.xcassets"))
    }

    init(resources: URL, catalog: URL? = nil) throws {
        let manifest = try JSONDecoder().decode(Manifest.self,
            from: Data(contentsOf: resources.appendingPathComponent("Frames.json")))
        guard manifest.origin == "top-left" else { throw LoadError.invalidManifest }
        var sprites: [Key: Sprite] = [:]
        for file in Set(manifest.images.values) {
            let url = resources.appendingPathComponent(file)
            let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let sheet = CGImageSourceCreateImageAtIndex(source, 0, options),
                  sheet.width == manifest.width, sheet.height == manifest.height
            else { throw LoadError.invalidSheet(file) }
            for frame in manifest.frames {
                let rect = CGRect(x: frame.x, y: frame.y, width: frame.w, height: frame.h)
                guard frame.widthAtOne > 0, frame.w > 0, frame.h > 0,
                      CGRect(x: 0, y: 0, width: sheet.width, height: sheet.height).contains(rect),
                      let image = sheet.cropping(to: rect) else { throw LoadError.invalidFrame }
                let sprite = Sprite(image: image, base: frame.widthAtOne)
                for state in Activity.allCases where manifest.images[state.rawValue] == file {
                    let key = Key(species: frame.species, tint: frame.tint, state: state)
                    guard sprites.updateValue(sprite, forKey: key) == nil else { throw LoadError.invalidFrame }
                }
            }
        }
        for species in Species.allCases {
            guard let base = sprites[Key(species: species, tint: .coral, state: .neutral)] else {
                throw LoadError.invalidManifest
            }
            for tint in Tint.allCases where sprites[Key(species: species, tint: tint, state: .neutral)] == nil {
                for (pose, states) in [("awake", [Activity.neutral, .active]), ("quiet", [.quiet])] {
                    let name = "ac_\(species.rawValue)_\(tint.rawValue)_\(pose)"
                    let directory = catalog?.appendingPathComponent(name + ".imageset") ?? resources
                    let url = directory.appendingPathComponent(name + ".png")
                    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                          let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
                          image.width == base.image.width, image.height == base.image.height else {
                        throw LoadError.invalidSheet(name)
                    }
                    let sprite = Sprite(image: image, base: base.base)
                    for state in states {
                        sprites[Key(species: species, tint: tint, state: state)] = sprite
                    }
                }
            }
            // The cue only changes the mark above the open-eyed sprite.
            for tint in Tint.allCases {
                sprites[Key(species: species, tint: tint, state: .recentlyQuiet)] =
                    sprites[Key(species: species, tint: tint, state: .neutral)]
            }
        }
        guard sprites.count == Species.allCases.count * Tint.allCases.count * Activity.allCases.count
        else { throw LoadError.invalidManifest }
        cache = sprites
    }

    func sprite(_ species: Species, _ tint: Tint, _ state: Activity) -> Sprite {
        // Initialization validated every combination.
        cache[Key(species: species, tint: tint, state: state)]!
    }
}
