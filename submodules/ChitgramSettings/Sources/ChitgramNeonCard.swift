import Foundation
import UIKit
import CoreImage
import Display
import ChitgramCore

/// The neon card (Android 1.0.18 `org.fenixuz.card.NeonCard`): the person's photo, name, @username and a QR code to
/// their Telegram, in the colours of the app icon, story-sized (9:16), to post on Instagram or TikTok.
///
/// The card moves: neon arcs run round two rings in the corners, the lime and pink "doubles" of the photo and of the
/// name go round once, sparks twinkle. One loop is `loop` seconds; `ChitgramNeonCardPainter` paints the card at any
/// place of the loop, so the same code draws the screen, the still picture (place 0) and the frames of the video.
enum ChitgramNeonCard {
    static let width: CGFloat = 1080.0
    static let height: CGFloat = 1920.0

    /// One loop of the animation; everything in it comes back to where it started.
    static let loop: Double = 6.0

    static let captionId = 934        // "Message me on Telegram"

    static let ink = UIColor(rgb: 0x0B0B0F)
    static let lime = UIColor(rgb: 0xC6FF3D)
    static let pink = UIColor(rgb: 0xFF3D9A)
    static let grey = UIColor(rgb: 0x8A8F98)

    /// What the card shows.
    final class Data {
        let name: String
        let username: String?
        /// The QR code's modules, row by row (true: dark), nil without a username.
        let qr: [[Bool]]?
        let caption: String
        /// The profile photo, or Telegram's circle with the initials, once it has loaded.
        var avatar: UIImage?

        init(name: String, username: String?, qr: [[Bool]]?, caption: String, avatar: UIImage?) {
            self.name = name
            self.username = username
            self.qr = qr
            self.caption = caption
            self.avatar = avatar
        }

        func copy() -> Data {
            return Data(name: self.name, username: self.username, qr: self.qr, caption: self.caption, avatar: self.avatar)
        }
    }

    static func data(name: String, username: String?, avatar: UIImage?) -> Data {
        var qr: [[Bool]]?
        if let username, !username.isEmpty {
            qr = qrModules("https://t.me/\(username)")
        }
        return Data(name: name, username: username, qr: qr, caption: ChitgramStrings.get(captionId), avatar: avatar)
    }

    /// The still picture (the start of the loop).
    static func render(_ data: Data) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let size = CGSize(width: width, height: height)
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            ChitgramNeonCardPainter().draw(context.cgContext, size: size, data: data, place: 0.0)
        }
    }

    /// The modules of a QR code at error correction H (Android: ZXing's `Encoder.encode(…, H)`), without the quiet
    /// zone.
    static func qrModules(_ text: String) -> [[Bool]]? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else {
            return nil
        }
        filter.setValue(text.data(using: .utf8), forKey: "inputMessage")
        filter.setValue("H", forKey: "inputCorrectionLevel")
        guard let image = filter.outputImage, let cgImage = CIContext(options: nil).createCGImage(image, from: image.extent) else {
            return nil
        }
        let w = cgImage.width
        let h = cgImage.height
        if w <= 0 || h <= 0 {
            return nil
        }
        var pixels = [UInt8](repeating: 255, count: w * h)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
                return false
            }
            context.interpolationQuality = .none
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        if !drawn {
            return nil
        }
        // The generator adds a light border; the code itself is the box of its dark modules (the three finder
        // squares sit in its corners).
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0 ..< h {
            for x in 0 ..< w where pixels[y * w + x] < 128 {
                minX = min(minX, x)
                maxX = max(maxX, x)
                minY = min(minY, y)
                maxY = max(maxY, y)
            }
        }
        if maxX < minX || maxY < minY {
            return nil
        }
        var rows: [[Bool]] = []
        for y in minY ... maxY {
            var row: [Bool] = []
            for x in minX ... maxX {
                row.append(pixels[y * w + x] < 128)
            }
            rows.append(row)
        }
        return rows
    }
}

/// Paints the card. One painter is for one thread (the screen and a video being made each have their own).
final class ChitgramNeonCardPainter {
    private struct Spark {
        let x: CGFloat
        let y: CGFloat
        let size: CGFloat
        let color: UIColor
        let times: CGFloat
        let phase: CGFloat
    }

