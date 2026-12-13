import Foundation
import UIKit
import SwiftSignalKit
import TelegramCore
import AccountContext
import ChitgramCore

/// "Olov seriyasi" for one signed-in account (Android 1.0.18 `org.fenixuz.streak.Streaks`, whose header comment is the
/// specification): for how many days in a row both people of a private chat have written to each other.
///
/// Rules, as on Android
/// - Only private chats with real people: no bots, not Saved Messages, no deleted accounts, not 777000 and the other
///   service accounts, no secret chats.
/// - A day counts for a chat when each side sent at least one message on it (the phone's local calendar day). Service
///   messages (calls, "joined Telegram", a pin…) are not writing.
/// - The streak is the number of counted days in a row that ends today or yesterday: an unfinished today breaks
///   nothing, a missed yesterday puts the fire out. Shown from 2 days (`ChitgramStreakTable.minShown`).
///
/// How it is kept (no server of ours: each phone counts from its own history)
/// - In memory, chat → `State`, read once from `chitgram_streaks_<user id>` and written back a moment after it
///   changes; everything runs on `queue`.
/// - Live: the chat list's newest messages. When a private chat's top message is newer than the newest one counted,
///   the new messages are read from this phone's storage (`chitgramStreakLocalMessages`), which also brings in what came
///   while the app was closed. Android listens to the new-message events for the same.
/// - Repair: 8 s after the app comes to the screen the 15 most recent private chats are looked at, and a chat is read
///   from the server (`messages.getHistory`, 100 messages, at most 3 pages) when it was never read, was not read today
///   yet, or its last message is one not counted. The streak is then counted again from the messages and replaces the
///   remembered one. One request at a time, 400 ms apart, never in the background.
/// - The chat list only reads `ChitgramStreakTable`, a ready-made table.
final class ChitgramStreaks {
    private static let mine = 1
    private static let theirs = 2
    private static let both = 3

    private static let maxChats = 15
    private static let pageSize: Int32 = 100
    private static let maxPages = 3
    /// The least time between two history requests.
    private static let pace: Double = 0.4
    /// The check starts this long after the app comes to the screen: the app is busy with its own start until then.
    private static let firstDelay: Double = 8.0
    /// The chat list may still be loading then: looked at again after this, a few times.
    private static let chatsRetryDelay: Double = 4.0
    private static let chatsRetries = 5
    /// One chat is read from the server at most this often, whatever the reason.
    private static let chatRetry: Double = 10.0 * 60.0
    /// A request without an answer for this long is given up (no network).
    private static let requestTimeout: Double = 90.0
    /// A flood wait longer than this ends the whole check instead of holding it.
    private static let maxFloodWait = 60
    private static let saveDelay: Double = 2.0
    /// A chat with nothing newer than this many days is dropped from storage.
    private static let keepDays = 14
    /// How many stored messages of a chat are read at most for one change of the chat list.
    private static let liveLimit = 200
    /// How many chats of the chat list are watched.
    private static let chatListCount = 100

    private static let serviceUserIds: Set<Int64> = [777000, 42777, 489000, 708513, 1271266957, 2666000, 136817688]

    /// What is remembered about one chat.
    private final class State {
        /// The last day on which both sides wrote (local day number), 0 = none.
        var lastDay = 0
        /// The length of the row of such days that ends on `lastDay`.
        var count = 0
        /// The day being collected and who has written on it so far (`mine`, `theirs`).
        var day = 0
        var flags = 0
        /// The day this chat was last counted again from the server's history, 0 = never.
        var seedDay = 0
        /// The newest message id of this chat that has been taken into account.
        var topId: Int32 = 0
    }

    /// One chat being read from the server.
    private final class Job {
        let peerId: EnginePeer.Id
        let topMessage: Int32
        let date: Int32
        /// local day → who wrote on it, from the pages read so far.
        var days: [Int: Int] = [:]
        var pages = 0
        var fetched = 0
        var minId: Int32 = 0
        var newestId: Int32 = 0
        var oldestDay = Int.max
        /// The whole history has been read.
        var exhausted = false
        var retried = false
        /// The outcome of `evaluate`: the streak ends on `start` (0 = there is none) and is `length` days long.
        var start = 0
        var length = 0
        /// The pages read do not reach the day the streak began on (or cannot tell whether there is one).
        var open = false

        init(peerId: EnginePeer.Id, topMessage: Int32, date: Int32) {
            self.peerId = peerId
            self.topMessage = topMessage
            self.date = date
        }
    }

