import Foundation
import CoreGraphics

/// S → L → Q for an already identified, segmented target. No model, image
/// recognition or event posting here. All points are local to the target window.
enum RTSpatialSolver {
    struct Region {
        let center: CGPoint
        let hasHole: Bool
    }

    struct Pair {
        let a: Region
        let b: Region
    }

    struct Grid {
        let screenWidth: Double
        let columns: Int
        let windowOrigin: CGPoint

        init?(screenWidth: Double, windowOrigin: CGPoint, columns: Int? = nil) {
            guard screenWidth.isFinite, screenWidth > 0, windowOrigin.valid else { return nil }
            guard let n = columns else { return nil }
            guard n > 0, screenWidth / Double(n) > 0 else { return nil }
            self.screenWidth = screenWidth
            self.columns = n
            self.windowOrigin = windowOrigin
        }

        func project(_ p: CGPoint) -> CGPoint {
            let step = screenWidth / Double(columns)
            func axis(_ v: Double, _ origin: Double) -> Double {
                (floor((v + origin) / step + 0.5 + 1e-10) * step) - origin
            }
            return CGPoint(x: axis(p.x, windowOrigin.x), y: axis(p.y, windowOrigin.y))
        }
    }

    struct Mask {
        let width, height: Int
        let origin: CGPoint   // top left of this crop in the window
        let scale: Double     // mask pixels per point
        let pixels: Data      // row major, one byte per pixel, zero = background
        var labels: Data? = nil // optional component membership, 0 or 1, on foreground pixels

        func contains(_ p: CGPoint) -> Bool {
            let x = (p.x - origin.x) * scale, y = (p.y - origin.y) * scale
            guard x >= 0, y >= 0, x < Double(width), y < Double(height) else { return false }
            return pixels[pixels.startIndex + Int(y) * width + Int(x)] != 0
        }
    }

    struct Choice {
        let region: Int       // 0 = A, 1 = B
        let point: CGPoint
        let unquantized: CGPoint
        let area, euclideanDepth, chessboardDepth: Double
        let score: Double
    }

    struct Solution {
        let choices: [Choice]
        let selected: Int
        var point: CGPoint { choices[selected].point }
    }

