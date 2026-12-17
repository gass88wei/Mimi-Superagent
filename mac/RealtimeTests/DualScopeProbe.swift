import CoreGraphics
import Foundation

@available(macOS 14, *)
@main struct Scope {
    static func main() {
        let adapter = RTDualTarget(rect: CGRect(x: 1184, y: 526, width: 640, height: 640), width: 3008)!
            .adapter
        let size = 640
        for mode in ["blue", "green", "distractor", "overlap"] {
            var detected = 0
            var solved = 0
            var triggered = 0
            for k in 0..<24 {
                let x = 110 + (k * 137) % 410
                let y = 90 + (k * 107) % 440
                let fg: UInt32 = mode == "green" ? 0xff33_dd55 : 0xff52_9efa
                var buf = [UInt32](repeating: 0xff1a_1f2b, count: size * size)
                for i in -28...28 {
                    for j in -80...80 {
                        if (abs(j) - 52) * (abs(j) - 52) + i * i <= 784 || (abs(i) <= 5 && abs(j) < 52) {
                            buf[(y + i) * size + x + j] = fg
                        }
                    }
                }
                let id = UUID()
                func observe(_ seq: Int, _ old: RTVisualTarget?) -> RTVisualTarget? {
                    let f = RTFrame.fixture(
                        seq: seq, shown: Double(seq), width: size, height: size, binding: id,
                        stride: size * 4,
                        pixels: buf.withUnsafeBytes { Data($0) })
                    return adapter.analyze(f, old, CGRect(x: 0, y: 0, width: size, height: size))
                }
                if mode == "distractor" {
                    for i in 5...16 { for j in 5...16 { buf[i * size + j] = fg } }
                }
                let old = mode == "overlap" ? observe(1, nil) : nil
                if mode == "overlap" {
                    buf.insert(0xff1a_1f2b, at: 0)
                    buf.removeLast()
                }
                guard let target = observe(2, old) else { continue }
                detected += 1
                guard let action = target.solve(nil), buf[action.y * size + action.x] == fg else { continue }
                solved += 1
                if target.actionKey != old?.actionKey { triggered += 1 }
            }
            print(mode, detected, solved, triggered)
        }
    }
}
