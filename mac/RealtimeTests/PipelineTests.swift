// Production Runtime -> HighLoop -> Model -> Ingress + URLSession. Only the
// provider and physical surface are replaced. No real API key or GUI. Optional loopback-only transport.
import Foundation
import QuartzCore

@available(macOS 14, *)
private final class HeldResponse: URLProtocol {
    static let requests = AsyncStream<HeldResponse>.makeStream()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        precondition(request.url?.path == "/responses")
        let response = HTTPURLResponse(
            url: request.url!, statusCode: 200, httpVersion: nil,
            headerFields: ["Content-Type": "text/event-stream"])!
        client!.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        Self.requests.continuation.yield(self)
    }

    private var items = [[String: Any]]()
    private func send(_ event: [String: Any]) {
        let data = try! JSONSerialization.data(withJSONObject: event)
        client!.urlProtocol(self, didLoad: Data("data: ".utf8) + data + Data("\n\n".utf8))
    }
    func click(_ x: Int) {
        let item: [String: Any] = [
            "type": "function_call", "name": "click",
            "call_id": "id_\(x)", "arguments": "{\"x\":\(x),\"y\":16}",
        ]
        send(["type": "response.output_item.done", "output_index": items.count, "item": item])
        items.append(item)
    }
    func complete() {
        send([
            "type": "response.completed", "response": ["output": items, "status": "completed"] as [String: Any],
        ])
        client!.urlProtocolDidFinishLoading(self)
    }
}

@available(macOS 14, *)
@MainActor private final class RecordedSurface: RTInputSurface {
    let canPipelineClicks = true
    let desktop = true
    func clickScope(_ command: RTCommand, source: RTFrame) -> UInt32? { 42 }
    private let binding = UUID()
    private var onFrame: ((RTFrame) -> Void)?
    var posts = [Int]()
    var downTimes = [Double]()
    var callbacks = [(Bool, Double) -> Void]()
    func invalidatePending() {}
    func keyboardGuard() -> @MainActor () -> Bool { { true } }
    func start(onFrame: @escaping (RTFrame) -> Void, onStop: @escaping (String) -> Void) async throws {
        self.onFrame = onFrame
    }
    func show(_ seq: Int) {
        let now = CACurrentMediaTime()
        onFrame?(
            .fixture(
                seq: seq, shown: now, width: 128, height: 64, binding: binding, stride: 512,
                pixels: Data(repeating: UInt8(seq * 40), count: 512 * 64)))
    }
    func post(
        command: RTCommand, source: RTFrame, clickWindow: UInt32?, focusGuard: (@MainActor () -> Bool)?,
        motion: @escaping @MainActor (Double, Double, String, Double) -> Void,
        completion: @escaping (Bool, Double) -> Void
    ) throws {
        downTimes.append(CACurrentMediaTime())
        posts.append(command.x)
        callbacks.append(completion)
    }
    func post(x: Int, y: Int, source: RTFrame, completion: @escaping (Bool, Double) -> Void) throws {
        fatalError("High fell through to legacy")
    }
    func snapshot() async throws -> Int? { fatalError("no snapshot requested for desktop") }
    func cancel() {}
    func stop() { onFrame = nil }
}

@available(macOS 14, *)
@main @MainActor struct PipelineTests {
    static func until(_ satisfied: () -> Bool, line: UInt = #line) async {
        let limit = CACurrentMediaTime() + 4
        while !satisfied() {
            precondition(CACurrentMediaTime() < limit, "held-event deadlock", line: line)
            await Task.yield()
        }
    }

