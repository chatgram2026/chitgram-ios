import Foundation
import UIKit
import SwiftSignalKit
import AccountContext
import TelegramCore
import ChitgramCore

/// What Chitgram runs in the background of each signed-in account in the main app. Created by the account's context.
///
/// On the Novagram base (branch chitgram-nova) only Chitgram Premium and what follows it run here: the prices and this
/// account's status, the badges, the owner's notices from the channel pins and the settings shared with the account's
/// other devices (the Premium payment locks among them). Novagram's own modules do the rest of the old port's work
/// (auto accept, admin folders, unread reminder). The auto answer, the auto messenger and the keyword watch run here.
public final class ChitgramAccountServices {
    private let autoAnswer: ChitgramAutoAnswer
    private let keywordWatch: ChitgramKeywordWatch
    private let streaks: ChitgramStreaks
    private var foregroundObserver: NSObjectProtocol?
    private var contactsDisposable: Disposable?

    public init(context: AccountContext) {
        self.autoAnswer = ChitgramAutoAnswer(context: context)
        self.keywordWatch = ChitgramKeywordWatch(context: context)
        // "Olov seriyasi": the streaks of this account's private chats, for the chat list (Android 1.0.18 Streaks).
        self.streaks = ChitgramStreaks(context: context)
        // Starts listening for the auto answer switch, which clears the answered chats when turned off.
        let _ = ChitgramAnsweredChats.shared
        // Android's growth counters (AnalyticsRemote): this device once among the installs, this account once among
        // the logins.
        ChitgramAnalytics.addInstallIfFirstTime()
        ChitgramAnalytics.addAccountIfNew(accountPeerId: context.account.peerId)
        // Chitgram badges: lookups through Firestore, and this account's own badge.
        ChitgramBadgeService.start(context: context)
        // Kept media of deleted messages back into the media box after a cache clear.
        chitgramRestoreDeletedMedia(account: context.account)
        // Chitgram Premium: the prices and this account's status, read again at every launch (Android: on resume).
        ChitgramKeywords.shared.isPremium = ChitgramPremium.isActive(accountPeerId: context.account.peerId)
        let accountPeerId = context.account.peerId
        let _ = (ChitgramPremium.refreshPlans(context: context)
        |> then(ChitgramPremium.refresh(context: context) |> map { _ -> Bool in return true })
        |> deliverOnMainQueue).startStandalone(completed: {
            ChitgramKeywords.shared.isPremium = ChitgramPremium.isActive(accountPeerId: accountPeerId)
            // The own badge follows Premium (created with it, its end date kept current).
            ChitgramBadges.shared.refresh(accountPeerId.id._internalGetInt64Value())
            // Auto messenger: tops the server queue up; the limits it applies depend on Premium.
            ChitgramAutoPost.refill(context: context)
            // The owner's notices from the same pins: maintenance, a required or a newer version.
            ChitgramAppNotices.show(context: context)
            // Chitgram's settings shared with the account's other devices (Android ChitgramCloud).
            ChitgramCloud.onResume(context: context)
        })
        // "Silence non-contacts" (Android ChatSounds): the account's contact ids, kept current in the app group, so
        // the notification extension can tell a contact from a stranger (chitgramShouldSilenceNonContact).
        let contactsKey = chitgramContactsDefaultsKey(accountRecordId: context.account.id.int64)
        self.contactsDisposable = (context.engine.data.subscribe(TelegramEngine.EngineData.Item.Contacts.List(includePresences: false))
        |> map { list -> [Int64] in
            return list.peers.map { $0.id.toInt64() }
        }
        |> distinctUntilChanged).startStandalone(next: { ids in
            ChitgramPreferences.shared.userDefaults.set(ids, forKey: contactsKey)
        })
        // Android does these on every resume (each throttled on its own; the auto messenger to once in 10 minutes).
        self.foregroundObserver = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main, using: { [weak context] _ in
            guard let context else {
                return
            }
            ChitgramAutoPost.refill(context: context)
            ChitgramAppNotices.show(context: context)
            ChitgramCloud.onResume(context: context)
            chitgramRestoreDeletedMedia(account: context.account)
        })
    }

    deinit {
        self.contactsDisposable?.dispose()
        if let foregroundObserver = self.foregroundObserver {
            NotificationCenter.default.removeObserver(foregroundObserver)
        }
    }
}
