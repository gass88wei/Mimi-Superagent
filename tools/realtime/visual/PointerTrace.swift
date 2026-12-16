// Optional Skydive overlay observation. Restrict to the center 640pt board.
// Persist only coordinates of small components and window rectangles, never desktop images.
import AppKit
import ScreenCaptureKit
import QuartzCore

func record(_ row:[String:Any]) {
    if let data=try? JSONSerialization.data(withJSONObject:row) {
        FileHandle.standardOutput.write(data+Data([10]))
    }
}
final class Probe:NSObject, SCStreamOutput {
    var capture: SCStream?
    var last = [Int:CGPoint]()
    func start(pid:Int32) async throws {
        let content=try await SCShareableContent.excludingDesktopWindows(false,onScreenWindowsOnly:true)
        guard let display=content.displays.first(where:{$0.displayID==CGMainDisplayID()}),
              let app=content.applications.first(where:{$0.processID==pid && $0.applicationName=="Skydive"}) else {
            record(["kind":"no_overlay_app"]);return
        }
        let roi=CGRect(x:floor((CGFloat(display.width)-640)/2),y:floor((CGFloat(display.height)-640)/2),width:640,height:640)
        let conf=SCStreamConfiguration()
        conf.sourceRect=roi
        conf.width=640;conf.height=640
        conf.showsCursor=false
        conf.pixelFormat=kCVPixelFormatType_32BGRA
        conf.minimumFrameInterval=CMTime(value:1,timescale:60)
        let filter=SCContentFilter(display:display,including:[app],exceptingWindows:[])
        let s=SCStream(filter:filter,configuration:conf,delegate:nil)
        capture=s
        try s.addStreamOutput(self,type:.screen,sampleHandlerQueue:DispatchQueue(label:"trace.video"))
        try await s.startCapture()
        record(["kind":"ready","x":roi.minX,"y":roi.minY])
        let t=DispatchSource.makeTimerSource(queue:DispatchQueue(label:"trace.windows"))
        t.schedule(deadline:.now(),repeating:.milliseconds(16))
        t.setEventHandler { [self] in
            let now=CACurrentMediaTime()
            guard let windows=CGWindowListCopyWindowInfo(.optionOnScreenOnly,0) as? [[String:Any]] else {return}
            for row in windows where row[kCGWindowOwnerPID as String] as? Int32 == pid {
                guard let data=row[kCGWindowBounds as String] as? NSDictionary,let r=CGRect(dictionaryRepresentation:data),
                    let id=row[kCGWindowNumber as String] as? Int, r.width<=128,r.height<=128,
                    roi.contains(CGPoint(x:r.midX,y:r.midY)),last[id] != r.origin else {continue}
                last[id]=r.origin
                record(["kind":"window","at":now,"id":id,"x":r.minX-roi.minX,"y":r.minY-roi.minY,"w":r.width,"h":r.height])
            }
        }
        timer=t;t.resume()
    }
    var timer:DispatchSourceTimer?
    func stream(_ s:SCStream,didOutputSampleBuffer b:CMSampleBuffer, of type:SCStreamOutputType) {
        guard let im=b.imageBuffer, CVPixelBufferLockBaseAddress(im,.readOnly) == kCVReturnSuccess else {return}
        defer {CVPixelBufferUnlockBaseAddress(im,.readOnly)}
        guard let data=CVPixelBufferGetBaseAddress(im)?.assumingMemoryBound(to:UInt8.self) else {return}
        let stride=CVPixelBufferGetBytesPerRow(im)
        var x0=640,y0=640,x1=0,y1=0,count=0
        for y in 0..<CVPixelBufferGetHeight(im) {
            for x in 0..<CVPixelBufferGetWidth(im) {
                let i=y*stride+x*4
                if data[i+3]>32 && (data[i]>110 || data[i+1]>110 || data[i+2]>110) {
                    count+=1
                    if count>15000 {return}
                    x0=min(x0,x);x1=max(x1,x);y0=min(y0,y);y1=max(y1,y)
                }
            }
        }
        guard count>2, x1-x0<=128, y1-y0<=128 else {return}
        record(["kind":"pixels","at":CACurrentMediaTime(),"pts":b.presentationTimeStamp.seconds,"x":x0,"y":y0,"w":x1-x0+1,"h":y1-y0+1,"count":count])
    }
}
let probe=Probe()
Task {do {try await probe.start(pid:Int32(CommandLine.arguments[1])!)} catch {record(["kind":"capture_error"])}}
dispatchMain()
