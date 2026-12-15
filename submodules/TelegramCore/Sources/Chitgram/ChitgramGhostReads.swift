import Foundation
import Postbox
import SwiftSignalKit
import MtProtoKit
import ChitgramCore
internal import TelegramApi

// MARK: - What ghost mode read without telling the server (Android `GhostRead`)

// Ghost mode hides a read by not sending `messages.readHistory`, so the server goes on believing the chat is unread: it
// comes back as unread on the account's other devices and after a new login. Every read held back is remembered here,
// per account and chat, as the highest message id read on this device, and is sent when reads are allowed again. A mark
// is forgotten only when the server has the read (Android 1.0.17): without network, or with the app closed in between,
// it waits for the next launch.

enum ChitgramGhostReads {
    private static let lock = NSLock()

    private static func key(_ accountPeerId: PeerId) -> String {
        return "chitgram_ghost_reads_\(accountPeerId.id._internalGetInt64Value())"
    }

    /// Chat id → message id. Callers hold the lock.
    private static func load(_ accountPeerId: PeerId) -> [String: Int] {
        return (ChitgramPreferences.shared.userDefaults.dictionary(forKey: self.key(accountPeerId)) as? [String: Int]) ?? [:]
    }

    private static func save(_ marks: [String: Int], _ accountPeerId: PeerId) {
        if marks.isEmpty {
            ChitgramPreferences.shared.userDefaults.removeObject(forKey: self.key(accountPeerId))
        } else {
            ChitgramPreferences.shared.userDefaults.set(marks, forKey: self.key(accountPeerId))
        }
    }

    /// The chat is read up to `maxId` on this device and the server was not told.
    static func record(accountPeerId: PeerId, peerId: PeerId, maxId: Int32) {
        if maxId <= 0 {
            return
        }
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        let chat = "\(peerId.toInt64())"
        var marks = self.load(accountPeerId)
        if let mark = marks[chat], mark >= Int(maxId) {
            return
        }
        marks[chat] = Int(maxId)
        self.save(marks, accountPeerId)
    }

    /// The reads the server does not know of.
    static func pending(accountPeerId: PeerId) -> [(peerId: PeerId, maxId: Int32)] {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        return self.load(accountPeerId).compactMap { chat, maxId -> (peerId: PeerId, maxId: Int32)? in
            guard let id = Int64(chat) else {
                return nil
            }
            return (PeerId(id), Int32(clamping: maxId))
        }
    }

    /// The server has the read up to `maxId`, or will never take it. A chat read further meanwhile keeps its mark.
    static func sent(accountPeerId: PeerId, peerId: PeerId, maxId: Int32) {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        let chat = "\(peerId.toInt64())"
        var marks = self.load(accountPeerId)
        guard let mark = marks[chat], mark <= Int(maxId) else {
            return
        }
        marks.removeValue(forKey: chat)
        self.save(marks, accountPeerId)
    }
}

/// Sends the reads ghost mode held back, one chat after another. Does nothing while reads are hidden.
public func chitgramFlushGhostReads(account: Account) -> Signal<Never, NoError> {
    return Signal { subscriber in
        if isNovagramGhostModeActive {
            subscriber.putCompletion()
            return EmptyDisposable
        }
        var marks = ChitgramGhostReads.pending(accountPeerId: account.peerId)
        let disposable = MetaDisposable()
        func sendNext() {
            guard let mark = marks.popLast() else {
                subscriber.putCompletion()
                return
            }
            disposable.set(chitgramSendGhostRead(account: account, peerId: mark.peerId, maxId: mark.maxId).start(completed: {
                sendNext()
            }))
        }
        sendNext()
        return disposable
    }
}

private func chitgramSendGhostRead(account: Account, peerId: PeerId, maxId: Int32) -> Signal<Never, NoError> {
    return account.postbox.transaction { transaction -> Peer? in
        return transaction.getPeer(peerId)
    }
    |> mapToSignal { peer -> Signal<Never, NoError> in
        guard let peer else {
            // The chat is not known here yet (right after a login): its mark waits.
            return .complete()
        }
        // Whether the mark is settled.
        let request: Signal<Bool, NoError>
        if let inputChannel = apiInputChannel(peer) {
            request = account.network.request(Api.functions.channels.readHistory(channel: inputChannel, maxId: maxId))
            |> map { _ -> Bool in
                return true
            }
            |> `catch` { error -> Signal<Bool, NoError> in
                return .single(chitgramGhostReadIsRefused(error))
            }
        } else if let inputPeer = apiInputPeer(peer) {
            request = account.network.request(Api.functions.messages.readHistory(peer: inputPeer, maxId: maxId))
            |> map { result -> Bool in
                switch result {
                case let .affectedMessages(affectedMessagesData):
                    account.stateManager.addUpdateGroups([.updatePts(pts: affectedMessagesData.pts, ptsCount: affectedMessagesData.ptsCount)])
                }
                return true
            }
            |> `catch` { error -> Signal<Bool, NoError> in
                return .single(chitgramGhostReadIsRefused(error))
            }
        } else {
            request = .single(true)
        }
        return request
        |> mapToSignal { settled -> Signal<Never, NoError> in
            if settled {
                ChitgramGhostReads.sent(accountPeerId: account.peerId, peerId: peerId, maxId: maxId)
            }
            return .complete()
        }
    }
}

/// A refusal that will not change on another try (a chat left or gone); anything else keeps the mark.
private func chitgramGhostReadIsRefused(_ error: MTRpcError) -> Bool {
    return error.errorCode == 400 || error.errorCode == 403 || error.errorCode == 406
}
