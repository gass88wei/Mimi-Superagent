import AppKit
import QuartzCore
import ScreenCaptureKit
import WebKit

// Start at the first observed target frame on the macOS host clock.
func emit(_ event: String, _ fields: [String: Any] = [:]) {
  var data = fields
  data["kind"] = event
  data["at"] = CACurrentMediaTime()
  let raw = try! JSONSerialization.data(withJSONObject: data, options: [.sortedKeys])
  FileHandle.standardOutput.write(raw + Data([10]))
}
class TargetWindow: NSWindow {
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { true }
}
class Board: NSView, SCStreamOutput, SCStreamDelegate {
  var overlay: WKWebView?
  var stream: SCStream?
  var requested: Double = 0
  func stream(_ stream: SCStream, didStopWithError error: Error) {
    DispatchQueue.main.async { self.finish("capture_error") }
  }
  func stream(
    _ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType
  ) {
    guard !finished, turn >= 0, shown == 0, type == .screen, let image = sample.imageBuffer,
      let meta =
        (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
        as? [[SCStreamFrameInfo: Any]])?.first,
      let raw = meta[.displayTime] as? UInt64, raw > 0
    else { return }
    var info = mach_timebase_info_data_t()
    mach_timebase_info(&info)
    let stamp = Double(raw) * Double(info.numer) / Double(info.denom) / 1e9
    guard stamp >= requested - 0.005 && abs(CACurrentMediaTime() - stamp) < 1 else { return }
    CVPixelBufferLockBaseAddress(image, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
    let x = (2 * (square % 16) + 1) * CVPixelBufferGetWidth(image) / 32
    let y = (2 * (square / 16) + 1) * CVPixelBufferGetHeight(image) / 32
    let pix = CVPixelBufferGetBaseAddress(image)!.assumingMemoryBound(to: UInt8.self)
    let i = y * CVPixelBufferGetBytesPerRow(image) + x * 4
    guard pix[i] > 205 && pix[i + 1] > 110 && pix[i + 2] < 155 else { return }
    shown = stamp
    if turn == 1 {
      deadline = stamp + 60
      DispatchQueue.main.asyncAfter(deadline: .now() + max(0, self.deadline - CACurrentMediaTime()))
      { self.finish("complete") }
    }
    emit("visible", ["turn": turn, "shown": stamp, "requested": requested])
  }

  var seed: UInt64 = 1
  var side = 640
  var square = -1
  var turn = -1
  var shown: Double = 0
  var deadline: Double = 0
  var finished = false
  var hits = 0
  var misses = 0
  override var isFlipped: Bool { true }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override var acceptsFirstResponder: Bool { true }
  override func keyDown(with event: NSEvent) {
    if event.keyCode == 53 { finish("aborted") }
  }
  func setup() {
    side = Int(bounds.width * window!.backingScaleFactor)
    let id = window!.windowNumber
    emit(
      "ready",
      [
        "pid": ProcessInfo.processInfo.processIdentifier, "window": id, "points": Int(bounds.width),
        "pixels": side,
      ])
    Task { @MainActor in
      do {
        let content = try await SCShareableContent.excludingDesktopWindows(
          true, onScreenWindowsOnly: true)
        guard let target = content.windows.first(where: { $0.windowID == id }) else {
          self.finish("missing_window")
          return
        }
        let config = SCStreamConfiguration()
        config.width = 640
        config.height = 640
        config.minimumFrameInterval = CMTime(value: 1, timescale: 120)
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        let s = SCStream(
          filter: SCContentFilter(desktopIndependentWindow: target), configuration: config,
          delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: .main)
        self.stream = s
        try await s.startCapture()
        next()
      } catch { self.finish("capture_error") }
    }
  }
  func finish(_ why: String) {
    if finished { return }
    finished = true
    emit(why, ["hits": hits, "misses": misses, "turn": turn, "deadline": deadline])
    if why == "complete" {
      drawTile(-1)
      DispatchQueue.main.asyncAfter(deadline: .now() + 3) { NSApp.terminate(nil) }
    } else {
      NSApp.terminate(nil)
    }
  }
  func next() {
    if finished { return }
    turn += 1
    shown = 0
    let prev = square
    repeat {
      seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      square = Int(seed >> 56)
    } while prev == square
    drawTile(square)
  }
  func drawTile(_ cell: Int) {
    requested = CACurrentMediaTime()
    needsDisplay = true
    displayIfNeeded()
    let current = turn
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
      if !self.finished && self.turn == current && self.shown == 0 { self.finish("no_frame") }
    }
  }
  override func draw(_ dirtyRect: NSRect) {
    NSColor(srgbRed: 0.10, green: 0.12, blue: 0.17, alpha: 1).setFill()
    bounds.fill()
    NSColor(srgbRed: 0.43, green: 0.51, blue: 0.61, alpha: 1).setFill()
    for i in 0..<16 {
      NSRect(x: i * 40, y: 0, width: 1, height: 640).fill()
      NSRect(x: 0, y: i * 40, width: 640, height: 1).fill()
    }
    if !finished && square >= 0 {
      NSColor(srgbRed: 0.32, green: 0.62, blue: 0.98, alpha: 1).setFill()
      NSRect(x: (square % 16) * 40, y: (square / 16) * 40, width: 40, height: 40).fill()
    }
  }
  override func mouseDown(with event: NSEvent) {
    let now = CACurrentMediaTime()
    if finished || turn < 0 { return }
    if deadline > 0 && now >= deadline {
      finish("complete")
      return
    }
    let p = convert(event.locationInWindow, from: nil)
    let unit = bounds.width / 16
    let col = Int(p.x / unit)
    let row = Int(p.y / unit)
    let correct = shown > 0 && bounds.contains(p) && row * 16 + col == square
    emit(
      "down",
      [
        "turn": turn, "x": p.x, "y": p.y, "target": square, "correct": correct, "down": now,
        "input": event.timestamp, "shown": shown,
      ])
    let point = p
    if let overlay = overlay {
      DispatchQueue.main.async {
        overlay.evaluateJavaScript("hit(\(point.x),\(point.y))") { _, error in
          if error != nil { emit("overlay_error") }
        }
      }
    }
    if !correct {
      if turn > 0 { misses += 1 }
      return
    }
    if turn > 0 { hits += 1 }
    next()
  }
}
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let screen = NSScreen.main!
let size: CGFloat = 640
let rect = NSRect(
  x: floor(screen.frame.midX - size / 2), y: floor(screen.frame.midY - size / 2), width: size,
  height: size)
