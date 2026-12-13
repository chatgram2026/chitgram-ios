import Foundation
import UIKit
import Photos
import Display
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import AccountContext
import PresentationDataUtils
import DeviceAccess
import UndoUI
import ChitgramCore

/// The places a card goes to (Android 1.0.18 `share/CardShare.kt`). Nothing is posted for the person: each place
/// opens its own editor or sheet with the card in it.
enum ChitgramSharePlace {
    case instagram
    case telegram
    case tiktok
    case gallery
    case others
}

/// What goes out: the file, whether it is the video, and the still picture (the story editor's picture, and the
/// fallback when no video could be made).
struct ChitgramShareFile {
    let url: URL
    let isVideo: Bool
    let picture: UIImage
}

/// Sends the neon card and the year recap's cards to the places, the same way from both screens.
final class ChitgramCardShare {
    private static let whereId = 930          // "Where shall we share it?"
    private static let otherAppsId = 931      // "Other apps"
    private static let telegramStoryId = 956  // "Telegram Stories"
    private static let noStoriesId = 957      // "Stories can't be posted from this account"

    private let context: AccountContext
    private weak var controller: ViewController?
    private let storyDisposable = MetaDisposable()

    init(context: AccountContext, controller: ViewController) {
        self.context = context
        self.controller = controller
    }

    deinit {
        self.storyDisposable.dispose()
    }

    private var presentationData: PresentationData {
        return self.context.sharedContext.currentPresentationData.with { $0 }
    }

    /// The folder the outgoing files are written to.
    static func file(_ name: String) -> URL {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("chitgram_share", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent(name)
    }

    /// Paints the picture off the main thread (`render`), writes it as PNG and hands it over on the main thread;
    /// nil when it could not be written.
    static func writePicture(fileName: String, render: @escaping () -> UIImage?, completion: @escaping (ChitgramShareFile?) -> Void) {
        let url = ChitgramCardShare.file(fileName + ".png")
        DispatchQueue.global(qos: .userInitiated).async {
            var result: ChitgramShareFile?
            if let picture = render(), let png = picture.pngData(), (try? png.write(to: url, options: .atomic)) != nil {
                result = ChitgramShareFile(url: url, isVideo: false, picture: picture)
            }
            DispatchQueue.main.async {
                completion(result)
            }
        }
    }

    /// "Where shall we share it?": the places in a sheet (for a still picture).
    func askPlace(_ picked: @escaping (ChitgramSharePlace) -> Void) {
        guard let controller = self.controller else {
            return
        }
        let presentationData = self.presentationData
        let strings = presentationData.strings
        let actionSheet = ActionSheetController(presentationData: presentationData)
        var items: [ActionSheetItem] = [ActionSheetTextItem(title: ChitgramStrings.get(ChitgramCardShare.whereId), font: .large, parseMarkdown: false)]
        let places: [(String, ChitgramSharePlace)] = [
            ("Instagram Stories", .instagram),
            (ChitgramStrings.get(ChitgramCardShare.telegramStoryId), .telegram),
            ("TikTok", .tiktok),
            (strings.Preview_SaveToCameraRoll, .gallery),
            (ChitgramStrings.get(ChitgramCardShare.otherAppsId), .others)
        ]
        for (title, place) in places {
            items.append(ActionSheetButtonItem(title: title, color: .accent, action: { [weak actionSheet] in
                actionSheet?.dismissAnimated()
                picked(place)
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
        controller.present(actionSheet, in: .window(.root))
    }

    /// Sends what `make` produces to `place`. For a Telegram story the account is checked first, so nothing is made
    /// for an account that may not post one.
    func send(_ place: ChitgramSharePlace, make: @escaping (@escaping (ChitgramShareFile?) -> Void) -> Void) {
        if case .telegram = place {
            self.storyDisposable.set((self.context.engine.messages.checkStoriesUploadAvailability(target: .myStories)
            |> take(1)
            |> deliverOnMainQueue).startStrict(next: { [weak self] availability in
                guard let self else {
                    return
                }
                switch availability {
                case let .available(remainingCount):
                    make({ [weak self] file in
                        if let file {
                            self?.toTelegramStory(file, remainingCount: remainingCount)
                        }
                    })
                case .expiringLimit, .weeklyLimit, .monthlyLimit:
                    self.showStoryLimit(availability)
                default:
                    self.toast(ChitgramStrings.get(ChitgramCardShare.noStoriesId))
                }
            }))
            return
        }
        make({ [weak self] file in
            guard let self, let file else {
                return
            }
            switch place {
            case .gallery:
                self.toGallery(file)
            case .instagram, .tiktok, .others, .telegram:
                // Instagram's and TikTok's own hand-offs on iOS need an app registered with them (a Facebook App ID,
                // a TikTok client key); the system share sheet lists both apps, and they open their editor from there.
                self.toOthers(file)
            }
        })
    }

    private func toOthers(_ file: ChitgramShareFile) {
        guard let window = self.controller?.view.window else {
            return
        }
        let controller = UIActivityViewController(activityItems: [file.url], applicationActivities: nil)
        if let popover = controller.popoverPresentationController {
            popover.sourceView = window
            popover.sourceRect = CGRect(x: window.bounds.midX, y: window.bounds.maxY - 1.0, width: 1.0, height: 1.0)
            popover.permittedArrowDirections = []
        }
        window.rootViewController?.present(controller, animated: true)
    }

    private func toGallery(_ file: ChitgramShareFile) {
        let context = self.context
        let presentationData = self.presentationData
        DeviceAccess.authorizeAccess(to: .mediaLibrary(.save), presentationData: presentationData, present: { c, a in
            context.sharedContext.presentGlobalController(c, a)
        }, openSettings: context.sharedContext.applicationBindings.openSettings, { [weak self] authorized in
            if !authorized {
                return
            }
            PHPhotoLibrary.shared().performChanges({
                if file.isVideo {
                    PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: file.url)
                } else {
                    PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: file.url)
                }
            }, completionHandler: { success, _ in
                DispatchQueue.main.async {
                    guard let self else {
                        return
                    }
                    if success {
                        let text = file.isVideo ? presentationData.strings.Gallery_VideoSaved : presentationData.strings.Gallery_ImageSaved
                        self.controller?.present(UndoOverlayController(presentationData: presentationData, content: .mediaSaved(text: text), elevatedLayout: false, action: { _ in return false }), in: .current)
                    } else {
                        self.toast(presentationData.strings.Login_UnknownError)
                    }
                }
            })
        })
    }

    /// Telegram's own story editor with the card in it: the person looks at it, picks who sees it and posts it.
    private func toTelegramStory(_ file: ChitgramShareFile, remainingCount: Int32) {
        let context = self.context
        let source: Any
        if file.isVideo {
            source = file.url.path
        } else {
            source = file.picture
        }
        let editor = context.sharedContext.makeStoryMediaEditorScreen(context: context, source: source, text: nil, link: nil, remainingCount: remainingCount, completion: { results, externalState, commit in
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
        self.controller?.push(editor)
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
        let limit = context.sharedContext.makePremiumLimitController(context: context, subject: subject, count: 10, forceDark: false, cancel: {
        }, action: { [weak self] in
            let intro = context.sharedContext.makePremiumIntroController(context: context, source: .stories, forceDark: false, dismissed: nil)
            self?.controller?.push(intro)
            return true
        })
        self.controller?.push(limit)
    }

    func toast(_ text: String) {
        self.controller?.present(UndoOverlayController(presentationData: self.presentationData, content: .info(title: nil, text: text, timeout: nil, customUndoText: nil), elevatedLayout: false, action: { _ in return false }), in: .current)
    }
}
