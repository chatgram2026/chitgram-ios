import Foundation

/// Chitgram profile badges, seen only inside Chitgram (Android `ChitgramBadges`): a Chitgram Premium member gets a badge
/// before their name, the blue Chitgram mark or, if they pick one, any emoji in its place (as Telegram Premium lets its
/// star be swapped for an emoji status); official Chitgram accounts get the mark. It rides on the slot Telegram already
/// draws before names everywhere, the verification icon, so every screen shows it; a real verification icon always
/// wins, and nothing of ours reaches Telegram's servers or its database: the badge is added where the slot is read.
///
/// Who has what lives in Firestore, `badges/{telegramUserId}` = { e: emoji document id (0 = the mark), u: Premium end in
/// unix seconds, t: server time of the write }. Users met in the app are looked up in batches at most once per `ttl`,
/// also across launches; found badges are kept on disk so they show at once on the next launch, and a badge whose `u`
/// has passed stops showing. While the app is in the foreground the engine asks for the badges written since the last
/// one seen (`applyLive`), so a new emoji shows on other phones within a minute. The lookups and writes are the
/// engine's (`lookup`); this store is thread-safe, since the slot is read on any thread.
public final class ChitgramBadges {
    public struct Badge: Equatable {
        public let emoji: Int64
        public let until: Int64

        public init(emoji: Int64, until: Int64) {
            self.emoji = emoji
            self.until = until
        }
    }

    public static let shared = ChitgramBadges()

    /// Stands for the Chitgram mark in the verification icon slot (Android `LOGO_ICON`); real document ids are positive.
    public static let markFileId: Int64 = -0x4347_4D41_524B

    /// Official Chitgram peers: @chitgram_bot (a user) and @chitgram_org (a channel), as on Android; more come from
    /// Firestore `config/official` (`setOfficial`).
    private static let officialUsers: Set<Int64> = [8654927238]
    private static let officialChats: Set<Int64> = [4295910076]
    private static let officialLock = NSLock()
    private static var remoteOfficialUsers = Set<Int64>()
    private static var remoteOfficialChats = Set<Int64>()

    public static func isOfficialChat(_ channelId: Int64) -> Bool {
        if self.officialChats.contains(channelId) {
            return true
        }
        self.officialLock.lock()
        defer {
            self.officialLock.unlock()
        }
        return self.remoteOfficialChats.contains(channelId)
    }

    public static func isOfficialUser(_ userId: Int64) -> Bool {
        if self.officialUsers.contains(userId) {
            return true
        }
        self.officialLock.lock()
        defer {
            self.officialLock.unlock()
        }
        return self.remoteOfficialUsers.contains(userId)
    }

    /// The official list from Firestore `config/official` { users: [...], chats: [...] }.
    public static func setOfficial(users: Set<Int64>, chats: Set<Int64>) {
        self.officialLock.lock()
        self.remoteOfficialUsers = users
        self.remoteOfficialChats = chats
        self.officialLock.unlock()
    }

    /// The mark before the name: a Chitgram Premium member (a badge in force) or an official account.
    public func hasMark(userId: Int64) -> Bool {
        if ChitgramBadges.isOfficialUser(userId) {
            return true
        }
        self.want(userId)
        return self.active(userId: userId) != nil
    }

    /// What goes in a user's verification slot before the name (Android `decorate`): the member's emoji in place of
    /// the mark, else the mark for a member or an official account, else nothing. Asks for a lookup when the user is
    /// due. Any thread.
    public func verificationFileId(userId: Int64) -> Int64? {
        self.want(userId)
        if let badge = self.active(userId: userId) {
            return badge.emoji > 0 ? badge.emoji : ChitgramBadges.markFileId
        }
        return ChitgramBadges.isOfficialUser(userId) ? ChitgramBadges.markFileId : nil
    }

    /// Posted on the main queue when looked-up badges changed.
    public static let didUpdateNotification = Notification.Name("ChitgramBadgesDidUpdate")

