import Foundation
import UserNotifications
import SwiftSignalKit
import TelegramCore
import AccountContext
import LocalizedPeerData
import TelegramUIPreferences
import NovagramSecretVault
import ChitgramCore

/// Chitgram keyword watch (Android `KeywordWatch`): a notification when someone, in any chat, writes a watched word.
/// Our own messages, Saved Messages, service messages and secret chats are left alone, as on Android.
///
/// A found message is always kept in the list. The notification follows the rules of message notifications (Android
/// 1.0.17): none for an account whose notifications are off on this device, none for an account that is not the open one
/// when notifications come from one account only, and none for a chat of the secret folder, whose name would show on the
/// lock screen.
final class ChitgramKeywordWatch {
    private var disposable: Disposable?

    init(context: AccountContext) {
        let accountPeerId = context.account.peerId
        let accountId = context.account.id
        let sharedContext = context.sharedContext
        self.disposable = (context.account.stateManager.chitgramIncomingMessages
        |> deliverOnMainQueue).startStrict(next: { messages in
            let keywords = ChitgramKeywords.shared
            guard keywords.isEnabled, !keywords.words.isEmpty else {
                return
            }
            var requests: [UNNotificationRequest] = []
            for message in messages {
                let peerId = message.id.peerId
                guard message.flags.contains(.Incoming), peerId != accountPeerId, peerId.namespace != Namespaces.Peer.SecretChat else {
                    continue
                }
                guard let word = keywords.match(message.text) else {
                    continue
                }
                let chatTitle = message.peers[peerId].flatMap { EnginePeer($0).compactDisplayTitle } ?? ""
                keywords.record(word: word, text: message.text, chatTitle: chatTitle, date: message.timestamp)
                if SecretVaultManager.shared.isVaulted(peerId) {
                    continue
                }

                let content = UNMutableNotificationContent()
                content.title = "\(chatTitle) · «\(word)»"
                content.body = message.text
                content.sound = .default
                let identifier = "chitgram.keyword.\(accountPeerId.toInt64()).\(peerId.toInt64()).\(message.id.id)"
                requests.append(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
            }
            if requests.isEmpty || !ChitgramAccountNotifications.isEnabled(userId: accountPeerId.id._internalGetInt64Value()) {
                return
            }
            let notifications = requests
            let fromAllAccounts = sharedContext.currentInAppNotificationSettings.with { $0 }.displayNotificationsFromAllAccounts
            let _ = (sharedContext.activeAccountContexts
            |> take(1)
            |> deliverOnMainQueue).startStandalone(next: { activeAccounts in
                if !fromAllAccounts && activeAccounts.primary?.account.id != accountId {
                    return
                }
                for request in notifications {
                    UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
                }
            })
        })
    }

    deinit {
        self.disposable?.dispose()
    }
}
