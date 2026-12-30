import AppKit

enum CloudMark {
    static let size = NSSize(width: 19, height: 16)

    // Keep the face transparent so it stays legible in either menu bar tint.
    static func menuImage() -> NSImage {
        let image = NSImage(size: size, flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            draw(in: context)
            return true
        }
        image.isTemplate = true
        return image
    }

    static func draw(in c: CGContext) {
        c.saveGState()
        defer { c.restoreGState() }
        c.translateBy(x: 0, y: size.height)
        c.scaleBy(x: 1, y: -1)
        c.setFillColor(CGColor(gray: 0, alpha: 1))
        c.move(to: CGPoint(x: 5.65, y: 2.85))
        c.addCurve(to: CGPoint(x: 13.35, y: 2.85), control1: CGPoint(x: 7.1, y: -0.5), control2: CGPoint(x: 11.9, y: -0.5))
        c.addCurve(to: CGPoint(x: 17, y: 6.3), control1: CGPoint(x: 15.5, y: 2.55), control2: CGPoint(x: 17, y: 4.1))
        c.addCurve(to: CGPoint(x: 16.25, y: 12.25), control1: CGPoint(x: 19.8, y: 7.4), control2: CGPoint(x: 19.1, y: 11.75))
        c.addCurve(to: CGPoint(x: 11.85, y: 14.4), control1: CGPoint(x: 15.6, y: 14.3), control2: CGPoint(x: 13.6, y: 15.1))
        c.addCurve(to: CGPoint(x: 7.15, y: 14.4), control1: CGPoint(x: 10.6, y: 15.7), control2: CGPoint(x: 8.4, y: 15.7))
        c.addCurve(to: CGPoint(x: 2.75, y: 12.25), control1: CGPoint(x: 5.4, y: 15.1), control2: CGPoint(x: 3.4, y: 14.3))
        c.addCurve(to: CGPoint(x: 2, y: 6.3), control1: CGPoint(x: -0.1, y: 11.75), control2: CGPoint(x: -0.8, y: 7.4))
        c.addCurve(to: CGPoint(x: 5.65, y: 2.85), control1: CGPoint(x: 2, y: 4.1), control2: CGPoint(x: 3.5, y: 2.55))
        c.closePath()
        c.addEllipse(in: CGRect(x: 5.1, y: 6.7, width: 1.8, height: 2.35))
        c.addEllipse(in: CGRect(x: 12.1, y: 6.7, width: 1.8, height: 2.35))
        let smile = CGMutablePath()
        smile.move(to: CGPoint(x: 8.15, y: 8.65))
        smile.addCurve(to: CGPoint(x: 10.85, y: 8.65), control1: CGPoint(x: 8.8, y: 9.85), control2: CGPoint(x: 10.2, y: 9.85))
        c.addPath(smile.copy(strokingWithWidth: 1.15, lineCap: .round, lineJoin: .round, miterLimit: 1))
        c.fillPath(using: .evenOdd)
    }
}