    /// x, y, size (design units of a 1080 x 1920 card), colour, twinkles in a loop, where in the loop it starts.
    private static let sparks: [Spark] = [
        Spark(x: 150, y: 430, size: 15, color: ChitgramNeonCard.lime, times: 2, phase: 0.00), Spark(x: 930, y: 660, size: 13, color: ChitgramNeonCard.pink, times: 1, phase: 0.35),
        Spark(x: 118, y: 905, size: 11, color: ChitgramNeonCard.pink, times: 2, phase: 0.60), Spark(x: 965, y: 985, size: 15, color: ChitgramNeonCard.lime, times: 1, phase: 0.10),
        Spark(x: 905, y: 1560, size: 13, color: ChitgramNeonCard.pink, times: 2, phase: 0.80), Spark(x: 175, y: 1215, size: 11, color: ChitgramNeonCard.lime, times: 1, phase: 0.55),
        Spark(x: 880, y: 1760, size: 11, color: ChitgramNeonCard.lime, times: 2, phase: 0.25), Spark(x: 655, y: 262, size: 9, color: ChitgramNeonCard.pink, times: 1, phase: 0.75)
    ]

    private static let logo: UIImage? = UIImage(named: "novagram_logo")

    private var glowSize: CGSize = .zero
    private var limeGlow: CGGradient?
    private var pinkGlow: CGGradient?

    init() {
    }

