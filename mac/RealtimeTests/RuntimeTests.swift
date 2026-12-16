// Compile with Runtime.swift alone, excluding production Surface and Model.
import Foundation
import QuartzCore

@available(macOS 14.0, *)
struct RTFrame: @unchecked Sendable {
    let seq: Int
    let scene: Int
    var outside = 0
    let width = 100, height = 100
    let shown = CACurrentMediaTime(), received = CACurrentMediaTime()
    func changed(from old: Self) -> Bool { scene != old.scene || outside != old.outside }
    func agrees(with newer: Self, x: Int, y: Int) -> Bool { scene == newer.scene }
}

@available(macOS 14.0, *)
struct RTDecision: Sendable {
    let op: String
    let x: Int
    let y: Int
    let timings: [String: Double]
}

@available(macOS 14.0, *)
@MainActor final class RTModel {
    var network: ((Int, [String: Double]) -> Void)?
    func setNetworkSink(_ sink: @escaping (Int, [String: Double]) -> Void) {
        network = sink
    }
    var calls = [Int]()
    var answer: CheckedContinuation<RTDecision, Never>?
    func decide(goal: String, frame: RTFrame) async throws -> RTDecision {
        calls.append(frame.seq)
        return await withCheckedContinuation { answer = $0 }
    }
    func click(_ x: Int = 1, op: String = "click") {
        answer?.resume(returning: RTDecision(op: op, x: x, y: 2, timings: ["first_token": CACurrentMediaTime()]))
        answer = nil
    }
    func cancel() { click() }
}

@available(macOS 14.0, *)
@MainActor final class RTSurface {
    var frame: ((RTFrame) -> Void)!
    var takeover: ((String) -> Void)!
    var posts = [Int]()
    var callbacks = [(Bool, Double) -> Void]()
    var cancelled = false
    func start(onFrame: @escaping (RTFrame) -> Void, onStop: @escaping (String) -> Void) async throws {
        frame = onFrame
        takeover = onStop
    }
    func post(x: Int, y: Int, source: RTFrame, completion: @escaping (Bool, Double) -> Void) throws {
        precondition(!cancelled)
        posts.append(source.seq)
        callbacks.append(completion)
    }
    func cancel() { cancelled = true }
    func stop() {}
}

@available(macOS 14.0, *)
@main @MainActor struct RuntimeTests {
    static func until(_ ready: () -> Bool, line: UInt = #line) async {
        let end = CACurrentMediaTime() + 2
        while !ready() {
            precondition(CACurrentMediaTime() < end, "timeout", line: line)
            await Task.yield()
        }
    }

