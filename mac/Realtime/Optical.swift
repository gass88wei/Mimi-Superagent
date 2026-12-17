import AppKit
import QuartzCore
import WebKit

// Keep the drawing lane in posting order without blocking physical input.
// A late acknowledgement must not erase a newer action or reverse its trail.
struct RTBeamEvents {
    private var ids = [Int]()
    private var receipts = [Int:[String:Any]]()
    private var posts = [Int:[String:Any]]()
    private var newest = -1
    mutating func accept(_ event: [String:Any]) -> [[String:Any]] {
        guard let kind = event["kind"] as? String,
              let id = event["action_id"] as? Int ?? event["seq"] as? Int else { return [] }
        if kind == "post" {
            guard id > newest else { return [] }
            newest = id
            let op = event["op"] as? String ?? "click"
            guard !["pressKey","typeText"].contains(op) else { return [] }
            ids.append(id)
            posts[id] = event
            return op == "drag" ? [event] : []
        }
        guard let post = posts[id] else { return [] }
        if kind == "motion" { return post["op"] as? String == "drag" ? [event] : [] }
        guard kind == "receipt", receipts[id] == nil else { return [] }
        receipts[id] = event
        var result = [[String:Any]]()
        while let first = ids.first, let receipt = receipts.removeValue(forKey:first),
              let sent = posts.removeValue(forKey:first) {
            ids.removeFirst()
            if sent["op"] as? String == "drag" { result.append(receipt) }
            else if receipt["ok"] as? Bool == true { result += [sent,receipt] }
        }
        return result
    }
}

@available(macOS 14.0, *)
@MainActor final class RTOptical: NSObject, WKNavigationDelegate {
    private let pid: Int32
    private let windowID: UInt32
    private let displayID: CGDirectDisplayID?
    private let binding: CGRect?
    private var trail = RTBeamEvents()
    private var backlog = [[String:Any]]()
    private var dimensions: CGSize?
    private var frameSeq = -1
    private var newest = -1
    private var sampleSequence = 0
    private var lastSampleTime = 0.0
    private var pending: (x: Int, y: Int, size: CGSize, at: Double, op: String)?
    private var payload: String?
    private var confirmed: (point: CGPoint, extent: CGSize, at: Double)?
    private var ended = false
    private var ready = false
    private var renderedAt: Double?
    private var panel: NSPanel?
    private var web: WKWebView?
    private var watchdog: Task<Void, Never>?

