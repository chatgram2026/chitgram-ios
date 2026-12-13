import Foundation
import UIKit
import Photos
import Display
import AsyncDisplayKit
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import AccountContext
import PresentationDataUtils
import AvatarNode
import DeviceAccess
import OverlayStatusController
import UndoUI
import ChitgramCore

/// Keeps a display link from holding its view.
private final class ChitgramNeonCardTicker: NSObject {
    weak var view: UIView?

    init(view: UIView) {
        self.view = view
        super.init()
    }

    @objc func tick() {
        self.view?.setNeedsDisplay()
    }
}

/// The card on the screen: moving while it is on screen, painted by the same painter as the picture and the video.
private final class ChitgramNeonCardView: UIView {
    var data: ChitgramNeonCard.Data {
        didSet {
            self.setNeedsDisplay()
        }
    }
    private let painter = ChitgramNeonCardPainter()
    private var displayLink: CADisplayLink?

    init(data: ChitgramNeonCard.Data) {
        self.data = data
        super.init(frame: CGRect())
        self.isOpaque = true
        self.backgroundColor = ChitgramNeonCard.ink
        self.contentMode = .redraw
        self.layer.cornerRadius = 18.0
        self.clipsToBounds = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        self.displayLink?.invalidate()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        self.displayLink?.invalidate()
        self.displayLink = nil
        if self.window != nil && !UIAccessibility.isReduceMotionEnabled {
            let link = CADisplayLink(target: ChitgramNeonCardTicker(view: self), selector: #selector(ChitgramNeonCardTicker.tick))
            link.preferredFramesPerSecond = 30
            link.add(to: .main, forMode: .common)
            self.displayLink = link
        }
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext(), self.bounds.width > 0.0, self.bounds.height > 0.0 else {
            return
        }
        var place: CGFloat = 0.0
        if self.displayLink != nil {
            place = CGFloat(fmod(CACurrentMediaTime(), ChitgramNeonCard.loop) / ChitgramNeonCard.loop)
        }
        self.painter.draw(context, size: self.bounds.size, data: self.data, place: place)
    }
}

/// One place under the card: a round coloured button with its name under it.
private final class ChitgramNeonPlaceButton: UIControl {
    private let circle = UIView()
    private let icon = UIImageView()
    private let label = UILabel()
    private let color: UIColor
    private let pressedColor: UIColor
    private let action: () -> Void

    override var isHighlighted: Bool {
        didSet {
            self.circle.backgroundColor = self.isHighlighted ? self.pressedColor : self.color
        }
    }

    init(symbol: String, color: UIColor, pressedColor: UIColor, glyph: UIColor, title: String, textColor: UIColor, action: @escaping () -> Void) {
        self.color = color
        self.pressedColor = pressedColor
        self.action = action
        super.init(frame: CGRect())

        self.circle.backgroundColor = color
        self.circle.layer.cornerRadius = 26.0
        self.circle.isUserInteractionEnabled = false
        self.addSubview(self.circle)

        let configuration = UIImage.SymbolConfiguration(pointSize: 21.0, weight: .semibold)
        self.icon.image = UIImage(systemName: symbol, withConfiguration: configuration)?.withRenderingMode(.alwaysTemplate)
        self.icon.tintColor = glyph
        self.icon.contentMode = .center
        self.circle.addSubview(self.icon)

        self.label.text = title
        self.label.textColor = textColor
        self.label.font = UIFont.systemFont(ofSize: 12.0)
        self.label.textAlignment = .center
        self.label.numberOfLines = 1
        self.label.lineBreakMode = .byTruncatingTail
        self.label.isUserInteractionEnabled = false
        self.addSubview(self.label)

        self.isAccessibilityElement = true
        self.accessibilityLabel = title
        self.accessibilityTraits = .button
        self.addTarget(self, action: #selector(self.pressed), for: .touchUpInside)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func pressed() {
        self.action()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let side: CGFloat = 52.0
        self.circle.frame = CGRect(x: floor((self.bounds.width - side) / 2.0), y: 0.0, width: side, height: side)
        self.icon.frame = self.circle.bounds
        self.label.frame = CGRect(x: 2.0, y: side + 6.0, width: max(0.0, self.bounds.width - 4.0), height: 16.0)
    }
}

/// "Neon vizitka" (Android 1.0.18 `card/NeonCardScreen.kt`): the person's moving card and, under it, the five places
/// it can go to with one tap (Instagram, the person's own Telegram story, TikTok, Photos, any other app) as a short
/// video. The picture button in the title bar sends the still picture instead, asking where to first.
private final class ChitgramNeonCardScreen: ViewController {
    private enum Place {
        case instagram
        case telegram
        case tiktok
        case gallery
        case others
    }

