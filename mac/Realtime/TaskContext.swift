import CoreGraphics
import Foundation

/// A detector owns the interpretation of its input, not the right to post events.
/// The solver closes over immutable features only. No model or capture handles.
@available(macOS 14, *)
struct RTVisualTarget: Sendable {
    let id: String
    let bounds: CGRect  // source pixels
    let signature: Data  // exact equality of relevant features
    let actionKey: Data  // may stay constant across geometry changes
    let solve: @Sendable (RTCommand?) -> RTCommand?
}

@available(macOS 14, *)
enum RTDetection: Sendable {
    case absent, ambiguous, unobservable, found(RTVisualTarget)
    var target: RTVisualTarget? {
        if case .found(let value) = self { return value }
        return nil
    }
}

@available(macOS 14, *)
struct RTVisualAdapter: Sendable {
    let token = UUID()
    let id: String
    let description: String
    var window: UInt32? = nil
    var detect: (@Sendable (RTFrame) -> RTDetection)? = nil
    var observable: @MainActor @Sendable (RTFrame) -> Bool = { _ in true }
    var validate: @MainActor @Sendable (RTFrame, RTCommand) -> Bool = { _, _ in true }
    let analyze: @Sendable (RTFrame, RTVisualTarget?, CGRect) -> RTVisualTarget?
}

/// At most one active job and the newest waiting snapshot. Consumers run on
/// MainActor, but extraction, comparisons and solving never inherit its executor.
@MainActor
final class RTLatestWork<Job: Sendable, Output: Sendable> {
    private var worker: Task<Void, Never>?
    private var pending: Job?
    private var closed = false

    func offer(
        _ job: Job, refresh: @escaping @MainActor (Job) -> Job = { $0 },
        compute: @escaping @Sendable (Job) -> Output,
        consume: @escaping @MainActor (Job, Output) -> Void
    ) {
        guard !closed else { return }
        if worker != nil {
            pending = job
            return
        }
        worker = Task { [weak self] in
            let output = await Task.detached(priority: .userInitiated) { compute(job) }.value
            guard let self, !self.closed else { return }
            self.worker = nil
            let next = self.pending
            self.pending = nil
            consume(job, output)
            if let next, self.worker == nil {
                self.offer(refresh(next), refresh: refresh, compute: compute, consume: consume)
            }
        }
    }

    func discardPending() { pending = nil }
    func close() {
        closed = true
        pending = nil
        worker?.cancel()
        worker = nil
    }
}

@available(macOS 14, *)
struct RTTaskStamp: Sendable, Equatable {
    let id: UUID
    let revision, geometry: Int
}

@available(macOS 14, *)
struct RTTaskPlan {
    let stamp: RTTaskStamp
    let request: Int
    let steps: [RTCommand]
    let source: RTFrame
    var completed = Set<Int>()
    var submitted = [Int:Int]()
    var index = 0
    func parents(_ i: Int) -> [Int] { steps[i].after ?? (i == 0 ? [] : [i-1]) }
    var ready: [Int] {
        steps.indices.filter { i in
            !completed.contains(i) && (submitted[i] == nil || steps[i].rule?.recurring == true || steps[i].expected != nil)
                && parents(i).allSatisfy(completed.contains)
        }
    }
    var activated = [Int:Data]()
    var posted: Int?
    var step: RTCommand { steps[index] }
}

@available(macOS 14, *)
@MainActor final class RTCandidate {
    let adapter: RTVisualAdapter
    let work = RTLatestWork<RTTrackingJob, RTDetection>()
    var offered: RTFrame?
    var result: (RTFrame,RTDetection)?
    init(_ adapter: RTVisualAdapter) { self.adapter = adapter }
}

@available(macOS 14, *)
struct SemanticIntent {
    let stamp: RTTaskStamp
    let request: Int
    let targetID: String
    let callID: String
    let operation: String
    let trigger: String
}

@available(macOS 14, *)
struct RTTrackingJob: Sendable {
    let stamp: RTTaskStamp
    let sample: RTFrame
    let base: RTFrame?
    let previous: RTVisualTarget?
    let adapter: RTVisualAdapter

    func compute() -> (CGRect?, RTVisualTarget?) {
        let dirty: CGRect?
        if let base {
            dirty = sample.changedRegion(from: base)
        } else {
            dirty = CGRect(x: 0, y: 0, width: sample.width, height: sample.height)
        }
        guard let dirty else { return (nil, previous) }
        return (dirty, adapter.analyze(sample, previous, dirty))
    }
}

@available(macOS 14, *)
struct RTSpatialJob: Sendable {
    let stamp: RTTaskStamp
    let sample: RTFrame
    let target: RTVisualTarget
    let epoch: Int
    let dependency: Int?
    let previous: RTCommand?
}

@available(macOS 14, *)
struct RTPlannedAction {
    let job: RTSpatialJob
    let command: RTCommand
}

@available(macOS 14, *)
@MainActor final class TargetRegistry {
    private(set) var epoch = 0
    private(set) var target: RTVisualTarget?
    private(set) var analyzed: RTFrame?
    var solution: RTPlannedAction?
    var solving: RTSpatialJob?
    var unavailable: Int?

