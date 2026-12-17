import Foundation
import QuartzCore

@available(macOS 14, *)
@MainActor final class RTActionQueue {
    var owner, successor: RTHighLoop.Batch?
    // A sealed turn may finish its network tail after transferring the sole
    // input authority. It has no permission to emit any further commands.
    var closing: RTHighLoop.Batch?
    // Only one certified child can have effects while a sealed parent closes.
    // A correction revokes its authority, but it still owes ordered history.
    var historyOnly: RTHighLoop.Batch?
    var outstanding = [Int: RTHighLoop.Input]()
    var feedback = [Int: RTHighLoop.Input]()
    // A goal change revokes authority but does not undo physical effects.
    var unverifiedClicks = [RTHighLoop.Pixel: Double]()
    var local: RTPlannedAction?
    var approval: Task<Void, Never>?
    var approvalID = 0
    var confirming: RTTaskStamp?
    func revokeLocal() {
        approvalID += 1
        approval?.cancel()
        approval = nil
        local = nil
    }
}

// MainActor owns transitions, not network I/O. A turn may read ahead but only
// the current owner may post input. Physical order and receipt order differ.
@available(macOS 14, *)
@MainActor final class RTHighLoop {
    final class Turn {
        var producer: Task<RTDecision, Error>?
        var consumer: Task<Void, Never>?
        var result: RTDecision?
        func cancel() {
            consumer?.cancel()
            producer?.cancel()
        }
    }

    final class Batch {
        let request = Turn()
        let id: Int
        var revision: Int
        var earlyFrom: Int?
        var committedIntent: String?
        let source: RTFrame
        let goal: String
        let focus: @MainActor () -> Bool
        var approval: Task<Void, Never>?
        var queue = [RTCommand]()
        var cursor = 0
        // One entry for each submitted command, even when the scope is unknown.
        var windows = [UInt32?]()
        var stale = false
        var reconciled = false
        var last: Input?
        var terminal: String?
        var childAttempted = false
        var promoted = false

        init(
            _ id: Int, _ revision: Int, _ source: RTFrame, _ goal: String,
            focus: @escaping @MainActor () -> Bool
        ) {
            self.id = id
            self.revision = revision
            self.source = source
            self.goal = goal
            self.focus = focus
        }

        func cancel() {
            request.cancel()
            approval?.cancel()
        }
    }

    struct Pixel: Hashable { let x, y: Int }
    final class Input {
        var local = false
        var targetID: String?
        var targetEpoch: Int?
        let id, request, revision: Int
        let command: RTCommand
        let source: RTFrame
        var posted: Double = 0
        var down: Double?
        var change: (Int, Double)?
        var point: Pixel { Pixel(x: command.x, y: command.y) }
        init(_ id: Int, _ request: Int, _ revision: Int, _ command: RTCommand, _ source: RTFrame) {
            self.id = id
            self.request = request
            self.revision = revision
            self.command = command
            self.source = source
        }

        func changed(_ frame: RTFrame) -> Bool {
            guard frame.shown > (down ?? posted), frame.seq > source.seq,
                frame.sameGeometry(as: source)
            else { return false }
            if command.op == "click" {
                return !source.agrees(with: frame, x: command.x, y: command.y)
            }
            return frame.changed(from: source)
        }
    }

    private let model: RTModel
    private var surface: any RTInputSurface { task.surface }
    private var confirm: (Int, Int) async -> Bool { task.authorize }
    private let emit: ([String: Any]) -> Void
    private let drain: () -> Void
    private let watch: (RTFrame?) -> Void
    private var decisionNote: String?
    private var decisionReason: String? = "initial"
    private let current: (RTFrame) -> Bool
    private var expired: Bool { task.deadline().map { CACurrentMediaTime() >= $0 } ?? false }
    private let claim: (RTFrame) -> Bool
    private let register: (Int, Int, Int) -> Void
    private let end: (String) -> Void
    private let settled: () -> Void
    var hasPendingInput: Bool { !queue.outstanding.isEmpty }
    private let task: PersistentTaskContext
    private var queue: RTActionQueue { task.actions }
    private var stopped: Bool { task.cancelled }
    private var scheduled = false
    private var goal: String { task.goal }
    private var final: Bool { task.final }
    private var ready: Bool {
        get { task.ready }
        set { task.ready = newValue }
    }
    private var revision: Int { task.revision }
    private var frame: RTFrame? { task.vision.current }
    private var parked: RTFrame?
    private(set) var observed = 0
    private(set) var unknown = 0

    init(
        model: RTModel, task: PersistentTaskContext,
        emit: @escaping ([String: Any]) -> Void, current: @escaping (RTFrame) -> Bool,
        drain: @escaping () -> Void, watch: @escaping (RTFrame?) -> Void,
        claim: @escaping (RTFrame) -> Bool,
        register: @escaping (Int, Int, Int) -> Void, settled: @escaping () -> Void,
        end: @escaping (String) -> Void
    ) {
        self.model = model
        self.task = task
        self.emit = emit
        self.drain = drain
        self.watch = watch
        self.current = current
        self.claim = claim
        self.register = register
        self.end = end
        self.settled = settled
    }

    // Synchronous routing on the state owner. Producers keep their own
    // executor and buffering policy. A reentrant event cannot bypass the
    // revision/owner checks at admission and at the physical boundary.
    enum Event {
        case revised(compatible: Bool, ready: Bool)
        case frame(RTFrame, geometryChanged: Bool)
        case conflict(RTFrame?)
        case commands(Batch, [RTCommand])
        case response(Batch, RTDecision)
        case failure(Batch, String)
        case tracked(RTTrackingJob, CGRect?, RTVisualTarget?)
        case solved(RTSpatialJob, RTCommand?)
        case receipt(Input, Bool, Double, Double)
        case cancel
    }

