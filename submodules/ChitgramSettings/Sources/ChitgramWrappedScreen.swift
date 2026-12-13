import Foundation
import UIKit
import Display
import AsyncDisplayKit
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import AccountContext
import AvatarNode
import ChitgramCore

/// The card on the screen; the screen paints it.
private final class ChitgramWrappedCardView: UIView {
    var paint: ((CGContext, CGSize) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        self.isOpaque = true
        self.backgroundColor = ChitgramWrappedPainter.background
        self.contentMode = .redraw
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext(), self.bounds.width > 0.0, self.bounds.height > 0.0 else {
            return
        }
        self.paint?(context, self.bounds.size)
    }
}

/// Keeps a display link from holding the screen.
private final class ChitgramWrappedTicker: NSObject {
    let tick: () -> Void

    init(_ tick: @escaping () -> Void) {
        self.tick = tick
        super.init()
    }

    @objc func fire() {
        self.tick()
    }
}

/// "Yil yakunlari" (Android 1.0.18 `wrapped/WrappedActivity.kt`): the person's own Telegram year on neon cards that
/// can be shared as pictures.
///
/// Story-like: progress segments on top, a tap on the right goes on, a tap on the left goes back, a close button and
/// a refresh button in the corner, Share at the bottom. The numbers come from `ChitgramWrappedLoader` (Telegram
/// requests of the account this screen was opened in, nothing else) and are kept for a day by `ChitgramWrappedData`,
/// so the second visit opens at once. `ChitgramWrappedPainter` paints a card both here and into the 1080x1920 picture
/// that Share hands to `ChitgramCardShare`.
private final class ChitgramWrappedScreen: ViewController {
    private let context: AccountContext
    private let userId: Int64
    private let scene = ChitgramWrappedScene()
    private let painter = ChitgramWrappedPainter()
    private var loader: ChitgramWrappedLoader?
    private var cards: [ChitgramWrappedCard] = [.loading]
    private var index = 0
    private var share: ChitgramCardShare?
    private let avatarsDisposable = MetaDisposable()
    private var layout: ContainerViewLayout?

    private let cardView = ChitgramWrappedCardView(frame: CGRect())
    private let closeButton = UIButton(type: .system)
    private let refreshButton = UIButton(type: .system)
    private let actionButton = UIButton(type: .custom)
    private var topInset: CGFloat = 20.0
    private var bottomInset: CGFloat = 0.0

    private var appear: CGFloat = 1.0
    private var appearStart: Double = 0.0
    private var displayLink: CADisplayLink?

    init(context: AccountContext) {
        self.context = context
        self.userId = context.account.peerId.toInt64()

        super.init(navigationBarPresentationData: nil)

        self.statusBar.statusBarStyle = .White
        self.supportedOrientations = ViewControllerSupportedOrientations(regularSize: .all, compactSize: .portrait)
        self.title = ChitgramStrings.get(ChitgramWrappedData.title)
        self.scene.year = ChitgramWrappedData.year()
    }

    required init(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        self.loader?.cancel()
        self.avatarsDisposable.dispose()
        self.displayLink?.invalidate()
    }

