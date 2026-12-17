import Foundation
import QuartzCore

@available(macOS 14, *)
extension RuntimeTests {
    static func persistentCases() async throws {
        do {
            let surface = RTSurface()
            surface.desktop = true
            let model = RTModel()
            model.high = true
            var events = [[String:Any]]()
            let runtime = RTRuntime(surface:surface,model:model,goal:"parallel controls",bindVisual:{ _,box in
                let key = String(box[0])
                return RTVisualAdapter(id:key,description:key,window:UInt32(box[0])) { _,_,_ in
                    RTVisualTarget(id:key,bounds:CGRect(x:1,y:1,width:8,height:8),
                        signature:Data([1]),actionKey:Data([1])) { _ in RTCommand(op:"click",x:3,y:3) }
                }
            },emit:{ events.append($0) },confirm:{ _,_ in true })
            try await runtime.start()
            surface.frame(RTFrame(seq:1,scene:1))
            await until { model.calls == [1] }
            let nodes = [[1,2],[],[]].enumerated().map { i,parents -> RTCommand in
                var c = RTCommand(op:"target_plan",text:"control",callID:"g",dispatch:"click")
                c.after = parents
                c.releaseOnDelivery = i != 0
                c.box = [10+i,1,15+i,7]
                return c
            }
            model.emit(nodes,request:1)
            await until { surface.posts.count == 1 }
            surface.callbacks[0](true,CACurrentMediaTime())
            await until { surface.posts.count == 2 }
            precondition(Set(surface.postedWindows.compactMap { $0 }) == [11,12])
            let down = CACurrentMediaTime()
            await until { CACurrentMediaTime() > down }
            surface.frame(RTFrame(seq:2,scene:2))
            await until { runtime.context.vision.current?.seq == 2 }
            precondition(surface.posts.count == 2)
            surface.callbacks[1](true,down)
            await until { surface.posts.count == 3 }
            precondition(surface.postedWindows[2] == 10 && model.calls == [1])
            precondition(Set(runtime.context.history[3]!.prerequisites) == [1,2])
            precondition(events.filter { $0["kind"] as? String == "post" }.count == 3)
            surface.callbacks[2](true,CACurrentMediaTime())
            model.finish(request:1)
            await until { runtime.context.actions.outstanding.isEmpty }
            runtime.stop("manual")
            print("Independent roots, cross-window routing and two-parent join PASS")
        }
        do {
            let surface = RTSurface()
            let model = RTModel()
            model.high = true
            var labels = [String]()
            let runtime = RTRuntime(surface:surface, model:model, goal:"Open and apply", bind:{ title in
                labels.append(title)
                return RTVisualAdapter(id:title,description:title) { sample,_,_ in
                    let x = sample.scene
                    return RTVisualTarget(id:title,bounds:CGRect(x:x,y:0,width:5,height:5),
                        signature:Data([UInt8(x)]),actionKey:Data(title.utf8)) { _ in
                        RTCommand(op:"click",x:x,y:1)
                    }
                }
            },emit:{ _ in },confirm:{ _,_ in true })
            try await runtime.start()
            surface.frame(RTFrame(seq:1,scene:1))
            await until { model.calls == [1] }
            model.emit([RTCommand(op:"target_plan",text:"Open",callID:"p",dispatch:"doubleClick",releaseOnDelivery:true),
                        RTCommand(op:"target_plan",text:"Apply",callID:"p",dispatch:"click",releaseOnDelivery:true),
                        RTCommand(op:"target_plan",text:"Close",callID:"p",dispatch:"verify")],request:1)
            await until { surface.posts == [1] }
            let down = CACurrentMediaTime()
            await until { CACurrentMediaTime() > down }
            surface.frame(RTFrame(seq:2,scene:2))
            await until { runtime.context.vision.current?.seq == 2 }
            surface.callbacks[0](true,down)
            await until { surface.posts == [1,2] }
            precondition(model.calls == [1] && surface.native == ["doubleClick","click"])
            model.finish(request:1)
            surface.callbacks[1](true,CACurrentMediaTime())
            await until { runtime.context.actions.outstanding.isEmpty }
            surface.frame(RTFrame(seq:3,scene:3))
            await until { model.calls == [1,3] }
            precondition(labels == ["Open","Apply","Close"] && surface.posts.count == 2)
            precondition(model.observations[2]?.contains("delivery=delivered") == true)
            precondition(runtime.context.history[2]?.dependency == 1 && !runtime.context.completed)
            model.emit([RTCommand(op:"done")],request:2)
            model.finish(request:2)
            await until { runtime.context.completed }
            print("Dynamic plan, both feedback orders, no-click verification and completion PASS")
        }
        do {
            let surface = RTSurface()
            let model = RTModel()
            model.high = true
            let runtime = RTRuntime(surface:surface, model:model, goal:"Find a control", bind:{ title in
                RTVisualAdapter(id:title,description:title) { _,_,_ in nil }
            },emit:{ _ in },confirm:{ _,_ in true })
            try await runtime.start()
            surface.frame(RTFrame(seq:1,scene:1))
            await until { model.calls == [1] }
            model.emit([RTCommand(op:"target_plan",text:"Absent",callID:"p",dispatch:"click")],request:1)
            await until { runtime.context.candidates[0]?.result != nil }
            model.finish(request:1)
            await until { model.calls == [1,1] }
            precondition(surface.posts.isEmpty && runtime.context.plan == nil)
            runtime.stop("manual")
            precondition(!runtime.context.completed)
        }
        let adapter = RTVisualAdapter(id: "fixture", description: "recurring visual target") {
            sample, previous, rect in
            precondition(!Thread.isMainThread)
            guard sample.scene > 0 else { return nil }
            let x = sample.scene % 80 + 1
            return RTVisualTarget(
                id: "fixture", bounds: CGRect(x: x, y: 5, width: 4, height: 4),
                signature: Data([UInt8(x)]), actionKey: Data([UInt8(sample.scene % 200)])
            ) { _ in
                precondition(!Thread.isMainThread)
                return RTCommand(op: "click", x: x, y: 6)
            }
        }
        let follow = RTCommand(
            op: "follow_target", text: "fixture", callID: "intent", dispatch: "replacement")
        let s = RTSurface()
        let m = RTModel()
        m.high = true
        var events = [[String: Any]]()
        let r = RTRuntime(
            surface: s, model: m, goal: "continuous", adapter: adapter,
            emit: { events.append($0) }, confirm: { _, _ in true })
        try await r.start()
        let task = r.context
        s.frame(RTFrame(seq: 1, scene: 1))
        await until { m.calls == [1] && task.vision.registry.solution != nil }
        precondition(s.posts.isEmpty)
        s.frame(RTFrame(seq: 2, scene: 2))
        await until { task.vision.registry.solution?.job.sample.seq == 2 }
        m.emit([follow], request: 1)
        await until { s.posts == [2] }
        let down = CACurrentMediaTime()
        await until { CACurrentMediaTime() > down }
        s.frame(RTFrame(seq: 3, scene: 3))
        await until { task.vision.registry.analyzed?.seq == 3 }
        precondition(s.posts == [2] && m.calls == [1] && m.prefixes.isEmpty)
        s.callbacks[0](true, down)
        s.callbacks[0](true, down)
        await until { s.posts == [2, 3] }
        precondition(task.history[1]?.changedAt == 3 && task.history[2]?.dependency == 1)
        // The model stream is still held after two actual posts.
        precondition(m.prefixes.isEmpty)
        m.finish(request: 1)
        s.callbacks[1](true, CACurrentMediaTime())
        await until { m.prefixes == [0] && task.actions.outstanding.isEmpty }
        let epoch = task.vision.registry.epoch
        for seq in 4...7 {
            s.frame(RTFrame(seq: seq, scene: 3, outside: seq))
            await until { task.vision.registry.analyzed?.seq == seq }
        }
        precondition(s.posts == [2, 3] && task.vision.registry.epoch == epoch && task.semantic != nil)
        for seq in 8...48 {
            s.frame(RTFrame(seq: seq, scene: seq))
            await until { s.posts.last == seq }
            s.callbacks.last!(true, CACurrentMediaTime())
            await until { task.actions.outstanding.isEmpty }
        }
        precondition(s.posts.count == 43 && m.calls == [1] && task.history.count == 43)
        precondition(task.vision.previous?.seq == 47 && task.vision.current?.seq == 48)
        precondition(events.filter { $0["kind"] as? String == "semantic_registered" }.count == 1)
        precondition(
            events.filter { $0["kind"] as? String == "post" && $0["local"] as? Bool == true }.count == 43)
        s.frame(RTFrame(seq: 49, scene: 49, space: 1))
        await until { m.calls.count == 2 }
        precondition(task.semantic == nil && task.vision.geometryEpoch == 2 && s.posts.count == 43)
        m.emit([follow], request: 2)
        await until { s.posts.last == 49 }
        r.updateIntent("another", final: true)
        await until { m.calls.count == 3 }
        s.callbacks.last!(true, CACurrentMediaTime())
        await until { task.actions.outstanding.isEmpty }
        precondition(task.history[44]?.delivery == .delivered && task.semantic == nil)
        r.stop("manual")
        precondition(task.cancelled && task.vision.current == nil && task.history.count == 44)
        print(
            "Persistent tasks PASS: 43 local posts / 1 semantic request, held trailer, feedback first, revision, geometry"
        )

        // A position update changes the geometry of an instance but does not
        // create a new occurrence. Disappearance rearms appearance policies.
        for trigger in ["appearance", "replacement"] {
            let u = RTSurface()
            let v = RTModel()
            v.high = true
            let moving = RTVisualAdapter(id: "moving", description: "named object") { f, _, _ in
                guard f.scene > 0 else { return nil }
                let x = f.scene
                return RTVisualTarget(
                    id: "moving", bounds: CGRect(x: x, y: 0, width: 3, height: 3),
                    signature: Data([UInt8(x)]), actionKey: Data([1])
                ) { _ in
                    RTCommand(op: "click", x: x, y: 1)
                }
            }
            let run = RTRuntime(
                surface: u, model: v, goal: "repeat", adapter: moving, emit: { _ in },
                confirm: { _, _ in true })
            try await run.start()
            u.frame(RTFrame(seq: 1, scene: 10))
            await until { v.calls.count == 1 }
            let install = RTCommand(
                op: "follow_target", text: "moving", callID: "watch", dispatch: trigger)
            v.emit([install], request: 1)
            v.finish(request: 1)
            await until { u.posts == [1] }
            u.callbacks[0](true, CACurrentMediaTime())
            await until { run.context.actions.outstanding.isEmpty }
            u.frame(RTFrame(seq: 2, scene: 40))
            await until { run.context.vision.registry.solution?.job.sample.seq == 2 }
            precondition(u.posts == [1] && run.context.history[1]?.effect == .changed)
            run.confirmEffect(actionID: 1, success: true)
            precondition(run.context.history[1]?.effect == .confirmed)
            u.frame(RTFrame(seq: 3, scene: 0))
            await until { run.context.vision.registry.analyzed?.seq == 3 }
            if trigger == "replacement" {
                await until { v.calls.count == 2 }
                v.emit([install], request: 2)
                v.finish(request: 2)
            }
            u.frame(RTFrame(seq: 4, scene: 40))
            await until { u.posts == [1, 4] }
            precondition(v.calls.count == (trigger == "appearance" ? 1 : 2))
            run.stop("manual")
            u.callbacks[1](true, CACurrentMediaTime())
            await until { run.context.history[2]?.delivery == .delivered }
            precondition(run.context.cancelled && u.posts == [1, 4])
        }
        print("Movement, disappearance, scoped redecision, explicit outcome and late L1 PASS")

        for mode in ["correction", "takeover", "deadline", "conflict", "deny", "lateDeny"] {
            let u = RTSurface()
            let v = RTModel()
            v.high = true
            var approval: CheckedContinuation<Bool, Never>?
            var cutoff: Double?
            var stopped: String?
            let run = RTRuntime(
                surface: u, model: v, goal: "test", adapter: adapter, deadline: { cutoff },
                emit: { row in if row["kind"] as? String == "stopped" { stopped = row["reason"] as? String }
                },
                confirm: { _, _ in await withCheckedContinuation { approval = $0 } })
            try await run.start()
            u.frame(RTFrame(seq: 1, scene: 12))
            await until { v.calls == [1] }
            v.emit([follow], request: 1)
            await until { approval != nil }
            let old = approval!
            approval = nil
            switch mode {
            case "lateDeny":
                u.frame(RTFrame(seq:2,scene:20,space:1))
                await until { v.calls.count == 2 }
            case "correction": run.updateIntent("different", final: true)
            case "takeover":
                u.takeover("takeover")
                await until { u.cancelled }
            case "deadline": cutoff = CACurrentMediaTime() - 1
            default: u.frame(RTFrame(seq: 2, scene: 16))
            }
            if mode == "deny" {
                await until { run.context.vision.registry.analyzed?.seq == 2 }
                precondition(approval == nil)
            }
            old.resume(returning: mode != "deny" && mode != "lateDeny")
            if mode == "lateDeny" {
                v.emit([follow],request:2)
                await until { approval != nil }
                precondition(stopped == nil && u.posts.isEmpty)
                approval?.resume(returning:false)
                await until { stopped == "declined" }
            }
            if mode == "deny" {
                await until { stopped == "declined" }
                precondition(u.posts.isEmpty && approval == nil)
            } else if mode == "conflict" {
                await until { approval != nil }
                approval?.resume(returning: true)
                await until { u.posts == [2] }
                u.callbacks.last!(true, CACurrentMediaTime())
            } else {
                if mode == "deadline" { await until { stopped == "deadline" } }
                if mode == "correction" { await until { v.calls.count == 2 } }
                precondition(u.posts.isEmpty)
            }
            run.stop("manual")
        }
    }
}
