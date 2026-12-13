import Foundation
import UIKit
import ChitgramCore

/// New Year snow over the chat list: Telegram-Android's flakes (`SnowflakesEffect` of the kind drawn over a chat's
/// wallpaper: dots and six-armed flakes that appear anywhere, drift down at 70–110°, fade in over 0.2 s and out over the
/// last 2 s of their 3–5 s), at most 90 as Android's `SnowView`. Each flake is a layer moved on every frame. The view
/// takes no touches, and asks for no frames while it is out of a window, hidden, out of season, switched off, in Low
/// Power Mode or with Reduce Motion (`ChitgramNewYear.snowIsOn`).
public final class ChitgramSnowView: UIView {
    private final class Flake {
        let layer = CALayer()
        var x: CGFloat = 0.0
        var y: CGFloat = 0.0
        var vx: CGFloat = 0.0
        var vy: CGFloat = 0.0
        var velocity: CGFloat = 0.0
        var lifeTime: Double = 0.0
        var currentTime: Double = 0.0
        var scale: CGFloat = 1.0
        var isFlake = false
    }

    private let maxCount: Int
    private var flakes: [Flake] = []
    private var freeFlakes: [Flake] = []
    private var displayLink: CADisplayLink?
    private var lastTimestamp: CFTimeInterval = 0.0
    private var dotImage: CGImage?
    private var flakeImage: CGImage?

    /// White on a dark theme; on a light one a colour of the title bar, because white snow is lost on white.
    public var color: UIColor = .white {
        didSet {
            if !self.color.isEqual(oldValue) {
                self.dotImage = nil
                self.flakeImage = nil
                for flake in self.flakes {
                    flake.layer.contents = self.image(isFlake: flake.isFlake)
                }
            }
        }
    }

    override public var isHidden: Bool {
        didSet {
            self.updateRunning()
        }
    }

    public init(maxCount: Int = 90) {
        self.maxCount = maxCount
        super.init(frame: CGRect())
        self.isUserInteractionEnabled = false
        self.accessibilityElementsHidden = true
        self.clipsToBounds = true

        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            ChitgramPreferences.didChangeNotification,
            Notification.Name.NSProcessInfoPowerStateDidChange,
            UIAccessibility.reduceMotionStatusDidChangeNotification,
            UIApplication.significantTimeChangeNotification
        ]
        for name in names {
            center.addObserver(self, selector: #selector(self.conditionsChanged), name: name, object: nil)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        self.displayLink?.invalidate()
    }

    /// The switch, the season, Low Power Mode or Reduce Motion changed; some of them say so from another thread.
    @objc private func conditionsChanged() {
        if Thread.isMainThread {
            self.updateRunning()
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.updateRunning()
            }
        }
    }

    override public func didMoveToWindow() {
        super.didMoveToWindow()
        self.updateRunning()
    }

    override public func layoutSubviews() {
        super.layoutSubviews()
        self.updateRunning()
    }