    private static let titleId = 935          // "Neon card"
    private static let noUsernameId = 936     // "Set a username in Telegram and your card will get a QR code"
    private static let pictureId = 933        // "As a picture, without motion"
    private static let whereId = 930          // "Where shall we share it?"
    private static let otherAppsId = 931      // "Other apps"
    private static let moreId = 951           // "More"
    private static let telegramStoryId = 956  // "Telegram Stories"
    private static let noStoriesId = 957      // "Stories can't be posted from this account"
    private static let fileName = "chitgram_card"

    private let context: AccountContext
    private let presentationData: PresentationData
    private let peerDisposable = MetaDisposable()
    private let storyDisposable = MetaDisposable()

    private var data: ChitgramNeonCard.Data?
    private var cardView: ChitgramNeonCardView?
    private var hintLabel: UILabel?
    private var placeButtons: [ChitgramNeonPlaceButton] = []
    private var validLayout: ContainerViewLayout?

    // What went out last: the video is kept while the card shows the same photo, so a second place gets it at once.
    private var keptAvatar: UIImage?
    private var keptVideo: URL?
    private var video: ChitgramNeonCardVideo?

    init(context: AccountContext) {
        self.context = context
        self.presentationData = context.sharedContext.currentPresentationData.with { $0 }

        super.init(navigationBarPresentationData: NavigationBarPresentationData(presentationData: self.presentationData))

        self.statusBar.statusBarStyle = self.presentationData.theme.rootController.statusBarStyle.style
        self.title = ChitgramStrings.get(ChitgramNeonCardScreen.titleId)
    }

    required init(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        self.peerDisposable.dispose()
        self.storyDisposable.dispose()
        self.video?.cancel()
    }

    override func loadDisplayNode() {
        self.displayNode = ASDisplayNode()
        self.displayNode.backgroundColor = self.presentationData.theme.list.blocksBackgroundColor
        self.displayNodeDidLoad()

        let context = self.context
        let peerId = context.account.peerId
        let avatarSize = CGSize(width: 400.0, height: 400.0)
        self.peerDisposable.set((context.engine.data.get(TelegramEngine.EngineData.Item.Peer.Peer(id: peerId))
        |> mapToSignal { peer -> Signal<(EnginePeer?, UIImage?), NoError> in
            guard let peer else {
                return .single((nil, nil))
            }
            // The full-size photo (a 1080 px card needs it); the small one, or the circle with the initials, first.
            let image = peerAvatarCompleteImage(account: context.account, peer: peer, size: avatarSize, round: false, font: avatarPlaceholderFont(size: 150.0), fullSize: true)
            |> map { image -> (EnginePeer?, UIImage?) in
                return (peer, image)
            }
            return Signal<(EnginePeer?, UIImage?), NoError>.single((peer, nil)) |> then(image)
        }
        |> deliverOnMainQueue).startStrict(next: { [weak self] peer, image in
            guard let self, let peer else {
                return
            }
            if self.data == nil {
                self.build(peer: peer)
            }
            if let image, let data = self.data {
                data.avatar = image
                self.cardView?.data = data
            }
        }))
    }

