import Foundation
import UIKit
import Display
import ComponentFlow
import AccountContext
import TelegramCore
import ChitgramCore
import ChitgramEngine
import EmojiStatusComponent

/// The member's badge as others see it before their name (Android `BadgePreviewView`): the blue Chitgram mark, or the
/// emoji they chose to show in its place. Follows a new choice by itself.
final class ChitgramBadgePreviewView: UIView {
    private let context: AccountContext
    private let side: CGFloat
    private let themeColor: UIColor
    private let icon = ComponentView<Empty>()
    private var shownFileId: Int64?

    init(context: AccountContext, side: CGFloat, themeColor: UIColor) {
        self.context = context
        self.side = side
        self.themeColor = themeColor
        super.init(frame: CGRect(origin: CGPoint(), size: CGSize(width: side, height: side)))
        self.isUserInteractionEnabled = false
        NotificationCenter.default.addObserver(self, selector: #selector(self.badgesChanged), name: ChitgramBadges.didUpdateNotification, object: nil)
        self.update()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: CGSize {
        return CGSize(width: self.side, height: self.side)
    }

    @objc private func badgesChanged() {
        self.update()
    }

    /// Shows the badge saved now.
    func update() {
        let emoji = ChitgramBadgeService.myEmoji(context: self.context)
        let fileId = emoji > 0 ? emoji : ChitgramBadges.markFileId
        if self.shownFileId == fileId {
            return
        }
        self.shownFileId = fileId
        let size = CGSize(width: self.side, height: self.side)
        let iconSize = self.icon.update(
            transition: .immediate,
            component: AnyComponent(EmojiStatusComponent(
                context: self.context,
                animationCache: self.context.animationCache,
                animationRenderer: self.context.animationRenderer,
                content: .animation(content: .customEmoji(fileId: fileId), size: size, placeholderColor: self.themeColor.withAlphaComponent(0.2), themeColor: self.themeColor, loopMode: .forever),
                isVisibleForAnimations: true,
                action: nil
            )),
            environment: {},
            containerSize: size
        )
        if let view = self.icon.view {
            if view.superview == nil {
                self.addSubview(view)
            }
            view.frame = CGRect(origin: CGPoint(x: floor((size.width - iconSize.width) / 2.0), y: floor((size.height - iconSize.height) / 2.0)), size: iconSize)
        }
    }
}
