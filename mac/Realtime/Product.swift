import AppKit
import QuartzCore

struct RTSessionExpiry {
    let date: Date
    private let issued: Date
    private let deadline: Double

    init(_ date: Date, now: Date = Date()) {
        self.date = date
        issued = now
        deadline = CACurrentMediaTime() + date.timeIntervalSince(now)
    }

    func remaining(at now: Date = Date()) -> Double {
        guard now >= issued else { return 0 }
        return max(0, min(date.timeIntervalSince(now), deadline - CACurrentMediaTime()))
    }
}

@available(macOS 14, *)
@MainActor final class RTProduct: NSObject {
    private let runtime: RTRuntime
    private let expiry: RTSessionExpiry?

    init(pid: Int32, windowID: UInt32, key: String, goal: String,
         optical: Bool, expiry: RTSessionExpiry? = nil,
         environment: [String: String] = ProcessInfo.processInfo.environment,
         toolsEnabled: Bool, displayID: CGDirectDisplayID? = nil,
         workspace: [UInt32:Int32] = [:],
         effort: RTModel.Effort = .none, adapter: RTVisualAdapter? = nil,
         deadline: @escaping @Sendable () -> Double? = { nil },
         emit: @escaping ([String: Any]) -> Void,
         confirm: @escaping (Int, Int) async -> Bool,
         drained: @escaping () -> Void = {}) {
        self.expiry = expiry
        let observer = optical ? RTOptical(pid: pid, windowID: windowID, displayID: displayID) : nil
        // Encoding is session-owned. The transport consumes prepared frames.
        var inputSettings = environment
        if toolsEnabled { inputSettings["MIMI_RT_POLICY"] = "full" }
        let encoder = RTIngress(environment:inputSettings)
        let surface = RTSurface(pid: pid, windowID: windowID, displayID: displayID, workspace: workspace, deadline:deadline)
        runtime = RTRuntime(surface:surface,
                            model: RTModel(key: key, environment: environment, toolsEnabled: toolsEnabled,
                                           desktop: displayID != nil, workspace: !workspace.isEmpty, effort: effort,
                                           tracking:adapter.map { ($0.id,$0.description) }, encoder:encoder),
                            goal:goal, adapter:adapter,
                            bind: displayID == nil && adapter == nil ? { title in
                                RTNamedButton(pid:pid,title:title,buttonsOnly:false).adapter
                            } : nil,
                            bindVisual: { [weak surface] frame, box in
                                guard let surface, box.count == 4 else { return nil }
                                let center = RTCommand(op:"click",x:(box[0]+box[2])/2,y:(box[1]+box[3])/2)
                                let window = surface.desktop ? frame.windowAt(x:center.x,y:center.y) : nil
                                guard !surface.desktop || (window != nil && !workspace.isEmpty) else { return nil }
                                return RTVisualBinding.make(source:frame,box:box,surface:surface,window:window)
                            },
                            bindRule: { [weak surface] rule, frame, anchor in
                                guard let surface else { return nil }
                                return RTRegionBinding(rule:rule,source:frame,anchor:anchor,
                                    workspace:!workspace.isEmpty)?.adapter(surface)
                            }, encoding:RTEncodingPort(offer:encoder.offer,cancel:encoder.cancel),
                            deadline:deadline, emit: { event in
            observer?.ingest(event)
            if event["kind"] as? String == "stopped" { observer?.stop() }
            emit(event)
        }, confirm: { x, y in
            guard expiry.map({ $0.remaining() > 0 }) ?? true else { return false }
            return await confirm(x, y)
        }, drained: drained)
    }

    func start() async throws {
        if let expiry {
            guard expiry.remaining() > 0 else { stop("lease_expired"); throw CancellationError() }
            DispatchQueue.main.asyncAfter(wallDeadline: .now() + expiry.remaining()) { [weak self] in
                self?.stop("lease_expired")
            }
        }
        try await runtime.start()
    }
    func stop(_ reason: String) { runtime.stop(reason) }
    func intent(_ text: String, final: Bool) { runtime.updateIntent(text, final: final) }

    static func install(in menu: NSMenu) {
        menu.addItem(withTitle: "实时操作", action: #selector(showControls), keyEquivalent: "").target = self
    }

    @objc private static func showControls() { RTControls.present() }
}
