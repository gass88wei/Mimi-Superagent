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
    private var feedbackTimer: Task<Void, Never>?
    private var spokenPosted = false
    private let limit: Int
    private let seconds: Double
    private let emit: ([String: Any]) -> Void
    private let confirm: (Int, Int) async -> Bool

    private var deadline: Double?
    private var timer: Task<Void, Never>?
    private var decision: Task<Void, Never>?
    private var latest: RTFrame?
    private var baseline: RTFrame? {
        didSet { differs = nil }
    }
    private var differs: Bool?
    private var observedCount = 0
    private var unknownCount = 0

    private func needsDecision(_ frame: RTFrame) -> Bool {
        guard let baseline else { return true }
        if frame.seq == baseline.seq { return false }
        if let differs { return differs }
        let changed = frame.changed(from: baseline)
        differs = changed
        return changed
    }
    private var posted = 0
    private var pending = 0
    private var stopped = false

    init(surface: RTSurface, model: RTModel, goal: String, limit: Int, seconds: Double,
         emit: @escaping ([String: Any]) -> Void,
         confirm: @escaping (Int, Int) async -> Bool,
         waitForFeedback: Bool = true, drained: @escaping () -> Void = {}) {
        self.waitForFeedback = waitForFeedback
        self.drained = drained
        self.surface = surface
        self.model = model
        self.goal = goal
        version = goal.isEmpty ? 0 : 1
        self.limit = limit
        self.seconds = seconds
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
        for verb in ["点击", "點擊", "单击", "單擊", "点按", "點按", "click ", "tap "] {
            if text.prefix(verb.count).lowercased() == verb {
                let target = text.dropFirst(verb.count).drop(while: { $0.isWhitespace })
                guard !target.isEmpty else { return nil }
                return [1] + Array(target.utf8)
            }
        }
        return [0] + Array(text.utf8)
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
        guard !spokenPosted else { return }
        let next = text.count <= 1500 && text.contains(where: { !$0.isWhitespace }) ? text : ""
        guard !spoken || !next.utf8.elementsEqual(goal.utf8) || self.final != final else { return }
        let key = Self.intentKey(next)
        let compatible = !self.final && key != nil && key == Self.intentKey(goal)
        version += 1
        spoken = true
        goal = next
        self.final = final
        if !compatible {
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
        guard deadline == nil, !stopped else { throw CancellationError() }
        guard limit > 0, seconds.isFinite, seconds > 0,
              seconds * 1e9 < Double(UInt64.max) else {
            stop("invalid_limits")
            throw POSIXError(.EINVAL)
        }
        deadline = CACurrentMediaTime() + seconds
        timer = Task { [weak self, seconds] in
            do { try await Task.sleep(nanoseconds: UInt64((seconds * 1e9).rounded(.up))) }
            catch { return }
            self?.stop("deadline")
        }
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
        timer?.cancel()
        feedbackTimer?.cancel()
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

    private func active() -> Bool {
        guard !stopped, let deadline else { return false }
        guard CACurrentMediaTime() < deadline else {
            stop("deadline")
            return false
        }
        return true
    }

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
        if model.high && final && pending == 0 && waiting != nil && hasFeedbackFrame { wake() }
        schedule()
    }

    private func feedback(_ point: Point) {
        guard let action = actions[point], let down = action.down,
              let change = action.change, change.shown > down else { return }
        actions.removeValue(forKey: point)
        observedCount += 1
        record(["kind": "feedback", "seq": action.frame.seq, "frame_seq": change.seq,
                "shown": change.shown, "target_changed": true, "visual_feedback_observed": true, "level": "L3"], action.version, id: action.request, action: action.id)
        if barrier == point { finishFeedback(point, observed: true, action: action) }
    }

    private func finishFeedback(_ point: Point, observed: Bool, action: Action) {
        guard !stopped, barrier == point else { return }
        barrier = nil
        if !observed {
            actions.removeValue(forKey: point)
            unknownCount += 1
        }
        feedbackTimer?.cancel()
        record(["kind": observed ? "visual_feedback_observed" : "visual_feedback_unknown",
                "seq": action.frame.seq, "level": "L3"], action.version, id: action.request, action: action.id)
        if pending == 0 && (spokenPosted || posted == limit) {
            stop(spokenPosted ? "done" : "limit")
        } else if !observed {
            stop("feedback_unknown")
        } else {
            // A transient L3 change may have reverted before L1 arrived.
            // Keep the post baseline so that identical pixels cannot retrigger.
            schedule()
        }
    }

    private func receivedDown(_ point: Point, _ down: Double) {
        actions[point]?.down = down
        feedback(point)
        if barrier == point {
            feedbackTimer?.cancel()
            feedbackTimer = Task { [weak self] in
                do { try await Task.sleep(nanoseconds: 1_000_000_000) }
                catch { return }
                guard let self, let action = self.actions[point] else { return }
                self.finishFeedback(point, observed: false, action: action)
            }
        }
        if pending == 0 && barrier == nil && !nativeBatch {
            if spokenPosted { stop("done") }
            else if posted == limit { stop("limit") }
        }
    }

    private func schedule() {
        guard active(), (!model.high || pending == 0), barrier == nil, !goal.isEmpty, !spokenPosted, decision == nil, posted < limit,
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
                else { stop("model_failed") }
            }
        }
    }

    // One request, one ordered consumer. The producer can receive more items and
    // usage while input is in flight. Neither waits for the optical renderer.
    private func highTurn(_ prompt: String, _ source: RTFrame, _ revision: Int) async throws {
        let (stream, sink) = AsyncThrowingStream<[RTCommand], Error>.makeStream()
        let request = requestID
        let producer = Task {
            try await model.flow(goal: prompt, frame: source, requestID: request, sink: sink)
        }
        nativeBatch = true
        defer {
            producer.cancel()
            nativeBatch = false
        }
        var completed = 0
        var stale = false
        var terminal: String?
        for try await commands in stream {
            try Task.checkCancellation()
            if !final { await withCheckedContinuation { waiting = $0 } }
            try Task.checkCancellation()
            guard active(), final else { return }
            if completed == 0 && !prompt.utf8.elementsEqual(goal.utf8) &&
                (commands.count != 1 || commands.first?.op != "click") {
                baseline = nil
                return
            }
            record(["kind":"item_ready", "seq":source.seq, "count":commands.count], revision)
            for command in commands {
                try Task.checkCancellation()
                guard active(), !stale else { break }
                if ["done","stop"].contains(command.op) {
                    terminal = command.op
                    break
                }
                if let queued = slot.take() { observe(queued) }
                let keyboard = ["typeText","pressKey"].contains(command.op)
                // Ordered editing can change its own pixels. Rebind only keyboard
                // continuations, with focused-element validation in Surface.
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
                if posted == limit { stop("limit"); return }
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
        if let terminal { stop(terminal); return }
        try model.commit(result, completed: completed)
        if stale && completed == 0 && latest?.changed(from: source) != true {
            stop("stale_action")
            return
        }
        // Only the next decision needs a post-action observation. Accept a
        // relevant frame already received during SSE, or wake on change.
        if model.onDemand {
            try await surface.snapshot()
        } else if completed > 0 && !hasFeedbackFrame {
            let release = Task { [weak self] in
                do { try await Task.sleep(nanoseconds: 350_000_000) } catch { return }
                self?.wake()
            }
            await withCheckedContinuation { waiting = $0 }
            release.cancel()
        }
        try Task.checkCancellation()
        if let queued = slot.take() { observe(queued) }
        baseline = nil
    }

    private var lastDown: Double?
    private var hasFeedbackFrame: Bool {
        guard let latest, let lastDown, let baseline else { return false }
        return latest.shown > lastDown && latest.changed(from: baseline)
    }

    private var nativeBatch = false
    private final class Batch {
        var sent = 0
        var delivered = Set<Int>()
    }

    private func batch(_ commands: [RTCommand], _ source: RTFrame, _ revision: Int) async {
        guard !commands.isEmpty else { stop("invalid_decision"); return }
        nativeBatch = true
        let progress = Batch()
        defer {
            nativeBatch = false
            var prefix = 0
            while progress.delivered.contains(prefix) { prefix += 1 }
            if progress.sent > 0 { model.acknowledge(commands, completed: prefix) }
            if pending == 0 && (spokenPosted || posted == limit) { stop(spokenPosted ? "done" : "limit") }
        }
        var points = [Point]()
        for command in commands {
            guard active(), !Task.isCancelled, version == revision, posted < limit else { break }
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
            guard active(), posted < limit, let frame = latest else { return false }
            guard !Task.isCancelled, final, version == revision,
                  source.agrees(with: frame, x: x, y: y),
                  (!global || (model.high && !["typeText","pressKey"].contains(result.op))) || !frame.changed(from: source) else {
                record(["kind": "stale", "seq": seq], revision)
                return false
            }
            // Match the target ROI used by RTFrame.agrees, including pointer jitter.
            if actions.contains(where: { key, value in
                abs(key.x - x) <= 16 && abs(key.y - y) <= 16 &&
                    (!model.high || (!global && !value.global && value.version == revision))
            }) {
                record(["kind": "stale", "seq": seq, "duplicate": true], revision)
                return false
            }
            guard actions.count < (model.high ? 32 : 8) else { stop("unresolved_limit"); return false }
            return true
        }
        guard valid() else { return }
        let approved = await confirm(x, y)
        guard valid() else { return }
        guard approved else { stop("declined"); return }
        record(["kind": "authorized", "seq": seq, "x": x, "y": y], revision)
        guard valid() else { return }
        let validated = CACurrentMediaTime()
        record(["kind": "validated", "seq": seq, "x": x, "y": y, "at": validated], revision)
        guard valid() else { return }
        let at = CACurrentMediaTime()
        do {
            let completion: (Bool, Double) -> Void = { [weak self] ok, down in
                let received = CACurrentMediaTime()
                DispatchQueue.main.async { [weak self] in
                    guard let self, !self.stopped, let action = self.actions[point],
                          action.id == id, action.down == nil else { return }
                    self.pending -= 1
                    self.record(["kind": "receipt", "seq": seq, "ok": ok,
                                 "down": down, "level": "L1", "at": received], revision, id: request, action: id)
                    if self.model.high && revision != self.version {
                        self.actions.removeValue(forKey: point)
                        self.wake()
                        self.schedule()
                        return
                    }
                    guard ok else { self.stop("post_failed"); return }
                    if self.model.high {
                        self.lastDown = down
                        Task { [weak self] in
                            try? await Task.sleep(nanoseconds: 1_000_000_000)
                            guard let self, self.actions.removeValue(forKey: point) != nil else { return }
                            self.unknownCount += 1
                            self.record(["kind":"visual_feedback_unknown", "seq":seq, "level":"L3"],
                                        revision, id:request, action:id)
                        }
                    }
                    if let batch {
                        batch.delivered.insert(index)
                        if batch.delivered.count == batch.sent { self.wake() }
                    }
                    self.receivedDown(point, down)
                }
            }
            if let batch {
                try surface.post(command: result, source: source, completion: completion)
                batch.sent += 1
                Task { [weak self] in
                    do { try await Task.sleep(nanoseconds: 1_000_000_000) }
                    catch { return }
                    guard let self, let action = self.actions[point], action.id == id,
                          action.down == nil else { return }
                    self.stop("receipt_timeout")
                }
            } else {
                try surface.post(x: x, y: y, source: source, completion: completion)
            }
            posted += 1
            pending += 1
            spokenPosted = spoken && !model.high
            if batch == nil && (waitForFeedback || spoken || posted == limit) { barrier = point }
            actions[point] = Action(id: id, request: request, global: global, frame: source, version: revision)
            lastClick = result.op == "click" ? [x, y] : []
            baseline = latest
            record(["kind": "post", "seq": seq, "x": x, "y": y, "at": at,
                    "op":result.op, "x2":result.x2, "y2":result.y2], revision)
            if barrier != nil && !stopped {
                // Bound missing L1 separately from the visual wait after delivery.
                feedbackTimer = Task { [weak self] in
                    do { try await Task.sleep(nanoseconds: 1_000_000_000) }
                    catch { return }
                    guard let self, let action = self.actions[point],
                          action.id == id, action.down == nil else { return }
                    self.stop("receipt_timeout")
                }
                record(["kind": "feedback_deferred", "seq": seq], revision)
            }
        } catch { stop("post_failed") }
    }
}
