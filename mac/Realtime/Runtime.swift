import Foundation
import QuartzCore

@available(macOS 14.0, *)
final class RTFrameSlot: @unchecked Sendable {
    private let lock = NSLock()
    private var frame: RTFrame?
    private var closed = false
    private var overwrittenChange = false
    private var evidence: RTFrame?
    private var delivered: RTFrame?
    private var prediction: RTFrame?

    func watch(_ source: RTFrame?) {
        lock.withLock { if !closed { prediction = source } }
    }

    // Linearization point for the first command from a promoted turn. A
    // sample admitted before this claim must be checked even if MainActor
    // has not drained it yet. Never hold this lock across native input.
    func claim(_ source: RTFrame) -> Bool {
        lock.withLock {
            guard !closed, prediction?.seq == source.seq, !overwrittenChange,
                  frame.map({ !$0.changed(from:source) }) ?? true else { return false }
            prediction = nil
            return true
        }
    }

    // Only the empty-to-full transition queues a main-thread drain.
    func offer(_ next: RTFrame) -> Bool {
        lock.withLock {
            guard !closed, (frame ?? delivered).map({ next.seq > $0.seq }) ?? true else { return false }
            let schedule = frame == nil
            // Retain evidence of an intervening scene even when the latest
            // sample returns to the predicted image before MainActor drains.
            if let frame, !overwrittenChange, let fixed = prediction ?? delivered {
                // Adjacent frames can be within RGB tolerance even if an
                // intermediate one differs materially from the fixed source.
                overwrittenChange = frame.changed(from: fixed)
                if overwrittenChange { evidence = frame }
            }
            frame = next
            return schedule
        }
    }

    func takeBurst() -> (frame: RTFrame, conflict: Bool, evidence: RTFrame?)? {
        lock.withLock {
            guard let value = frame else { return nil }
            frame = nil
            delivered = value
            defer { overwrittenChange = false; evidence = nil }
            return (value, overwrittenChange, evidence)
        }
    }

    func current(_ source: RTFrame) -> Bool {
        lock.withLock {
            !closed && !overwrittenChange && (frame.map { $0.sameGeometry(as:source) && !$0.changed(from:source) } ?? true)
        }
    }

    func take() -> RTFrame? { takeBurst()?.frame }

    func close() {
        lock.withLock {
            closed = true
            delivered = nil
            prediction = nil
            evidence = nil
            frame = nil
        }
    }
}

// Same scheduling/transport stack in the app and in held-event tests.
// The capture and physical input boundary is the only device substitution.
@available(macOS 14, *)
@MainActor protocol RTInputSurface: AnyObject {
    var canPipelineClicks: Bool { get }
    var desktop: Bool { get }
    func observesLayers(_ frame:RTFrame) -> Bool
    func clickScope(_ command: RTCommand, source: RTFrame) -> UInt32?
    func start(onFrame: @escaping (RTFrame) -> Void, onStop: @escaping (String) -> Void) async throws
    func invalidatePending()
    func keyboardGuard() -> @MainActor () -> Bool
    func post(command: RTCommand, source: RTFrame, clickWindow: UInt32?, focusGuard: (@MainActor () -> Bool)?,
              motion: @escaping @MainActor (Double,Double,String,Double) -> Void,
              completion: @escaping (Bool,Double) -> Void) throws
    func post(x: Int, y: Int, source: RTFrame, completion: @escaping (Bool,Double) -> Void) throws
    func cancel()
    func stop()
}

@available(macOS 14, *)
extension RTInputSurface {
    func observesLayers(_ frame:RTFrame) -> Bool { frame.windowLayers.isEmpty }
}

@available(macOS 14, *)
extension RTSurface: RTInputSurface {}

@available(macOS 14.0, *)
@MainActor final class RTRuntime {
    private let slot = RTFrameSlot()
    private let surface: any RTInputSurface
    private let model: RTModel
    let context: PersistentTaskContext
    private var goal: String { get { context.goal } set { context.goal = newValue } }
    private var version: Int { get { context.revision } set { context.revision = newValue } }
    private var final: Bool { get { context.final } set { context.final = newValue } }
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
    private var legacyWaiter: CheckedContinuation<Void, Never>?
    private struct Point: Hashable { let x, y: Int; var packet = 0 }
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

