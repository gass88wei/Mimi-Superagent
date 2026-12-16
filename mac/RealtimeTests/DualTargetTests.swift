// Offscreen compatibility probe. Only image bytes go into the detector.
import Foundation
import CoreGraphics
import ImageIO
import QuartzCore

@available(macOS 14, *)
@main struct DualTargetTests {
    static func main() throws {
        let dir=URL(fileURLWithPath:CommandLine.arguments[1])
        let target=RTDualTarget(rect:CGRect(x:1184,y:526,width:640,height:640),width:3008)!
        let model=RTModel(key:"fixture",toolsEnabled:true,gridOnly:true,effort:.none,
                          spatial:{ f,p in target.resolve(f,previous:p) })
        let request=try model.makeRequest(goal:"test",width:640,height:640,base64:"AQ==")
        let body=try JSONSerialization.jsonObject(with:request.httpBody!) as! [String:Any]
        precondition((body["tools"] as! [[String:Any]]).compactMap { $0["name"] as? String } == ["click_blue_target","done"])
        let ctx=CGContext(data:nil,width:1280,height:1280,bitsPerComponent:8,bytesPerRow:5120,
                          space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGBitmapInfo.byteOrder32Little.rawValue|CGImageAlphaInfo.premultipliedFirst.rawValue)!
        var prior:CGPoint?
        var solved=0
        let n=try FileManager.default.contentsOfDirectory(atPath:dir.path).filter{$0.hasSuffix(".png")}.count
        for i in 1...n {
            try autoreleasepool {
                let src=CGImageSourceCreateWithURL(dir.appendingPathComponent("\(i).png") as CFURL,nil)!
                ctx.draw(CGImageSourceCreateImageAtIndex(src,0,nil)!,in:CGRect(x:0,y:0,width:1280,height:1280))
                let f=RTFrame.fixture(seq:i,shown:CACurrentMediaTime(),width:1280,height:1280,binding:UUID(),
                                      stride:5120,pixels:Data(bytes:ctx.data!,count:6553600))
                guard let r=target.resolve(f,previous:prior) else { print("unresolved",i);return }
                let p=CGPoint(x:r["slq_x"]!,y:r["slq_y"]!)
                let q=RTResponseItems()
                q.target={id in RTCommand(op:"click",x:Int(p.x*2),y:Int(p.y*2),callID:id)}
                let call=["type":"function_call","name":"click_blue_target","call_id":"t","arguments":"{}"]
                try q.receive(["output_index":0,"item":call])
                _ = try q.finish(["status":"completed","output":[call]])
                precondition(q.commands.count==1)
                let bits=try Data(contentsOf:dir.appendingPathComponent("\(i).bits"))
                let index=Int(p.y*2)*1280+Int(p.x*2)
                precondition(bits[4+index/8] & (128 >> (index%8)) != 0)
                prior=p
                solved+=1
            }
        }
        print("Valid projected clicks",solved,"of",n)
        if solved != n { exit(1) }
    }
}
