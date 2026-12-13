import Foundation
import Postbox
import SwiftSignalKit
import MtProtoKit
internal import TelegramApi

// MARK: - "Olov seriyasi" (Android 1.0.18 `org.fenixuz.streak.Streaks`)

// What the streaks of private chats are counted from: the chat's newest messages in this phone's storage (live), and a
// page of its history from the server (the check that repairs what was missed). The counting is ChitgramEngine's.

/// One message of a private chat as the streaks count it: its id, its date and who wrote it (`writer`: 1 this account,
/// 2 the other person, 0 not writing, such as a call or a service line).
public struct ChitgramStreakMessage: Equatable {
    public let id: Int32
    public let date: Int32
    public let writer: Int

    public init(id: Int32, date: Int32, writer: Int) {
        self.id = id
        self.date = date
        self.writer = writer
    }
}

/// One page of a chat's history from the server.
public struct ChitgramStreakPage {
    /// The page's real messages (not the empty ones).
    public let messages: [ChitgramStreakMessage]
    /// How many entries the server sent, empty ones too.
    public let fetched: Int
    /// A slice says how many messages there are in all (`count`); a plain answer is the whole history.
    public let isSlice: Bool
    public let count: Int32
}

public enum ChitgramStreakPageResult {
    case page(ChitgramStreakPage)
    /// The server's error text (`FLOOD_WAIT_30`, …).
    case failed(String)
}

/// The messages of a private chat in this phone's storage that are newer than `afterId` and not older than `minDate`,
/// newest first, at most `limit` of them. Messages still being sent are not among them: they count once the server
/// has taken them, as on Android.
public func chitgramStreakLocalMessages(account: Account, peerId: EnginePeer.Id, afterId: Int32, minDate: Int32, limit: Int) -> Signal<[ChitgramStreakMessage], NoError> {
    return account.postbox.transaction { transaction -> [ChitgramStreakMessage] in
        var result: [ChitgramStreakMessage] = []
        // `scanTopMessages` goes on to its next batch after a `false`, so the end is kept here.
        var done = false
        transaction.scanTopMessages(peerId: peerId, namespace: Namespaces.Message.Cloud, limit: limit, { message in
            if done {
                return false
            }
            if message.id.id <= afterId || message.timestamp < minDate {
                done = true
                return false
            }
            let writer: Int
            if message.media.contains(where: { $0 is TelegramMediaAction }) {
                writer = 0
            } else if message.flags.contains(.Incoming) {
                writer = 2
            } else {
                writer = 1
            }
            result.append(ChitgramStreakMessage(id: message.id.id, date: message.timestamp, writer: writer))
            return true
        })
        return result
    }
}

/// A page of a private chat's history from the server, `limit` messages older than `offsetId` (0: the newest),
/// Android's `messages.getHistory` request.
public func chitgramStreakHistoryPage(account: Account, peerId: EnginePeer.Id, offsetId: Int32, limit: Int32) -> Signal<ChitgramStreakPageResult, NoError> {
    return chitgramInputPeer(account: account, peerId: peerId)
    |> mapToSignal { inputPeer -> Signal<ChitgramStreakPageResult, NoError> in
        guard let inputPeer else {
            return .single(.failed("PEER_NOT_FOUND"))
        }
        return account.network.request(Api.functions.messages.getHistory(peer: inputPeer, offsetId: offsetId, offsetDate: 0, addOffset: 0, limit: limit, maxId: 0, minId: 0, hash: 0))
        |> map { result -> ChitgramStreakPageResult in
            let apiMessages: [Api.Message]
            var isSlice = false
            var count: Int32 = 0
            switch result {
            case let .messages(messagesData):
                apiMessages = messagesData.messages
            case let .messagesSlice(messagesSliceData):
                apiMessages = messagesSliceData.messages
                isSlice = true
                count = messagesSliceData.count
            case let .channelMessages(channelMessagesData):
                apiMessages = channelMessagesData.messages
                isSlice = true
                count = channelMessagesData.count
            case .messagesNotModified:
                return .failed("NOT_MODIFIED")
            }
            var messages: [ChitgramStreakMessage] = []
            for apiMessage in apiMessages {
                switch apiMessage {
                case let .message(messageData):
                    if messageData.id > 0 {
                        // out: flags.1
                        messages.append(ChitgramStreakMessage(id: messageData.id, date: messageData.date, writer: (messageData.flags & (1 << 1)) != 0 ? 1 : 2))
                    }
                case let .messageService(messageServiceData):
                    if messageServiceData.id > 0 {
                        messages.append(ChitgramStreakMessage(id: messageServiceData.id, date: messageServiceData.date, writer: 0))
                    }
                case .messageEmpty:
                    break
                }
            }
            return .page(ChitgramStreakPage(messages: messages, fetched: apiMessages.count, isSlice: isSlice, count: count))
        }
        |> `catch` { error -> Signal<ChitgramStreakPageResult, NoError> in
            return .single(.failed(error.errorDescription ?? "UNKNOWN"))
        }
    }
}
