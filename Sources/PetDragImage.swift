import AppKit

/// A pet crossing the gap between windows would otherwise be clipped by its
/// source panel. This preview never accepts clicks, keys or window focus.
@MainActor
final class PetDragImage {
    private let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: true)
    private let image = NSImageView()

    init() {
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.alphaValue = 0.92
        panel.contentView = image
    }

    func show(_ session: Session, art: Artwork, at point: CGPoint) {
        if !panel.isVisible {
            let sprite = art.sprite(session.agent.species, session.tint ?? .sky, session.state)
            let size = CGSize(width: 56, height: 56 / sprite.aspect)
            panel.setContentSize(size)
            image.image = NSImage(cgImage: sprite.image, size: size)
        }
        panel.setFrameOrigin(CGPoint(x: point.x - panel.frame.width / 2, y: point.y - panel.frame.height / 2))
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    func hide() {
        if panel.isVisible { panel.orderOut(nil) }
    }
}
