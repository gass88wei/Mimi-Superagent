import Foundation
import QuartzCore

@available(macOS 14.0, *)
private final class RTFrameSlot: @unchecked Sendable {
    private let lock = NSLock()
    private var frame: RTFrame?
    private var closed = false

    // Only the empty-to-full transition queues a main-thread drain.
    func offer(_ next: RTFrame) -> Bool {
        lock.withLock {
            guard !closed, frame.map({ next.seq > $0.seq }) ?? true else { return false }
            let schedule = frame == nil
            frame = next
            return schedule
        }
    }

    func take() -> RTFrame? {
        lock.withLock {
            defer { frame = nil }
            return frame
        }
    }

    func close() {
        lock.withLock {
            closed = true
            frame = nil
        }
    }
}

@available(macOS 14.0, *)
@MainActor final class RTRuntime {
    private let slot = RTFrameSlot()
    private let surface: RTSurface
    private let model: RTModel
    private var goal: String
    private var version = 0
    private var final = true
    private var spoken = false
    private var warmed = false
    private var actionID = 0
    private var requestID = 0
    private var lastClick = [Int]()
    private var reports = [Int: (seq: Int, revision: Int)]()
    private var drainTimer: Task<Void, Never>?
    private var didDrain = false
    private let drained: () -> Void
    private let waitForFeedback: Bool
    private var requestVersion = 0
    private var waiting: CheckedContinuation<Void, Never>?
    private struct Point: Hashable { let x, y: Int; var serial = 0 }
    private struct Action {
        let id, request: Int
        let global: Bool
        let frame: RTFrame
        let version: Int
        var down: Double?
        var change: (seq: Int, shown: Double)?
    }
    private var actions = [Point: Action]()
    private var barrier: Point?
    private let emit: ([String: Any]) -> Void
    private let confirm: (Int, Int) async -> Bool

    private var started = false
    // In the grid only the disappearance of the last target can release
    // another click. Do not spend requests on unrelated desktop activity.
    private var gridTarget: (frame: RTFrame, point: Point, down: Double)?
    private var decision: Task<Void, Never>?
    private var latest: RTFrame?
    private var baseline: RTFrame? {
        didSet { differs = nil }
    }
    private var differs: Bool?
    private var observedCount = 0
    private var unknownCount = 0

    private func needsDecision(_ frame: RTFrame) -> Bool {
        if let target = gridTarget {
            return frame.shown > target.down &&
                !target.frame.agrees(with: frame, x: target.point.x, y: target.point.y)
        }
        guard let baseline else { return true }
        if frame.seq == baseline.seq { return false }
        if let differs { return differs }
        let changed = frame.changed(from: baseline)
        differs = changed
        return changed
    }
    private var pending = 0
    private var stopped = false

    init(surface: RTSurface, model: RTModel, goal: String,
         emit: @escaping ([String: Any]) -> Void,
         confirm: @escaping (Int, Int) async -> Bool,
         waitForFeedback: Bool = true, drained: @escaping () -> Void = {}) {
        self.waitForFeedback = waitForFeedback
        self.drained = drained
        self.surface = surface
        self.model = model
        self.goal = goal
        version = goal.isEmpty ? 0 : 1
        self.emit = emit
        self.confirm = confirm
    }

    private func finishDrain() {
        guard stopped, !didDrain else { return }
        didDrain = true
        drainTimer?.cancel()
        drainTimer = nil
        model.cancel()
        drained()
    }