    private var started: Bool { get { context.started } set { context.started = newValue } }
    private lazy var live = RTHighLoop(
        model: model, task: context, emit: emit,
        current: { [weak self] in self?.slot.current($0) ?? false },
        drain: { [weak self] in self?.drainFrame() },
        watch: { [weak self] in self?.slot.watch($0) },
        claim: { [weak self] in self?.slot.claim($0) ?? false },
        register: { [weak self] id, seq, revision in
            guard let self else { return }
            self.reports[id] = (seq, revision)
            self.networkEvents(id)
        },
        settled: { [weak self] in self?.finishDrain() },
        end: { [weak self] reason in self?.stop(reason) }
    )
    private var decision: Task<Void, Never>?
    private var latest: RTFrame? { context.vision.current }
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
    private var pending = 0
    private var stopped: Bool { get { context.cancelled } set { context.cancelled = newValue } }

    init(surface: any RTInputSurface, model: RTModel, goal: String,
         adapter: RTVisualAdapter? = nil, bind: ((String) -> RTVisualAdapter?)? = nil,
         bindVisual: ((RTFrame,[Int]) -> RTVisualAdapter?)? = nil,
         bindRule: ((RTVisualRule,RTFrame,[Int]?) -> RTVisualAdapter?)? = nil, encoding: RTEncodingPort? = nil, deadline: @escaping () -> Double? = { nil },
         emit: @escaping ([String: Any]) -> Void,
         confirm: @escaping (Int, Int) async -> Bool,
         waitForFeedback: Bool = true, drained: @escaping () -> Void = {}) {
        self.waitForFeedback = waitForFeedback
        self.drained = drained
        self.surface = surface
        self.model = model
        self.context = PersistentTaskContext(surface:surface, goal:goal, adapter:adapter,
            authorize:confirm, deadline:deadline,
            encoding:encoding ?? RTEncodingPort(offer:{ frame in model.preencode(frame) }, cancel:{}))
        self.context.bind = bind
        self.context.bindVisual = bindVisual
        self.context.bindRule = bindRule
        self.emit = emit
        self.confirm = confirm
    }