    /// A private chat of the chat list as the streaks see it.
    private struct ChatInfo: Equatable {
        let peerId: EnginePeer.Id
        let topId: Int32
        let date: Int32
    }

    private let queue = Queue(name: "chitgramStreaks")
    private let account: Account
    private let userId: Int64
    private let storageKey: String

    // ---- `queue` only ----
    private var states: [Int64: State] = [:]
    private var dirty = false
    private var saveScheduled = false
    private var chats: [ChatInfo] = []
    private var chatsLoaded = false
    private var liveReading = Set<Int64>()
    private var liveAgain = Set<Int64>()
    private var jobs: [Job] = []
    private var current: Job?
    private var generation = 0
    private var nextRequestAt: Double = 0.0
    private var pumpScheduled = false
    private var nextTry: [Int64: Double] = [:]
    private var passToken = 0
    private var foreground = true
    private var enabled = true

    private var chatListDisposable: Disposable?
    private let requestDisposable = MetaDisposable()
    private var observers: [NSObjectProtocol] = []

    init(context: AccountContext) {
        self.account = context.account
        let accountPeerId = context.account.peerId
        let userId = accountPeerId.id._internalGetInt64Value()
        self.userId = userId
        self.storageKey = "chitgram_streaks_\(userId)"

        self.queue.async { [weak self] in
            guard let self else {
                return
            }
            self.enabled = ChitgramStreakTable.isEnabled
            self.load()
        }

        let serviceUserIds = ChitgramStreaks.serviceUserIds
        self.chatListDisposable = (context.engine.messages.chatList(group: .root, count: ChitgramStreaks.chatListCount)
        |> map { list -> [ChatInfo] in
            var result: [ChatInfo] = []
            for item in list.items {
                guard case let .chatList(peerId) = item.id, peerId.namespace == Namespaces.Peer.CloudUser, peerId != accountPeerId else {
                    continue
                }
                guard let peer = item.renderedPeer.peer, case let .user(user) = peer else {
                    continue
                }
                let id = user.id.id._internalGetInt64Value()
                if user.botInfo != nil || user.flags.contains(.isSupport) || peer.isDeleted || serviceUserIds.contains(id) || id / 1000 == 333 {
                    continue
                }
                let cloudMessages = item.messages.filter { $0.id.namespace == Namespaces.Message.Cloud }
                guard let topId = cloudMessages.map({ $0.id.id }).max(), let date = cloudMessages.map({ $0.timestamp }).max() else {
                    continue
                }
                result.append(ChatInfo(peerId: peerId, topId: topId, date: date))
            }
            return result
        }
        |> distinctUntilChanged
        |> deliverOn(self.queue)).startStrict(next: { [weak self] chats in
            self?.onChats(chats)
        })

        let center = NotificationCenter.default
        self.observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main, using: { [weak self] _ in
            guard let self else {
                return
            }
            self.queue.async {
                self.foreground = true
                self.schedulePass(ChitgramStreaks.firstDelay)
            }
        }))
        self.observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main, using: { [weak self] _ in
            guard let self else {
                return
            }
            self.queue.async {
                self.foreground = false
                self.passToken += 1
                self.jobs.removeAll()
            }
        }))
        self.observers.append(center.addObserver(forName: ChitgramPreferences.didChangeNotification, object: nil, queue: .main, using: { [weak self] notification in
            let key = notification.userInfo?["key"] as? String ?? ""
            if key == ChitgramPreferences.Key.streak.rawValue || key.isEmpty {
                self?.onEnabledChanged(ChitgramStreakTable.isEnabled)
            }
        }))

        // The chat list is the first screen.
        self.queue.async { [weak self] in
            self?.schedulePass(ChitgramStreaks.firstDelay)
        }
    }

    deinit {
        self.chatListDisposable?.dispose()
        self.requestDisposable.dispose()
        for observer in self.observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    // MARK: The setting

    /// Off: nothing is shown, nothing is counted and nothing is asked from the server.
    private func onEnabledChanged(_ value: Bool) {
        self.queue.async { [weak self] in
            guard let self, self.enabled != value else {
                return
            }
            self.enabled = value
            if value {
                // Nothing was counted while it was off: every chat is read again.
                for state in self.states.values {
                    state.seedDay = 0
                }
                self.nextTry.removeAll()
                self.onChats(self.chats)
                self.schedulePass(1.5)
            } else {
                self.jobs.removeAll()
            }
            ChitgramStreakTable.shared.notifyChanged()
        }
    }

    // MARK: Storage

    private var defaults: UserDefaults {
        return ChitgramPreferences.shared.userDefaults
    }

    private func load() {
        self.states.removeAll()
        if let text = self.defaults.string(forKey: self.storageKey), !text.isEmpty {
            for part in text.split(separator: ";") {
                let f = part.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
                if f.count < 7 {
                    continue
                }
                guard let id = Int64(f[0]), let lastDay = Int(f[1]), let count = Int(f[2]), let day = Int(f[3]), let flags = Int(f[4]), let seedDay = Int(f[5]), let topId = Int32(f[6]) else {
                    continue
                }
                let state = State()
                state.lastDay = lastDay
                state.count = count
                state.day = day
                state.flags = flags & ChitgramStreaks.both
                state.seedDay = seedDay
                state.topId = topId
                self.states[id] = state
            }
        }
        self.publish()
    }

    private func scheduleSave() {
        self.dirty = true
        if self.saveScheduled {
            return
        }
        self.saveScheduled = true
        self.queue.after(ChitgramStreaks.saveDelay, { [weak self] in
            guard let self else {
                return
            }
            self.saveScheduled = false
            self.save()
        })
    }

    private func save() {
        if !self.dirty {
            return
        }
        self.dirty = false
        let today = ChitgramStreakTable.today()
        var parts: [String] = []
        for (id, state) in self.states {
            if max(state.lastDay, state.day, state.seedDay) < today - ChitgramStreaks.keepDays {
                self.states.removeValue(forKey: id)
                continue
            }
            parts.append("\(id),\(state.lastDay),\(state.count),\(state.day),\(state.flags),\(state.seedDay),\(state.topId)")
        }
        self.defaults.set(parts.joined(separator: ";"), forKey: self.storageKey)
    }

    // MARK: Showing

    private func visible(_ state: State, today: Int) -> Int {
        return (state.count >= ChitgramStreakTable.minShown && state.lastDay >= today - 1) ? state.count : 0
    }

    /// Makes the table the chat list reads anew.
    private func publish() {
        var entries: [Int64: ChitgramStreakTable.Entry] = [:]
        for (id, state) in self.states where state.count >= ChitgramStreakTable.minShown {
            entries[id] = ChitgramStreakTable.Entry(lastDay: state.lastDay, count: state.count)
        }
        ChitgramStreakTable.shared.set(accountId: self.userId, entries: entries)
    }

    // MARK: Live

    private func onChats(_ chats: [ChatInfo]) {
        self.chats = chats
        self.chatsLoaded = true
        if !self.enabled {
            return
        }
        let today = ChitgramStreakTable.today()
        let since = ChitgramStreakTable.startOf(day: today - 1) - 3600
        for chat in chats where chat.date >= since {
            let id = chat.peerId.id._internalGetInt64Value()
            if let state = self.states[id], chat.topId <= state.topId {
                continue
            }
            self.readLive(peerId: chat.peerId)
        }
    }

    /// Reads the chat's messages that were not counted yet from this phone's storage and counts them.
    private func readLive(peerId: EnginePeer.Id) {
        let id = peerId.id._internalGetInt64Value()
        if self.liveReading.contains(id) {
            self.liveAgain.insert(id)
            return
        }
        self.liveReading.insert(id)
        let today = ChitgramStreakTable.today()
        let afterId: Int32
        let minDate: Int32
        if let state = self.states[id] {
            afterId = state.topId
            minDate = ChitgramStreakTable.startOf(day: max(state.day, today - ChitgramStreaks.keepDays))
        } else {
            // A chat not met before: today and yesterday here, the rest from the server's history.
            afterId = 0
            minDate = ChitgramStreakTable.startOf(day: today - 1) - 3600
        }
        let _ = (chitgramStreakLocalMessages(account: self.account, peerId: peerId, afterId: afterId, minDate: minDate, limit: ChitgramStreaks.liveLimit)
        |> deliverOn(self.queue)).startStandalone(next: { [weak self] messages in
            guard let self else {
                return
            }
            self.liveReading.remove(id)
            if self.enabled && !messages.isEmpty {
                self.applyEvents(id: id, messages: messages)
            }
            if self.liveAgain.remove(id) != nil {
                self.readLive(peerId: peerId)
            }
        })
    }

    /// Counts messages of one chat, in any order.
    private func applyEvents(id: Int64, messages: [ChitgramStreakMessage]) {
        let today = ChitgramStreakTable.today()
        let state: State
        if let current = self.states[id] {
            state = current
        } else {
            state = State()
            self.states[id] = state
        }
        let before = self.visible(state, today: today)
        // Oldest first: a newer day closes the older ones.
        let sorted = messages.sorted(by: { ($0.date, $0.id) < ($1.date, $1.id) })
        for message in sorted {
            if message.id > state.topId {
                state.topId = message.id
            }
            if message.writer != 0 {
                self.note(state, day: ChitgramStreakTable.day(of: message.date), bit: message.writer, today: today)
            }
        }
        self.scheduleSave()
        if self.visible(state, today: today) != before {
            self.publish()
        }
    }

    /// One side wrote on `day`.
    private func note(_ state: State, day: Int, bit: Int, today: Int) {
        // A late message of an older day is left to the next check against the server; a date from the future (a wrong
        // clock) is not believed.
        if day < state.day || day > today + 1 {
            return
        }
        if day > state.day {
            state.day = day
            state.flags = 0
        }
        state.flags |= bit
        if state.flags == ChitgramStreaks.both && state.lastDay != day {
            state.count = state.lastDay == day - 1 ? state.count + 1 : 1
            state.lastDay = day
        }
    }

    // MARK: Checking against the server

    private func schedulePass(_ delay: Double) {
        self.passToken += 1
        let token = self.passToken
        self.queue.after(delay, { [weak self] in
            guard let self, self.passToken == token else {
                return
            }
            self.pass(attempt: 0)
        })
    }

    /// Picks the private chats that had a message today or yesterday (an older chat cannot have a streak), the 15 most
    /// recent of them, and keeps those that are due: never read, not read today, or with a message nobody counted.
    private func pass(attempt: Int) {
        if !self.enabled || !self.foreground {
            return
        }
        if !self.chatsLoaded {
            if attempt < ChitgramStreaks.chatsRetries {
                let token = self.passToken
                self.queue.after(ChitgramStreaks.chatsRetryDelay, { [weak self] in
                    guard let self, self.passToken == token else {
                        return
                    }
                    self.pass(attempt: attempt + 1)
                })
            }
            return
        }
        let today = ChitgramStreakTable.today()
        // An hour of slack: a chat looked at for nothing costs one request, a missed one a wrong number.
        let since = ChitgramStreakTable.startOf(day: today - 1) - 3600
        let picked = self.chats.filter { $0.date >= since }.sorted(by: { $0.date > $1.date }).prefix(ChitgramStreaks.maxChats)
        let now = ProcessInfo.processInfo.systemUptime
        for chat in picked {
            let id = chat.peerId.id._internalGetInt64Value()
            if let state = self.states[id], state.seedDay == today, chat.topId <= state.topId {
                continue
            }
            if now < (self.nextTry[id] ?? 0.0) {
                continue
            }
            if self.current?.peerId == chat.peerId || self.jobs.contains(where: { $0.peerId == chat.peerId }) {
                continue
            }
            self.jobs.append(Job(peerId: chat.peerId, topMessage: chat.topId, date: chat.date))
        }
        self.pump()
    }

    private func schedulePump(_ delay: Double) {
        if self.pumpScheduled {
            return
        }
        self.pumpScheduled = true
        self.queue.after(max(delay, 0.0), { [weak self] in
            guard let self else {
                return
            }
            self.pumpScheduled = false
            self.pump()
        })
    }

    /// Sends the next request, if none is out and it is time.
    private func pump() {
        if self.current != nil {
            return
        }
        if !self.enabled || !self.foreground {
            self.jobs.removeAll()
            return
        }
        if self.jobs.isEmpty {
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        if now < self.nextRequestAt {
            self.schedulePump(self.nextRequestAt - now)
            return
        }
        let job = self.jobs.removeFirst()
        self.generation += 1
        let generation = self.generation
        self.current = job
        self.nextRequestAt = now + ChitgramStreaks.pace
        self.nextTry[job.peerId.id._internalGetInt64Value()] = now + ChitgramStreaks.chatRetry
        self.requestDisposable.set((chitgramStreakHistoryPage(account: self.account, peerId: job.peerId, offsetId: job.minId, limit: ChitgramStreaks.pageSize)
        |> timeout(ChitgramStreaks.requestTimeout, queue: self.queue, alternate: Signal<ChitgramStreakPageResult, NoError>.single(.failed("TIMEOUT")))
        |> deliverOn(self.queue)).startStrict(next: { [weak self] result in
            self?.onPage(job: job, generation: generation, result: result)
        }))
    }

    /// One page of a chat's history has come (or an error).
    private func onPage(job: Job, generation: Int, result: ChitgramStreakPageResult) {
        if generation != self.generation || self.current !== job {
            return
        }
        self.current = nil
        let now = ProcessInfo.processInfo.systemUptime
        self.nextRequestAt = now + ChitgramStreaks.pace
        switch result {
        case let .page(page):
            let today = ChitgramStreakTable.today()
            self.collect(job, page: page)
            self.evaluate(job, state: self.states[job.peerId.id._internalGetInt64Value()], today: today)
            if job.open && !job.exhausted && job.pages < ChitgramStreaks.maxPages && job.minId > 1 {
                self.jobs.insert(job, at: 0)
            } else {
                self.finish(job, today: today)
            }
        case let .failed(text):
            // The network layer already waits out a flood wait by itself and asks again; if one reaches this place all
            // the same, it is obeyed here too.
            var wait = 0
            if text.hasPrefix("FLOOD_WAIT_") {
                wait = Int(text.dropFirst("FLOOD_WAIT_".count)) ?? (ChitgramStreaks.maxFloodWait + 1)
            }
            if wait > 0 {
                self.nextRequestAt = now + Double(wait) + 1.0
                if wait <= ChitgramStreaks.maxFloodWait && !job.retried {
                    job.retried = true
                    self.jobs.insert(job, at: 0)
                } else {
                    self.jobs.removeAll()
                }
            }
            // Any other error: the chat is left as it is and tried again after `chatRetry`.
        }
        if !self.jobs.isEmpty {
            self.schedulePump(max(ChitgramStreaks.pace, self.nextRequestAt - ProcessInfo.processInfo.systemUptime))
        }
    }

    private func collect(_ job: Job, page: ChitgramStreakPage) {
        for message in page.messages {
            if message.id > job.newestId {
                job.newestId = message.id
            }
            if job.minId == 0 || message.id < job.minId {
                job.minId = message.id
            }
            let day = ChitgramStreakTable.day(of: message.date)
            if day < job.oldestDay {
                job.oldestDay = day
            }
            if message.writer != 0 {
                job.days[day] = (job.days[day] ?? 0) | message.writer
            }
        }
        job.pages += 1
        job.fetched += page.fetched
        // A plain answer is the whole history; a slice says how many messages there are in all.
        job.exhausted = page.messages.isEmpty || !page.isSlice || (page.count > 0 && job.fetched >= Int(page.count))
    }

    /// Counts the streak from the days read so far. Days newer than the oldest message read are known in full; the
    /// oldest one may continue on the next page, and so may the streak (`Job.open`).
    private func evaluate(_ job: Job, state: State?, today: Int) {
        // What was seen live today is at least as new as the page (a message may have come after it was asked).
        if let state {
            if state.lastDay == today {
                job.days[today] = ChitgramStreaks.both
            } else if state.day == today {
                job.days[today] = (job.days[today] ?? 0) | state.flags
            }
        }
        let start: Int
        if job.days[today] == ChitgramStreaks.both {
            start = today
        } else if job.days[today - 1] == ChitgramStreaks.both {
            start = today - 1
        } else {
            start = 0
        }
        if start == 0 {
            job.start = 0
            job.length = 0
            // Yesterday is known in full only once something older than it has been read.
            job.open = !job.exhausted && job.oldestDay >= today - 1
            return
        }
        var length = 0
        var day = start
        while job.days[day] == ChitgramStreaks.both {
            length += 1
            day -= 1
        }
        job.start = start
        job.length = length
        // `day` is the first day without both sides: it ends the streak only if that day was read in full.
        job.open = !job.exhausted && day <= job.oldestDay
    }

    /// The chat has been read as far as it is going to be: what was counted replaces what was kept.
    private func finish(_ job: Job, today: Int) {
        let id = job.peerId.id._internalGetInt64Value()
        let state: State
        if let current = self.states[id] {
            state = current
        } else {
            state = State()
            self.states[id] = state
        }
        let before = self.visible(state, today: today)
        if job.start == 0 {
            // No streak; when the pages could not tell (hundreds of messages since yesterday) the kept one stays.
            if !job.open {
                state.lastDay = 0
                state.count = 0
            }
        } else {
            var from = job.start - job.length + 1
            // The pages ran out inside the streak (a very busy chat): what they prove is its newest part. If the
            // remembered row of days reaches up to that part, the two are one streak; otherwise the proven part is all
            // that is known.
            if job.open && state.count > 0 && state.lastDay >= from - 1 {
                from = min(from, state.lastDay - state.count + 1)
            }
            state.lastDay = job.start
            state.count = job.start - from + 1
        }
        state.day = today
        state.flags = (job.days[today] ?? 0) & ChitgramStreaks.both
        state.seedDay = today
        state.topId = max(state.topId, job.newestId, job.topMessage)
        self.scheduleSave()
        if self.visible(state, today: today) != before {
            self.publish()
        }
    }
}
