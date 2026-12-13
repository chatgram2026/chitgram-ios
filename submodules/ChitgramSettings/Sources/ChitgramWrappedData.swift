import Foundation
import ChitgramCore

/// One chat of the recap (Android 1.0.18 `wrapped/WrappedData.kt`): a friend (private chat) or a group. `total` =
/// messages of both sides, `mine` = the user's. `id` is the peer id's `toInt64()`.
struct ChitgramWrappedPeer {
    let id: Int64
    let name: String
    let total: Int
    let mine: Int
}

/// The numbers of one account's year, as the cards show them. Everything here was counted on this phone from
/// Telegram's own answers and is kept only in this phone's settings (`ChitgramWrappedData`).
struct ChitgramWrappedStats {
    let year: Int
    /// The census of the chat list: private chats with real people, groups, broadcast channels.
    let people: Int
    let groups: Int
    let channels: Int
    /// Messages the user wrote in the counted chats.
    let mine: Int
    /// Messages of both sides in the counted private chats, plus the user's own in the counted groups.
    let exchanged: Int
    /// True when "mine" could not be counted for most chats: the big number is `exchanged` then.
    let useExchanged: Bool
    /// The private chats with the most messages, best first, at most `ChitgramWrappedData.topFriends`.
    let friends: [ChitgramWrappedPeer]
    /// The group where the user wrote most, if any.
    let topGroup: ChitgramWrappedPeer?
    /// Seconds since 1970.
    let savedAt: Double

    /// The big number of the recap.
    var headline: Int {
        return self.useExchanged ? self.exchanged : self.mine
    }

    /// Too little to make cards of: one friendly card is shown instead.
    var tooLittle: Bool {
        return self.headline < ChitgramWrappedData.minMessages
    }

    /// The id of the fun title, chosen by the messages written (half of the exchanged ones when only those are known).
    var personaTitle: Int {
        let written = self.useExchanged ? self.exchanged / 2 : self.mine
        if written < 500 {
            return ChitgramWrappedData.personaQuiet
        } else if written < 3_000 {
            return ChitgramWrappedData.personaTalker
        } else if written < 10_000 {
            return ChitgramWrappedData.personaMaster
        } else {
            return ChitgramWrappedData.personaLegend
        }
    }
}

/// The year of the recap, its cache (per account and year, 24 hours) and the ids of its texts.
enum ChitgramWrappedData {
    static let minMessages = 20
    static let topFriends = 3

    private static let keyPrefix = "chitgram_wrapped_"
    private static let maxAge: Double = 24.0 * 60.0 * 60.0
    private static let version = 1

    static let title = 896
    static let introTitle = 897          // %d = year
    static let introText = 898
    static let tapHint = 899
    static let wroteTop = 900
    static let wroteBottom = 901
    static let exchangedTop = 902
    static let exchangedBottom = 903
    static let footnote = 904
    static let friendsTitle = 905
    static let countFormat = 906         // %@ = number
    static let telegramTitle = 907
    static let channelsLabel = 908
    static let groupsLabel = 909
    static let peopleLabel = 910
    static let topGroup = 911
    static let personaQuiet = 912
    static let personaTalker = 913
    static let personaMaster = 914
    static let personaLegend = 915
    static let summaryTitle = 916        // %d = year
    static let messages = 917
    static let people = 918
    static let channels = 919
    static let share = 920
    static let loadingTitle = 921
    static let loadingText = 922
    static let lowTitle = 923
    static let lowText = 924
    static let errorTitle = 925
    static let errorText = 926
    static let retry = 927
    static let shareFailed = 928
    static let refresh = 929

    /// The year the recap is about: this one, or the last one while it is still January or February.
    static func year() -> Int {
        let components = Calendar.current.dateComponents([.year, .month], from: Date())
        let year = components.year ?? 2026
        return (components.month ?? 12) <= 2 ? year - 1 : year
    }

    /// 1 January 00:00 of `year` in the phone's time zone, as Telegram's seconds.
    static func rangeStart(_ year: Int) -> Int32 {
        var components = DateComponents()
        components.year = year
        components.month = 1
        components.day = 1
        guard let date = Calendar.current.date(from: components) else {
            return 0
        }
        return Int32(date.timeIntervalSince1970)
    }

    /// 12345 -> "12 345": the same digits in every language, and the space never breaks a line.
    static func number(_ value: Int) -> String {
        let digits = String(abs(value))
        var result = ""
        for (index, character) in digits.enumerated() {
            if index > 0 && (digits.count - index) % 3 == 0 {
                result.append("\u{00A0}")
            }
            result.append(character)
        }
        return value < 0 ? "-" + result : result
    }