    /// Paints into `size` (meant to be 9:16) with the origin at the top left.
    ///
    /// - Parameter place: where in the loop, 0…1 (0 is the still picture)
    func draw(_ context: CGContext, size: CGSize, data: ChitgramNeonCard.Data, place: CGFloat) {
        let w = size.width
        let h = size.height
        let u = w / 1080.0
        let cx = w / 2.0
        let t = place - floor(place)

        UIGraphicsPushContext(context)
        defer {
            UIGraphicsPopContext()
        }

        self.background(context, w: w, h: h)
        self.orbit(context, cx: w * 0.985, cy: h * 0.055, r: 290.0 * u, u: u, main: ChitgramNeonCard.lime, other: ChitgramNeonCard.pink, t: t)
        self.orbit(context, cx: 20.0 * u, cy: h * 0.8958, r: 270.0 * u, u: u, main: ChitgramNeonCard.pink, other: ChitgramNeonCard.lime, t: t)
        for s in ChitgramNeonCardPainter.sparks {
            let wave = 0.5 - 0.5 * cos(2.0 * CGFloat.pi * (s.times * t + s.phase))
            self.spark(context, x: s.x * u, y: s.y * u, size: s.size * u, color: s.color, shine: wave * wave)
        }

        // the app's logo and name on top
        let brandFont = UIFont.systemFont(ofSize: 54.0 * u, weight: .bold)
        let brand = "Chitgram"
        let logoSide = 84.0 * u
        let brandWidth = logoSide + 22.0 * u + self.width(brand, font: brandFont)
        let brandLeft = cx - brandWidth / 2.0
        let brandY = h * 0.075
        if let logo = ChitgramNeonCardPainter.logo {
            logo.draw(in: CGRect(x: brandLeft, y: brandY - logoSide / 2.0, width: logoSide, height: logoSide))
        }
        self.text(brand, font: brandFont, color: .white, x: brandLeft + logoSide + 22.0 * u, baseline: brandY + (brandFont.ascender + brandFont.descender) / 2.0, centered: false)

        // The logo's two doubles go round once in a loop; at the start lime is up-left, as in the logo.
        let angle = atan2(CGFloat(-12.0), CGFloat(-16.0)) + 2.0 * CGFloat.pi * t
        let ox = cos(angle)
        let oy = sin(angle)

        // the photo, with the doubles behind it
        let ay = h * 0.275
        let ar = 190.0 * u
        context.setFillColor(ChitgramNeonCard.lime.cgColor)
        context.fillEllipse(in: CGRect(x: cx + 20.0 * u * ox - ar, y: ay + 20.0 * u * oy - ar, width: ar * 2.0, height: ar * 2.0))
        context.setFillColor(ChitgramNeonCard.pink.cgColor)
        context.fillEllipse(in: CGRect(x: cx - 20.0 * u * ox - ar, y: ay - 20.0 * u * oy - ar, width: ar * 2.0, height: ar * 2.0))
        let photoRect = CGRect(x: cx - ar, y: ay - ar, width: ar * 2.0, height: ar * 2.0)
        if let photo = data.avatar, photo.size.width > 0.0, photo.size.height > 0.0 {
            context.saveGState()
            context.addEllipse(in: photoRect)
            context.clip()
            let scale = 2.0 * ar / min(photo.size.width, photo.size.height)
            let drawSize = CGSize(width: photo.size.width * scale, height: photo.size.height * scale)
            photo.draw(in: CGRect(x: cx - drawSize.width / 2.0, y: ay - drawSize.height / 2.0, width: drawSize.width, height: drawSize.height))
            context.restoreGState()
        } else {
            context.setFillColor(ChitgramNeonCard.grey.cgColor)
            context.fillEllipse(in: photoRect)
        }

        // the name, tripled like the logo
        let nameY = h * 0.452
        let (name, nameFont) = self.fit(data.name, size: 92.0 * u, maxWidth: w - 120.0 * u)
        let shift = 7.0 * u
        self.text(name, font: nameFont, color: ChitgramNeonCard.lime, x: cx + shift * ox, baseline: nameY + shift * oy, centered: true)
        self.text(name, font: nameFont, color: ChitgramNeonCard.pink, x: cx - shift * ox, baseline: nameY - shift * oy, centered: true)
        self.text(name, font: nameFont, color: .white, x: cx, baseline: nameY, centered: true)

        let hasUsername = !(data.username ?? "").isEmpty
        if let username = data.username, hasUsername {
            let (value, font) = self.fit("@" + username, size: 50.0 * u, maxWidth: w - 160.0 * u)
            self.text(value, font: font, color: ChitgramNeonCard.lime, x: cx, baseline: h * 0.502, centered: true)
        }

        // The QR code on a white tile (dark on light and never moving, so that every scanner reads it).
        let side = 440.0 * u
        let top = h * 0.555
        if let qr = data.qr, let firstRow = qr.first, !firstRow.isEmpty {
            context.setFillColor(UIColor.white.cgColor)
            context.addPath(UIBezierPath(roundedRect: CGRect(x: cx - side / 2.0, y: top, width: side, height: side), cornerRadius: 48.0 * u).cgPath)
            context.fillPath()
            let n = firstRow.count
            let pad = 38.0 * u
            let cell = (side - pad * 2.0) / CGFloat(n)
            // The clearing for the logo must be odd like the code itself (a QR code is 21, 25, 29… cells wide): an
            // even clearing in an odd code sits half a cell off the middle, and the logo, drawn in the true middle,
            // then stands askew in it.
            var hole = Int(CGFloat(n) * 0.24)
            if hole % 2 != n % 2 {
                hole += 1
            }
            let holeFrom = (n - hole) / 2
            let holeTo = holeFrom + hole
            let left = cx - side / 2.0 + pad
            let r = cell * 0.28
            context.setFillColor(ChitgramNeonCard.ink.cgColor)
            for (y, row) in qr.enumerated() {
                for (x, dark) in row.enumerated() where dark {
                    if x >= holeFrom && x < holeTo && y >= holeFrom && y < holeTo {
                        continue
                    }
                    let rect = CGRect(x: left + CGFloat(x) * cell, y: top + pad + CGFloat(y) * cell, width: cell, height: cell)
                    context.addPath(UIBezierPath(roundedRect: rect, cornerRadius: r).cgPath)
                }
            }
            context.fillPath()
            if let logo = ChitgramNeonCardPainter.logo {
                let s = CGFloat(hole) * cell * 0.86
                let my = top + side / 2.0
                logo.draw(in: CGRect(x: cx - s / 2.0, y: my - s / 2.0, width: s, height: s))
            }
        } else if let logo = ChitgramNeonCardPainter.logo {
            let s = 330.0 * u
            logo.draw(in: CGRect(x: cx - s / 2.0, y: top + (side - s) / 2.0, width: s, height: s))
        }

        if hasUsername {
            let (caption, font) = self.fit(data.caption, size: 40.0 * u, maxWidth: w - 160.0 * u)
            self.text(caption, font: font, color: UIColor(white: 1.0, alpha: 200.0 / 255.0), x: cx, baseline: top + side + 86.0 * u, centered: true)
        }

        let (footer, footerFont) = self.fit("Chitgram  ·  App Store  ·  Google Play", size: 34.0 * u, maxWidth: w - 160.0 * u)
        self.text(footer, font: footerFont, color: ChitgramNeonCard.grey, x: cx, baseline: h * 0.958, centered: true)
    }

