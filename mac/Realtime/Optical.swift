import AppKit
import QuartzCore
import WebKit

@available(macOS 14.0, *)
@MainActor final class RTOptical: NSObject, WKNavigationDelegate {
    private let pid: Int32
    private let windowID: UInt32
    private let binding: CGRect?
    private var dimensions: CGSize?
    private var frameSeq = -1
    private var newest = -1
    private var pending: (x: Int, y: Int, size: CGSize, at: Double)?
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

    init(pid: Int32, windowID: UInt32) {
        self.pid = pid
        self.windowID = windowID
        binding = Self.bounds(pid, windowID)
        super.init()
        guard let rect = binding else { omit("target unavailable"); return }
        let scale = min(1, 1280 / max(rect.width, rect.height))
        dimensions = CGSize(width: max(1, (rect.width * scale).rounded()),
                            height: max(1, (rect.height * scale).rounded()))
        let resources = Bundle.main.resourceURL?.appendingPathComponent("Realtime")
        Task { [weak self] in
            let scripts = await Task.detached { () -> String? in
                guard let root = resources else { return nil }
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
            // Runtime emits limit in the same stack as the final receipt.
            if event["reason"] as? String != "limit" || confirmed == nil { stop() }
            return
        }
        guard let seq = event["seq"] as? Int, seq >= 0 else { return }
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
            guard seq > newest else { return }
            newest = seq
            pending = nil
            guard let size = dimensions, let x = event["x"] as? Int, let y = event["y"] as? Int,
                  x >= 0, y >= 0, CGFloat(x) < size.width, CGFloat(y) < size.height else { return }
            pending = (x, y, size, event["at"] as? Double ?? CACurrentMediaTime())
        case "receipt":
            guard seq == newest, let post = pending else { return }
            pending = nil
            let now = CACurrentMediaTime()
            let at = event["at"] as? Double ?? now
            guard event["ok"] as? Bool == true, at >= post.at, now >= at,
                  now - post.at < 1 else { return }
            // Letterbox the original top-left pixel space into the fixed V4.5 canvas.
            let s = 640 / max(post.size.width, post.size.height)
            let point = CGPoint(x: 320 + (CGFloat(post.x) + 0.5 - post.size.width / 2) * s,
                                y: 320 + (CGFloat(post.y) + 0.5 - post.size.height / 2) * s)
            confirmed = (point, CGSize(width: post.size.width * s, height: post.size.height * s), at)
            watchdog?.cancel()
            watchdog = Task { [weak self] in
                while !Task.isCancelled {
                    guard self?.checkVisibility() == true else { return }
                    try? await Task.sleep(nanoseconds: 33_000_000)
                }
            }
            Task { [weak self] in self?.render() }
        default: break
        }
    }

    private func sideFrame() -> CGRect? {
        guard let rect = binding, Self.bounds(pid, windowID) == rect else { return nil }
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
            window.level = .normal
            window.hasShadow = false
            window.ignoresMouseEvents = true
            window.hidesOnDeactivate = false
            window.animationBehavior = .none
            window.backgroundColor = .black
            let label = NSTextField(labelWithString: "注入已确认 · 命中未验证")
            label.textColor = .white
            label.font = .systemFont(ofSize: 12)
            label.frame.origin = CGPoint(x: 8, y: 4)
            window.contentView?.addSubview(label)
            window.contentView?.addSubview(web)
        }
        window.setFrame(frame, display: false)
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
