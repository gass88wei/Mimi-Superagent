// Use run.sh. The Runtime suite links the production schedulers against controlled I/O ports.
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
struct RTCommand: Sendable, Equatable {
    let op: String
    var x = 0, y = 0, x2 = 0, y2 = 0, dx = 0, dy = 0
    var text = "", modifiers = [String](), callID = ""
    var dispatch: String? = nil
    var spatial: [String:Double]? = nil
    var independentClick: Bool {
        op == "click" && modifiers.isEmpty && (dispatch == "independent" || dispatch == "independent_last")
    }
}

@available(macOS 14.0, *)
struct RTDecision: Sendable {
    let op: String
    let x: Int
    let y: Int
    let timings: [String: Double]
    var commands = [RTCommand]()
}

@available(macOS 14.0, *)
@MainActor final class RTModel {
    var high = false, onDemand = false, gridOnly = false
    func stopReason(_ error: Error) -> String { "model_failed" }
    typealias Sink = AsyncThrowingStream<[RTCommand], Error>.Continuation
    private var channels = [Int:Sink]()
    private var commands = [Int:[RTCommand]]()
    var observations = [Int:String]()
    private var current = 0
    var items: Sink? { channels[current] }
    func yieldCommands(_ batch: [RTCommand]) { emit(batch,request:current) }
    func emit(_ batch: [RTCommand], request: Int) {
        commands[request,default:[]] += batch
        channels[request]?.yield(batch)
    }
    func finish(request: Int) { channels[request]?.finish() }
    func reject(request: Int) { channels[request]?.finish(throwing:URLError(.badServerResponse)) }
    var receipts = [Int]()
    func noteReceipt(request: Int, action: Int, command: RTCommand, ok: Bool, down: Double) {
        if ok || down > 0 { receipts.append(action) }
    }
    func commit(_ result: RTDecision, completed: Int, request: Int, goal: String) throws {
        precondition(completed <= result.commands.count)
        prefixes.append(completed)
    }
    func flow(goal: String, frame: RTFrame, requestID: Int, observation: String?, sink: Sink) async throws -> RTDecision {
        current = requestID
        observations[requestID] = observation
        channels[requestID] = sink
        calls.append(frame.seq)
        let (signal, end) = AsyncStream<Void>.makeStream()
        sink.onTermination = { _ in end.finish() }
        for await _ in signal {}
        return RTDecision(op:"tools",x:0,y:0,timings:[:],commands:commands[requestID] ?? [])
    }
    var network: ((Int, [String: Double]) -> Void)?
    func setNetworkSink(_ sink: @escaping (Int, [String: Double]) -> Void) {
        network = sink
    }
    var supersedeOnce: (() -> Void)?
    var calls = [Int]()
    var answer: CheckedContinuation<RTDecision, Never>?
    var offered = [Int]()
    var history = [[Int]]()
    var ids = [Int]()
    var cancelled = false
    func preencode(_ frame: RTFrame) { offered.append(frame.seq) }
    func decide(goal: String, frame: RTFrame, requestID: Int = 0, lastClick: [Int] = []) async throws -> RTDecision {
        ids.append(requestID)
        history.append(lastClick)
        calls.append(frame.seq)
        if let replace = supersedeOnce {
            supersedeOnce = nil
            replace()
            network?(frame.seq, ["request_id": Double(requestID), "superseded": 1])
            throw CancellationError()
        }
        return await withCheckedContinuation { answer = $0 }
    }
    func click(_ x: Int = 1, op: String = "click") {
        answer?.resume(returning: RTDecision(op: op, x: x, y: 2, timings: ["first_token": CACurrentMediaTime()]))
        answer = nil
    }
    var prefixes = [Int]()
    func acknowledge(_ commands: [RTCommand], completed: Int) { prefixes.append(completed) }
    func tools(_ commands: [RTCommand]) {
        answer?.resume(returning: RTDecision(op: "tools", x: 0, y: 0, timings: [:], commands: commands))
        answer = nil
    }
    func cancel() { cancelled = true; click() }
}

