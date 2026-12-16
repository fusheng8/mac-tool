import AppKit
import QuartzCore

/// The view always holds the final state. Short, keyed animations only affect
/// presentation, so a second click can immediately supersede the first.
@MainActor
enum MacMotion {
    static let ease = CAMediaTimingFunction(controlPoints: 0.22, 0.76, 0.28, 1)
    static let transition: TimeInterval = 0.21

    static func enabled(in view: NSView) -> Bool {
        guard let window = view.window, window.isVisible, !view.isHiddenOrHasHiddenAncestor,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return false }
        return !window.isMiniaturized && !window.inLiveResize
    }

    /// Use only for deliberate content changes, never for live data sampling.
    static func replaceContent(_ view: NSView, duration: TimeInterval = 0.16) {
        guard enabled(in: view) else { return }
        view.wantsLayer = true
        let transition = CATransition()
        transition.type = .fade
        transition.duration = duration
        transition.timingFunction = ease
        view.layer?.add(transition, forKey: "mac.content")
    }

    static func invalidInput(_ view: NSView) {
        guard enabled(in: view) else { return }
        view.wantsLayer = true
        let nudge = CAKeyframeAnimation(keyPath: "position.x")
        nudge.isAdditive = true
        nudge.values = [0, -3, 3, -1.5, 0]
        nudge.duration = 0.19
        view.layer?.add(nudge, forKey: "mac.validation")
    }

    static func appear(_ view: NSView, x: CGFloat = 0, y: CGFloat = 0, duration: TimeInterval = transition) {
        guard enabled(in: view) else { return }
        view.wantsLayer = true
        guard let layer = view.layer else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = layer.animation(forKey: "mac.appear") == nil ? 0 : layer.presentation()?.opacity ?? 0
        fade.toValue = layer.opacity
        fade.duration = duration * 0.8
        fade.timingFunction = ease
        layer.add(fade, forKey: "mac.appear")
        guard x != 0 || y != 0 else { return }
        let slide = CABasicAnimation(keyPath: "position")
        slide.isAdditive = true
        slide.fromValue = NSPoint(x: x, y: view.superview?.isFlipped == true ? y : -y)
        slide.toValue = NSPoint.zero
        slide.duration = duration
        slide.timingFunction = ease
        layer.add(slide, forKey: "mac.slide")
    }

    static func move(_ layer: CALayer, from previous: CGPoint, duration: TimeInterval = transition) {
        guard previous != layer.position else { layer.removeAnimation(forKey: "mac.move"); return }
        let move = CABasicAnimation(keyPath: "position")
        move.fromValue = previous
        move.toValue = layer.position
        move.duration = duration
        move.timingFunction = ease
        layer.add(move, forKey: "mac.move")
    }

    static func highlight(_ layer: CALayer?, color: CGColor, animated: Bool) {
        guard let layer, layer.backgroundColor != color else { return }
        let old = layer.presentation()?.backgroundColor ?? layer.backgroundColor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.backgroundColor = color
        CATransaction.commit()
        guard animated, let old else { layer.removeAnimation(forKey: "mac.highlight"); return }
        let animation = CABasicAnimation(keyPath: "backgroundColor")
        animation.fromValue = old
        animation.toValue = color
        animation.duration = 0.13
        animation.timingFunction = ease
        layer.add(animation, forKey: "mac.highlight")
    }

    /// AppKit owns the backing layer's anchor. Keep the control centered without
    /// changing it, even for a flipped or constraint-managed view.
    static func pulse(_ view: NSView, scale: CGFloat = 0.94) {
        guard enabled(in: view) else { return }
        view.wantsLayer = true
        guard let layer = view.layer else { return }
        let x = (0.5 - layer.anchorPoint.x) * view.bounds.width
        let y = (0.5 - layer.anchorPoint.y) * view.bounds.height
        let center = CATransform3DMakeTranslation(x * (1 - scale), y * (1 - scale), 0)
        let pressed = CATransform3DScale(center, scale, scale, 1)
        let motion = CAKeyframeAnimation(keyPath: "transform")
        motion.values = [NSValue(caTransform3D: layer.presentation()?.transform ?? layer.transform),
                         NSValue(caTransform3D: pressed), NSValue(caTransform3D: layer.transform)]
        motion.keyTimes = [0, 0.34, 1]
        motion.timingFunctions = [ease, ease]
        motion.duration = 0.18
        layer.add(motion, forKey: "mac.pulse")
    }

    static func rotate(_ view: NSView, by angle: CGFloat, duration: TimeInterval = 0.19) {
        guard enabled(in: view) else { return }
        view.wantsLayer = true
        guard let layer = view.layer else { return }
        let x = (0.5 - layer.anchorPoint.x) * view.bounds.width
        let y = (0.5 - layer.anchorPoint.y) * view.bounds.height
        let motion = CAKeyframeAnimation(keyPath: "transform")
        let steps = 24
        motion.values = (0...steps).map { i in
            let start = CATransform3DMakeTranslation(x, y, 0)
            let rotation = CATransform3DRotate(start, angle * CGFloat(steps - i) / CGFloat(steps), 0, 0, 1)
            return NSValue(caTransform3D: CATransform3DTranslate(rotation, -x, -y, 0))
        }
        motion.timingFunction = ease
        motion.duration = duration
        layer.removeAnimation(forKey: "mac.pulse")
        layer.add(motion, forKey: "mac.rotation")
    }
}