    /// A text with one value in it (Android's `String.format(title, value)`, `%d` or `%s`). A broken translation must
    /// not take the screen down, so a text without the place gets the value after it.
    static func format(_ id: Int, _ value: String) -> String {
        let text = ChitgramStrings.get(id)
        for placeholder in ["%@", "%d", "%s", "%1$@", "%1$d", "%1$s"] {
            if let range = text.range(of: placeholder) {
                return text.replacingCharacters(in: range, with: value)
            }
        }
        return value
    }

    /// "1 234 messages".
    static func count(_ value: Int) -> String {
        return ChitgramWrappedData.format(ChitgramWrappedData.countFormat, ChitgramWrappedData.number(value))
    }

    // MARK: Cache

    private static func key(userId: Int64, year: Int) -> String {
        return ChitgramWrappedData.keyPrefix + "u\(userId)_\(year)"
    }

    private static func fresh(_ savedAt: Double) -> Bool {
        let age = Date().timeIntervalSince1970 - savedAt
        return age >= 0.0 && age <= ChitgramWrappedData.maxAge
    }

    /// The saved recap of this account and year when it is younger than 24 hours, else nil.
    static func load(userId: Int64, year: Int) -> ChitgramWrappedStats? {
        let defaults = UserDefaults.standard
        ChitgramWrappedData.dropOld(defaults)
        guard let text = defaults.string(forKey: ChitgramWrappedData.key(userId: userId, year: year)), let data = text.data(using: .utf8), let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let stats = ChitgramWrappedData.fromJson(json) else {
            return nil
        }
        return stats.year == year && ChitgramWrappedData.fresh(stats.savedAt) ? stats : nil
    }

    static func save(userId: Int64, stats: ChitgramWrappedStats) {
        guard let data = try? JSONSerialization.data(withJSONObject: ChitgramWrappedData.toJson(stats)), let text = String(data: data, encoding: .utf8) else {
            return
        }
        UserDefaults.standard.set(text, forKey: ChitgramWrappedData.key(userId: userId, year: stats.year))
    }

    /// Recaps older than a day go away for every account, so the names in them do not outlive their use.
    private static func dropOld(_ defaults: UserDefaults) {
        for (name, value) in defaults.dictionaryRepresentation() where name.hasPrefix(ChitgramWrappedData.keyPrefix) {
            var savedAt = 0.0
            if let text = value as? String, let data = text.data(using: .utf8), let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                savedAt = (json["ts"] as? NSNumber)?.doubleValue ?? 0.0
            }
            if !ChitgramWrappedData.fresh(savedAt) {
                defaults.removeObject(forKey: name)
            }
        }
    }

    private static func toJson(_ stats: ChitgramWrappedStats) -> [String: Any] {
        var json: [String: Any] = [
            "v": ChitgramWrappedData.version,
            "ts": stats.savedAt,
            "year": stats.year,
            "people": stats.people,
            "groups": stats.groups,
            "channels": stats.channels,
            "mine": stats.mine,
            "exchanged": stats.exchanged,
            "useExchanged": stats.useExchanged,
            "friends": stats.friends.map(ChitgramWrappedData.peerToJson)
        ]
        if let group = stats.topGroup {
            json["group"] = ChitgramWrappedData.peerToJson(group)
        }
        return json
    }

    private static func fromJson(_ json: [String: Any]) -> ChitgramWrappedStats? {
        func int(_ key: String) -> Int {
            return (json[key] as? NSNumber)?.intValue ?? 0
        }
        if int("v") != ChitgramWrappedData.version {
            return nil
        }
        let friends = ((json["friends"] as? [Any]) ?? []).compactMap { ChitgramWrappedData.peerFromJson($0 as? [String: Any]) }
        return ChitgramWrappedStats(
            year: int("year"),
            people: int("people"),
            groups: int("groups"),
            channels: int("channels"),
            mine: int("mine"),
            exchanged: int("exchanged"),
            useExchanged: (json["useExchanged"] as? NSNumber)?.boolValue ?? false,
            friends: friends,
            topGroup: ChitgramWrappedData.peerFromJson(json["group"] as? [String: Any]),
            savedAt: (json["ts"] as? NSNumber)?.doubleValue ?? 0.0
        )
    }

    private static func peerToJson(_ peer: ChitgramWrappedPeer) -> [String: Any] {
        return ["id": NSNumber(value: peer.id), "name": peer.name, "total": peer.total, "mine": peer.mine]
    }

    private static func peerFromJson(_ json: [String: Any]?) -> ChitgramWrappedPeer? {
        guard let json, let id = (json["id"] as? NSNumber)?.int64Value, id != 0 else {
            return nil
        }
        return ChitgramWrappedPeer(id: id, name: (json["name"] as? String) ?? "", total: (json["total"] as? NSNumber)?.intValue ?? 0, mine: (json["mine"] as? NSNumber)?.intValue ?? 0)
    }
}
