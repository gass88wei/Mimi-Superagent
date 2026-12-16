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
// Keep geometry in the independent scorer. The agent receives only the window image.
struct Layout {
  var seed: UInt64
  var sizes = [Int]()
  var previous = CGRect.null
  mutating func sample(_ count: Int) -> Int {
    seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    return Int((seed >> 32) % UInt64(count))
  }
  mutating func next(warmup: Bool) -> CGRect {
    if !warmup && sizes.isEmpty { sizes = [4,8,16,32] }
    let index = warmup ? 0 : sample(sizes.count)
    let size = warmup ? 32 : sizes.remove(at:index)
    var box: CGRect
    repeat {
      box = CGRect(x:8+sample(625-size), y:8+sample(625-size), width:size, height:size)
    } while previous.insetBy(dx:-2,dy:-2).intersects(box)
    previous = box
    return box
  }
}

class TargetWindow: NSWindow {
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { true }
}
class Board: NSView, SCStreamOutput, SCStreamDelegate {
  // Pixel-only trials advance on the first click, including a miss.
  var shapes = [(image:NSImage, mask:Data, witness:CGRect)]()
  var traceDirectory: URL?
  var v4: URL?
  var v4Count = 0
  var timedDual = false
  func loadTrial() throws {
    guard let base = v4?.appendingPathComponent(String(timedDual ? turn % v4Count + 1 : turn)) else { return }
    let mask = try Data(contentsOf:base.appendingPathExtension("bits"))
    guard mask.count == 204804, let image = NSImage(contentsOf:base.appendingPathExtension("png")) else {
      throw CocoaError(.fileReadCorruptFile)
    }
    let i = Int(mask.withUnsafeBytes { $0.loadUnaligned(as:UInt32.self) }.littleEndian)
    guard i<1280*1280 else { throw CocoaError(.fileReadCorruptFile) }
    image.size = bounds.size
    image.cacheMode = .never
    tile=CGRect(x:CGFloat(i%1280)/2,y:CGFloat(i/1280)/2,width:0.5,height:0.5)
    shapes=[(image,mask,tile)]
  }
  var currentShape: Int { v4 == nil ? turn-1 : 0 }
  let writer = DispatchQueue(label:"mimi.trace.frames")
  func loadShapes(_ directory: URL, count:Int = 42) throws {
    for id in 1...count {
      let base = directory.appendingPathComponent(String(id))
      let mask = try Data(contentsOf:base.appendingPathExtension("bgra"))
      guard mask.count == 640*640*4, let image = NSImage(contentsOf:base.appendingPathExtension("png")),
            let index = stride(from:0,to:mask.count,by:4).first(where:{ mask[$0] > 205 })
      else { throw CocoaError(.fileReadCorruptFile) }
      // Pick an interior blue pixel for the independent SCStream clock.
      let point = stride(from:index,to:mask.count,by:4).first { i in
        i >= 2564 && i+2564 < mask.count &&
        [-2564,-2556,0,2556,2564].allSatisfy { mask[i+$0] > 205 }
      } ?? index
      shapes.append((image,mask,CGRect(x:(point/4)%640,y:point/2560,width:1,height:1)))
    }
    turn = 0
  }
  var overlay: WKWebView?
  var stream: SCStream?
  var requested: Double = 0
  func stream(_ stream: SCStream, didStopWithError error: Error) {
    DispatchQueue.main.async { self.finish("capture_error") }
  }
  func stream(
    _ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType
  ) {
    guard !finished, turn >= 0, v4 == nil || !shapes.isEmpty, shown == 0, type == .screen, let image = sample.imageBuffer,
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
    let x = Int(tile.midX * CGFloat(CVPixelBufferGetWidth(image)) / bounds.width)
    let y = Int(tile.midY * CGFloat(CVPixelBufferGetHeight(image)) / bounds.height)
    let pix = CVPixelBufferGetBaseAddress(image)!.assumingMemoryBound(to: UInt8.self)
    let i = y * CVPixelBufferGetBytesPerRow(image) + x * 4
    guard pix[i] > 205 && pix[i + 1] > 110 && pix[i + 2] < 155 else { return }
    shown = stamp
    if turn == 1 && (shapes.isEmpty || timedDual) {
      deadline = stamp + 60
      DispatchQueue.main.asyncAfter(deadline: .now() + max(0, self.deadline - CACurrentMediaTime()))
      { self.finish("complete") }
    }
    var visible: [String:Any] = ["turn":turn, "shown":stamp, "requested":requested]
    if freeform, let window, let display = window.screen {
      let f = display.frame
      visible["center_x"] = tile.midX
      visible["center_y"] = tile.midY
      visible["size_pt"] = tile.width
      visible["origin_x"] = window.frame.minX - f.minX
      visible["origin_y"] = f.maxY - window.frame.maxY
      visible["screen_w"] = f.width
      visible["screen_h"] = f.height
      visible["scale"] = display.backingScaleFactor
      visible["moving"] = moving ? 1 : 0
    }
    if let dest = traceDirectory, let window, let display = window.screen,
       let id = display.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32,
       let mode = CGDisplayCopyDisplayMode(id) {
      let frame = window.frame
      visible["origin_x"] = frame.minX - display.frame.minX
      visible["origin_y"] = display.frame.maxY - frame.maxY
      visible["screen_w"] = mode.width
      visible["screen_h"] = mode.height
      visible["pixel_w"] = mode.pixelWidth
      visible["pixel_h"] = mode.pixelHeight
      visible["scale"] = display.backingScaleFactor
      visible["mode"] = mode.ioDisplayModeID
      visible["window_w"] = frame.width
      visible["window_h"] = frame.height
      let w = CVPixelBufferGetWidth(image), h = CVPixelBufferGetHeight(image)
      let stride = CVPixelBufferGetBytesPerRow(image)
      let bytes = Data(bytes:pix,count:stride*h)
      let path = dest.appendingPathComponent("frame-\(turn).png")
      writer.async {
        let rep = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:w,pixelsHigh:h,bitsPerSample:8,
          samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,
          bitmapFormat:[.alphaNonpremultiplied],bytesPerRow:stride,bitsPerPixel:32)!
        bytes.copyBytes(to:rep.bitmapData!,count:bytes.count)
        let rgba=rep.bitmapData!
        for y in 0..<h {
          for x in 0..<w {
            let i=y*stride+x*4
            let blue=rgba[i]
            rgba[i]=rgba[i+2]
            rgba[i+2]=blue
          }
        }
        try? rep.representation(using:.png,properties:[:])?.write(to:path,options:.atomic)
      }
    }
    emit("visible", visible)
  }

  var freeform = false
  var moving = false
  var layout = Layout(seed:0)
  var motion = Layout(seed:0)
  var tile = CGRect.zero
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
  override func mouseMoved(with event:NSEvent) {
    traceEvent(event,kind:"move")
  }
  override func mouseUp(with event:NSEvent) {
    traceEvent(event,kind:"up")
  }
  func traceEvent(_ event:NSEvent,kind:String) {
    guard traceDirectory != nil, !finished, turn>0 else { return }
    let p = convert(event.locationInWindow,from:nil)
    guard bounds.contains(p) else { return }
    emit(kind,["case":turn,"input":event.timestamp,"x":p.x,"y":p.y,
               "source":event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) ?? -1])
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
        config.width = v4 == nil ? 640 : 1280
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
    if traceDirectory != nil { writer.sync {} }
    emit(why, ["hits": hits, "misses": misses, "turn": turn, "deadline": deadline])
    if why == "complete" {
      if timedDual { window?.orderOut(nil) }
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
    if v4 != nil {
      guard timedDual || turn <= v4Count else { finish("complete"); return }
      do { try loadTrial() } catch { finish("bad_fixture"); return }
      drawTile(turn)
      return
    }
    if !shapes.isEmpty {
      guard turn <= shapes.count else { finish("complete"); return }
      tile = shapes[turn-1].witness
      drawTile(turn)
      return
    }
    if freeform {
      tile = layout.next(warmup:turn == 0)
      if moving, let window, let area = window.screen?.visibleFrame {
        guard area.width >= bounds.width, area.height >= bounds.height else { finish("missing_window"); return }
        let x = area.minX + CGFloat(motion.sample(Int(area.width - bounds.width)+1))
        let y = area.minY + CGFloat(motion.sample(Int(area.height - bounds.height)+1))
        window.setFrameOrigin(NSPoint(x:x,y:y))
      }
      drawTile(turn)
      return
    }
    let prev = square
    repeat {
      seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      square = Int(seed >> 56)
    } while prev == square
    tile = CGRect(x:(square % 16)*40, y:(square / 16)*40, width:40, height:40)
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
    if v4 != nil || !shapes.isEmpty {
      if !finished && (timedDual || turn > 0) && !shapes.isEmpty {
        shapes[currentShape].image.draw(in:bounds,from:.zero,operation:.copy,fraction:1,respectFlipped:true,hints:nil)
      }
      return
    }
    NSColor(srgbRed: 0.43, green: 0.51, blue: 0.61, alpha: 1).setFill()
    if !freeform {
      for i in 0..<16 {
        NSRect(x: i * 40, y: 0, width: 1, height: 640).fill()
        NSRect(x: 0, y: i * 40, width: 640, height: 1).fill()
      }
    }
    if !finished && turn >= 0 {
      NSColor(srgbRed: 0.32, green: 0.62, blue: 0.98, alpha: 1).setFill()
      tile.fill()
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
    if !shapes.isEmpty {
      guard shown > 0, event.timestamp >= shown, bounds.contains(p) else {
        emit("unscored_input",["turn":turn])
        return
      }
      let blue: Bool
      if v4 != nil {
        let i = Int(p.y*2)*1280 + Int(p.x*2)
        blue = (shapes[0].mask[4+i/8] & (128 >> (i%8))) != 0
      } else {
        blue = shapes[turn-1].mask[(Int(p.y)*640+Int(p.x))*4] > 205
      }
      if timedDual {
        emit("down",["turn":turn,"x":p.x,"y":p.y,"correct":blue,"shown":shown,"down":now,"input":event.timestamp])
        if turn > 0 {
          if blue { hits += 1 } else { misses += 1 }
        }
        if blue { next() }
        return
      }
      if blue { hits += 1 } else { misses += 1 }
      if traceDirectory != nil { traceEvent(event,kind:"input_source") }
      emit("down",["case":turn, "x":p.x, "y":p.y, "correct":blue,
                   "shown":shown, "down":now, "input":event.timestamp])
      next()
      return
    }
    let unit = bounds.width / 16
    let col = Int(p.x / unit)
    let row = Int(p.y / unit)
    let correct = shown > 0 && bounds.contains(p) && (freeform ? tile.contains(p) : row * 16 + col == square)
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
if CommandLine.arguments.contains("--check-layout") {
  var layout = Layout(seed:123)
  _ = layout.next(warmup:true)
  for _ in 0..<100 {
    var sizes = Set<Int>()
    for _ in 0..<4 {
      let last = layout.previous
      let box = layout.next(warmup:false)
      precondition(!box.intersects(last) && CGRect(x:0,y:0,width:640,height:640).contains(box))
      sizes.insert(Int(box.width))
    }
    precondition(sizes == [4,8,16,32])
  }
  print("400 targets OK")
  exit(0)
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
let mode = CommandLine.arguments.dropFirst(2).first
if mode == "--dual60" {
  guard CommandLine.arguments.count == 4 else { exit(2) }
  let dir=URL(fileURLWithPath:CommandLine.arguments[3])
  let count=try FileManager.default.contentsOfDirectory(atPath:dir.path).filter{$0.hasSuffix(".bits")}.count
  guard count>1 else { exit(2) }
  board.v4=dir
  board.v4Count=count
  board.timedDual=true
}
if mode == "--trace-shapes" || mode == "--v4" {
  guard CommandLine.arguments.count == 6,
        let n=Int(CommandLine.arguments[4]), n>0 else { exit(2) }
  let dest=URL(fileURLWithPath:CommandLine.arguments[5])
  try FileManager.default.createDirectory(at:dest,withIntermediateDirectories:false)
  board.traceDirectory=dest
  window.acceptsMouseMovedEvents=true
  let directory=URL(fileURLWithPath:CommandLine.arguments[3])
  if mode == "--v4" {
    board.v4=directory
    board.v4Count=n
    board.turn=(Int(CommandLine.arguments[1]) ?? 1)-1
    guard board.turn>=0 && board.turn<n else { exit(2) }
  } else {
    try board.loadShapes(directory,count:n)
  }
}
if mode == "--shapes" {
  guard CommandLine.arguments.count == 4 else { exit(2) }
  try board.loadShapes(URL(fileURLWithPath:CommandLine.arguments[3]))
}
board.moving = mode == "--moving"
board.freeform = board.moving || mode == "--fixed"
board.layout = Layout(seed:board.seed)
board.motion = Layout(seed:board.seed ^ 0xBD91F723)
window.contentView = board
window.makeKeyAndOrderFront(nil)
window.makeFirstResponder(board)
let glass = NSPanel(
  contentRect: NSRect(x: rect.maxX + 48, y: rect.minY, width: 640, height: 640),
  styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
)
if board.v4 == nil && board.shapes.isEmpty && !board.freeform && CommandLine.arguments.count > 2 && screen.frame.maxX >= rect.maxX + 688 {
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
app.run()
