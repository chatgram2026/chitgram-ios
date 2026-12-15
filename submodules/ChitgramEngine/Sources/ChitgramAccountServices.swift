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
///
/// What listens starts at once; what asks the server (`sync`) waits until the app has been on the screen for a few
/// seconds, since at a start and after a pause the connection is busy bringing the chats up to date (Android 1.0.17).
public final class ChitgramAccountServices {
    /// Android `CHITGRAM_SYNC_DELAY_MS`.
    private static let syncDelay: Double = 6.0

    // Weak: the account's context owns these services.
    private weak var context: AccountContext?
    private let autoAnswer: ChitgramAutoAnswer
    private let keywordWatch: ChitgramKeywordWatch
    private let streaks: ChitgramStreaks
    private var observers: [NSObjectProtocol] = []
    private var contactsDisposable: Disposable?
    private var ghostReadsDisposable: Disposable?
    private var syncTimer: SwiftSignalKit.Timer?
    private var firstSyncStarted = false

    public init(context: AccountContext) {
        self.context = context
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
        // Until the first sync: Premium as last known.
        ChitgramKeywords.shared.isPremium = ChitgramPremium.isActive(accountPeerId: context.account.peerId)
        // The shared settings are watched from the start; their first sync comes with the others.
        ChitgramCloud.listen(context: context)
        // "Silence non-contacts" (Android ChatSounds): the account's contact ids, kept current in the app group, so
        // the notification extension can tell a contact from a stranger (chitgramShouldSilenceNonContact). Written only
        // once the list is known to be whole: an empty or half-read one would silence the contacts too. The account
        // itself is in it, so its own chat is never silent.
        let accountPeerId = context.account.peerId
        let contactsKey = chitgramContactsDefaultsKey(accountRecordId: context.account.id.int64)
        let contactIds = context.engine.data.subscribe(TelegramEngine.EngineData.Item.Contacts.List(includePresences: false))
        |> map { list -> [Int64] in
            return list.peers.map { $0.id.toInt64() } + [accountPeerId.toInt64()]
        }
        |> distinctUntilChanged
        self.contactsDisposable = (chitgramContactsSynced(accountPeerId: accountPeerId)
        |> mapToSignal { synced -> Signal<[Int64], NoError> in
            return synced ? contactIds : .complete()
        }).startStandalone(next: { ids in
            ChitgramPreferences.shared.userDefaults.set(ids, forKey: contactsKey)
        })
        // Ghost mode: the reads it held back go to the server once reads are allowed again, and at a start what could
        // not be sent before (Android MessagesController.flushGhostReads). A moment later, so that Novagram's copy of
        // the switch (ChitgramNovagramBridge) says the same by then.
        let account = context.account
        self.ghostReadsDisposable = (ChitgramPreferences.shared.hidesReadReceiptsSignal()
        |> deliverOnMainQueue
        |> mapToSignal { hidden -> Signal<Never, NoError> in
            if hidden {
                return .complete()
            }
            return chitgramFlushGhostReads(account: account)
            |> delay(1.0, queue: Queue.mainQueue())
        }).startStandalone()
        let center = NotificationCenter.default
        self.observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main, using: { [weak self] _ in
            guard let self, let context = self.context else {
                return
            }
            // What is known on this device already; the sync may bring newer notices.
            ChitgramAppNotices.show(context: context)
            chitgramRestoreDeletedMedia(account: context.account)
            self.scheduleSync()
        }))
        self.observers.append(center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main, using: { [weak self] _ in
            self?.cancelSync()
        }))
        // The account usually comes up after the app has become active.
        DispatchQueue.main.async { [weak self] in
            if UIApplication.shared.applicationState == .active {
                self?.scheduleSync()
            }
        }
    }

    deinit {
        self.contactsDisposable?.dispose()
        self.ghostReadsDisposable?.dispose()
        self.syncTimer?.invalidate()
        for observer in self.observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    private func scheduleSync() {
        self.syncTimer?.invalidate()
        let timer = SwiftSignalKit.Timer(timeout: ChitgramAccountServices.syncDelay, repeat: false, completion: { [weak self] in
            self?.syncTimer = nil
            self?.sync()
        }, queue: Queue.mainQueue())
        self.syncTimer = timer
        timer.start()
    }

    private func cancelSync() {
        self.syncTimer?.invalidate()
        self.syncTimer = nil
    }

    private func sync() {
        guard let context = self.context else {
            return
        }
        if self.firstSyncStarted {
            // On every return (each throttled on its own, to once in 10 minutes).
            ChitgramAutoPost.refill(context: context)
            ChitgramCloud.onResume(context: context)
            return
        }
        self.firstSyncStarted = true
        // Chitgram Premium: the prices and this account's status, read again at every launch (Android: on resume).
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
    }
}
