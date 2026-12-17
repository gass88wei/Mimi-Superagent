import AppKit
import QuartzCore
import ScreenCaptureKit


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
    guard stamp >= requested && abs(CACurrentMediaTime() - stamp) < 1 else { return }
    CVPixelBufferLockBaseAddress(image, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
    let x = Int(tile.midX * CGFloat(CVPixelBufferGetWidth(image)) / bounds.width)
    let y = Int(tile.midY * CGFloat(CVPixelBufferGetHeight(image)) / bounds.height)
    let pix = CVPixelBufferGetBaseAddress(image)!.assumingMemoryBound(to: UInt8.self)
    let i = y * CVPixelBufferGetBytesPerRow(image) + x * 4
    // Compare the witness against background samples outside the grid lines.
    let row = CVPixelBufferGetBytesPerRow(image)
    let w = CVPixelBufferGetWidth(image), h = CVPixelBufferGetHeight(image)
    let dx = max(1,w/160), dy = max(1,h/160)
    guard w > dx, h > dy else { return }
    let corners = [(dx,dy),(w-dx,dy),(dx,h-dy),(w-dx,h-dy)]
    let matches = corners.filter { u,v in
      let ref = v*row + u*4
      return (0..<3).allSatisfy { pix[ref+$0] == pix[i+$0] }
    }
    guard matches.count < 2 else { return }
    shown = stamp
    if turn == 1 {
      deadline = stamp + 60
      DispatchQueue.main.asyncAfter(deadline: .now() + max(0, self.deadline - CACurrentMediaTime()))
      { self.finish("complete") }
    }
    var visible: [String:Any] = ["turn":turn, "shown":stamp, "requested":requested]

    visible["shape"] = shape
    visible["color"] = color
    visible["x"] = tile.midX
    visible["y"] = tile.midY
    visible["size"] = tile.width
    emit("visible", visible)
  }
  var tile = CGRect.zero
  var side = 640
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
        config.width = 1280
        config.height = config.width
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

    if colors.isEmpty { colors = Array(0..<6).shuffled() }
    if shapes.isEmpty { shapes = Array(0..<6).shuffled() }
    color = colors.removeLast()
    shape = shapes.removeLast()
    let d = CGFloat(Int.random(in:32...68))
    tile = CGRect(x:CGFloat.random(in:12...(628-d)),y:CGFloat.random(in:12...(628-d)),width:d,height:d)
    if shape == 0 { path = NSBezierPath(ovalIn:tile) }
    else if shape == 1 { path = NSBezierPath(rect:tile) }
    else {
      path = NSBezierPath()
      let n = [0,0,3,4,6,10][shape]
      let a = Double.random(in:0..<(2*Double.pi))
      for i in 0..<n {
        let angle = a+Double(i)*2*Double.pi/Double(n)
        let r = d * (shape == 5 && i%2 == 1 ? 0.27 : 0.5)
        let p = CGPoint(x:tile.midX+r*cos(angle),y:tile.midY+r*sin(angle))
        if i==0 { path.move(to:p) } else { path.line(to:p) }
      }
      path.close()
    }
    drawTile(turn)
  }
  var colors=[Int](), shapes=[Int](), color=0, shape=0
  var path = NSBezierPath()
  let palette:[NSColor] = [.systemRed,.systemOrange,.systemYellow,.systemGreen,.cyan,.systemPurple]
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

    if !finished && turn >= 0 { palette[color].setFill(); path.fill() }
  }
  override func mouseDown(with event:NSEvent) {
    let now=CACurrentMediaTime()
    guard !finished,turn>=0 else {return}
    if deadline>0 && now>=deadline { finish("complete"); return }
    let p=convert(event.locationInWindow,from:nil)
    let correct=shown>0 && event.timestamp>=shown && path.contains(p)
    emit("down",["turn":turn,"x":p.x,"y":p.y,"correct":correct,"shown":shown,"down":now,
      "input":event.timestamp,"source":event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) ?? -1])
    if turn>0 { if correct {hits+=1} else {misses+=1} }
    if correct {next()}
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
window.contentView = board
window.makeKeyAndOrderFront(nil)
window.makeFirstResponder(board)
app.activate(ignoringOtherApps: true)
DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { board.setup() }
app.run()
