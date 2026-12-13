import Foundation
import Display
import TelegramCore
import AccountContext
import ChitgramCore

/// Chitgram (Android `AvatarOpensProfile`): whether a tap on this row's avatar opens the chat's profile. Never while
/// the list is being edited; a story ring and a community keep their own tap (the caller checks the ring).
func chitgramAvatarOpensProfile(item: ChatListItem) -> Bool {
    guard ChitgramChatListOptions.avatarOpensProfile, !item.editing else {
        return false
    }
    guard case let .peer(peerData) = item.content, let peer = peerData.peer.peer else {
        return false
    }
    if case .community = peer {
        return false
    }
    return true
}

/// Opens the profile over the current screen, as opening it from the chat header does.
func chitgramOpenProfile(context: AccountContext, peer: EnginePeer) {
    guard let controller = context.sharedContext.makePeerInfoController(context: context, updatedPresentationData: nil, peer: peer, mode: .generic, avatarInitiallyExpanded: false, fromChat: false, requestsContext: nil) else {
        return
    }
    (context.sharedContext.mainWindow?.viewController as? NavigationController)?.pushViewController(controller)
}

/// Chitgram "Olov seriyasi" (Android `Streaks.decorateTime`): the row's time with the chat's streak in front of it
/// ("🔥12  14:05"), in the chat list itself (not in Saved Messages' list or a forum's topics). Memory only.
func chitgramStreakDateText(_ dateText: String, item: ChatListItem) -> String {
    guard case .chatList = item.chatListLocation, case let .peer(peerData) = item.content else {
        return dateText
    }
    let peerId = peerData.peer.peerId
    if peerId.namespace != Namespaces.Peer.CloudUser {
        return dateText
    }
    return ChitgramStreakTable.shared.decorate(time: dateText, accountId: item.context.account.peerId.id._internalGetInt64Value(), peerId: peerId.id._internalGetInt64Value())
}

let chitgramStreaksDidChangeNotification = ChitgramStreakTable.didChangeNotification

extension ChatListItemNode {
    /// The streaks changed: a private chat's row lays itself out again, as it does for a presence change.
    @objc func chitgramStreaksChanged() {
        guard let layoutParams = self.layoutParams, case .chatList = layoutParams.0.chatListLocation, case let .peer(peerData) = layoutParams.0.content, peerData.peer.peerId.namespace == Namespaces.Peer.CloudUser else {
            return
        }
        let (_, apply) = self.asyncLayout()(layoutParams.0, layoutParams.6, layoutParams.1, layoutParams.2, layoutParams.3, layoutParams.4, layoutParams.5)
        let _ = apply(false, false)
    }
}
