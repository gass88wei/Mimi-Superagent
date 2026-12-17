#if MIMI_REALTIME
import Foundation

/// Pixel exemplars come only from the image that produced this plan. Search
/// translations, rejecting nonunique matches. Flat patches need a visible boundary.
@available(macOS 14, *)
enum RTVisualBinding {
    static func make(source: RTFrame, box: [Int], surface: any RTInputSurface,
                     window: UInt32?) -> RTVisualAdapter? {
        guard box.count == 4, box[0] >= 0, box[1] >= 0, box[2] < source.width,
              box[3] < source.height, box[2] > box[0], box[3] > box[1] else { return nil }
        let width = box[2]-box[0]+1, height = box[3]-box[1]+1
        let id = UUID().uuidString
        return RTVisualAdapter(id:id, description:"visual region", window:window,
            validate: { [weak surface] frame, action in
                guard let surface else { return false }
                guard let window else { return !surface.desktop }
                return frame.windowAt(x:action.x,y:action.y) == window && surface.clickScope(RTCommand(op:"click",x:action.x,y:action.y),source:frame) == window
            }) { frame, _, _ in
                guard frame.sameGeometry(as:source) else { return nil }
                var found: CGPoint?
                source.withBGRA { original, row in
                    var ref = original.baseAddress!.advanced(by:box[1]*row + box[0]*4)
                    var w = width, h = height
                    var anchor: (Int,Int)?
                    outer: for y in 0..<h {
                        for x in 0..<w where memcmp(ref,ref.advanced(by:y*row+x*4),3) != 0 {
                            anchor = (x,y)
                            break outer
                        }
                    }
                    if anchor == nil {
                        guard box[0] > 0, box[1] > 0, box[2]+1 < source.width, box[3]+1 < source.height else { return }
                        ref = ref.advanced(by:-row-4)
                        w += 2
                        h += 2
                        // The border must actually distinguish the patch.
                        outer: for y in 0..<h {
                            for x in 0..<w where memcmp(ref,ref.advanced(by:y*row+x*4),3) != 0 {
                                anchor = (x,y)
                                break outer
                            }
                        }
                    }
                    guard let (ax,ay) = anchor else { return }
                    let inset = w == width ? 0 : 1
                    frame.withBGRA { pixels, stride in
                        let mark = ref.advanced(by:ay*row+ax*4)
                        let offset = ay*stride+ax*4
                        for y in 0...(frame.height-h) {
                            let line = pixels.baseAddress!.advanced(by:y*stride)
                            for x in 0...(frame.width-w) {
                                let p = line.advanced(by:x*4)
                                guard memcmp(p,ref,3) == 0, memcmp(p.advanced(by:offset),mark,3) == 0 else { continue }
                                var equal = true
                                for r in 0..<h where memcmp(p.advanced(by:r*stride),ref.advanced(by:r*row),w*4) != 0 {
                                    equal = false
                                    break
                                }
                                guard equal else { continue }
                                if found != nil { found = nil; return }
                                found = CGPoint(x:x+inset,y:y+inset)
                            }
                        }
                    }
                }
                guard let origin = found else { return nil }
                let bounds = CGRect(origin:origin,size:CGSize(width:width,height:height))
                let key = Data(id.utf8)
                return RTVisualTarget(id:id,bounds:bounds,signature:key,actionKey:key) { _ in
                    RTCommand(op:"click",x:Int(bounds.midX),y:Int(bounds.midY))
                }
            }
    }
}
#endif
