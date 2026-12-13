import Foundation
import UIKit
import Display
import ChitgramCore

/// The cards of the recap (Android 1.0.18 `wrapped/WrappedCards.kt`). The first three stand in for the stats: while
/// counting, when it failed, when there is too little.
enum ChitgramWrappedCard: Int {
    case loading
    case error
    case low
    case intro
    case number
    case friends
    case telegram
    case summary
}

/// What a card is painted from. The screen keeps one and changes it as the count goes on.
final class ChitgramWrappedScene {
    var stats: ChitgramWrappedStats?
    var year = 0
    /// A friend's loaded profile picture by peer id, or nil: a circle with the initial is drawn then.
    var avatars: [Int64: UIImage] = [:]
    /// Progress of the count, for the loading card.
    var done = 0
    var total = 0

    init() {
    }
}

/// Paints a recap card, the same way on the screen and into the 1080x1920 picture that is shared.
///
/// A card is laid out in a fixed 1080x1920 design space and scaled to fit the given content rectangle; the background
/// fills the whole canvas. Everything that matters sits between y = 260 and y = 1660 of the design: the top and bottom
/// bands are where a story viewer puts its own header and reply field, and where the screen puts its progress
/// segments, close button and Share button. Every card ends with the brand: the logo, "Chitgram" and the stores.
///
/// The look is the app logo's: near-black, lime and pink, big numbers drawn three times (lime up-left, pink
/// down-right, white on top). One painter is for one thread.
final class ChitgramWrappedPainter {
    static let background = UIColor(rgb: 0x0B0B0F)
    static let lime = UIColor(rgb: 0xC6FF3D)
    static let pink = UIColor(rgb: 0xFF3D9A)
    private static let dim = UIColor(white: 1.0, alpha: CGFloat(0xBD) / 255.0)
    private static let faint = UIColor(white: 1.0, alpha: CGFloat(0x26) / 255.0)
    private static let panelFill = UIColor(white: 1.0, alpha: CGFloat(0x12) / 255.0)

    static let width: CGFloat = 1080.0
    static let height: CGFloat = 1920.0
    private static let cx: CGFloat = 540.0

    private static let brand = "Chitgram"
    private static let store = "App Store · Google Play"

    private static let logo: UIImage? = UIImage(named: "novagram_logo")

    private enum Align {
        case left
        case center
        case right
    }

    private enum Face {
        case heavy
        case medium

        func font(_ size: CGFloat) -> UIFont {
            switch self {
            case .heavy:
                return UIFont.systemFont(ofSize: size, weight: .black)
            case .medium:
                return UIFont.systemFont(ofSize: size, weight: .bold)
            }
        }
    }

    init() {
    }

    /// Paints into a context whose origin is the top left.
    ///
    /// - Parameters:
    ///   - content: where the card's design space goes (the whole canvas for the shared picture)
    ///   - share: true for the shared picture: no "tap to continue"
    ///   - appear: 0…1, the card coming in (1 = fully shown)
    func draw(_ context: CGContext, size: CGSize, content: CGRect, card: ChitgramWrappedCard, scene: ChitgramWrappedScene, share: Bool, appear: CGFloat) {
        UIGraphicsPushContext(context)
        defer {
            UIGraphicsPopContext()
        }
        self.background(context, width: size.width, height: size.height, card: card)
        let scale = min(content.width / ChitgramWrappedPainter.width, content.height / ChitgramWrappedPainter.height)
        if scale <= 0.0 {
            return
        }
        let shown = max(0.0, min(1.0, appear))
        context.saveGState()
        defer {
            context.restoreGState()
        }
        context.translateBy(x: content.midX - ChitgramWrappedPainter.width * scale / 2.0, y: content.midY - ChitgramWrappedPainter.height * scale / 2.0 + (1.0 - shown) * 70.0 * scale)
        context.scaleBy(x: scale, y: scale)
        if shown < 1.0 {
            context.setAlpha(shown)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
        }
        switch card {
        case .loading:
            self.loading(context, scene: scene)
        case .error:
            self.message(context, titleId: ChitgramWrappedData.errorTitle, textId: ChitgramWrappedData.errorText)
        case .low:
            self.message(context, titleId: ChitgramWrappedData.lowTitle, textId: ChitgramWrappedData.lowText)
        case .intro:
            self.intro(context, scene: scene, share: share)
        case .number:
            if let stats = scene.stats {
                self.number(stats)
            }
        case .friends:
            if let stats = scene.stats {
                self.friends(context, scene: scene, stats: stats)
            }
        case .telegram:
            if let stats = scene.stats {
                self.telegram(context, stats: stats)
            }
        case .summary:
            if let stats = scene.stats {
                self.summary(context, stats: stats)
            }
        }
        if card != .summary {
            // the summary ends with a bigger brand of its own
            self.footer(context)
        }
        if shown < 1.0 {
            context.endTransparencyLayer()
        }
    }

