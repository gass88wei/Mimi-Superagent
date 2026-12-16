#if MIMI_FRAME_TESTS && MIMI_REALTIME
import Foundation
import ImageIO
import QuartzCore

@main
struct VisionBridge {
    enum Invalid: Error { case input }

    static func main() async {
        guard #available(macOS 14, *) else { exit(2) }
        do { try await run() } catch { exit(1) }
    }

    @available(macOS 14, *)
    static func frame(_ line: String, _ seq: Int, _ binding: UUID) throws -> RTFrame {
        let prefix = "data:image/png;base64,"
        guard line.utf8.count <= 1048576, line.hasPrefix(prefix),
              let data = Data(base64Encoded: String(line.dropFirst(prefix.count))),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == "public.png",
              CGImageSourceGetCount(source) == 1,
              CGImageSourceGetStatus(source) == .statusComplete,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              image.width == 640, image.height == 640 else { throw Invalid.input }
        var pixels = Data(count: 640 * 640 * 4)
        try pixels.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
            guard let context = CGContext(data: buffer.baseAddress, width: 640, height: 640,
                bitsPerComponent: 8, bytesPerRow: 2560, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)
            else { throw Invalid.input }
            context.draw(image, in: CGRect(x: 0, y: 0, width: 640, height: 640))
        }
        return .fixture(seq: seq, shown: CACurrentMediaTime(), width: 640, height: 640,
                        binding: binding, stride: 2560, pixels: pixels)
    }

    @available(macOS 14, *)
    static func run() async throws {
        if CommandLine.arguments == [CommandLine.arguments[0], "--check-png"] {
            guard let line = readLine() else { throw Invalid.input }
            let input = try frame(line, 1, UUID())
            try FileHandle.standardOutput.write(contentsOf: input.png())
            return
        }
        guard CommandLine.arguments.count == 1, let key = readLine(), (1...512).contains(key.utf8.count),
              key.utf8.allSatisfy({ (33...126).contains($0) }) else { throw Invalid.input }
        let model = RTModel(key: key)
        defer { model.cancel() }
        let binding = UUID()
        let goal = "Click the center of the single bright blue square on this 16 by 16 grid. Output a click in image pixel coordinates."
        for seq in 1...160 {
            guard let line = readLine() else { return }
            let start = CACurrentMediaTime()
            let input = try frame(line, seq, binding)
            let decoded = CACurrentMediaTime()
            // No posting acknowledgement on this socket. Never infer a click from a decision.
            let result = try await model.decide(goal: goal, frame: input, requestID: seq, lastClick: [])
            var phases = ["png_decode": (decoded - start) * 1000]
            for name in ["encode", "upload", "ttft", "model", "decode"] {
                if let value = result.timings[name + "_ms"], value.isFinite, value >= 0 {
                    phases[name] = value
                }
            }
            var telemetry = try JSONEncoder().encode(phases)
            telemetry.append(10)
            try FileHandle.standardError.write(contentsOf: telemetry)
            var action: [String: Any] = ["op": result.op]
            switch result.op {
            case "click":
                guard (0..<640).contains(result.x), (0..<640).contains(result.y) else { throw Invalid.input }
                action["x"] = result.x
                action["y"] = result.y
            case "stop", "done": break
            default: throw Invalid.input
            }
            var response = try JSONSerialization.data(withJSONObject: action)
            response.append(10)
            try FileHandle.standardOutput.write(contentsOf: response)
        }
    }
}
#endif
