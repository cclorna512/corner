import AppKit
import SwiftUI

/// SwiftUI still owns buttons, menus and accessibility. Only their visual
/// content moves, with the layout's common timebase for the whole row.
struct MovingPet: NSViewRepresentable {
    let sprite: Artwork.Sprite
    let cell: PanelLayout.Cell
    let cloud: Bool
    let state: Activity
    let reduced: Bool
    let dark: Bool
    let caption: PetCaption?
    let motion: PanelMotion?
    let index: Int
    let resolution: CGFloat
    var enteredRecentlyQuiet = false

    func makeNSView(context: Context) -> PetCanvas { PetCanvas() }
    func updateNSView(_ view: PetCanvas, context: Context) { view.show(self) }
}

/// The origin of this view is the foot of the pet. Its caption, shadow and
/// sleep mark can extend outside that box, within the containing SwiftUI button.
final class PetCanvas: NSView {
    private let group = CALayer()
    private let body = CALayer()
    private let shade = CALayer()
    private let label = CALayer()
    private let mark = CALayer()
    private var previous: MovingPet?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        group.anchorPoint = .zero
        body.anchorPoint = CGPoint(x: 0.5, y: 0)
        body.minificationFilter = .trilinear
        shade.shadowRadius = 2
        shade.shadowOffset = .zero
        layer?.addSublayer(group)
        for part in [shade, body, label, mark] { group.addSublayer(part) }
    }
    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    // Reuse the same text views as the still renders. Keep only this pet's
    // current caption, and rerender when its text, dimensions or display change.
    private func image(_ view: some View, for pet: MovingPet) -> CGImage? {
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, pet.dark ? .dark : .light))
        renderer.scale = pet.resolution
        return renderer.cgImage
    }

    private func draw(_ view: some View, on layer: CALayer, pet: MovingPet) {
        guard let image = image(view, for: pet) else { layer.contents = nil; return }
        layer.contentsScale = pet.resolution
        layer.bounds = CGRect(x: 0, y: 0, width: CGFloat(image.width) / pet.resolution,
                              height: CGFloat(image.height) / pet.resolution)
        layer.contents = image
    }

    private func updateText(_ pet: MovingPet) {
        let styleChanged = previous?.dark != pet.dark || previous?.resolution != pet.resolution
        if styleChanged || previous?.caption != pet.caption {
            if let caption = pet.caption {
                draw(caption, on: label, pet: pet)
                label.position = CGPoint(x: 0, y: -21)
            } else { label.contents = nil }
        }
        if styleChanged || previous?.state != pet.state || previous?.reduced != pet.reduced {
            if pet.state.showsMark(reduced: pet.reduced) {
                draw(PetMark(state: pet.state), on: mark, pet: pet)
            } else { mark.contents = nil }
        }
        updateShimmer(pet)
    }

    private func updateShimmer(_ pet: MovingPet) {
        guard pet.state == .recentlyQuiet, !pet.reduced, previous?.cell.id == pet.cell.id else {
            if previous?.state == .recentlyQuiet { mark.removeAnimation(forKey: "shimmer") }
            return
        }
        // Only a live transition gets motion. Rebuilding a view, restoring
        // an unexpired cue after wake or changing palettes keeps it still.
        guard pet.enteredRecentlyQuiet, previous?.state != .recentlyQuiet else { return }
        mark.shadowColor = NSColor.systemOrange.cgColor
        mark.shadowOffset = .zero
        mark.shadowRadius = 3
        let scale = CAKeyframeAnimation(keyPath: "transform.scale")
        scale.values = [1, 1.16, 1, 1.12, 1]
        let glow = CAKeyframeAnimation(keyPath: "shadowOpacity")
        glow.values = [0, 0.68, 0, 0.56, 0]
        let shimmer = CAAnimationGroup()
        shimmer.duration = 1.9
        for animation in [scale, glow] {
            animation.keyTimes = [0, 0.19, 0.46, 0.68, 1]
            animation.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: 4)
            animation.duration = shimmer.duration
        }
        shimmer.animations = [scale, glow]
        mark.add(shimmer, forKey: "shimmer")
    }

    private func animate(_ layer: CALayer, _ key: String, from: Any, to: Any, motion: PanelMotion) {
        let change = CABasicAnimation(keyPath: key)
        change.beginTime = layer.convertTime(motion.began, from: nil)
        change.duration = motion.duration
        // x(t) = t and y(t) = 3t² - 2t³, matching PanelLayout.interpolated.
        change.timingFunction = CAMediaTimingFunction(controlPoints: 1.0/3, 0, 2.0/3, 1)
        change.fromValue = from
        change.toValue = to
        layer.add(change, forKey: "reading")
    }

    private func move(_ pet: MovingPet) {
        func markPoint(_ cell: PanelLayout.Cell) -> CGPoint {
            let point = cell.mark(height: cell.width / pet.sprite.aspect, float: pet.cloud ? 2 : 0)
            return CGPoint(x: point.x - cell.frame.width / 2, y: cell.foot - point.y)
        }
        let cell = pet.cell
        let scale = cell.width / pet.sprite.base
        group.position = CGPoint(x: cell.frame.width / 2, y: 0)
        body.position = CGPoint(x: 0, y: pet.cloud ? 2 : 0)
        body.transform = CATransform3DMakeScale(scale, scale, 1)
        shade.transform = CATransform3DMakeScale(scale, 1, 1)
        mark.position = markPoint(cell)
        for part in [group, body, shade, mark, label] { part.removeAnimation(forKey: "reading") }
        guard !pet.reduced, let motion = pet.motion, motion.start.cells.indices.contains(pet.index),
              CACurrentMediaTime() < motion.began + motion.duration else { return }
        let first = motion.start.cells[pet.index]
        guard first.id == cell.id else { return }
        // The clickable slot interpolates with the group. While it grows,
        // fit the current name and amount to the narrow end of that path.
        // Padding to the final bitmap size keeps both captions centered.
        // Ending or interrupting the move reveals the ordinary cached image.
        if var caption = pet.caption, first.frame.width + 0.5 < cell.frame.width {
            caption.width = first.frame.width
            if let fitted = image(caption.frame(width: cell.frame.width), for: pet) {
                animate(label, "contents", from: fitted, to: fitted, motion: motion)
            }
        }
        let dx = first.frame.midX - cell.frame.midX
        let dy = cell.frame.minY + cell.foot - first.frame.minY - first.foot
        if dx != 0 || dy != 0 {
            let origin = CGPoint(x: group.position.x + dx, y: dy)
            animate(group, "position", from: origin, to: group.position, motion: motion)
        }
        if first.width != cell.width {
            let start = first.width / pet.sprite.base
            animate(body, "transform.scale", from: start, to: scale, motion: motion)
            animate(shade, "transform.scale.x", from: start, to: scale, motion: motion)
        }
        // A taller neighbor can change this mark's offset from the shared
        // baseline even when the pet itself stays the same size.
        if mark.contents != nil {
            let origin = markPoint(first)
            if origin != mark.position {
                animate(mark, "position", from: origin, to: mark.position, motion: motion)
            }
        }
    }

    func show(_ pet: MovingPet) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if previous?.sprite.image !== pet.sprite.image {
            body.contents = pet.sprite.image
        }
        if previous?.sprite.base != pet.sprite.base || previous?.sprite.aspect != pet.sprite.aspect {
            let width = pet.sprite.base
            body.bounds = CGRect(x: 0, y: 0, width: width, height: width / pet.sprite.aspect)
            shade.shadowPath = CGPath(ellipseIn: CGRect(x: -width * 0.38, y: -2, width: width * 0.76, height: 3.5),
                                      transform: nil)
        }
        shade.shadowOpacity = pet.dark ? 0.22 : 0.13
        updateText(pet)
        move(pet)
        if pet.state == .active && !pet.reduced {
            if body.animation(forKey: "hop") == nil {
                let hop = CAKeyframeAnimation(keyPath: "position.y")
                hop.isAdditive = true
                hop.values = [0, 2.5, 0, 0]
                hop.duration = 2.5
                hop.keyTimes = [0, 0.072, 0.16, 1]
                hop.timingFunctions = [.init(name: .easeOut), .init(name: .easeIn), .init(name: .linear)]
                hop.repeatCount = .infinity
                body.add(hop, forKey: "hop")
            }
        } else {
            body.removeAnimation(forKey: "hop")
        }
        previous = pet
    }
}
