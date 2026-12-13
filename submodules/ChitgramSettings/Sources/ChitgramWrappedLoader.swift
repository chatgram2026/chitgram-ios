import Foundation
import SwiftSignalKit
import TelegramCore
import AccountContext
import NovagramChatLock
import NovagramSecretVault

/// Counts one account's year for the recap, with ordinary Telegram requests only (Android 1.0.18
/// `wrapped/WrappedLoader.kt`).
///
///  1. Census, no requests: the chat list as it is loaded now gives the number of people, groups and channels.
///  2. Candidates: the `maxPrivate` most recent private chats with real people and the `maxGroups` most recent groups
///     that have a message in the year.
///  3. Per private chat, all messages since 1 January (`chitgramWrappedCount(.total)`). When the answer does not tell,
///     the partner's messages are counted with a search instead and added to the user's own.
///  4. Per chat, the user's own messages (`chitgramWrappedCount(.mine)`).
///
/// One request at a time, `pace` apart. FLOOD_WAIT is obeyed once per request; a second or a long one ends the count
/// with what there is. A request that fails or gets no answer only loses its own chat. Everything here runs on the
/// main queue; `cancel()` drops the running request and nothing is reported after it.
final class ChitgramWrappedLoader {
    private static let unknown = -1
    private static let maxPrivate = 20
    private static let maxGroups = 10
    /// Between an answer and the next request.
    private static let pace: Double = 0.38
    private static let requestTimeout: Double = 12.0
    private static let maxFloodWait = 60
    private static let maxFailuresInRow = 3
    /// Waiting for the chat list after a cold start.
    private static let chatListWait: Double = 8.0
    private static let chatListCount = 2000

    private final class Chat {
        let peerId: EnginePeer.Id
        let name: String
        let isGroup: Bool
        let lastDate: Int32
        var total = ChitgramWrappedLoader.unknown
        var mine = ChitgramWrappedLoader.unknown
        var theirs = ChitgramWrappedLoader.unknown

        init(peerId: EnginePeer.Id, name: String, isGroup: Bool, lastDate: Int32) {
            self.peerId = peerId
            self.name = name
            self.isGroup = isGroup
            self.lastDate = lastDate
        }
    }

    private final class Step {
        let chat: Chat
        let kind: ChitgramWrappedCountKind
        var retried = false

        init(chat: Chat, kind: ChitgramWrappedCountKind) {
            self.chat = chat
            self.kind = kind
        }
    }

    private let context: AccountContext
    private let year: Int
    private let rangeStart: Int32
    private let progress: (Int, Int) -> Void
    private let loaded: (ChitgramWrappedStats?) -> Void

    private var chats: [Chat] = []
    private var steps: [Step] = []
    private var people = 0
    private var groups = 0
    private var channels = 0

    private var started = false
    private var cancelled = false
    private var finished = false
    private var done = 0
    private var failuresInRow = 0

    private let chatListDisposable = MetaDisposable()
    private let requestDisposable = MetaDisposable()
    /// The request in the air, and a ticket that a late answer, a dropped request's or a stale timer's, no longer has.
    private var running: Step?
    private var ticket = 0

    /// `progress(done, total)` and `loaded(stats)` come on the main queue; stats is nil when there were chats to
    /// count and none of them could be counted.
    init(context: AccountContext, year: Int, progress: @escaping (Int, Int) -> Void, loaded: @escaping (ChitgramWrappedStats?) -> Void) {
        self.context = context
        self.year = year
        self.rangeStart = ChitgramWrappedData.rangeStart(year)
        self.progress = progress
        self.loaded = loaded
    }

    deinit {
        self.chatListDisposable.dispose()
        self.requestDisposable.dispose()
    }

    func start() {
        if self.started {
            return
        }
        self.started = true
        self.progress(0, 0)
        // Right after a cold start the chat list is not there yet: an empty census would say "no chats".
        let wait = ChitgramWrappedLoader.chatListWait
        self.chatListDisposable.set((self.context.engine.messages.chatList(group: .root, count: ChitgramWrappedLoader.chatListCount)
        |> filter { list in
            return !list.isLoading
        }
        |> take(1)
        |> map { list -> EngineChatList? in
            return list
        }
        |> timeout(wait, queue: Queue.mainQueue(), alternate: Signal<EngineChatList?, NoError>.single(nil))
        |> deliverOnMainQueue).startStrict(next: { [weak self] list in
            self?.begin(list)
        }))
    }

