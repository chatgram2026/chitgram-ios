import Foundation
import UIKit
import Display
import TelegramCore
import TelegramPresentationData
import TelegramUIPreferences
import AccountContext
import SettingsUI
import ChitgramSettings

// Chitgram: the Neon theme (ChitgramSettings `ChitgramNeonTheme`) opens in Telegram's own theme preview, which
// lives in SettingsUI, out of ChitgramSettings' reach. The theme goes in as a local theme file, the way a theme file
// opened from a chat does, so the preview's "Apply" adds it to the person's themes and switches to it.
func chitgramRegisterNeonThemePreview() {
    ChitgramNeonTheme.makePreview = { context, theme in
        guard let text = encodePresentationTheme(theme), let data = text.data(using: .utf8) else {
            return nil
        }
        let resource = LocalFileMediaResource(fileId: Int64.random(in: Int64.min ... Int64.max))
        context.engine.resources.storeResourceData(id: EngineMediaResource.Id(resource.id), data: data)
        context.sharedContext.accountManager.resources.storeResourceData(id: EngineMediaResource.Id(resource.id), data: data)
        let reference = PresentationThemeReference.local(PresentationLocalTheme(title: theme.name.string, resource: resource, resolvedWallpaper: nil))
        return ThemePreviewController(context: context, previewTheme: theme, source: .settings(reference, nil, false))
    }
}
