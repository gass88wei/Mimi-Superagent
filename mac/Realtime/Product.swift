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

// The independent scorer sends only the monotonic deadline, never the
// answer, click history or pixels. No timeout is imposed on normal tasks.
private final class RTBoardDeadline: @unchecked Sendable {
    private let mutex = NSLock()
    private var value: Double?
    func install(_ instant: Double) { mutex.withLock { value = instant } }
    func read() -> Double? { mutex.withLock { value } }
}

@available(macOS 14, *)
@MainActor final class RTProduct: NSObject {
    private let runtime: RTRuntime
    private let expiry: RTSessionExpiry?

    init(pid: Int32, windowID: UInt32, key: String, goal: String,
         optical: Bool, expiry: RTSessionExpiry? = nil,
         environment: [String: String] = ProcessInfo.processInfo.environment,
         toolsEnabled: Bool, displayID: CGDirectDisplayID? = nil, onDemand: Bool = false,
         gridOnly: Bool = false, grounding: Bool = false, workspace: [UInt32:Int32] = [:],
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
        if onDemand { inputSettings["MIMI_RT_PREENCODE"] = "0" }
        let encoder = RTIngress(environment:inputSettings)
        runtime = RTRuntime(surface: RTSurface(pid: pid, windowID: windowID, displayID: displayID, onDemand: onDemand, gridOnly: gridOnly, grounding: grounding, workspace: workspace, deadline:deadline),
                            model: RTModel(key: key, environment: environment, toolsEnabled: toolsEnabled,
                                           onDemand: onDemand, desktop: displayID != nil, gridOnly: gridOnly, workspace: !workspace.isEmpty, effort: effort,
                                           tracking:adapter.map { ($0.id,$0.description) }, encoder:encoder),
                            goal:goal, adapter:adapter, encoding:RTEncodingPort(offer:encoder.offer,cancel:encoder.cancel),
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

    private static let output = DispatchQueue(label: "mimi.realtime.stdout")
    private static var active: RTProduct?

    private static var exitStatus: Int32 = 1

    private static func write(_ event: [String: Any]) {
        let fields = event.merging(["at": CACurrentMediaTime()]) { original, _ in original }
        if fields["kind"] as? String == "stopped" {
            exitStatus = ["done", "stop", "target_exited", "deadline"].contains(fields["reason"] as? String ?? "") ? 0 : 1
        }
        output.async {
            guard var data = try? JSONSerialization.data(withJSONObject: fields) else { exit(1) }
            data.append(10)
            FileHandle.standardOutput.write(data)
        }
    }

    private static func matches(_ pid: Int32, _ id: UInt32) -> Bool {
        guard let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID)
                as? [[String: Any]] else { return false }
        return windows.contains { window in
            guard window[kCGWindowNumber as String] as? UInt32 == id,
                  window[kCGWindowOwnerPID as String] as? Int32 == pid,
                  window[kCGWindowName as String] as? String == "Mimi Visual Reaction",
                  let bounds = window[kCGWindowBounds as String] as? [String: Any]
            else { return false }
            return bounds["Width"] as? Double == 640 && bounds["Height"] as? Double == 640
        }
    }

    static func runCLI() -> Never {
        let app = NSApplication.shared
        guard app.setActivationPolicy(.prohibited) else { exit(1) }
        var args = CommandLine.arguments.dropFirst()
        var flags: Set<String> = []
        var values: [String: String] = [:]
        while let name = args.popFirst() {
            switch name {
            case "--deadline-stdin", "--slq", "--grounding", "--realtime-native", "--key-stdin", "--key-lease", "--benchmark-grid", "--native-tools", "--on-demand":
                guard flags.insert(name).inserted else { exit(2) }
            case "--pid", "--window", "--effort":
                guard values[name] == nil, let value = args.popFirst() else { exit(2) }
                values[name] = value
            default: exit(2)
            }
        }
        guard let effort = RTModel.Effort(rawValue: values["--effort"] ?? "high"),
              values["--effort"] == nil || flags.contains("--native-tools"),
              !flags.contains("--on-demand") || flags.contains("--native-tools"),
              flags.contains("--realtime-native"), flags.contains("--benchmark-grid"),
              flags.contains("--key-stdin") != flags.contains("--key-lease"),
              let pid = Int32(values["--pid"] ?? ""), pid > 0,
              let id = UInt32(values["--window"] ?? ""), id > 0,
              let target = NSRunningApplication(processIdentifier: pid),
              target.executableURL?.lastPathComponent == "MimiTarget", matches(pid, id)
        else { exit(2) }

        let input: String?
        var expiry: RTSessionExpiry?
        if flags.contains("--key-lease") {
            let lease = RTKeyLease.shared
            guard let date = lease.expiresAt else { exit(2) }
            input = try? lease.load()
            guard lease.expiresAt == date else { exit(2) }
            expiry = RTSessionExpiry(date)
        } else {
            input = readLine()?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let key = input, !key.isEmpty, !key.contains(where: { $0.isWhitespace }),
              !target.isTerminated, matches(pid, id) else { exit(2) }

        let grounding = flags.contains("--grounding")
        guard !grounding || flags.contains("--native-tools") else { exit(2) }
        var adapter: RTVisualAdapter?
        if flags.contains("--slq") {
            guard grounding, !flags.contains("--on-demand"),
                  let target=RTDualTarget(pid:pid,windowID:id) else { exit(2) }
            adapter = target.adapter
        }
        let clock = RTBoardDeadline()
        let product = RTProduct(pid: pid, windowID: id, key: key,
            goal: adapter != nil ? "Continuously click each new blue target once. Register follow_target with trigger replacement. The host controls timing." : grounding
                ? "Click the center of the bright blue square whenever it changes position. Only click inside the task window. The host handles timing."
                : flags.contains("--native-tools")
                ? "Click the center of the bright blue square in the 16x16 grid whenever it changes position. Use only mouse clicks inside the grid. The host handles timing."
                : "Click the center of the single bright blue square on this 16 by 16 grid. Output a click in image pixel coordinates.",
            optical: false, expiry: expiry,
            toolsEnabled: flags.contains("--native-tools"), onDemand: flags.contains("--on-demand"),
            gridOnly: true, grounding: grounding, effort: effort, adapter:adapter, deadline:{ clock.read() }, emit: write,
            confirm: { _, _ in !target.isTerminated }, drained: {
                // Queue exit behind every event, including metrics delivered after stopped.
                let status = exitStatus
                output.async { exit(status) }
            })
        active = product
        if flags.contains("--deadline-stdin") {
            DispatchQueue.global(qos:.userInitiated).async {
                guard let line=readLine(), let time=Double(line), time.isFinite else {
                    DispatchQueue.main.async { product.stop("invalid_deadline") }
                    return
                }
                clock.install(time)
                let delay=max(0,time-CACurrentMediaTime())
                DispatchQueue.main.asyncAfter(deadline:.now()+delay) { product.stop("deadline") }
            }
        }
        Task {
            while !target.isTerminated { try? await Task.sleep(for: .milliseconds(200)) }
            product.stop("target_exited")
        }
        Task {
            do {
                // The keychain dialog can still be releasing the user's mouse.
                // No capture, model request or input is active during preparation.
                if flags.contains("--key-lease") {
                    try await Task.sleep(for: .seconds(2))
                    guard !target.isTerminated, matches(pid, id), target.isActive else {
                        product.stop("target_lost")
                        return
                    }
                }
                try await product.start()
            }
            catch { product.stop("capture_failed") }
        }
        app.run()
        exit(1)
    }
}
