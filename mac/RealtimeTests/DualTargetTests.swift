import CoreGraphics
// Production capture consumer, Responses decoder, encoder, solver & scheduler.
// Only the provider and event sink are replaced. No OS input or provider use.
import Foundation
import ImageIO
import QuartzCore

private final class Registration: URLProtocol {
    static let requestStream = AsyncStream<Registration>.makeStream()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        precondition(request.url?.path == "/responses")
        let response = HTTPURLResponse(
            url: request.url!, statusCode: 200, httpVersion: nil,
            headerFields: ["Content-Type": "text/event-stream"])!
        client!.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        Self.requestStream.continuation.yield(self)
    }
    static let item: [String: String] = [
        "type": "function_call", "call_id": "register-1", "name": "follow_target",
        "arguments": "{\"operation\":\"click\",\"trigger\":\"replacement\",\"target_id\":\"dual\"}",
    ]
    func send(_ event: [String: Any]) {
        let bytes = try! JSONSerialization.data(withJSONObject: event)
        client!.urlProtocol(self, didLoad: Data("data: ".utf8) + bytes + Data("\n\n".utf8))
    }
    func register() {
        send(["type": "response.output_item.done", "output_index": 0, "item": Self.item])
    }
    func finish() {
        send([
            "type": "response.completed",
            "response": ["output": [Self.item], "status": "completed"] as [String: Any],
        ])
        client!.urlProtocolDidFinishLoading(self)
    }
}

@available(macOS 14, *)
@MainActor private final class Recording: RTInputSurface {
    var canPipelineClicks: Bool { false }
    var desktop: Bool { false }
    var frame: ((RTFrame) -> Void)!
    var calls = [RTCommand]()
    var callbacks = [(Bool, Double) -> Void]()
    var times = [Double]()
    func clickScope(_ command: RTCommand, source: RTFrame) -> UInt32? { nil }
    func start(onFrame: @escaping (RTFrame) -> Void, onStop: @escaping (String) -> Void) async throws {
        frame = onFrame
    }
    func invalidatePending() {}
    func keyboardGuard() -> @MainActor () -> Bool { { true } }
    func snapshot() async throws -> Int? { fatalError("unexpected screenshot") }
    func post(
        command: RTCommand, source: RTFrame, clickWindow: UInt32?, focusGuard: (@MainActor () -> Bool)?,
        motion: @escaping @MainActor (Double, Double, String, Double) -> Void,
        completion: @escaping (Bool, Double) -> Void
    ) throws {
        times.append(CACurrentMediaTime())
        calls.append(command)
        callbacks.append(completion)
    }
    func post(x: Int, y: Int, source: RTFrame, completion: @escaping (Bool, Double) -> Void) throws {
        fatalError("legacy post")
    }
    func cancel() {}
    func stop() { frame = nil }
}

@available(macOS 14, *)
@main @MainActor struct DualTargetTests {
    static func until(_ ready: () -> Bool, line: UInt = #line) async {
        let end = CACurrentMediaTime() + 5
        while !ready() {
            precondition(CACurrentMediaTime() < end, "timeout", line: line)
            await Task.yield()
        }
    }