    func update(_ value: RTVisualTarget?, on frame: RTFrame) {
        if target?.id != value?.id || target?.signature != value?.signature
            || target?.bounds != value?.bounds || target?.actionKey != value?.actionKey
        {
            epoch += 1
            solution = nil
            solving = nil
            unavailable = nil
        }
        analyzed = frame
        target = value
    }

    func reset() {
        epoch += 1
        target = nil
        analyzed = nil
        solution = nil
        solving = nil
        unavailable = nil
    }
}

@available(macOS 14, *)
struct RTEncodingPort {
    let offer: (RTFrame) -> Void
    let cancel: () -> Void
}

@available(macOS 14, *)
@MainActor final class PersistentVisionState {
    let registry = TargetRegistry()
    let tracking = RTLatestWork<RTTrackingJob, (CGRect?, RTVisualTarget?)>()
    let spatial = RTLatestWork<RTSpatialJob, RTCommand?>()
    var adapter: RTVisualAdapter?
    let encoding: RTEncodingPort
    private(set) var current: RTFrame?
    private(set) var previous: RTFrame?
    private(set) var geometryEpoch = 0
    var dirty: CGRect?

    init(adapter: RTVisualAdapter?, encoding: RTEncodingPort) {
        self.adapter = adapter
        self.encoding = encoding
    }

    func accept(_ frame: RTFrame) -> Bool {
        let moved = current.map { !frame.sameGeometry(as: $0) } ?? false
        if moved || current == nil { geometryEpoch += 1 }
        previous = moved ? nil : current
        current = frame
        if moved {
            registry.reset()
            dirty = nil
        }
        encoding.offer(frame)
        return moved
    }

    func stop() {
        encoding.cancel()
        tracking.close()
        spatial.close()
        registry.reset()
        current = nil
        previous = nil
    }
}

@available(macOS 14, *)
struct RTActionRecord {
    enum Delivery { case posted, delivered, failed, partial, unknown }
    let id, request, revision, seq: Int
    let target: String?
    let targetEpoch: Int?
    let geometry: Int
    let operation: String
    let x, y: Int
    let dependency: Int?
    var prerequisites: [Int] = []
    var step: Int?
    var delivery = Delivery.posted
    var down: Double?
    var changedAt: Int?
    // A pixel change is evidence only. Only an independent verifier may
    // classify the outcome as successful or failed.
    enum Effect { case unknown, changed, confirmed, rejected }
    var effect = Effect.unknown
}

/// The runtime is the only owner of task identity, authorization, revision
/// and durable input state. Histories contain metadata, never old pixel buffers.
@available(macOS 14, *)
@MainActor final class PersistentTaskContext {
    let id = UUID()
    let vision: PersistentVisionState
    let actions = RTActionQueue()
    let surface: any RTInputSurface
    let authorize: (Int, Int) async -> Bool
    let deadline: () -> Double?
    var goal: String
    var revision: Int
    var final = true
    var ready: Bool
    var started = false
    var cancelled = false
    var completionSource = "model"
    var bindRule: ((RTVisualRule,RTFrame,[Int]?) -> RTVisualAdapter?)?
    var bindVisual: ((RTFrame,[Int]) -> RTVisualAdapter?)?
    var bind: ((String) -> RTVisualAdapter?)?
    var plan: RTTaskPlan?
    var candidates = [Int:RTCandidate]()
    func resetCandidates() {
        for candidate in candidates.values { candidate.work.close() }
        candidates.removeAll()
    }
    var completed = false
    var semantic: SemanticIntent?
    func clearPlan() {
        resetCandidates()
        if plan != nil {
            vision.adapter = nil
            vision.tracking.discardPending()
            vision.spatial.discardPending()
            vision.registry.reset()
            lastTrigger = nil
        }
        plan = nil
        semantic = nil
    }
    var ledger: String? {
        let local = history.values.filter { $0.target != nil }.sorted { $0.id < $1.id }
        guard !local.isEmpty else { return nil }
        let rows = local.map { "#\($0.id) request=\($0.request) revision=\($0.revision) step=\($0.step.map(String.init) ?? "-") operation=\($0.operation) delivery=\($0.delivery) effect=\($0.effect)" }
        return "Execution ledger. Changed pixels alone do not prove success. Never replay delivered actions automatically. " + rows.joined(separator:" | ")
    }
    var decisions = [(Int, Int, String)]()
    var history = [Int: RTActionRecord]()
    var lastClick: (id: Int, command: RTCommand)?
    var lastTrigger: (target: String, key: Data, epoch: Int)?
    var requestID = 0
    var actionID = 0
    var stamp: RTTaskStamp { .init(id: id, revision: revision, geometry: vision.geometryEpoch) }

    init(
        surface: any RTInputSurface, goal: String, adapter: RTVisualAdapter?,
        authorize: @escaping (Int, Int) async -> Bool, deadline: @escaping () -> Double?,
        encoding: RTEncodingPort
    ) {
        self.surface = surface
        self.authorize = authorize
        self.deadline = deadline
        self.goal = goal
        self.revision = goal.isEmpty ? 0 : 1
        self.ready = !goal.isEmpty
        self.vision = PersistentVisionState(adapter: adapter, encoding: encoding)
    }
}