    /// Near-black, with a little of the two colours coming out of opposite corners.
    private func background(_ context: CGContext, w: CGFloat, h: CGFloat) {
        context.setFillColor(ChitgramNeonCard.ink.cgColor)
        context.fill(CGRect(x: 0.0, y: 0.0, width: w, height: h))
        if self.limeGlow == nil || self.glowSize != CGSize(width: w, height: h) {
            let space = CGColorSpaceCreateDeviceRGB()
            let lime = ChitgramNeonCard.lime
            let pink = ChitgramNeonCard.pink
            self.limeGlow = CGGradient(colorsSpace: space, colors: [lime.withAlphaComponent(0x29 / 255.0).cgColor, lime.withAlphaComponent(0.0).cgColor] as CFArray, locations: [0.0, 1.0])
            self.pinkGlow = CGGradient(colorsSpace: space, colors: [pink.withAlphaComponent(0x29 / 255.0).cgColor, pink.withAlphaComponent(0.0).cgColor] as CFArray, locations: [0.0, 1.0])
            self.glowSize = CGSize(width: w, height: h)
        }
        let reach = h * 0.55
        if let limeGlow = self.limeGlow {
            context.drawRadialGradient(limeGlow, startCenter: CGPoint(x: w, y: 0.0), startRadius: 0.0, endCenter: CGPoint(x: w, y: 0.0), endRadius: reach, options: [])
        }
        if let pinkGlow = self.pinkGlow {
            context.drawRadialGradient(pinkGlow, startCenter: CGPoint(x: 0.0, y: h), startRadius: 0.0, endCenter: CGPoint(x: 0.0, y: h), endRadius: reach, options: [])
        }
    }