    func dispatch(_ input: Event) {
        switch input {
        case .receipt(let action, let ok, let down, let time):
            // Receipts must settle even after revocation.
            receipt(action, ok: ok, down: down, at: time)
        case .cancel: stop()
        default:
            guard !stopped else { return }
            switch input {
            case .revised(let compatible, let ready):
                intent(compatible: compatible, ready: ready)
            case .frame(let sample, let changed):
                if changed { geometryChanged() }
                observe(sample)
            case .conflict(let evidence):
                if let evidence { observeFeedback(evidence) }
                invalidatePrediction()
            case .commands(let batch, let commands):
                if owns(batch) { admit(commands, to: batch) }
            case .response(let batch, let result):
                guard owns(batch) else { return }
                guard batch.queue == result.commands else {
                    fail(batch, "invalid_stream")
                    return
                }
                batch.request.result = result
                if result.commands.first?.op != "follow_target" {
                    task.decisions.append((batch.id, batch.revision, result.commands.first?.op ?? "wait"))
                }
                var stats: [String: Any] = result.timings.filter { $0.value.isFinite }
                stats["op"] = "tools"
                log("decision", batch, stats)
                kick()
            case .failure(let batch, let reason):
                if owns(batch) { fail(batch, reason) }
            case .tracked(let job, let dirty, let target):
                tracked(job, (dirty, target))
            case .solved(let job, let command):
                solved(job, command)
            case .receipt, .cancel: break
            }
        }
    }

    private func event(
        _ kind: String, _ request: Int, _ version: Int, _ seq: Int,
        _ fields: [String: Any] = [:]
    ) {
        var row = fields
        row["kind"] = kind
        row["task_id"] = task.id.uuidString
        if row["geometry_epoch"] == nil { row["geometry_epoch"] = task.vision.geometryEpoch }
        row["seq"] = seq
        row["intent_version"] = version
        row["request_id"] = request
        if row["at"] == nil { row["at"] = CACurrentMediaTime() }
        emit(row)
    }

    private func log(_ kind: String, _ turn: Batch, _ fields: [String: Any] = [:]) {
        event(kind, turn.id, turn.revision, turn.source.seq, fields)
    }

    private func report(_ kind: String, _ input: Input, _ fields: [String: Any] = [:]) {
        var row = fields
        row["action_id"] = input.id
        if let record = task.history[input.id] { row["geometry_epoch"] = record.geometry }
        if input.local {
            row["local"] = true
            row["target_id"] = input.targetID
            row["target_epoch"] = input.targetEpoch
        }
        event(kind, input.request, input.revision, input.source.seq, row)
    }

    private func owns(_ turn: Batch) -> Bool {
        !stopped && (queue.owner === turn || queue.successor === turn || queue.closing === turn)
    }

    private func discardSuccessor() {
        if let child = queue.successor {
            queue.successor = nil
            watch(nil)
            child.cancel()
            log("cancellation", child)
        }
    }

    func invalidatePrediction() {
        discardSuccessor()
        if let turn = queue.owner, turn.promoted && turn.cursor == 0 {
            watch(nil)
            turn.cancel()
            log("cancellation", turn)
            queue.owner = queue.closing
            queue.closing = nil
            parked = nil
            kick()
        }
    }

    private func invalidate(keepTail: Bool = false) {
        if !keepTail { queue.historyOnly = nil }
        if !keepTail, let parent = queue.closing {
            queue.closing = nil
            parent.cancel()
            log("cancellation", parent)
        }
        watch(nil)
        discardSuccessor()
        if let old = queue.owner {
            if keepTail && old.cursor > 0 && !old.reconciled && old.request.result != nil {
                queue.historyOnly = old
            }
            queue.owner = nil
            old.cancel()
            log("cancellation", old)
        }
    }

    private func intent(compatible: Bool, ready: Bool) {
        guard !stopped else { return }
        self.ready = ready
        decisionReason = "intent"
        queue.revokeLocal()
        task.clearPlan()
        task.vision.registry.solution = nil
        task.vision.registry.solving = nil
        task.vision.registry.unavailable = nil
        task.vision.spatial.discardPending()
        if let frame { track(frame) }
        if compatible {
            // ASR partial -> equivalent final keeps the authority generation.
            queue.owner?.revision = revision
            queue.successor?.revision = revision
            if queue.owner?.earlyFrom == queue.closing?.id { queue.closing?.revision = revision }
        } else {
            surface.invalidatePending()
            decisionNote = nil
            task.lastTrigger = nil
            invalidate(keepTail: true)
            // The session owns history. A correction revokes execution
            // authority without erasing completed turns or unresolved L1s.
            parked = nil
            retireFeedback()
        }
        kick()
    }

    private func observe(_ sample: RTFrame) {
        guard !stopped else { return }
        let initial = task.vision.previous == nil
        let changed = task.vision.previous.map { sample.changed(from: $0) } ?? true
        // A transient conflict invalidates the prediction permanently, even
        // if a subsequent frame restores exactly the old pixels.
        if let child = queue.successor, sample.changed(from: child.source) { discardSuccessor() }
        if let turn = queue.owner,
            turn.promoted && turn.cursor == 0 && sample.changed(from: turn.source)
        {
            invalidatePrediction()
        }
        if changed, let prior = task.vision.previous {
            for (point, at) in Array(queue.unverifiedClicks)
            where sample.shown > at && !prior.agrees(with: sample, x: point.x, y: point.y) {
                queue.unverifiedClicks.removeValue(forKey: point)
            }
        }
        track(sample)
        let relevant = queue.owner?.last.map { $0.changed(sample) } ?? changed
        emit([
            "kind": "frame", "task_id": task.id.uuidString, "geometry_epoch": task.vision.geometryEpoch,
            "seq": sample.seq, "intent_version": revision, "shown": sample.shown,
            "received": sample.received, "width": sample.width, "height": sample.height,
            "visual_state": initial
                ? "initial" : !changed ? "unchanged" : relevant ? "changed" : "outside_target",
            "relevant": relevant, "at": CACurrentMediaTime(),
        ])
        observeFeedback(sample)
        kick()
    }

    func observeFeedback(_ sample: RTFrame) {
        for item in Array(queue.feedback.values)
        where task.history[item.id]?.geometry == task.vision.geometryEpoch && item.changed(sample) {
            item.change = (sample.seq, sample.shown)
            resolveFeedback(item)
        }
    }

    func stop() {
        invalidate()
        queue.revokeLocal()
        task.clearPlan()
        parked = nil
        retireFeedback(all: true)
        for item in queue.outstanding.values {
            task.history[item.id]?.delivery = .unknown
            report("receipt_unknown", item)
        }
    }

    private func resolveFeedback(_ input: Input) {
        guard let down = input.down, let (seq, shown) = input.change, shown > down,
            queue.feedback.removeValue(forKey: input.id) != nil
        else { return }
        task.history[input.id]?.changedAt = seq
        if task.history[input.id]?.effect == .unknown { task.history[input.id]?.effect = .changed }
        observed += 1
        report(
            "feedback", input,
            [
                "level": "L3", "frame_seq": seq, "shown": shown,
                "target_changed": true, "visual_feedback_observed": true,
            ])
    }