    public static let ttl: Double = 6 * 60 * 60
    /// After a failed lookup the same users are asked again only after this.
    private static let retry: Double = 10 * 60
    private static let flushDelay: Double = 1.2
    /// Known badges show from the disk copy, so the first lookup of a launch waits while the chats load.
    private static let firstFlushDelay: Double = 5.0
    private static let storeKey = "chitgram_badges"
    private static let checkedKey = "chitgram_badges_checked"
    private static let liveSeenKey = "chitgram_badges_live_t"
    private static let liveOffKey = "chitgram_badges_live_off"

    private let lock = NSLock()
    private var badges: [Int64: Badge] = [:]
    private var checkedAt: [Int64: Double] = [:]
    private var pending = Set<Int64>()
    private var flushScheduled = false
    private var flushedOnce = false
    private var loaded = false
    private var checkedLoaded = false

    /// Set by the engine at launch: looks the users up and answers through `apply` or `retryLater`.
    public var lookup: (([Int64]) -> Void)?

    private init() {
    }

    private var defaults: UserDefaults {
        return ChitgramPreferences.shared.userDefaults
    }

    private func ensureLoaded() {
        if self.loaded {
            return
        }
        self.loaded = true
        guard let stored = self.defaults.dictionary(forKey: ChitgramBadges.storeKey) else {
            return
        }
        for (key, value) in stored {
            guard let id = Int64(key), let pair = value as? [NSNumber], pair.count >= 2 else {
                continue
            }
            self.badges[id] = Badge(emoji: pair[0].int64Value, until: pair[1].int64Value)
        }
    }

    private func saveLocked() {
        let now = Int64(Date().timeIntervalSince1970)
        var stored: [String: [NSNumber]] = [:]
        for (id, badge) in self.badges where badge.until > now {
            stored[String(id)] = [NSNumber(value: badge.emoji), NSNumber(value: badge.until)]
        }
        self.defaults.set(stored, forKey: ChitgramBadges.storeKey)
    }

    /// The lookup times of earlier launches still within `ttl` (Android: every cold start asked about every user in
    /// the chat list again, hundreds of queries while the chats loaded).
    private func ensureCheckedLoaded() {
        if self.checkedLoaded {
            return
        }
        self.checkedLoaded = true
        guard let stored = self.defaults.dictionary(forKey: ChitgramBadges.checkedKey) else {
            return
        }
        let now = Date().timeIntervalSince1970
        for (key, value) in stored {
            guard let id = Int64(key), let at = (value as? NSNumber)?.doubleValue, now - at < ChitgramBadges.ttl else {
                continue
            }
            if self.checkedAt[id] == nil {
                self.checkedAt[id] = at
            }
        }
    }

    private func saveCheckedLocked() {
        let now = Date().timeIntervalSince1970
        var stored: [String: NSNumber] = [:]
        for (id, at) in self.checkedAt where now - at < ChitgramBadges.ttl {
            stored[String(id)] = NSNumber(value: Int64(at))
        }
        self.defaults.set(stored, forKey: ChitgramBadges.checkedKey)
    }

    /// The user's badge while it lasts.
    public func active(userId: Int64) -> Badge? {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        self.ensureLoaded()
        guard let badge = self.badges[userId], badge.until > Int64(Date().timeIntervalSince1970) else {
            return nil
        }
        return badge
    }

