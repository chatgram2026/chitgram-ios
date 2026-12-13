import Foundation
import UIKit
import Display
import AsyncDisplayKit
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import AccountContext
import PresentationDataUtils
import AvatarNode
import OverlayStatusController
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
    private static let titleId = 935          // "Neon card"
    private static let noUsernameId = 936     // "Set a username in Telegram and your card will get a QR code"
    private static let pictureId = 933        // "As a picture, without motion"
    private static let moreId = 951           // "More"
    private static let fileName = "chitgram_card"

    private let context: AccountContext
    private let presentationData: PresentationData
    private let peerDisposable = MetaDisposable()

    private var data: ChitgramNeonCard.Data?
    private var cardView: ChitgramNeonCardView?
    private var hintLabel: UILabel?
    private var placeButtons: [ChitgramNeonPlaceButton] = []
    private var validLayout: ContainerViewLayout?

    // What went out last: the video is kept while the card shows the same photo, so a second place gets it at once.
    private var keptAvatar: UIImage?
    private var keptVideo: URL?
    private var video: ChitgramNeonCardVideo?
    private var share: ChitgramCardShare?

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
        self.video?.cancel()
    }

    override func loadDisplayNode() {
        self.displayNode = ASDisplayNode()
        self.displayNode.backgroundColor = self.presentationData.theme.list.blocksBackgroundColor
        self.displayNodeDidLoad()
        self.share = ChitgramCardShare(context: self.context, controller: self)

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
        let places: [(String, UInt32, UInt32, UIColor, String, ChitgramSharePlace)] = [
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
        guard self.data != nil, let share = self.share else {
            return
        }
        share.askPlace({ [weak self] place in
            self?.send(place, asPicture: true)
        })
    }

    private func send(_ place: ChitgramSharePlace, asPicture: Bool) {
        guard let data = self.data, let share = self.share else {
            return
        }
        // what the card shows now; the picture and the video no longer depend on the screen
        let shot = data.copy()
        share.send(place, make: { [weak self] done in
            self?.prepare(shot, asPicture: asPicture, done: done)
        })
    }

    /// Writes the picture, or makes the video (behind a spinner that can be cancelled); when the video cannot be
    /// made the picture goes instead, so the person is never left with nothing.
    private func prepare(_ shot: ChitgramNeonCard.Data, asPicture: Bool, done: @escaping (ChitgramShareFile?) -> Void) {
        let fileName = ChitgramNeonCardScreen.fileName
        let sendPicture: () -> Void = {
            ChitgramCardShare.writePicture(fileName: fileName, render: {
                return ChitgramNeonCard.render(shot)
            }, completion: done)
        }
        if asPicture {
            sendPicture()
            return
        }
        if let kept = self.keptVideo, self.keptAvatar === shot.avatar, FileManager.default.fileExists(atPath: kept.path) {
            done(ChitgramShareFile(url: kept, isVideo: true, picture: ChitgramNeonCard.render(shot)))
            return
        }
        self.keptVideo = nil
        self.keptAvatar = nil
        self.video?.cancel()

        let videoUrl = ChitgramCardShare.file(fileName + ".mp4")
        let video = ChitgramNeonCardVideo()
        self.video = video
        let progress = OverlayStatusController(theme: self.presentationData.theme, type: .loading(cancelled: { [weak video] in
            video?.cancel()
        }))
        self.present(progress, in: .window(.root))
        video.render(shot, url: videoUrl, completion: { [weak self, weak progress] made in
            progress?.dismiss()
            guard let self, self.video === video else {
                return
            }
            self.video = nil
            if made {
                self.keptVideo = videoUrl
                self.keptAvatar = shot.avatar
                done(ChitgramShareFile(url: videoUrl, isVideo: true, picture: ChitgramNeonCard.render(shot)))
            } else {
                // this phone could not make the video: the picture goes instead
                sendPicture()
            }
        })
    }
}

/// Settings › Chitgram (row 110), the first row of Chitgram settings and the chat list's menu open this.
public func chitgramNeonCardController(context: AccountContext) -> ViewController {
    return ChitgramNeonCardScreen(context: context)
}
