// Standalone AppKit probe. Injects fixture receipts only, with no physical input.
import AppKit
import WebKit
import QuartzCore
@main @MainActor struct BeamProbe {
 static func main() {
   let app = NSApplication.shared
   app.setActivationPolicy(.accessory)
   Task {
     do { try await run(); exit(0) } catch { print(error); exit(4) }
   }
   app.run()
 }
 static func run() async throws {
   let app = NSApplication.shared
   let display = CGMainDisplayID()
   let renderer = RTOptical(pid:0, windowID:0, displayID:display)
   defer { renderer.stop() }
   try await Task.sleep(for:.milliseconds(1100))
   renderer.ingest(["kind":"frame","seq":1,"width":1000,"height":500])
   for id in 1...2 {
     let start = CACurrentMediaTime()
     renderer.ingest(["kind":"post","seq":1,"action_id":id,"op":id == 1 ? "click" : "drag",
                      "x":200,"y":150,"x2":500,"y2":250,"at":start])
     if id == 2 {
       for step in 0...10 {
         renderer.ingest(["kind":"motion","seq":1,"action_id":id,"x":200.0 + Double(step)*30,
                          "y":150.0 + Double(step)*10,"phase":step == 0 ? "drag_start" : "drag_move",
                          "at":CACurrentMediaTime()])
         try await Task.sleep(for:.milliseconds(10))
         if step == 5 {
           guard let web = app.windows.compactMap({ $0 as? NSPanel }).first(where: { $0.isVisible })?
             .contentView?.subviews.compactMap({$0 as? WKWebView}).first else { exit(5) }
           let observed = try await web.evaluateJavaScript("""
           (() => { const s=window.beamStatus(); return s.dragging &&
             s.guestPos.x===350.5 && s.guestPos.y===200.5; })()
           """)
           guard observed as? Bool == true else { print("missing mid-drag state"); exit(6) }
         }
       }
       renderer.ingest(["kind":"motion","seq":1,"action_id":id,"x":500.0,"y":250.0,
                        "phase":"drag_end","at":CACurrentMediaTime()])
     }
     renderer.ingest(["kind":"receipt","seq":1,"action_id":id,"ok":true,"at":CACurrentMediaTime()])
     try await Task.sleep(for:.milliseconds(180))
     guard let panel = app.windows.compactMap({ $0 as? NSPanel }).first(where: { $0.isVisible }),
       let view = panel.contentView?.subviews.compactMap({$0 as? WKWebView}).first else {
         print("overlay missing"); exit(2)
     }
     let check = try await view.evaluateJavaScript("""
     (() => {
       const c=document.querySelector("canvas"), d=c.getContext("2d");
       const x=Math.floor(c.width*(\(id == 1 ? 200.5 : 500.5)/1000)),
             y=Math.floor(c.height*(\(id == 1 ? 150.5 : 250.5)/500));
       return c.style.display !== 'none' && d.getImageData(x-7,y-7,14,14).data.some((b,i) => i%4===3 && b>0);
     })()
     """)
     print("item",id, "panel", panel.ignoresMouseEvents, panel.frame.size == CGDisplayBounds(display).size, "beam",check ?? false)
     guard check as? Bool == true, panel.ignoresMouseEvents, panel.frame.size == CGDisplayBounds(display).size else { exit(3) }
   }
 }
}
