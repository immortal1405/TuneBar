import Darwin
import Foundation
import Security

struct LastFMCredentials: Codable, Sendable {
    let keys: LastFMKeys
    var session: LastFMSession?
}

struct KeychainStore<Value: Codable & Sendable>: Sendable {
    let load: @Sendable () throws -> Value?
    let save: @Sendable (Value?) throws -> Void

    static func live(service: String, account: String = "credentials") -> Self {
        Self(load: {
            var query = Self.identity(service: service, account: account)
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var item: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &item)
            if status == errSecItemNotFound { return nil }
            try check(status)
            guard let data = item as? Data else { throw StorageError() }
            return try JSONDecoder().decode(Value.self, from: data)
        }, save: { credentials in
            let query = Self.identity(service: service, account: account)
            guard let credentials else {
                let status = SecItemDelete(query as CFDictionary)
                if status != errSecItemNotFound { try check(status) }
                return
            }
            let data = try JSONEncoder().encode(credentials)
            let values = [kSecValueData as String: data]
            let status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
            if status == errSecItemNotFound {
                var newItem = query
                newItem[kSecValueData as String] = data
                try check(SecItemAdd(newItem as CFDictionary, nil))
            } else {
                try check(status)
            }
        })
    }

    private static func identity(service: String, account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    private static func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else { throw StorageError() }
    }

    private struct StorageError: Error {}
}

typealias LastFMKeychain = KeychainStore<LastFMCredentials>

extension KeychainStore where Value == LastFMCredentials {
    static let live = Self.live(service: "local.tunebar.app.lastfm")
}

struct ScrobbleOutbox {
    struct Entry: Codable, Equatable, Sendable {
        let play: Scrobble
        let account: String
        var attempts = 0
        var eligibleAt = Date.distantPast
        var uncertain = false
    }

    enum StorageError: Error { case full }

    let file: URL
    private(set) var entries: [Entry] = []

    static var defaultFile: URL {
        URL.applicationSupportDirectory.appending(path: "TuneBar/LastFM/outbox.json")
    }

    final class Lease {
        enum LockError: Error { case busy }

        private let descriptor: Int32

        init(outboxFile: URL) throws {
            let directory = outboxFile.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            // The outbox is replaced atomically. Lock its stable sibling instead of the JSON file.
            let lockFile = outboxFile.appendingPathExtension("lock")
            let descriptor = try lockFile.withUnsafeFileSystemRepresentation { path in
                guard let path else { throw POSIXError(.EINVAL) }
                return open(path, O_CREAT | O_CLOEXEC | O_RDWR | O_NOFOLLOW, 0o600)
            }
            guard descriptor >= 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
                let code = POSIXErrorCode(rawValue: errno) ?? .EIO
                close(descriptor)
                if code == .EWOULDBLOCK { throw LockError.busy }
                throw POSIXError(code)
            }
            self.descriptor = descriptor
        }

        deinit { close(descriptor) }
    }

    mutating func load() throws {
        do {
            entries = try JSONDecoder().decode([Entry].self, from: Data(contentsOf: file))
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            entries = []
        }
    }

    mutating func enqueue(_ play: Scrobble, account: String) throws {
        guard !entries.contains(where: { $0.play.id == play.id }) else { return }
        guard entries.count < 5_000 else { throw StorageError.full }
        try commit(entries + [Entry(play: play, account: account)])
    }

    mutating func update(_ entry: Entry) throws {
        guard let index = entries.firstIndex(where: { $0.play.id == entry.play.id }) else { return }
        var updated = entries
        updated[index] = entry
        try commit(updated)
    }

    mutating func remove(_ id: UUID) throws {
        try commit(entries.filter { $0.play.id != id })
    }

    mutating func clear(account: String) throws {
        let remaining = entries.filter { $0.account != account }
        if remaining != entries { try commit(remaining) }
    }

    mutating func releaseHeld(account: String, excluding active: UUID?, now: Date) throws {
        let updated = entries.map { entry in
            guard entry.account == account, entry.uncertain, entry.play.id != active else { return entry }
            var retry = entry
            retry.uncertain = false
            retry.eligibleAt = now
            return retry
        }
        if updated != entries { try commit(updated) }
    }

    private mutating func commit(_ updated: [Entry]) throws {
        let directory = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(updated).write(to: file, options: .atomic)
        entries = updated
    }
}
