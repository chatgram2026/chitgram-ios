import Foundation
import UIKit
import CoreText
import AppBundle
import ChitgramCore

/// Android's "Yangi yil bezagi" (`org.fenixuz.snow.NewYear`): the hat on the first letter of the chat list's title and
/// snow over the chat list, from 1 December to 14 January. One switch, Chitgram settings › Ko'rinish (958 / 959), on
/// by default and kept on this device only (`ChitgramPreferences.Key.newYear` is not in the settings copy).
public enum ChitgramNewYear {
    /// 1 December – 14 January, by the phone's own calendar.
    public static func isSeason(_ date: Date = Date()) -> Bool {
        let components = Calendar.current.dateComponents([.month, .day], from: date)
        guard let month = components.month, let day = components.day else {
            return false
        }
        return month == 12 || (month == 1 && day <= 14)
    }

    /// Is the hat worn now?
    public static var hatIsOn: Bool {
        return ChitgramPreferences.shared.bool(.newYear) && self.isSeason()
    }

    /// Does the snow fall now? As the hat, but not in Low Power Mode or with Reduce Motion (Android: not in Power
    /// Saving).
    public static var snowIsOn: Bool {
        return self.hatIsOn && !ProcessInfo.processInfo.isLowPowerModeEnabled && !UIAccessibility.isReduceMotionEnabled
    }

    /// The snow's colour: white on a dark theme; on a light one `lightColor` (the title bar's accent), because white
    /// snow is lost on white.
    public static func snowColor(isDark: Bool, lightColor: UIColor) -> UIColor {
        return isDark ? .white : lightColor
    }

    /// Telegram-Android's own hat picture (`R.drawable.newyear`, 14 × 8 at a 20 pt title), drawn in the title's
    /// colour so the letter and the hat read as one shape.
    static let hatImage: UIImage? = UIImage(bundleImageName: "Chitgram/NewYearHat")?.withRenderingMode(.alwaysTemplate)

    /// Where the hat sits on the first letter of `text` drawn with `font` by Telegram's TextNode (first baseline one
    /// ascent below the top, rounded down to the pixel), in the text's own coordinates; nil when there is no letter.
    /// Android's numbers (`NewYear.placeHat`): its lower edge 2.5 below the letter's top and its middle 2.5 left of the
    /// letter's middle at a 20 pt title, all scaled with the title, so the pompom hangs out on the left and the letter
    /// stays readable.
    static func hatFrame(text: String, font: UIFont) -> CGRect? {
        guard let first = text.first, !first.isWhitespace else {
            return nil
        }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: String(first), attributes: [.font: font]))
        let glyph = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        if glyph.width <= 0.0 || glyph.height <= 0.0 {
            return nil
        }
        let screenScale = max(1.0, UIScreen.main.scale)
        let baseline = floor(font.ascender * screenScale) / screenScale
        let letterTop = baseline - glyph.maxY
        let scale = font.pointSize / 20.0
        let size = CGSize(width: 14.0 * scale, height: 8.0 * scale)
        let left = glyph.minX + (glyph.width - size.width) / 2.0 - 2.5 * scale
        let bottom = letterTop + 2.5 * scale
        return CGRect(x: left, y: bottom - size.height, width: size.width, height: size.height)
    }
}

/// The hat over a title. The title's owner keeps one and calls `update` from its layout; the hat hides itself when the
/// switch goes off or the season ends, without waiting for that layout.
public final class ChitgramNewYearHatView: UIImageView {
    private var wears = false

    public init() {
        super.init(image: ChitgramNewYear.hatImage)
        self.isUserInteractionEnabled = false
        self.accessibilityElementsHidden = true
        self.isHidden = true

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(self.updateVisibility), name: ChitgramPreferences.didChangeNotification, object: nil)
        center.addObserver(self, selector: #selector(self.updateVisibility), name: UIApplication.significantTimeChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Puts the hat on the first letter of `text`, drawn with `font` from the top left of `host`, in `color`.
    /// `wears` says whether this title is one that wears it (the main chat list's).
    public func update(host: UIView, text: String, font: UIFont, color: UIColor, wears: Bool) {
        guard wears, self.image != nil, let frame = ChitgramNewYear.hatFrame(text: text, font: font) else {
            self.wears = false
            self.isHidden = true
            return
        }
        self.wears = true
        if self.superview !== host {
            host.addSubview(self)
        }
        self.tintColor = color
        self.frame = frame
        self.updateVisibility()
    }

    @objc private func updateVisibility() {
        // the preferences may say so from another thread
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.updateVisibility()
            }
            return
        }
        self.isHidden = !(self.wears && self.superview != nil && ChitgramNewYear.hatIsOn)
    }
}
