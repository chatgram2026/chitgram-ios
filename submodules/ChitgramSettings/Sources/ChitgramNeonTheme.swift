import Foundation
import UIKit
import Display
import TelegramCore
import TelegramPresentationData
import AccountContext
import UndoUI
import ChitgramCore

/// "Neon mavzu" (Android 1.0.18 `theme/NeonTheme.kt`): the whole app in the colours of the icon, near-black with the
/// person's own messages in lime and the accent in pink.
///
/// Android's theme is a file made from Telegram's Night theme by `D:/ChitgramBuild/tools/make_neon_theme.py`. Here the
/// same rules run over iOS's own Night theme in iOS's own theme format (the text `encodePresentationTheme` writes):
/// dark greys go a step darker and a touch blue, blue becomes pink, and what sits on one's own bubble goes dark. Then
/// Telegram's own accent colouring (the one behind "Accent colour" in Appearance) puts the pink accent and the lime
/// bubbles everywhere it knows of, and a last pass makes the checks, the online dot and the selected tab lime.
///
/// As on Android, the theme opens in Telegram's own theme preview, whose "Apply" adds it to the theme list in
/// Appearance (uploaded to the person's own Telegram themes, as when a theme file from a chat is applied), so going
/// back is the usual theme choice there. The preview is SettingsUI's, which this module cannot see: TelegramUI hands
/// it over at launch through `makePreview`.
public enum ChitgramNeonTheme {
    /// The theme's name; Android's is the same, and the check for "already on" reads it.
    public static let name = "Chitgram Neon"
    public static let titleId = 939              // "Neon theme"
    public static let subtitleId = 950           // "Black with lime and pink"
    private static let alreadyOnId = 937         // "The Neon theme is already on"
    private static let failedId = 938            // "Couldn't open the theme"

    // The icon's colours (make_neon_theme.py: K, LIME, PINK).
    private static let ink: UInt32 = 0x0B0B0F
    private static let lime: UInt32 = 0xC6FF3D
    private static let pink: UInt32 = 0xFF3D9A
    // A link on lime: dark magenta (make_neon_theme.py: chat_messageLinkOut).
    private static let linkOnLime: UInt32 = 0x960054

    /// Set by TelegramUI at launch: Telegram's theme preview for a theme, nil when it cannot be made.
    public static var makePreview: ((AccountContext, PresentationTheme) -> ViewController?)?

    /// True while the app is drawn with this theme.
    public static func isActive(_ theme: PresentationTheme) -> Bool {
        return theme.name.string.hasPrefix(ChitgramNeonTheme.name)
    }

    /// Opens Telegram's theme preview with the Neon theme; the person presses "Apply" there.
    public static func open(context: AccountContext, push: (ViewController) -> Void, present: (ViewController) -> Void) {
        let presentationData = context.sharedContext.currentPresentationData.with { $0 }
        ChitgramStrings.setLanguageCode(presentationData.strings.primaryComponent.languageCode)
        if ChitgramNeonTheme.isActive(presentationData.theme) {
            present(UndoOverlayController(presentationData: presentationData, content: .info(title: nil, text: ChitgramStrings.get(ChitgramNeonTheme.alreadyOnId), timeout: nil, customUndoText: nil), elevatedLayout: false, action: { _ in return false }))
            return
        }
        guard let theme = ChitgramNeonTheme.make(), let preview = ChitgramNeonTheme.makePreview?(context, theme) else {
            present(UndoOverlayController(presentationData: presentationData, content: .info(title: nil, text: ChitgramStrings.get(ChitgramNeonTheme.failedId), timeout: nil, customUndoText: nil), elevatedLayout: false, action: { _ in return false }))
            return
        }
        push(preview)
    }

    /// The theme, or nil when iOS's theme format would not take it back.
    public static func make() -> PresentationTheme? {
        let night = makeDefaultDarkPresentationTheme(preview: false)
        guard let recoloured = ChitgramNeonTheme.recolor(night, ChitgramNeonTheme.convert) else {
            return nil
        }
        let accented = customizeDefaultDarkPresentationTheme(theme: recoloured, editing: false, title: ChitgramNeonTheme.name, accentColor: UIColor(rgb: ChitgramNeonTheme.pink), backgroundColors: [ChitgramNeonTheme.ink], bubbleColors: [ChitgramNeonTheme.lime], animateBubbleColors: false)
        return ChitgramNeonTheme.recolor(accented, ChitgramNeonTheme.finish)
    }