    static func coalescing() {
        let binding = UUID()
        func frame(_ seq: Int, _ rgb: UInt8) -> RTFrame {
            .fixture(
                seq: seq, shown: Double(seq), width: 1, height: 1,
                binding: binding, stride: 4, pixels: Data([rgb, rgb, rgb, 255]))
        }
        let slot = RTFrameSlot()
        slot.watch(frame(1, 100))
        precondition(slot.offer(frame(2, 104)))
        precondition(!slot.offer(frame(3, 102)))
        precondition(!slot.offer(frame(4, 100)))
        precondition(!slot.claim(frame(1, 100)))
        let result = slot.takeBurst()
        precondition(result?.frame.seq == 4 && result?.conflict == true)
        precondition(slot.offer(frame(5, 102)))
        precondition(!slot.offer(frame(6, 100)))
        precondition(slot.takeBurst()?.conflict == false)
        precondition(slot.claim(frame(1, 100)))
        precondition(!slot.claim(frame(1, 100)))
    }

    static func main() async throws {
        coalescing()
        let watchdog = Task.detached {
            try await Task.sleep(for: .seconds(10))
            fatalError("transport did not dispatch while predecessor held")
        }
        defer { watchdog.cancel() }
        let marked = ProcessInfo.processInfo.environment["MIMI_TEST_MARKED"] == "1"
        let natural = ProcessInfo.processInfo.environment["MIMI_TEST_NATURAL"] == "1"
        let config = URLSessionConfiguration.ephemeral
        #if MIMI_PIPELINE_LOOPBACK
            config.connectionProxyDictionary = [:]
        #else
            config.protocolClasses = [HeldResponse.self]
        #endif
        let surface = RecordedSurface()
        let model = RTModel(
            key: "fixture", environment: [:], configuration: config, toolsEnabled: true, desktop: true)
        var rows = [[String: Any]]()
        #if !MIMI_PIPELINE_LOOPBACK
            var requests = HeldResponse.requests.stream.makeAsyncIterator()
        #endif
        let session = RTRuntime(
            surface: surface, model: model, goal: "test", emit: { rows.append($0) },
            confirm: { _, _ in true })
        try await session.start()
        surface.show(1)
        #if !MIMI_PIPELINE_LOOPBACK
            let parent = await requests.next()!
            parent.click(20)
        #endif
        await until { surface.posts == [20] }
        let down = CACurrentMediaTime()
        await until { CACurrentMediaTime() > down }
        surface.show(2)
        // The only way to open either gate is to reach the second HTTP handler.
        #if !MIMI_PIPELINE_LOOPBACK
            let child = await requests.next()!
            child.click(80)
            child.complete()
        #endif
        func has(_ kind: String, _ id: Int) -> Bool {
            rows.contains { $0["kind"] as? String == kind && $0["request_id"] as? Int == id }
        }
        if !natural {
            await until { has("decision", 2) && has("network", 2) }
            precondition(has("enqueued", 2) && surface.posts == [20] && !has("decision", 1))
        }
        surface.callbacks[0](true, down)
        await until { has("receipt", 1) }
        if !natural && !marked { precondition(surface.posts == [20] && !has("promoted", 2)) }
        #if MIMI_PIPELINE_LOOPBACK
            if !natural {
                print("release-parent")
                fflush(stdout)
            }
        #else
            parent.complete()
        #endif
        await until { surface.posts == [20, 80] }
        if !natural && marked {
            precondition(has("early_grant", 2) && !has("decision", 1) && !has("reconciled", 1))
        } else if !marked {
            precondition(has("reconciled", 1))
        }
        surface.callbacks[1](true, surface.downTimes[1])
        await until { has("network", 1) && has("network", 2) && has("reconciled", 1) }
        if !natural { precondition(has("promoted", 2)) }
        await until { has("reconciled", 2) }
        session.stop("manual")
        precondition(!has("turn_failed", 1) && !has("turn_failed", 2))
        if let path = ProcessInfo.processInfo.environment["MIMI_OFFLINE_TRACE"] {
            let trace = try JSONSerialization.data(withJSONObject: rows, options: .sortedKeys)
            try trace.write(to: URL(fileURLWithPath: path), options: .withoutOverwriting)
        }
        print(
            "Pipeline PASS: recorded input and transport gates verified"
        )
    }
}
