import Foundation
import UIKit
import Display
import SwiftSignalKit
import AccountContext
import TelegramCore
import ContextUI
import TelegramPresentationData
import UndoUI
import ChitgramCore
import ChitgramSettings
import ChitgramNewYear

/// The ⋯ button's menu points at the button itself.
private final class ChitgramMenuReferenceContentSource: ContextReferenceContentSource {
    private let controller: ViewController
    private let sourceView: UIView

    init(controller: ViewController, sourceView: UIView) {
        self.controller = controller
        self.sourceView = sourceView
    }

    func transitionInfo() -> ContextControllerReferenceViewInfo? {
        return ContextControllerReferenceViewInfo(referenceView: self.sourceView, contentAreaInScreenSpace: mainWindowScreenBounds)
    }
}

extension ChatListControllerImpl {
    /// New Year snow over the main chat list (Android's SnowView over the main screen, `ChitgramNewYear`): a view on
    /// top of the screen's own that takes no touches. It is made only in the season, and stops by itself when the
    /// switch goes off, in Low Power Mode or while the chat list is off screen.
    func chitgramUpdateSnow(layout: ContainerViewLayout) {
        guard case .chatList(.root) = self.location, self.isNodeLoaded else {
            return
        }
        let hostView = self.displayNode.view
        let snowView: ChitgramSnowView
        if let current = hostView.subviews.first(where: { $0 is ChitgramSnowView }) as? ChitgramSnowView {
            snowView = current
        } else if ChitgramNewYear.isSeason() {
            snowView = ChitgramSnowView()
            hostView.addSubview(snowView)
        } else {
            return
        }
        if hostView.subviews.last !== snowView {
            hostView.bringSubviewToFront(snowView)
        }
        snowView.frame = CGRect(origin: CGPoint(), size: layout.size)
        let theme = self.presentationData.theme
        snowView.color = ChitgramNewYear.snowColor(isDark: theme.overallDarkAppearance, lightColor: theme.rootController.navigationBar.accentTextColor)
        snowView.updateRunning()
    }

    /// Chitgram's chat list menu (Android: the header ⋮ menu, after Night mode): what people share first (the neon
    /// card, the year recap), then the auto messenger and the roulettes.
    func chitgramOpenMenu(sourceView: UIView) {
        let context = self.context
        let presentationData = context.sharedContext.currentPresentationData.with { $0 }
        ChitgramStrings.setLanguageCode(presentationData.strings.primaryComponent.languageCode)
        var items: [ContextMenuItem] = []
        items.append(.action(ContextMenuActionItem(text: ChitgramStrings.get(935), icon: { theme in
            return generateTintedImage(image: UIImage(systemName: "qrcode"), color: theme.contextMenu.primaryColor)
        }, action: { [weak self] _, f in
            f(.dismissWithoutContent)
            self?.push(chitgramNeonCardController(context: context))
        })))
        items.append(.action(ContextMenuActionItem(text: ChitgramStrings.get(896) + " \(chitgramWrappedYear())", icon: { theme in
            return generateTintedImage(image: UIImage(systemName: "chart.bar"), color: theme.contextMenu.primaryColor)
        }, action: { [weak self] _, f in
            f(.dismissWithoutContent)
            self?.push(chitgramWrappedController(context: context))
        })))
        items.append(.action(ContextMenuActionItem(text: ChitgramStrings.get(463), icon: { theme in
            return generateTintedImage(image: UIImage(systemName: "clock.arrow.circlepath"), color: theme.contextMenu.primaryColor)
        }, action: { [weak self] _, f in
            f(.dismissWithoutContent)
            self?.push(chitgramAutoPostController(context: context))
        })))
        // The roulettes, in Android's order; "Coming soon" until they are built.
        for (title, symbol) in [(ChitgramStrings.get(698), "waveform"), (ChitgramStrings.get(787), "video")] {
            items.append(.action(ContextMenuActionItem(text: title, icon: { theme in
                return generateTintedImage(image: UIImage(systemName: symbol), color: theme.contextMenu.primaryColor)
            }, action: { [weak self] _, f in
                f(.dismissWithoutContent)
                self?.present(UndoOverlayController(presentationData: presentationData, content: .info(title: nil, text: ChitgramStrings.get(447), timeout: nil, customUndoText: nil), elevatedLayout: false, action: { _ in return false }), in: .current)
            })))
        }
        let contextController = makeContextController(presentationData: presentationData, source: .reference(ChitgramMenuReferenceContentSource(controller: self, sourceView: sourceView)), items: .single(ContextController.Items(content: .list(items))), gesture: nil)
        self.presentInGlobalOverlay(contextController)
    }
}
