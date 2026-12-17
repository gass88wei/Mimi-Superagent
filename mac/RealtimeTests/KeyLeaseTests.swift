// d=$(mktemp -d)
// swiftc -module-cache-path "$d/cache" -swift-version 5 -target arm64-apple-macos12 -D MIMI_REALTIME -D MIMI_FRAME_TESTS mac/Realtime/KeyLease.swift mac/RealtimeTests/KeyLeaseTests.swift -o "$d/test"
// "$d/test"                 # memory only
// "$d/test" --keychain-process-test # same assertions across separate processes
// "$d/test" --keychain-test # separate opt-in, unique service, dummy data
#if MIMI_REALTIME && MIMI_FRAME_TESTS
import Foundation

@available(macOS 14.0, *)
@main @MainActor struct KeyLeaseTests {
    enum Failure: Error { case mismatch }
    static func check(_ value: Bool) throws {
        if !value { throw Failure.mismatch }
    }

    enum Step: String, CaseIterable {
        case save, beforeExpiry, expire, replace, verifyReplacement, forget, verifyEmpty
    }

    static func run(_ step: Step, id: UUID) throws {
        let store = RTKeyLease.isolatedTestStore(id)
        let start = Date(timeIntervalSince1970: 1800000000)
        var clock = start
        @MainActor func fresh() -> RTKeyLease {
            RTKeyLease(store: store, now: { clock }, schedule: { _, _ in })
        }
        let first = "dummy-a-" + id.uuidString
        let second = "dummy-b-" + id.uuidString
        switch step {
        case .save:
            try check(store.read() == nil)
            try fresh().save(first)
        case .beforeExpiry:
            clock += 7199
            let reader = fresh()
            try check(reader.load() == first && reader.expiresAt == start + 7200)
        case .expire:
            clock += 7200
            try check(store.read() != nil)
            try check(fresh().load() == nil && store.read() == nil)
        case .replace:
            clock += 7201
            try fresh().save(first)
            guard let stale = try store.read()?.0 else { throw Failure.mismatch }
            clock += 10
            try fresh().save(second)
            clock += 7190
            try store.remove(stale)
        case .verifyReplacement:
            clock += 14401
            try check(fresh().load() == second)
        case .forget:
            clock += 14402
            try check(fresh().load() == second)
            try fresh().clear()
        case .verifyEmpty:
            clock += 14403
            try check(store.read() == nil && fresh().load() == nil)
        }
    }

    static func keychain(processes: Bool) throws {
        let id = UUID()
        let store = RTKeyLease.isolatedTestStore(id)
        try check(store.read() == nil)
        do {
            for step in Step.allCases {
                if processes {
                    let child = Process()
                    child.executableURL = Bundle.main.executableURL
                    child.arguments = ["--keychain-test", "--child", id.uuidString, step.rawValue]
                    try child.run()
                    child.waitUntilExit()
                    try check(child.terminationReason == .exit && child.terminationStatus == 0)
                } else {
                    try run(step, id: id)
                }
            }
            try check(store.read() == nil)
        } catch {
            try store.remove(nil)
            try check(store.read() == nil)
            throw error
        }
    }

    static func main() throws {
        let args = Array(CommandLine.arguments.dropFirst())
        if args == ["--keychain-test"] || args == ["--keychain-process-test"] {
            return try keychain(processes: args[0] == "--keychain-process-test")
        }
        if args.count == 4, args.prefix(2) == ["--keychain-test", "--child"],
           let id = UUID(uuidString: args[2]), let step = Step(rawValue: args[3]) {
            return try run(step, id: id)
        }
        try check(args.isEmpty)
        var item: (UUID, Data)?
        let start = Date(timeIntervalSince1970: 1800000000)
        var clock = start
        var jobs: [(TimeInterval, @MainActor () -> Void)] = []
        var reads = 0
        let store = RTKeyLease.Store(read: { reads += 1; return item }, write: { old, next, bytes in
            try check(item?.0 == old)
            item = (next, bytes)
        }, remove: { token in
            if token == nil || token == item?.0 { item = nil }
        })
        @MainActor func launch() -> RTKeyLease {
            RTKeyLease(store: store, now: { clock }, schedule: { jobs.append(($0, $1)) })
        }
        let a = launch()
        try check(a.load() == nil)
        try a.save("first")
        try check(a.expiresAt == start + 7200)
        clock += 7199
        let b = launch()
        try check(b.load() == "first")
        try check(b.expiresAt == start + 7200 && jobs.last?.0 == 1)
        clock += 1
        try check(launch().load() == nil && item == nil)
        try a.save("second")
        clock += 4
        try check(a.load() == "second")
        clock -= 1
        try check(launch().load() == nil && item == nil)
        try a.save("third")
        clock -= 1
        try check(a.expiresAt == nil && item == nil)
        try a.save("old")
        let stale = jobs.last!.1
        clock += 10
        try b.save("new")
        clock += 7190
        stale()
        try check(item != nil)
        clock += 10
        jobs.last!.1()
        try check(item == nil)
        try a.save("clear")
        try a.clear()
        try a.clear()
        try check(a.load() == nil && a.expiresAt == nil)
        try a.save("prior")
        let oldTimer = jobs.last!.1
        let saved = try b.save("persistent", untilForgotten:true)
        try check(saved.expiry == nil)
        oldTimer()
        clock += 86400
        reads = 0
        let restored = try launch().current()
        try check(restored?.key == "persistent" && restored?.expiry == nil && reads == 1)
        try b.clear()
        try check(launch().load() == nil)
        try check(!a.retainExisting())
        try a.save("migrate")
        let scheduled = jobs.last!.1
        try check(launch().retainExisting())
        scheduled()
        clock += 7201
        try check(launch().load() == "migrate")
        try check(launch().retainExisting(untilForgotten:false))
        clock += 500
        try check(launch().retainExisting(untilForgotten:false))
        clock += 6700
        try check(launch().current() == nil)
        var faulty = store
        var attempts = 0
        faulty.remove = { token in
            attempts += 1
            if attempts == 1 { throw Failure.mismatch }
            try store.remove(token)
        }
        let retry = RTKeyLease(store:faulty, now:{clock}, schedule:{jobs.append(($0,$1))})
        try retry.save("retry")
        clock += 7200
        jobs.last!.1()
        try check(item != nil && jobs.last!.0 == 60)
        jobs.last!.1()
        try check(item == nil && attempts == 2)
        print("Keychain policy, single read and expiry (memory store) PASS")
    }
}
#endif