    /// A neon ring: three arcs of `main` with a glow and a bright head, moving one place on in a loop (so the loop
    /// closes), and three shorter arcs of `other` inside, going the other way twice as fast.
    private func orbit(_ context: CGContext, cx: CGFloat, cy: CGFloat, r: CGFloat, u: CGFloat, main: UIColor, other: UIColor, t: CGFloat) {
        context.setStrokeColor(main.withAlphaComponent(46.0 / 255.0).cgColor)
        context.setLineWidth(3.0 * u)
        context.strokeEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2.0, height: r * 2.0))

        let base = t * 120.0
        self.arcs(context, cx: cx, cy: cy, r: r, start: base, sweep: 64.0, width: 46.0 * u, color: main, alpha: 26)
        self.arcs(context, cx: cx, cy: cy, r: r, start: base, sweep: 64.0, width: 26.0 * u, color: main, alpha: 56)
        self.arcs(context, cx: cx, cy: cy, r: r, start: base, sweep: 64.0, width: 12.0 * u, color: main, alpha: 255)

        let inner = r - 58.0 * u
        let base2 = -t * 240.0 + 60.0
        self.arcs(context, cx: cx, cy: cy, r: inner, start: base2, sweep: 34.0, width: 22.0 * u, color: other, alpha: 46)
        self.arcs(context, cx: cx, cy: cy, r: inner, start: base2, sweep: 34.0, width: 7.0 * u, color: other, alpha: 255)

        for k in 0 ..< 3 {
            let a = (base + CGFloat(k) * 120.0 + 64.0) * CGFloat.pi / 180.0
            let px = cx + r * cos(a)
            let py = cy + r * sin(a)
            context.setFillColor(main.withAlphaComponent(90.0 / 255.0).cgColor)
            context.fillEllipse(in: CGRect(x: px - 22.0 * u, y: py - 22.0 * u, width: 44.0 * u, height: 44.0 * u))
            context.setFillColor(UIColor.white.cgColor)
            context.fillEllipse(in: CGRect(x: px - 9.0 * u, y: py - 9.0 * u, width: 18.0 * u, height: 18.0 * u))
        }
    }

    /// Three arcs a third of a turn apart; angles in degrees, clockwise from three o'clock as on Android.
    private func arcs(_ context: CGContext, cx: CGFloat, cy: CGFloat, r: CGFloat, start: CGFloat, sweep: CGFloat, width: CGFloat, color: UIColor, alpha: Int) {
        context.setStrokeColor(color.withAlphaComponent(CGFloat(alpha) / 255.0).cgColor)
        context.setLineWidth(width)
        context.setLineCap(.round)
        for k in 0 ..< 3 {
            let from = (start + CGFloat(k) * 120.0) * CGFloat.pi / 180.0
            let to = from + sweep * CGFloat.pi / 180.0
            let path = UIBezierPath(arcCenter: CGPoint(x: cx, y: cy), radius: r, startAngle: from, endAngle: to, clockwise: true)
            context.addPath(path.cgPath)
            context.strokePath()
        }
    }

    /// A four-pointed spark with a faint halo; `shine` 0…1.
    private func spark(_ context: CGContext, x: CGFloat, y: CGFloat, size: CGFloat, color: UIColor, shine: CGFloat) {
        if shine <= 0.02 {
            return
        }
        let s = size * (0.6 + 0.4 * shine)
        context.setFillColor(color.withAlphaComponent(40.0 * shine / 255.0).cgColor)
        context.fillEllipse(in: CGRect(x: x - s * 1.6, y: y - s * 1.6, width: s * 3.2, height: s * 3.2))
        let k = s * 0.26
        context.beginPath()
        context.move(to: CGPoint(x: x, y: y - s))
        context.addLine(to: CGPoint(x: x + k, y: y - k))
        context.addLine(to: CGPoint(x: x + s, y: y))
        context.addLine(to: CGPoint(x: x + k, y: y + k))
        context.addLine(to: CGPoint(x: x, y: y + s))
        context.addLine(to: CGPoint(x: x - k, y: y + k))
        context.addLine(to: CGPoint(x: x - s, y: y))
        context.addLine(to: CGPoint(x: x - k, y: y - k))
        context.closePath()
        context.setFillColor(color.withAlphaComponent(shine).cgColor)
        context.fillPath()
    }

    private func width(_ value: String, font: UIFont) -> CGFloat {
        return (value as NSString).size(withAttributes: [.font: font]).width
    }

    /// Draws one line with its baseline at `baseline`, starting at `x` or centred on it.
    private func text(_ value: String, font: UIFont, color: UIColor, x: CGFloat, baseline: CGFloat, centered: Bool) {
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let width = centered ? (value as NSString).size(withAttributes: attributes).width : 0.0
        (value as NSString).draw(at: CGPoint(x: x - width / 2.0, y: baseline - font.ascender), withAttributes: attributes)
    }

    /// The size at which `value` fits into `maxWidth` (down to 55 %), and the text cut with "…" if it must be.
    private func fit(_ value: String, size: CGFloat, maxWidth: CGFloat) -> (String, UIFont) {
        var font = UIFont.systemFont(ofSize: size, weight: .bold)
        let full = self.width(value, font: font)
        if full <= maxWidth {
            return (value, font)
        }
        font = UIFont.systemFont(ofSize: max(size * 0.55, size * maxWidth / full), weight: .bold)
        if self.width(value, font: font) <= maxWidth {
            return (value, font)
        }
        var characters = Array(value)
        while !characters.isEmpty && self.width(String(characters) + "…", font: font) > maxWidth {
            characters.removeLast()
        }
        return (String(characters) + "…", font)
    }
}
