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
    var unchangedClicks = Set<RTHighLoop.Pixel>()
    var rejectedClicks = Set<RTHighLoop.Pixel>()
    // A goal change revokes authority but does not undo physical effects.
    var unverifiedClicks = [RTHighLoop.Pixel: Double]()
    var local: RTPlannedAction?
    var approval: Task<Void, Never>?
    var approvalID = 0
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
        var approval, observation: Task<Void, Never>?
        var queue = [RTCommand]()
        var cursor = 0
        // One entry for each submitted command, even when the scope is unknown.
        var windows = [UInt32?]()
        var stale = false
        var reconciled = false
        var last: Input?
        var terminal: String?
        var checked = false
        var fresh: RTFrame?
        var childAttempted = false
        var promoted = false
        var rejected: Pixel?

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
            observation?.cancel()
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
        row["geometry_epoch"] = task.vision.geometryEpoch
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
        queue.revokeLocal()
        task.semantic = nil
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
            queue.unchangedClicks.removeAll()
            queue.rejectedClicks.removeAll()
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
                queue.unchangedClicks.remove(point)
                queue.rejectedClicks.remove(point)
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
        task.semantic = nil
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
        if model.gridOnly { check = { true } } else { check = surface.keyboardGuard() }
        let turn = Batch(id, revision, sample, goal, focus: check)
        if let parent {
            parent.childAttempted = true
            queue.successor = turn
        } else {
            parked = nil
            queue.owner = turn
        }
        register(id, sample.seq, revision)
        var fields: [String: Any] = ["provisional": !final, "lookahead": parent != nil]
        if let parent { fields["predecessor"] = parent.id }
        log("request_started", turn, fields)
        guard owns(turn) else { return }
        let (stream, sink) = AsyncThrowingStream<[RTCommand], Error>.makeStream()
        let prompt = goal
        let producer = Task { [model] in
            try await model.flow(
                goal: prompt, frame: sample, requestID: id, observation: note, sink: sink)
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
        log("turn_failed", turn)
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
        if task.vision.adapter != nil && (!turn.queue.isEmpty || commands.count != 1) {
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
        guard !self.stopped, work.stamp == self.task.stamp,
            let latest = self.frame, latest.sameGeometry(as: work.sample)
        else { return }
        // Accept ordered progress even under a busy stream. A queued job
        // uses this cache as its baseline. Identical newer pixels can be
        // certified immediately, different ones still need analysis.
        let validated = latest.seq == work.sample.seq || !latest.changed(from: work.sample)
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
        let registry = task.vision.registry
        guard registry.unavailable != registry.epoch else { return }
        registry.unavailable = registry.epoch
        queue.revokeLocal()
        event(
            "target_unavailable", task.semantic?.request ?? task.requestID,
            revision, sample.seq, ["target_epoch": registry.epoch])
        guard let intent = task.semantic else { return }
        if intent.trigger == "appearance" && registry.target == nil {
            task.lastTrigger = nil
            return
        }
        task.semantic = nil
        task.lastTrigger = nil
        // Cancel only an unfinished semantic producer. Previously posted
        // physical effects remain in the task ledger.
        invalidate()
        parked = nil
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
        task.semantic = nil
        queue.unverifiedClicks.removeAll()
        queue.unchangedClicks.removeAll()
        queue.rejectedClicks.removeAll()
        invalidate()
        parked = nil
        retireFeedback(all: true)
        if let frame {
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
        registry.solution = RTPlannedAction(job: work, command: command)
        self.prepareSpatial()
        self.event(
            "spatial_ready", self.task.semantic?.request ?? self.task.requestID,
            self.revision, work.sample.seq, ["target_epoch": work.epoch, "target_id": work.target.id])
        self.kick()
    }

    // follow_target is a semantic registration. Its response can finish and
    // release its source image while the task keeps the intent alive.
    private func advanceSemantic(_ sample: RTFrame, adapter: RTVisualAdapter) {
        guard let batch = queue.owner else {
            if let policy = task.semantic {
                drive(policy)
            } else if parked.map({ sample.changed(from: $0) }) ?? true {
                let note = decisionNote
                decisionNote = nil
                launch(sample, note: note)
            }
            return
        }
        guard final, batch.revision == revision else { return }
        if let c = batch.queue.first, c.op == "follow_target" {
            guard c.text == adapter.id, batch.queue.count == 1,
                let trigger = c.dispatch, ["replacement", "appearance"].contains(trigger)
            else {
                end("invalid_decision")
                return
            }
            if task.semantic == nil {
                let policy = SemanticIntent(
                    stamp: task.stamp, request: batch.id, targetID: c.text,
                    callID: c.callID, operation: "click", trigger: trigger)
                task.semantic = policy
                task.decisions.append((batch.id, revision, c.op))
                log(
                    "semantic_registered", batch,
                    [
                        "target_id": c.text, "trigger": trigger,
                        "target_epoch": task.vision.registry.epoch,
                    ])
            }
            guard !stopped, queue.owner === batch else { return }
            if let result = batch.request.result {
                guard reconcile(batch, result) else { return }
                queue.owner = nil
                batch.cancel()
            }
            if let policy = task.semantic { drive(policy) }
        } else if let result = batch.request.result {
            guard batch.queue.allSatisfy({ $0.op == "done" || $0.op == "stop" }),
                reconcile(batch, result)
            else {
                if !stopped { end("invalid_decision") }
                return
            }
            if batch.queue.first?.op == "done" { end("done") } else { park(batch, on: batch.source) }
        }
    }

    private func eligible(_ plan: RTPlannedAction, _ policy: SemanticIntent) -> Bool {
        let registry = task.vision.registry
        guard !stopped, final, ready, task.stamp == policy.stamp, task.stamp == plan.job.stamp,
            task.semantic?.request == policy.request, plan.job.target.id == policy.targetID,
            plan.command.op == policy.operation, plan.job.epoch == registry.epoch,
            registry.target?.id == policy.targetID, registry.unavailable != registry.epoch,
            queue.outstanding.isEmpty, plan.job.dependency == task.lastClick?.id,
            let latest = frame, registry.analyzed?.seq == latest.seq,
            plan.job.sample.sameGeometry(as: latest),
            plan.job.sample.agrees(with: latest, x: plan.command.x, y: plan.command.y)
        else { return false }
        if let last = task.lastTrigger, last.target == policy.targetID {
            guard policy.trigger == "replacement", last.epoch != plan.job.epoch,
                last.key != plan.job.target.actionKey
            else { return false }
        }
        if let last = task.lastClick, let previous = task.history[last.id] {
            guard let down = previous.down, plan.job.sample.shown > down else { return false }
        }
        return true
    }

    private func drive(_ policy: SemanticIntent) {
        guard queue.approval == nil, let plan = task.vision.registry.solution,
            eligible(plan, policy)
        else { return }
        queue.local = plan
        let token = queue.approvalID
        let command = plan.command
        queue.approval = Task { [weak self] in
            guard let self, !Task.isCancelled, token == self.queue.approvalID else { return }
            self.drain()
            guard !Task.isCancelled, token == self.queue.approvalID else { return }
            let approved = self.eligible(plan, policy) ? await self.confirm(command.x, command.y) : nil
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
            self.submit(input, batch: nil, window: nil, pipelined: false)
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
        if let adapter = task.vision.adapter {
            advanceSemantic(frame, adapter: adapter)
            return
        }
        if let old = queue.historyOnly, queue.closing == nil, queue.outstanding.isEmpty,
            let result = old.request.result
        {
            guard reconcile(old, result) else { return }
            queue.historyOnly = nil
        }
        guard let turn = queue.owner else {
            if let parked, !frame.changed(from: parked) { return }
            let note =
                queue.outstanding.isEmpty ? nil : "Earlier input is still unconfirmed. Do not replay it."
            launch(frame, note: note)
            return
        }
        guard final, !model.onDemand || turn.request.result != nil else { return }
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
        if let input = turn.last, !turn.stale, turn.terminal == nil, !model.onDemand,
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
        if model.gridOnly && model.onDemand && turn.last != nil && !turn.checked
            && queue.successor == nil
            && turn.request.result != nil && !(turn.last?.changed(frame) ?? false)
        {
            refreshGrid(turn)
        }
        guard let result = turn.request.result else { return }
        guard reconcile(turn, result) else { return }
        if turn.terminal == "done" && !model.gridOnly {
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
        if model.gridOnly, turn.cursor == 0, let point = turn.rejected {
            if !turn.checked {
                if model.onDemand { refreshGrid(turn) } else { park(turn, on: frame) }
                return
            }
            guard turn.fresh != nil else { return }
            turn.cancel()
            launch(
                frame,
                note:
                    "The proposed point (\(point.x),\(point.y)) was withheld. It repeats an unresolved click. Inspect this new capture for a different target location."
            )
            return
        }
        if (!model.gridOnly && turn.terminal != nil) || turn.cursor == 0 {
            park(turn, on: turn.terminal == "stop" ? frame : turn.source)
            return
        }
        if model.gridOnly, let input = turn.last {
            if input.changed(frame) {
                queue.unchangedClicks.remove(input.point)
                queue.rejectedClicks.remove(input.point)
            } else if let fresh = turn.fresh {
                queue.unchangedClicks.insert(input.point)
                log("unchanged_after_input", turn, ["action_id": input.id, "frame_seq": fresh.seq])
                let note =
                    "Independent observation after click at (\(input.point.x),\(input.point.y)) in source pixels: no visible effect. Re-examine the full image and correct the location. Never repeat that point on unchanged pixels."
                turn.cancel()
                launch(frame, note: note)
                return
            } else {
                if model.onDemand && !turn.checked { refreshGrid(turn) }
                return
            }
        }
        turn.cancel()
        launch(frame)
    }

    private func park(_ turn: Batch, on sample: RTFrame) {
        turn.cancel()
        queue.owner = nil
        watch(nil)
        parked = sample
        log("waiting_for_frame", turn)
        if model.gridOnly && frame?.changed(from: sample) != true {
            log("grid_unresolved", turn)
        }
        kick()
    }

    private func refreshGrid(_ turn: Batch) {
        guard model.onDemand else { return }
        turn.checked = true
        let before = frame?.seq ?? turn.source.seq
        log("observation_requested", turn)
        turn.observation = Task { [weak self, weak turn] in
            guard let self, let turn, self.queue.owner === turn else { return }
            do {
                let captured = try await self.surface.snapshot()
                guard !Task.isCancelled, self.queue.owner === turn, !self.stopped else { return }
                self.drain()
                // A stream frame may race the one-shot request. Only a successful
                // explicit acquisition, or a newer frame, can establish no change.
                if let captured, captured > before, let sample = self.frame, sample.seq >= captured {
                    turn.fresh = sample
                }
                self.kick()
            } catch {
                guard self.queue.owner === turn, !Task.isCancelled else { return }
                self.end("capture_failed")
            }
        }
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
        guard surface.canPipelineClicks, !model.onDemand, !model.gridOnly,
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
        guard surface.canPipelineClicks, !model.gridOnly, !model.onDemand,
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
        if command.op == "click" && model.gridOnly {
            if turn.cursor > 0 || queue.unchangedClicks.contains(Pixel(x: command.x, y: command.y)) {
                return false
            }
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
            let approved = self.valid(command, in: turn) ? await self.confirm(command.x, command.y) : nil
            guard self.queue.owner === turn, !self.stopped, !Task.isCancelled else { return }
            turn.approval = nil
            self.drain()
            guard let approved, self.valid(command, in: turn) else {
                turn.stale = true
                let point = Pixel(x: command.x, y: command.y)
                if self.model.gridOnly && command.op == "click" && turn.cursor == 0
                    && self.queue.unchangedClicks.contains(point)
                    && self.queue.rejectedClicks.insert(point).inserted
                {
                    turn.rejected = point
                }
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
            turn.checked = false
            turn.fresh = nil
        } else if let target = task.vision.registry.target {
            task.lastTrigger = (target.id, target.actionKey, task.vision.registry.epoch)
        }
        task.history[input.id] = RTActionRecord(
            id: input.id, request: input.request, revision: input.revision,
            seq: input.source.seq, target: input.targetID, targetEpoch: input.targetEpoch,
            geometry: task.vision.geometryEpoch, operation: command.op, x: command.x, y: command.y,
            dependency: dependency)
        queue.outstanding[input.id] = input
        retireFeedback()
        queue.feedback[input.id] = input
        report(
            "post", input,
            (command.spatial ?? [:]).reduce(into: [String: Any]()) { $0[$1.key] = $1.value }.merging([
                "x": command.x, "y": command.y, "op": command.op,
                "independent": command.independentClick, "sealed": command.dispatch == "independent_last",
                "scope_verified": window != nil, "pipelined": pipelined, "early": queue.closing != nil,
                "x2": command.x2, "y2": command.y2, "at": input.posted, "ordinal": ordinal,
            ]) { _, new in new })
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