    private func finishDrain(networkExpired: Bool = false) {
        guard stopped, !didDrain, networkExpired || reports.isEmpty,
              !model.high || !live.hasPendingInput else { return }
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
        event["task_id"] = context.id.uuidString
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

    static func matchesVerb(_ prompt: String, command: RTCommand?) -> Bool {
        let ops = ["", "click", "doubleClick", "rightClick", "scroll", "drag", "move", "typeText", "pressKey"]
        guard let key = intentKey(prompt)?.first, key > 0 else { return false }
        return command?.op == ops[Int(key)]
    }

    private func wake() {
        let continuation = legacyWaiter
        legacyWaiter = nil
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
        if model.high {
            live.dispatch(.revised(compatible:compatible,ready:final || key != nil))
            return
        }
        if !compatible {
            barrier = nil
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
                DispatchQueue.main.async { [weak self] in
                    self?.drainFrame()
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
        context.completed = reason == "done"
        if context.completed { record(["kind":"task_completed","source":context.completionSource,"at":CACurrentMediaTime()]) }
        slot.close()
        surface.cancel()
        if model.high {
            live.dispatch(.cancel)
            observedCount = live.observed
            unknownCount = live.unknown
        }
        decision?.cancel()
        wake()
        context.vision.stop()
        baseline = nil
        surface.stop()
        for action in actions.values {
            unknownCount += 1
            record(["kind": "visual_feedback_unknown", "level": "L3", "seq": action.frame.seq],
                   action.version, id: action.request, action: action.id)
        }
        actions.removeAll()
        record(["kind": "stopped", "reason": reason, "completion_source":context.completed ? context.completionSource : "none", "feedback_observed": observedCount,
                "feedback_unknown": unknownCount, "at": CACurrentMediaTime()])
        if reports.isEmpty && (!model.high || !live.hasPendingInput) { finishDrain() }
        else {
            // Keep the session and runtime alive for trailing usage, never the input surface.
            drainTimer = Task { [self] in
                do { try await Task.sleep(nanoseconds: 1_000_000_000) }
                catch { return }
                reports.removeAll()
                finishDrain(networkExpired: true)
            }
        }
    }

    // Optional, independent application acknowledgement. Neither L1 nor a
    // visual transition is sufficient to claim task success.
    func confirmEffect(actionID: Int, success: Bool) {
        guard let record = context.history[actionID],
              record.effect == .unknown || record.effect == .changed else { return }
        context.history[actionID]?.effect = success ? .confirmed : .rejected
    }

    private func active() -> Bool { started && !stopped }

    private func drainFrame() {
        guard let burst = slot.takeBurst() else { return }
        if model.high && burst.conflict {
            live.dispatch(.conflict(burst.evidence))
        }
        observe(burst.frame)
    }

    private func observe(_ frame: RTFrame) {
        guard active(), latest.map({ frame.seq > $0.seq }) ?? true else { return }
        let previous = latest
        let geometryChanged = context.vision.accept(frame)
        if model.high {
            live.dispatch(.frame(frame,geometryChanged:geometryChanged))
            return
        }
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
        feedback(point)
    }

    // PR37 / V2 reference scheduler only.
    private func schedule() {
        guard active(), !model.high, barrier == nil, !goal.isEmpty, decision == nil,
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
                    await withCheckedContinuation { self.legacyWaiter = $0 }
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
            await withCheckedContinuation { legacyWaiter = $0 }
        }
    }

    private func submit(_ result: RTCommand, _ source: RTFrame, _ revision: Int, _ batch: Batch? = nil) async {
        actionID = max(actionID + 1, requestID)
        let id = actionID, request = requestID, index = batch?.sent ?? 0
        let global = result.op != "click" || !result.modifiers.isEmpty
        let x = result.x, y = result.y, seq = source.seq
        let keyboard = result.op == "typeText" || result.op == "pressKey"
        // Non-positional input has no pointer target. Its placeholder (0,0)
        // must not collide with an unresolved click in the top-left corner.
        let point = Point(x: x, y: y, packet: keyboard ? id : 0)
        guard (0..<source.width).contains(x), (0..<source.height).contains(y),
              result.op != "drag" || ((0..<source.width).contains(result.x2) && (0..<source.height).contains(result.y2))
        else { stop("invalid_point"); return }
        func valid() -> Bool {
            if let queued = slot.take() { observe(queued) }
            guard active(), let frame = latest else { return false }
            guard !Task.isCancelled, final, version == revision,
                  keyboard || source.agrees(with: frame, x: x, y: y),
                  !global || !frame.changed(from: source) else {
                record(["kind": "stale", "seq": seq], revision)
                return false
            }
            if !keyboard && actions.keys.contains(where: { key in
                return key.packet == 0 && abs(key.x - x) <= 16 && abs(key.y - y) <= 16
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
                    self.record(["kind": "receipt", "seq": seq, "ok": ok,
                                 "down": down, "level": "L1", "at": received], revision, id: request, action: id)
                    guard ok else { self.stop("post_failed"); return }
                    if let batch {
                        batch.delivered.insert(index)
                        if batch.delivered.count == batch.sent { self.wake() }
                    }
                    self.receivedDown(point, down)
                }
            }
            if let batch {
                try surface.post(command: result, source: source, clickWindow:nil, focusGuard:nil, motion: { [weak self] x, y, phase, at in
                    guard let self, !self.stopped, self.version == revision else { return }
                    self.record(["kind":"motion","action_id":id,"seq":seq,"x":x,"y":y,"phase":phase,"at":at],
                                revision, id:request, action:id)
                }, completion: completion)
                batch.sent += 1
            } else {
                try surface.post(x: x, y: y, source: source, completion: completion)
            }
            pending += 1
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
