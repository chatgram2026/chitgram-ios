import Foundation
import Postbox
import SwiftSignalKit
import MtProtoKit
internal import TelegramApi

// MARK: - "Yil yakunlari" (Android 1.0.18 `org.fenixuz.wrapped.WrappedLoader`)

// The two ordinary Telegram requests the year recap counts with, one chat at a time; the pacing and the sums are
// ChitgramSettings'. Nothing is stored here.

public enum ChitgramWrappedCountKind {
    /// All messages of the chat since the date: `messages.getHistory(offset_date, limit 1)` and the slice's
    /// `offset_id_offset`, the number of messages newer than that point.
    case total
    /// The user's own messages since the date: `messages.search(from_id = self, min_date, limit 1)` and its count.
    case mine
    /// The other person's, the same way (when `total` gets no answer).
    case theirs
}

public enum ChitgramWrappedCountResult {
    /// The number; for `total` 0 means the answer did not tell (every counted chat has a message since the date).
    case count(Int)
    /// The server's error text (`FLOOD_WAIT_30`, …).
    case failed(String)
}

public func chitgramWrappedCount(account: Account, peerId: EnginePeer.Id, kind: ChitgramWrappedCountKind, since: Int32) -> Signal<ChitgramWrappedCountResult, NoError> {
    return chitgramInputPeer(account: account, peerId: peerId)
    |> mapToSignal { inputPeer -> Signal<ChitgramWrappedCountResult, NoError> in
        guard let inputPeer else {
            return .single(.failed("PEER_NOT_FOUND"))
        }
        let request: Signal<Api.messages.Messages, MTRpcError>
        switch kind {
        case .total:
            request = account.network.request(Api.functions.messages.getHistory(peer: inputPeer, offsetId: 0, offsetDate: since, addOffset: 0, limit: 1, maxId: 0, minId: 0, hash: 0), automaticFloodWait: false)
        case .mine, .theirs:
            // An empty query without from_id is refused by the server, which is why `total` is not a search.
            let fromId: Api.InputPeer
            if case .mine = kind {
                fromId = .inputPeerSelf
            } else {
                fromId = inputPeer
            }
            request = account.network.request(Api.functions.messages.search(flags: 1 << 0, peer: inputPeer, q: "", fromId: fromId, savedPeerId: nil, savedReaction: nil, topMsgId: nil, filter: .inputMessagesFilterEmpty, minDate: since, maxDate: 0, offsetId: 0, addOffset: 0, limit: 1, maxId: 0, minId: 0, hash: 0), automaticFloodWait: false)
        }
        return request
        |> map { result -> ChitgramWrappedCountResult in
            var apiMessages: [Api.Message] = []
            var isSlice = false
            var count: Int32 = 0
            var offsetIdOffset: Int32?
            switch result {
            case let .messages(messagesData):
                apiMessages = messagesData.messages
            case let .messagesSlice(messagesSliceData):
                apiMessages = messagesSliceData.messages
                isSlice = true
                count = messagesSliceData.count
                offsetIdOffset = messagesSliceData.offsetIdOffset
            case let .channelMessages(channelMessagesData):
                apiMessages = channelMessagesData.messages
                isSlice = true
                count = channelMessagesData.count
                offsetIdOffset = channelMessagesData.offsetIdOffset
            case .messagesNotModified:
                return .failed("NOT_MODIFIED")
            }
            switch kind {
            case .total:
                if isSlice {
                    guard let offsetIdOffset else {
                        return .count(0)
                    }
                    return .count(Int(min(max(offsetIdOffset, 0), max(count, 0))))
                }
                // A plain answer is the whole (short) list: count what is since the date.
                var inRange = 0
                for apiMessage in apiMessages {
                    switch apiMessage {
                    case let .message(messageData):
                        if messageData.date >= since {
                            inRange += 1
                        }
                    case let .messageService(messageServiceData):
                        if messageServiceData.date >= since {
                            inRange += 1
                        }
                    case .messageEmpty:
                        break
                    }
                }
                return .count(inRange)
            case .mine, .theirs:
                return .count(isSlice ? Int(max(count, 0)) : apiMessages.count)
            }
        }
        |> `catch` { error -> Signal<ChitgramWrappedCountResult, NoError> in
            let text: String = error.errorDescription ?? ""
            if error.errorCode == 420 && !text.hasPrefix("FLOOD_") {
                return .single(.failed("FLOOD_WAIT_5"))
            }
            return .single(.failed(text.isEmpty ? "UNKNOWN" : text))
        }
    }
}