    // MARK: Cards

    private func intro(_ context: CGContext, scene: ChitgramWrappedScene, share: Bool) {
        let cx = ChitgramWrappedPainter.cx
        self.logo(context, cx: cx, cy: 560.0, size: 440.0)
        self.double(ChitgramWrappedData.format(ChitgramWrappedData.introTitle, "\(scene.year)"), cx: cx, baseline: 1010.0, size: 140.0, maxWidth: 900.0)
        self.paragraph(ChitgramStrings.get(ChitgramWrappedData.introText), cx: cx, top: 1070.0, width: 820.0, size: 50.0, color: ChitgramWrappedPainter.dim)
        if !share {
            self.line(ChitgramStrings.get(ChitgramWrappedData.tapHint), x: cx, baseline: 1400.0, size: 38.0, color: ChitgramWrappedPainter.lime, maxWidth: 800.0, face: .medium)
        }
    }

    private func number(_ stats: ChitgramWrappedStats) {
        let cx = ChitgramWrappedPainter.cx
        let exchanged = stats.useExchanged
        self.line(ChitgramStrings.get(exchanged ? ChitgramWrappedData.exchangedTop : ChitgramWrappedData.wroteTop), x: cx, baseline: 560.0, size: 62.0, color: .white, maxWidth: 900.0, face: .medium)
        self.double(ChitgramWrappedData.number(stats.headline), cx: cx, baseline: 860.0, size: 290.0, maxWidth: 900.0)
        self.line(ChitgramStrings.get(exchanged ? ChitgramWrappedData.exchangedBottom : ChitgramWrappedData.wroteBottom), x: cx, baseline: 990.0, size: 62.0, color: ChitgramWrappedPainter.lime, maxWidth: 900.0, face: .medium)
        // The honest part: only the most active chats were counted.
        self.paragraph(ChitgramStrings.get(ChitgramWrappedData.footnote), cx: cx, top: 1130.0, width: 760.0, size: 36.0, color: ChitgramWrappedPainter.dim)
    }

    private func friends(_ context: CGContext, scene: ChitgramWrappedScene, stats: ChitgramWrappedStats) {
        self.double(ChitgramStrings.get(ChitgramWrappedData.friendsTitle), cx: ChitgramWrappedPainter.cx, baseline: 380.0, size: 80.0, maxWidth: 900.0)
        let shown = min(stats.friends.count, ChitgramWrappedData.topFriends)
        let rowHeight: CGFloat = 330.0
        let top = 470.0 + CGFloat(ChitgramWrappedData.topFriends - shown) * rowHeight / 2.0
        for i in 0 ..< shown {
            let friend = stats.friends[i]
            let cy = top + CGFloat(i) * rowHeight + rowHeight / 2.0
            self.double("\(i + 1)", cx: 140.0, baseline: cy + 46.0, size: 130.0, maxWidth: 150.0)
            self.avatar(context, image: scene.avatars[friend.id], name: friend.name, cx: 330.0, cy: cy, radius: 105.0, index: i)
            self.line(friend.name, x: 470.0, baseline: cy - 8.0, size: 66.0, color: .white, maxWidth: 530.0, face: .medium, align: .left)
            self.line(ChitgramWrappedData.count(friend.total), x: 470.0, baseline: cy + 58.0, size: 42.0, color: ChitgramWrappedPainter.lime, maxWidth: 530.0, face: .medium, align: .left)
        }
    }