    private static func bounds(_ pid: Int32, _ id: UInt32) -> CGRect? {
        guard let rows = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]],
              let row = rows.first, row[kCGWindowNumber as String] as? UInt32 == id,
              row[kCGWindowOwnerPID as String] as? Int32 == pid,
              row[kCGWindowIsOnscreen as String] as? Bool == true,
              row[kCGWindowLayer as String] as? Int == 0,
              let dict = row[kCGWindowBounds as String] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation: dict), !rect.isEmpty, !rect.isInfinite
        else { return nil }
        return rect
    }

    init(pid: Int32, windowID: UInt32, displayID: CGDirectDisplayID? = nil) {
        self.displayID = displayID
        self.pid = pid
        self.windowID = windowID
        binding = displayID.map { CGDisplayBounds($0) } ?? Self.bounds(pid, windowID)
        super.init()
        guard binding != nil else { omit("target unavailable"); return }
        // Runtime supplies the actual stream dimensions before the first post.
        let resources = Bundle.main.resourceURL?.appendingPathComponent("Realtime")
        Task { [weak self] in
            let scripts = await Task.detached { () -> String? in
                guard let root = resources else { return nil }
                if displayID != nil {
                    guard var module = try? String(contentsOf: root.appendingPathComponent("pointer-beam.js"), encoding: .utf8)
                    else { return nil }
                    for name in ["motion-v4.js","sweep05-v45.js"] {
                        guard let data = try? Data(contentsOf: root.appendingPathComponent(name)) else { return nil }
                        module = module.replacingOccurrences(of: "../optical/" + name,
                            with: "data:text/javascript;base64," + data.base64EncodedString())
                    }
                    return module
                }
                return try? ["sweep05-v45.js", "visual_overlay.js"].map {
                    try String(contentsOf: root.appendingPathComponent($0), encoding: .utf8)
                }.joined(separator: "\n")
            }.value
            guard let self, self.binding != nil, !self.ended || self.confirmed != nil else { return }
            guard let scripts else { self.omit("missing renderer"); return }
            self.prepare(scripts)
        }
    }

    private func prepare(_ scripts: String) {
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 320))
        web = view
        view.navigationDelegate = self
        if displayID != nil {
            view.setValue(false, forKey: "drawsBackground")
            view.loadHTMLString("""
            <body style="margin:0;overflow:hidden;background:transparent">
            <div id="target" style="width:100vw;height:100vh"></div>
            <script type="module">
            \(scripts)
            const beam = mountPointerOverlay({root:document.body,img:document.getElementById("target")});
            window.beamStatus = () => beam.getDiagnostics();
            const queued = [];
            function flush() {
              if (document.hidden) return;
              beam.syncBounds();
              for (const event of queued.splice(0)) {
                if (event.expires >= Date.now()) beam.update(event.payload);
              }
            }
            document.addEventListener('visibilitychange', flush);
            window.hit = (payload, expires) => { queued.push({payload, expires}); flush(); };
            </script>
            """, baseURL: nil)
            return
        }
        view.loadHTMLString("""
        <body style="margin:0;background:#0c1526;overflow:hidden">
        <canvas width="640" height="640" style="width:100%;display:block"></canvas>
        <script type="module">
        \(scripts)
        window.hit=(x,y,reset,w,h,expires)=>{
          if (Date.now()>expires) return;
          if(reset) previous=null;
          canvas.style.background="linear-gradient(#182940,#182940) center / "
            +(100*w/640)+"% "+(100*h/640)+"% no-repeat";
          hit(x,y);
        };
        </script>
        """, baseURL: nil)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === web else { return }
        ready = true
        let events = backlog
        backlog.removeAll()
        for event in events { drawEvent(event) }
        render()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if webView === web { omit("renderer terminated") }
    }

    func ingest(_ event: [String: Any]) {
        guard !ended, let kind = event["kind"] as? String else { return }
        if kind == "stopped" {
            ended = true
            pending = nil
            // Let the final confirmed action finish rendering on normal completion.
            if event["reason"] as? String != "done" || confirmed == nil { stop() }
            return
        }
        if kind == "frame" { drawEvent(event); return }
        var packet = event
        if kind == "post" { packet["viewport"] = dimensions }
        let ordered = trail.accept(packet)
        if !ready {
            let cutoff = CACurrentMediaTime() - 0.5
            backlog.removeAll { ($0["at"] as? Double ?? 0) < cutoff }
            backlog += ordered
            return
        }
        for item in ordered { drawEvent(item) }
    }

    private func drawEvent(_ event: [String:Any]) {
        guard let kind = event["kind"] as? String,
              let seq = event["seq"] as? Int, seq >= 0 else { return }
        let action = event["action_id"] as? Int ?? seq
        switch kind {
        case "frame":
            guard seq > frameSeq else { return }
            frameSeq = seq
            if event["width"] != nil || event["height"] != nil {
                guard let w = event["width"] as? Int, let h = event["height"] as? Int,
                      w > 0, h > 0 else { dimensions = nil; return }
                dimensions = CGSize(width: w, height: h)
            }
        case "post":
            guard action > newest else { return }
            newest = action
            pending = nil
            guard let size = event["viewport"] as? CGSize ?? dimensions, let x = event["x"] as? Int, let y = event["y"] as? Int,
                  x >= 0, y >= 0, CGFloat(x) < size.width, CGFloat(y) < size.height else { return }
            let op = event["op"] as? String ?? "click"
            guard !["pressKey","typeText"].contains(op) else { return }
            pending = (x, y, size, event["at"] as? Double ?? CACurrentMediaTime(), op)
        case "motion", "receipt":
            guard action == newest, let post = pending else { return }
            let now = CACurrentMediaTime()
            let receiptTime = event["at"] as? Double ?? now
            let down = event["down"] as? Double ?? 0
            let at = kind == "receipt" && down >= post.at && down <= receiptTime ? down : receiptTime
            let drag = post.op == "drag"
            let state: String
            let p: CGPoint
            if kind == "motion" {
                guard drag, let x = event["x"] as? Double, let y = event["y"] as? Double,
                      let phase = event["phase"] as? String, ["drag_start","drag_move","drag_end"].contains(phase)
                else { return }
                state = phase
                p = CGPoint(x:x, y:y)
            } else {
                pending = nil
                guard !drag, event["ok"] as? Bool == true else { return }
                state = ["click","doubleClick","rightClick"].contains(post.op) ? "click" : "move"
                p = CGPoint(x:post.x, y:post.y)
            }
            guard at >= post.at, now >= at else { return }
            if displayID != nil {
                sampleSequence += 1
                var sample: [String:Any] = ["x":p.x + 0.5,"y":p.y + 0.5,"state":state,"confirmed":true,
                     "seq":sampleSequence,"action_id":action,"monotonic_ms":max(at,lastSampleTime.nextUp) * 1000,
                     "source_kind":"observed_execution","scene_generation":1,"window_generation":1]
                lastSampleTime = max(at,lastSampleTime.nextUp)
                if drag { sample["drag_origin"] = ["x":Double(post.x)+0.5,"y":Double(post.y)+0.5] }
                let packet: [String:Any] = ["version":"browser-pointer-batch/1","events":[sample],
                    "handle":"mac","generation":1,"scene_generation":1,"window_generation":1,
                    "owner":"agent","connected":true,"viewport":["width":post.size.width,"height":post.size.height]]
                guard let data = try? JSONSerialization.data(withJSONObject: packet) else { return }
                payload = String(decoding: data, as: UTF8.self)
            }
            // Letterbox the original top-left pixel space into the fixed V4.5 canvas.
            let s = 640 / max(post.size.width, post.size.height)
            let point = CGPoint(x: 320 + (p.x + 0.5 - post.size.width / 2) * s,
                                y: 320 + (p.y + 0.5 - post.size.height / 2) * s)
            confirmed = (point, CGSize(width: post.size.width * s, height: post.size.height * s), at)
            watchdog?.cancel()
            watchdog = Task { [weak self] in
                while !Task.isCancelled {
                    guard self?.checkVisibility() == true else { return }
                    try? await Task.sleep(nanoseconds: 33_000_000)
                }
            }
            render()
        default: break
        }
    }

    private func sideFrame() -> CGRect? {
        guard let rect = binding else { return nil }
        if let displayID {
            guard CGDisplayIsActive(displayID) != 0, CGDisplayBounds(displayID) == rect else { return nil }
            return CGRect(x:rect.minX, y:CGDisplayBounds(CGMainDisplayID()).height - rect.maxY,
                          width:rect.width, height:rect.height)
        }
        guard Self.bounds(pid, windowID) == rect else { return nil }
        let target = CGRect(x: rect.minX, y: CGDisplayBounds(CGMainDisplayID()).height - rect.maxY,
                            width: rect.width, height: rect.height)
        var best: CGRect?
        for screen in NSScreen.screens {
            let area = screen.visibleFrame.insetBy(dx: 8, dy: 8)
            for right in [true, false] {
                let edge = right ? max(area.minX, target.maxX + 12) : min(area.maxX, target.minX - 12)
                let side = min(360, area.height - 26, right ? area.maxX - edge : edge - area.minX).rounded(.down)
                guard side >= 180, side > (best?.width ?? 0) else { continue }
                let frame = CGRect(x: right ? edge : edge - side,
                                   y: min(area.maxY - side - 26, max(area.minY, target.midY - side / 2)),
                                   width: side, height: side + 26).integral
                if area.contains(frame), !target.intersects(frame) { best = frame }
            }
        }
        return best
    }

    private func render() {
        guard ready, let web, let hit = confirmed, renderedAt != hit.at,
              CACurrentMediaTime() - hit.at < 0.5 else { return }
        guard let frame = sideFrame() else { omit("target changed or no side space"); return }
        let window = panel ?? NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                      backing: .buffered, defer: false)
        if panel == nil {
            panel = window
            window.level = displayID == nil ? .normal : .statusBar
            if displayID != nil {
                window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
                window.isOpaque = false
            }
            window.hasShadow = false
            window.ignoresMouseEvents = true
            window.hidesOnDeactivate = false
            window.animationBehavior = .none
            window.backgroundColor = displayID == nil ? .black : .clear
            let label = NSTextField(labelWithString: "注入已确认 · 命中未验证")
            label.textColor = .white
            label.font = .systemFont(ofSize: 12)
            label.frame.origin = CGPoint(x: 8, y: 4)
            if displayID == nil { window.contentView?.addSubview(label) }
            window.contentView?.addSubview(web)
        }
        window.setFrame(frame, display: false)
        if displayID != nil, let payload {
            web.frame = CGRect(origin: .zero, size: frame.size)
            renderedAt = hit.at
            window.orderFrontRegardless()
            let expires = (Date().timeIntervalSince1970 + 0.5 - (CACurrentMediaTime() - hit.at)) * 1000
            web.evaluateJavaScript("window.hit(\(payload),\(expires))") { [weak self] _, error in
                if error != nil { self?.omit("renderer error") }
            }
            return
        }
        web.frame = CGRect(x: 0, y: 26, width: frame.width, height: frame.width)
        // Keep below the normal-level target even during a move between bounds checks.
        let reset = !window.isVisible
        renderedAt = hit.at
        window.order(.below, relativeTo: Int(windowID))
        let expires = (Date().timeIntervalSince1970 + 0.5 - (CACurrentMediaTime() - hit.at)) * 1000
        let args = "\(hit.point.x),\(hit.point.y),\(reset),\(hit.extent.width),\(hit.extent.height),\(expires)"
        web.evaluateJavaScript("hit(\(args))") { [weak self] _, error in
            guard let self, self.confirmed?.at == hit.at else { return }
            if error != nil { self.omit("renderer error") }
        }
    }

    private func checkVisibility() -> Bool {
        guard let hit = confirmed else { return false }
        if CACurrentMediaTime() - hit.at >= 0.5 {
            if !ready { NSLog("RTOptical: renderer not ready") }
            confirmed = nil
            panel?.orderOut(nil)
            if ended { stop() }
            return false
        }
        if let panel, panel.isVisible, panel.frame != sideFrame() {
            omit("target or screen changed")
            return false
        }
        return true
    }

    private func omit(_ reason: String) {
        NSLog("RTOptical omitted: %@", reason)
        stop()
    }

    func stop() {
        ended = true
        trail = RTBeamEvents()
        backlog.removeAll()
        pending = nil
        confirmed = nil
        watchdog?.cancel()
        panel?.orderOut(nil)
        panel = nil
        web?.navigationDelegate = nil
        web?.stopLoading()
        web = nil
    }
}