    private func retireFeedback(all: Bool = false) {
        for input in Array(queue.feedback.values) where all || input.down != nil {
            queue.feedback.removeValue(forKey: input.id)
            unknown += 1
            report("visual_feedback_unknown", input, ["level": "L3"])
        }
    }

    // Admission never waits for final speech, physical input or another turn's
    // trailer. A cancellation fences both tasks even if a delegate replies late.
    private func launch(_ sample: RTFrame, after parent: Batch? = nil, note: String? = nil) {
        task.requestID += 1
        let id = task.requestID
        watch(parent == nil ? nil : sample)
        let check: @MainActor () -> Bool
        check = surface.keyboardGuard()
        let turn = Batch(id, revision, sample, goal, focus: check)
        if let parent {
            parent.childAttempted = true
            queue.successor = turn
        } else {
            parked = nil
            queue.owner = turn
        }
        register(id, sample.seq, revision)
        let cause = parent != nil ? "lookahead" : decisionReason ?? "no_active_plan"
        if parent == nil { decisionReason = nil }
        var fields: [String: Any] = ["provisional": !final, "lookahead": parent != nil, "cause":cause]
        if let parent { fields["predecessor"] = parent.id }
        log("request_started", turn, fields)
        guard owns(turn) else { return }
        let (stream, sink) = AsyncThrowingStream<[RTCommand], Error>.makeStream()
        let prompt = goal
        let context = [note, task.ledger].compactMap { $0 }.joined(separator:" ")
        let producer = Task { [model] in
            try await model.flow(
                goal: prompt, frame: sample, requestID: id, observation: context.isEmpty ? nil : context, sink: sink)
        }
        turn.request.producer = producer
        turn.request.consumer = Task { [weak self, weak turn] in
            do {
                for try await batch in stream {
                    guard let self, let turn, self.owns(turn), !Task.isCancelled else { return }
                    self.dispatch(.commands(turn, batch))
                }
                try Task.checkCancellation()
                let result = try await producer.value
                guard let self, let turn, self.owns(turn), !Task.isCancelled else { return }
                self.dispatch(.response(turn, result))
            } catch {
                guard let self, let turn, self.owns(turn), !Task.isCancelled else { return }
                if error is CancellationError {
                    if self.queue.closing === turn || turn.cursor > 0
                        || self.task.semantic?.request == turn.id
                    {
                        self.end("invalid_stream")
                    } else if self.queue.owner === turn && turn.earlyFrom != nil && self.queue.closing != nil
                    {
                        self.invalidatePrediction()
                    } else if self.queue.successor === turn {
                        self.discardSuccessor()
                    } else {
                        self.invalidate(keepTail: true)
                        self.parked = nil
                    }
                    self.kick()
                } else {
                    self.dispatch(.failure(turn, self.model.stopReason(error)))
                }
            }
        }
    }

    private func fail(_ turn: Batch, _ why: String) {
        log("turn_failed", turn, ["reason":why])
        if queue.closing === turn {
            end(why)
        } else if queue.successor === turn {
            discardSuccessor()
            kick()
        } else if !final {
            invalidate(keepTail: true)
            ready = false
        } else {
            end(why)
        }
    }

    private func admit(_ commands: [RTCommand], to turn: Batch) {
        guard !commands.isEmpty else { return }
        guard queue.closing !== turn, turn.queue.last?.dispatch != "independent_last" else {
            fail(turn, "invalid_stream")
            return
        }
        if (commands.contains { $0.op == "target_plan" } || turn.queue.first?.op == "target_plan") &&
            (!turn.queue.isEmpty || !commands.allSatisfy { $0.op == "target_plan" }) {
            fail(turn, "invalid_stream")
            return
        }
        if turn === queue.owner { discardSuccessor() }
        log("item_ready", turn, ["count": commands.count])
        for command in commands {
            turn.queue.append(command)
            log("enqueued", turn, ["ordinal": turn.queue.count - 1])
        }
        kick()
    }

    // Perception and solving run even while the semantic request is in flight.
    // An analysis is relative to the last accepted snapshot, never a dropped frame.
    private func track(_ sample: RTFrame) {
        guard let adapter = task.vision.adapter, !stopped else { return }
        let registry = task.vision.registry
        let job = RTTrackingJob(
            stamp: task.stamp, sample: sample, base: registry.analyzed,
            previous: registry.target, adapter: adapter)
        task.vision.tracking.offer(
            job,
            refresh: { [weak registry] queued in
                RTTrackingJob(
                    stamp: queued.stamp, sample: queued.sample, base: registry?.analyzed,
                    previous: registry?.target, adapter: queued.adapter)
            }, compute: { $0.compute() }
        ) { [weak self] work, output in
            self?.dispatch(.tracked(work, output.0, output.1))
        }
    }

    private func tracked(_ work: RTTrackingJob, _ output: (CGRect?, RTVisualTarget?)) {
        guard !self.stopped, work.stamp == self.task.stamp, work.adapter.token == task.vision.adapter?.token,
            let latest = self.frame, latest.sameGeometry(as: work.sample)
        else { return }
        // Accept ordered progress even under a busy stream. A queued job
        // uses this cache as its baseline. Identical newer pixels can be
        // certified immediately, different ones still need analysis.
        let validated = latest.seq == work.sample.seq || !latest.changed(from: work.sample)
        guard validated || output.1 != nil else { return }
        let accepted = validated ? latest : work.sample
        let registry = self.task.vision.registry
        guard registry.analyzed.map({ $0.seq <= accepted.seq }) ?? true else { return }
        let oldEpoch = registry.epoch
        let hadTarget = registry.target != nil
        self.task.vision.dirty = output.0
        let result = output.1.flatMap { $0.id == work.adapter.id ? $0 : nil }
        registry.update(result, on: accepted)
        if oldEpoch != registry.epoch {
            self.queue.revokeLocal()
            self.task.vision.spatial.discardPending()
        }
        if let target = result {
            self.event(
                "tracking_ready", self.task.semantic?.request ?? self.task.requestID,
                self.revision, accepted.seq,
                [
                    "target_epoch": registry.epoch,
                    "target_id": target.id, "reused": oldEpoch == registry.epoch,
                ])
            self.prepareSpatial()
        } else if hadTarget || self.task.semantic != nil {
            self.targetLost(accepted)
        }
        self.kick()
    }

