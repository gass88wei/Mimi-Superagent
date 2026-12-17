#if MIMI_REALTIME
    import CoreGraphics
    import Foundation
    import QuartzCore

    /// Pixel adapter for the isolated blue two-lobe exercise. No scorer data.
    @available(macOS 14, *)
    struct RTDualTarget: Sendable {
        let screenWidth: Double
        let rect: CGRect

        init?(pid: Int32, windowID: UInt32) {
            guard
                let row =
                    (CGWindowListCopyWindowInfo(.optionIncludingWindow, windowID) as? [[String: Any]])?.first,
                row[kCGWindowOwnerPID as String] as? Int32 == pid,
                let bounds = row[kCGWindowBounds as String] as? NSDictionary,
                let box = CGRect(dictionaryRepresentation: bounds),
                box.width > 0, box.height > 0,
                CGDisplayBounds(CGMainDisplayID()).contains(box)
            else { return nil }
            self.init(rect: box, width: CGDisplayBounds(CGMainDisplayID()).width)
        }

        init?(rect: CGRect, width: Double) {
            guard width.isFinite, width > 0, rect.width > 0, rect.height > 0 else { return nil }
            self.screenWidth = width
            self.rect = rect
        }

        var adapter: RTVisualAdapter {
            RTVisualAdapter(
                id: "dual", description: "the connected bright blue shape in the authorized window"
            ) {
                frame, previous, dirty in
                analyze(frame, previous: previous, dirty: dirty)
            }
        }

        private func analyze(_ frame: RTFrame, previous: RTVisualTarget?, dirty: CGRect)
            -> RTVisualTarget?
        {
            let start = CACurrentMediaTime()
            let area = frame.captureBounds.isNull ? rect : frame.captureBounds
            let scale = CGFloat(frame.width) / area.width
            let screen = frame.displayBounds
            let width = screen.isNull ? screenWidth : screen.width
            // Use the measured regular grid when known. On an uncalibrated
            // screen the adapter can use the actual capture pixel pitch.
            guard scale > 0, CGFloat(frame.height) / area.height == scale,
                screen.isNull || screen.contains(area),
                let columns = Int(exactly: (width * scale).rounded()),
                let projection = RTSpatialSolver.Grid(screenWidth: width, windowOrigin: area.origin)
                    ?? RTSpatialSolver.Grid(screenWidth: width, windowOrigin: area.origin, columns: columns)
            else { return nil }
            let w = frame.width
            let h = frame.height
            var left = w
            var right = 0
            var top = h
            var bottom = 0
            var points = [Int]()
            // Only inspect new pixels. Carry known foreground outside the dirty
            // region, including across unrelated UI updates and sparse changes.
            func add(_ x: Int, _ y: Int) {
                points.append(y * w + x)
                left = min(left, x)
                right = max(right, x)
                top = min(top, y)
                bottom = max(bottom, y)
            }
            let full = CGRect(x: 0, y: 0, width: w, height: h)
            let changed = previous == nil ? full : dirty.integral.intersection(full)
            guard !changed.isEmpty else { return previous }
            let x0 = Int(changed.minX)
            let x1 = Int(changed.maxX)
            let y0 = Int(changed.minY)
            let y1 = Int(changed.maxY)
            if let previous {
                let box = previous.bounds
                let stride = Int(box.width) + 2
                for y in Int(box.minY)..<Int(box.maxY) {
                    for x in Int(box.minX)..<Int(box.maxX) where x < x0 || x >= x1 || y < y0 || y >= y1 {
                        if previous.signature[(y - Int(box.minY) + 1) * stride + x - Int(box.minX) + 1] != 0 {
                            add(x, y)
                        }
                    }
                }
            }
            frame.withBGRA { data, stride in
                for y in y0..<y1 {
                    let row = y * stride
                    for x in x0..<x1 {
                        let p = row + 4 * x
                        guard data[p] > 205, data[p + 1] > 110, data[p + 2] < 155 else { continue }
                        add(x, y)
                    }
                }
            }
            guard !points.isEmpty, left > 0, right < w - 1, top > 0, bottom < h - 1 else { return nil }
            let sw = right - left + 3
            let sh = bottom - top + 3
            var bytes = [UInt8](repeating: 0, count: sw * sh)
            let f = points.map { i -> CGPoint in
                let x = i % w
                let y = i / w
                bytes[(y - top + 1) * sw + x - left + 1] = 1
                return CGPoint(x: (CGFloat(x) + 0.5) / scale, y: (CGFloat(y) + 0.5) / scale)
            }
            let mask = RTSpatialSolver.Mask(
                width: sw, height: sh,
                origin: CGPoint(
                    x: CGFloat(left - 1) / scale,
                    y: CGFloat(top - 1) / scale), scale: scale, pixels: Data(bytes))
            let box = CGRect(x: left, y: top, width: sw - 2, height: sh - 2)
            if previous?.bounds == box && previous?.signature == mask.pixels { return previous }
            // The blue component must be unique. Find enclosed background islands
            // by removing the exterior, without treating the bridge as a boundary.
            func fill(_ seed: Int, _ value: UInt8, _ diagonal: Bool) -> [Int] {
                var q = [seed]
                var k = 0
                bytes[seed] = 2
                while k < q.count {
                    let p = q[k]
                    let x = p % sw
                    let y = p / sw
                    for v in max(0, y - 1)...min(sh - 1, y + 1) {
                        for u in max(0, x - 1)...min(sw - 1, x + 1) where diagonal || x == u || y == v {
                            let i = v * sw + u
                            if bytes[i] == value {
                                bytes[i] = 2
                                q.append(i)
                            }
                        }
                    }
                    k += 1
                }
                return q
            }
            guard let seed = bytes.firstIndex(of: 1), fill(seed, 1, true).count == points.count else {
                return nil
            }
            _ = fill(0, 0, false)
            // Initialize the two spatial clusters on the principal axis, then
            // update the Voronoi partition until the assignment stops changing.
            let n = Double(f.count)
            var cx = 0.0
            var cy = 0.0
            var xx = 0.0
            var xy = 0.0
            var yy = 0.0
            for p in f {
                cx += p.x
                cy += p.y
                xx += p.x * p.x
                xy += p.x * p.y
                yy += p.y * p.y
            }
            cx /= n
            cy /= n
            let angle = atan2(2 * (xy / n - cx * cy), xx / n - cx * cx - yy / n + cy * cy) / 2
            var a = CGPoint(x: cx - cos(angle), y: cy - sin(angle))
            var b = CGPoint(x: cx + cos(angle), y: cy + sin(angle))
            func side(_ p: CGPoint) -> Int {
                let dx = p.x - (a.x + b.x) / 2
                let dy = p.y - (a.y + b.y) / 2
                return dx * (b.x - a.x) + dy * (b.y - a.y) >= 0 ? 1 : 0
            }
            while true {
                var ax = 0.0
                var ay = 0.0
                var cnt = 0.0
                for p in f where side(p) == 0 {
                    ax += p.x
                    ay += p.y
                    cnt += 1
                }
                guard cnt > 0 && cnt < n else { return nil }
                let aa = CGPoint(x: ax / cnt, y: ay / cnt)
                let bb = CGPoint(x: (cx * n - ax) / (n - cnt), y: (cy * n - ay) / (n - cnt))
                if aa == a && bb == b { break }
                a = aa
                b = bb
            }
            var holes = [false, false]
            for i in bytes.indices where bytes[i] == 0 {
                let island = fill(i, 0, false)
                var owner: Int?
                for j in island {
                    let point = CGPoint(
                        x: mask.origin.x + (Double(j % sw) + 0.5) / scale,
                        y: mask.origin.y + (Double(j / sw) + 0.5) / scale)
                    let k = side(point)
                    if let prior = owner, prior != k {
                        owner = nil
                        break
                    }
                    owner = k
                }
                if let k = owner { holes[k] = true }
            }
            let pair = RTSpatialSolver.Pair(
                a: .init(center: a, hasHole: holes[0]), b: .init(center: b, hasHole: holes[1]))
            let extraction = (CACurrentMediaTime() - start) * 1000
            // A moving/animating instance is not a request for another click.
            // For this adapter the old and new foreground must be disjoint.
            var key = Data(UUID().uuidString.utf8)
            if let previous {
                let b = previous.bounds
                if points.contains(where: { i in
                    let x = i % w
                    let y = i / w
                    return b.contains(CGPoint(x: x, y: y))
                        && previous.signature[
                            (y - Int(b.minY) + 1) * (Int(b.width) + 2) + x - Int(b.minX) + 1]
                            != 0
                }) {
                    key = previous.actionKey
                }
            }
            return RTVisualTarget(id: "dual", bounds: box, signature: mask.pixels, actionKey: key) {
                prior in
                let split = CACurrentMediaTime()
                let previous = prior?.spatial.flatMap { fields -> CGPoint? in
                    guard let x = fields["slq_x"], let y = fields["slq_y"] else { return nil }
                    return CGPoint(x: x, y: y)
                }
                guard
                    let s = RTSpatialSolver.solve(mask, regions: pair, previous: previous, grid: projection)
                else { return nil }
                var command = RTCommand(op: "click", x: Int(s.point.x * scale), y: Int(s.point.y * scale))
                command.spatial = [
                    "slq_x": s.point.x, "slq_y": s.point.y, "slq_ox": area.minX, "slq_oy": area.minY,
                    "slq_side": Double(s.selected), "slq_columns": Double(projection.columns),
                    "slq_a": s.choices[0].score, "slq_b": s.choices[1].score,
                    "slq_history": previous == nil ? 0 : 1,
                    "slq_holes": Double(pair.a.hasHole ? 1 : 0) + Double(pair.b.hasHole ? 1 : 0),
                    "slq_extract_ms": extraction, "slq_solve_ms": (CACurrentMediaTime() - split) * 1000,
                ]
                return command
            }
        }
    }
#endif