    /// Distances are measured against the full silhouette. Dividing it into
    /// lobes must not create a fictitious background edge through the bridge.
    static func solve(_ mask: Mask, regions: Pair?, previous: CGPoint?, grid: Grid) -> Solution? {
        let w = mask.width, h = mask.height, scale = mask.scale
        guard w > 0, h > 0, w <= Int.max / h, w*h == mask.pixels.count,
              mask.origin.valid, scale.isFinite, scale > 0, previous?.valid != false else { return nil }
        let centers = regions.map { [$0.a, $0.b] } ?? []
        let count = regions == nil ? 1 : 2
        let a = regions?.a.center ?? .zero, b = regions?.b.center ?? .zero
        let dx = b.x - a.x, dy = b.y - a.y
        let separation = hypot(dx,dy)
        let sep = separation == 0 && mask.labels != nil ? Double(max(w,h))/scale : separation
        if let labels = mask.labels {
            guard regions != nil, labels.count == w*h, labels.allSatisfy({ $0 < 2 }) else { return nil }
        }
        guard regions == nil || (sep > 0 && sep.isFinite) else { return nil }
        func side(_ point: CGPoint) -> Int {
            if regions == nil { return 0 }
            if let labels = mask.labels {
                let x = Int((point.x-mask.origin.x)*scale)
                let y = Int((point.y-mask.origin.y)*scale)
                return Int(labels[labels.startIndex+y*w+x])
            }
            return (point.x - (a.x+b.x)/2)*dx + (point.y - (a.y+b.y)/2)*dy >= 0 ? 1 : 0
        }
        func local(_ x: Int, _ y: Int) -> CGPoint {
            CGPoint(x: mask.origin.x + (Double(x)+0.5)/scale, y: mask.origin.y + (Double(y)+0.5)/scale)
        }
        var area = [0,0], depth = [0.0,0.0], best = [0,0], offset = [0,0]
        var tie = [Double.infinity,Double.infinity]
        var left = w, right = -1, top = h, bottom = -1
        var chess = [Int](repeating:0,count:w*h)
        var squared = [Double](repeating:0,count:w*h)
        let bytes = [UInt8](mask.pixels)
        // Implicit background just outside the crop. Compute exact horizontal
        // distances and the first half of an eight-neighbour distance transform.
        for y in 0..<h {
            var run = 0
            for x in 0..<w {
                let i = y*w+x
                guard bytes[i] != 0 else { run = 0; continue }
                run += 1
                left = min(left,x); right = max(right,x); top = min(top,y); bottom = y
                squared[i] = Double(run)*Double(run)
                chess[i] = (x == 0 || x+1 == w || y == 0) ? 1 :
                    1 + min(chess[i-1],chess[i-w-1],chess[i-w],chess[i-w+1])
            }
            run = 0
            for x in (0..<w).reversed() {
                let i = y*w+x
                if bytes[i] == 0 { run = 0; continue }
                run += 1
                squared[i] = min(squared[i],Double(run)*Double(run))
            }
        }
        guard right >= left else { return nil }
        verticalEDT(&squared,w,h)
        let midX = (Double(left)+Double(right))/2, midY = (Double(top)+Double(bottom))/2
        for y in (top...bottom).reversed() {
            for x in (left...right).reversed() {
                let i = y*w+x
                guard bytes[i] != 0 else { continue }
                if y+1 == h { chess[i] = 1 }
                else if x > 0 && x+1 < w {
                    chess[i] = min(chess[i], 1 + min(chess[i+1],chess[i+w-1],chess[i+w],chess[i+w+1]))
                }
                let k = side(local(x,y))
                area[k] += 1
                depth[k] = max(depth[k],squared[i])
                let vx = Double(x)-midX, vy = Double(y)-midY
                let t = vx*vx + vy*vy
                // F05: nearest full box center, then earliest row-major index.
                if chess[i] > best[k] || (chess[i] == best[k] && t <= tie[k]) {
                    best[k] = chess[i]; tie[k] = t; offset[k] = i
                }
            }
        }
        var choices = [Choice]()
        for k in 0..<count {
            guard area[k] > 0, depth[k] > 0 else { return nil }
            let size = Double(area[k])/(scale*scale)
            let distance = sqrt(depth[k])/scale
            var score = 0.0
            if regions != nil {
                let r = centers[k]
                let c = previous.map { hypot($0.x-r.center.x,$0.y-r.center.y)/sep } ?? 0
                score = 6.940*log(size) + 8.832*log(distance) - (r.hasHole ? 0.323 : 0)
                      - 1.797*r.center.x/sep - 1.464*r.center.y/sep - 1.082*c
            }
            guard score.isFinite else { return nil }
            let p = local(offset[k]%w,offset[k]/w)
            choices.append(Choice(region:k, point:grid.project(p), unquantized:p, area:size,
                                  euclideanDepth:distance, chessboardDepth:Double(best[k])/scale, score:score))
        }
        let k = count == 2 && choices[1].score > choices[0].score ? 1 : 0
        guard mask.contains(choices[k].point), side(choices[k].point) == k else { return nil }
        return Solution(choices:choices,selected:k)
    }

    // Lower envelope of squared distances along each column, including
    // virtual background rows at -1 and h. Linear in the number of pixels.
    private static func verticalEDT(_ dist: inout [Double], _ w: Int, _ h: Int) {
        var values = [Double](repeating:0,count:h+2)
        var centers = [Int](repeating:0,count:h+2)
        var cuts = [Double](repeating:-.infinity,count:h+2)
        for x in 0..<w {
            for y in 0..<h { values[y+1] = dist[y*w+x] }
            var last = 0
            for q in 1...h+1 {
                var split: Double
                repeat {
                    let p = centers[last]
                    split = (values[q]-values[p])/Double(2*(q-p)) + Double(q+p)/2
                    if split > cuts[last] { break }
                    last -= 1
                } while true
                last += 1; centers[last] = q; cuts[last] = split
            }
            var j = 0
            for y in 1...h {
                while j < last && cuts[j+1] < Double(y) { j += 1 }
                let d = Double(y-centers[j])
                dist[(y-1)*w+x] = d*d + values[centers[j]]
            }
        }
    }
}

private extension CGPoint {
    var valid: Bool { x.isFinite && y.isFinite }
}
