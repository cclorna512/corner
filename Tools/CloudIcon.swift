import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Offline icon packaging. The status item itself uses the vector in CloudMark.
@main
struct CloudIcon {
    static func png(_ path: String, width: Int, height: Int, draw: (CGContext) -> Void) throws {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw CocoaError(.fileWriteUnknown)
        }
        draw(context)
        let url = URL(fileURLWithPath: path)
        guard let image = context.makeImage(),
              let writer = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(writer, image, nil)
        guard CGImageDestinationFinalize(writer) else { throw CocoaError(.fileWriteUnknown) }
    }

    static func tile(_ sprite: Artwork.Sprite, side: CGFloat, points: Int, in c: CGContext) {
        // Keep the same tile in Finder and the launch artwork. Reduce the gutter
        // at small list sizes so the face remains recognizable.
        let small = points <= 32
        let edge = (side * (small ? 0.875 : 0.805)).rounded()
        let box = CGRect(x: (side - edge) / 2, y: (side - edge) / 2, width: edge, height: edge)
        let shape = RoundedRectangle(cornerRadius: edge * 0.225, style: .continuous).path(in: box).cgPath
        c.saveGState()
        c.setShadow(offset: CGSize(width: 0, height: -side * 0.012), blur: side * 0.027,
                    color: CGColor(gray: 0, alpha: 0.19))
        c.setFillColor(CGColor(gray: 1, alpha: 1))
        c.addPath(shape)
        c.fillPath()
        c.restoreGState()
        c.setStrokeColor(CGColor(gray: 0.24, alpha: 0.12))
        c.setLineWidth(max(0.5, side / 700))
        c.addPath(shape)
        c.strokePath()
        let w = edge * (small ? 0.94 : 0.865)
        let h = w / sprite.aspect
        c.interpolationQuality = .high
        c.draw(sprite.image, in: CGRect(x: (side - w) / 2, y: (side - h) / 2, width: w, height: h))
    }

    static func main() throws {
        let sprite = try Artwork.project().sprite(.cloud, .sky, .active)
        for points in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let suffix = scale == 1 ? "" : "@2x"
                let name = "icon_\(points)x\(points)\(suffix).png"
                let side = points * scale
                try png(".build/AgentCorner.iconset/" + name, width: side, height: side) {
                    tile(sprite, side: CGFloat(side), points: points, in: $0)
                }
            }
        }
        try png("Build/Brand/Cloud.png", width: 1024, height: 1024) {
            tile(sprite, side: 1024, points: 512, in: $0)
        }
        precondition(CloudMark.menuImage().isTemplate)
        for scale in [1, 2, 8] {
            let size = CloudMark.size
            try png("Build/Brand/MenuCloud@\(scale)x.png", width: Int(size.width) * scale, height: Int(size.height) * scale) {
                $0.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
                CloudMark.draw(in: $0)
            }
        }
    }
}