    private func targetLost(_ sample: RTFrame) {
        guard task.plan?.posted == nil, sample.seq == frame?.seq, current(sample) else { return }
        let registry = task.vision.registry
        guard registry.unavailable != registry.epoch else { return }
        registry.unavailable = registry.epoch
        queue.revokeLocal()
        event(
            "target_unavailable", task.semantic?.request ?? task.requestID,
            revision, sample.seq, ["target_epoch": registry.epoch])
        guard let intent = task.semantic else { return }
        if task.plan != nil, task.vision.adapter?.detect != nil, registry.target == nil {
            // Re-evaluate the active rule, distinguishing ambiguity from an observed gap.
            releaseStep()
            kick()
            return
        }
        if task.plan != nil {
            reassess("Current control missing, ambiguous or invalid. Re-evaluate before continuing.")
            return
        }
        if intent.trigger == "appearance" && registry.target == nil {
            task.lastTrigger = nil
            return
        }
        task.clearPlan()
        task.lastTrigger = nil
        // Cancel only an unfinished semantic producer. Previously posted
        // physical effects remain in the task ledger.
        invalidate()
        parked = nil
        decisionReason = "lost_binding"
        decisionNote = "The tracked target is no longer unambiguous. Reassess the current scene."
    }

    func geometryChanged() {
        guard !stopped else { return }
        surface.invalidatePending()
        queue.revokeLocal()
        task.vision.tracking.discardPending()
        task.vision.spatial.discardPending()
        task.lastClick = nil
        task.lastTrigger = nil
        task.clearPlan()
        queue.unverifiedClicks.removeAll()
        invalidate()
        parked = nil
        retireFeedback(all: true)
        if let frame {
            decisionReason = "geometry"
            event("plan_invalidated", task.requestID, revision, frame.seq, ["reason": "geometry"])
        }
    }

    private func prepareSpatial() {
        let registry = task.vision.registry
        guard !stopped, let sample = registry.analyzed,
            let target = registry.target, registry.unavailable != registry.epoch
        else { return }
        let dependency = task.lastClick?.id
        func reusable(_ j: RTSpatialJob) -> Bool {
            j.stamp == task.stamp && j.epoch == registry.epoch && j.dependency == dependency
        }
        if let solution = registry.solution, reusable(solution.job) {
            // Preserve the math but refresh the causal observation. This is
            // essential if a first sighting predates the preceding L1 down.
            let job = RTSpatialJob(
                stamp: task.stamp, sample: sample, target: target, epoch: registry.epoch,
                dependency: dependency, previous: task.lastClick?.command)
            registry.solution = RTPlannedAction(job: job, command: solution.command)
            return
        }
        if let job = registry.solving, reusable(job) { return }
        let job = RTSpatialJob(
            stamp: task.stamp, sample: sample, target: target, epoch: registry.epoch,
            dependency: dependency, previous: task.lastClick?.command)
        registry.solving = job
        task.vision.spatial.offer(job, compute: { $0.target.solve($0.previous) }) {
            [weak self] work, command in
            self?.dispatch(.solved(work, command))
        }
    }

    private func solved(_ work: RTSpatialJob, _ command: RTCommand?) {
        guard !self.stopped, work.stamp == self.task.stamp else { return }
        let registry = self.task.vision.registry
        guard work.epoch == registry.epoch, registry.target?.id == work.target.id,
            self.task.lastClick?.id == work.dependency
        else { return }
        registry.solving = nil
        guard let command, command.op == "click", command.modifiers.isEmpty,
            (0..<work.sample.width).contains(command.x), (0..<work.sample.height).contains(command.y),
            work.target.bounds.contains(CGPoint(x: command.x, y: command.y))
        else {
            self.targetLost(work.sample)
            self.kick()
            return
        }
        let op = task.semantic?.operation ?? "click"
        let action = RTCommand(op:op, x:command.x, y:command.y)
        registry.solution = RTPlannedAction(job: work, command: action)
        self.prepareSpatial()
        self.event(
            "spatial_ready", self.task.semantic?.request ?? self.task.requestID,
            self.revision, work.sample.seq, ["target_epoch": work.epoch, "target_id": work.target.id])
        self.kick()
    }

    // Registration is an item in the ordinary stream. The task owns remaining
    // steps even after the producer and its source buffer have been released.
    private func registerPlan(_ batch: Batch, on sample: RTFrame) {
        guard let first = batch.queue.first, batch.revision == revision else { return }
        if task.semantic == nil && task.plan == nil {
            // A promoted plan now tracks live objects, not its request pixels.
            batch.promoted = false
            watch(nil)
            if first.op == "follow_target" {
                guard first.text == task.vision.adapter?.id, batch.queue.count == 1,
                      let trigger = first.dispatch, ["appearance","replacement"].contains(trigger)
                else { end("invalid_decision"); return }
                task.semantic = SemanticIntent(stamp:task.stamp, request:batch.id, targetID:first.text,
                    callID:first.callID, operation:"click", trigger:trigger)
                task.decisions.append((batch.id,revision,first.op))
            } else {
                guard (task.bind != nil || task.bindVisual != nil || task.bindRule != nil), batch.queue.allSatisfy({ $0.callID == first.callID &&
                    ["click","doubleClick","rightClick","verify"].contains($0.dispatch ?? "") })
                else { end("invalid_decision"); return }
                task.plan = RTTaskPlan(stamp:task.stamp, request:batch.id, steps:batch.queue, source:batch.source)
            }
            log("semantic_registered", batch, ["steps":batch.queue.count,
                "target_id":task.semantic?.targetID ?? "dynamic", "trigger":task.semantic?.trigger ?? "once",
                "target_epoch":task.vision.registry.epoch])
        }
        guard !stopped, queue.owner === batch else { return }
        if let result = batch.request.result {
            guard reconcile(batch,result) else { return }
            queue.owner = nil
            batch.cancel()
        }
        progress(on:sample)
    }

    private func reassess(_ note: String, cause: String = "lost_binding") {
        // Do not submit a follow-up with an uncommitted function call.
        guard queue.owner == nil else { return }
        queue.revokeLocal()
        task.clearPlan()
        decisionNote = note
        decisionReason = cause
        parked = nil
        kick()
    }

