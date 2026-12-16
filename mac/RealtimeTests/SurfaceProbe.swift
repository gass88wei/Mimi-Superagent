import AppKit
import QuartzCore

private let probeTitle = "Mimi Surface Probe"

private func emit(_ kind: String, _ fields: [String: Any] = [:]) {
  var row = fields
  row["kind"] = kind
  row["at"] = CACurrentMediaTime()
  FileHandle.standardOutput.write(try! JSONSerialization.data(withJSONObject: row) + Data([10]))
}

private final class ProbeWindow: NSWindow {
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { true }
}

private final class CounterView: NSView {
  private var count = 0

  override func draw(_ dirtyRect: NSRect) {
    NSColor(white: 0.88, alpha: 1).setFill()
    bounds.fill()
    let attributes: [NSAttributedString.Key: Any] = [
      .font: NSFont.monospacedDigitSystemFont(ofSize: 30, weight: .medium),
      .foregroundColor: count.isMultiple(of: 2) ? NSColor.black : NSColor.systemBlue
    ]
    let label = String(count) as NSString
    let size = label.size(withAttributes: attributes)
    label.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2),
      withAttributes: attributes)
  }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func mouseDown(with event: NSEvent) {
    let down = CACurrentMediaTime()
    count += 1
    needsDisplay = true
    emit("down", ["id": count, "down": down, "window": event.windowNumber, "pid": getpid()])
  }
  override func rightMouseDown(with event: NSEvent) { mouseDown(with: event) }
  override func otherMouseDown(with event: NSEvent) { mouseDown(with: event) }
}

@MainActor
private final class Driver {
  let pid: Int32
  let window: UInt32
  let surface: RTSurface
  let encoder = DispatchQueue(label: "probe.png")
  var active = false
  var source: RTFrame?
  var pending: RTFrame?
  var posted: Double?
  var down: Double?
  var completed = 0
  var encoding = 0

  init(_ pid: Int32, _ window: UInt32) {
    self.pid = pid
    self.window = window
    surface = RTSurface(pid: pid, windowID: window)
  }

  func valid() -> Bool {
    guard pid > 0, pid != getpid(), window != 0,
      let path = NSRunningApplication(processIdentifier: pid)?.executableURL,
      path.resolvingSymlinksInPath().path == Bundle.main.executableURL?.resolvingSymlinksInPath().path,
      let rows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, 0) as? [[String: Any]]
    else { return false }
    return rows.contains {
      $0[kCGWindowNumber as String] as? UInt32 == window &&
      $0[kCGWindowOwnerPID as String] as? Int32 == pid &&
      $0[kCGWindowName as String] as? String == probeTitle
    }
  }

  func finish(_ reason: String) -> Never {
    surface.cancel()
    emit("stop", ["reason": reason, "completed": completed])
    exit(reason == "complete" ? 0 : 1)
  }

  func start() async {
    guard valid() else { finish("target") }
    DispatchQueue.global().async { [self] in
      while let line = readLine() {
        DispatchQueue.main.async { self.ack(line) }
      }
      DispatchQueue.main.async { self.finish("cancel") }
    }
    do {
      try await surface.start(onFrame: { [self] frame in
        DispatchQueue.main.async { self.observe(frame) }
      }, onStop: { [self] reason in
        DispatchQueue.main.async { self.finish(reason) }
      })
      active = true
      advance()
    } catch { finish(String(describing: error)) }
  }

  func ack(_ line: String) {
    guard let row = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
      row["kind"] as? String == "down", row["pid"] as? Int32 == pid,
      row["window"] as? UInt32 == window, row["id"] as? Int == completed + 1,
      down == nil, let posted, let time = row["down"] as? Double,
      time >= posted, time <= CACurrentMediaTime()
    else { finish("unexpected_input") }
    down = time
    emit("ack", ["id": completed + 1, "down": time])
    advance()
  }

  func observe(_ frame: RTFrame) {
    emit("frame", ["seq": frame.seq, "shown": frame.shown, "received": frame.received])
    guard completed < 10 else { return }
    if let source {
      guard frame.width == source.width, frame.height == source.height else { finish("resize") }
      guard let posted, frame.shown >= posted, frame.changed(from: source) else { return }
    }
    pending = frame
    advance()
  }

  func advance() {
    guard active, let frame = pending else { return }
    if source != nil {
      guard let down, frame.shown >= down else { return }
      completed += 1
    }
    guard valid() else { finish("target_lost") }
    pending = nil
    source = frame
    posted = nil
    down = nil
    let id = completed
    emit("selected", ["id": id, "seq": frame.seq])
    encoding += 1
    encoder.async { [self] in
      let start = CACurrentMediaTime()
      let bytes = try? frame.png().count
      let end = CACurrentMediaTime()
      DispatchQueue.main.async {
        guard let bytes else { self.finish("encoding") }
        emit("png", ["id": id, "start": start, "end": end, "bytes": bytes])
        self.encoding -= 1
        if self.completed == 10 && self.encoding == 0 { self.finish("complete") }
      }
    }
    guard id < 10 else { return }
    do {
      try surface.post(x: frame.width / 2, y: frame.height / 2, source: frame) { ok, time in
        guard ok else { self.finish("post_denied") }
        self.posted = time
        emit("post", ["id": id + 1, "posted": time])
      }
    } catch { finish(String(describing: error)) }
  }
}

@main @MainActor
private enum SurfaceProbe {
  static func main() {
    let args = CommandLine.arguments
    let app = NSApplication.shared
    DispatchQueue.main.asyncAfter(deadline: .now() + 15) { emit("timeout"); exit(1) }
    if args.count == 4, args[1] == "driver", let pid = Int32(args[2]), let id = UInt32(args[3]) {
      app.setActivationPolicy(.prohibited)
      let driver = Driver(pid, id)
      Task { await driver.start() }
      app.run()
    } else if args == [args[0], "app"] {
      app.setActivationPolicy(.regular)
      let window = ProbeWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 640),
        styleMask: .borderless, backing: .buffered, defer: false)
      window.title = probeTitle
      window.contentView = CounterView(frame: window.contentLayoutRect)
      window.center()
      window.makeKeyAndOrderFront(nil)
      app.activate()
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
        emit("ready", ["pid": getpid(), "window": window.windowNumber])
      }
      withExtendedLifetime(window) { app.run() }
    } else { exit(2) }
  }
}