    /// Queues a lookup of the user unless they were looked up recently.
    public func want(_ userId: Int64) {
        if userId <= 0 {
            return
        }
        self.lock.lock()
        self.ensureCheckedLoaded()
        let now = Date().timeIntervalSince1970
        if let last = self.checkedAt[userId], now - last < ChitgramBadges.ttl {
            self.lock.unlock()
            return
        }
        let inserted = self.pending.insert(userId).inserted
        let schedule = inserted && !self.flushScheduled && self.lookup != nil
        if schedule {
            self.flushScheduled = true
        }
        let delay = self.flushedOnce ? ChitgramBadges.flushDelay : ChitgramBadges.firstFlushDelay
        self.lock.unlock()
        if schedule {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: {
                self.flush()
            })
        }
    }

    /// Forgets when the user was looked up, so the next `want` asks again (Premium bought or the emoji changed).
    public func refresh(_ userId: Int64) {
        self.lock.lock()
        self.ensureCheckedLoaded()
        self.checkedAt[userId] = nil
        self.lock.unlock()
        self.want(userId)
    }

    private func flush() {
        self.lock.lock()
        self.flushScheduled = false
        self.flushedOnce = true
        let ids = Array(self.pending)
        self.pending.removeAll()
        let now = Date().timeIntervalSince1970
        for id in ids {
            self.checkedAt[id] = now
        }
        if !ids.isEmpty {
            self.saveCheckedLocked()
        }
        let lookup = self.lookup
        self.lock.unlock()
        if !ids.isEmpty {
            lookup?(ids)
        }
    }

    /// The answer for `checked`: `found` holds those that have a badge document. Main queue.
    public func apply(found: [Int64: Badge], checked: [Int64]) {
        self.lock.lock()
        self.ensureLoaded()
        var changed = false
        for id in checked {
            let badge = found[id]
            if self.badges[id] != badge {
                self.badges[id] = badge
                changed = true
            }
        }
        if changed {
            self.saveLocked()
        }
        self.lock.unlock()
        if changed {
            NotificationCenter.default.post(name: ChitgramBadges.didUpdateNotification, object: nil)
        }
    }

    /// Badge documents written lately, from the engine's foreground poll. Users this phone has not met are dropped:
    /// they are looked up when they first show. Main queue.
    public func applyLive(_ changes: [Int64: Badge]) {
        self.lock.lock()
        self.ensureLoaded()
        self.ensureCheckedLoaded()
        var changed = false
        for (id, badge) in changes {
            guard self.badges[id] != nil || self.checkedAt[id] != nil else {
                continue
            }
            if self.badges[id] != badge {
                self.badges[id] = badge
                changed = true
            }
        }
        if changed {
            self.saveLocked()
        }
        self.lock.unlock()
        if changed {
            NotificationCenter.default.post(name: ChitgramBadges.didUpdateNotification, object: nil)
        }
    }

    /// The newest write time (`t`, unix milliseconds) the foreground poll has seen.
    public var liveSeenMilliseconds: Int64 {
        get {
            return (self.defaults.object(forKey: ChitgramBadges.liveSeenKey) as? NSNumber)?.int64Value ?? 0
        }
        set {
            self.defaults.set(NSNumber(value: newValue), forKey: ChitgramBadges.liveSeenKey)
        }
    }

    /// Until when (unix seconds) the foreground poll stands aside: after it was refused, or after too many changes.
    public var liveOffUntil: Double {
        get {
            return self.defaults.double(forKey: ChitgramBadges.liveOffKey)
        }
        set {
            self.defaults.set(newValue, forKey: ChitgramBadges.liveOffKey)
        }
    }

    /// A lookup failed (no network, rules not set yet): ask again after `retry`, not after the full `ttl`.
    public func retryLater(_ ids: [Int64]) {
        self.lock.lock()
        let at = Date().timeIntervalSince1970 - ChitgramBadges.ttl + ChitgramBadges.retry
        for id in ids {
            self.checkedAt[id] = at
        }
        self.saveCheckedLocked()
        self.lock.unlock()
    }

    /// The account's own badge was written.
    public func setOwn(userId: Int64, badge: Badge) {
        self.lock.lock()
        self.ensureLoaded()
        self.badges[userId] = badge
        self.checkedAt[userId] = Date().timeIntervalSince1970
        self.saveLocked()
        self.lock.unlock()
        NotificationCenter.default.post(name: ChitgramBadges.didUpdateNotification, object: nil)
    }
}