    private func telegram(_ context: CGContext, stats: ChitgramWrappedStats) {
        let cx = ChitgramWrappedPainter.cx
        self.double(ChitgramStrings.get(ChitgramWrappedData.telegramTitle), cx: cx, baseline: 380.0, size: 88.0, maxWidth: 900.0)
        let values = [stats.channels, stats.groups, stats.people]
        let labels = [ChitgramWrappedData.channelsLabel, ChitgramWrappedData.groupsLabel, ChitgramWrappedData.peopleLabel]
        let group = stats.topGroup
        // With the group box under them the three numbers stand closer.
        let blockHeight: CGFloat = group != nil ? 250.0 : 320.0
        let top: CGFloat = group != nil ? 440.0 : 480.0
        let size: CGFloat = group != nil ? 130.0 : 150.0
        for i in 0 ..< values.count {
            let y = top + CGFloat(i) * blockHeight
            self.double(ChitgramWrappedData.number(values[i]), cx: cx, baseline: y + blockHeight * 0.56, size: size, maxWidth: 860.0)
            self.line(ChitgramStrings.get(labels[i]), x: cx, baseline: y + blockHeight * 0.82, size: group != nil ? 42.0 : 46.0, color: ChitgramWrappedPainter.dim, maxWidth: 860.0, face: .medium)
        }
        if let group {
            self.panel(context, CGRect(x: 110.0, y: 1220.0, width: 860.0, height: 260.0), color: ChitgramWrappedPainter.lime)
            self.line(ChitgramStrings.get(ChitgramWrappedData.topGroup), x: cx, baseline: 1292.0, size: 36.0, color: ChitgramWrappedPainter.dim, maxWidth: 780.0, face: .medium)
            self.line(group.name, x: cx, baseline: 1370.0, size: 54.0, color: .white, maxWidth: 780.0, face: .medium)
            self.line(ChitgramWrappedData.count(group.mine), x: cx, baseline: 1438.0, size: 40.0, color: ChitgramWrappedPainter.lime, maxWidth: 780.0, face: .medium)
        }
    }

    private func summary(_ context: CGContext, stats: ChitgramWrappedStats) {
        let cx = ChitgramWrappedPainter.cx
        self.line(ChitgramWrappedData.format(ChitgramWrappedData.summaryTitle, "\(stats.year)"), x: cx, baseline: 340.0, size: 50.0, color: ChitgramWrappedPainter.lime, maxWidth: 900.0, face: .medium)
        self.double(ChitgramStrings.get(stats.personaTitle), cx: cx, baseline: 520.0, size: 150.0, maxWidth: 900.0)

        self.panel(context, CGRect(x: 90.0, y: 620.0, width: 900.0, height: 570.0), color: ChitgramWrappedPainter.pink)
        let labels = [ChitgramWrappedData.messages, ChitgramWrappedData.people, ChitgramWrappedData.channels]
        let values = [stats.headline, stats.people, stats.channels]
        let rowHeight: CGFloat = 190.0
        for i in 0 ..< values.count {
            let y = 620.0 + CGFloat(i) * rowHeight
            if i > 0 {
                context.setFillColor(ChitgramWrappedPainter.faint.cgColor)
                context.fill(CGRect(x: 140.0, y: y - 1.5, width: 800.0, height: 3.0))
            }
            self.line(ChitgramWrappedData.number(values[i]), x: 940.0, baseline: y + 130.0, size: 100.0, color: i == 0 ? ChitgramWrappedPainter.lime : .white, maxWidth: 440.0, face: .heavy, align: .right)
            self.line(ChitgramStrings.get(labels[i]), x: 140.0, baseline: y + 116.0, size: 48.0, color: ChitgramWrappedPainter.dim, maxWidth: 340.0, face: .medium, align: .left)
        }

        // The brand, bigger than the footer of the other cards: this is the card people post.
        self.logo(context, cx: cx, cy: 1340.0, size: 190.0)
        self.line(ChitgramWrappedPainter.brand, x: cx, baseline: 1540.0, size: 76.0, color: .white, maxWidth: 900.0, face: .heavy)
        self.line(ChitgramWrappedPainter.store, x: cx, baseline: 1606.0, size: 42.0, color: ChitgramWrappedPainter.lime, maxWidth: 900.0, face: .medium)
    }

