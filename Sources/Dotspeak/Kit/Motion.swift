import AppKit

/// How things move. Every motion in the app is asked for here, so that all of it can be stopped at once: for a
/// picture, for a test run, and when the Mac is set to reduce motion.
@MainActor
enum Motion {
    /// Debug: DOTSPEAK_MOVES=1 keeps things moving in a scratch home, so the motion itself can be looked at.
    static let forced = App.environment["DOTSPEAK_MOVES"] == "1"

    static var on: Bool {
        if Look.still { return false }
        if forced { return true }
        return !MainWindow.offScreen && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// A pointer coming or going.
    nonisolated static let quick: CFTimeInterval = 0.14
    /// Something taking its place.
    nonisolated static let smooth: CFTimeInterval = 0.24
    /// Fast at first and gentle at the end: how a thing arrives.
    nonisolated(unsafe) static let arrive = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)
    /// Gentle at first: how a thing leaves.
    nonisolated(unsafe) static let leave = CAMediaTimingFunction(controlPoints: 0.4, 0, 1, 1)

    /// A spring that settles with barely a bounce.
    static func spring(_ keyPath: String, stiffness: CGFloat = 520, damping: CGFloat = 38) -> CASpringAnimation {
        let spring = CASpringAnimation(keyPath: keyPath)
        spring.mass = 1
        spring.stiffness = stiffness
        spring.damping = damping
        spring.duration = spring.settlingDuration
        return spring
    }

    /// A button going down under the pointer and coming back up. Only what is seen changes: the layer itself
    /// stays where its view put it.
    static func press(_ layer: CALayer?, down: Bool, to scale: CGFloat = 0.96) {
        guard let layer else { return }
        guard on else {
            layer.removeAnimation(forKey: "press")
            return
        }
        let now = (layer.presentation() ?? layer).transform
        if down {
            let move = CABasicAnimation(keyPath: "transform")
            move.fromValue = NSValue(caTransform3D: now)
            move.toValue = NSValue(caTransform3D: layer.scaled(scale))
            move.duration = 0.09
            move.timingFunction = arrive
            move.fillMode = .forwards
            move.isRemovedOnCompletion = false
            layer.add(move, forKey: "press")
        } else {
            guard layer.animation(forKey: "press") != nil else { return }
            let back = spring("transform", stiffness: 600, damping: 30)
            back.fromValue = NSValue(caTransform3D: now)
            back.toValue = NSValue(caTransform3D: CATransform3DIdentity)
            layer.add(back, forKey: "press")
        }
    }

    /// Lets views travel to where a change puts them, and grow to the size it gives them, where they would
    /// otherwise simply be there. `change` has to leave the views laid out.
    static func carry(_ views: [NSView], _ change: () -> Void) {
        guard on else {
            change()
            return
        }
        let before = views.map(\.frame)
        change()
        for (view, old) in zip(views, before) { travel(view, from: old) }
    }

    /// Lets a view that has just been put somewhere get there from where it was.
    static func travel(_ view: NSView, from old: CGRect, after delay: CFTimeInterval = 0) {
        guard on, let layer = view.layer else { return }
        let new = view.frame
        let begin = layer.convertTime(CACurrentMediaTime(), from: nil) + delay
        if old.origin != new.origin {
            let move = spring("position")
            move.isAdditive = true
            move.fromValue = NSValue(point: CGPoint(x: old.minX - new.minX, y: old.minY - new.minY))
            move.toValue = NSValue(point: .zero)
            move.beginTime = begin
            move.fillMode = .backwards
            layer.add(move, forKey: "carry.position")
        }
        if old.size != new.size {
            let grow = spring("bounds.size")
            grow.isAdditive = true
            grow.fromValue = NSValue(size: CGSize(width: old.width - new.width, height: old.height - new.height))
            grow.toValue = NSValue(size: .zero)
            grow.beginTime = begin
            grow.fillMode = .backwards
            layer.add(grow, forKey: "carry.size")
        }
    }

    /// A view saying no: a short shake from side to side.
    static func refuse(_ view: NSView) {
        guard on, let layer = view.layer else { return }
        let shake = CAKeyframeAnimation(keyPath: "transform.translation.x")
        shake.values = [0, -6, 5, -3, 2, 0]
        shake.keyTimes = [0, 0.18, 0.4, 0.62, 0.82, 1]
        shake.duration = 0.32
        shake.isAdditive = true
        layer.add(shake, forKey: "refuse")
    }

