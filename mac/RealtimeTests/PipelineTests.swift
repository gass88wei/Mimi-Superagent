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
    func sendPlan(_ json:String) {
        let item: [String:Any] = ["type":"function_call","name":"target_plan","call_id":"rule","arguments":json]
        send(["type":"response.output_item.done","output_index":0,"item":item])
        items.append(item)
    }
    func visualPlan() {
        let item: [String:Any] = ["type":"function_call","name":"target_plan","call_id":"visual",
            "arguments":#"{"steps":[{"title":"icon","operation":"click","box":[1,1,3,3],"after":[]}]}"#]
        send(["type":"response.output_item.done","output_index":0,"item":item])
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
    var ys = [Int]()
    var downTimes = [Double]()
    var callbacks = [(Bool, Double) -> Void]()
    func invalidatePending() {}
    func keyboardGuard() -> @MainActor () -> Bool { { true } }
    func start(onFrame: @escaping (RTFrame) -> Void, onStop: @escaping (String) -> Void) async throws {
        self.onFrame = onFrame
    }
    func showFrame(_ frame: RTFrame) { onFrame?(frame) }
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
        ys.append(command.y)
        callbacks.append(completion)
    }
    func post(x: Int, y: Int, source: RTFrame, completion: @escaping (Bool, Double) -> Void) throws {
        fatalError("High fell through to legacy")
    }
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

    // The transport response is deliberately supplied by a fixture. This checks
    // interpretation and execution, never model selection or real mouse delivery.
    static func ruleFlow() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [HeldResponse.self]
        let binding = UUID()
        let width = 128, height = 96
        func image(_ seq:Int,_ offset:Int, _ color:[UInt8], duplicate:Bool = false, ring:Bool = false) -> RTFrame {
            var data = Data(repeating:0,count:width*height*4)
            for j in 0..<(height*width) { data[4*j+3] = 255 }
            if offset >= 0 {
                for start in (duplicate ? [offset,96] : [offset]) {
                    for y in 20..<44 {
                        for x in 0..<24 {
                            if ring && (6..<18).contains(x) && (26..<38).contains(y) { continue }
                            let i = (y*width+start+x)*4
                            for c in 0..<3 { data[i+c] = color[c] }
                        }
                    }
                }
            }
            return RTFrame.fixture(seq:seq,shown:CACurrentMediaTime(),width:width,height:height,
                binding:binding,stride:width*4,pixels:data)
        }
        let rgb:[UInt8] = [44,175,230]
        let other:[UInt8] = [241,75,37]
        let rule = #"{"metric":"chroma","range":[0.35,1],"area":[0.005,0.4],"region":[0,0,1,1],"trigger":"replacement","missing":"advance"}"#
        let args = #"{"steps":[{"title":"current object","operation":"click","rule":\#(rule),"finishOnCondition":true}]}"#
        let port = RecordedSurface()
        let model = RTModel(key:"fixture",environment:[:],configuration:config,toolsEnabled:true,desktop:false,effort:.none)
        var events = [[String:Any]]()
        let runner = RTRuntime(surface:port,model:model,goal:"Keep clicking new matching items until none remain",bindRule:{ predicate,source,box in
            RTRegionBinding(rule:predicate,source:source,anchor:box,workspace:false)?.adapter(port)
        },emit:{events.append($0)},confirm:{_,_ in true})
        var requests = HeldResponse.requests.stream.makeAsyncIterator()
        try await runner.start()
        port.showFrame(image(1,8,rgb))
        let response = await requests.next()!
        response.sendPlan(args)
        await until { port.posts.count == 1 }
        // New shape and color arrive while the prior receipt and SSE tail are held.
        port.showFrame(image(2,55,other,ring:true))
        await until { runner.context.vision.current?.seq == 2 }
        precondition(port.posts.count == 1)
        port.callbacks[0](true,port.downTimes[0])
        await until { port.posts.count == 2 }
        precondition(!(61..<73).contains(port.posts[1]) || !(26..<38).contains(port.ys[1]))
        precondition(events.allSatisfy { $0["kind"] as? String != "reconciled" })
        response.complete()
        port.callbacks[1](true,port.downTimes[1])
        await until { runner.context.actions.outstanding.isEmpty && runner.context.actions.owner == nil }
        // A translation alone must not rearm a replacement policy.
        port.showFrame(image(3,26,other,ring:true))
        await until { runner.context.candidates[0]?.result?.0.seq == 3 }
        precondition(port.posts.count == 2)
        port.showFrame(image(4,26,rgb))
        await until { port.posts.count == 3 }
        port.callbacks[2](true,port.downTimes[2])
        port.showFrame(image(5,-1,rgb))
        await until { runner.context.completed }
        precondition(events.filter { $0["kind"] as? String == "request_started" }.count == 1)
        precondition(runner.context.history.count == 3 && runner.context.completionSource == "observed_absent")
        precondition(events.filter { $0["kind"] as? String == "receipt" }.count == 3)
        // A second session, multiple eligible components -> no guessing.
        let port2 = RecordedSurface()
        let model2 = RTModel(key:"fixture",environment:[:],configuration:config,toolsEnabled:true,effort:.none)
        let retry = RTRuntime(surface:port2,model:model2,goal:"Process items",bindRule:{ predicate,source,box in
            RTRegionBinding(rule:predicate,source:source,anchor:box,workspace:false)?.adapter(port2)
        },emit:{ _ in },confirm:{_,_ in true})
        try await retry.start()
        port2.showFrame(image(6,10,rgb,duplicate:true))
        let first = await requests.next()!
        first.sendPlan(args)
        first.complete()
        let review = await requests.next()!
        precondition(port2.posts.isEmpty && retry.context.requestID == 2)
        review.complete()
        retry.stop("manual")
        precondition(!retry.context.completed)
        // No accidental dependency release on unrelated UI movement.
        let one = rule.replacingOccurrences(of:"replacement",with:"once").replacingOccurrences(of:"advance",with:"wait")
        let expected = #"{"metric":"rgbDistance","reference":[0.145,0.294,0.945],"range":[0,0.01],"area":[0.005,0.4],"region":[0,0,1,1],"trigger":"once","missing":"wait"}"#
        let condition = #"{"steps":[{"title":"object","operation":"rightClick","rule":\#(one),"expected":\#(expected),"finishOnCondition":true}]}"#
        let port3 = RecordedSurface()
        let model3 = RTModel(key:"fixture",environment:[:],configuration:config,toolsEnabled:true,effort:.none)
        let guarded = RTRuntime(surface:port3,model:model3,goal:"Review",bindRule:{ predicate,source,box in
            RTRegionBinding(rule:predicate,source:source,anchor:box,workspace:false)?.adapter(port3)
        },emit:{ _ in },confirm:{_,_ in true})
        try await guarded.start()
        port3.showFrame(image(10,12,rgb))
        let incoming = await requests.next()!
        incoming.sendPlan(condition)
        incoming.complete()
        await until { port3.posts.count == 1 }
        port3.callbacks[0](true,port3.downTimes[0])
        port3.showFrame(image(11,12,rgb,duplicate:true))
        await until { guarded.context.candidates[0]?.result?.0.seq == 11 }
        precondition(!guarded.context.completed && guarded.context.history[1]?.effect == .changed)
        port3.showFrame(image(12,34,other))
        await until { guarded.context.completed }
        precondition(port3.posts.count == 1 && guarded.context.completionSource == "observed_present")
        let invalidGraph = #"{"steps":[{"title":"stream","operation":"click","rule":\#(rule)},{"title":"next","operation":"click"}]}"#
        precondition((try? RTToolStream.plan(id:"x",arguments:invalidGraph.replacingOccurrences(of:"advance",with:"wait"))) == nil)
        precondition((try? RTToolStream.plan(id:"x",arguments:invalidGraph.replacingOccurrences(of:rule,with:one))) == nil)
        let parsed = try RTVisualRule.parse(JSONSerialization.jsonObject(with:Data(rule.utf8)))
        var covered = image(13,-1,rgb)
        covered.captureBounds = CGRect(x:0,y:0,width:width,height:height)
        covered.windowLayers = [(9,CGRect(x:75,y:0,width:40,height:height)),(42,covered.captureBounds)]
        let hidden = RTRegionBinding(rule:parsed,source:covered,anchor:[1,1,4,4],workspace:true)!
        guard case .unobservable = hidden.detect(covered) else { fatalError("occlusion read as absence") }
        // Swap two halves of a patch, preserving area, contour and RGB means.
        func halves(_ flip:Bool) -> RTFrame {
            var data = Data(repeating:0,count:width*height*4)
            for y in 20..<44 { for x in 10..<34 {
                let p = (y*width+x)*4
                data[p + ((x < 22) == flip ? 2 : 0)] = 255
                data[p+3] = 255
            }}
            return RTFrame.fixture(seq:flip ? 16:15,shown:CACurrentMediaTime(),width:width,height:height,
                                   binding:binding,stride:width*4,pixels:data)
        }
        let detector = RTRegionBinding(rule:parsed,source:halves(false),anchor:nil,workspace:false)!
        let a = detector.detect(halves(false)).target!
        let b = detector.detect(halves(true)).target!
        precondition(a.actionKey != b.actionKey)
        let pair = try RTVisualRule.parse(JSONSerialization.jsonObject(with:Data(
            rule.replacingOccurrences(of:"{",with:"{\"equivalentPair\":true,").utf8)))
        let dual = image(7,10,rgb,duplicate:true)
        let result = RTRegionBinding(rule:pair,source:dual,anchor:nil,workspace:false)!.detect(dual)
        let point = result.target!.solve(RTCommand(op:"click",x:12,y:29))!
        precondition((10..<34).contains(point.x) && (20..<44).contains(point.y))
        // A concentric hole and island cannot be separated by a bisector.
        var pixels = Data(repeating:0,count:11*11), labels = pixels
        for y in 0...10 { for x in 0...10 where min(x,y,10-x,10-y) < 2 { pixels[y*11+x] = 1 } }
        pixels[60] = 1
        labels[60] = 1
        let mask = RTSpatialSolver.Mask(width:11,height:11,origin:.zero,scale:1,pixels:pixels,labels:labels)
        let center = CGPoint(x:5.5,y:5.5)
        let partition = RTSpatialSolver.Pair(a:.init(center:center,hasHole:true),b:.init(center:center,hasHole:false))
        let grid = RTSpatialSolver.Grid(screenWidth:11,windowOrigin:CGPoint(x:-0.5,y:-0.5),columns:11)!
        let solution = RTSpatialSolver.solve(mask,regions:partition,previous:nil,grid:grid)!
        precondition(solution.choices.map(\.area) == [72,1] && solution.choices[1].point == center)
        print("Unrelated change, explicit condition, occlusion, unreachable edges, texture and nested regions PASS")
        print("Fixture SSE -> predicates -> actual pixels -> S/L/Q -> recorded input: 3 posts, 1 request; ambiguity, movement, completion and equivalent-pair selection PASS")
    }

    static func main() async throws {
        coalescing()
        let binding = UUID()
        func scene(_ positions: [Int]) -> RTFrame {
            var data = Data(repeating:0,count:64*12)
            for x in positions {
                for y in 1...3 { data[64*y+4*x] = UInt8(y*40) }
            }
            var f = RTFrame.fixture(seq:1,shown:1,width:16,height:12,binding:binding,stride:64,pixels:data)
            f.captureBounds = CGRect(x:-80,y:0,width:8,height:6)
            f.windowLayers = [(42,CGRect(x:-80,y:0,width:5,height:6)),(43,CGRect(x:-75,y:0,width:3,height:6))]
            return f
        }
        let port = RecordedSurface()
        let visual = RTVisualBinding.make(source:scene([2]),box:[1,1,3,3],surface:port,window:42)!
        let target = visual.analyze(scene([7]),nil,.zero)!
        let point = target.solve(nil)!
        precondition(point.x == 7 && point.y == 2 && visual.validate(scene([7]),point))
        precondition(visual.analyze(scene([4,7]),nil,.zero) == nil)
        precondition(visual.analyze(scene([]),nil,.zero) == nil)
        precondition(!visual.validate(scene([12]),RTCommand(op:"click",x:12,y:2)))
        fputs("Translated visual binding, duplicates, disappearance and window fence PASS\n",stderr)
        let watchdog = Task.detached {
            try await Task.sleep(for: .seconds(10))
            fatalError("transport did not dispatch while predecessor held")
        }
        defer { watchdog.cancel() }
        #if !MIMI_PIPELINE_LOOPBACK
        try await ruleFlow()
        #endif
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
            let visualModel = RTModel(key:"fixture",environment:[:],configuration:config,
                                      toolsEnabled:true,desktop:true,workspace:true)
            let live = RTRuntime(surface:port, model:visualModel,goal:"select icon",bindVisual:{ source, box in
                RTVisualBinding.make(source:source,box:box,surface:port,window:42)
            },emit:{ _ in },confirm:{ _,_ in true })
            try await live.start()
            port.showFrame(scene([2]))
            let response = await requests.next()!
            response.visualPlan()
            await until { port.posts == [2] }
            response.complete()
            port.callbacks[0](true,port.downTimes[0])
            await until { live.context.actions.outstanding.isEmpty }
            live.stop("manual")
            print("Workspace SSE to visual plan to recorded input PASS")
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