    private func loading(_ context: CGContext, scene: ChitgramWrappedScene) {
        let cx = ChitgramWrappedPainter.cx
        self.logo(context, cx: cx, cy: 600.0, size: 360.0)
        self.line(ChitgramStrings.get(ChitgramWrappedData.loadingTitle), x: cx, baseline: 920.0, size: 56.0, color: .white, maxWidth: 900.0, face: .medium)
        let total = scene.total
        let done = min(scene.done, total)
        if total > 0 {
            self.double("\(done) / \(total)", cx: cx, baseline: 1090.0, size: 110.0, maxWidth: 800.0)
            context.setFillColor(ChitgramWrappedPainter.faint.cgColor)
            context.addPath(UIBezierPath(roundedRect: CGRect(x: 240.0, y: 1150.0, width: 600.0, height: 16.0), cornerRadius: 8.0).cgPath)
            context.fillPath()
            if done > 0 {
                context.setFillColor(ChitgramWrappedPainter.lime.cgColor)
                context.addPath(UIBezierPath(roundedRect: CGRect(x: 240.0, y: 1150.0, width: 600.0 * CGFloat(done) / CGFloat(total), height: 16.0), cornerRadius: 8.0).cgPath)
                context.fillPath()
            }
        }
        self.paragraph(ChitgramStrings.get(ChitgramWrappedData.loadingText), cx: cx, top: 1220.0, width: 780.0, size: 38.0, color: ChitgramWrappedPainter.dim)
    }

    /// A card that only says something: too little to show, or the count failed.
    private func message(_ context: CGContext, titleId: Int, textId: Int) {
        let cx = ChitgramWrappedPainter.cx
        self.logo(context, cx: cx, cy: 580.0, size: 340.0)
        self.double(ChitgramStrings.get(titleId), cx: cx, baseline: 900.0, size: 92.0, maxWidth: 900.0)
        self.paragraph(ChitgramStrings.get(textId), cx: cx, top: 970.0, width: 820.0, size: 48.0, color: ChitgramWrappedPainter.dim)
    }

    /// The brand at the bottom of every card: the logo, the name, and where to get it.
    private func footer(_ context: CGContext) {
        let icon: CGFloat = 96.0
        let gap: CGFloat = 24.0
        let nameWidth = self.measure(ChitgramWrappedPainter.brand, font: Face.heavy.font(50.0))
        let storeWidth = self.measure(ChitgramWrappedPainter.store, font: Face.medium.font(36.0))
        let left = (ChitgramWrappedPainter.width - (icon + gap + max(nameWidth, storeWidth))) / 2.0
        self.logo(context, cx: left + icon / 2.0, cy: 1596.0, size: icon)
        self.line(ChitgramWrappedPainter.brand, x: left + icon + gap, baseline: 1592.0, size: 50.0, color: .white, maxWidth: 600.0, face: .heavy, align: .left)
        self.line(ChitgramWrappedPainter.store, x: left + icon + gap, baseline: 1638.0, size: 36.0, color: ChitgramWrappedPainter.lime, maxWidth: 600.0, face: .medium, align: .left)
    }

    // MARK: Pieces