    // Every ready node owns a coalescing worker. Search can overlap with a
    // sibling's input. Only the selected candidate acquires the physical lane.
    private func prepareCandidates(_ graph: RTTaskPlan, on sample: RTFrame) {
        for i in graph.ready where task.semantic == nil || i != graph.index {
            let step = graph.steps[i]
            if task.candidates[i] == nil {
                let adapter: RTVisualAdapter?
                let condition = graph.submitted[i] == nil ? step.rule : step.expected ?? step.rule
                if let rule = condition { adapter = task.bindRule?(rule,graph.source,step.box) }
                else if let box = step.box { adapter = task.bindVisual?(graph.source,box) }
                else { adapter = task.bind?(step.text) }
                guard let adapter else { continue }
                task.candidates[i] = RTCandidate(adapter)
            }
            guard let candidate = task.candidates[i], candidate.offered?.seq != sample.seq else { continue }
            candidate.offered = sample
            let job = RTTrackingJob(stamp:graph.stamp,sample:sample,base:candidate.result?.0,
                previous:candidate.result?.1.target,adapter:candidate.adapter)
            candidate.work.offer(job,compute:{ work -> RTDetection in
                if let detect = work.adapter.detect { return detect(work.sample) }
                return work.compute().1.map(RTDetection.found) ?? .absent
            }) { [weak self,weak candidate] work,output in
                guard let self, let candidate, self.task.candidates[i] === candidate,
                      self.task.stamp == work.stamp else { return }
                candidate.result = (work.sample,output)
                self.kick()
            }
        }
    }

    private func releaseStep() {
        queue.revokeLocal()
        task.vision.registry.reset()
        task.vision.tracking.discardPending()
        task.vision.spatial.discardPending()
        task.lastTrigger = nil
        task.vision.adapter = nil
        task.semantic = nil
    }

    private func completeStep(_ graph: RTTaskPlan, index:Int, sample:RTFrame, condition:String) {
        guard graph.stamp == task.stamp, current(sample), queue.outstanding.isEmpty else { return }
        let finish = graph.steps[index].finishOnCondition
        // A trailing transport error must not be reported as success.
        guard !finish || queue.owner == nil else { return }
        var updated = graph
        updated.completed.insert(index)
        task.plan = updated
        task.candidates.removeValue(forKey:index)?.work.close()
        releaseStep()
        event("step_verified",graph.request,revision,sample.seq,["step":index,"condition":condition])
        if finish && updated.completed.count == updated.steps.count && graph.stamp == task.stamp && !stopped {
            task.completionSource = "observed_" + condition
            end("done")
        } else { kick() }
    }

    private func progress(on sample: RTFrame) {
        guard final else { return }
        if var plan = task.plan {
            guard plan.stamp == task.stamp else { return }
            if let id = plan.posted, task.history[id]?.delivery == .delivered {
                plan.posted = nil
                releaseStep()
            }
            for (i,id) in plan.submitted where !plan.completed.contains(i) && plan.steps[i].rule?.recurring != true {
                guard let record = task.history[id], record.delivery == .delivered,
                      let down = record.down, sample.shown > down, sample.seq > record.seq,
                      plan.steps[i].releaseOnDelivery else { continue }
                // This edge explicitly requires delivery, not proof of a UI effect.
                plan.completed.insert(i)
            }
            task.plan = plan
            prepareCandidates(plan,on:sample)
            guard queue.outstanding.isEmpty, plan.posted == nil else { return }
            if task.semantic == nil {
                let ready = plan.ready
                if ready.isEmpty {
                    if plan.completed.count == plan.steps.count {
                        reassess("Plan exhausted. Check the latest image and verify the goal before done.", cause:"plan_review")
                    } else if plan.submitted.contains(where: { i,id in
                        !plan.completed.contains(i) && sample.shown > (task.history[id]?.down ?? .infinity)
                    }) {
                        reassess("Input delivered. No local completion predicate established the effect.",cause:"effect_review")
                    }
                    return
                }
                var waiting = false
                var selected: (Int,RTVisualAdapter,RTVisualTarget)?
                for i in ready {
                    guard let candidate = task.candidates[i] else { continue }
                    guard let (source,detection) = candidate.result, source.sameGeometry(as:sample),
                          source.seq == sample.seq || !source.changed(from:sample) else { waiting = true; continue }
                    let expected = plan.submitted[i] == nil ? nil : plan.steps[i].expected
                    if let rule = expected ?? plan.steps[i].rule {
                        if let prior = plan.submitted[i] {
                            guard let record = task.history[prior], record.delivery == .delivered,
                                  let down = record.down, source.shown > down, source.seq > record.seq
                            else { waiting = true; continue }
                        }
                        switch detection {
                        case .unobservable:
                            reassess("The search area is obscured or its window changed. No absence can be inferred.",cause:"unobservable")
                            return
                        case .ambiguous:
                            reassess("Multiple or invalid visual matches. Re-evaluate before any more input.",cause:"ambiguous")
                            return
                        case .absent:
                            if rule.missing == .review {
                                reassess("The visual predicate has no match. Review the scene.",cause:"missing")
                                return
                            }
                            if rule.missing == .advance, plan.submitted[i] != nil {
                                guard current(sample) else { return }
                                guard candidate.adapter.observable(sample) else {
                                    reassess("Scope is no longer observable.",cause:"unobservable")
                                    return
                                }
                                completeStep(plan, index:i, sample:sample, condition:"absent")
                                return
                            }
                            // A real observed gap permits another appearance, even with identical pixels.
                            plan.activated.removeValue(forKey:i)
                            task.plan = plan
                            waiting = true
                            continue
                        case .found(let target):
                            if let key = plan.activated[i], rule.trigger == .appearance || key == target.actionKey {
                                waiting = true
                                continue
                            }
                        }
                    }
                    if let target = detection.target, target.id == candidate.adapter.id {
                        selected = (i,candidate.adapter,target)
                        break
                    }
                }
                guard let (i,adapter,target) = selected, let requested = plan.steps[i].dispatch else {
                    if !waiting { reassess("No ready target binds uniquely. Re-evaluate the current screen.") }
                    return
                }
                let op = plan.submitted[i] != nil && plan.steps[i].expected != nil ? "verify" : requested
                if plan.steps[i].rule?.recurring != true { task.candidates.removeValue(forKey:i)?.work.close() }
                plan.index = i
                task.plan = plan
                releaseStep()
                task.vision.adapter = adapter
                task.semantic = SemanticIntent(stamp:plan.stamp, request:plan.request,
                    targetID:adapter.id, callID:plan.step.callID, operation:op, trigger:plan.step.rule?.trigger.rawValue ?? "once")
                event("step_bound",plan.request,revision,sample.seq,["step":i,"op":op,"after":plan.parents(i),
                    "binding":adapter.detect != nil ? "predicate" : plan.step.box == nil ? "named" : "template",
                    "trigger":task.semantic?.trigger ?? "once"])
                task.vision.registry.update(target,on:sample)
                prepareSpatial()
                return
            }
            if task.vision.registry.unavailable == task.vision.registry.epoch {
                reassess("Current control missing, ambiguous or invalid. Re-evaluate before continuing.")
                return
            }
            if task.semantic?.operation == "verify" {
                guard let solution = task.vision.registry.solution,
                      solution.job.sample.seq == sample.seq, current(sample) else { return }
                let matched = task.vision.adapter?.validate(sample,solution.command) == true
                guard matched else { reassess("Presence check failed. Inspect the latest screen."); return }
                completeStep(plan, index:plan.index, sample:sample, condition:"present")
                return
            }
        }
        if let policy = task.semantic { drive(policy) }
    }