    // MARK: The rules of make_neon_theme.py

    private struct Color {
        var a: Double
        var r: Double
        var g: Double
        var b: Double

        init(a: Double, r: Double, g: Double, b: Double) {
            self.a = a
            self.r = r
            self.g = g
            self.b = b
        }

        init(argb: UInt32) {
            self.a = Double((argb >> 24) & 0xFF)
            self.r = Double((argb >> 16) & 0xFF)
            self.g = Double((argb >> 8) & 0xFF)
            self.b = Double(argb & 0xFF)
        }

        init(alpha: Double, rgb: UInt32) {
            self.init(argb: rgb)
            self.a = alpha
        }

        var argb: UInt32 {
            func part(_ value: Double) -> UInt32 {
                return UInt32(max(0.0, min(255.0, value.rounded())))
            }
            return (part(self.a) << 24) | (part(self.r) << 16) | (part(self.g) << 8) | part(self.b)
        }

        /// Hue (0...1), saturation, value, as Python's colorsys.
        var hsv: (h: Double, s: Double, v: Double) {
            let r = self.r / 255.0
            let g = self.g / 255.0
            let b = self.b / 255.0
            let maxC = max(r, g, b)
            let minC = min(r, g, b)
            let v = maxC
            if minC == maxC {
                return (0.0, 0.0, v)
            }
            let s = (maxC - minC) / maxC
            let rc = (maxC - r) / (maxC - minC)
            let gc = (maxC - g) / (maxC - minC)
            let bc = (maxC - b) / (maxC - minC)
            var h: Double
            if r == maxC {
                h = bc - gc
            } else if g == maxC {
                h = 2.0 + rc - bc
            } else {
                h = 4.0 + gc - rc
            }
            h = (h / 6.0).truncatingRemainder(dividingBy: 1.0)
            if h < 0.0 {
                h += 1.0
            }
            return (h, s, v)
        }

        /// WCAG relative luminance.
        var luminance: Double {
            func lin(_ c: Double) -> Double {
                let c = c / 255.0
                return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * lin(self.r) + 0.7152 * lin(self.g) + 0.0722 * lin(self.b)
        }

        static func fromHSV(alpha: Double, h: Double, s: Double, v: Double) -> Color {
            let s = max(0.0, min(1.0, s))
            let v = max(0.0, min(1.0, v))
            if s == 0.0 {
                return Color(a: alpha, r: v * 255.0, g: v * 255.0, b: v * 255.0)
            }
            let i = Int(h * 6.0)
            let f = h * 6.0 - Double(i)
            let p = v * (1.0 - s)
            let q = v * (1.0 - s * f)
            let t = v * (1.0 - s * (1.0 - f))
            let rgb: (Double, Double, Double)
            switch i % 6 {
            case 0:
                rgb = (v, t, p)
            case 1:
                rgb = (q, v, p)
            case 2:
                rgb = (p, v, t)
            case 3:
                rgb = (p, q, v)
            case 4:
                rgb = (t, p, v)
            default:
                rgb = (v, p, q)
            }
            return Color(a: alpha, r: rgb.0 * 255.0, g: rgb.1 * 255.0, b: rgb.2 * 255.0)
        }
    }

    /// One's own bubble and what is drawn on it (Android: `chat_out…` and `…Out`).
    private static func isOut(_ path: [String]) -> Bool {
        guard path.count >= 3, path[0] == "chat", path[1] == "message" else {
            return false
        }
        return path[2] == "outgoing" || path[2] == "outgoingCheck"
    }