    private func build(peer: EnginePeer) {
        var name = ""
        if case let .user(user) = peer {
            name = [user.firstName, user.lastName].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        }
        if name.isEmpty {
            name = peer.debugDisplayTitle
        }
        let data = ChitgramNeonCard.data(name: name, username: peer.addressName, avatar: nil)
        self.data = data

        let theme = self.presentationData.theme
        let card = ChitgramNeonCardView(data: data)
        self.cardView = card
        self.displayNode.view.addSubview(card)

        if (data.username ?? "").isEmpty {
            let hint = UILabel()
            hint.text = ChitgramStrings.get(ChitgramNeonCardScreen.noUsernameId)
            hint.textColor = theme.list.freeTextColor
            hint.font = UIFont.systemFont(ofSize: 13.0)
            hint.textAlignment = .center
            hint.numberOfLines = 2
            self.hintLabel = hint
            self.displayNode.view.addSubview(hint)
        }

        let textColor = theme.list.itemPrimaryTextColor
        let white = UIColor.white
        let ink = ChitgramNeonCard.ink
        let places: [(String, UInt32, UInt32, UIColor, String, Place)] = [
            ("video.fill", 0xFF3D9A, 0xD92A7F, white, "Instagram", .instagram),
            ("plus.circle", 0x2AABEE, 0x1E8FCB, white, "Telegram", .telegram),
            ("music.note", 0x25F4EE, 0x1CC9C4, ink, "TikTok", .tiktok),
            ("arrow.down.to.line", 0xC6FF3D, 0xA9DD2C, ink, self.presentationData.strings.Common_Save, .gallery),
            ("square.and.arrow.up", 0x8E8E98, 0x74747E, white, ChitgramStrings.get(ChitgramNeonCardScreen.moreId), .others)
        ]
        for (symbol, color, pressed, glyph, title, place) in places {
            let button = ChitgramNeonPlaceButton(symbol: symbol, color: UIColor(rgb: color), pressedColor: UIColor(rgb: pressed), glyph: glyph, title: title, textColor: textColor, action: { [weak self] in
                self?.send(place, asPicture: false)
            })
            self.placeButtons.append(button)
            self.displayNode.view.addSubview(button)
        }

        let configuration = UIImage.SymbolConfiguration(pointSize: 18.0, weight: .medium)
        let pictureImage = UIImage(systemName: "photo", withConfiguration: configuration)?.withTintColor(theme.rootController.navigationBar.accentTextColor, renderingMode: .alwaysOriginal)
        let pictureItem = UIBarButtonItem(image: pictureImage, style: .plain, target: self, action: #selector(self.picturePressed))
        pictureItem.accessibilityLabel = ChitgramStrings.get(ChitgramNeonCardScreen.pictureId)
        self.navigationItem.rightBarButtonItem = pictureItem

        if let layout = self.validLayout {
            self.layoutContent(layout)
        }
    }

    override func containerLayoutUpdated(_ layout: ContainerViewLayout, transition: ContainedViewLayoutTransition) {
        super.containerLayoutUpdated(layout, transition: transition)
        self.validLayout = layout
        self.layoutContent(layout)
    }

    private func layoutContent(_ layout: ContainerViewLayout) {
        guard let card = self.cardView else {
            return
        }
        let navigationHeight = self.navigationLayout(layout: layout).navigationFrame.maxY
        let bottomInset = layout.intrinsicInsets.bottom
        let left = layout.safeInsets.left
        let right = layout.safeInsets.right
        let width = layout.size.width - left - right

        // 9:16, as large as the space allows (Android: 28 at the sides, 12 above, room for the places below)
        let below: CGFloat = self.hintLabel != nil ? 150.0 : 112.0
        let area = CGRect(x: left + 28.0, y: navigationHeight + 12.0, width: max(0.0, width - 56.0), height: max(0.0, layout.size.height - navigationHeight - 12.0 - bottomInset - below))
        var cardSize = CGSize(width: area.width, height: floor(area.width * 16.0 / 9.0))
        if cardSize.height > area.height {
            cardSize = CGSize(width: floor(area.height * 9.0 / 16.0), height: area.height)
        }
        card.frame = CGRect(x: area.minX + floor((area.width - cardSize.width) / 2.0), y: area.minY + floor((area.height - cardSize.height) / 2.0), width: cardSize.width, height: cardSize.height)

        if let hint = self.hintLabel {
            let hintWidth = max(0.0, width - 56.0)
            let hintHeight = ceil(hint.sizeThatFits(CGSize(width: hintWidth, height: 100.0)).height)
            hint.frame = CGRect(x: left + 28.0, y: layout.size.height - bottomInset - 108.0 - hintHeight, width: hintWidth, height: hintHeight)
        }

        let rowWidth = max(0.0, width - 16.0)
        let columnWidth = floor(rowWidth / CGFloat(max(1, self.placeButtons.count)))
        let rowHeight: CGFloat = 52.0 + 6.0 + 16.0
        let rowY = layout.size.height - bottomInset - 14.0 - rowHeight
        for (index, button) in self.placeButtons.enumerated() {
            button.frame = CGRect(x: left + 8.0 + CGFloat(index) * columnWidth, y: rowY, width: columnWidth, height: rowHeight)
        }
    }

    // MARK: Sending

    /// The still picture: the same places, asked in a sheet.
    @objc private func picturePressed() {
        guard self.data != nil else {
            return
        }
        let strings = self.presentationData.strings
        let actionSheet = ActionSheetController(presentationData: self.presentationData)
        var items: [ActionSheetItem] = [ActionSheetTextItem(title: ChitgramStrings.get(ChitgramNeonCardScreen.whereId), font: .large, parseMarkdown: false)]
        let places: [(String, Place)] = [
            ("Instagram Stories", .instagram),
            (ChitgramStrings.get(ChitgramNeonCardScreen.telegramStoryId), .telegram),
            ("TikTok", .tiktok),
            (strings.Preview_SaveToCameraRoll, .gallery),
            (ChitgramStrings.get(ChitgramNeonCardScreen.otherAppsId), .others)
        ]
        for (title, place) in places {
            items.append(ActionSheetButtonItem(title: title, color: .accent, action: { [weak self, weak actionSheet] in
                actionSheet?.dismissAnimated()
                self?.send(place, asPicture: true)
            }))
        }
        actionSheet.setItemGroups([
            ActionSheetItemGroup(items: items),
            ActionSheetItemGroup(items: [
                ActionSheetButtonItem(title: strings.Common_Cancel, color: .accent, font: .bold, action: { [weak actionSheet] in
                    actionSheet?.dismissAnimated()
                })
            ])
        ])
        self.present(actionSheet, in: .window(.root))
    }

    private func send(_ place: Place, asPicture: Bool) {
        guard let data = self.data else {
            return
        }
        // what the card shows now; the picture and the video no longer depend on the screen
        let shot = data.copy()
        if case .telegram = place {
            // an account that may not post stories is told so before a video is made for nothing
            self.storyDisposable.set((self.context.engine.messages.checkStoriesUploadAvailability(target: .myStories)
            |> take(1)
            |> deliverOnMainQueue).startStrict(next: { [weak self] availability in
                guard let self else {
                    return
                }
                switch availability {
                case let .available(remainingCount):
                    self.prepare(shot, asPicture: asPicture, then: { [weak self] url, isVideo, picture in
                        self?.toTelegramStory(url: url, isVideo: isVideo, picture: picture, remainingCount: remainingCount)
                    })
                case .expiringLimit, .weeklyLimit, .monthlyLimit:
                    self.showStoryLimit(availability)
                default:
                    self.toast(ChitgramStrings.get(ChitgramNeonCardScreen.noStoriesId))
                }
            }))
            return
        }
        self.prepare(shot, asPicture: asPicture, then: { [weak self] url, isVideo, _ in
            self?.deliver(place, url: url, isVideo: isVideo)
        })
    }

    /// Writes the picture, or makes the video (behind a spinner that can be cancelled); when the video cannot be
    /// made the picture goes instead, so the person is never left with nothing.
    private func prepare(_ shot: ChitgramNeonCard.Data, asPicture: Bool, then: @escaping (URL, Bool, UIImage) -> Void) {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("chitgram_share", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let pictureUrl = directory.appendingPathComponent(ChitgramNeonCardScreen.fileName + ".png")
        let videoUrl = directory.appendingPathComponent(ChitgramNeonCardScreen.fileName + ".mp4")

        let sendPicture: () -> Void = {
            DispatchQueue.global(qos: .userInitiated).async {
                let picture = ChitgramNeonCard.render(shot)
                let written: Bool
                if let png = picture.pngData() {
                    written = (try? png.write(to: pictureUrl, options: .atomic)) != nil
                } else {
                    written = false
                }
                DispatchQueue.main.async {
                    if written {
                        then(pictureUrl, false, picture)
                    }
                }
            }
        }
        if asPicture {
            sendPicture()
            return
        }
        if let kept = self.keptVideo, self.keptAvatar === shot.avatar, FileManager.default.fileExists(atPath: kept.path) {
            then(kept, true, ChitgramNeonCard.render(shot))
            return
        }
        self.keptVideo = nil
        self.keptAvatar = nil
        self.video?.cancel()

        let video = ChitgramNeonCardVideo()
        self.video = video
        let progress = OverlayStatusController(theme: self.presentationData.theme, type: .loading(cancelled: { [weak video] in
            video?.cancel()
        }))
        self.present(progress, in: .window(.root))
        video.render(shot, url: videoUrl, completion: { [weak self, weak progress] done in
            progress?.dismiss()
            guard let self, self.video === video else {
                return
            }
            self.video = nil
            if done {
                self.keptVideo = videoUrl
                self.keptAvatar = shot.avatar
                then(videoUrl, true, ChitgramNeonCard.render(shot))
            } else {
                // this phone could not make the video: the picture goes instead
                sendPicture()
            }
        })
    }

    private func deliver(_ place: Place, url: URL, isVideo: Bool) {
        switch place {
        case .gallery:
            self.toGallery(url: url, isVideo: isVideo)
        case .instagram, .tiktok, .others, .telegram:
            // Instagram's and TikTok's own hand-offs on iOS need an app registered with them (a Facebook App ID, a
            // TikTok client key); the system share sheet lists both apps, and they open their editor from there.
            self.toOthers(url: url)
        }
    }

    private func toOthers(url: URL) {
        guard let view = self.view.window else {
            return
        }
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        if let popover = controller.popoverPresentationController {
            popover.sourceView = view
            popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.maxY - 1.0, width: 1.0, height: 1.0)
            popover.permittedArrowDirections = []
        }
        view.rootViewController?.present(controller, animated: true)
    }

    private func toGallery(url: URL, isVideo: Bool) {
        let context = self.context
        let presentationData = self.presentationData
        DeviceAccess.authorizeAccess(to: .mediaLibrary(.save), presentationData: presentationData, present: { c, a in
            context.sharedContext.presentGlobalController(c, a)
        }, openSettings: context.sharedContext.applicationBindings.openSettings, { [weak self] authorized in
            if !authorized {
                return
            }
            PHPhotoLibrary.shared().performChanges({
                if isVideo {
                    PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
                } else {
                    PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: url)
                }
            }, completionHandler: { success, _ in
                DispatchQueue.main.async {
                    guard let self else {
                        return
                    }
                    if success {
                        let text = isVideo ? presentationData.strings.Gallery_VideoSaved : presentationData.strings.Gallery_ImageSaved
                        self.present(UndoOverlayController(presentationData: presentationData, content: .mediaSaved(text: text), elevatedLayout: false, action: { _ in return false }), in: .current)
                    } else {
                        self.toast(presentationData.strings.Login_UnknownError)
                    }
                }
            })
        })
    }

