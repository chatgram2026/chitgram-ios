import Foundation
import UIKit
import Display
import AppBundle
import TelegramPresentationData
import ChitgramCore

/// The rows of the "Chitgram" section in the Settings tab, in the order Android 1.0.18 shows them
/// (`SettingsActivity`, right under the accounts block), each with a line under its title. Android made the section
/// short on 2026-12-11: the two roulettes, App theme and App cache (doubles of Telegram's own rows) left it, and the
/// Neon card row came in.
public enum ChitgramSectionRow: Int, CaseIterable {
    /// The rows shown.
    public static var visibleRows: [ChitgramSectionRow] {
        return ChitgramSectionRow.allCases
    }

    case settings
    case premium
    case neonCard
    case about

    /// The Android string id of the row's title.
    public var titleId: Int {
        switch self {
        case .settings:
            return 877
        case .premium:
            return 427
        case .neonCard:
            return 935
        case .about:
            return 355
        }
    }

    public var title: String {
        return ChitgramStrings.get(self.titleId)
    }

    /// The line under the title: what is inside, or for About the app's name and version.
    public var subtitle: String {
        switch self {
        case .settings:
            return ChitgramStrings.get(952)
        case .premium:
            return ChitgramStrings.get(953)
        case .neonCard:
            return ChitgramStrings.get(949)
        case .about:
            let version = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? ""
            return version.isEmpty ? "Chitgram" : "Chitgram " + version
        }
    }

    /// The row's icon: the neon gear and star of Android 1.0.18 (drawn by its make_row_icons.py), a QR glyph on
    /// Android's pink for the Neon card and an info glyph on its teal for About.
    public var icon: UIImage? {
        return chitgramSectionIcons[self.rawValue]
    }
}

/// The header above the rows. Android writes it as a literal, not a translated string.
public let chitgramSectionTitle = "Chitgram"

/// A picture filling the whole icon tile (30 pt, Telegram's corner radius 8).
private func chitgramPictureIcon(_ name: String) -> UIImage? {
    guard let picture = UIImage(bundleImageName: name) else {
        return nil
    }
    return generateImage(CGSize(width: 30.0, height: 30.0), rotatedContext: { size, context in
        let bounds = CGRect(origin: CGPoint(), size: size)
        context.clear(bounds)
        UIGraphicsPushContext(context)
        UIBezierPath(roundedRect: bounds, cornerRadius: 8.0).addClip()
        picture.draw(in: bounds)
        UIGraphicsPopContext()
    })
}

private let chitgramSectionIcons: [UIImage?] = ChitgramSectionRow.allCases.map { row in
    switch row {
    case .settings:
        return chitgramPictureIcon("Chitgram/SettingsNeon") ?? chitgramSettingsIcon(systemName: "gearshape.fill", color: ChitgramIconColor.gray)
    case .premium:
        return chitgramPictureIcon("Chitgram/PremiumNeon") ?? chitgramSettingsIcon(systemName: "star.fill", color: ChitgramIconColor.blue)
    case .neonCard:
        return chitgramSettingsIcon(systemName: "qrcode", color: UIColor(rgb: 0xFF5FAE))
    case .about:
        return chitgramSettingsIcon(systemName: "info.circle", color: UIColor(rgb: 0x1FB0A5))
    }
}