@available(macOS 14.0, *)
@MainActor final class RTSurface {
    var frame: ((RTFrame) -> Void)!
    var takeover: ((String) -> Void)!
    var posts = [Int]()
    var callbacks = [(Bool, Double) -> Void]()
    var cancelled = false
    func start(onFrame: @escaping (RTFrame) -> Void, onStop: @escaping (String) -> Void) async throws {
        frame = { [weak self] value in self?.lastSeq = value.seq; onFrame(value) }
        takeover = onStop
    }
    var invalidations = 0
    func invalidatePending() { invalidations += 1 }
    var focusOK = true
    var canPipelineClicks = false
    var desktop = false
    var window: UInt32? = 101
    var postedWindows = [UInt32?]()
    func clickScope(_ command: RTCommand, source: RTFrame) -> UInt32? { window }
    var onSnapshot: (() -> Void)?
    func keyboardGuard() -> @MainActor () -> Bool { { self.focusOK } }
    private var lastSeq: Int?
    func snapshot() async throws -> Int? {
        guard let onSnapshot else { return nil }
        onSnapshot()
        return lastSeq
    }
    var native = [String]()
    func post(command: RTCommand, source: RTFrame, clickWindow: UInt32?, focusGuard: (@MainActor () -> Bool)? = nil, motion: @escaping @MainActor (Double, Double, String, Double) -> Void,
              completion: @escaping (Bool, Double) -> Void) throws {
        postedWindows.append(clickWindow)
        native.append(command.op)
        try post(x: command.x, y: command.y, source: source, completion: completion)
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

    static func supersededEncoding() async throws {
        let surface = RTSurface(), model = RTModel()
        var events = [[String: Any]]()
        var drained = false
        let runtime = RTRuntime(surface: surface, model: model, goal: "test", emit: { events.append($0) },
                                confirm: { _, _ in true }, drained: { drained = true })
        try await runtime.start()
        model.supersedeOnce = {
            surface.frame(RTFrame(seq: 2, scene: 2))
            // Returning to the original pixels still requires a first decision.
            surface.frame(RTFrame(seq: 3, scene: 1))
        }
        surface.frame(RTFrame(seq: 1, scene: 1))
        await until { model.calls == [1, 3] }
        precondition(model.ids == [1, 2] && model.history == [[], []])
        model.click()
        await until { surface.posts == [3] }
        surface.callbacks[0](true, CACurrentMediaTime())
        await until { events.contains { $0["kind"] as? String == "receipt" } }
        precondition(!surface.cancelled)
        runtime.stop("manual")
        surface.frame(RTFrame(seq: 4, scene: 4))
        model.network?(3, ["request_id": 2])
        await until { drained }
        precondition(surface.posts == [3] && model.calls == [1, 3])
        precondition(events.contains { $0["reason"] as? String == "manual" })
        let skipped = events.filter { $0["superseded"] as? Double == 1 }
        precondition(skipped.count == 1 && skipped.first?["request_id"] as? Int == 1)
        let validated = events.filter { $0["kind"] as? String == "validated" }
        precondition(validated.count == 1 && validated.first?["action_id"] as? Int == 2)
    }

    static func streamedScheduling() async throws {
        let s = RTSurface(), m = RTModel()
        m.high = true
        let runtime = RTRuntime(surface:s, model:m, goal:"", emit:{ _ in },
                                confirm:{ _,_ in true })
        try await runtime.start()
        s.frame(RTFrame(seq:1,scene:1))
        runtime.updateIntent("点击目标", final:false)
        await until { m.items != nil }
        m.yieldCommands([RTCommand(op:"click",x:30,y:40),RTCommand(op:"typeText",text:"x")])
        for _ in 0..<10 { await Task.yield() }
        precondition(s.posts.isEmpty)
        runtime.updateIntent("点击目标", final:true)
        await until { s.posts.count == 1 }
        precondition(m.calls.count == 1 && m.prefixes.isEmpty)
        s.callbacks[0](true, CACurrentMediaTime())
        await until { s.posts.count == 2 }
        precondition(s.native == ["click","typeText"])
        m.yieldCommands([RTCommand(op:"pressKey",text:"Tab")])
        runtime.updateIntent("换目标", final:true)
        s.callbacks[1](false, 0)
        await until { m.calls.count == 2 }
        precondition(s.posts.count == 2 && !s.cancelled && s.invalidations >= 2)
        precondition(m.receipts == [1] && m.prefixes.isEmpty)
        m.yieldCommands([RTCommand(op:"move",x:70,y:70)])
        await until { s.posts.count == 3 }
        s.callbacks[2](true, CACurrentMediaTime())
        s.frame(RTFrame(seq:2,scene:2))
        m.items?.finish()
        await until { m.prefixes == [1] && m.calls.last == 2 }
        runtime.stop("manual")
        precondition(s.cancelled)
        print("High scheduling offline PASS")
    }

    static func continuousGrid() async throws {
        let s = RTSurface(), m = RTModel()
        m.high = true
        m.gridOnly = true
        var receipts = 0
        let runtime = RTRuntime(surface:s, model:m, goal:"grid", emit:{ event in
            if event["kind"] as? String == "receipt" { receipts += 1 }
        }, confirm:{ _,_ in true })
        try await runtime.start()
        for i in 1...245 {
            s.frame(RTFrame(seq:2*i, scene:i))
            await until { m.calls.count == i }
            m.yieldCommands([RTCommand(op:"click",x:10,y:10)])
            await until { s.posts.count == i }
            s.callbacks[i-1](true, CACurrentMediaTime())
            m.items?.finish()
            await until { m.prefixes.count == i }
            runtime.updateIntent("  ", final:false)
            s.frame(RTFrame(seq:2*i+1, scene:i, outside:1))
            await until { m.offered.last == 2*i+1 }
            precondition(m.calls.count == i && !s.cancelled)
        }
        precondition(receipts == 245 && s.invalidations == 0)
        runtime.stop("manual")
    }

    static func interruptedResponse() async throws {
        let s = RTSurface(), m = RTModel()
        m.high = true
        var reason: String?
        let runtime = RTRuntime(surface:s, model:m, goal:"", emit:{ event in
            if let value = event["reason"] as? String { reason = value }
        }, confirm:{ _,_ in true })
        try await runtime.start()
        s.frame(RTFrame(seq:1,scene:1))
        runtime.updateIntent("输入Ab C", final:false)
        await until { m.items != nil }
        m.yieldCommands([RTCommand(op:"typeText", text:"Ab C")])
        runtime.updateIntent("輸入Ab C", final:true)
        await until { s.posts.count == 1 }
        s.callbacks[0](true, CACurrentMediaTime())
        await until { m.receipts == [1] }
        m.items?.finish(throwing: URLError(.badServerResponse))
        await until { s.cancelled }
        precondition(m.calls == [1] && m.prefixes.isEmpty && m.receipts == [1])
        precondition(reason == "model_failed" && s.posts.count == 1)
    }

    static func conflictAtAuthorization() async throws {
        let s = RTSurface(), m = RTModel()
        m.high = true
        var injected = false
        let runtime = RTRuntime(surface: s, model: m, goal: "test", emit: { row in
            guard row["kind"] as? String == "authorized", row["request_id"] as? Int == 2 else { return }
            injected = true
            s.frame(RTFrame(seq: 3, scene: 3))
            s.frame(RTFrame(seq: 4, scene: 2))
        }, confirm: { _, _ in true })
        try await runtime.start()
        s.frame(RTFrame(seq: 1, scene: 1))
        await until { m.calls == [1] }
        m.emit([RTCommand(op: "click", x: 16, y: 16)], request: 1)
        await until { s.posts == [1] }
        let down = CACurrentMediaTime()
        await until { CACurrentMediaTime() > down }
        s.frame(RTFrame(seq: 2, scene: 2))
        await until { m.calls == [1, 2] }
        m.emit([RTCommand(op: "click", x: 64, y: 64)], request: 2)
        m.finish(request: 2)
        s.callbacks[0](true, down)
        m.finish(request: 1)
        await until { m.calls.count >= 3 || s.posts.count > 1 }
        precondition(injected && s.posts == [1] && m.calls == [1, 2, 4])
        runtime.stop("manual")
    }

    static func races() async throws {
        let click = RTCommand(op:"click", x:5, y:5, callID:"first")
        for mode in ["abandon", "partial", "ondemand", "no_change", "revert", "burst", "revision", "focus", "late", "error"] {
            let s = RTSurface(), m = RTModel()
            m.high = true
            m.gridOnly = mode == "no_change" || mode == "ondemand"
            m.onDemand = mode == "ondemand"
            var events = [[String:Any]]()
            var held: CheckedContinuation<Bool,Never>?
            var drained = false
            func seen(_ kind:String) -> Bool { events.contains { $0["kind"] as? String == kind } }
            let runtime = RTRuntime(surface:s,model:m,goal:"test",emit:{events.append($0)},confirm:{_,_ in
                if mode == "abandon" { return await withCheckedContinuation { held = $0 } }
                return true
            }, drained:{ drained = true })
            try await runtime.start()
            s.frame(RTFrame(seq:1,scene:1))
            await until { m.calls == [1] }
            m.emit([click],request:1)
            await until { seen("enqueued") }
            if mode == "abandon" {
                await until { held != nil }
                runtime.stop("manual")
                held!.resume(returning:true)
                m.finish(request:1)
                await Task.yield()
                precondition(s.posts.isEmpty)
                continue
            }
            if mode == "ondemand" {
                s.frame(RTFrame(seq:2,scene:1))
                await until { m.offered.last == 2 }
                precondition(s.posts.isEmpty)
                m.finish(request:1)
            }
            await until { s.callbacks.count == 1 }
            let down = CACurrentMediaTime()
            switch mode {
            case "late":
                runtime.stop("manual")
                m.network?(1, ["request_id":1])
                await until { seen("network") }
                precondition(!drained)
                s.callbacks[0](true,down)
                await until { drained && seen("receipt") }
                precondition(m.receipts == [1] && s.posts.count == 1)
            case "revision":
                runtime.updateIntent("corrected goal",final:true)
                await until { m.calls.count == 2 }
                m.emit([click],request:2)
                m.finish(request:2)
                s.callbacks[0](true,down)
                await until { seen("stale") }
                precondition(s.posts == [1] && m.receipts == [1])
            case "partial":
                runtime.updateIntent("new",final:true)
                await until { m.calls.count == 2 }
                m.emit([RTCommand(op:"move",x:20,y:30)],request:2)
                s.callbacks[0](false,down)
                await until { s.cancelled }
                precondition(s.posts == [1] && events.contains { $0["reason"] as? String == "partial_input" })
            case "no_change":
                s.onSnapshot = { s.frame(RTFrame(seq:2,scene:1)) }
                m.emit([RTCommand(op:"done",callID:"end")],request:1)
                m.finish(request:1)
                s.callbacks[0](true,down)
                await until { m.calls == [1,2] }
                precondition(m.observations[2]?.contains("(5,5)") == true)
                s.onSnapshot = { s.frame(RTFrame(seq:3,scene:1)) }
                m.emit([click],request:2)
                m.finish(request:2)
                await until { m.calls == [1,2,3] }
                precondition(m.observations[3]?.contains("withheld") == true && s.posts == [1])
                m.emit([click],request:3)
                m.finish(request:3)
                await until { seen("grid_unresolved") }
                precondition(s.posts == [1] && !s.cancelled)
            case "revert", "burst", "error":
                s.frame(RTFrame(seq:2,scene:2))
                await until { m.calls == [1,2] }
                m.emit([RTCommand(op:"move",x:20,y:30)],request:2)
                m.finish(request:2)
                await until { events.contains { $0["kind"] as? String == "decision" && $0["request_id"] as? Int == 2 } }
                if mode != "error" {
                    s.frame(RTFrame(seq:3,scene:3))
                    if mode != "burst" { await until { seen("cancellation") } }
                    s.frame(RTFrame(seq:4,scene:2))
                    await until { m.offered.last == 4 }
                    s.callbacks[0](true,down)
                    m.finish(request:1)
                    await until { m.calls.count == 3 }
                    precondition(m.calls.last == 4 && !seen("promoted"))
                } else {
                    m.reject(request:1)
                    await until { s.cancelled }
                    s.callbacks[0](true,down)
                    await until { m.receipts == [1] }
                }
                precondition(s.posts == [1])
            case "focus":
                s.focusOK = false
                m.emit([RTCommand(op:"typeText",text:"x")],request:1)
                m.finish(request:1)
                s.callbacks[0](true,down)
                await until { seen("stale") }
                precondition(s.posts == [1])
            default:
                s.callbacks[0](true,down)
                await until { m.prefixes == [1] }
                precondition(m.calls == [1])
            }
            runtime.stop("manual")
        }
        print("Cancellation, focus, partial input, stale successor, silent miss and late L1 PASS")
    }

    static func desktopHandoffs() async throws {
        func marked(_ x:Int, y:Int = 10, last:Bool = false) -> RTCommand {
            RTCommand(op:"click", x:x, y:y, callID:"id_\(x)_\(y)",
                      dispatch:last ? "independent_last" : "independent")
        }
        for mode in ["release","switch","overlap","keyboard","parent_error","late_item","revision",
                     "ambiguous","all_targets","terminal","claim","alias","sequence","correct","failed_l1",
                     "dependent","overlap_child","overlap_parent","lost_scope","failed_child"] {
            let s = RTSurface(), m = RTModel()
            m.high = true
            s.desktop = true
            s.canPipelineClicks = true
            var events = [[String:Any]]()
            func saw(_ kind:String, _ id:Int) -> Bool {
                events.contains { $0["kind"] as? String == kind && $0["request_id"] as? Int == id }
            }
            let runtime = RTRuntime(surface:s,model:m,goal: mode == "alias" ? "" : "test",emit:{ row in
                events.append(row)
                if row["kind"] as? String == "authorized" && row["request_id"] as? Int == 2,
                   mode == "claim" || (mode == "lost_scope" && s.posts.count == 2) {
                    s.window = 222
                }
            },confirm:{ _,_ in true })
            try await runtime.start()
            s.frame(RTFrame(seq:1,scene:1))
            if mode == "alias" { runtime.updateIntent("点击目标", final:false) }
            await until { m.calls.count == 1 }
            let pair = mode == "all_targets" || mode == "release"
            if pair { m.emit([marked(5)],request:1) }
            m.emit([marked(48,last:mode != "ambiguous")],request:1)
            if mode == "alias" { runtime.updateIntent("單擊目标",final:true) }
            let count = pair ? 2 : 1
            await until { s.posts.count == count }
            precondition(m.receipts.isEmpty && s.postedWindows == Array(repeating:101, count:count))
            let down = CACurrentMediaTime()
            await until { CACurrentMediaTime() > down }
            s.frame(RTFrame(seq:2,scene:2))
            await until { m.calls == [1,2] }
            if mode == "switch" { s.window = 222 }
            let x = mode == "overlap" ? 50 : mode == "all_targets" ? 6 : 90
            let child = mode == "keyboard" ? RTCommand(op:"pressKey",text:"Tab") : marked(x)
            m.emit([child],request:2)
            let burst = ["sequence","failed_child"].contains(mode)
            let blocked = ["dependent","overlap_child","overlap_parent"].contains(mode)
            if burst || mode == "lost_scope" {
                m.emit([marked(4)],request:2)
                m.emit([marked(90,y:80,last:true)],request:2)
            } else if blocked {
                let middle = mode == "dependent" ? RTCommand(op:"pressKey",text:"Tab") :
                    marked(mode == "overlap_child" ? 88 : 46)
                m.emit([middle,marked(4)],request:2)
            }
            m.finish(request:2)
            await until { saw("decision",2) }
            precondition(s.posts.count == count)
            if pair {
                s.callbacks[1](true,down)
                await until { m.receipts == [2] }
                s.callbacks[1](true,down)
                precondition(s.posts.count == count)
            }
            if mode == "failed_l1" {
                s.callbacks[0](false,0)
                await until { s.cancelled }
                precondition(s.posts.count == 1 && !saw("early_grant",2))
                continue
            }
            s.callbacks[0](true,down)
            await until { m.receipts.count == count }
            if ["switch","overlap","keyboard","ambiguous","all_targets"].contains(mode) {
                m.finish(request:1)
                await until { saw("reconciled",1) }
                precondition(!saw("early_grant",2))
            } else if mode == "claim" {
                await until { saw("stale",2) }
                precondition(s.posts.count == 1 && !saw("post",2))
            } else {
                await until { s.posts.count == count + (burst ? 3 : 1) }
                precondition(saw("early_grant",2) && !saw("decision",1) && m.prefixes.isEmpty)
                precondition(s.posts.last == 2 && s.postedWindows.last! == 101)
                if burst {
                    let early = events.filter { $0["kind"] as? String == "post" && $0["early"] as? Bool == true }
                    precondition(early.compactMap { $0["ordinal"] as? Int } == [0,1,2])
                    precondition(m.receipts == [1])
                    if mode == "failed_child" {
                        s.callbacks[2](false,0)
                        await until { s.cancelled }
                        precondition(m.prefixes.isEmpty && s.posts.count == 4)
                        continue
                    }
                    for i in [3,1,2] { s.callbacks[i](true,CACurrentMediaTime()) }
                    await until { m.receipts == [1,4,2,3] }
                    precondition(m.prefixes.isEmpty)
                    m.finish(request:1)
                    await until { m.prefixes == [1,3] }
                    runtime.stop("manual")
                    continue
                }
                if mode == "lost_scope" { await until { saw("stale",2) } }
                s.callbacks[count](true,CACurrentMediaTime())
                await until { m.receipts.count == count+1 }
                if mode == "correct" {
                    runtime.updateIntent("new goal",final:true)
                    await until { m.calls.count == 3 }
                    m.emit([RTCommand(op:"pressKey",text:"Tab")],request:3)
                    await until { saw("enqueued",3) }
                    precondition(s.posts.count == 2 && m.prefixes.isEmpty)
                    m.finish(request:1)
                    await until { s.posts.count == 3 }
                    precondition(m.prefixes == [1,1] && saw("reconciled",2))
                    s.callbacks[2](true,CACurrentMediaTime())
                } else if mode == "parent_error" || mode == "late_item" || mode == "revision" {
                    if mode == "revision" {
                        runtime.updateIntent("new goal",final:true)
                        await until { m.calls.count == 3 }
                        m.emit([RTCommand(op:"pressKey",text:"Tab")],request:3)
                        await until { saw("enqueued",3) }
                    }
                    if mode == "late_item" { m.emit([marked(3)],request:1) }
                    else { m.reject(request:1) }
                    await until { s.cancelled }
                    precondition(s.posts.count == count+1 && m.prefixes.isEmpty)
                } else {
                    precondition(s.posts.count == count+1)
                    m.finish(request:1)
                    await until { saw("reconciled",1) }
                    if blocked {
                        await until { s.posts.count >= count+2 }
                        precondition(events.filter { $0["early"] as? Bool == true }.count == 1)
                        s.callbacks[count+1](true,CACurrentMediaTime())
                        await until { s.posts.count == count+3 }
                        s.callbacks[count+2](true,CACurrentMediaTime())
                    }
                    await until { m.prefixes.count == 2 }
                    precondition(m.prefixes == [count, blocked ? 3 : 1])
                }
            }
            runtime.stop("manual")
        }
        print("Desktop independent dispatch, controlled cross-turn handoff and fallback PASS")
    }

    static func main() async throws {
        try await desktopHandoffs()
        try await conflictAtAuthorization()
        try await races()
        try await concurrencyCases()
        print("Independent scheduler cases PASS")
        try await interruptedResponse()
        try await continuousGrid()
        try await streamedScheduling()
        try await supersededEncoding()
        let s = RTSurface(), m = RTModel()
        var events = [[String: Any]]()
        var approval: CheckedContinuation<Bool, Never>?
        let r = RTRuntime(surface: s, model: m, goal: "test", emit: { events.append($0) }, confirm: { _, _ in
            if m.calls.count == 2 { return await withCheckedContinuation { approval = $0 } }
            return true
        }, waitForFeedback: false)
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
        m.network?(4, ["request_id": 3, "elapsed": 2, "seq": 99, "bad": .nan])
        await until { events.last?["kind"] as? String == "network" }
        precondition(events.last?["seq"] as? Int == 4 && events.last?["elapsed"] as? Double == 2)
        precondition(events.last?["bad"] == nil)
        s.callbacks.reversed().forEach { $0(true, CACurrentMediaTime()) }
        await until { events.filter { $0["kind"] as? String == "receipt" }.count == 2 }
        precondition(!s.cancelled && m.calls.count == 4)
        r.stop("manual")
        precondition(events.last?["reason"] as? String == "manual")
        precondition(events.allSatisfy { $0["at"] is Double })
        precondition(events.filter { $0["kind"] as? String == "receipt" }.count == 2)

        let count = events.count
        m.network?(6, ["elapsed": 3])
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        precondition(events.count == count + 1 && events.last?["request_id"] as? Int == 4)

        let late = RTSurface(), delayed = RTModel()
        let cancelled = RTRuntime(surface: late, model: delayed, goal: "test", emit: { events.append($0) }, confirm: { _, _ in true }, waitForFeedback: false)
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

        for reason in ["takeover", "capture_error", "post_failed"] {
            let surface = RTSurface(), model = RTModel()
            var stops = [String]()
            let loop = RTRuntime(surface: surface, model: model, goal: "test", emit: { if let why = $0["reason"] as? String { stops.append(why) } },
                                 confirm: { _, _ in true }, waitForFeedback: false)
            try await loop.start()
            surface.frame(RTFrame(seq: 1, scene: 1))
            await until { model.answer != nil }
            if reason != "post_failed" { surface.takeover(reason) }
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
        try await revertedFeedback()
        try await feedbackBarrier()
        try await freeSpeech()
        try await nativeBatch()
        try await speech()
        try await repeatPoint()
        try await returningTarget()
        try await unresolvedDoesNotEndSession()
        print("RuntimeTests PASS")
    }

    static func revertedFeedback() async throws {
        let s = RTSurface(), m = RTModel()
        var events = [[String: Any]]()
        let loop = RTRuntime(surface: s, model: m, goal: "test", emit: { events.append($0) }, confirm: { _, _ in true })
        try await loop.start()
        s.frame(RTFrame(seq: 1, scene: 1))
        await until { m.answer != nil }
        m.click()
        await until { s.posts == [1] }
        let down = CACurrentMediaTime()
        await until { CACurrentMediaTime() > down }
        for seq in 2...3 {
            s.frame(RTFrame(seq: seq, scene: seq == 2 ? 2 : 1))
            await until { m.offered.last == seq }
        }
        s.callbacks[0](true, down)
        await until { events.last?["kind"] as? String == "visual_feedback_observed" || m.calls.count > 1 }
        s.frame(RTFrame(seq: 4, scene: 1))
        await until { m.offered.last == 4 }
        precondition(m.calls == [1])
        s.frame(RTFrame(seq: 5, scene: 3))
        await until { m.answer != nil }
        precondition(m.calls == [1, 5])
        m.click()
        await until { s.posts == [1, 5] }
        // An outstanding receipt is not a session deadline.
        try await Task.sleep(for: .milliseconds(1100))
        precondition(!s.cancelled)
        loop.stop("manual")
        precondition(events.last?["reason"] as? String == "manual")
        precondition(events.last?["feedback_observed"] as? Int == 1)
        precondition(events.last?["feedback_unknown"] as? Int == 1)
        for id in 1...2 {
            let rows = events.filter { $0["action_id"] as? Int == id }
            let stamps = rows.filter { ["authorized", "validated", "post"].contains($0["kind"] as? String ?? "") }
                .compactMap { $0["at"] as? Double }
            precondition(stamps.count == 3 && stamps == stamps.sorted())
        }
    }

    static func feedbackBarrier() async throws {
        for mode in ["early", "late", "timeout", "takeover"] {
            let s = RTSurface(), m = RTModel()
            var events = [[String: Any]]()
            var drains = 0
            let r = RTRuntime(surface: s, model: m, goal: "test", emit: { events.append($0) }, confirm: { _, _ in true },
                              drained: { drains += 1 })
            try await r.start()
            s.frame(RTFrame(seq: 1, scene: 1))
            await until { m.answer != nil }
            m.click()
            await until { s.posts == [1] }
            let down = CACurrentMediaTime()
            s.frame(RTFrame(seq: 2, scene: 1, outside: 1))
            await until { m.offered.last == 2 }
            precondition(events.last?["relevant"] as? Bool == false)
            if mode == "early" {
                s.frame(RTFrame(seq: 3, scene: 2))
                await until { m.offered.last == 3 }
            }
            precondition(m.calls == [1])
            if mode == "takeover" { s.takeover("takeover") }
            s.callbacks[0](true, down)
            if mode == "late" { s.frame(RTFrame(seq: 3, scene: 2)) }
            if mode == "timeout" {
                try await Task.sleep(for: .milliseconds(1100))
                precondition(!s.cancelled && m.calls.count == 1)
                r.stop("manual")
            }
            if mode == "early" || mode == "late" {
                await until { m.answer != nil }
                precondition(m.history == [[], [1, 2]] && m.ids == [1, 2] && m.calls == [1, 3])
                precondition(events.contains { $0["level"] as? String == "L1" && $0["action_id"] as? Int == 1 })
                precondition(events.contains { $0["kind"] as? String == "feedback" && $0["level"] as? String == "L3" })
                m.click(op: "done")
            }
            await until { s.cancelled }
            precondition(s.posts == [1] && drains == 0 && !m.cancelled)
            if mode == "timeout" {
                precondition(events.last?["reason"] as? String == "manual")
            } else {
                for (id, seq) in zip(m.ids, m.calls).reversed() {
                    m.network?(seq, ["request_id": Double(id), "total_tokens": 42])
                }
            }
            await until { drains == 1 }
            precondition(m.cancelled && s.posts == [1])
            if mode != "timeout" {
                precondition(events.last?["total_tokens"] as? Double == 42 && events.last?["request_id"] as? Int == 1)
            }
        }
    }

    static func freeSpeech() async throws {
        for (partial, final, reuse) in [("打开项目 A", "打开项目 A", true),
                                        ("tap Report", "click Report", true),
                                        ("tap Report", "click report", false)] {
            let s = RTSurface(), m = RTModel()
            var decided = false
            let r = RTRuntime(surface: s, model: m, goal: "", emit: { if $0["kind"] as? String == "decision" { decided = true } },
                              confirm: { _, _ in true })
            try await r.start()
            s.frame(RTFrame(seq: 1, scene: 1))
            r.updateIntent(partial, final: false)
            await until { m.answer != nil }
            m.tools([RTCommand(op: "click", x: 50, y: 50)])
            await until { decided }
            precondition(s.posts.isEmpty && m.prefixes.isEmpty)
            r.updateIntent(final, final: true)
            if !reuse {
                await until { m.answer != nil }
                precondition(s.posts.isEmpty && m.prefixes.isEmpty)
                m.tools([RTCommand(op: "click", x: 60, y: 60)])
            }
            await until { s.posts.count == 1 }
            precondition(m.calls.count == (reuse ? 1 : 2))
            s.takeover("takeover")
            await until { s.cancelled }
        }
    }

    static func nativeBatch() async throws {
        let s = RTSurface(), m = RTModel()
        var events = [[String: Any]](), approvals = 0
        let r = RTRuntime(surface: s, model: m, goal: "test", emit: { events.append($0) }, confirm: { _, _ in approvals += 1; return true })
        try await r.start()
        s.frame(RTFrame(seq: 1, scene: 1))
        await until { m.answer != nil }
        let input = RTCommand(op: "typeText", text: "private payload")
        m.tools([RTCommand(op: "click", x: 10, y: 10), RTCommand(op: "click", x: 80, y: 80), input])
        await until { s.posts.count == 2 }
        let down = CACurrentMediaTime()
        s.frame(RTFrame(seq: 2, scene: 2))
        await until { m.offered.last == 2 }
        precondition(approvals == 2 && m.prefixes.isEmpty)
        s.callbacks[1](true, down)
        s.callbacks[0](true, down)
        await until { m.answer != nil }
        precondition(m.prefixes == [2] && m.calls == [1,2])
        let receipts = events.filter { $0["kind"] as? String == "receipt" }
        precondition(receipts.compactMap { $0["action_id"] as? Int } == [2,1])
        precondition(receipts.allSatisfy { $0["request_id"] as? Int == 1 })
        m.tools([input])
        await until { s.posts.count == 3 }
        s.callbacks[2](true, CACurrentMediaTime())
        await until { m.prefixes == [2,1] }
        precondition(!s.cancelled)
        r.stop("manual")
        precondition(m.prefixes == [2,1] && approvals == 3 && s.native == ["click","click","typeText"])
        precondition(!String(describing: events).contains(input.text))
    }

    static func speech() async throws {
        for mode in ["same", "alias", "inflight", "changed", "done", "cancel", "confirm", "stop"] {
            let s = RTSurface(), m = RTModel()
            var events = [[String: Any]]()
            var approval: CheckedContinuation<Bool, Never>?
            func count(_ kind: String) -> Int {
                events.filter { $0["kind"] as? String == kind }.count
            }
            let r = RTRuntime(surface: s, model: m, goal: "", emit: { events.append($0) }, confirm: { _, _ in
                if mode == "confirm" && m.calls.count == 1 {
                    return await withCheckedContinuation { approval = $0 }
                }
                return true
            })
            try await r.start()
            s.frame(RTFrame(seq: 1, scene: 1))
            await until { count("frame") == 1 }
            for text in [" ", "点击", "點擊", "单击"] {
                r.updateIntent(text, final: false)
                await Task.yield()
            }
            precondition(m.calls.isEmpty)
            r.updateIntent("点击取消按钮", final: false)
            await until { m.answer != nil }
            if mode == "stop" {
                r.updateIntent("別點", final: false)
                precondition(s.cancelled && s.posts.isEmpty)
                continue
            }
            if mode == "inflight" {
                r.updateIntent("單擊取消按钮", final: true)
                m.click()
            } else if mode == "cancel" {
                r.updateIntent("点击保", final: false)
                precondition(count("cancellation") == 1 && !s.cancelled)
                r.updateIntent("点击保存", final: true)
                m.click()
            } else {
                m.click(op: mode == "done" ? "done" : "click")
                await until { count("decision") == 1 }
                precondition(s.posts.isEmpty && approval == nil && count("authorized") == 0)
                s.frame(RTFrame(seq: 2, scene: mode == "changed" ? 2 : 1, outside: 1))
                await until { count("frame") == 2 }
                r.updateIntent(mode == "same" ? "点击取消按钮" : "單擊取消按钮", final: true)
                if mode == "confirm" {
                    await until { approval != nil }
                    r.updateIntent("点击取消按钮两次", final: true)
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
            if observed { await until { count("visual_feedback_observed") == 1 } }
            precondition(!s.cancelled)
            r.stop("manual")
            precondition(count("visual_feedback_observed") == (observed ? 1 : 0))
            precondition(count("visual_feedback_unknown") == (observed ? 0 : 1))
            precondition(s.posts.count == 1 && events.last?["reason"] as? String == "manual")
            precondition(count("authorized") == 1 && count("receipt") == 1 && count("feedback") == (observed ? 1 : 0))
            precondition(count("first_token") == count("decision") && count("request_started") == m.calls.count)
            let revision = mode == "cancel" || mode == "confirm" ? 6 : 5
            for event in events where ["authorized","post","receipt"].contains(event["kind"] as? String ?? "") {
                precondition(event["intent_version"] as? Int == revision)
            }
            precondition(!String(describing: events).contains("点击"))
        }
    }

    static func returningTarget() async throws {
        let s = RTSurface(), m = RTModel()
        var events = [[String: Any]]()
        let r = RTRuntime(surface: s, model: m, goal: "test", emit: { events.append($0) }, confirm: { _, _ in true }, waitForFeedback: false)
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
        await until { events.filter { $0["kind"] as? String == "receipt" }.count == 2 }
        precondition(!s.cancelled)
        r.stop("manual")
    }

    static func unresolvedDoesNotEndSession() async throws {
        let s = RTSurface(), m = RTModel()
        var reason: String?
        let r = RTRuntime(surface: s, model: m, goal: "test", emit: { if let value = $0["reason"] as? String { reason = value } },
                          confirm: { _, _ in true }, waitForFeedback: false)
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
        precondition(reason == nil && !s.cancelled && s.posts.count == 9)
        r.stop("manual")
    }

    static func repeatPoint() async throws {
        let s = RTSurface(), m = RTModel()
        var events = [[String: Any]]()
        let r = RTRuntime(surface: s, model: m, goal: "test", emit: { events.append($0) }, confirm: { _, _ in true }, waitForFeedback: false)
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
        await until { events.filter { $0["kind"] as? String == "receipt" }.count == 2 }
        precondition(!s.cancelled)
        r.stop("manual")
    }
}