    private func background(_ context: CGContext, width: CGFloat, height: CGFloat, card: ChitgramWrappedCard) {
        context.setFillColor(ChitgramWrappedPainter.background.cgColor)
        context.fill(CGRect(x: 0.0, y: 0.0, width: width, height: height))
        // Two soft glows in opposite corners and two thin rings (the logo's "C"); they swap sides from card to card.
        let flip = card.rawValue % 2 == 1
        let reach = max(width, height) * 0.62
        self.glow(context, cx: flip ? width : 0.0, cy: 0.0, radius: reach, color: ChitgramWrappedPainter.lime)
        self.glow(context, cx: flip ? 0.0 : width, cy: height, radius: reach, color: ChitgramWrappedPainter.pink)
        let unit = min(width, height)
        context.setLineWidth(max(unit * 0.006, 1.0))
        var r = unit * 0.30
        var x = flip ? width * 0.04 : width * 0.96
        var y = height * 0.13
        context.setStrokeColor(ChitgramWrappedPainter.lime.withAlphaComponent(0.22).cgColor)
        context.strokeEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2.0, height: r * 2.0))
        r = unit * 0.38
        x = flip ? width * 0.96 : width * 0.04
        y = height * 0.88
        context.setStrokeColor(ChitgramWrappedPainter.pink.withAlphaComponent(0.22).cgColor)
        context.strokeEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2.0, height: r * 2.0))
    }

    private func glow(_ context: CGContext, cx: CGFloat, cy: CGFloat, radius: CGFloat, color: UIColor) {
        if radius <= 0.0 {
            return
        }
        guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [color.withAlphaComponent(0.20).cgColor, color.withAlphaComponent(0.0).cgColor] as CFArray, locations: [0.0, 1.0]) else {
            return
        }
        context.drawRadialGradient(gradient, startCenter: CGPoint(x: cx, y: cy), startRadius: 0.0, endCenter: CGPoint(x: cx, y: cy), endRadius: radius, options: [])
    }

    /// A rounded box: barely lighter than the background, with a neon outline.
    private func panel(_ context: CGContext, _ rect: CGRect, color: UIColor) {
        let path = UIBezierPath(roundedRect: rect, cornerRadius: 44.0).cgPath
        context.setFillColor(ChitgramWrappedPainter.panelFill.cgColor)
        context.addPath(path)
        context.fillPath()
        context.setLineWidth(4.0)
        context.setStrokeColor(color.withAlphaComponent(0.55).cgColor)
        context.addPath(path)
        context.strokePath()
    }

    /// The logo's "double": the text three times, lime up-left, pink down-right, white on top. Shrinks to fit.
    private func double(_ value: String, cx: CGFloat, baseline: CGFloat, size: CGFloat, maxWidth: CGFloat) {
        var font = Face.heavy.font(size)
        let measured = self.measure(value, font: font)
        if measured > maxWidth && measured > 0.0 {
            font = Face.heavy.font(size * maxWidth / measured)
        }
        let shift = font.pointSize * 0.045
        self.text(value, font: font, color: ChitgramWrappedPainter.lime, x: cx - shift, baseline: baseline - shift, align: .center)
        self.text(value, font: font, color: ChitgramWrappedPainter.pink, x: cx + shift, baseline: baseline + shift, align: .center)
        self.text(value, font: font, color: .white, x: cx, baseline: baseline, align: .center)
    }

    /// One line. Too long: it shrinks down to 70 %, and past that it ends in "…".
    private func line(_ value: String, x: CGFloat, baseline: CGFloat, size: CGFloat, color: UIColor, maxWidth: CGFloat, face: Face, align: Align = .center) {
        var font = face.font(size)
        var shown = value
        let measured = self.measure(value, font: font)
        if measured > maxWidth && measured > 0.0 {
            let fit = maxWidth / measured
            if fit >= 0.7 {
                font = face.font(size * fit)
            } else {
                font = face.font(size * 0.7)
                var characters = Array(value)
                while !characters.isEmpty && self.measure(String(characters) + "…", font: font) > maxWidth {
                    characters.removeLast()
                }
                shown = String(characters) + "…"
            }
        }
        self.text(shown, font: font, color: color, x: x, baseline: baseline, align: align)
    }

    /// Centred text that may wrap, at most four lines.
    private func paragraph(_ value: String, cx: CGFloat, top: CGFloat, width: CGFloat, size: CGFloat, color: UIColor) {
        if value.isEmpty {
            return
        }
        let font = UIFont.systemFont(ofSize: size)
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineHeightMultiple = 1.2
        style.lineBreakMode = .byWordWrapping
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: style]
        let height = ceil(font.lineHeight * 1.2 * 4.0)
        (value as NSString).draw(with: CGRect(x: cx - width / 2.0, y: top, width: width, height: height), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes, context: nil)
    }

    /// The app logo as an icon tile with a hairline around it (its own background is the cards' colour).
    private func logo(_ context: CGContext, cx: CGFloat, cy: CGFloat, size: CGFloat) {
        guard let logo = ChitgramWrappedPainter.logo else {
            return
        }
        let rect = CGRect(x: cx - size / 2.0, y: cy - size / 2.0, width: size, height: size)
        logo.draw(in: rect)
        context.setLineWidth(max(size * 0.008, 1.5))
        context.setStrokeColor(ChitgramWrappedPainter.faint.cgColor)
        context.addPath(UIBezierPath(roundedRect: rect, cornerRadius: size * 0.225).cgPath)
        context.strokePath()
    }

    /// A friend's picture in a neon ring; without a picture, a neon circle with the first letter of the name.
    private func avatar(_ context: CGContext, image: UIImage?, name: String, cx: CGFloat, cy: CGFloat, radius: CGFloat, index: Int) {
        let neon = index % 2 == 0 ? ChitgramWrappedPainter.lime : ChitgramWrappedPainter.pink
        let circle = CGRect(x: cx - radius, y: cy - radius, width: radius * 2.0, height: radius * 2.0)
        if let image, image.size.width > 0.0, image.size.height > 0.0 {
            context.saveGState()
            context.addEllipse(in: circle)
            context.clip()
            let fit = max(2.0 * radius / image.size.width, 2.0 * radius / image.size.height)
            let drawSize = CGSize(width: image.size.width * fit, height: image.size.height * fit)
            image.draw(in: CGRect(x: cx - drawSize.width / 2.0, y: cy - drawSize.height / 2.0, width: drawSize.width, height: drawSize.height))
            context.restoreGState()
        } else {
            context.setFillColor(neon.cgColor)
            context.fillEllipse(in: circle)
            let font = Face.heavy.font(radius * 1.05)
            self.text(ChitgramWrappedPainter.initial(name), font: font, color: ChitgramWrappedPainter.background, x: cx, baseline: cy + (font.ascender + font.descender) / 2.0, align: .center)
        }
        context.setLineWidth(6.0)
        context.setStrokeColor(neon.cgColor)
        context.strokeEllipse(in: circle.insetBy(dx: -12.0, dy: -12.0))
    }

    private static func initial(_ name: String) -> String {
        guard let first = name.trimmingCharacters(in: .whitespacesAndNewlines).first else {
            return "?"
        }
        return String(first).uppercased()
    }

    private func measure(_ value: String, font: UIFont) -> CGFloat {
        return (value as NSString).size(withAttributes: [.font: font]).width
    }

    /// Draws one line with its baseline at `baseline`, aligned to `x`.
    private func text(_ value: String, font: UIFont, color: UIColor, x: CGFloat, baseline: CGFloat, align: Align) {
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let width = (value as NSString).size(withAttributes: attributes).width
        let left: CGFloat
        switch align {
        case .left:
            left = x
        case .center:
            left = x - width / 2.0
        case .right:
            left = x - width
        }
        (value as NSString).draw(at: CGPoint(x: left, y: baseline - font.ascender), withAttributes: attributes)
    }
}
