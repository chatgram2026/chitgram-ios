import Foundation
import UIKit
import SwiftSignalKit
import TelegramCore
import AccountContext
import ChitgramCore

/// The network half of `ChitgramBadges` (Android `ChitgramBadges`): Firestore's REST API in the project the Android
/// app uses, `badges/{telegramUserId}` = { e: emoji document id, u: Premium end in unix seconds, t: write time }.
/// The project and its web key come from the build configuration (Info.plist `ChitgramFirebaseProjectId`,
/// `ChitgramFirebaseApiKey`); without them badges are simply not looked up.
public enum ChitgramBadgeService {
    /// Android's query takes 30 ids (Firestore's `in` limit); a batch read of 30 keeps the requests as few.
    private static let batch = 30
    private static var installed = false

    /// The foreground poll (Android: a live query while Chitgram is on screen; plain REST has no listener): every
    /// `livePollInterval` it asks for the badges written after the newest one seen.
    private static let livePollInterval: Double = 60.0
    /// Allowance for a phone clock that runs ahead of the server's.
    private static let liveSkew: Double = 10 * 60
    /// More changes than this in one sitting is not people picking emoji: the poll stands aside for `ttl`.
    private static let liveMaxEvents = 1000
    /// After the poll was refused (rules, no service) it is tried again only after this.
    private static let liveRetry: Double = 60 * 60
    private static let livePageSize = 300
    /// The official list and the foreground poll wait this long after the app comes to the screen: it is busy with the
    /// chats until then (Android: 5 s before the first lookup).
    private static let startDelay: Double = 5.0
    private static var liveRunning = false
    private static var liveGeneration = 0
    private static var liveEvents = 0

    private static var projectId: String? {
        let value = (Bundle.main.object(forInfoDictionaryKey: "ChitgramFirebaseProjectId") as? String ?? "").trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? nil : value
    }

    private static var apiKey: String? {
        let value = (Bundle.main.object(forInfoDictionaryKey: "ChitgramFirebaseApiKey") as? String ?? "").trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? nil : value
    }

    public static var isAvailable: Bool {
        return self.projectId != nil && self.apiKey != nil
    }

    private static func documentsPath(_ projectId: String) -> String {
        return "projects/\(projectId)/databases/(default)/documents"
    }

    private static func endpoint(_ path: String) -> URL? {
        guard let projectId = self.projectId, let apiKey = self.apiKey else {
            return nil
        }
        return URL(string: "https://firestore.googleapis.com/v1/\(self.documentsPath(projectId))\(path)?key=\(apiKey)")
    }