    static func main() async throws {
        let s = RTSurface(), m = RTModel()
        var events = [[String: Any]]()
        var approval: CheckedContinuation<Bool, Never>?
        let r = RTRuntime(surface: s, model: m, goal: "test", limit: 2, seconds: 10,
                          emit: { events.append($0) }, confirm: { _, _ in
            if m.calls.count == 2 { return await withCheckedContinuation { approval = $0 } }
            return true
        })
        try await r.start()
        s.frame(RTFrame(seq: 1, scene: 1))
        await until { m.calls == [1] }
        s.frame(RTFrame(seq: 2, scene: 2))
        s.frame(RTFrame(seq: 3, scene: 3))
        await until { events.last?["seq"] as? Int == 3 }
        precondition(events.filter { $0["kind"] as? String == "frame" }.count == 2)
        m.click()
        await until { m.calls == [1,3] }
        m.click()
        await until { approval != nil }
        s.frame(RTFrame(seq: 4, scene: 4))
        await until { events.last?["seq"] as? Int == 4 }
        approval?.resume(returning: true)
        await until { m.calls == [1,3,4] }
        precondition(s.posts.isEmpty)
        m.click()
        await until { s.posts == [4] }
        s.frame(RTFrame(seq: 5, scene: 4))
        await until { events.last?["seq"] as? Int == 5 }
        s.frame(RTFrame(seq: 6, scene: 6))
        await until { m.calls == [1,3,4,6] }
        m.click(50)
        await until { s.posts == [4,6] }
        // Both actions posted before either receipt or network statistics.
        precondition(s.callbacks.count == 2)
        m.network?(4, ["elapsed": 2, "seq": 99, "bad": .nan])
        await until { events.last?["kind"] as? String == "network" }
        precondition(events.last?["seq"] as? Int == 4 && events.last?["elapsed"] as? Double == 2)
        precondition(events.last?["bad"] == nil)
        s.frame(RTFrame(seq: 7, scene: 7))
        s.callbacks.reversed().forEach { $0(true, CACurrentMediaTime()) }
        await until { s.cancelled }
        precondition(events.last?["reason"] as? String == "limit" && m.calls.count == 4)
        precondition(events.allSatisfy { $0["at"] is Double })
        precondition(events.filter { $0["kind"] as? String == "receipt" }.count == 2)

        let count = events.count
        m.network?(6, ["elapsed": 3])
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        precondition(events.count == count)

        let late = RTSurface(), delayed = RTModel()
        let cancelled = RTRuntime(surface: late, model: delayed, goal: "test", limit: 2,
                                  seconds: 5, emit: { events.append($0) }, confirm: { _, _ in true })
        try await cancelled.start()
        late.frame(RTFrame(seq: 1, scene: 1))
        await until { delayed.answer != nil }
        delayed.click()
        await until { late.callbacks.count == 1 }
        late.frame(RTFrame(seq: 2, scene: 2))
        await until { delayed.calls == [1, 2] && delayed.answer != nil }
        cancelled.stop("cancel")
        let stoppedCount = events.count
        late.callbacks[0](false, 0)
        delayed.network?(1, ["elapsed": 4])
        late.frame(RTFrame(seq: 3, scene: 3))
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        precondition(events.count == stoppedCount && late.posts == [1])

        for reason in ["takeover", "deadline", "post_failed"] {
            let surface = RTSurface(), model = RTModel()
            var stops = [String]()
            let loop = RTRuntime(surface: surface, model: model, goal: "test", limit: 3,
                                 seconds: reason == "deadline" ? 0.1 : 5,
                                 emit: { if let why = $0["reason"] as? String { stops.append(why) } },
                                 confirm: { _, _ in true })
            try await loop.start()
            surface.frame(RTFrame(seq: 1, scene: 1))
            await until { model.answer != nil }
            if reason == "takeover" { surface.takeover(reason) }
            if reason == "post_failed" {
                model.click()
                await until { surface.callbacks.count == 1 }
                for seq in 2...1000 { surface.frame(RTFrame(seq: seq, scene: seq)) }
                await until { model.calls == [1, 1000] && model.answer != nil }
                // Reject the first post while the next inference is active.
                // cancel() returns a late click which must never be posted.
                surface.callbacks[0](false, 0)
            }
            await until { surface.cancelled }
            loop.stop("duplicate")
            await Task.yield()
            precondition(stops == [reason] && surface.posts.count == (reason == "post_failed" ? 1 : 0))
        }
        try await speech()
        try await repeatPoint()
        try await returningTarget()
        try await unresolvedLimit()
        print("RuntimeTests PASS")
    }

    static func speech() async throws {
        for mode in ["same", "alias", "inflight", "changed", "done", "cancel", "confirm", "stop"] {
            let s = RTSurface(), m = RTModel()
            var events = [[String: Any]]()
            var approval: CheckedContinuation<Bool, Never>?
            func count(_ kind: String) -> Int {
                events.filter { $0["kind"] as? String == kind }.count
            }
            let r = RTRuntime(surface: s, model: m, goal: "", limit: 5, seconds: 10,
                              emit: { events.append($0) }, confirm: { _, _ in
                if mode == "confirm" && m.calls.count == 1 {
                    return await withCheckedContinuation { approval = $0 }
                }
                return true
            })
            try await r.start()
            s.frame(RTFrame(seq: 1, scene: 1))
            await until { count("frame") == 1 }
            for text in ["点", "点击蓝色", "点击蓝色圆两次", "点击蓝色圆然后发送"] {
                r.updateIntent(text, final: false)
                await Task.yield()
            }
            precondition(m.calls.isEmpty)
            r.updateIntent("点击蓝色圆", final: false)
            await until { m.answer != nil }
            if mode == "stop" {
                r.updateIntent("別點", final: false)
                precondition(s.cancelled && s.posts.isEmpty)
                continue
            }
            if mode == "inflight" {
                r.updateIntent("点击藍色圓點", final: true)
                m.click()
            } else if mode == "cancel" {
                r.updateIntent("点击红", final: false)
                precondition(count("cancellation") == 1 && !s.cancelled)
                r.updateIntent("点击红色圆", final: true)
                m.click()
            } else {
                m.click(op: mode == "done" ? "done" : "click")
                await until { count("decision") == 1 }
                precondition(s.posts.isEmpty && approval == nil && count("authorized") == 0)
                s.frame(RTFrame(seq: 2, scene: mode == "changed" ? 2 : 1, outside: 1))
                await until { count("frame") == 2 }
                r.updateIntent(mode == "same" ? "点击蓝色圆" : "点击藍色圓點", final: true)
                if mode == "confirm" {
                    await until { approval != nil }
                    r.updateIntent("点击绿色方块", final: true)
                    approval?.resume(returning: true)
                }
            }
            if !["same", "alias", "inflight"].contains(mode) {
                await until { m.calls.count == 2 && m.answer != nil }
                precondition(s.posts.isEmpty && count("stale") == 1)
                m.click()
            }
            await until { s.posts.count == 1 }
            let earlyDown = CACurrentMediaTime()
            await until { CACurrentMediaTime() > earlyDown }
            s.frame(RTFrame(seq: 3, scene: 3))
            await until { events.last?["seq"] as? Int == 3 }
            let observed = mode != "same"
            if mode == "alias" {
                s.frame(RTFrame(seq: 4, scene: 1))
                await until { events.last?["seq"] as? Int == 4 }
                precondition(!s.cancelled && count("feedback") == 0)
                s.callbacks[0](true, earlyDown)
            } else {
                s.callbacks[0](true, CACurrentMediaTime())
                await until { count("receipt") == 1 }
                precondition(!s.cancelled && count("feedback") == 0)
                if observed { s.frame(RTFrame(seq: 4, scene: 4)) }
            }
            await until { s.cancelled }
            precondition(count("visual_feedback_observed") == (observed ? 1 : 0))
            precondition(count("visual_feedback_unknown") == (observed ? 0 : 1))
            precondition(s.posts.count == 1 && events.last?["reason"] as? String == "done")
            precondition(count("authorized") == 1 && count("receipt") == 1 && count("feedback") == (observed ? 1 : 0))
            precondition(count("first_token") == count("decision") && count("request_started") == m.calls.count)
            let revision = mode == "cancel" || mode == "confirm" ? 7 : 6
            for event in events where ["authorized","post","receipt"].contains(event["kind"] as? String ?? "") {
                precondition(event["intent_version"] as? Int == revision)
            }
            precondition(!String(describing: events).contains("点击"))
        }
    }