    static func main() async throws {
        let dir = URL(fileURLWithPath: CommandLine.arguments[1])
        let target = RTDualTarget(rect: CGRect(x: 1184, y: 526, width: 640, height: 640), width: 3008)!
        let adapter = target.adapter
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Registration.self]
        let model = RTModel(
            key: "fixture", environment: [:], configuration: config, toolsEnabled: true, gridOnly: true,
            effort: .none, tracking: (adapter.id, adapter.description))
        let request = try model.makeRequest(goal: "test", width: 640, height: 640, base64: "AQ==")
        let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
        precondition(
            (body["tools"] as! [[String: Any]]).compactMap { $0["name"] as? String } == [
                "follow_target", "done", "stop",
            ])
        precondition((body["reasoning"] as? [String: String])?["effort"] == "none")
        for bad in ["{}", "{\"target_id\":\"other\",\"operation\":\"click\",\"trigger\":\"replacement\"}"] {
            let q = RTResponseItems()
            q.targetID = adapter.id
            var item = Registration.item
            item["arguments"] = bad
            do {
                try q.receive(["output_index": 0, "item": item])
                fatalError("invalid target")
            } catch {}
        }
        let ctx = CGContext(
            data: nil, width: 1280, height: 1280, bitsPerComponent: 8, bytesPerRow: 5120,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        )!
        let binding = UUID()
        var rows = [[String: Any]]()
        func count(_ kind: String) -> Int { rows.filter { $0["kind"] as? String == kind }.count }
        let surface = Recording()
        let r = RTRuntime(
            surface: surface, model: model, goal: "click each new target", adapter: adapter,
            emit: { rows.append($0) }, confirm: { _, _ in true })
        try await r.start()
        var requests = Registration.requestStream.stream.makeAsyncIterator()
        var held: Registration?
        let n = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".png") }
            .count
        precondition(n >= 3)
        for i in 1...n {
            let f = autoreleasepool { () -> RTFrame in
                let src = CGImageSourceCreateWithURL(dir.appendingPathComponent("\(i).png") as CFURL, nil)!
                ctx.draw(
                    CGImageSourceCreateImageAtIndex(src, 0, nil)!,
                    in: CGRect(x: 0, y: 0, width: 1280, height: 1280))
                return RTFrame.fixture(
                    seq: i, shown: CACurrentMediaTime(), width: 1280, height: 1280, binding: binding,
                    stride: 5120, pixels: Data(bytes: ctx.data!, count: 6_553_600))
            }
            surface.frame(f)
            if i == 1 {
                await until { r.context.vision.registry.solution != nil && count("request_started") == 1 }
                held = await requests.next()
                precondition(surface.calls.isEmpty)
                held!.register()
            }
            if i > 1 {
                await until { r.context.vision.registry.analyzed?.seq == i }
                precondition(surface.calls.count == i - 1)
                surface.callbacks[i - 2](true, surface.times[i - 2])
            }
            await until { surface.calls.count == i || count("request_started") > 1 || count("stopped") > 0 }
            precondition(surface.calls.count == i, "second request or stopped at \(i)")
            let c = surface.calls[i - 1]
            let bits = try Data(contentsOf: dir.appendingPathComponent("\(i).bits"))
            let index = c.y * 1280 + c.x
            precondition(c.op == "click" && bits[4 + index / 8] & (128 >> (index % 8)) != 0)
            precondition(c.spatial?["slq_history"] == (i == 1 ? 0 : 1))
            if i == 2 {
                precondition(count("decision") == 0 && count("feedback") == 1)
                held!.finish()
                await until { count("reconciled") == 1 }
            }
        }
        surface.callbacks.last!(true, surface.times.last!)
        await until { count("receipt") == n }
        precondition(count("request_started") == 1 && count("semantic_registered") == 1)
        precondition(count("observation_requested") == 0 && count("feedback") == n - 1)
        precondition(r.context.history.count == n && r.context.actions.outstanding.isEmpty)
        r.stop("manual")
        if CommandLine.arguments.count == 3 {
            let keys = ["kind","seq","intent_version","request_id","action_id","geometry_epoch",
                        "target_epoch","local","x","y","slq_side","slq_history","ok"]
            let first = rows.compactMap { $0["at"] as? Double }.min()!
            var csv = "order,relative_ms," + keys.joined(separator:",") + "\n"
            for (i, row) in rows.enumerated() {
                let time = ((row["at"] as! Double) - first) * 1_000
                let fields = keys.map { key in row[key].map { String(describing:$0) } ?? "" }
                csv += "\(i+1),\(time)," + fields.joined(separator:",") + "\n"
            }
            try csv.write(toFile:CommandLine.arguments[2],atomically:true,encoding:.utf8)
        }
        print(
            "Synthetic stream: 1 request, 1 registration, \(n) recorded SLQ clicks, \(n-1) visual changes, no screenshots"
        )
    }
}