    private func eligible(_ plan: RTPlannedAction, _ policy: SemanticIntent) -> Bool {
        let registry = task.vision.registry
        guard !stopped, final, ready, task.stamp == policy.stamp, task.stamp == plan.job.stamp,
            task.plan?.posted == nil, task.semantic?.request == policy.request, plan.job.target.id == policy.targetID,
            plan.command.op == policy.operation, plan.job.epoch == registry.epoch,
            registry.target?.id == policy.targetID, registry.unavailable != registry.epoch,
            queue.outstanding.isEmpty, plan.job.dependency == task.lastClick?.id,
            let latest = frame, registry.analyzed?.seq == latest.seq,
            plan.job.sample.sameGeometry(as: latest),
            plan.job.sample.agrees(with: latest, x: plan.command.x, y: plan.command.y)
        else { return false }
        if let graph = task.plan, let key = graph.activated[graph.index],
            policy.trigger == "appearance" || key == plan.job.target.actionKey { return false }
        if let last = task.lastTrigger, last.target == policy.targetID {
            guard policy.trigger == "replacement", last.epoch != plan.job.epoch,
                last.key != plan.job.target.actionKey
            else { return false }
        }
        if task.plan == nil, let last = task.lastClick, let previous = task.history[last.id] {
            guard let down = previous.down, plan.job.sample.shown > down else { return false }
        }
        return true
    }

    private func drive(_ policy: SemanticIntent) {
        guard queue.confirming != task.stamp, queue.approval == nil, let plan = task.vision.registry.solution,
            eligible(plan, policy)
        else { return }
        queue.local = plan
        let token = queue.approvalID
        let command = plan.command
        queue.approval = Task { [weak self] in
            guard let self, !Task.isCancelled, token == self.queue.approvalID else { return }
            self.drain()
            guard !Task.isCancelled, token == self.queue.approvalID else { return }
            self.queue.confirming = policy.stamp
            let approved = self.eligible(plan, policy) ? await self.confirm(command.x, command.y) : nil
            if self.queue.confirming == policy.stamp { self.queue.confirming = nil }
            // A refusal belongs to the semantic instruction even when the target
            // moved during confirmation. It cannot terminate a replacement plan.
            let instructionLive = self.task.semantic?.request == policy.request &&
                self.task.semantic?.callID == policy.callID || self.task.plan?.request == policy.request
            if approved == false, self.task.stamp == policy.stamp, instructionLive, !self.stopped {
                self.end("declined")
                return
            }
            self.kick()
            self.drain()
            guard !Task.isCancelled, token == self.queue.approvalID else { return }
            self.queue.approval = nil
            self.queue.local = nil
            guard let approved, self.eligible(plan, policy) else {
                self.kick()
                return
            }
            guard approved else {
                self.end("declined")
                return
            }
            self.task.actionID += 1
            let input = Input(self.task.actionID, policy.request, self.revision, command, plan.job.sample)
            input.local = true
            input.targetEpoch = plan.job.epoch
            input.targetID = policy.targetID
            let coords = ["x": command.x, "y": command.y]
            self.report("authorized", input, coords)
            self.report("validated", input, coords)
            self.drain()
            guard self.eligible(plan, policy), let current = self.frame,
                self.current(current), !Task.isCancelled
            else {
                self.kick()
                return
            }
            guard self.task.vision.adapter?.validate(current, command) == true else {
                self.targetLost(current)
                self.kick()
                return
            }
            if self.expired {
                self.end("deadline")
                return
            }
            self.submit(input, batch: nil, window: self.task.vision.adapter?.window, pipelined: false)
        }
    }

    // Event coalescing only. No actor call below suspends across a dependency.
    private func kick() {
        guard !scheduled, !stopped else { return }
        scheduled = true
        Task { [weak self] in
            guard let self else { return }
            self.scheduled = false
            self.drain()
            self.advance()
        }
    }

