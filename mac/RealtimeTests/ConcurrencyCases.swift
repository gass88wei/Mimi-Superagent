import Foundation
import QuartzCore

@available(macOS 14.0, *)
extension RuntimeTests {
    static func concurrencyCases() async throws {
        let first = RTCommand(op: "click", x: 15, y: 20, callID: "first")
        let second = RTCommand(op: "click", x: 80, y: 75, callID: "second")
        let move = RTCommand(op: "move", x: 65, y: 50, callID: "move")

        // Changed pixels permit one successor while both predecessor gates are held.
        for lateItem in [false, true] {
            let s = RTSurface()
            let m = RTModel()
            m.high = true
            var ready = [Int]()
            let r = RTRuntime(
                surface: s, model: m, goal: "select target",
                emit: { e in
                    if e["kind"] as? String == "item_ready", let id = e["request_id"] as? Int {
                        ready.append(id)
                    }
                }, confirm: { _, _ in true })
            try await r.start()
            s.frame(RTFrame(seq: 1, scene: 1))
            await until { m.calls == [1] }
            m.emit([first], request: 1)
            await until { s.callbacks.count == 1 }
            let down = CACurrentMediaTime()
            // The post-input frame must be provably newer even on clocks
            // which return identical ticks on consecutive reads.
            await until { CACurrentMediaTime() > down }
            s.frame(RTFrame(seq: 2, scene: 2))
            await until { m.calls.count >= 2 }
            precondition(m.calls == [1, 2] && m.receipts.isEmpty && m.prefixes.isEmpty)
            m.emit([second], request: 2)
            await until { ready.contains(2) }
            m.finish(request: 2)
            precondition(s.posts == [1] && m.calls.count == 2)
            if lateItem {
                let before = ready.filter { $0 == 1 }.count
                m.emit([move], request: 1)
                await until { ready.filter { $0 == 1 }.count > before }
                precondition(s.posts == [1])
            }
            s.callbacks[0](true, down)
            await until { m.receipts.contains(1) }
            precondition(s.native.filter { $0 == "click" }.count == 1)
            precondition(m.prefixes.isEmpty)
            m.finish(request: 1)
            await until { !m.prefixes.isEmpty || s.posts.count > 1 || m.calls.count > 2 }
            if lateItem {
                precondition(s.native.filter { $0 == "click" }.count == 1)
                if s.callbacks.count == 2 {
                    precondition(s.native == ["click", "move"])
                    s.callbacks[1](true, CACurrentMediaTime())
                }
                await until { !m.prefixes.isEmpty || m.calls.count > 2 }
                precondition(s.native.filter { $0 == "click" }.count == 1)
            } else {
                await until { s.callbacks.count == 2 }
                precondition(s.posts == [1, 2] && m.calls == [1, 2])
                s.callbacks[1](true, CACurrentMediaTime())
                await until { m.receipts.count == 2 }
            }
            precondition(!s.cancelled)
            r.stop("manual")
        }

        // A revised goal can infer immediately, but cannot overtake an unknown effect.
        for cancel in [false, true] {
            let s = RTSurface()
            let m = RTModel()
            m.high = true
            var enqueued = 0
            let r = RTRuntime(
                surface: s, model: m, goal: "click original",
                emit: { e in
                    if e["kind"] as? String == "enqueued" { enqueued += 1 }
                }, confirm: { _, _ in true })
            try await r.start()
            s.frame(RTFrame(seq: 1, scene: 1))
            await until { m.calls == [1] }
            m.emit([first], request: 1)
            await until { s.callbacks.count == 1 && enqueued == 1 }
            let down = CACurrentMediaTime()
            r.updateIntent("move to another target", final: true)
            await until { m.calls.count == 2 }
            m.emit([move], request: 2)
            await until { enqueued >= 2 }
            precondition(s.posts == [1] && m.receipts.isEmpty)
            if cancel {
                r.stop("manual")
                s.callbacks[0](true, down)
                s.frame(RTFrame(seq: 2, scene: 2))
                await until { s.cancelled }
                precondition(s.posts == [1] && m.prefixes.isEmpty)
            } else {
                s.callbacks[0](true, down)
                await until { m.receipts.contains(1) && s.callbacks.count == 2 }
                precondition(s.native == ["click", "move"] && m.prefixes.isEmpty)
                s.callbacks[1](true, CACurrentMediaTime())
                m.finish(request: 2)
                await until { m.prefixes == [1] }
                precondition(m.receipts.count == 2 && !s.cancelled)
                r.stop("manual")
            }
        }

        // Only the explicit on-demand comparison can request an independent image.
        do {
            let s = RTSurface()
            let m = RTModel()
            m.high = true
            m.gridOnly = true
            m.onDemand = true
            var observed = false
            let r = RTRuntime(
                surface: s, model: m, goal: "grid", emit: { _ in },
                confirm: { _, _ in true })
            try await r.start()
            s.frame(RTFrame(seq: 1, scene: 1))
            await until { m.calls == [1] }
            m.emit([first], request: 1)
            m.finish(request: 1)
            await until { s.callbacks.count == 1 }
            s.onSnapshot = {
                s.onSnapshot = nil
                observed = true
                s.frame(RTFrame(seq: 2, scene: 1))
            }
            s.callbacks[0](true, CACurrentMediaTime())
            await until { observed && m.calls.count >= 2 }
            precondition(m.calls == [1, 2] && s.posts == [1] && m.receipts == [1])
            m.emit([second], request: 2)
            m.finish(request: 2)
            await until { s.callbacks.count == 2 }
            precondition(s.posts == [1, 2])
            s.callbacks[1](true, CACurrentMediaTime())
            await until { m.receipts.count == 2 && m.prefixes == [1, 1] }
            precondition(!s.cancelled)
            r.stop("manual")
        }

        // Separate stream items must enter the queue behind both kinds of held gate.
        do {
            let s = RTSurface()
            let m = RTModel()
            m.high = true
            var enqueued = 0
            let r = RTRuntime(
                surface: s, model: m, goal: "",
                emit: { e in
                    if e["kind"] as? String == "enqueued" { enqueued += 1 }
                }, confirm: { _, _ in true })
            try await r.start()
            s.frame(RTFrame(seq: 1, scene: 1))
            r.updateIntent("点击目标", final: false)
            await until { m.calls == [1] }
            m.emit([first], request: 1)
            await until { enqueued == 1 }
            m.emit([RTCommand(op: "typeText", text: "x", callID: "input")], request: 1)
            await until { enqueued == 2 }
            precondition(s.posts.isEmpty)
            r.updateIntent("点击目标", final: true)
            await until { s.callbacks.count == 1 }
            m.emit([move], request: 1)
            await until { enqueued == 3 }
            precondition(s.posts == [1] && m.prefixes.isEmpty)
            for i in 0..<3 {
                await until { s.callbacks.count == i + 1 }
                s.callbacks[i](true, CACurrentMediaTime())
            }
            m.finish(request: 1)
            await until { m.prefixes == [3] }
            precondition(s.native == ["click", "typeText", "move"])
            r.stop("manual")
        }

        // Distinct window clicks pipeline. Duplicate L1 cannot fill the missing prefix.
        do {
            let s = RTSurface()
            let m = RTModel()
            m.high = true
            s.canPipelineClicks = true
            var posted = [Int]()
            var received = [Int]()
            let r = RTRuntime(
                surface: s, model: m, goal: "select both",
                emit: { e in
                    guard let id = e["action_id"] as? Int else { return }
                    if e["kind"] as? String == "post" { posted.append(id) }
                    if e["kind"] as? String == "receipt" { received.append(id) }
                }, confirm: { _, _ in true })
            try await r.start()
            s.frame(RTFrame(seq: 1, scene: 1))
            await until { m.calls == [1] }
            m.emit([first, second], request: 1)
            await until { s.callbacks.count == 2 && posted.count == 2 }
            precondition(posted[0] != posted[1] && s.posts == [1, 1])
            m.finish(request: 1)
            let down = CACurrentMediaTime()
            s.callbacks[1](true, down)
            await until { m.receipts == [posted[1]] }
            s.callbacks[1](true, down)
            precondition(m.prefixes.isEmpty)
            s.callbacks[0](true, down)
            await until { m.prefixes == [2] && received.count >= 2 }
            precondition(m.receipts == [posted[1], posted[0]] && received == m.receipts)
            precondition(s.posts.count == 2 && !s.cancelled)
            r.stop("manual")
        }
    }
}
