import AppKit
import QuartzCore

@available(macOS 14, *)
@MainActor final class RTProduct: NSObject {
    private let runtime: RTRuntime

    init(pid: Int32, windowID: UInt32, key: String, goal: String, limit: Int,
         seconds: Double, optical: Bool, emit: @escaping ([String: Any]) -> Void,
         confirm: @escaping (Int, Int) async -> Bool) {
        let observer = optical ? RTOptical(pid: pid, windowID: windowID) : nil
        runtime = RTRuntime(surface: RTSurface(pid: pid, windowID: windowID),
                            model: RTModel(key: key), goal: goal, limit: limit,
                            seconds: seconds, emit: { event in
            observer?.ingest(event)
            if event["kind"] as? String == "stopped" { observer?.stop() }
            emit(event)
        }, confirm: confirm)
    }

    func start() async throws { try await runtime.start() }
    func stop(_ reason: String) { runtime.stop(reason) }
    func intent(_ text: String, final: Bool) { runtime.updateIntent(text, final: final) }

    static func install(in menu: NSMenu) {
        menu.addItem(withTitle: "实时操作", action: #selector(showControls), keyEquivalent: "").target = self
    }

    @objc private static func showControls() { RTControls.present() }

    private static let output = DispatchQueue(label: "mimi.realtime.stdout")
    private static var active: RTProduct?

    private static func write(_ event: [String: Any]) {
        let fields = event.merging(["at": CACurrentMediaTime()]) { original, _ in original }
        output.async {
            guard var data = try? JSONSerialization.data(withJSONObject: fields) else { exit(1) }
            data.append(10)
            FileHandle.standardOutput.write(data)
            if fields["kind"] as? String == "stopped" {
                exit(fields["reason"] as? String == "capture_failed" ? 1 : 0)
            }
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
            case "--realtime-native", "--key-stdin", "--benchmark-grid":
                guard flags.insert(name).inserted else { exit(2) }
            case "--pid", "--window", "--seconds", "--limit":
                guard values[name] == nil, let value = args.popFirst() else { exit(2) }
                values[name] = value
            default: exit(2)
            }
        }
        guard flags.count == 3,
              let pid = Int32(values["--pid"] ?? ""), pid > 0,
              let id = UInt32(values["--window"] ?? ""), id > 0,
              let seconds = Double(values["--seconds"] ?? ""), seconds > 0,
              seconds * 1e9 < Double(UInt64.max),
              let limit = Int(values["--limit"] ?? ""), limit > 0,
              let key = readLine()?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty,
              let target = NSRunningApplication(processIdentifier: pid),
              target.executableURL?.lastPathComponent == "MimiTarget", matches(pid, id)
        else { exit(2) }

        let product = RTProduct(pid: pid, windowID: id, key: key,
            goal: "Click the center of the single bright blue square on this 16 by 16 grid. Output a click in image pixel coordinates.",
            limit: limit, seconds: seconds, optical: false, emit: write,
            confirm: { _, _ in !target.isTerminated })
        active = product
        Task {
            while !target.isTerminated { try? await Task.sleep(for: .milliseconds(200)) }
            product.stop("target_exited")
        }
        Task {
            do { try await product.start() }
            catch { product.stop("capture_failed") }
        }
        app.run()
        exit(1)
    }
}