    private func advance() {
        guard !stopped, ready, let frame, !goal.isEmpty else { return }
        if expired {
            end("deadline")
            return
        }
        if let old = queue.historyOnly, queue.closing == nil, queue.outstanding.isEmpty,
            let result = old.request.result
        {
            guard reconcile(old, result) else { return }
            queue.historyOnly = nil
        }
        guard let turn = queue.owner else {
            if task.semantic != nil || task.plan != nil { progress(on:frame); return }
            if let parked, !frame.changed(from: parked) { return }
            let note = decisionNote ?? (queue.outstanding.isEmpty ? nil : "Earlier input is still unconfirmed. Do not replay it.")
            decisionNote = nil
            launch(frame, note: note)
            return
        }
        guard final else { return }
        if let parent = queue.closing {
            if let result = parent.request.result {
                guard reconcile(parent, result) else { return }
                queue.closing = nil
                parent.cancel()
                if turn.earlyFrom == parent.id { log("promoted", turn, ["predecessor": parent.id]) }
                if queue.historyOnly != nil {
                    kick()
                    return
                }
            } else if turn.earlyFrom != parent.id || independentWindow(parent: parent, child: turn) == nil {
                // Stay in tool order. A dependent action, an empty queue or
                // a changed scope waits for reconciliation, even if later
                // items might be independent.
                return
            }
        }
        if turn.goal.utf8.elementsEqual(goal.utf8) == false && turn.cursor == 0,
            !turn.queue.isEmpty, !RTRuntime.matchesVerb(turn.goal, command: turn.queue.first)
        {
            invalidate(keepTail: true)
            kick()
            return
        }
        if turn.cursor < turn.queue.count && !turn.stale {
            let command = turn.queue[turn.cursor]
            if command.op == "target_plan" || command.op == "follow_target" {
                registerPlan(turn,on:frame)
                return
            }
            if command.op == "done" || command.op == "stop" {
                turn.terminal = command.op
            } else if turn.approval == nil && canSend(command, in: turn) {
                authorize(command, in: turn)
                return
            } else {
                return
            }
        }
        guard turn.approval == nil else { return }
        if let input = turn.last, !turn.stale, turn.terminal == nil,
            !turn.childAttempted, input.changed(frame),
            turn.request.result == nil || !queue.outstanding.isEmpty
        {
            launch(
                frame, after: turn,
                note:
                    "New observation after dispatch. The preceding action is not yet reconciled. Verify effects and do not repeat it."
            )
        }
        guard queue.outstanding.isEmpty else { return }
        if turn.request.result == nil, let child = queue.successor,
            independentWindow(parent: turn, child: child) != nil
        {
            // No in-flight input, no more actions allowed on the predecessor.
            // Keep its SSE and commit responsibilities alive without blocking
            // the child's independently verified clicks.
            queue.closing = turn
            child.earlyFrom = turn.id
            queue.owner = child
            queue.successor = nil
            child.promoted = true
            log("early_grant", child, ["predecessor": turn.id])
            kick()
            return
        }
        guard let result = turn.request.result else { return }
        guard reconcile(turn, result) else { return }
        if turn.terminal == "done" {
            end("done")
            return
        }
        if let child = queue.successor {
            if let input = turn.last, input.changed(child.source), !turn.stale,
                turn.terminal == nil, !frame.changed(from: child.source)
            {
                queue.owner = child
                queue.successor = nil
                turn.cancel()
                child.promoted = true
                log("promoted", child, ["predecessor": turn.id])
                kick()
                return
            }
            discardSuccessor()
        }
        if turn.terminal != nil || turn.cursor == 0 {
            park(turn, on: turn.terminal == "stop" ? frame : turn.source)
            return
        }
        // Receipt and completed SSE can both precede the next visible frame.
        // Keep the reconciled turn parked on its input until causal evidence.
        if let last = turn.last, ["click","doubleClick","rightClick"].contains(last.command.op),
           !last.changed(frame) { return }
        turn.cancel()
        decisionReason = "next_action"
        launch(frame)
    }

    private func park(_ turn: Batch, on sample: RTFrame) {
        turn.cancel()
        queue.owner = nil
        watch(nil)
        parked = sample
        log("waiting_for_frame", turn)
        kick()
    }

    private func reconcile(_ turn: Batch, _ result: RTDecision) -> Bool {
        if turn.reconciled { return true }
        do {
            if !result.commands.isEmpty {
                try model.commit(
                    result, completed: turn.cursor, request: turn.id, goal: turn.committedIntent ?? goal)
            }
        } catch {
            end(model.stopReason(error))
            return false
        }
        turn.reconciled = true
        log("reconciled", turn, ["count": turn.cursor])
        return true
    }

    private func separate(_ a: RTCommand, _ b: RTCommand) -> Bool {
        abs(Double(a.x) - Double(b.x)) > 32 || abs(Double(a.y) - Double(b.y)) > 32
    }

    private func independentWindow(parent: Batch, child: Batch) -> UInt32? {
        guard surface.canPipelineClicks,
            final, !parent.stale, parent.terminal == nil, !child.stale,
            parent.revision == revision, child.revision == revision,
            queue.outstanding.values.allSatisfy({ $0.request == child.id }),
            child.cursor < child.queue.count, child.windows.count == child.cursor,
            parent.cursor == parent.queue.count, parent.windows.count == parent.cursor,
            let previous = parent.last, let down = previous.down, down > 0,
            previous.command.dispatch == "independent_last", previous.changed(child.source),
            let frame, !frame.changed(from: child.source)
        else { return nil }
        let click = child.queue[child.cursor]
        guard click.independentClick, let window = surface.clickScope(click, source: child.source),
            parent.windows.allSatisfy({ $0 == window }), child.windows.allSatisfy({ $0 == window }),
            parent.queue.allSatisfy({ $0.independentClick && separate($0, click) }),
            child.queue.prefix(child.cursor).allSatisfy({ $0.independentClick && separate($0, click) }),
            parent.focus(), child.focus()
        else { return nil }
        return window
    }

    private func canSend(_ command: RTCommand, in turn: Batch) -> Bool {
        if queue.outstanding.isEmpty { return true }
        guard surface.canPipelineClicks,
            command.op == "click"
        else { return false }
        if surface.desktop {
            guard command.independentClick, turn.focus(),
                turn.queue.prefix(turn.cursor).allSatisfy({ $0.independentClick && separate($0, command) }),
                let window = surface.clickScope(command, source: turn.source),
                turn.windows.allSatisfy({ $0 == window })
            else { return false }
        }
        return queue.outstanding.values.allSatisfy {
            $0.request == turn.id && $0.command.op == "click"
                && (!surface.desktop || $0.command.independentClick) && separate($0.command, command)
        }
    }

    private func valid(_ command: RTCommand, in turn: Batch) -> Bool {
        guard !stopped, queue.owner === turn, final, let frame else { return false }
        if let parent = queue.closing, independentWindow(parent: parent, child: turn) == nil {
            return false
        }
        if command.op == "typeText" || command.op == "pressKey" {
            return turn.focus()
        }
        if command.op == "click" && queue.unverifiedClicks[Pixel(x: command.x, y: command.y)] != nil {
            return false
        }
        if command.op == "click",
            queue.feedback.values.contains(where: {
                $0.revision == revision && $0.command.op == "click" && $0.command.x == command.x
                    && $0.command.y == command.y
            })
        {
            return false
        }
        return turn.source.agrees(with: frame, x: command.x, y: command.y)
            && (command.op != "drag" || turn.source.agrees(with: frame, x: command.x2, y: command.y2))
    }

    private func authorize(_ command: RTCommand, in turn: Batch) {
        let pipelined = !queue.outstanding.isEmpty
        let scoped = queue.closing != nil || pipelined && surface.desktop
        let window = command.independentClick ? surface.clickScope(command, source: turn.source) : nil
        turn.approval = Task { [weak self, weak turn] in
            guard let self, let turn, self.queue.owner === turn, !Task.isCancelled else { return }
            self.drain()
            let stamp = self.task.stamp
            let approved = self.valid(command, in: turn) ? await self.confirm(command.x, command.y) : nil
            if approved == false, self.task.stamp == stamp, self.queue.owner === turn, !self.stopped {
                self.end("declined")
                return
            }
            guard self.queue.owner === turn, !self.stopped, !Task.isCancelled else { return }
            turn.approval = nil
            self.drain()
            guard let approved, self.valid(command, in: turn) else {
                turn.stale = true
                self.discardSuccessor()
                self.log("stale", turn)
                self.kick()
                return
            }
            guard approved else {
                self.end("declined")
                return
            }
            self.post(command, in: turn, window: window, scoped: scoped, pipelined: pipelined)
        }
    }

