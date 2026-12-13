import Foundation
import UIKit
import Display
import AppBundle

private var chitgramMarkImages: [CGFloat: UIImage] = [:]

/// The Chitgram logo tile at a status size, with its rounded corners (Android `ChitgramBadgeDrawable` at rest). Main
/// thread, cached by size.
func chitgramMarkImage(size: CGSize) -> UIImage? {
    let side = floor(min(size.width, size.height) * 0.94)
    if side <= 0.0 {
        return nil
    }
    if let image = chitgramMarkImages[side] {
        return image
    }
    guard let tile = UIImage(bundleImageName: "Chitgram/BadgeTile") else {
        return nil
    }
    let image = generateImage(CGSize(width: side, height: side), rotatedContext: { size, context in
        let bounds = CGRect(origin: CGPoint(), size: size)
        context.clear(bounds)
        UIGraphicsPushContext(context)
        UIBezierPath(roundedRect: bounds, cornerRadius: size.width * 0.225).addClip()
        tile.draw(in: bounds)
        UIGraphicsPopContext()
    })
    chitgramMarkImages[side] = image
    return image
}

/// Every `chitgramMarkCycle` seconds the mark plays for `chitgramMarkPlay` seconds (Android `CYCLE_MS`, `ANIM_MS`).
private let chitgramMarkCycle: Double = 9.0
private let chitgramMarkPlay: Double = 2.8
/// How far the doubles travel from the C, as a part of the tile (Android `ECHO`), and the tile's corner radius.
private let chitgramMarkEcho: CGFloat = 0.06
private let chitgramMarkCorner: CGFloat = 0.225

/// The C alone and its lime and pink doubles (Android `chitgram_badge_glyph` drawn through `LIME` and `PINK`).
private var chitgramMarkGlyphs: (white: CGImage, lime: CGImage, pink: CGImage)?

private func chitgramMarkGlyphImages() -> (white: CGImage, lime: CGImage, pink: CGImage)? {
    if let glyphs = chitgramMarkGlyphs {
        return glyphs
    }
    guard let glyph = UIImage(bundleImageName: "Chitgram/BadgeGlyph"), let white = glyph.cgImage, let lime = generateTintedImage(image: glyph, color: UIColor(rgb: 0xC6FF3D))?.cgImage, let pink = generateTintedImage(image: glyph, color: UIColor(rgb: 0xFF3D9A))?.cgImage else {
        return nil
    }
    let glyphs = (white: white, lime: lime, pink: pink)
    chitgramMarkGlyphs = glyphs
    return glyphs
}

/// A moment of the play (0…1 of `chitgramMarkPlay`) as a key time of the whole cycle.
private func chitgramMarkKeyTime(_ t: Double) -> NSNumber {
    return NSNumber(value: t * chitgramMarkPlay / chitgramMarkCycle)
}

/// The Chitgram mark's play over the still tile in an icon layer (Android `ChitgramBadgeDrawable`): a band of light
/// crosses the tile, the C's lime and pink doubles (the app icon's neon) slide out from behind it and back, and the
/// tile breathes as they close. Core Animation runs it on one clock for every mark (media time modulo the cycle), so
/// a list of marks moves together and nothing is drawn between plays. Not while the host says its animations are
/// off screen, nor with Reduce Motion.
func chitgramUpdateMarkAnimation(iconLayer: CALayer, isMark: Bool, animates: Bool) {
    let existing = iconLayer.sublayers?.first(where: { $0 is ChitgramMarkAnimationLayer }) as? ChitgramMarkAnimationLayer
    guard isMark, animates, !UIAccessibility.isReduceMotionEnabled, iconLayer.bounds.width > 0.0, let tile = iconLayer.contents, let glyphs = chitgramMarkGlyphImages() else {
        existing?.removeFromSuperlayer()
        return
    }
    let layer: ChitgramMarkAnimationLayer
    if let existing {
        layer = existing
    } else {
        layer = ChitgramMarkAnimationLayer()
        iconLayer.addSublayer(layer)
    }
    layer.update(size: iconLayer.bounds.size, tile: tile, glyphs: glyphs)
}

private final class ChitgramMarkAnimationLayer: SimpleLayer {
    private let tileLayer = SimpleLayer()
    private let clipLayer = SimpleLayer()
    private let shineLayer = CAGradientLayer()
    private let limeLayer = SimpleLayer()
    private let pinkLayer = SimpleLayer()
    private let glyphLayer = SimpleLayer()
    private var laidOutSide: CGFloat = 0.0

    override init() {
        super.init()
        self.addSublayer(self.tileLayer)
        self.clipLayer.masksToBounds = true
        self.addSublayer(self.clipLayer)
        self.shineLayer.startPoint = CGPoint(x: 0.0, y: 0.5)
        self.shineLayer.endPoint = CGPoint(x: 1.0, y: 0.5)
        self.shineLayer.colors = [UIColor(white: 1.0, alpha: 0.0).cgColor, UIColor(white: 1.0, alpha: 0x55 / 255.0).cgColor, UIColor(white: 1.0, alpha: 0.0).cgColor]
        self.shineLayer.locations = [0.0, 0.5, 1.0]
        self.clipLayer.addSublayer(self.shineLayer)
        self.clipLayer.addSublayer(self.limeLayer)
        self.clipLayer.addSublayer(self.pinkLayer)
        self.clipLayer.addSublayer(self.glyphLayer)
        for layer in [self.shineLayer, self.limeLayer, self.pinkLayer, self.glyphLayer] as [CALayer] {
            layer.opacity = 0.0
        }
        // Animations are dropped while the app is in the background: put them back, on the shared clock.
        self.didEnterHierarchy = { [weak self] in
            self?.installAnimations()
        }
    }