let backdrop = NSWindow(
  contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
backdrop.backgroundColor = NSColor(calibratedRed: 0.06, green: 0.08, blue: 0.12, alpha: 1)
backdrop.isReleasedWhenClosed = false
backdrop.orderFront(nil)
let window = TargetWindow(
  contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
window.isReleasedWhenClosed = false
window.hasShadow = false
window.title = "Mimi Visual Reaction"
let board = Board(frame: NSRect(origin: .zero, size: rect.size))
board.seed = UInt64(CommandLine.arguments[1])!
window.contentView = board
window.makeKeyAndOrderFront(nil)
window.makeFirstResponder(board)
let glass = NSPanel(
  contentRect: NSRect(x: rect.maxX + 48, y: rect.minY, width: 640, height: 640),
  styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
)
if CommandLine.arguments.count > 2 && screen.frame.maxX >= rect.maxX + 688 {
  let repo = URL(fileURLWithPath: CommandLine.arguments[2])
  let source = try String(
    contentsOf: repo.appendingPathComponent("frontend/web/shared/optical/sweep05-v45.js"),
    encoding: .utf8)
  let adapter = try String(
    contentsOf: repo.appendingPathComponent("tools/realtime/visual_overlay.js"), encoding: .utf8)
  let web = WKWebView(frame: board.bounds)

  web.underPageBackgroundColor = .clear
  web.loadHTMLString(
    "<body style='margin:0;overflow:hidden;background:#0c1526'><canvas width=640 height=640></canvas><script type='module'>"
      + source + "\n" + adapter + "\nwindow.hit=hit;</script>", baseURL: nil)
  for (offset, title) in [(0.0, "Mimi   /   视觉点击测试"), (688.0, "V4.5   /   实际落点连线")] {
    let label = NSTextField(labelWithString: title)
    label.textColor = .white
    label.font = .systemFont(ofSize: 23, weight: .medium)
    label.frame = NSRect(
      x: rect.minX - screen.frame.minX + offset, y: rect.maxY - screen.frame.minY + 15, width: 560,
      height: 38)
    backdrop.contentView?.addSubview(label)
  }
  glass.ignoresMouseEvents = true
  glass.isOpaque = false
  glass.backgroundColor = .clear
  glass.hasShadow = false
  glass.contentView = web
  glass.hidesOnDeactivate = false
  glass.orderFront(nil)
  board.overlay = web
  emit("overlay", ["window": glass.windowNumber])
}
app.activate(ignoringOtherApps: true)
DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { board.setup() }
DispatchQueue.main.asyncAfter(deadline: .now() + 165) { board.finish("expired") }
app.run()
