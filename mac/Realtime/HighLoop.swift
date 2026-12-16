import Foundation
import QuartzCore

// MainActor owns transitions, not network I/O. A turn may read ahead but only
// the current owner may post input. Physical order and receipt order differ.
@available(macOS 14, *)
@MainActor final class RTHighLoop {
    private final class Turn {
        let id: Int
        var revision: Int
        var earlyFrom: Int?
        var committedIntent: String?
        let source: RTFrame
        let goal: String
        let focus: @MainActor () -> Bool
        var producer: Task<RTDecision, Error>?
        var consumer, approval, observation: Task<Void, Never>?
        var queue = [RTCommand]()
        var cursor = 0
        // One entry for each submitted command, even when the scope is unknown.
        var windows = [UInt32?]()
        var result: RTDecision?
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
            consumer?.cancel()
            producer?.cancel()
            observation?.cancel()
            approval?.cancel()
        }
    }

    private struct Pixel: Hashable { let x, y: Int }
    private final class Input {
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
                frame.width == source.width, frame.height == source.height
            else { return false }
            if command.op == "click" {
                return !source.agrees(with: frame, x: command.x, y: command.y)
            }
            return frame.changed(from: source)
        }
    }

    private let model: RTModel
    private let surface: any RTInputSurface
    private let confirm: (Int, Int) async -> Bool
    private let emit: ([String: Any]) -> Void
    private let drain: () -> Void
    private let watch: (RTFrame?) -> Void
    private let claim: (RTFrame) -> Bool
    private let register: (Int, Int, Int) -> Void
    private let end: (String) -> Void
    private let settled: () -> Void
    var hasPendingInput: Bool { !outstanding.isEmpty }
    private var stopped = false
    private var scheduled = false
    private var goal = ""
    private var final = true
    private var ready = false
    private var revision = 0
    private var frame: RTFrame?
    private var parked: RTFrame?
    private var owner, successor: Turn?
    // A sealed turn may finish its network tail after transferring the sole
    // input authority. It has no permission to emit any further commands.
    private var closing: Turn?
    // Only one certified child can have effects while a sealed parent closes.
    // A correction revokes its authority, but it still owes ordered history.
    private var historyOnly: Turn?
    private var requestID = 0
    private var actionID = 0
    private var outstanding = [Int: Input]()
    private var feedback = [Int: Input]()
    private var unchangedClicks = Set<Pixel>()
    private var rejectedClicks = Set<Pixel>()
    // A goal change revokes authority but does not undo physical effects.
    private var unverifiedClicks = [Pixel: Double]()
    private(set) var observed = 0
    private(set) var unknown = 0

    init(
        model: RTModel, surface: any RTInputSurface, confirm: @escaping (Int, Int) async -> Bool,
        emit: @escaping ([String: Any]) -> Void, drain: @escaping () -> Void, watch: @escaping (RTFrame?) -> Void,
        claim: @escaping (RTFrame) -> Bool,
        register: @escaping (Int, Int, Int) -> Void, settled: @escaping () -> Void,
        end: @escaping (String) -> Void
    ) {
        self.model = model
        self.surface = surface
        self.confirm = confirm
        self.emit = emit
        self.drain = drain
        self.watch = watch
        self.claim = claim
        self.register = register
        self.end = end
        self.settled = settled
    }

    private func event(
        _ kind: String, _ request: Int, _ version: Int, _ seq: Int,
        _ fields: [String: Any] = [:]
    ) {
        var row = fields
        row["kind"] = kind
        row["seq"] = seq
        row["intent_version"] = version
        row["request_id"] = request
        if row["at"] == nil { row["at"] = CACurrentMediaTime() }
        emit(row)
    }

    private func log(_ kind: String, _ turn: Turn, _ fields: [String: Any] = [:]) {
        event(kind, turn.id, turn.revision, turn.source.seq, fields)
    }

    private func report(_ kind: String, _ input: Input, _ fields: [String: Any] = [:]) {
        var row = fields
        row["action_id"] = input.id
        event(kind, input.request, input.revision, input.source.seq, row)
    }

    private func owns(_ turn: Turn) -> Bool {
        !stopped && (owner === turn || successor === turn || closing === turn)
    }

    private func discardSuccessor() {
        if let child = successor {
            successor = nil
            watch(nil)
            child.cancel()
            log("cancellation", child)
        }
    }

    func invalidatePrediction() {
        discardSuccessor()
        if let turn = owner, turn.promoted && turn.cursor == 0 {
            watch(nil)
            turn.cancel()
            log("cancellation", turn)
            owner = closing
            closing = nil
            parked = nil
            kick()
        }
    }

    private func invalidate(keepTail: Bool = false) {
        if !keepTail { historyOnly = nil }
        if !keepTail, let parent = closing {
            closing = nil
            parent.cancel()
            log("cancellation", parent)
        }
        watch(nil)
        discardSuccessor()
        if let old = owner {
            if keepTail && old.cursor > 0 && !old.reconciled && old.result != nil {
                historyOnly = old
            }
            owner = nil
            old.cancel()
            log("cancellation", old)
        }
    }

    func intent(_ goal: String, revision: Int, final: Bool, compatible: Bool, ready: Bool) {
        guard !stopped else { return }
        self.goal = goal
        self.revision = revision
        self.final = final
        self.ready = ready
        if compatible {
            // ASR partial -> equivalent final keeps the authority generation.
            owner?.revision = revision
            successor?.revision = revision
            if owner?.earlyFrom == closing?.id { closing?.revision = revision }
        } else {
            surface.invalidatePending()
            invalidate(keepTail: true)
            // The session owns history. A correction revokes execution
            // authority without erasing completed turns or unresolved L1s.
            parked = nil
            unchangedClicks.removeAll()
            rejectedClicks.removeAll()
            retireFeedback()
        }
        kick()
    }

    func observe(_ sample: RTFrame, goal: String, revision: Int) {
        guard !stopped else { return }
        if self.revision == 0 {
            self.goal = goal
            self.revision = revision
            ready = !goal.isEmpty
        }
        let initial = frame == nil
        let changed = frame.map { sample.changed(from: $0) } ?? true
        // A transient conflict invalidates the prediction permanently, even
        // if a subsequent frame restores exactly the old pixels.
        if let child = successor, sample.changed(from: child.source) { discardSuccessor() }
        if let turn = owner, turn.promoted && turn.cursor == 0 && sample.changed(from: turn.source) {
            invalidatePrediction()
        }
        if changed, let prior = frame {
            for (point, at) in Array(unverifiedClicks)
            where sample.shown > at && !prior.agrees(with: sample, x: point.x, y: point.y) {
                unverifiedClicks.removeValue(forKey: point)
                unchangedClicks.remove(point)
                rejectedClicks.remove(point)
            }
        }
        frame = sample
        let relevant = owner?.last.map { $0.changed(sample) } ?? changed
        emit([
            "kind": "frame", "seq": sample.seq, "intent_version": revision, "shown": sample.shown,
            "received": sample.received, "width": sample.width, "height": sample.height,
            "visual_state": initial
                ? "initial" : !changed ? "unchanged" : relevant ? "changed" : "outside_target",
            "relevant": relevant, "at": CACurrentMediaTime(),
        ])
        for item in Array(feedback.values) where item.changed(sample) {
            item.change = (sample.seq, sample.shown)
            resolveFeedback(item)
        }
        kick()
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        invalidate()
        frame = nil
        parked = nil
        retireFeedback(all: true)
        for item in outstanding.values { report("receipt_unknown", item) }
    }

    private func resolveFeedback(_ input: Input) {
        guard let down = input.down, let (seq, shown) = input.change, shown > down,
            feedback.removeValue(forKey: input.id) != nil
        else { return }
        observed += 1
        report(
            "feedback", input,
            [
                "level": "L3", "frame_seq": seq, "shown": shown,
                "target_changed": true, "visual_feedback_observed": true,
            ])
    }

    private func retireFeedback(all: Bool = false) {
        for input in Array(feedback.values) where all || input.down != nil {
            feedback.removeValue(forKey: input.id)
            unknown += 1
            report("visual_feedback_unknown", input, ["level": "L3"])
        }
    }

    // Admission never waits for final speech, physical input or another turn's
    // trailer. A cancellation fences both tasks even if a delegate replies late.
    private func launch(_ sample: RTFrame, after parent: Turn? = nil, note: String? = nil) {
        requestID += 1
        let id = requestID
        watch(parent == nil ? nil : sample)
        let check: @MainActor () -> Bool
        if model.gridOnly { check = { true } } else { check = surface.keyboardGuard() }
        let turn = Turn(id, revision, sample, goal, focus: check)
        if let parent {
            parent.childAttempted = true
            successor = turn
        } else {
            parked = nil
            owner = turn
        }
        register(id, sample.seq, revision)
        var fields: [String: Any] = ["provisional": !final, "lookahead": parent != nil]
        if let parent { fields["predecessor"] = parent.id }
        log("request_started", turn, fields)
        guard owns(turn) else { return }
        let (stream, sink) = AsyncThrowingStream<[RTCommand], Error>.makeStream()
        let prompt = goal
        let producer = Task { [model] in
            try await model.flow(goal: prompt, frame: sample, requestID: id, observation: note, sink: sink)
        }
        turn.producer = producer
        turn.consumer = Task { [weak self, weak turn] in
            do {
                for try await batch in stream {
                    guard let self, let turn, self.owns(turn), !Task.isCancelled else { return }
                    self.admit(batch, to: turn)
                }
                try Task.checkCancellation()
                let result = try await producer.value
                guard let self, let turn, self.owns(turn), !Task.isCancelled else { return }
                guard turn.queue == result.commands else {
                    self.fail(turn, "invalid_stream")
                    return
                }
                turn.result = result
                var stats: [String: Any] = result.timings.filter { $0.value.isFinite }
                stats["op"] = "tools"
                self.log("decision", turn, stats)
                self.kick()
            } catch {
                guard let self, let turn, self.owns(turn), !Task.isCancelled else { return }
                if error is CancellationError {
                    if self.closing === turn || turn.cursor > 0 {
                        self.end("invalid_stream")
                    } else if self.owner === turn && turn.earlyFrom != nil && self.closing != nil {
                        self.invalidatePrediction()
                    } else if self.successor === turn {
                        self.discardSuccessor()
                    } else {
                        self.invalidate(keepTail: true)
                        self.parked = nil
                    }
                    self.kick()
                } else {
                    self.fail(turn, self.model.stopReason(error))
                }
            }
        }
    }

    private func fail(_ turn: Turn, _ why: String) {
        log("turn_failed", turn)
        if closing === turn {
            end(why)
        } else if successor === turn {
            discardSuccessor()
            kick()
        } else if !final {
            invalidate(keepTail: true)
            ready = false
        } else {
            end(why)
        }
    }

    private func admit(_ commands: [RTCommand], to turn: Turn) {
        guard !commands.isEmpty else { return }
        guard closing !== turn, turn.queue.last?.dispatch != "independent_last" else {
            fail(turn, "invalid_stream")
            return
        }
        if turn === owner { discardSuccessor() }
        log("item_ready", turn, ["count": commands.count])
        for command in commands {
            turn.queue.append(command)
            log("enqueued", turn, ["ordinal": turn.queue.count - 1])
        }
        kick()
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
        if let old = historyOnly, closing == nil, outstanding.isEmpty, let result = old.result {
            guard reconcile(old, result) else { return }
            historyOnly = nil
        }
        guard let turn = owner else {
            if let parked, !frame.changed(from: parked) { return }
            let note = outstanding.isEmpty ? nil : "Earlier input is still unconfirmed. Do not replay it."
            launch(frame, note: note)
            return
        }
        guard final, !model.onDemand || turn.result != nil else { return }
        if let parent = closing {
            if let result = parent.result {
                guard reconcile(parent, result) else { return }
                closing = nil
                parent.cancel()
                if turn.earlyFrom == parent.id { log("promoted", turn, ["predecessor": parent.id]) }
                if historyOnly != nil {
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
            !turn.childAttempted, input.changed(frame), turn.result == nil || !outstanding.isEmpty
        {
            launch(
                frame, after: turn,
                note:
                    "New observation after dispatch. The preceding action is not yet reconciled. Verify effects and do not repeat it."
            )
        }
        guard outstanding.isEmpty else { return }
        if turn.result == nil, let child = successor,
            independentWindow(parent: turn, child: child) != nil
        {
            // No in-flight input, no more actions allowed on the predecessor.
            // Keep its SSE and commit responsibilities alive without blocking
            // the child's independently verified clicks.
            closing = turn
            child.earlyFrom = turn.id
            owner = child
            successor = nil
            child.promoted = true
            log("early_grant", child, ["predecessor": turn.id])
            kick()
            return
        }
        if model.gridOnly && turn.last != nil && !turn.checked && successor == nil
            && (!model.onDemand || turn.result != nil) && !(turn.last?.changed(frame) ?? false)
        {
            refreshGrid(turn)
        }
        guard let result = turn.result else { return }
        guard reconcile(turn, result) else { return }
        if turn.terminal == "done" && !model.gridOnly {
            end("done")
            return
        }
        if let child = successor {
            if let input = turn.last, input.changed(child.source), !turn.stale,
                turn.terminal == nil, !frame.changed(from: child.source)
            {
                owner = child
                successor = nil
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
                refreshGrid(turn)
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
                unchangedClicks.remove(input.point)
                rejectedClicks.remove(input.point)
            } else if let fresh = turn.fresh {
                unchangedClicks.insert(input.point)
                log("unchanged_after_input", turn, ["action_id": input.id, "frame_seq": fresh.seq])
                let note =
                    "Independent observation after click at (\(input.point.x),\(input.point.y)) in source pixels: no visible effect. Re-examine the full image and correct the location. Never repeat that point on unchanged pixels."
                turn.cancel()
                launch(frame, note: note)
                return
            } else {
                if !turn.checked { refreshGrid(turn) }
                return
            }
        }
        turn.cancel()
        launch(frame)
    }

    private func park(_ turn: Turn, on sample: RTFrame) {
        turn.cancel()
        owner = nil
        watch(nil)
        parked = sample
        log("waiting_for_frame", turn)
        if model.gridOnly && frame?.changed(from: sample) != true {
            log("grid_unresolved", turn)
        }
        kick()
    }

    private func refreshGrid(_ turn: Turn) {
        turn.checked = true
        let before = frame?.seq ?? turn.source.seq
        log("observation_requested", turn)
        turn.observation = Task { [weak self, weak turn] in
            guard let self, let turn, self.owner === turn else { return }
            do {
                let captured = try await self.surface.snapshot()
                guard !Task.isCancelled, self.owner === turn, !self.stopped else { return }
                self.drain()
                // A stream frame may race the one-shot request. Only a successful
                // explicit acquisition, or a newer frame, can establish no change.
                if let captured, captured > before, let sample = self.frame, sample.seq >= captured {
                    turn.fresh = sample
                }
                self.kick()
            } catch {
                guard self.owner === turn, !Task.isCancelled else { return }
                self.end("capture_failed")
            }
        }
    }

    private func reconcile(_ turn: Turn, _ result: RTDecision) -> Bool {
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

    private func independentWindow(parent: Turn, child: Turn) -> UInt32? {
        guard surface.canPipelineClicks, !model.onDemand, !model.gridOnly,
            final, !parent.stale, parent.terminal == nil, !child.stale,
            parent.revision == revision, child.revision == revision,
            outstanding.values.allSatisfy({ $0.request == child.id }),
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

    private func canSend(_ command: RTCommand, in turn: Turn) -> Bool {
        if outstanding.isEmpty { return true }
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
        return outstanding.values.allSatisfy {
            $0.request == turn.id && $0.command.op == "click"
                && (!surface.desktop || $0.command.independentClick) && separate($0.command, command)
        }
    }

    private func valid(_ command: RTCommand, in turn: Turn) -> Bool {
        guard !stopped, owner === turn, final, let frame else { return false }
        if let parent = closing, independentWindow(parent: parent, child: turn) == nil { return false }
        if command.op == "typeText" || command.op == "pressKey" {
            return turn.focus()
        }
        if command.op == "click" && unverifiedClicks[Pixel(x: command.x, y: command.y)] != nil { return false }
        if command.op == "click" && model.gridOnly {
            if turn.cursor > 0 || unchangedClicks.contains(Pixel(x: command.x, y: command.y)) { return false }
        }
        if command.op == "click",
            feedback.values.contains(where: {
                $0.revision == revision && $0.command.op == "click" && $0.command.x == command.x
                    && $0.command.y == command.y
            })
        {
            return false
        }
        return turn.source.agrees(with: frame, x: command.x, y: command.y)
            && (command.op != "drag" || turn.source.agrees(with: frame, x: command.x2, y: command.y2))
    }

    private func authorize(_ command: RTCommand, in turn: Turn) {
        let pipelined = !outstanding.isEmpty
        let scoped = closing != nil || pipelined && surface.desktop
        let window = command.independentClick ? surface.clickScope(command, source: turn.source) : nil
        turn.approval = Task { [weak self, weak turn] in
            guard let self, let turn, self.owner === turn, !Task.isCancelled else { return }
            self.drain()
            let approved = self.valid(command, in: turn) ? await self.confirm(command.x, command.y) : nil
            guard self.owner === turn, !self.stopped, !Task.isCancelled else { return }
            turn.approval = nil
            self.drain()
            guard let approved, self.valid(command, in: turn) else {
                turn.stale = true
                let point = Pixel(x: command.x, y: command.y)
                if self.model.gridOnly && command.op == "click" && turn.cursor == 0
                    && self.unchangedClicks.contains(point) && self.rejectedClicks.insert(point).inserted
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

    private func post(_ command: RTCommand, in turn: Turn, window: UInt32?, scoped: Bool, pipelined: Bool) {
        guard let current = frame else { return }
        actionID += 1
        let keyboard = command.op == "typeText" || command.op == "pressKey"
        let input = Input(
            actionID, turn.id, revision, command, keyboard && turn.cursor > 0 ? current : turn.source)
        let coords = ["x": command.x, "y": command.y]
        report("authorized", input, coords)
        report("validated", input, coords)
        guard !stopped, owner === turn, !Task.isCancelled else { return }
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
        do {
            input.posted = CACurrentMediaTime()
            try surface.post(
                command: command, source: input.source, clickWindow: window,
                focusGuard: keyboard ? turn.focus : nil,
                motion: { [weak self] x, y, phase, at in
                    guard let self, !self.stopped, self.owner === turn else { return }
                    self.report("motion", input, ["x": x, "y": y, "phase": phase, "at": at])
                },
                completion: { [weak self] ok, down in
                    let at = CACurrentMediaTime()
                    DispatchQueue.main.async { self?.receipt(input, ok: ok, down: down, at: at) }
                })
        } catch {
            end("post_failed")
            return
        }
        watch(nil)
        if turn.committedIntent == nil { turn.committedIntent = goal }
        turn.windows.append(window)
        turn.cursor += 1
        turn.last = input
        turn.childAttempted = false
        turn.checked = false
        turn.fresh = nil
        outstanding[input.id] = input
        retireFeedback()
        feedback[input.id] = input
        report(
            "post", input,
            (command.spatial ?? [:]).reduce(into:[String:Any]()) { $0[$1.key]=$1.value }.merging([
                "x": command.x, "y": command.y, "op": command.op,
                "independent": command.independentClick, "sealed": command.dispatch == "independent_last",
                "scope_verified": window != nil, "pipelined": pipelined, "early": closing != nil,
                "x2": command.x2, "y2": command.y2, "at": input.posted, "ordinal": turn.cursor - 1,
            ]) { _,new in new })
        kick()
    }

    private func receipt(_ input: Input, ok: Bool, down: Double, at: Double) {
        guard outstanding.removeValue(forKey: input.id) != nil else { return }
        model.noteReceipt(request: input.request, action: input.id, command: input.command, ok: ok, down: down)
        report("receipt", input, ["level": "L1", "ok": ok, "down": down, "at": at])
        guard !stopped else {
            if outstanding.isEmpty { settled() }
            return
        }
        // A failed gesture that already emitted input has an unknown effect.
        // A revision cannot turn this into evidence of non-delivery.
        if !ok && down > 0 {
            end("partial_input")
            return
        }
        input.down = down
        if ok && input.command.op == "click", let current = frame, !input.changed(current) {
            unverifiedClicks[input.point] = down
        }
        // Equivalent wording changes ASR revision IDs, not the owning request.
        guard owner?.id == input.request || closing?.id == input.request else {
            if !ok && historyOnly?.id == input.request { historyOnly = nil }
            feedback.removeValue(forKey: input.id)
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