    static func returningTarget() async throws {
        let s = RTSurface(), m = RTModel()
        var events = [[String: Any]]()
        let r = RTRuntime(surface: s, model: m, goal: "test", limit: 2, seconds: 10,
                          emit: { events.append($0) }, confirm: { _, _ in true })
        try await r.start()
        s.frame(RTFrame(seq: 1, scene: 1))
        await until { m.answer != nil }
        m.click(40)
        await until { s.posts == [1] }
        let down = CACurrentMediaTime()
        await until { CACurrentMediaTime() > down }
        s.frame(RTFrame(seq: 2, scene: 1, outside: 1))
        await until { m.answer != nil }
        m.click(43)
        await until { events.last?["duplicate"] as? Bool == true }
        precondition(s.posts == [1])
        s.callbacks[0](true, down)
        s.frame(RTFrame(seq: 3, scene: 2))
        await until { m.calls.last == 3 && m.answer != nil }
        precondition(events.contains { $0["kind"] as? String == "feedback" && $0["frame_seq"] as? Int == 3 })
        s.frame(RTFrame(seq: 4, scene: 1))
        await until { events.last?["seq"] as? Int == 4 }
        m.click(op: "done")
        await until { m.calls.last == 4 && m.answer != nil }
        m.click(40)
        await until { s.posts == [1,4] }
        s.callbacks[1](true, CACurrentMediaTime())
        await until { s.cancelled }
    }

    static func unresolvedLimit() async throws {
        let s = RTSurface(), m = RTModel()
        var reason: String?
        let r = RTRuntime(surface: s, model: m, goal: "test", limit: 20, seconds: 10,
                          emit: { if let value = $0["reason"] as? String { reason = value } },
                          confirm: { _, _ in true })
        try await r.start()
        for i in 0..<9 {
            s.frame(RTFrame(seq: i + 1, scene: 1, outside: i))
            await until { m.answer != nil }
            m.answer?.resume(returning: RTDecision(op: "click", x: i % 3 * 30,
                                                    y: i / 3 * 30, timings: [:]))
            m.answer = nil
            await until { s.cancelled || s.posts.count == i + 1 }
            if !s.cancelled { s.callbacks[i](true, CACurrentMediaTime()) }
        }
        precondition(reason == "unresolved_limit" && s.posts.count == 8)
    }

    static func repeatPoint() async throws {
        let s = RTSurface(), m = RTModel()
        var events = [[String: Any]]()
        let r = RTRuntime(surface: s, model: m, goal: "test", limit: 2, seconds: 10,
                          emit: { events.append($0) }, confirm: { _, _ in true })
        try await r.start()
        s.frame(RTFrame(seq: 1, scene: 1))
        await until { m.answer != nil }
        m.click()
        await until { s.posts == [1] }
        s.callbacks[0](true, CACurrentMediaTime())
        s.frame(RTFrame(seq: 2, scene: 1, outside: 1))
        await until { m.answer != nil }
        m.click()
        await until { events.last?["duplicate"] as? Bool == true }
        precondition(s.posts == [1])
        s.frame(RTFrame(seq: 3, scene: 2))
        await until { m.answer != nil }
        m.click()
        await until { s.posts == [1,3] }
        precondition(events.filter { $0["kind"] as? String == "feedback" }.count == 1)
        s.callbacks[1](true, CACurrentMediaTime())
        await until { s.cancelled }
    }
}
