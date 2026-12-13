import Foundation

/// "Olov seriyasi" (Android 1.0.18 `org.fenixuz.streak.Streaks`): for how many days in a row both people of a private
/// chat have written to each other, shown as "🔥N" in front of the chat's time in the chat list.
///
/// This is the ready-made table the chat list reads: memory only, no disk, no network, no counting, safe for every row
/// on any thread. ChitgramEngine (`ChitgramStreaks`, one per signed-in account) counts the streaks and puts them here.
public final class ChitgramStreakTable {
    public static let shared = ChitgramStreakTable()

    /// Posted on the main queue when a shown number may have changed; the chat list's rows lay themselves out again.
    public static let didChangeNotification = Notification.Name("ChitgramStreakTableDidChange")

    /// A streak shorter than this is not shown (Android `MIN_SHOWN`).
    public static let minShown = 2

    /// Texts of the settings row: "Olov seriyasi" and the line under it.
    public static let settingTitleId = 940
    public static let settingInfoId = 941

    public struct Entry: Equatable {
        /// The last local day (see `day(of:)`) on which both sides wrote.
        public let lastDay: Int
        /// The length of the row of such days that ends on `lastDay`.
        public let count: Int

        public init(lastDay: Int, count: Int) {
            self.lastDay = lastDay
            self.count = count
        }
    }

    private let lock = NSLock()
    /// account (its user id) → chat (the other user's id) → entry; only entries of `minShown` days and more.
    private var tables: [Int64: [Int64: Entry]] = [:]
    private var notifyScheduled = false

    private init() {
    }

    /// The switch on Ko'rinish (key `streak_enabled`, on by default).
    public static var isEnabled: Bool {
        return ChitgramPreferences.shared.bool(.streak)
    }

    /// The account's whole table, replaced (`entries` with fewer than `minShown` days are left out).
    public func set(accountId: Int64, entries: [Int64: Entry]) {
        let table = entries.filter { $0.value.count >= ChitgramStreakTable.minShown }
        self.lock.lock()
        let changed = self.tables[accountId] != table
        self.tables[accountId] = table
        self.lock.unlock()
        if changed {
            self.notifyChanged()
        }
    }

    /// The streak the chat list shows for a chat, 0 when it shows none.
    public func shown(accountId: Int64, peerId: Int64) -> Int {
        if !ChitgramStreakTable.isEnabled {
            return 0
        }
        self.lock.lock()
        let entry = self.tables[accountId]?[peerId]
        self.lock.unlock()
        guard let entry, entry.count >= ChitgramStreakTable.minShown, entry.lastDay >= ChitgramStreakTable.today() - 1 else {
            return 0
        }
        return entry.count
    }

    /// The chat list's time with the chat's streak in front of it ("🔥12  14:05"), or `time` itself when it has none.
    public func decorate(time: String, accountId: Int64, peerId: Int64) -> String {
        if time.isEmpty {
            return time
        }
        let count = self.shown(accountId: accountId, peerId: peerId)
        if count == 0 {
            return time
        }
        // U+1F525 and two no-break spaces, as on Android.
        return "\u{1F525}\(count)\u{00A0}\u{00A0}\(time)"
    }

    /// Asks the rows to look again: several changes close together become one (Android `REDRAW_DELAY_MS`).
    public func notifyChanged() {
        self.lock.lock()
        if self.notifyScheduled {
            self.lock.unlock()
            return
        }
        self.notifyScheduled = true
        self.lock.unlock()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: {
            self.lock.lock()
            self.notifyScheduled = false
            self.lock.unlock()
            NotificationCenter.default.post(name: ChitgramStreakTable.didChangeNotification, object: nil)
        })
    }

    // MARK: Days

    /// The local day number (days since 1970 in the phone's time zone) of a unix time. A day is the phone's calendar
    /// day, as on Android.
    public static func day(of timestamp: Int32) -> Int {
        let seconds = Int64(timestamp)
        let offset = Int64(TimeZone.current.secondsFromGMT(for: Date(timeIntervalSince1970: TimeInterval(seconds))))
        return Int(floorDivision(seconds + offset, 86400))
    }

    public static func today() -> Int {
        return self.day(of: Int32(clamping: Int64(Date().timeIntervalSince1970)))
    }

    /// The unix time at which local day `day` begins (to the hour, around a clock change).
    public static func startOf(day: Int) -> Int32 {
        let seconds = Int64(day) * 86400
        let offset = Int64(TimeZone.current.secondsFromGMT(for: Date(timeIntervalSince1970: TimeInterval(seconds))))
        return Int32(clamping: seconds - offset)
    }

    private static func floorDivision(_ a: Int64, _ b: Int64) -> Int64 {
        let q = a / b
        return (a % b != 0 && (a < 0) != (b < 0)) ? q - 1 : q
    }
}