    /// Starts the frames when the snow may fall here now, else stops them and lets the flakes go.
    public func updateRunning() {
        let shouldRun = self.window != nil && !self.isHidden && self.bounds.width > 0.0 && self.bounds.height > 0.0 && ChitgramNewYear.snowIsOn
        if shouldRun {
            if self.displayLink == nil {
                let link = CADisplayLink(target: ChitgramSnowFrameTarget(view: self), selector: #selector(ChitgramSnowFrameTarget.frame(_:)))
                // The flakes move about 15 pt a second: half of the screen's rate is smooth for them and spares power.
                link.preferredFramesPerSecond = 30
                link.add(to: .main, forMode: .common)
                self.displayLink = link
                self.lastTimestamp = 0.0
            }
        } else if let link = self.displayLink {
            link.invalidate()
            self.displayLink = nil
            for flake in self.flakes {
                flake.layer.removeFromSuperlayer()
            }
            self.flakes.removeAll()
            self.freeFlakes.removeAll()
        }
    }

    /// One frame: new flakes while there is room (Android: ten tries a frame, each with a chance of 0.3), then every
    /// flake moved, faded and let go at the end of its life.
    fileprivate func step(timestamp: CFTimeInterval) {
        let size = self.bounds.size
        if size.width <= 0.0 || size.height <= 0.0 {
            return
        }
        // milliseconds, as Android counts; one step never covers more than a frame at this rate
        let dt: Double = self.lastTimestamp == 0.0 ? 0.0 : min(34.0, (timestamp - self.lastTimestamp) * 1000.0)
        self.lastTimestamp = timestamp

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        for _ in 0 ..< 10 where self.flakes.count < self.maxCount {
            if CGFloat.random(in: 0.0 ..< 1.0) <= 0.7 {
                continue
            }
            let flake = self.freeFlakes.popLast() ?? Flake()
            flake.x = CGFloat.random(in: 0.0 ..< size.width)
            flake.y = CGFloat.random(in: 0.0 ..< size.height)
            let angle = CGFloat(Int.random(in: 0 ..< 40) - 20 + 90) * CGFloat.pi / 180.0
            flake.vx = cos(angle)
            flake.vy = sin(angle)
            flake.currentTime = 0.0
            flake.scale = CGFloat.random(in: 0.0 ..< 1.2)
            flake.isFlake = Bool.random()
            flake.lifeTime = 3000.0 + Double(Int.random(in: 0 ..< 2000))
            // Android's speed is in pixels of a 3x screen; here in points
            flake.velocity = (20.0 + CGFloat.random(in: 0.0 ..< 4.0)) / 3.0
            flake.layer.contents = self.image(isFlake: flake.isFlake)
            flake.layer.contentsScale = UIScreen.main.scale
            flake.layer.opacity = 0.0
            self.layer.addSublayer(flake.layer)
            self.flakes.append(flake)
        }

        var index = 0
        while index < self.flakes.count {
            let flake = self.flakes[index]
            if flake.currentTime >= flake.lifeTime {
                flake.layer.removeFromSuperlayer()
                if self.freeFlakes.count < 40 {
                    self.freeFlakes.append(flake)
                }
                self.flakes.remove(at: index)
                continue
            }
            let alpha: CGFloat
            if flake.currentTime < 200.0 {
                let t = CGFloat(flake.currentTime / 200.0)
                alpha = t * t
            } else if flake.lifeTime - flake.currentTime < 2000.0 {
                let t = 1.0 - CGFloat((flake.lifeTime - flake.currentTime) / 2000.0)
                alpha = 1.0 - t * t
            } else {
                alpha = 1.0
            }
            flake.x += flake.vx * flake.velocity * CGFloat(dt) / 500.0
            flake.y += flake.vy * flake.velocity * CGFloat(dt) / 500.0
            flake.currentTime += dt

            if flake.isFlake {
                // Android draws the flake's picture centred on the point, scaled by the flake's size
                let side = 10.0 * flake.scale
                flake.layer.frame = CGRect(x: flake.x - side / 2.0, y: flake.y - side / 2.0, width: side, height: side)
            } else {
                flake.layer.frame = CGRect(x: flake.x - 0.75, y: flake.y - 0.75, width: 1.5, height: 1.5)
            }
            flake.layer.opacity = Float(alpha)
            index += 1
        }

        CATransaction.commit()
    }

    /// The two pictures in the current colour: a round dot 1.5 pt across, and Telegram's six-armed flake 10 pt across
    /// (`SnowflakesEffect.createParticlesBitmap`: arms 4 pt long, each with two barbs, lines 0.5 pt).
    private func image(isFlake: Bool) -> CGImage? {
        if isFlake, let flakeImage = self.flakeImage {
            return flakeImage
        }
        if !isFlake, let dotImage = self.dotImage {
            return dotImage
        }
        let format = UIGraphicsImageRendererFormat.preferred()
        format.opaque = false
        let color = self.color
        if isFlake {
            let image = UIGraphicsImageRenderer(size: CGSize(width: 10.0, height: 10.0), format: format).image { rendererContext in
                let context = rendererContext.cgContext
                context.setStrokeColor(color.cgColor)
                context.setLineWidth(0.5)
                context.setLineCap(.round)
                let px: CGFloat = 4.0
                let px1: CGFloat = -0.57 * 2.0
                let py1: CGFloat = 1.55 * 2.0
                let x: CGFloat = 5.0
                let y: CGFloat = 5.0
                var angle = -CGFloat.pi / 2.0
                for _ in 0 ..< 6 {
                    let armX = cos(angle) * px
                    let armY = sin(angle) * px
                    let barbX = armX * 0.66
                    let barbY = armY * 0.66
                    context.move(to: CGPoint(x: x, y: y))
                    context.addLine(to: CGPoint(x: x + armX, y: y + armY))
                    let angle2 = angle - CGFloat.pi / 2.0
                    context.move(to: CGPoint(x: x + barbX, y: y + barbY))
                    context.addLine(to: CGPoint(x: x + cos(angle2) * px1 - sin(angle2) * py1, y: y + sin(angle2) * px1 + cos(angle2) * py1))
                    context.move(to: CGPoint(x: x + barbX, y: y + barbY))
                    context.addLine(to: CGPoint(x: x - cos(angle2) * px1 - sin(angle2) * py1, y: y - sin(angle2) * px1 + cos(angle2) * py1))
                    angle += CGFloat.pi / 3.0
                }
                context.strokePath()
            }.cgImage
            self.flakeImage = image
            return image
        } else {
            let image = UIGraphicsImageRenderer(size: CGSize(width: 1.5, height: 1.5), format: format).image { rendererContext in
                rendererContext.cgContext.setFillColor(color.cgColor)
                rendererContext.cgContext.fillEllipse(in: CGRect(x: 0.0, y: 0.0, width: 1.5, height: 1.5))
            }.cgImage
            self.dotImage = image
            return image
        }
    }
}

/// The display link's target: it holds the view weakly, because a display link keeps its target alive.
private final class ChitgramSnowFrameTarget: NSObject {
    private weak var view: ChitgramSnowView?

    init(view: ChitgramSnowView) {
        self.view = view
    }

    @objc func frame(_ link: CADisplayLink) {
        self.view?.step(timestamp: link.timestamp)
    }
}