    func cancel() {
        if self.cancelled {
            return
        }
        self.cancelled = true
        self.chatListDisposable.dispose()
        self.cancelRunning()
        self.steps.removeAll()
    }

    // MARK: Census

    private func begin(_ list: EngineChatList?) {
        if self.cancelled || self.finished {
            return
        }
        if let list {
            self.census(list)
        }
        for chat in self.chats {
            if !chat.isGroup {
                self.steps.append(Step(chat: chat, kind: .total))
            }
            self.steps.append(Step(chat: chat, kind: .mine))
        }
        self.progress(0, self.steps.count)
        self.next()
    }

    private func census(_ list: EngineChatList) {
        let accountPeerId = self.context.account.peerId
        let serviceUserIds: Set<Int64> = [777000, 42777, 489000, 708513, 1271266957, 2666000, 136817688]
        let pincodes = ChatPincodeManager.shared
        let vault = SecretVaultManager.shared
        var privates: [Chat] = []
        var groupChats: [Chat] = []
        for item in list.items {
            guard case let .chatList(peerId) = item.id, let peer = item.renderedPeer.peer else {
                continue
            }
            let lastDate = item.messages.map { $0.timestamp }.max() ?? 0
            let inRange = lastDate >= self.rangeStart
            // A chat hidden in the secret folder or locked with a code is counted, but its name never gets on a card.
            let isHidden: () -> Bool = {
                return vault.isVaulted(peerId) || pincodes.isLocked(peerId)
            }
            switch peer {
            case let .user(user):
                let id = user.id.id._internalGetInt64Value()
                if peerId == accountPeerId || peer.isDeleted || user.botInfo != nil || user.flags.contains(.isSupport) || serviceUserIds.contains(id) || id / 1000 == 333 {
                    continue
                }
                self.people += 1
                if inRange && !isHidden() {
                    privates.append(Chat(peerId: peerId, name: user.firstName ?? "", isGroup: false, lastDate: lastDate))
                }
            case let .legacyGroup(group):
                if group.membership != .Member {
                    continue
                }
                self.groups += 1
                if inRange && !isHidden() {
                    groupChats.append(Chat(peerId: peerId, name: group.title, isGroup: true, lastDate: lastDate))
                }
            case let .channel(channel):
                if channel.participationStatus != .member || peer.isMonoForum {
                    continue
                }
                if case .broadcast = channel.info {
                    self.channels += 1
                    continue
                }
                self.groups += 1
                if inRange && !isHidden() {
                    groupChats.append(Chat(peerId: peerId, name: channel.title, isGroup: true, lastDate: lastDate))
                }
            case .secretChat, .community:
                continue
            }
        }
        privates.sort { $0.lastDate > $1.lastDate }
        groupChats.sort { $0.lastDate > $1.lastDate }
        self.chats.append(contentsOf: privates.prefix(ChitgramWrappedLoader.maxPrivate))
        self.chats.append(contentsOf: groupChats.prefix(ChitgramWrappedLoader.maxGroups))
    }

    // MARK: Requests

    private func next() {
        if self.cancelled || self.finished || self.running != nil {
            return
        }
        if self.steps.isEmpty {
            self.finish()
            return
        }
        let step = self.steps.removeFirst()
        self.ticket += 1
        let ticket = self.ticket
        self.running = step
        self.requestDisposable.set((chitgramWrappedCount(account: self.context.account, peerId: step.chat.peerId, kind: step.kind, since: self.rangeStart)
        |> deliverOnMainQueue).startStrict(next: { [weak self] result in
            self?.onAnswer(ticket: ticket, step: step, result: result)
        }))
        Queue.mainQueue().after(ChitgramWrappedLoader.requestTimeout, { [weak self] in
            guard let self, !self.cancelled, !self.finished, self.ticket == ticket, self.running === step else {
                return
            }
            // No answer in time (no network, most likely): drop the request and go on with the next chat.
            self.cancelRunning()
            self.failuresInRow += 1
            self.stepFinished()
        })
    }

