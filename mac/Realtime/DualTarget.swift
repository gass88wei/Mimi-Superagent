#if MIMI_REALTIME
import CoreGraphics
import Foundation
import QuartzCore

/// Pixel adapter for the isolated blue two-lobe exercise. No scorer data.
@available(macOS 14, *)
struct RTDualTarget {
    let grid: RTSpatialSolver.Grid
    let rect: CGRect

    init?(pid: Int32, windowID: UInt32) {
        guard let row = (CGWindowListCopyWindowInfo(.optionIncludingWindow, windowID) as? [[String:Any]])?.first,
              row[kCGWindowOwnerPID as String] as? Int32 == pid,
              let bounds = row[kCGWindowBounds as String] as? NSDictionary,
              let box = CGRect(dictionaryRepresentation:bounds),
              box.width == 640, box.height == 640,
              CGDisplayBounds(CGMainDisplayID()).contains(box) else { return nil }
        self.init(rect:box, width:CGDisplayBounds(CGMainDisplayID()).width)
    }

    init?(rect: CGRect, width: Double) {
        guard let grid = RTSpatialSolver.Grid(screenWidth:width,windowOrigin:rect.origin) else { return nil }
        self.grid = grid
        self.rect = rect
    }

    func resolve(_ frame: RTFrame, previous: CGPoint?) -> [String: Double]? {
        let start = CACurrentMediaTime()
        let scale = CGFloat(frame.width)/rect.width
        guard scale > 0, CGFloat(frame.height)/rect.height == scale else { return nil }
        let w = frame.width, h = frame.height
        var left=w, right=0, top=h, bottom=0
        var points = [Int]()
        frame.withBGRA { data, stride in
            for y in 0..<h {
                let row = y*stride
                for x in 0..<w {
                    let p = row+4*x
                    guard data[p]>205, data[p+1]>110, data[p+2]<155 else { continue }
                    points.append(y*w+x)
                    left = min(left,x); right = max(right,x)
                    top = min(top,y); bottom = max(bottom,y)
                }
            }
        }
        guard !points.isEmpty, left>0, right<w-1, top>0, bottom<h-1 else { return nil }
        let sw = right-left+3, sh = bottom-top+3
        var bytes=[UInt8](repeating:0,count:sw*sh)
        let f = points.map { i -> CGPoint in
            let x=i%w, y=i/w
            bytes[(y-top+1)*sw+x-left+1]=1
            return CGPoint(x:(CGFloat(x)+0.5)/scale, y:(CGFloat(y)+0.5)/scale)
        }
        let mask=RTSpatialSolver.Mask(width:sw,height:sh,origin:CGPoint(x:CGFloat(left-1)/scale,
            y:CGFloat(top-1)/scale),scale:scale,pixels:Data(bytes))
        // The blue component must be unique. Find enclosed background islands
        // by removing the exterior, without treating the bridge as a boundary.
        func fill(_ seed:Int, _ value:UInt8, _ diagonal:Bool) -> [Int] {
            var q=[seed], k=0
            bytes[seed]=2
            while k<q.count {
                let p=q[k], x=p%sw, y=p/sw
                for v in max(0,y-1)...min(sh-1,y+1) {
                    for u in max(0,x-1)...min(sw-1,x+1) where diagonal || x==u || y==v {
                        let i=v*sw+u
                        if bytes[i]==value { bytes[i]=2; q.append(i) }
                    }
                }
                k+=1
            }
            return q
        }
        guard let seed=bytes.firstIndex(of:1), fill(seed,1,true).count == points.count else { return nil }
        _ = fill(0,0,false)
        // Initialize the two spatial clusters on the principal axis, then
        // update the Voronoi partition until the assignment stops changing.
        let n=Double(f.count)
        var cx=0.0, cy=0.0, xx=0.0, xy=0.0, yy=0.0
        for p in f {
            cx+=p.x; cy+=p.y; xx+=p.x*p.x; xy+=p.x*p.y; yy+=p.y*p.y
        }
        cx/=n; cy/=n
        let angle=atan2(2*(xy/n-cx*cy),xx/n-cx*cx-yy/n+cy*cy)/2
        var a=CGPoint(x:cx-cos(angle),y:cy-sin(angle))
        var b=CGPoint(x:cx+cos(angle),y:cy+sin(angle))
        func side(_ p: CGPoint) -> Int {
            let dx=p.x-(a.x+b.x)/2, dy=p.y-(a.y+b.y)/2
            return dx*(b.x-a.x)+dy*(b.y-a.y) >= 0 ? 1 : 0
        }
        while true {
            var ax=0.0, ay=0.0, cnt=0.0
            for p in f where side(p)==0 { ax+=p.x; ay+=p.y; cnt+=1 }
            guard cnt>0 && cnt<n else { return nil }
            let aa=CGPoint(x:ax/cnt,y:ay/cnt)
            let bb=CGPoint(x:(cx*n-ax)/(n-cnt),y:(cy*n-ay)/(n-cnt))
            if aa==a && bb==b { break }
            a=aa; b=bb
        }
        var holes=[false,false]
        for i in bytes.indices where bytes[i]==0 {
            let island=fill(i,0,false)
            var owner:Int?
            for j in island {
                let point=CGPoint(x:mask.origin.x+(Double(j%sw)+0.5)/scale,
                                  y:mask.origin.y+(Double(j/sw)+0.5)/scale)
                let k=side(point)
                if let prior=owner, prior != k { owner=nil; break }
                owner=k
            }
            if let k=owner { holes[k]=true }
        }
        let pair=RTSpatialSolver.Pair(a:.init(center:a,hasHole:holes[0]), b:.init(center:b,hasHole:holes[1]))
        let split=CACurrentMediaTime()
        guard let s=RTSpatialSolver.solve(mask,regions:pair,previous:previous,grid:grid) else { return nil }
        return ["slq_x":s.point.x,"slq_y":s.point.y,"slq_ox":rect.minX,"slq_oy":rect.minY,
                "slq_side":Double(s.selected),"slq_columns":Double(grid.columns),
                "slq_a":s.choices[0].score,"slq_b":s.choices[1].score,
                "slq_history":previous == nil ? 0:1, "slq_holes":Double(holes.filter{$0}.count),
                "slq_extract_ms":(split-start)*1000,"slq_solve_ms":(CACurrentMediaTime()-split)*1000]
    }
}
#endif