    /// The general rules (make_neon_theme.py `convert`).
    private static func convert(_ path: [String], _ argb: UInt32) -> UInt32 {
        let color = Color(argb: argb)
        let (hue, saturation, value) = color.hsv
        if ChitgramNeonTheme.isOut(path) {
            if color.luminance > 0.30 {
                // What was light on the blue bubble (text, ticks, icons) is dark on the lime one.
                return Color(alpha: color.a, rgb: ChitgramNeonTheme.ink).argb
            }
            if saturation >= 0.12 {
                // The bubble itself and things of its colour.
                let limeHSV = Color(argb: 0xFF000000 | ChitgramNeonTheme.lime).hsv
                return Color.fromHSV(alpha: color.a, h: limeHSV.h, s: limeHSV.s, v: value / 0.69).argb
            }
            return ChitgramNeonTheme.dark(color).argb
        }
        if saturation < 0.12 {
            return ChitgramNeonTheme.dark(color).argb
        }
        let degrees = hue * 360.0
        if degrees >= 165.0 && degrees <= 255.0 {
            let pinkHSV = Color(argb: 0xFF000000 | ChitgramNeonTheme.pink).hsv
            return Color.fromHSV(alpha: color.a, h: pinkHSV.h, s: saturation * 1.05, v: value).argb
        }
        return argb
    }

    /// Greys: the dark ones a step darker and a touch blue, like the icon's background; the rest as they are.
    private static func dark(_ color: Color) -> Color {
        let value = color.hsv.v
        if value < 0.30 {
            let base = (value * 255.0 * 0.72).rounded()
            return Color(a: color.a, r: base, g: base, b: min(255.0, (base * 1.3).rounded()))
        }
        return color
    }

    /// After Telegram's accent colouring, which makes these pink: lime as on Android (chats_sentCheck,
    /// chats_onlineCircle, actionBarTabActiveText), and links on one's own bubble dark magenta.
    private static func finish(_ path: [String], _ argb: UInt32) -> UInt32 {
        let alpha = Double((argb >> 24) & 0xFF)
        switch path {
        case ["chatList", "checkmark"], ["chatList", "onlineDot"], ["root", "tabBar", "selectedIcon"], ["root", "tabBar", "selectedText"]:
            return Color(alpha: alpha, rgb: ChitgramNeonTheme.lime).argb
        case ["chat", "message", "outgoing", "linkText"]:
            return Color(alpha: alpha, rgb: ChitgramNeonTheme.linkOnLime).argb
        default:
            return argb
        }
    }

    // MARK: iOS's theme format

    /// Runs `change` over every colour of the theme as its theme file has it (one `key: value` a line, two spaces of
    /// indent a level, a colour as 6 or 8 hex digits) and reads the file back.
    private static func recolor(_ theme: PresentationTheme, _ change: ([String], UInt32) -> UInt32) -> PresentationTheme? {
        guard let text = encodePresentationTheme(theme) else {
            return nil
        }
        var path: [String] = []
        var lines: [String] = []
        for line in text.components(separatedBy: "\n") {
            guard let colon = line.firstIndex(of: ":") else {
                lines.append(line)
                continue
            }
            let spaces = line.prefix(while: { $0 == " " }).count
            let depth = spaces / 2
            let key = String(line[line.index(line.startIndex, offsetBy: spaces) ..< colon])
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if path.count > depth {
                path.removeLast(path.count - depth)
            }
            if value.isEmpty {
                path.append(key)
                lines.append(line)
                continue
            }
            // The wallpaper is not a colour list (Telegram's accent colouring sets it anyway).
            if path.isEmpty || key == "defaultWallpaper" || path.contains("defaultWallpaper") {
                lines.append(line)
                continue
            }
            guard let argb = ChitgramNeonTheme.parse(value) else {
                lines.append(line)
                continue
            }
            let updated = change(path + [key], argb)
            if updated == argb {
                lines.append(line)
                continue
            }
            let hex: String
            if (updated >> 24) == 0xFF {
                hex = String(format: "%06x", updated & 0xFFFFFF)
            } else {
                hex = String(format: "%08x", updated)
            }
            lines.append(String(line[..<line.index(after: colon)]) + " " + hex)
        }
        guard let data = lines.joined(separator: "\n").data(using: .utf8) else {
            return nil
        }
        return makePresentationTheme(data: data)
    }

    /// A colour as the theme file writes it: RRGGBB, or AARRGGBB when not opaque.
    private static func parse(_ value: String) -> UInt32? {
        guard value.count == 6 || value.count == 8, value.allSatisfy({ $0.isHexDigit }), let number = UInt32(value, radix: 16) else {
            return nil
        }
        return value.count == 6 ? (0xFF000000 | number) : number
    }
}