    override func loadDisplayNode() {
        self.displayNode = ASDisplayNode()
        self.displayNode.backgroundColor = ChitgramWrappedPainter.background
        self.displayNodeDidLoad()
        self.share = ChitgramCardShare(context: self.context, controller: self)

        let view = self.displayNode.view
        self.cardView.paint = { [weak self] context, size in
            self?.paintCard(context, size: size)
        }
        self.cardView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(self.cardTapped(_:))))
        view.addSubview(self.cardView)

        let configuration = UIImage.SymbolConfiguration(pointSize: 18.0, weight: .semibold)
        self.closeButton.setImage(UIImage(systemName: "xmark", withConfiguration: configuration), for: .normal)
        self.closeButton.tintColor = .white
        self.closeButton.accessibilityLabel = self.context.sharedContext.currentPresentationData.with { $0 }.strings.Common_Close
        self.closeButton.addTarget(self, action: #selector(self.closePressed), for: .touchUpInside)
        view.addSubview(self.closeButton)

        self.refreshButton.setImage(UIImage(systemName: "arrow.clockwise", withConfiguration: configuration), for: .normal)
        self.refreshButton.tintColor = .white
        self.refreshButton.accessibilityLabel = ChitgramStrings.get(ChitgramWrappedData.refresh)
        self.refreshButton.addTarget(self, action: #selector(self.refreshPressed), for: .touchUpInside)
        view.addSubview(self.refreshButton)

        self.actionButton.backgroundColor = ChitgramWrappedPainter.lime
        self.actionButton.setTitleColor(ChitgramWrappedPainter.background, for: .normal)
        self.actionButton.titleLabel?.font = UIFont.systemFont(ofSize: 16.0, weight: .bold)
        self.actionButton.layer.cornerRadius = 24.0
        self.actionButton.addTarget(self, action: #selector(self.actionPressed), for: .touchUpInside)
        view.addSubview(self.actionButton)

        if let saved = ChitgramWrappedData.load(userId: self.userId, year: self.scene.year) {
            self.show(saved)
        } else {
            self.load()
        }
    }

    override func containerLayoutUpdated(_ layout: ContainerViewLayout, transition: ContainedViewLayoutTransition) {
        super.containerLayoutUpdated(layout, transition: transition)
        self.layout = layout

        self.topInset = max(layout.statusBarHeight ?? 0.0, layout.safeInsets.top, 20.0)
        self.bottomInset = max(layout.intrinsicInsets.bottom, layout.safeInsets.bottom)
        let size = layout.size
        self.cardView.frame = CGRect(origin: CGPoint(), size: size)

        let buttonTop = self.topInset + 20.0
        self.closeButton.frame = CGRect(x: size.width - layout.safeInsets.right - 6.0 - 44.0, y: buttonTop, width: 44.0, height: 44.0)
        self.refreshButton.frame = CGRect(x: size.width - layout.safeInsets.right - 52.0 - 44.0, y: buttonTop, width: 44.0, height: 44.0)
        // the title with 36 on each side
        var actionWidth: CGFloat = 72.0
        if let title = self.actionButton.title(for: .normal), let font = self.actionButton.titleLabel?.font {
            actionWidth += ceil((title as NSString).size(withAttributes: [.font: font]).width)
        }
        self.actionButton.frame = CGRect(x: floor((size.width - actionWidth) / 2.0), y: size.height - self.bottomInset - 18.0 - 48.0, width: actionWidth, height: 48.0)
        self.cardView.setNeedsDisplay()
    }

    // MARK: Drawing

    private func currentCard() -> ChitgramWrappedCard {
        return self.index < self.cards.count ? self.cards[self.index] : .loading
    }

    private func paintCard(_ context: CGContext, size: CGSize) {
        // The design keeps its own top and bottom bands empty, and that is where the segments and buttons go.
        let content = CGRect(x: 0.0, y: self.topInset, width: size.width, height: max(0.0, size.height - self.topInset - self.bottomInset))
        self.painter.draw(context, size: size, content: content, card: self.currentCard(), scene: self.scene, share: false, appear: self.appear)

        let count = self.cards.count
        if count > 1 {
            let side: CGFloat = 10.0
            let gap: CGFloat = 4.0
            let thickness: CGFloat = 3.0
            let top = self.topInset + 10.0
            let each = (size.width - side * 2.0 - gap * CGFloat(count - 1)) / CGFloat(count)
            for i in 0 ..< count {
                let left = side + CGFloat(i) * (each + gap)
                context.setFillColor((i <= self.index ? UIColor.white : UIColor(white: 1.0, alpha: 0.3)).cgColor)
                context.addPath(UIBezierPath(roundedRect: CGRect(x: left, y: top, width: each, height: thickness), cornerRadius: thickness / 2.0).cgPath)
                context.fillPath()
            }
        }
    }

    /// The card comes in: a short fade with a small rise.
    private func animateAppear() {
        self.displayLink?.invalidate()
        self.displayLink = nil
        if UIAccessibility.isReduceMotionEnabled || self.cardView.window == nil {
            self.appear = 1.0
            self.cardView.setNeedsDisplay()
            return
        }
        self.appear = 0.0
        self.appearStart = CACurrentMediaTime()
        let ticker = ChitgramWrappedTicker({ [weak self] in
            self?.appearTick()
        })
        let link = CADisplayLink(target: ticker, selector: #selector(ChitgramWrappedTicker.fire))
        link.add(to: .main, forMode: .common)
        self.displayLink = link
        self.cardView.setNeedsDisplay()
    }

    private func appearTick() {
        let t = min(1.0, (CACurrentMediaTime() - self.appearStart) / 0.28)
        // ease out quint
        self.appear = CGFloat(1.0 - pow(1.0 - t, 5.0))
        if t >= 1.0 {
            self.appear = 1.0
            self.displayLink?.invalidate()
            self.displayLink = nil
        }
        self.cardView.setNeedsDisplay()
    }

    /// Which buttons the card on screen has: Share on the stats cards, "Try again" after a failure.
    private func updateChrome() {
        let card = self.currentCard()
        self.refreshButton.isHidden = card == .loading
        if card == .loading || card == .low {
            self.actionButton.isHidden = true
        } else {
            self.actionButton.setTitle(ChitgramStrings.get(card == .error ? ChitgramWrappedData.retry : ChitgramWrappedData.share), for: .normal)
            self.actionButton.isHidden = false
        }
        if let layout = self.layout {
            self.containerLayoutUpdated(layout, transition: .immediate)
        }
        self.cardView.setNeedsDisplay()
    }

    // MARK: Data

    /// Counts the year anew (the first visit, the refresh button, "Try again").
    private func load() {
        self.loader?.cancel()
        self.avatarsDisposable.set(nil)
        self.scene.avatars = [:]
        self.scene.stats = nil
        self.scene.done = 0
        self.scene.total = 0
        self.cards = [.loading]
        self.index = 0
        self.updateChrome()
        let loader = ChitgramWrappedLoader(context: self.context, year: self.scene.year, progress: { [weak self] done, total in
            guard let self else {
                return
            }
            self.scene.done = done
            self.scene.total = total
            self.cardView.setNeedsDisplay()
        }, loaded: { [weak self] stats in
            self?.loaded(stats)
        })
        self.loader = loader
        loader.start()
    }

    private func loaded(_ stats: ChitgramWrappedStats?) {
        self.loader = nil
        guard let stats else {
            self.cards = [.error]
            self.index = 0
            self.updateChrome()
            self.animateAppear()
            return
        }
        // A near-empty result is not kept: it is cheap to count again, and it may only mean the chat list was not loaded.
        if !stats.tooLittle {
            ChitgramWrappedData.save(userId: self.userId, stats: stats)
        }
        self.show(stats)
    }

    private func show(_ stats: ChitgramWrappedStats) {
        self.scene.stats = stats
        if stats.tooLittle {
            self.cards = [.low]
        } else {
            var cards: [ChitgramWrappedCard] = [.intro, .number]
            if !stats.friends.isEmpty {
                cards.append(.friends)
            }
            cards.append(.telegram)
            cards.append(.summary)
            self.cards = cards
        }
        self.index = 0
        self.loadAvatars(stats)
        self.updateChrome()
        self.animateAppear()
    }

    /// The friends' own pictures; a friend without one gets a neon circle with the initial.
    private func loadAvatars(_ stats: ChitgramWrappedStats) {
        let context = self.context
        let ids = stats.friends.map { EnginePeer.Id($0.id) }
        if ids.isEmpty {
            return
        }
        let avatarsDisposable = DisposableSet()
        self.avatarsDisposable.set(avatarsDisposable)
        avatarsDisposable.add((context.engine.data.get(EngineDataMap(ids.map { TelegramEngine.EngineData.Item.Peer.Peer(id: $0) }))
        |> deliverOnMainQueue).startStrict(next: { [weak self] peers in
            for (peerId, peer) in peers {
                guard let peer, !peer.profileImageRepresentations.isEmpty else {
                    continue
                }
                let id = peerId.toInt64()
                avatarsDisposable.add((peerAvatarCompleteImage(account: context.account, peer: peer, size: CGSize(width: 220.0, height: 220.0), round: false, drawLetters: false, fullSize: true)
                |> deliverOnMainQueue).startStrict(next: { image in
                    guard let self, let image else {
                        return
                    }
                    self.scene.avatars[id] = image
                    self.cardView.setNeedsDisplay()
                }))
            }
        }))
    }

    // MARK: Actions

    @objc private func cardTapped(_ recognizer: UITapGestureRecognizer) {
        let x = recognizer.location(in: self.cardView).x
        // Left third: back. The rest: on. As in stories.
        let target = max(0, min(self.cards.count - 1, self.index + (x < self.cardView.bounds.width * 0.35 ? -1 : 1)))
        if target == self.index {
            return
        }
        self.index = target
        self.updateChrome()
        self.animateAppear()
    }

    @objc private func closePressed() {
        self.dismiss()
    }

    @objc private func refreshPressed() {
        self.load()
    }

    @objc private func actionPressed() {
        if self.currentCard() == .error {
            self.load()
        } else {
            self.sharePressed()
        }
    }

    /// Paints the card on screen as a 1080x1920 picture and hands it to the places.
    private func sharePressed() {
        let card = self.currentCard()
        if card == .loading || card == .error || card == .low {
            return
        }
        guard let share = self.share else {
            return
        }
        let size = CGSize(width: ChitgramWrappedPainter.width, height: ChitgramWrappedPainter.height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let scene = self.scene
        let picture = UIGraphicsImageRenderer(size: size, format: format).image { rendererContext in
            ChitgramWrappedPainter().draw(rendererContext.cgContext, size: size, content: CGRect(origin: CGPoint(), size: size), card: card, scene: scene, share: true, appear: 1.0)
        }
        let fileName = "chitgram_\(self.scene.year)_\(self.index + 1)"
        share.askPlace({ [weak share] place in
            share?.send(place, make: { done in
                ChitgramCardShare.writePicture(fileName: fileName, render: {
                    return picture
                }, completion: { file in
                    if file == nil {
                        share?.toast(ChitgramStrings.get(ChitgramWrappedData.shareFailed))
                    }
                    done(file)
                })
            })
        })
    }
}

/// The first page of Chitgram settings and the chat list's menu open this.
public func chitgramWrappedController(context: AccountContext) -> ViewController {
    return ChitgramWrappedScreen(context: context)
}

/// The year the recap is about, for the rows that open it ("Year recap 2026").
public func chitgramWrappedYear() -> Int {
    return ChitgramWrappedData.year()
}