    /// Telegram's own story editor with the card in it: the person looks at it, picks who sees it and posts it.
    private func toTelegramStory(url: URL, isVideo: Bool, picture: UIImage, remainingCount: Int32) {
        let context = self.context
        let source: Any
        if isVideo {
            source = url.path
        } else {
            source = picture
        }
        let controller = context.sharedContext.makeStoryMediaEditorScreen(context: context, source: source, text: nil, link: nil, remainingCount: remainingCount, completion: { results, externalState, commit in
            guard let first = results.first else {
                return
            }
            let target: Stories.PendingTarget = first.target
            externalState.storyTarget = target
            if let rootController = context.sharedContext.mainWindow?.viewController as? TelegramRootControllerInterface {
                rootController.popToRoot(animated: false)
                rootController.proceedWithStoryUpload(target: target, results: results, existingMedia: nil, forwardInfo: nil, externalState: externalState, commit: commit)
            }
        })
        self.push(controller)
    }

    private func showStoryLimit(_ availability: StoriesUploadAvailability) {
        let context = self.context
        let subject: PremiumLimitSubject
        switch availability {
        case .weeklyLimit:
            subject = .storiesWeekly
        case .monthlyLimit:
            subject = .storiesMonthly
        default:
            subject = .expiringStories
        }
        let controller = context.sharedContext.makePremiumLimitController(context: context, subject: subject, count: 10, forceDark: false, cancel: {
        }, action: { [weak self] in
            let intro = context.sharedContext.makePremiumIntroController(context: context, source: .stories, forceDark: false, dismissed: nil)
            self?.push(intro)
            return true
        })
        self.push(controller)
    }

    private func toast(_ text: String) {
        self.present(UndoOverlayController(presentationData: self.presentationData, content: .info(title: nil, text: text, timeout: nil, customUndoText: nil), elevatedLayout: false, action: { _ in return false }), in: .current)
    }
}

/// Settings › Chitgram (row 110), the first row of Chitgram settings and the chat list's menu open this.
public func chitgramNeonCardController(context: AccountContext) -> ViewController {
    return ChitgramNeonCardScreen(context: context)
}