    override init(layer: Any) {
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(size: CGSize, tile: Any, glyphs: (white: CGImage, lime: CGImage, pink: CGImage)) {
        let side = min(size.width, size.height)
        let bounds = CGRect(origin: CGPoint(), size: CGSize(width: side, height: side))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer {
            CATransaction.commit()
        }
        self.frame = CGRect(origin: CGPoint(x: floor((size.width - side) / 2.0), y: floor((size.height - side) / 2.0)), size: bounds.size)
        self.tileLayer.contents = tile
        self.tileLayer.frame = bounds
        self.clipLayer.frame = bounds
        self.clipLayer.cornerRadius = side * chitgramMarkCorner
        self.glyphLayer.contents = glyphs.white
        self.limeLayer.contents = glyphs.lime
        self.pinkLayer.contents = glyphs.pink
        for layer in [self.glyphLayer, self.limeLayer, self.pinkLayer] {
            layer.frame = bounds
        }
        // The band: half the tile wide, tall enough to cross it when turned by 20°.
        self.shineLayer.bounds = CGRect(origin: CGPoint(), size: CGSize(width: side * 0.5, height: side * 1.6))
        self.shineLayer.position = CGPoint(x: -side * 0.35, y: side * 0.5)
        self.shineLayer.transform = CATransform3DMakeRotation(-20.0 * CGFloat.pi / 180.0, 0.0, 0.0, 1.0)

        if self.laidOutSide != side || self.animation(forKey: "chitgramBreathe") == nil {
            self.laidOutSide = side
            self.installAnimations()
        }
    }

    private func installAnimations() {
        let side = self.laidOutSide
        if side <= 0.0 {
            return
        }
        let now = CACurrentMediaTime()
        let beginTime = self.convertTime(now, from: nil) - fmod(now, chitgramMarkCycle)

        func keyframes(_ keyPath: String, values: [Any], keyTimes: [NSNumber], discrete: Bool = false) -> CAKeyframeAnimation {
            let animation = CAKeyframeAnimation(keyPath: keyPath)
            animation.values = values
            animation.keyTimes = keyTimes
            if discrete {
                animation.calculationMode = .discrete
            }
            animation.duration = chitgramMarkCycle
            animation.repeatCount = .infinity
            animation.beginTime = beginTime
            animation.isRemovedOnCompletion = false
            return animation
        }
        // shown only while its part plays: values one fewer than key times
        func visible(from: Double, to: Double) -> CAKeyframeAnimation {
            return keyframes("opacity", values: [0.0, 1.0, 0.0] as [NSNumber], keyTimes: [0.0, chitgramMarkKeyTime(from), chitgramMarkKeyTime(to), 1.0], discrete: true)
        }

        // The band of light: across the tile from 0.04 to 0.30 of the play (Android: from 0.6 of the tile left of it,
        // 1.7 tiles on).
        let startX = -side * 0.35
        let endX = startX + side * 1.7
        self.shineLayer.add(keyframes("position.x", values: [NSNumber(value: Double(startX)), NSNumber(value: Double(startX)), NSNumber(value: Double(endX)), NSNumber(value: Double(endX))], keyTimes: [0.0, chitgramMarkKeyTime(0.04), chitgramMarkKeyTime(0.30), 1.0]), forKey: "chitgramShine")
        self.shineLayer.add(visible(from: 0.04, to: 0.30), forKey: "chitgramShineVisible")

        // The doubles: out from behind the C and back from 0.36 to 0.86, lime up and left, pink down and right; the
        // white C drawn again over them.
        let center = CGPoint(x: side / 2.0, y: side / 2.0)
        var times: [NSNumber] = [0.0]
        var limeValues: [NSValue] = [NSValue(cgPoint: center)]
        var pinkValues: [NSValue] = [NSValue(cgPoint: center)]
        let steps = 10
        for step in 0 ... steps {
            let t = 0.36 + 0.50 * Double(step) / Double(steps)
            let d = side * chitgramMarkEcho * CGFloat(sin(Double(step) / Double(steps) * Double.pi))
            times.append(chitgramMarkKeyTime(t))
            limeValues.append(NSValue(cgPoint: CGPoint(x: center.x - d, y: center.y - d * 0.75)))
            pinkValues.append(NSValue(cgPoint: CGPoint(x: center.x + d, y: center.y + d * 0.75)))
        }
        times.append(1.0)
        limeValues.append(NSValue(cgPoint: center))
        pinkValues.append(NSValue(cgPoint: center))
        self.limeLayer.add(keyframes("position", values: limeValues, keyTimes: times), forKey: "chitgramEcho")
        self.pinkLayer.add(keyframes("position", values: pinkValues, keyTimes: times), forKey: "chitgramEcho")
        for layer in [self.limeLayer, self.pinkLayer, self.glyphLayer] {
            layer.add(visible(from: 0.36, to: 0.86), forKey: "chitgramEchoVisible")
        }

        // The tile breathes as the doubles close, 0.80 to 0.96 of the play.
        var breatheTimes: [NSNumber] = [0.0]
        var breatheValues: [NSNumber] = [1.0]
        for step in 0 ... steps {
            let t = 0.80 + 0.16 * Double(step) / Double(steps)
            breatheTimes.append(chitgramMarkKeyTime(t))
            breatheValues.append(NSNumber(value: 1.0 + 0.06 * sin(Double(step) / Double(steps) * Double.pi)))
        }
        breatheTimes.append(1.0)
        breatheValues.append(1.0)
        self.add(keyframes("transform.scale", values: breatheValues, keyTimes: breatheTimes), forKey: "chitgramBreathe")
    }
}
