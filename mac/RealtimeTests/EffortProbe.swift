// Synthetic input only. No control surface, screenshots, clipboard, or OS events.
// Use --live and one key on stdin for the paid run. Default mode is offline.
import Foundation
import QuartzCore

@available(macOS 14, *)
@main struct EffortProbe {
    static let goal = "Click the center of the bright blue square whenever it changes position. Only click inside the task window. The host handles timing."
    static let orders = [[0,1,2], [1,2,0], [2,0,1], [2,1,0], [0,2,1], [1,0,2]]
    static func main() async throws {
        let live = CommandLine.arguments.dropFirst() == ["--live"]
        let key = live ? (readLine() ?? "") : "fixture"
        guard !key.isEmpty else { exit(2) }
        let modes = RTModel.Effort.allCases
        let models = modes.map { RTModel(key:key, environment:[:], toolsEnabled:true, gridOnly:true, effort:$0) }
        defer { for m in models { m.cancel() } }
        let binding = UUID()
        var seed: UInt64 = 5197396089148017326
        func sample(_ n: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int(seed >> 32) % n
        }
        // Include the two former failure positions. All three arms see identical bytes.
        let cells = [71,40,229,203,94,216,113]
        let sizes = [4,8,16,32,4,8,16,32,4,8,16,32]
        for i in 0...18 {
            let grid = i < cells.count
            let edge = grid ? 40 : sizes[i-7]
            let left = grid ? cells[i]%16*40 : 8+sample(625-edge)
            let top = grid ? cells[i]/16*40 : 8+sample(625-edge)
            var pixels = [UInt32](repeating:0xff1a1f2b, count:640*640)
            if grid {
                for y in 0..<640 {
                    for x in 0..<640 where x%40 == 0 || y%40 == 0 { pixels[y*640+x] = 0xff6e829c }
                }
            }
            for y in top..<top+edge {
                for x in left..<left+edge { pixels[y*640+x] = 0xff529efA }
            }
            let frame = RTFrame.fixture(seq:i+1, shown:CACurrentMediaTime(), width:640, height:640,
                binding:binding, stride:2560, pixels:pixels.withUnsafeBytes { Data($0) })
            var reference: NSDictionary?
            for j in orders[(i+5)%6] {
                let m = models[j]
                let request = try m.makeRequest(goal:goal, width:640, height:640, base64:"AQ==")
                var obj = try JSONSerialization.jsonObject(with:request.httpBody!) as! [String:Any]
                let effort = modes[j].rawValue
                precondition((obj.removeValue(forKey:"reasoning") as? [String:String])?["effort"] == effort)
                if let reference { precondition(reference.isEqual(to:obj)) } else { reference = obj as NSDictionary }
                if !live { continue }
                var row: [String:Any] = ["case":i, "effort":effort, "edge":edge, "cx":left+edge/2, "cy":top+edge/2, "hit":false]
                do {
                    let result = try await m.decide(goal:goal, frame:frame, requestID:i+1, deliver:{ _ in })
                    let t = result.timings
                    let start = t["request"]!
                    for name in ["first_token","reasoning_start","arguments_start","first_action_ready","completed_at","parsed"] {
                        if let value = t[name] { row[name+"_ms"] = (value-start)*1000 }
                    }
                    for name in ["prompt_tokens","prompt_cache_hit_tokens","completion_tokens","reasoning_tokens","model_mismatch","image_bytes"] {
                        row[name] = t[name]
                    }
                    row["calls"] = result.commands.count
                    if result.commands.count == 1, let click = result.commands.first, click.op == "click" {
                        row["x"] = click.x
                        row["y"] = click.y
                        row["hit"] = (left..<left+edge).contains(click.x) && (top..<top+edge).contains(click.y)
                    }
                } catch {
                    row["error"] = m.stopReason(error)
                }
                FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject:row, options:[.sortedKeys])+Data([10]))
                if row["error"] != nil { exit(1) }
            }
        }
        if !live { print("57 matched request bodies verified, no network") }
    }
}