    private func post(
        _ command: RTCommand, in turn: Batch, window: UInt32?, scoped: Bool, pipelined: Bool
    ) {
        guard let current = frame else { return }
        task.actionID += 1
        let keyboard = command.op == "typeText" || command.op == "pressKey"
        let input = Input(
            task.actionID, turn.id, revision, command, keyboard && turn.cursor > 0 ? current : turn.source
        )
        let coords = ["x": command.x, "y": command.y]
        report("authorized", input, coords)
        report("validated", input, coords)
        guard !stopped, queue.owner === turn, !Task.isCancelled else { return }
        if scoped
            && (window == nil || !turn.focus() || !canSend(command, in: turn) || !valid(command, in: turn)
                || surface.clickScope(command, source: turn.source) != window)
        {
            log("stale", turn)
            if turn.promoted && turn.cursor == 0 {
                invalidatePrediction()
            } else {
                turn.stale = true
                kick()
            }
            return
        }
        if turn.promoted && turn.cursor == 0 && !claim(turn.source) {
            log("stale", turn)
            invalidatePrediction()
            kick()
            return
        }
        if expired {
            end("deadline")
            return
        }
        submit(input, batch: turn, window: window, pipelined: pipelined)
    }

    // The single input lane is shared by explicit tools and semantic actions.
    private func submit(_ input: Input, batch turn: Batch?, window: UInt32?, pipelined: Bool) {
        let command = input.command
        let keyboard = command.op == "typeText" || command.op == "pressKey"
        let ordinal = turn?.cursor ?? 0
        let dependency = input.local ? task.lastClick?.id : turn?.last?.id
        do {
            input.posted = CACurrentMediaTime()
            try surface.post(
                command: command, source: input.source, clickWindow: window,
                focusGuard: keyboard ? turn?.focus : nil,
                motion: { [weak self] x, y, phase, at in
                    guard let self, !self.stopped, self.queue.owner === turn else { return }
                    self.report("motion", input, ["x": x, "y": y, "phase": phase, "at": at])
                },
                completion: { [weak self] ok, down in
                    let at = CACurrentMediaTime()
                    DispatchQueue.main.async { self?.dispatch(.receipt(input, ok, down, at)) }
                })
        } catch {
            end("post_failed")
            return
        }
        watch(nil)
        if let turn {
            if turn.committedIntent == nil { turn.committedIntent = goal }
            turn.windows.append(window)
            turn.cursor += 1
            turn.last = input
            turn.childAttempted = false
        } else if let target = task.vision.registry.target {
            if var graph = task.plan {
                if graph.step.rule?.recurring == true {
                    graph.activated[graph.index] = target.actionKey
                    if let previous = graph.submitted[graph.index],
                        let old = queue.feedback.removeValue(forKey:previous) {
                        unknown += 1
                        report("visual_feedback_unknown",old,["level":"L3"])
                    }
                }
                graph.posted = input.id
                graph.submitted[graph.index] = input.id
                task.plan = graph
            }
            task.lastTrigger = (target.id, target.actionKey, task.vision.registry.epoch)
        }
        let parents = task.plan.map { graph in graph.parents(graph.index).compactMap { graph.submitted[$0] } } ?? []
        task.history[input.id] = RTActionRecord(
            id: input.id, request: input.request, revision: input.revision,
            seq: input.source.seq, target: input.targetID, targetEpoch: input.targetEpoch,
            geometry: task.vision.geometryEpoch, operation: command.op, x: command.x, y: command.y,
            dependency: task.plan == nil ? dependency : parents.last, prerequisites:parents, step: input.local ? task.plan?.index : nil)
        queue.outstanding[input.id] = input
        if task.plan == nil { retireFeedback() }
        queue.feedback[input.id] = input
        report(
            "post", input,
            [
                "x": command.x, "y": command.y, "op": command.op,
                "independent": command.independentClick, "sealed": command.dispatch == "independent_last",
                "scope_verified": window != nil, "pipelined": pipelined, "early": queue.closing != nil,
                "x2": command.x2, "y2": command.y2, "at": input.posted, "ordinal": ordinal,
            ])
        kick()
    }

    private func receipt(_ input: Input, ok: Bool, down: Double, at: Double) {
        guard queue.outstanding.removeValue(forKey: input.id) != nil else { return }
        task.history[input.id]?.delivery = ok ? .delivered : down > 0 ? .partial : .failed
        task.history[input.id]?.down = down
        if !input.local {
            model.noteReceipt(
                request: input.request, action: input.id, command: input.command, ok: ok, down: down)
        }
        report("receipt", input, ["level": "L1", "ok": ok, "down": down, "at": at])
        guard !stopped else {
            if queue.outstanding.isEmpty { settled() }
            return
        }
        // A failed gesture that already emitted input has an unknown effect.
        // A revision cannot turn this into evidence of non-delivery.
        if !ok && down > 0 {
            end("partial_input")
            return
        }
        input.down = down
        if input.local {
            guard input.revision == revision,
                task.history[input.id]?.geometry == task.vision.geometryEpoch
            else {
                if ok { resolveFeedback(input) }
                queue.feedback.removeValue(forKey: input.id)
                kick()
                return
            }
            guard ok, down > 0 else {
                end("post_failed")
                return
            }
            task.lastClick = (input.id, input.command)
            resolveFeedback(input)
            if task.vision.registry.epoch != input.targetEpoch { prepareSpatial() }
            kick()
            return
        }
        if ok && input.command.op == "click", let current = frame, !input.changed(current) {
            queue.unverifiedClicks[input.point] = down
        }
        // Equivalent wording changes ASR revision IDs, not the owning request.
        guard queue.owner?.id == input.request || queue.closing?.id == input.request else {
            if !ok && queue.historyOnly?.id == input.request { queue.historyOnly = nil }
            queue.feedback.removeValue(forKey: input.id)
            kick()
            return
        }
        guard ok else {
            end("post_failed")
            return
        }
        resolveFeedback(input)
        kick()
    }
}