    private func onAnswer(ticket: Int, step: Step, result: ChitgramWrappedCountResult) {
        if self.cancelled || self.finished || ticket != self.ticket || self.running !== step {
            return
        }
        self.running = nil
        switch result {
        case let .failed(text):
            let wait = ChitgramWrappedLoader.floodWait(text)
            if wait > 0 {
                if !step.retried && wait <= ChitgramWrappedLoader.maxFloodWait {
                    step.retried = true
                    self.steps.insert(step, at: 0)       // the same request once more after the wait
                    self.ticket += 1
                    let resume = self.ticket
                    Queue.mainQueue().after(Double(wait) + ChitgramWrappedLoader.pace, { [weak self] in
                        guard let self, self.ticket == resume else {
                            return
                        }
                        self.next()
                    })
                } else {
                    // Told to wait a second time, or for long: stop asking and show what is counted.
                    self.steps.removeAll()
                    self.finish()
                }
                return
            }
            self.failuresInRow += 1
        case let .count(value):
            self.failuresInRow = 0
            self.read(step, value)
        }
        self.stepFinished()
    }

    private func read(_ step: Step, _ value: Int) {
        let chat = step.chat
        switch step.kind {
        case .total:
            if value > 0 {
                chat.total = value
            } else {
                // The answer does not say (every candidate has a message in the range, so 0 is not an answer):
                // count the partner's side with a search; build() adds it to the user's own.
                self.steps.insert(Step(chat: chat, kind: .theirs), at: 0)
            }
        case .mine:
            chat.mine = value
        case .theirs:
            chat.theirs = value
        }
    }

    /// Seconds Telegram asks to wait, 0 when the error is not a flood limit.
    private static func floodWait(_ text: String) -> Int {
        if text.hasPrefix("FLOOD_WAIT_") || text.hasPrefix("FLOOD_PREMIUM_WAIT_") {
            let tail = text.split(separator: "_").last.map(String.init) ?? ""
            return max(Int(tail) ?? 5, 1)
        }
        return 0
    }

    private func cancelRunning() {
        self.requestDisposable.set(nil)
        self.running = nil
        self.ticket += 1   // whatever still arrives for the dropped request is ignored
    }

    private func stepFinished() {
        if self.cancelled || self.finished {
            return
        }
        self.done += 1
        self.progress(self.done, self.done + self.steps.count)
        if self.failuresInRow >= ChitgramWrappedLoader.maxFailuresInRow {
            // No network, logged out, …: asking for the rest would only make the person wait.
            self.steps.removeAll()
            self.finish()
            return
        }
        self.ticket += 1
        let resume = self.ticket
        Queue.mainQueue().after(ChitgramWrappedLoader.pace, { [weak self] in
            guard let self, self.ticket == resume else {
                return
            }
            self.next()
        })
    }

    private func finish() {
        if self.cancelled || self.finished {
            return
        }
        self.finished = true
        self.loaded(self.build())
    }

    // MARK: Result

    private func build() -> ChitgramWrappedStats? {
        let unknown = ChitgramWrappedLoader.unknown
        var counted = 0
        var mineCounted = 0
        var mineSum = 0
        var exchangedSum = 0
        var friends: [ChitgramWrappedPeer] = []
        var topGroup: ChitgramWrappedPeer?
        for chat in self.chats {
            if chat.total == unknown && chat.mine != unknown && chat.theirs != unknown {
                chat.total = chat.mine + chat.theirs
            }
            if chat.total == unknown && chat.mine == unknown {
                continue
            }
            counted += 1
            if chat.mine != unknown {
                mineCounted += 1
                mineSum += chat.mine
            }
            if chat.isGroup {
                if chat.mine > 0 {
                    exchangedSum += chat.mine
                    if topGroup == nil || chat.mine > (topGroup?.mine ?? 0) {
                        topGroup = ChitgramWrappedPeer(id: chat.peerId.toInt64(), name: chat.name, total: chat.mine, mine: chat.mine)
                    }
                }
            } else {
                // unknown is below zero, so this is whichever of the two is known (the user's own is a lower bound).
                let both = max(chat.total, chat.mine)
                if both > 0 {
                    exchangedSum += both
                    friends.append(ChitgramWrappedPeer(id: chat.peerId.toInt64(), name: chat.name, total: both, mine: max(chat.mine, 0)))
                }
            }
        }
        if !self.chats.isEmpty && counted == 0 {
            return nil
        }
        friends.sort { $0.total > $1.total }
        return ChitgramWrappedStats(
            year: self.year,
            people: self.people,
            groups: self.groups,
            channels: self.channels,
            mine: mineSum,
            exchanged: exchangedSum,
            // "Mine" is missing for most chats: the cards speak of messages exchanged instead of written.
            useExchanged: mineCounted * 2 < counted,
            friends: Array(friends.prefix(ChitgramWrappedData.topFriends)),
            topGroup: topGroup,
            savedAt: Date().timeIntervalSince1970
        )
    }
}
