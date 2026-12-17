#if MIMI_REALTIME
import Foundation
import Security

@available(macOS 14.0, *)
@MainActor final class RTKeyLease {
    static let shared = RTKeyLease(service: "com.mimi.realtime.deepseek.lease.v1")
    private static let lifetime: TimeInterval = 7200
    private enum Failure: Error { case invalid, storage(OSStatus) }

    struct Entry: Codable {
        let key: String
        let saved: Date
        var seen: Date
        // Absent in v1 entries: an existing lease always keeps its original deadline.
        var untilForgotten: Bool? = nil
        var expiry: Date? { untilForgotten == true ? nil : saved.addingTimeInterval(7200) }
    }

    // Rotate the match token on every write, including clock checkpoints.
    struct Store {
        var read: () throws -> (UUID, Data)?
        var write: (UUID?, UUID, Data) throws -> Void
        var remove: (UUID?) throws -> Void
    }

    private let store: Store
    private let now: () -> Date
    private let schedule: (TimeInterval, @escaping @MainActor () -> Void) -> Void
    private var pending: UUID?
    private var currentToken: UUID?

    init(store: Store, now: @escaping () -> Date,
         schedule: @escaping (TimeInterval, @escaping @MainActor () -> Void) -> Void) {
        self.store = store
        self.now = now
        self.schedule = schedule
    }

    private convenience init(service: String) {
        self.init(store: Self.login(service), now: Date.init) { delay, run in
            DispatchQueue.main.asyncAfter(wallDeadline: .now() + delay) { run() }
        }
    }

    #if MIMI_FRAME_TESTS
    static func isolatedTestStore(_ id: UUID = UUID()) -> Store {
        login("com.mimi.realtime.deepseek.test." + id.uuidString)
    }
    #endif

    @discardableResult func save(_ key: String, untilForgotten: Bool = false) throws -> Entry {
        guard !key.isEmpty, key.utf8.allSatisfy({ 33...126 ~= $0 }) else { throw Failure.invalid }
        let old = try store.read()?.0
        let date = now()
        let entry = Entry(key: key, saved: date, seen: date, untilForgotten: untilForgotten ? true : nil)
        let token = UUID()
        try store.write(old, token, JSONEncoder().encode(entry))
        if untilForgotten { pending = nil } else { arm(token, Self.lifetime) }
        return entry
    }

    // Explicit UI action only. Match the exact record the user elected to keep.
    func retainExisting(untilForgotten: Bool = true) throws -> Bool {
        guard let entry = try current() else { return false }
        guard (entry.untilForgotten == true) != untilForgotten else { return true }
        let date = now()
        guard let old = currentToken, entry.expiry.map({ date < $0 }) ?? true else { return false }
        let updated = Entry(key:entry.key, saved:date, seen:date, untilForgotten:untilForgotten ? true : nil)
        let token = UUID()
        try store.write(old, token, JSONEncoder().encode(updated))
        if untilForgotten { pending = nil } else { arm(token, Self.lifetime) }
        return true
    }

    func clear() throws {
        try store.remove(nil)
        pending = nil
    }

    func load() throws -> String? { try current()?.key }
    var expiresAt: Date? { try? current()?.expiry }

    func current() throws -> Entry? {
        guard let (token, bytes) = try store.read() else { return nil }
        let date = now()
        guard var entry = try? JSONDecoder().decode(Entry.self, from: bytes),
              entry.saved <= entry.seen, entry.expiry.map({ entry.seen <= date && date < $0 }) ?? true,
              !entry.key.isEmpty, entry.key.utf8.allSatisfy({ 33...126 ~= $0 })
        else {
            try store.remove(token)
            pending = nil
            return nil
        }
        currentToken = token
        guard let expiry = entry.expiry else { pending = nil; return entry }
        if date > entry.seen {
            entry.seen = date
            let next = UUID()
            try store.write(token, next, JSONEncoder().encode(entry))
            currentToken = next
            arm(next, expiry.timeIntervalSince(date))
        } else if pending != token {
            arm(token, expiry.timeIntervalSince(date))
        }
        return entry
    }

    private func arm(_ token: UUID, _ delay: TimeInterval) {
        pending = token
        schedule(delay) { [weak self] in
            guard let self, self.pending == token else { return }
            do {
                try self.store.remove(token)
                self.pending = nil
            } catch {
                self.arm(token, 60)
            }
        }
    }

    // Explicit file keychain selection keeps this out of the synchronizable
    // data-protection keychain and avoids depending on the default search list.
    private static func login(_ service: String) -> Store {
        typealias Attributes = [String: Any]
        func check(_ status: OSStatus) throws {
            if status != errSecSuccess { throw Failure.storage(status) }
        }
        func query(_ token: UUID? = nil, adding: Bool = false) throws -> Attributes {
            var chain: SecKeychain?
            let path = NSHomeDirectory() + "/Library/Keychains/login.keychain-db"
            try check(SecKeychainOpen(path, &chain))
            guard let chain else { throw Failure.invalid }
            var q: Attributes = [kSecClass as String: kSecClassGenericPassword,
                                 kSecAttrService as String: service,
                                 kSecAttrAccount as String: "deepseek"]
            if adding { q[kSecUseKeychain as String] = chain }
            else { q[kSecMatchSearchList as String] = [chain] }
            if let token { q[kSecAttrGeneric as String] = Data(token.uuidString.utf8) }
            return q
        }
        return Store(read: {
            var q = try query()
            q[kSecReturnAttributes as String] = true
            q[kSecReturnData as String] = true
            var result: CFTypeRef?
            let status = SecItemCopyMatching(q as CFDictionary, &result)
            if status == errSecItemNotFound { return nil }
            try check(status)
            guard let item = result as? Attributes,
                  let bytes = item[kSecValueData as String] as? Data,
                  let tag = item[kSecAttrGeneric as String] as? Data,
                  let token = UUID(uuidString: String(decoding: tag, as: UTF8.self))
            else { throw Failure.invalid }
            return (token, bytes)
        }, write: { old, token, bytes in
            let fields: Attributes = [kSecValueData as String: bytes,
                                      kSecAttrGeneric as String: Data(token.uuidString.utf8)]
            if let old {
                try check(SecItemUpdate(try query(old) as CFDictionary, fields as CFDictionary))
            } else {
                var item = try query(adding: true)
                item.merge(fields) { _, new in new }
                try check(SecItemAdd(item as CFDictionary, nil))
            }
        }, remove: { token in
            let status = SecItemDelete(try query(token) as CFDictionary)
            if status != errSecItemNotFound { try check(status) }
        })
    }
}
#endif
