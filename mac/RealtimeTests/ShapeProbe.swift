// Run on the BGRA fixtures created by tools/realtime/visual/shapes.py.
// An ordinary Responses request with no control surface, history, or tool execution.
import Foundation
import QuartzCore

@available(macOS 14, *)
@main struct ShapeProbe {
    static func main() async throws {
        let args = CommandLine.arguments
        guard args.count == 2 || (args.count == 3 && args[2] == "--live") else { exit(2) }
        let live = args.count == 3
        let dir = URL(fileURLWithPath:args[1])
        let key = live ? (readLine() ?? "") : "fixture"
        guard !key.isEmpty else { exit(2) }
        let model = RTModel(key:key, environment:[:], toolsEnabled:true, effort:.none)
        defer { model.cancel() }
        let goal = "Make exactly one click well inside the bright blue shape. Avoid the dark background and any holes. Use only the click function."
        let request = try model.makeRequest(goal:goal, width:640, height:640, base64:"AQ==")
        let body = try JSONSerialization.jsonObject(with:request.httpBody!) as! [String:Any]
        precondition((body["reasoning"] as? [String:String])?["effort"] == "none")
        let binding = UUID()
        for i in 1...42 {
            let data = try Data(contentsOf: dir.appendingPathComponent(String(i)+".bgra"))
            guard data.count == 640*640*4 else { exit(2) }
            let frame = RTFrame.fixture(seq:i, shown:CACurrentMediaTime(), width:640,
                height:640, binding:binding, stride:2560, pixels:data)
            if !live { continue }
            var row:[String:Any] = ["case":i]
            do {
                let r = try await model.decide(goal:goal, frame:frame, requestID:i, deliver:{ _ in })
                row["calls"] = r.commands.count
                if let c = r.commands.first, r.commands.count == 1, c.op == "click" {
                    row["x"] = c.x
                    row["y"] = c.y
                }
                let t = r.timings
                if let at = t["first_action_ready"], let start = t["request"] {
                    row["ready_ms"] = ((at-start)*1e6).rounded()/1000
                }
                row["reasoning_tokens"] = t["reasoning_tokens"]
                row["model_mismatch"] = t["model_mismatch"]
            } catch {
                row["error"] = model.stopReason(error)
            }
            FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject:row,options:[.sortedKeys])+Data([10]))
            if row["error"] as? String == "provider_failed" { exit(1) }
        }
        if !live { print("42 frames, none, offline") }
    }
}