    /// A row going out of its list: it fades where it is, and is taken out when it has gone.
    static func remove(_ view: NSView) {
        guard on, let layer = view.layer, !view.isHidden, view.window != nil else {
            view.removeFromSuperview()
            return
        }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = (layer.presentation() ?? layer).opacity
        fade.toValue = 0
        fade.duration = 0.11
        fade.timingFunction = leave
        fade.fillMode = .forwards
        fade.isRemovedOnCompletion = false
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak view] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { view?.removeFromSuperview() }
            }
        }
        layer.add(fade, forKey: "exit")
        CATransaction.commit()
    }

    /// A view coming into sight: out of nothing, and into its place from a little below or from one side. It can
    /// wait a moment first, so that several things arrive one after another.
    static func enter(_ view: NSView, from below: CGFloat = 8, aside: CGFloat = 0, over duration: CFTimeInterval = smooth, after delay: CFTimeInterval = 0) {
        guard on, let layer = view.layer else { return }
        let begin = layer.convertTime(CACurrentMediaTime(), from: nil) + delay
        layer.removeAnimation(forKey: "exit")
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = duration * 0.8
        fade.timingFunction = arrive
        fade.beginTime = begin
        fade.fillMode = .backwards
        layer.add(fade, forKey: "arrive.opacity")
        guard below != 0 || aside != 0 else { return }
        let rise = CABasicAnimation(keyPath: "transform")
        rise.fromValue = NSValue(caTransform3D: CATransform3DMakeTranslation(aside, below, 0))
        rise.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        rise.duration = duration
        rise.timingFunction = arrive
        rise.beginTime = begin
        rise.fillMode = .backwards
        layer.add(rise, forKey: "arrive.transform")
    }

    /// A view going out of sight to one side. It is hidden when it has gone, unless `stays` says it is wanted
    /// again by then.
    static func exit(_ view: NSView, aside: CGFloat, stays: @escaping @MainActor () -> Bool = { false }) {
        guard on, let layer = view.layer, !view.isHidden else {
            view.isHidden = true
            return
        }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = (layer.presentation() ?? layer).opacity
        fade.toValue = 0
        let slide = CABasicAnimation(keyPath: "transform")
        slide.fromValue = NSValue(caTransform3D: CATransform3DIdentity)
        slide.toValue = NSValue(caTransform3D: CATransform3DMakeTranslation(aside, 0, 0))
        let both = CAAnimationGroup()
        both.animations = [fade, slide]
        both.duration = 0.16
        both.timingFunction = leave
        both.fillMode = .forwards
        both.isRemovedOnCompletion = false
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak view] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let view else { return }
                    if !stays() { view.isHidden = true }
                    view.layer?.removeAnimation(forKey: "exit")
                }
            }
        }
        layer.removeAnimation(forKey: "arrive.opacity")
        layer.removeAnimation(forKey: "arrive.transform")
        layer.add(both, forKey: "exit")
        CATransaction.commit()
    }

    /// Shows or hides a view by fading it. A view that is shown can wait a moment before it starts to.
    static func fade(_ view: NSView, shown: Bool, over duration: CFTimeInterval = quick, after delay: CFTimeInterval = 0) {
        let was = !view.isHidden
        guard was != shown else { return }
        guard on, let layer = view.layer else {
            view.isHidden = !shown
            return
        }
        if shown {
            view.isHidden = false
            layer.removeAnimation(forKey: "fade")
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = duration
            fade.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + delay
            fade.fillMode = .backwards
            layer.add(fade, forKey: "fade")
        } else {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = (layer.presentation() ?? layer).opacity
            fade.toValue = 0
            fade.duration = duration
            layer.add(fade, forKey: "fade")
            view.isHidden = true
        }
    }
}

extension CALayer {
    /// Whether nothing on it moves, nor on anything in it.
    var isStill: Bool { (animationKeys() ?? []).isEmpty && (sublayers ?? []).allSatisfy(\.isStill) }

    /// A size about the layer's own middle, moved down by `dy`, wherever the layer is held from.
    func scaled(_ scale: CGFloat, dy: CGFloat = 0) -> CATransform3D {
        let x = bounds.width * (0.5 - anchorPoint.x)
        let y = bounds.height * (0.5 - anchorPoint.y)
        var transform = CATransform3DMakeTranslation(x, y + dy, 0)
        transform = CATransform3DScale(transform, scale, scale, 1)
        return CATransform3DTranslate(transform, -x, -y, 0)
    }

    /// Sets a property and gets there over a moment, from wherever the layer is seen to be now.
    @MainActor
    func glide(_ keyPath: String, to value: Any?, over duration: CFTimeInterval = Motion.quick, curve: CAMediaTimingFunction = Motion.arrive) {
        let old = self.value(forKeyPath: keyPath)
        if let old, let value, CFEqual(old as CFTypeRef, value as CFTypeRef) { return }
        let from = (presentation() ?? self).value(forKeyPath: keyPath)
        withoutAnimation { setValue(value, forKeyPath: keyPath) }
        guard Motion.on, from != nil, value != nil else {
            removeAnimation(forKey: "glide." + keyPath)
            return
        }
        let move = CABasicAnimation(keyPath: keyPath)
        move.fromValue = from
        move.toValue = value
        move.duration = duration
        move.timingFunction = curve
        add(move, forKey: "glide." + keyPath)
    }

    /// Sets a property and lets it settle there like a spring.
    @MainActor
    func settle(_ keyPath: String, to value: Any, stiffness: CGFloat = 520, damping: CGFloat = 38) {
        let from = (presentation() ?? self).value(forKeyPath: keyPath)
        withoutAnimation { setValue(value, forKeyPath: keyPath) }
        guard Motion.on, let from else {
            removeAnimation(forKey: "settle." + keyPath)
            return
        }
        let spring = Motion.spring(keyPath, stiffness: stiffness, damping: damping)
        spring.fromValue = from
        spring.toValue = value
        add(spring, forKey: "settle." + keyPath)
    }
}
