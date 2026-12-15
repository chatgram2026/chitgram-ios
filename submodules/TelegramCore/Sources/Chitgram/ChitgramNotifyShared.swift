import Foundation
import Postbox
import SwiftSignalKit

// MARK: - Silence non-contacts (Android ChatSounds "Kontaktda yo'qlarni jim qilish")

// The switch lives in ChitgramPreferences (`silence_non_contacts`) and the main app keeps every account's contact ids
// beside it (`chitgram_contacts_<account record id>`), both in the app group's defaults, so the notification extension
// can tell a contact from a stranger without opening the account's storage. Until the main app has written an
// account's contacts once, nothing is silenced for it; and the main app writes them only after the server has answered
// for the contact list (`chitgramContactsSynced`), so right after a login nobody looks like a stranger (Android 1.0.17:
// `contactsLoaded`). Telegram's own chat with the login codes (777000) is never silenced.

private let chitgramSilenceKey = "silence_non_contacts"
private let chitgramServiceUserId: Int64 = 777000

/// The accounts whose contact list is known to be whole since the app started. Main queue only.
private var chitgramSyncedContacts = Set<PeerId>()
private let chitgramSyncedContactsPromise = ValuePromise<Set<PeerId>>(Set(), ignoreRepeated: true)

/// The server has answered for the account's contact list, and what it sent is stored (syncContactsOnce).
func chitgramContactsDidSync(accountPeerId: PeerId) {
    Queue.mainQueue().async {
        chitgramSyncedContacts.insert(accountPeerId)
        chitgramSyncedContactsPromise.set(chitgramSyncedContacts)
    }
}

/// Whether the account's contact list has been checked with the server since the app started.
public func chitgramContactsSynced(accountPeerId: PeerId) -> Signal<Bool, NoError> {
    return chitgramSyncedContactsPromise.get()
    |> map { accounts -> Bool in
        return accounts.contains(accountPeerId)
    }
    |> distinctUntilChanged
}

/// The defaults key of an account's contact ids.
public func chitgramContactsDefaultsKey(accountRecordId: Int64) -> String {
    return "chitgram_contacts_\(accountRecordId)"
}

/// The app group's defaults as each process names them: the app is `com.chitgram.app`, an extension
/// `com.chitgram.app.<Extension>`, and the group is named after the app in both (as NovagramShowDeletedMessages reads).
private func chitgramSharedDefaults() -> [UserDefaults] {
    guard let bundleId = Bundle.main.bundleIdentifier, !bundleId.isEmpty else {
        return []
    }
    var names = ["group.\(bundleId)"]
    if let lastDotRange = bundleId.range(of: ".", options: [.backwards]) {
        names.append("group.\(String(bundleId[..<lastDotRange.lowerBound]))")
    }
    return names.compactMap { UserDefaults(suiteName: $0) }
}

/// Whether a notification from the private chat `peerId` must arrive without sound: the switch is on and the person
/// is not among the account's contacts. Any process, any thread.
public func chitgramShouldSilenceNonContact(accountRecordId: Int64, peerId: PeerId) -> Bool {
    if peerId.namespace != Namespaces.Peer.CloudUser || peerId.id._internalGetInt64Value() == chitgramServiceUserId {
        return false
    }
    let suites = chitgramSharedDefaults()
    if !suites.contains(where: { $0.bool(forKey: chitgramSilenceKey) }) {
        return false
    }
    let key = chitgramContactsDefaultsKey(accountRecordId: accountRecordId)
    let id = peerId.toInt64()
    var known = false
    for suite in suites {
        if let ids = suite.array(forKey: key) as? [NSNumber] {
            known = true
            if ids.contains(where: { $0.int64Value == id }) {
                return false
            }
        }
    }
    return known
}