    /// Once per account at launch: lookups go through Firestore from now on, and the account's own badge is looked up
    /// (which then keeps its document in step with Premium). The first call also reads the official list and starts
    /// the foreground poll.
    public static func start(context: AccountContext) {
        guard self.isAvailable else {
            return
        }
        if !self.installed {
            self.installed = true
            ChitgramBadges.shared.lookup = { ids in
                self.lookup(ids)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + self.startDelay, execute: {
                self.loadOfficial()
            })
            let center = NotificationCenter.default
            let _ = center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main, using: { _ in
                self.startLive()
            })
            let _ = center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main, using: { _ in
                self.stopLive()
            })
            // Accounts start while the app comes up, in the foreground.
            self.startLive()
        }
        let accountPeerId = context.account.peerId
        let ownId = accountPeerId.id._internalGetInt64Value()
        self.own[ownId] = context
        ChitgramBadges.shared.refresh(ownId)
    }

    /// Accounts whose own document this device keeps current, by Telegram user id.
    private static var own: [Int64: AccountContext] = [:]

    /// Sends a request; calls back on the main queue with the decoded answer of a 2xx response, and the HTTP status
    /// (nil when no answer came at all).
    private static func send(_ url: URL, method: String, body: [String: Any]?, completion: @escaping (Any?, Int?) -> Void) {
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        request.timeoutInterval = 20.0
        URLSession.shared.dataTask(with: request, completionHandler: { data, response, error in
            var result: Any?
            var status: Int?
            if error == nil, let response = response as? HTTPURLResponse {
                status = response.statusCode
                if (200 ..< 300).contains(response.statusCode), let data {
                    result = try? JSONSerialization.jsonObject(with: data)
                }
            }
            let value = result
            let code = status
            DispatchQueue.main.async {
                completion(value, code)
            }
        }).resume()
    }

    private static func post(_ url: URL, body: [String: Any], completion: @escaping (Any?) -> Void) {
        self.send(url, method: "POST", body: body, completion: { result, _ in
            completion(result)
        })
    }

    private static func int64(_ value: Any?) -> Int64? {
        guard let value = value as? [String: Any] else {
            return nil
        }
        if let string = value["integerValue"] as? String {
            return Int64(string)
        }
        if let number = value["integerValue"] as? NSNumber {
            return number.int64Value
        }
        if let number = value["doubleValue"] as? NSNumber {
            return number.int64Value
        }
        return nil
    }

    private static func integer(_ fields: [String: Any]?, _ name: String) -> Int64 {
        return self.int64(fields?[name]) ?? 0
    }

    /// Firestore's RFC 3339 time ("2026-12-13T08:01:02.123456Z") in unix milliseconds, rounded up, so that asking for
    /// later writes never brings this one again.
    private static func milliseconds(_ text: String) -> Int64? {
        var base = text
        var fraction = 0.0
        if let dot = text.firstIndex(of: ".") {
            let digits = text[text.index(after: dot)...].prefix(while: { $0.isNumber })
            base = String(text[..<dot]) + "Z"
            fraction = Double("0." + String(digits)) ?? 0.0
        }
        guard let date = ISO8601DateFormatter().date(from: base) else {
            return nil
        }
        return Int64(ceil((date.timeIntervalSince1970 + fraction) * 1000.0))
    }

    private static func timestamp(milliseconds: Int64) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: Date(timeIntervalSince1970: Double(milliseconds) / 1000.0))
    }

    /// Android's official list in Firestore, `config/official` = { users: [ids], chats: [ids] }.
    private static func loadOfficial() {
        guard let url = self.endpoint("/config/official") else {
            return
        }
        self.send(url, method: "GET", body: nil, completion: { result, _ in
            guard let document = result as? [String: Any], let fields = document["fields"] as? [String: Any] else {
                return
            }
            func ids(_ name: String) -> Set<Int64> {
                guard let field = fields[name] as? [String: Any], let array = field["arrayValue"] as? [String: Any], let values = array["values"] as? [Any] else {
                    return Set()
                }
                return Set(values.compactMap { self.int64($0) })
            }
            ChitgramBadges.setOfficial(users: ids("users"), chats: ids("chats"))
        })
    }

    private static func lookup(_ ids: [Int64]) {
        guard let projectId = self.projectId, let url = self.endpoint(":batchGet") else {
            return
        }
        var start = 0
        while start < ids.count {
            let chunk = Array(ids[start ..< min(start + self.batch, ids.count)])
            start += self.batch
            let names = chunk.map { "\(self.documentsPath(projectId))/badges/\($0)" }
            self.post(url, body: ["documents": names], completion: { result in
                guard let items = result as? [[String: Any]] else {
                    ChitgramBadges.shared.retryLater(chunk)
                    return
                }
                var found: [Int64: ChitgramBadges.Badge] = [:]
                for item in items {
                    guard let document = item["found"] as? [String: Any], let name = document["name"] as? String, let id = Int64(name.components(separatedBy: "/").last ?? "") else {
                        continue
                    }
                    let fields = document["fields"] as? [String: Any]
                    found[id] = ChitgramBadges.Badge(emoji: self.integer(fields, "e"), until: self.integer(fields, "u"))
                }
                ChitgramBadges.shared.apply(found: found, checked: chunk)
                for id in chunk {
                    if let context = self.own[id] {
                        self.syncMine(context: context, current: found[id])
                    }
                }
            })
        }
    }

    // MARK: Changes as they happen

    private static func startLive() {
        if self.liveRunning || Date().timeIntervalSince1970 < ChitgramBadges.shared.liveOffUntil {
            return
        }
        self.liveRunning = true
        self.liveEvents = 0
        self.liveGeneration += 1
        let generation = self.liveGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + self.startDelay, execute: {
            self.pollLive(generation: generation)
        })
    }

    private static func stopLive() {
        self.liveRunning = false
        self.liveGeneration += 1
    }

    private static func scheduleLive(generation: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + self.livePollInterval, execute: {
            self.pollLive(generation: generation)
        })
    }

    /// One look at the badge documents written after the newest one seen (every write stamps `t`). Anything older than
    /// the lookup interval is found by the ordinary lookups, which are due again by then.
    private static func pollLive(generation: Int) {
        guard self.liveRunning, generation == self.liveGeneration, let url = self.endpoint(":runQuery") else {
            return
        }
        let nowMilliseconds = Int64(Date().timeIntervalSince1970 * 1000.0)
        let since = max(ChitgramBadges.shared.liveSeenMilliseconds, nowMilliseconds - Int64((ChitgramBadges.ttl + self.liveSkew) * 1000.0))
        let body: [String: Any] = [
            "structuredQuery": [
                "from": [["collectionId": "badges"]],
                "where": [
                    "fieldFilter": [
                        "field": ["fieldPath": "t"],
                        "op": "GREATER_THAN",
                        "value": ["timestampValue": self.timestamp(milliseconds: since)]
                    ]
                ],
                "orderBy": [["field": ["fieldPath": "t"], "direction": "ASCENDING"]],
                "limit": self.livePageSize
            ] as [String: Any]
        ]
        self.send(url, method: "POST", body: body, completion: { result, status in
            guard self.liveRunning, generation == self.liveGeneration else {
                return
            }
            guard let status else {
                // No answer (no network): try again at the next turn.
                self.scheduleLive(generation: generation)
                return
            }
            guard (200 ..< 300).contains(status), let items = result as? [[String: Any]] else {
                // Rules that do not allow this query, or no service: the ordinary lookups carry on.
                self.stopLive()
                ChitgramBadges.shared.liveOffUntil = Date().timeIntervalSince1970 + self.liveRetry
                return
            }
            var newest: Int64 = 0
            var changes: [Int64: ChitgramBadges.Badge] = [:]
            for item in items {
                guard let document = item["document"] as? [String: Any], let name = document["name"] as? String else {
                    continue
                }
                self.liveEvents += 1
                let fields = document["fields"] as? [String: Any]
                if let field = fields?["t"] as? [String: Any], let text = field["timestampValue"] as? String, let time = self.milliseconds(text) {
                    newest = max(newest, time)
                }
                guard let id = Int64(name.components(separatedBy: "/").last ?? "") else {
                    continue
                }
                changes[id] = ChitgramBadges.Badge(emoji: self.integer(fields, "e"), until: self.integer(fields, "u"))
            }
            if newest > ChitgramBadges.shared.liveSeenMilliseconds {
                ChitgramBadges.shared.liveSeenMilliseconds = newest
            }
            if !changes.isEmpty {
                ChitgramBadges.shared.applyLive(changes)
            }
            if self.liveEvents > self.liveMaxEvents {
                self.stopLive()
                ChitgramBadges.shared.liveOffUntil = Date().timeIntervalSince1970 + ChitgramBadges.ttl
                return
            }
            self.scheduleLive(generation: generation)
        })
    }

    // MARK: The member's own badge

    /// Keeps the member's document in step with their Premium: created with the mark only, end date kept current.
    private static func syncMine(context: AccountContext, current: ChitgramBadges.Badge?) {
        let accountPeerId = context.account.peerId
        guard ChitgramPremium.isActive(accountPeerId: accountPeerId) else {
            return
        }
        let until = Int64(ChitgramPremium.until(accountPeerId: accountPeerId))
        if let current, current.until == until {
            return
        }
        self.write(context: context, emoji: current?.emoji ?? 0, until: until, completion: nil)
    }

    /// The member's chosen emoji, or 0 while the badge is the blue mark.
    public static func myEmoji(context: AccountContext) -> Int64 {
        return ChitgramBadges.shared.active(userId: context.account.peerId.id._internalGetInt64Value())?.emoji ?? 0
    }

    /// The emoji shown as the member's badge in place of the blue mark; 0 puts the mark back. Calls back with nil, or
    /// an error text.
    public static func setMyEmoji(context: AccountContext, emoji: Int64, completion: @escaping (String?) -> Void) {
        let accountPeerId = context.account.peerId
        guard ChitgramPremium.isActive(accountPeerId: accountPeerId) else {
            completion("PREMIUM_REQUIRED")
            return
        }
        self.write(context: context, emoji: emoji, until: Int64(ChitgramPremium.until(accountPeerId: accountPeerId)), completion: completion)
    }

    /// Writes the member's document with the server's time in `t` on every write: the other phones' live query asks
    /// for `t` after the newest they saw, so a write without it would reach them only at their next lookup.
    private static func write(context: AccountContext, emoji: Int64, until: Int64, completion: ((String?) -> Void)?) {
        guard let projectId = self.projectId, let url = self.endpoint(":commit") else {
            completion?("NOT_CONFIGURED")
            return
        }
        let userId = context.account.peerId.id._internalGetInt64Value()
        let body: [String: Any] = [
            "writes": [
                [
                    "update": [
                        "name": "\(self.documentsPath(projectId))/badges/\(userId)",
                        "fields": [
                            "e": ["integerValue": String(emoji)],
                            "u": ["integerValue": String(until)]
                        ]
                    ],
                    "updateTransforms": [
                        ["fieldPath": "t", "setToServerValue": "REQUEST_TIME"]
                    ]
                ]
            ]
        ]
        self.send(url, method: "POST", body: body, completion: { result, status in
            if result != nil {
                ChitgramBadges.shared.setOwn(userId: userId, badge: ChitgramBadges.Badge(emoji: emoji, until: until))
                completion?(nil)
            } else if let status {
                completion?("HTTP \(status)")
            } else {
                completion?("ERROR")
            }
        })
    }
}
