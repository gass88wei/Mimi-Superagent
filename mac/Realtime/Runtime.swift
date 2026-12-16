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
    private var requestVersion = 0
    private var waiting: CheckedContinuation<Void, Never>?
    private struct Point: Hashable { let x, y: Int }
    private struct Action {
        let frame: RTFrame
        let version: Int
        var down: Double?
        var change: (seq: Int, shown: Double)?
    }
    private var actions = [Point: Action]()
    private var spokenPoint: Point?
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
    private var baseline: RTFrame?
    private var posted = 0
    private var pending = 0
    private var stopped = false

    init(surface: RTSurface, model: RTModel, goal: String, limit: Int, seconds: Double,
         emit: @escaping ([String: Any]) -> Void,
         confirm: @escaping (Int, Int) async -> Bool) {
        self.surface = surface
        self.model = model
        self.goal = goal
        version = goal.isEmpty ? 0 : 1
        self.limit = limit
        self.seconds = seconds
        self.emit = emit
        self.confirm = confirm
    }

    private func networkEvents(_ revision: Int) {
        model.setNetworkSink { [weak self] seq, stats in
            let at = CACurrentMediaTime()
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.stopped else { return }
                var event: [String: Any] = stats.filter { $0.value.isFinite }
                event["kind"] = "network"
                event["seq"] = seq
                event["at"] = at
                self.record(event, revision)
            }
        }
    }

    private func record(_ fields: [String: Any], _ revision: Int? = nil) {
        var event = fields
        event["intent_version"] = revision ?? version
        if event["at"] == nil { event["at"] = CACurrentMediaTime() }
        emit(event)
    }

    private static func clickKey(_ text: String) -> String? {
        guard text.count <= 1500 else { return nil }
        let table = Dictionary(uniqueKeysWithValues: zip("點擊藍紅綠黃圓", "点击蓝红绿黄圆"))
        let key = String(text.map { table[$0] ?? $0 })
        for color in "蓝红绿黄" {
            let prefix = "点击" + String(color) + "色"
            if key == prefix + "圆点" { return prefix + "圆" }
            if key == prefix + "圆" || key == prefix + "方块" { return key }
        }
        return nil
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
        let lower = text.lowercased()
        if ["停一下","停下","停止","别点","别发","別發","別點","等等","取消","stop","cancel"]
            .contains(where: { lower.contains($0) }) {
            stop("stop")
            return
        }
        guard !spokenPosted else { return }
        let next = text.count <= 1500 ? text.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        guard !spoken || next != goal || self.final != final else { return }
        let key = Self.clickKey(next)
        let compatible = !self.final && key != nil && key == Self.clickKey(goal)
        version += 1
        spoken = true
        goal = next
        self.final = final
        if !compatible {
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
        model.cancel()
        latest = nil
        baseline = nil
        surface.stop()
        actions.removeAll()
        record(["kind": "stopped", "reason": reason, "at": CACurrentMediaTime()])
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
        latest = frame
        record(["kind": "frame", "width": frame.width, "height": frame.height, "seq": frame.seq, "shown": frame.shown,
              "received": frame.received, "at": CACurrentMediaTime()])
        for point in Array(actions.keys) {
            guard let action = actions[point], frame.seq > action.frame.seq,
                  frame.shown > action.frame.shown,
                  frame.width == action.frame.width, frame.height == action.frame.height,
                  !action.frame.agrees(with: frame, x: point.x, y: point.y) else { continue }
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
        record(["kind": "feedback", "seq": action.frame.seq, "frame_seq": change.seq,
                "shown": change.shown, "target_changed": true], action.version)
        if spokenPoint == point { finishSpeech(point, observed: true, action: action) }
    }

    private func finishSpeech(_ point: Point, observed: Bool, action: Action) {
        guard !stopped, spokenPoint == point else { return }
        spokenPoint = nil
        feedbackTimer?.cancel()
        record(["kind": observed ? "visual_feedback_observed" : "visual_feedback_unknown",
                "seq": action.frame.seq], action.version)
        if pending == 0 { stop(spokenPosted ? "done" : "limit") }
    }

    private func receivedDown(_ point: Point, _ down: Double) {
        actions[point]?.down = down
        feedback(point)
        if spokenPoint == point {
            feedbackTimer = Task { [weak self] in
                do { try await Task.sleep(nanoseconds: 1_000_000_000) }
                catch { return }
                guard let self, let action = self.actions[point] else { return }
                self.finishSpeech(point, observed: false, action: action)
            }
        }
        if pending == 0 && spokenPoint == nil {
            if spokenPosted { stop("done") }
            else if posted == limit { stop("limit") }
        }
    }

    private func schedule() {
        guard active(), !goal.isEmpty, !spokenPosted, decision == nil, posted < limit,
              final || (!warmed && Self.clickKey(goal) != nil), let frame = latest,
              baseline.map({ frame.seq != $0.seq && frame.changed(from: $0) }) ?? true
        else { return }
        let revision = version, prompt = goal, speculative = !final
        requestVersion = revision
        decision = Task { [weak self] in
            guard let self else { return }
            defer {
                decision = nil
                schedule()
            }
            guard active(), !Task.isCancelled, let source = latest else { return }
            if let baseline, !source.changed(from: baseline) { return }
            baseline = source
            warmed = speculative
            networkEvents(revision)
            record(["kind": "request_started", "seq": source.seq, "provisional": speculative], revision)
            do {
                let result = try await model.decide(goal: prompt, frame: source)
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
                guard active(), final, let current = latest else { return }
                if speculative && (result.op != "click" ||
                    !source.agrees(with: current, x: result.x, y: result.y)) {
                    baseline = nil
                    record(["kind": "stale", "seq": source.seq], revision)
                    return
                }
                switch result.op {
                case "stop": stop("stop")
                case "done":
                    if !current.changed(from: source) { stop("done") }
                case "click": await submit(result, source, version)
                default: stop("invalid_decision")
                }
            } catch {
                guard active() else { return }
                if Task.isCancelled { record(["kind": "stale", "seq": source.seq], revision) }
                else if speculative { baseline = nil }
                else { stop("model_failed") }
            }
        }
    }

    private func submit(_ result: RTDecision, _ source: RTFrame, _ revision: Int) async {
        let x = result.x, y = result.y, seq = source.seq
        let point = Point(x: x, y: y)
        guard (0..<source.width).contains(x), (0..<source.height).contains(y)
        else { stop("invalid_point"); return }
        func valid() -> Bool {
            guard active(), posted < limit, let frame = latest else { return false }
            guard !Task.isCancelled, final, version == revision,
                  source.agrees(with: frame, x: x, y: y) else {
                record(["kind": "stale", "seq": seq], revision)
                return false
            }
            // Match the target ROI used by RTFrame.agrees, including pointer jitter.
            if actions.keys.contains(where: { abs($0.x - x) <= 16 && abs($0.y - y) <= 16 }) {
                record(["kind": "stale", "seq": seq, "duplicate": true], revision)
                return false
            }
            guard actions.count < 8 else { stop("unresolved_limit"); return false }
            return true
        }
        guard valid() else { return }
        let approved = await confirm(x, y)
        guard valid() else { return }
        guard approved else { stop("declined"); return }
        record(["kind": "authorized", "seq": seq, "x": x, "y": y], revision)
        guard valid() else { return }
        let at = CACurrentMediaTime()
        do {
            try surface.post(x: x, y: y, source: source) { [weak self] ok, down in
                let received = CACurrentMediaTime()
                DispatchQueue.main.async { [weak self] in
                    guard let self, !self.stopped else { return }
                    self.pending -= 1
                    self.record(["kind": "receipt", "seq": seq, "ok": ok,
                                 "down": down, "at": received], revision)
                    guard ok else { self.stop("post_failed"); return }
                    self.receivedDown(point, down)
                }
            }
            posted += 1
            pending += 1
            spokenPosted = spoken
            if spoken || posted == limit { spokenPoint = point }
            actions[point] = Action(frame: source, version: revision)
            baseline = latest
            record(["kind": "post", "seq": seq, "x": x, "y": y, "at": at], revision)
        } catch { stop("post_failed") }
    }
}