    private func networkEvents(_ id: Int) {
        model.setNetworkSink { [weak self] seq, stats in
            let at = CACurrentMediaTime()
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.didDrain else { return }
                let key = stats["request_id"].flatMap { Int(exactly: $0) } ?? id
                guard let report = self.reports[key], report.seq == seq else { return }
                self.reports.removeValue(forKey: key)
                var event: [String: Any] = stats.filter { $0.value.isFinite }
                event["kind"] = "network"
                event["seq"] = seq
                event["at"] = at
                self.record(event, report.revision, id: key)
                if self.reports.isEmpty { self.finishDrain() }
            }
        }
    }

    private func record(_ fields: [String: Any], _ revision: Int? = nil, id: Int? = nil, action: Int? = nil) {
        var event = fields
        if let kind = fields["kind"] as? String, kind != "frame", kind != "stopped" {
            event["request_id"] = id ?? requestID
            if ["validated", "authorized", "post", "receipt", "feedback", "feedback_deferred",
                "visual_feedback_observed", "visual_feedback_unknown"].contains(kind) {
                event["action_id"] = action ?? actionID
            }
        }
        event["intent_version"] = revision ?? version
        if event["at"] == nil { event["at"] = CACurrentMediaTime() }
        emit(event)
    }

    // Normalize only the verb. Preserve target case, punctuation and internal spaces.
    private static func intentKey(_ text: String) -> [UInt8]? {
        guard !text.isEmpty else { return nil }
        let verbs = [
            ["点击", "點擊", "单击", "單擊", "点按", "點按", "click ", "tap "],
            ["双击", "雙擊", "double click ", "double-click "],
            ["右击", "右擊", "right click ", "right-click "],
            ["滚动", "滾動"], ["拖动", "拖動", "拖拽"],
            ["移动鼠标到", "移動鼠標到"], ["输入", "輸入"], ["按下", "press "]
        ]
        for (index, aliases) in verbs.enumerated() {
            for verb in aliases where text.prefix(verb.count).lowercased() == verb {
                let target = text.dropFirst(verb.count)
                guard target.contains(where: { !$0.isWhitespace }) else { return nil }
                return [UInt8(index + 1)] + Array(target.utf8)
            }
        }
        return [0] + Array(text.utf8)
    }

    private static func matchesVerb(_ prompt: String, command: RTCommand?) -> Bool {
        let ops = ["", "click", "doubleClick", "rightClick", "scroll", "drag", "move", "typeText", "pressKey"]
        guard let key = intentKey(prompt)?.first, key > 0 else { return false }
        return command?.op == ops[Int(key)]
    }

    private func wake() {
        let continuation = waiting
        waiting = nil
        continuation?.resume()
    }

    private func invalidate() {
        guard let decision, !decision.isCancelled else { return }
        decision.cancel()
        wake()
        record(["kind": "cancellation"], requestVersion)
    }

    func updateIntent(_ text: String, final: Bool) {
        guard !stopped else { return }
        let lower = text.lowercased().trimmingCharacters(in:
            CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "。.!！?？")))
        if ["停一下","停下","停止","别点","别发","別發","別點","等等","取消","stop","cancel"]
            .contains(lower) {
            stop("stop")
            return
        }
        // An empty ASR prefix is silence, not a new instruction.
        guard text.contains(where: { !$0.isWhitespace }) else { return }
        let next = text
        guard !spoken || !next.utf8.elementsEqual(goal.utf8) || self.final != final else { return }
        let key = Self.intentKey(next)
        let compatible = !self.final && key != nil && key == Self.intentKey(goal)
        version += 1
        spoken = true
        goal = next
        self.final = final
        if !compatible {
            gridTarget = nil
            barrier = nil
            if model.high {
                model.resetContext()
                surface.invalidatePending()
            }
            invalidate()
            warmed = false
            baseline = nil
        } else if final {
            wake()
        }
        schedule()
    }

    func start() async throws {
        guard !started, !stopped else { throw CancellationError() }
        started = true
        do {
            try await surface.start(onFrame: { [weak self, slot] frame in
                guard slot.offer(frame) else { return }
                DispatchQueue.main.async { [weak self, slot] in
                    if let newest = slot.take() { self?.observe(newest) }
                }
            }, onStop: { [weak self] reason in
                DispatchQueue.main.async { [weak self] in self?.stop(reason) }
            })
            if stopped { surface.stop() }
        } catch {
            stop("capture_failed")
            throw error
        }
    }

    func stop(_ reason: String) {
        guard !stopped else { return }
        stopped = true
        slot.close()
        surface.cancel()
        gridTarget = nil
        decision?.cancel()
        wake()
        latest = nil
        baseline = nil
        surface.stop()
        for action in actions.values {
            unknownCount += 1
            record(["kind": "visual_feedback_unknown", "level": "L3", "seq": action.frame.seq],
                   action.version, id: action.request, action: action.id)
        }
        actions.removeAll()
        record(["kind": "stopped", "reason": reason, "feedback_observed": observedCount,
                "feedback_unknown": unknownCount, "at": CACurrentMediaTime()])
        if reports.isEmpty { finishDrain() }
        else {
            // Keep the session and runtime alive for trailing usage, never the input surface.
            drainTimer = Task { [self] in
                do { try await Task.sleep(nanoseconds: 1_000_000_000) }
                catch { return }
                finishDrain()
            }
        }
    }

    private func active() -> Bool { started && !stopped }

    private func observe(_ frame: RTFrame) {
        guard active(), latest.map({ frame.seq > $0.seq }) ?? true else { return }
        let previous = latest
        latest = frame
        model.preencode(frame)
        let changed = previous.map { frame.changed(from: $0) } ?? true
        // An identical successor preserves any cached comparison to the post baseline.
        if previous?.seq == baseline?.seq { differs = changed }
        else if changed { differs = nil }
        let relevant = barrier.map { point in
            actions[point].map { !$0.frame.agrees(with: frame, x: point.x, y: point.y) } ?? false
        } ?? changed
        let state = previous == nil ? "initial" : !changed ? "unchanged" :
            barrier == nil ? "changed" : relevant ? "target_changed" : "outside_target"
        record(["kind": "frame", "visual_state": state, "relevant": relevant, "width": frame.width, "height": frame.height, "seq": frame.seq, "shown": frame.shown,
              "received": frame.received, "at": CACurrentMediaTime()])
        for point in Array(actions.keys) {
            guard let action = actions[point], frame.seq > action.frame.seq,
                  frame.shown > action.frame.shown,
                  frame.width == action.frame.width, frame.height == action.frame.height,
                  (action.global ? frame.changed(from: action.frame) : !action.frame.agrees(with: frame, x: point.x, y: point.y)) else { continue }
            // The receipt may arrive after a transient change has disappeared.
            actions[point]?.change = (frame.seq, frame.shown)
            feedback(point)
        }
        schedule()
    }

    private func feedback(_ point: Point) {
        guard let action = actions[point], let down = action.down,
              let change = action.change, change.shown > down else { return }
        actions.removeValue(forKey: point)
        observedCount += 1
        record(["kind": "feedback", "seq": action.frame.seq, "frame_seq": change.seq,
                "shown": change.shown, "target_changed": true, "visual_feedback_observed": true, "level": "L3"], action.version, id: action.request, action: action.id)
        if barrier == point {
            barrier = nil
            record(["kind":"visual_feedback_observed", "seq":action.frame.seq, "level":"L3"],
                   action.version, id:action.request, action:action.id)
            schedule()
        }
    }

    private func receivedDown(_ point: Point, _ down: Double) {
        actions[point]?.down = down
        if model.gridOnly, let action = actions[point], !action.global {
            gridTarget = (action.frame, point, down)
        }
        feedback(point)
    }

    // Only the current observation is useful after another action changes
    // the UI. Retire superseded L3 expectations without stopping the session.
    private func retireSupersededFeedback() {
        for key in Array(actions.keys) {
            guard let prior = actions[key], prior.down != nil else { continue }
            actions.removeValue(forKey: key)
            unknownCount += 1
            record(["kind":"visual_feedback_unknown", "seq":prior.frame.seq, "level":"L3"],
                   prior.version, id:prior.request, action:prior.id)
        }
    }

    private func schedule() {
        guard active(), (!model.high || pending == 0), barrier == nil, !goal.isEmpty, decision == nil,
              final || (!warmed && Self.intentKey(goal) != nil), let frame = latest,
              needsDecision(frame)
        else { return }
        let revision = version, prompt = goal, speculative = !final
        requestVersion = revision
        decision = Task { [weak self] in
            guard let self else { return }
            defer {
                decision = nil
                schedule()
            }
            if let queued = slot.take() { observe(queued) }
            guard active(), !Task.isCancelled, let source = latest, needsDecision(source) else { return }
            gridTarget = nil
            baseline = source
            warmed = speculative
            requestID += 1
            reports[requestID] = (source.seq, revision)
            networkEvents(requestID)
            record(["kind": "request_started", "seq": source.seq, "provisional": speculative], revision)
            do {
                if model.high {
                    try await highTurn(prompt, source, revision)
                    return
                }
                let result = try await model.decide(goal: prompt, frame: source, requestID: requestID, lastClick: lastClick)
                guard active() else { return }
                try Task.checkCancellation()
                if let token = result.timings["first_token"], token.isFinite {
                    record(["kind": "first_token", "seq": source.seq, "at": token], revision)
                }
                var event: [String: Any] = result.timings.filter { $0.value.isFinite }
                event["kind"] = "decision"
                event["seq"] = source.seq
                event["op"] = result.op
                event["x"] = result.x
                event["y"] = result.y
                record(event, revision)
                try Task.checkCancellation()
                // Only compatible partials and their final can survive invalidation.
                if speculative && !final {
                    await withCheckedContinuation { self.waiting = $0 }
                }
                try Task.checkCancellation()
                if let queued = slot.take() { observe(queued) }
                try Task.checkCancellation()
                guard active(), final, let current = latest else { return }
                let candidate = result.commands.first
                let reusable = result.op == "click" ||
                    (result.op == "tools" && result.commands.count == 1 && candidate?.op == "click")
                if speculative && (!reusable ||
                    !source.agrees(with: current, x: candidate?.x ?? result.x, y: candidate?.y ?? result.y)) {
                    baseline = nil
                    record(["kind": "stale", "seq": source.seq], revision)
                    return
                }
                switch result.op {
                case "stop": stop("stop")
                case "done":
                    if !needsDecision(current) { stop("done") }
                case "click": await submit(RTCommand(op: "click", x: result.x, y: result.y), source, version)
                case "tools": await batch(result.commands, source, version)
                default: stop("invalid_decision")
                }
            } catch is CancellationError where !Task.isCancelled {
                // Pre-upload supersession. The deferred scheduler owns the retry.
                guard active() else { return }
                baseline = nil
                warmed = false
                if let queued = slot.take() { observe(queued) }
            } catch {
                guard active() else { return }
                if Task.isCancelled { record(["kind": "stale", "seq": source.seq], revision) }
                else if speculative && !final { baseline = nil }
                else { stop(model.stopReason(error)) }
            }
        }
    }

    // One request, one ordered consumer. The producer can receive more items and
    // usage while input is in flight. Neither waits for the optical renderer.
    private func highTurn(_ prompt: String, _ source: RTFrame, _ revision: Int) async throws {
        let (stream, sink) = AsyncThrowingStream<[RTCommand], Error>.makeStream()
        let request = requestID
        if !model.gridOnly { surface.bindKeyboardTarget() }
        let turn = Turn()
        let producer = Task {
            do { return try await model.flow(goal: prompt, frame: source, requestID: request, sink: sink) }
            catch {
                turn.failed = true
                throw error
            }
        }
        defer { producer.cancel() }
        var completed = 0
        var stale = false
        var terminal: String?
        for try await commands in stream {
            try Task.checkCancellation()
            if !final { await withCheckedContinuation { waiting = $0 } }
            try Task.checkCancellation()
            guard active(), final else { return }
            if completed == 0 && !prompt.utf8.elementsEqual(goal.utf8) &&
                !Self.matchesVerb(prompt, command: commands.first) {
                baseline = nil
                return
            }
            record(["kind":"item_ready", "seq":source.seq, "count":commands.count], revision)
            for command in commands {
                try Task.checkCancellation()
                guard active(), !stale, !turn.failed else { break }
                if ["done","stop"].contains(command.op) {
                    terminal = command.op
                    break
                }
                if let queued = slot.take() { observe(queued) }
                let keyboard = ["typeText","pressKey"].contains(command.op)
                // Ordered editing can change its own pixels. Rebind only keyboard
                // continuations, with focused-element validation in Surface.
                if keyboard && completed == 0 && !surface.sameKeyboardTarget() {
                    record(["kind":"stale","seq":source.seq], revision)
                    stale = true
                    break
                }
                let basis = keyboard && completed > 0 ? (latest ?? source) : source
                let progress = Batch()
                await submit(command, basis, version, progress)
                try Task.checkCancellation()
                guard progress.sent == 1 else { stale = true; break }
                while active(), !Task.isCancelled, progress.delivered.isEmpty {
                    await withCheckedContinuation { waiting = $0 }
                }
                try Task.checkCancellation()
                guard active() else { return }
                completed += 1
            }
        }
        try Task.checkCancellation()
        let result = try await producer.value
        try Task.checkCancellation()
        guard active() else { return }
        var event: [String:Any] = result.timings.filter { $0.value.isFinite }
        event["kind"] = "decision"
        event["seq"] = source.seq
        event["op"] = "tools"
        record(event, revision)
        if !final {
            // A provisional response without a call could not wait inside the
            // item loop. Let finalization reconsider even a static screen.
            baseline = nil
            return
        }
        if terminal == "done" && !model.gridOnly { stop("done"); return }
        if completed > 0 || (!result.commands.isEmpty && terminal == nil) {
            try model.commit(result, completed: completed, request: request)
        }
        if let queued = slot.take() { observe(queued) }

        // A no-op or stale result parks on the observation that produced it.
        // The stream stays live. New pixels or a new intent drive the next turn.
        if completed == 0 || terminal == "stop" {
            baseline = terminal == "stop" ? (latest ?? source) : source
            record(["kind":"waiting_for_frame","seq":source.seq], revision)
        }
        if model.onDemand {
            // The reference arm has no SCStream to deliver the next target.
            // Refresh only the observation; never resubmit unchanged pixels.
            repeat {
                try Task.checkCancellation()
                guard active() else { return }
                do { try await surface.snapshot() }
                catch {
                    if !Task.isCancelled { stop("capture_failed") }
                    return
                }
                if let queued = slot.take() { observe(queued) }
            } while latest.map({ !needsDecision($0) }) ?? true
        } else if completed > 0 && !model.gridOnly && terminal == nil {
            // Even a non-visual action (e.g. a shortcut) needs its result
            // returned. A subsequent idle response will wait for a new event.
            baseline = nil
        }
    }

    private final class Turn { var failed = false }

    private final class Batch {
        var sent = 0
        var delivered = Set<Int>()
    }

    private func batch(_ commands: [RTCommand], _ source: RTFrame, _ revision: Int) async {
        guard !commands.isEmpty else { stop("invalid_decision"); return }
        let progress = Batch()
        defer {
            var prefix = 0
            while progress.delivered.contains(prefix) { prefix += 1 }
            if progress.sent > 0 { model.acknowledge(commands, completed: prefix) }
        }
        var points = [Point]()
        for command in commands {
            guard active(), !Task.isCancelled, version == revision else { break }
            // Only disjoint plain clicks can share an observation. Focus, navigation
            // and overlapping targets require a new decision on changed pixels.
            if progress.sent > 0 && (command.op != "click" || !command.modifiers.isEmpty ||
                points.contains(where: { abs(Double($0.x) - Double(command.x)) <= 32 && abs(Double($0.y) - Double(command.y)) <= 32 })) {
                break
            }
            if command.op == "stop" { stop("stop"); return }
            if command.op == "done" {
                if let frame = latest, !needsDecision(frame) { stop("done") }
                return
            }
            guard ["click","doubleClick","rightClick","scroll","drag","move","typeText","pressKey"].contains(command.op)
            else { stop("invalid_decision"); return }
            let before = progress.sent
            await submit(command, source, revision, progress)
            guard progress.sent > before else { break }
            points.append(Point(x: command.x, y: command.y))
            if command.op != "click" || !command.modifiers.isEmpty { break }
        }
        while active(), !Task.isCancelled, progress.delivered.count < progress.sent {
            await withCheckedContinuation { waiting = $0 }
        }
    }

    private func submit(_ result: RTCommand, _ source: RTFrame, _ revision: Int, _ batch: Batch? = nil) async {
        actionID = max(actionID + 1, requestID)
        let id = actionID, request = requestID, index = batch?.sent ?? 0
        let global = result.op != "click" || !result.modifiers.isEmpty
        let x = result.x, y = result.y, seq = source.seq
        let point = Point(x: x, y: y, serial: model.high ? id : 0)
        guard (0..<source.width).contains(x), (0..<source.height).contains(y),
              result.op != "drag" || ((0..<source.width).contains(result.x2) && (0..<source.height).contains(result.y2))
        else { stop("invalid_point"); return }
        func valid() -> Bool {
            if let queued = slot.take() { observe(queued) }
            guard active(), let frame = latest else { return false }
            let keyboard = result.op == "typeText" || result.op == "pressKey"
            guard !Task.isCancelled, final, version == revision,
                  keyboard || source.agrees(with: frame, x: x, y: y),
                  model.high || !global || !frame.changed(from: source) else {
                record(["kind": "stale", "seq": seq], revision)
                return false
            }
            // Repeated actions in a completed sequence are intentional. Only
            // fence an unresolved click from a previous decision at this pixel.
            if actions.contains(where: { key, value in
                if model.high {
                    return !global && !value.global && value.version == revision &&
                        value.request != request && key.x == x && key.y == y
                }
                return abs(key.x - x) <= 16 && abs(key.y - y) <= 16
            }) {
                record(["kind": "stale", "seq": seq, "duplicate": true], revision)
                return false
            }
            return true
        }
        guard valid() else { return }
        let approved = await confirm(x, y)
        guard valid() else { return }
        guard approved else { stop("declined"); return }
        record(["kind": "authorized", "seq": seq, "x": x, "y": y], revision)
        let validated = CACurrentMediaTime()
        record(["kind": "validated", "seq": seq, "x": x, "y": y, "at": validated], revision)
        guard active(), !Task.isCancelled, version == revision else { return }
        let at = CACurrentMediaTime()
        do {
            let completion: (Bool, Double) -> Void = { [weak self] ok, down in
                let received = CACurrentMediaTime()
                DispatchQueue.main.async { [weak self] in
                    guard let self, !self.stopped, let action = self.actions[point],
                          action.id == id, action.down == nil else { return }
                    self.pending -= 1
                    if self.model.high {
                        self.model.noteReceipt(request: request, action: id, command: result, ok: ok, down: down)
                    }
                    self.record(["kind": "receipt", "seq": seq, "ok": ok,
                                 "down": down, "level": "L1", "at": received], revision, id: request, action: id)
                    if self.model.high && revision != self.version {
                        self.actions.removeValue(forKey: point)
                        self.wake()
                        self.schedule()
                        return
                    }
                    guard ok else { self.stop("post_failed"); return }
                    if let batch {
                        batch.delivered.insert(index)
                        if batch.delivered.count == batch.sent { self.wake() }
                    }
                    self.receivedDown(point, down)
                }
            }
            if let batch {
                try surface.post(command: result, source: source, motion: { [weak self] x, y, phase, at in
                    guard let self, !self.stopped, self.version == revision else { return }
                    self.record(["kind":"motion","action_id":id,"seq":seq,"x":x,"y":y,"phase":phase,"at":at],
                                revision, id:request, action:id)
                }, completion: completion)
                batch.sent += 1
            } else {
                try surface.post(x: x, y: y, source: source, completion: completion)
            }
            pending += 1
            if model.high { retireSupersededFeedback() }
            if batch == nil && (waitForFeedback || spoken) { barrier = point }
            actions[point] = Action(id: id, request: request, global: global, frame: source, version: revision)
            lastClick = result.op == "click" ? [x, y] : []
            baseline = latest
            record(["kind": "post", "seq": seq, "x": x, "y": y, "at": at,
                    "op":result.op, "x2":result.x2, "y2":result.y2], revision)
            if barrier != nil && !stopped {
                record(["kind": "feedback_deferred", "seq": seq], revision)
            }
        } catch { stop("post_failed") }
    }
}
