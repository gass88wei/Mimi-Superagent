#if MIMI_REALTIME
import Foundation
import AppKit
import ScreenCaptureKit
import CoreGraphics
import QuartzCore
import ImageIO

@available(macOS 14.0, *)
fileprivate enum SurfaceError: Error {
  case configuration, target, captureAccess, postAccess, monitor, inactive, invalidClick, encoding
}

@available(macOS 14.0, *)
struct RTCaptureMode {
  let fps: Int32
  let adaptive: Bool
  let pooled: Bool
  let retain: Bool

  init(_ env: [String: String]) throws {
    let rate = env["MIMI_RT_FPS"] ?? "native"
    let buffer = env["MIMI_RT_BUFFER"] ?? "copy"
    guard ["copy", "pool", "retain"].contains(buffer) else { throw SurfaceError.configuration }
    if rate == "native" || rate == "adaptive" { fps = 0 }
    else if let n = Int32(rate), n > 0, String(n) == rate { fps = n }
    else { throw SurfaceError.configuration }
    adaptive = rate == "adaptive"
    retain = buffer == "retain"
    pooled = buffer == "pool" || retain
  }

  func deliver(_ frame: RTFrame, after previous: RTFrame?) -> Bool {
    guard adaptive, let previous else { return true }
    return frame.shown - previous.shown >= 1.0 / 30 || frame.changed(from: previous)
  }
}

// Only owned memory enters the pool. Data and its image providers retain each
// slot until the last reader releases it, possibly on a different queue.
@available(macOS 14.0, *)
final class RTSnapshotPool: @unchecked Sendable {
  private let lock = NSLock()
  private var idle: [UnsafeMutableRawPointer] = []
  private var size = 0
  private var allocated = 0

  deinit { for pointer in idle { pointer.deallocate() } }

  // Shared across surfaces, including readers surviving a stream restart.
  private static let pin = DispatchSemaphore(value: 1)

  func capture(_ image: CVPixelBuffer, mode: RTCaptureMode) -> Data? {
    let height = CVPixelBufferGetHeight(image), stride = CVPixelBufferGetBytesPerRow(image)
    guard height > 0, stride > 0, stride <= Int.max / height,
      CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_32BGRA,
      CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess else { return nil }
    var transferred = false
    defer {
      if !transferred { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
    }
    guard let base = CVPixelBufferGetBaseAddress(image) else { return nil }
    let count = stride * height
    if mode.retain && Self.pin.wait(timeout: .now()) == .success {
      transferred = true
      // Strong capture keeps the backing store alive until the last Data reader.
      return Data(bytesNoCopy: base, count: count, deallocator: .custom { [image] _, _ in
        CVPixelBufferUnlockBaseAddress(image, .readOnly)
        RTSnapshotPool.pin.signal()
      })
    }
    return mode.pooled ? snapshot(base, count: count) : Data(bytes: base, count: count)
  }

  func snapshot(_ source: UnsafeRawPointer, count: Int) -> Data {
    let slot: UnsafeMutableRawPointer? = lock.withLock {
      if size != count {
        allocated -= idle.count
        for pointer in idle { pointer.deallocate() }
        idle.removeAll()
        size = count
      }
      if let pointer = idle.popLast() { return pointer }
      guard allocated < 4 else { return nil }
      allocated += 1
      return .allocate(byteCount: count, alignment: 64)
    }
    // Never wait on a reader while holding a stream buffer.
    guard let slot else { return Data(bytes: source, count: count) }
    slot.copyMemory(from: source, byteCount: count)
    return Data(bytesNoCopy: slot, count: count, deallocator: .custom { [self] pointer, length in
      lock.withLock {
        if size == length { idle.append(pointer) }
        else { allocated -= 1; pointer.deallocate() }
      }
    })
  }
}

@available(macOS 14.0, *)
struct RTFrame: @unchecked Sendable {
  let seq: Int
  let shown: Double
  let received: Double
  let width: Int
  let height: Int
  fileprivate let binding: UUID
  fileprivate let stride: Int
  fileprivate let pixels: Data
  var captureBounds: CGRect = .null
  var displayBounds: CGRect = .null
  func sameGeometry(as other: RTFrame) -> Bool {
    binding == other.binding && width == other.width && height == other.height &&
      captureBounds == other.captureBounds && displayBounds == other.displayBounds
  }

  #if MIMI_FRAME_TESTS
  static func fixture(seq: Int, shown: Double, width: Int, height: Int,
    binding: UUID, stride: Int, pixels: Data) -> Self {
    precondition(width > 0 && height > 0 && stride >= width * 4 && pixels.count == stride * height)
    return Self(seq: seq, shown: shown, received: shown, width: width, height: height,
      binding: binding, stride: stride, pixels: pixels)
  }
  #endif

  func sameCapture(as other: RTFrame) -> Bool {
    // Inline Data exposes temporary addresses. Treat tiny frames as cache misses.
    guard sameGeometry(as:other), seq == other.seq, shown == other.shown,
      received == other.received, width == other.width, height == other.height,
      stride == other.stride, pixels.count > 15 else { return false }
    return pixels.withUnsafeBytes { (a: UnsafeRawBufferPointer) in
      other.pixels.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
        a.baseAddress == b.baseAddress
      }
    }
  }

  func withBGRA(_ body: (UnsafeBufferPointer<UInt8>,Int) -> Void) {
    pixels.withUnsafeBytes { body($0.bindMemory(to:UInt8.self),stride) }
  }

  func cgImage() throws -> CGImage {
    guard let provider = CGDataProvider(data: pixels as CFData),
      let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: stride, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: [.byteOrder32Little, CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue)],
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    else { throw SurfaceError.encoding }
    return image
  }

  func png() throws -> Data {
    let image = try cgImage()
    let output = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil)
    else { throw SurfaceError.encoding }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw SurfaceError.encoding }
    return output as Data
  }

  fileprivate func contains(_ x: Int, _ y: Int) -> Bool {
    (0..<width).contains(x) && (0..<height).contains(y)
  }

  func agrees(with newer: RTFrame, x: Int, y: Int) -> Bool {
    guard contains(x, y), sameGeometry(as:newer),
      seq <= newer.seq, shown <= newer.shown else { return false }
    if seq == newer.seq { return true }
    let left = max(0, x - 16)
    return matches(newer, left, min(width, x + 17), max(0, y - 16), min(height, y + 17))
  }

  func changed(from old: RTFrame) -> Bool {
    !sameGeometry(as:old) ||
      !matches(old, 0, width, 0, height)
  }

  func changedRegion(from old: RTFrame) -> CGRect? {
    guard sameGeometry(as:old) else {
      return CGRect(x: 0, y: 0, width: width, height: height)
    }
    var left = width, right = 0, top = height, bottom = 0
    // Reject clean tiles using the same SIMD predicate as click validation.
    // Refine only edges that can expand the accumulated rectangle.
    for y in Swift.stride(from: 0, to: height, by: 32) {
      let endY = min(height, y + 32)
      for x in Swift.stride(from: 0, to: width, by: 64) {
        let endX = min(width, x + 64)
        if matches(old, x, endX, y, endY) { continue }
        var t = y, b = endY, l = x, r = endX
        while t < top && matches(old, x, endX, t, t + 1) { t += 1 }
        while b > bottom && matches(old, x, endX, b - 1, b) { b -= 1 }
        while l < left && matches(old, l, l + 1, t, b) { l += 1 }
        while r > right && matches(old, r - 1, r, t, b) { r -= 1 }
        left = min(left, l)
        right = max(right, r)
        top = min(top, t)
        bottom = max(bottom, b)
      }
    }
    guard right > left else { return nil }
    return CGRect(x: left, y: top, width: right - left, height: bottom - top)
  }

  private static let rgbTolerance = SIMD16<UInt8>(2, 2, 2, 0, 2, 2, 2, 0, 2, 2, 2, 0, 2, 2, 2, 0)

  private func matches(_ other: RTFrame, _ left: Int, _ right: Int, _ top: Int, _ bottom: Int) -> Bool {
    // Capture is BGRA8. Ignore only small RGB fluctuations relative to the source.
    let limit = Self.rgbTolerance
    let bytes = (right - left) * 4
    return pixels.withUnsafeBytes { (a: UnsafeRawBufferPointer) in
      other.pixels.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
        for row in top..<bottom {
          let p = a.baseAddress!.advanced(by: row * stride + left * 4)
          let q = b.baseAddress!.advanced(by: row * other.stride + left * 4)
          if memcmp(p, q, bytes) == 0 { continue }
          var offset = 0
          while offset + 16 <= bytes {
            let u = p.loadUnaligned(fromByteOffset: offset, as: SIMD16<UInt8>.self)
            let v = q.loadUnaligned(fromByteOffset: offset, as: SIMD16<UInt8>.self)
            let delta = (u &- v).replacing(with: v &- u, where: u .< v)
            if any(delta .> limit) { return false }
            offset += 16
          }
          while offset < bytes {
            let u = p.load(fromByteOffset: offset, as: UInt8.self)
            let v = q.load(fromByteOffset: offset, as: UInt8.self)
            if abs(Int(u) - Int(v)) > (offset % 4 == 3 ? 0 : 2) { return false }
            offset += 1
          }
        }
        return true
      }
    }
  }
}

@available(macOS 14.0, *)
final class RTSurface: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
  private let mode = try? RTCaptureMode(ProcessInfo.processInfo.environment)
  private let pool = RTSnapshotPool()
  private let pid: Int32
  private let windowID: UInt32
  private let displayID: CGDirectDisplayID?
  private let workspace: [UInt32:Int32]
  private var workspaceFrames = [UInt32:CGRect]() // frozen before starting capture
  private var keyboardWindow: UInt32? // main thread, set by a directed click
  private let onDemand, gridOnly, grounding: Bool
  private let deadline: @Sendable () -> Double?
  private var snapshotSource: (SCContentFilter, SCStreamConfiguration)?
  private var generation = 0
  private let binding = UUID()
  private let marker = Int64.random(in: 1...Int64.max)
  private let capture = DispatchQueue(label: "mimi.surface.capture", qos: .userInteractive)
  private let input = DispatchQueue(label: "mimi.surface.input", qos: .userInteractive)
  private let lock = NSLock()
  private var closed = false
  private var started = false
  private var active = false
  private var bounds = CGRect.zero
  private var latest: RTFrame?
  private var stream: SCStream?
  private var observer: DispatchSourceTimer?
  private var frameHandler: ((RTFrame) -> Void)?
  private var stopHandler: ((String) -> Void)?
  // Main run loop only.
  private var tap: CFMachPort?

  init(pid: Int32, windowID: UInt32, displayID: CGDirectDisplayID? = nil, onDemand: Bool = false, gridOnly: Bool = false, grounding: Bool = false, workspace: [UInt32:Int32] = [:],
       deadline: @escaping @Sendable () -> Double? = { nil }) {
    self.deadline = deadline
    self.gridOnly = gridOnly
    self.grounding = gridOnly && grounding
    self.displayID = displayID
    self.workspace = workspace
    self.onDemand = onDemand
    self.pid = pid
    self.windowID = windowID
    super.init()
  }

  @MainActor private func monitor() throws {
    guard !lock.withLock({ closed }) else { throw SurfaceError.inactive }
    let types: [CGEventType] = workspace.isEmpty ? [.keyDown, .keyUp, .flagsChanged, .mouseMoved, .scrollWheel,
      .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown,
      .otherMouseUp, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged] : [.keyDown]
    let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
    guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
      options: .listenOnly, eventsOfInterest: mask, callback: { _, type, event, context in
        let surface = Unmanaged<RTSurface>.fromOpaque(context!).takeUnretainedValue()
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
          surface.finish("monitor_lost")
        } else if event.getIntegerValueField(.eventSourceUserData) != surface.marker {
          if surface.workspace.isEmpty || (type == .keyDown && event.getIntegerValueField(.keyboardEventKeycode) == 53) {
            surface.finish("takeover")
          }
        }
        return Unmanaged.passUnretained(event)
      }, userInfo: Unmanaged.passUnretained(self).toOpaque()),
      let source = CFMachPortCreateRunLoopSource(nil, port, 0)
    else { throw SurfaceError.monitor }
    tap = port
    CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    CGEvent.tapEnable(tap: port, enable: true)
  }

  func start(onFrame: @escaping (RTFrame) -> Void, onStop: @escaping (String) -> Void) async throws {
    guard let mode else { throw SurfaceError.configuration }
    guard CGPreflightScreenCaptureAccess() else { throw SurfaceError.captureAccess }
    guard CGPreflightPostEventAccess() else { throw SurfaceError.postAccess }
    try lock.withLock {
      guard !started, !closed else { throw SurfaceError.inactive }
      started = true
      frameHandler = onFrame
      stopHandler = onStop
    }
    do {
      guard workspace.isEmpty || (displayID != nil && !gridOnly) else { throw SurfaceError.configuration }
      try await monitor()
      let list = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
      let filter: SCContentFilter
      let rect: CGRect
      if let displayID {
        guard let display = list.displays.first(where: { $0.displayID == displayID }) else { throw SurfaceError.target }
        rect = CGDisplayBounds(displayID)
        if !workspace.isEmpty {
          let targets = list.windows.filter { window in
            guard let owner = workspace[window.windowID], owner > 0, owner != getpid() else { return false }
            return window.owningApplication?.processID == owner && rect.contains(window.frame)
          }
          guard targets.count == workspace.count else { throw SurfaceError.target }
          workspaceFrames = Dictionary(uniqueKeysWithValues: targets.map { ($0.windowID,$0.frame) })
          filter = SCContentFilter(display: display, including: targets)
          if #available(macOS 14.2, *) { filter.includeMenuBar = false }
        } else {
          // The feedback HUD must never become evidence for the model.
          let own = list.applications.filter { $0.processID == getpid() }
          guard !own.isEmpty else { throw SurfaceError.target }
          filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
          if #available(macOS 14.2, *) { filter.includeMenuBar = true }
        }
      } else {
        guard pid > 0, windowID != 0,
          let target = list.windows.first(where: { $0.windowID == windowID && $0.owningApplication?.processID == pid })
        else { throw SurfaceError.target }
        rect = target.frame
        filter = SCContentFilter(desktopIndependentWindow: target)
      }
      guard rect.width >= 1, rect.height >= 1, valid(rect) else { throw SurfaceError.target }
      let config = SCStreamConfiguration()
      // The independent board scores in its 640-point coordinates. Everywhere
      // else retain the native capture resolution until explicit user scaling.
      let scale: CGFloat = gridOnly && !grounding ? 1 : CGFloat(filter.pointPixelScale)
      guard scale.isFinite, scale > 0 else { throw SurfaceError.configuration }
      config.width = max(1, Int((rect.width * scale).rounded()))
      config.height = max(1, Int((rect.height * scale).rounded()))
      config.minimumFrameInterval = mode.fps == 0 ? .zero : CMTime(value: 1, timescale: mode.fps)
      config.pixelFormat = kCVPixelFormatType_32BGRA
      config.showsCursor = false
      config.ignoreShadowsSingleWindow = true
      let session = onDemand ? nil : SCStream(filter: filter, configuration: config, delegate: self)
      try session?.addStreamOutput(self, type: .screen, sampleHandlerQueue: capture)
      try lock.withLock {
        guard !closed else { throw SurfaceError.inactive }
        bounds = rect
        if onDemand { snapshotSource = (filter, config) }
        stream = session
      }
      if onDemand { try await snapshot() }
      else { try await session?.startCapture() }
      let timer = DispatchSource.makeTimerSource(queue: input)
      timer.schedule(deadline: .now(), repeating: .milliseconds(250))
      timer.setEventHandler { [weak self] in
        guard let self else { return }
        if self.grounding ? self.taskBounds(rect) == nil : !self.valid(rect) { self.finish("target_lost") }
      }
      timer.resume()
      let cancelled = lock.withLock {
        if closed { return true }
        observer = timer
        active = true
        return false
      }
      if cancelled {
        timer.cancel()
        try? await session?.stopCapture()
        throw SurfaceError.inactive
      }
    } catch {
      stop()
      throw error
    }
  }

  func invalidatePending() { lock.withLock { generation += 1 } }

  @discardableResult func snapshot() async throws -> Int? {
    guard let (filter, config) = lock.withLock({ snapshotSource }) else { throw SurfaceError.inactive }
    let requested = CACurrentMediaTime()
    let sample = try await SCScreenshotManager.captureSampleBuffer(contentFilter: filter, configuration: config)
    try Task.checkCancellation()
    guard let image = sample.imageBuffer else { throw SurfaceError.encoding }
    let now = CACurrentMediaTime()
    let shown = Self.displayTime(sample) ?? now
    // The stream and an independent post-click observation share one
    // sequence allocator. Never regress to an older pixel buffer.
    return try capture.sync {
      if let previous = lock.withLock({ latest }), previous.shown > shown {
        if previous.received >= requested { return previous.seq }
        throw SurfaceError.encoding
      }
      guard accept(image, shown: shown, received: now, explicit: true) else { throw SurfaceError.encoding }
      return lock.withLock { latest?.seq }
    }
  }

  func cancel() { finish(nil) }
  func stop() { finish(nil) }

  private func finish(_ reason: String?) {
    lock.lock()
    guard !closed else { lock.unlock(); return }
    closed = true
    let notify = stopHandler
    let running = active ? stream : nil
    observer?.cancel()
    observer = nil
    stream = nil
    snapshotSource = nil
    latest = nil
    frameHandler = nil
    stopHandler = nil
    lock.unlock()
    DispatchQueue.main.async { [self] in
      if let tap { CFMachPortInvalidate(tap) }
      tap = nil
    }
    running?.stopCapture(completionHandler: nil)
    if let reason { notify?(reason) }
  }

  func stream(_ stream: SCStream, didStopWithError error: Error) { finish("capture_error") }

  private static func displayTime(_ sample: CMSampleBuffer) -> Double? {
    guard let meta = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
      as? [[SCStreamFrameInfo:Any]])?.first,
      let raw = meta[.displayTime] as? UInt64, raw > 0 else { return nil }
    var info = mach_timebase_info_data_t()
    mach_timebase_info(&info)
    return Double(raw) * Double(info.numer) / Double(info.denom) / 1e9
  }

  func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
    let received = CACurrentMediaTime()
    guard type == .screen, let image = sample.imageBuffer,
      let meta = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
        as? [[SCStreamFrameInfo: Any]])?.first,
      let status = meta[.status] as? Int, status == SCFrameStatus.complete.rawValue,
      let shown = Self.displayTime(sample) else { return }
    _ = accept(image, shown: shown, received: received)
  }

  private func accept(_ image: CVPixelBuffer, shown: Double, received: Double, explicit: Bool = false) -> Bool {
    guard let mode else { return false }
    let width = CVPixelBufferGetWidth(image), height = CVPixelBufferGetHeight(image)
    let stride = CVPixelBufferGetBytesPerRow(image)
    guard width > 0, height > 0, width <= stride / 4,
      let data = pool.capture(image, mode: mode) else { return false }
    // The serial capture queue is the only producer. Keep diff work off the posting lock.
    let previous = lock.withLock { latest }
    guard shown >= (previous?.shown ?? 0) else { return false }
    var frame = RTFrame(seq: (previous?.seq ?? 0) + 1, shown: shown, received: received,
      width: width, height: height, binding: binding, stride: stride, pixels: data)
    let initialBounds = lock.withLock { bounds }
    guard let captureBounds = taskBounds(initialBounds) else { return false }
    frame.captureBounds = captureBounds
    frame.displayBounds = CGDisplayBounds(displayID ?? CGMainDisplayID())
    guard explicit || onDemand || mode.deliver(frame, after: previous) else { return false }
    lock.lock()
    guard !closed else { lock.unlock(); return false }
    latest = frame
    let handler = frameHandler
    lock.unlock()
    handler?(frame)
    return true
  }

  private static func systemSurface(bundle: String?, layer: Int, area: CGRect, display: CGRect) -> Bool {
    area == display && ((layer == 23 && bundle == "com.apple.notificationcenterui") ||
      (layer == 20 && bundle == "com.apple.dock"))
  }

  // Preserve the display-space z order of the capture allowlist. A PID
  // alone is insufficient when the same application owns another window.
  private func workspaceWindows() -> [UInt32]? {
    guard let rows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID)
      as? [[String:Any]] else { return nil }
    var ordered = [UInt32]()
    for row in rows {
      guard let id = row[kCGWindowNumber as String] as? UInt32, let owner = workspace[id] else { continue }
      guard row[kCGWindowOwnerPID as String] as? Int32 == owner,
            row[kCGWindowLayer as String] as? Int == 0,
            (row[kCGWindowAlpha as String] as? Double ?? 0) > 0,
            let bounds = row[kCGWindowBounds as String] as? NSDictionary,
            let area = CGRect(dictionaryRepresentation: bounds), workspaceFrames[id] == area else { return nil }
      ordered.append(id)
    }
    return ordered.count == workspace.count ? ordered : nil
  }

  private func taskWindow(at point: CGPoint) -> UInt32? {
    guard let id = workspaceWindows()?.first(where: { workspaceFrames[$0]?.contains(point) == true }),
          let owner = workspace[id],
          let list = CGWindowListCopyWindowInfo(.optionOnScreenOnly,kCGNullWindowID) as? [[String:Any]]
    else { return nil }
    for row in list where row[kCGWindowOwnerPID as String] as? Int32 == owner {
      guard let bounds = row[kCGWindowBounds as String] as? NSDictionary,
            let area = CGRect(dictionaryRepresentation:bounds) else { return nil }
      if area.contains(point) { return row[kCGWindowNumber as String] as? UInt32 == id ? id : nil }
    }
    return nil
  }

  private func sendToTask(_ event: CGEvent, window: UInt32, owner: Int32, keyboard: Bool = false) {
    if !keyboard {
      event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value:Int64(window))
      event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value:Int64(window))
    }
    event.postToPid(owner)
  }

  // The benchmark may translate its own window only between targets.
  // Read its current origin immediately before mapping a local click.
  // valid(_:at:) repeats the bounds and occlusion check before posting.
  private func taskBounds(_ original: CGRect) -> CGRect? {
    guard grounding else { return original }
    guard let row = (CGWindowListCopyWindowInfo(.optionIncludingWindow,windowID) as? [[String:Any]])?.first,
          row[kCGWindowNumber as String] as? UInt32 == windowID,
          row[kCGWindowOwnerPID as String] as? Int32 == pid,
          row[kCGWindowIsOnscreen as String] as? Bool == true,
          let data = row[kCGWindowBounds as String] as? NSDictionary,
          let area = CGRect(dictionaryRepresentation:data), area.size == original.size else { return nil }
    return area
  }

  // Front to back. Even a recognized display surface needs a separate mouse-down hit test.
  private func valid(_ rect: CGRect, at point: CGPoint? = nil, unobstructed: Bool = false) -> Bool {
    if let displayID {
      return (workspace.isEmpty || workspaceWindows() != nil) && CGDisplayIsActive(displayID) != 0 && CGDisplayBounds(displayID) == rect &&
        (point.map { rect.contains($0) } ?? true)
    }
    guard let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID)
      as? [[String: Any]] else { return false }
    for window in windows {
      guard let dict = window[kCGWindowBounds as String] as? NSDictionary,
        let area = CGRect(dictionaryRepresentation: dict) else { return false }
      if window[kCGWindowNumber as String] as? UInt32 == windowID {
        return window[kCGWindowOwnerPID as String] as? Int32 == pid && rect == area &&
          (window[kCGWindowAlpha as String] as? Double ?? 0) > 0
      }
      if let point, area.contains(point) || (unobstructed && area.intersects(rect)) {
        var display = CGDirectDisplayID()
        var count: UInt32 = 0
        guard let layer = window[kCGWindowLayer as String] as? Int,
          let owner = window[kCGWindowOwnerPID as String] as? Int32,
          CGGetDisplaysWithPoint(point, 1, &display, &count) == .success, count == 1,
          Self.systemSurface(bundle: NSRunningApplication(processIdentifier: owner)?.bundleIdentifier,
            layer: layer, area: area, display: CGDisplayBounds(display))
        else { return false }
      }
    }
    return false
  }

  private static let keys: [String: CGKeyCode] = [
    "a":0,"s":1,"d":2,"f":3,"h":4,"g":5,"z":6,"x":7,"c":8,"v":9,"b":11,
    "q":12,"w":13,"e":14,"r":15,"y":16,"t":17,"1":18,"2":19,"3":20,"4":21,
    "6":22,"5":23,"=":24,"9":25,"7":26,"-":27,"8":28,"0":29,"]":30,"o":31,
    "u":32,"[":33,"i":34,"p":35,"return":36,"enter":36,"l":37,"j":38,"'":39,
    "k":40,";":41,"\\":42,",":43,"/":44,"n":45,"m":46,".":47,"tab":48,
    "space":49," ":49,"`":50,"backspace":51,"escape":53,"esc":53,"home":115,
    "pageup":116,"delete":117,"end":119,"pagedown":121,"left":123,"right":124,
    "down":125,"up":126,"arrowleft":123,"arrowright":124,"arrowdown":125,"arrowup":126
  ]

  static func key(_ command: RTCommand, desktop: Bool = false) -> (CGKeyCode, CGEventFlags)? {
    guard let code = keys[command.text.lowercased()] else { return nil }
    var flags = CGEventFlags()
    for name in command.modifiers {
      switch name.lowercased() {
      case "shift": flags.insert(.maskShift)
      case "cmd", "command", "meta": flags.insert(.maskCommand)
      case "alt", "option": flags.insert(.maskAlternate)
      case "ctrl", "control": flags.insert(.maskControl)
      default: return nil
      }
    }
    // A display session permits cross-application input. A window session
    // cannot transfer its authorization to a different foreground app.
    if desktop { return (code, flags) }
    let chord = flags.subtracting(.maskShift)
    if chord == .maskCommand {
      guard [0,6,123,124,125,126].contains(code) else { return nil }
    } else if chord == .maskAlternate {
      guard [51,117,123,124,125,126].contains(code) else { return nil }
    } else if chord == .maskControl {
      guard [0,2,3,11,14].contains(code) else { return nil }
    } else if !chord.isEmpty { return nil }
    return (code, flags)
  }

  static func accepts(_ c: RTCommand, source: RTFrame, latest: RTFrame, desktop: Bool = false) -> Bool {
    if c.op != "pressKey" && !c.modifiers.isEmpty { return false }
    switch c.op {
    case "typeText","pressKey":
      // Pixel animations do not identify the input recipient. Window/focus
      // identity is checked again on the main actor before each key packet.
      guard source.binding == latest.binding, source.seq <= latest.seq, source.shown <= latest.shown,
            source.width == latest.width, source.height == latest.height else { return false }
      if c.op == "pressKey" { return key(c, desktop: desktop) != nil }
      return !c.text.isEmpty && !c.text.utf8.contains(0)
    case "drag":
      guard source.agrees(with: latest, x: c.x2, y: c.y2),
        c.x != c.x2 || c.y != c.y2 else { return false }
    case "scroll":
      guard Int32(exactly: c.dx) != nil, Int32(exactly: c.dy) != nil,
        c.dx != 0 || c.dy != 0 else { return false }
    case "click","doubleClick","rightClick","move": break
    default: return false
    }
    return source.agrees(with: latest, x: c.x, y: c.y)
  }

  // AX does not expose a public CGWindowID. Require an unambiguous geometry
  // match and a focused child of the same AX window.
  @MainActor private func focused(_ rect: CGRect, matching expected: UInt32? = nil) -> AXUIElement? {
    let expected = workspace.isEmpty ? expected : (expected ?? keyboardWindow)
    let taskPID = expected.flatMap { workspace[$0] }
    guard let pid = workspace.isEmpty ? (displayID == nil ? self.pid : NSWorkspace.shared.frontmostApplication?.processIdentifier) : taskPID,
          pid > 0, pid != getpid() else { return nil }
    let app = AXUIElementCreateApplication(pid)
    func attribute(_ item: AXUIElement, _ name: String) -> CFTypeRef? {
      var value: CFTypeRef?
      guard AXUIElementCopyAttributeValue(item, name as CFString, &value) == .success else { return nil }
      return value
    }
    var origin = CGPoint.zero, size = CGSize.zero
    guard let window = attribute(app, kAXFocusedWindowAttribute),
      CFGetTypeID(window) == AXUIElementGetTypeID(),
      let child = attribute(app, kAXFocusedUIElementAttribute),
      CFGetTypeID(child) == AXUIElementGetTypeID(),
      let parent = attribute(child as! AXUIElement, kAXWindowAttribute), CFEqual(parent, window),
      let p = attribute(window as! AXUIElement, kAXPositionAttribute),
      let s = attribute(window as! AXUIElement, kAXSizeAttribute),
      CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID(),
      AXValueGetValue(p as! AXValue, .cgPoint, &origin),
      AXValueGetValue(s as! AXValue, .cgSize, &size), (displayID == nil ? CGRect(origin: origin, size: size) == rect :
        rect.contains(CGRect(origin: origin, size: size))),
      let list = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]]
    else { return nil }
    if let expected {
      let geometry = CGRect(origin: origin, size: size)
      let matching = list.compactMap { row -> UInt32? in
        guard row[kCGWindowOwnerPID as String] as? Int32 == pid,
              row[kCGWindowLayer as String] as? Int == 0,
              let data = row[kCGWindowBounds as String] as? NSDictionary,
              CGRect(dictionaryRepresentation:data) == geometry else { return nil }
        return row[kCGWindowNumber as String] as? UInt32
      }
      guard matching == [expected] else { return nil }
    }
    if displayID != nil { return (child as! AXUIElement) }
    for item in list where item[kCGWindowOwnerPID as String] as? Int32 == pid &&
      item[kCGWindowNumber as String] as? UInt32 != windowID {
      guard let d = item[kCGWindowBounds as String] as? NSDictionary,
        let area = CGRect(dictionaryRepresentation: d), area != rect else { return nil }
    }
    return (child as! AXUIElement)
  }

  var desktop: Bool { displayID != nil }
  var canPipelineClicks: Bool { !gridOnly }

  // For pipelining only. An ordinary cross-app click is still possible on
  // the ordered path, but never treat a change of foreground window as independent.
  @MainActor private func foregroundWindow(at point: CGPoint) -> UInt32? {
    if !workspace.isEmpty { return taskWindow(at:point) }
    let screen = NSPoint(x:point.x, y:CGDisplayBounds(CGMainDisplayID()).height-point.y)
    guard let id = UInt32(exactly:NSWindow.windowNumber(at:screen, belowWindowWithWindowNumber:0)), id > 0,
          let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid(),
          let row = (CGWindowListCopyWindowInfo(.optionIncludingWindow,id) as? [[String:Any]])?.first,
          row[kCGWindowOwnerPID as String] as? Int32 == app.processIdentifier,
          row[kCGWindowLayer as String] as? Int == 0,
          row[kCGWindowIsOnscreen as String] as? Bool == true else { return nil }
    let rect = lock.withLock { bounds }
    guard focused(rect,matching:id) != nil else { return nil }
    return id
  }

  @MainActor func clickScope(_ command: RTCommand, source: RTFrame) -> UInt32? {
    guard canPipelineClicks, command.op == "click", source.binding == binding,
          source.contains(command.x, command.y) else { return nil }
    let rect = lock.withLock { bounds }
    let point = CGPoint(x:rect.minX+(CGFloat(command.x)+0.5)*rect.width/CGFloat(source.width),
                        y:rect.minY+(CGFloat(command.y)+0.5)*rect.height/CGFloat(source.height))
    guard valid(rect,at:point) else { return nil }
    return foregroundWindow(at:point)
  }

  @MainActor func keyboardGuard() -> @MainActor () -> Bool {
    let rect = lock.withLock { bounds }
    let initial = focused(rect)
    let target = keyboardWindow
    return { [weak self] in
      guard let self, target == self.keyboardWindow, let initial, let current = self.focused(rect) else { return false }
      return CFEqual(initial, current)
    }
  }

  func post(command c: RTCommand, source: RTFrame, clickWindow: UInt32? = nil,
            focusGuard: (@MainActor () -> Bool)? = nil,
            motion: @escaping @MainActor (Double, Double, String, Double) -> Void = { _,_,_,_ in },
            completion: @escaping (Bool, Double) -> Void) throws {
    if c.op == "click" && c.modifiers.isEmpty {
      try plainClick(x:c.x, y:c.y, source:source, clickWindow:clickWindow, spatial:c.spatial, completion:completion)
      return
    }
    let (rect, ticket) = try lock.withLock {
      guard !closed, source.binding == binding, let latest,
        Self.accepts(c, source: source, latest: latest, desktop: self.displayID != nil && self.workspace.isEmpty) else { throw SurfaceError.invalidClick }
      return (bounds, generation)
    }
    DispatchQueue.main.async { [self] in
      let keyboard = c.op == "typeText" || c.op == "pressKey"
      let focus = keyboard ? focused(rect) : nil
      func point(_ x: Int, _ y: Int) -> CGPoint {
        CGPoint(x: rect.minX + (CGFloat(x) + 0.5) * rect.width / CGFloat(source.width),
          y: rect.minY + (CGFloat(y) + 0.5) * rect.height / CGFloat(source.height))
      }
      let start = keyboard ? CGPoint(x: rect.midX, y: rect.midY) : point(c.x, c.y)
      let end = c.op == "drag" ? point(c.x2, c.y2) : start
      let route = workspace.isEmpty ? nil : (keyboard ? keyboardWindow : taskWindow(at:start))
      let owner = route.flatMap { workspace[$0] }
      guard workspace.isEmpty || (owner != nil && (keyboard || taskWindow(at:end) == route))
      else { completion(false,0); return }
      var batches = [[CGEvent]]()
      var cursor = c.text.unicodeScalars.startIndex
      func keyPacket() throws -> [CGEvent] {
        let code: CGKeyCode
        let flags: CGEventFlags
        var units = [UniChar]()
        if c.op == "pressKey" {
          guard let key = Self.key(c, desktop: self.displayID != nil && self.workspace.isEmpty) else { throw SurfaceError.target }
          (code, flags) = key
        } else {
          code = 0
          flags = []
          // A CGEvent carries one short Unicode packet. Continue from the
          // same scalar boundary on the next main-queue turn.
          while cursor != c.text.unicodeScalars.endIndex {
            let scalar = c.text.unicodeScalars[cursor]
            if units.count + scalar.utf16.count > 20 { break }
            units.append(contentsOf: scalar.utf16)
            c.text.unicodeScalars.formIndex(after: &cursor)
          }
        }
        return try [true,false].map { down in
          guard let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
          else { throw SurfaceError.postAccess }
          event.flags = flags
          if !units.isEmpty { event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units) }
          return event
        }
      }
      do {
        if keyboard {
          guard focus != nil else { throw SurfaceError.target }
        } else if c.op == "scroll" {
          guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .line,
            wheelCount: 2, wheel1: Int32(c.dy), wheel2: Int32(c.dx), wheel3: 0)
          else { throw SurfaceError.postAccess }
          event.location = start
          event.flags = []
          batches = [[event]]
        } else {
          let right = c.op == "rightClick"
          func mouse(_ type: CGEventType, _ location: CGPoint, _ count: Int64) throws -> CGEvent {
            guard let event = CGEvent(mouseEventSource: nil, mouseType: type,
              mouseCursorPosition: location, mouseButton: right ? .right : .left)
            else { throw SurfaceError.postAccess }
            event.flags = []
            event.setIntegerValueField(.mouseEventClickState, value: count)
            if displayID == nil {
              event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(windowID))
              event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(windowID))
            }
            return event
          }
          if c.op == "move" { batches = [[try mouse(.mouseMoved, start, 0)]] }
          else if c.op == "drag" {
            // The path belongs to input. No animation callback can delay or
            // authorize a sample. Emit an up at the last sent point on abort.
            let distance = hypot(end.x - start.x, end.y - start.y)
            let steps = max(2, Int(ceil(distance / 12)))
            let release = try mouse(.leftMouseUp, start, 1)
            let down = try mouse(.leftMouseDown, start, 1)
            var last = start
            var began = 0.0
            func send(_ event: CGEvent) {
              event.setIntegerValueField(.eventSourceUserData, value: self.marker)
              if let route, let owner { self.sendToTask(event,window:route,owner:owner,keyboard:keyboard) }
              else if self.displayID == nil { event.postToPid(self.pid) }
              else { event.post(tap: .cghidEventTap) }
            }
            @MainActor func advance(_ index: Int) {
              let t = CGFloat(index) / CGFloat(steps)
              let p = CGPoint(x:start.x + (end.x-start.x)*t, y:start.y + (end.y-start.y)*t)
              let screen = CGPoint(x:p.x, y:CGDisplayBounds(CGMainDisplayID()).height-p.y)
              let validTarget = self.valid(rect, at:p, unobstructed:true) &&
                (self.workspace.isEmpty || self.taskWindow(at:p) == route) &&
                (self.displayID != nil || (NSWorkspace.shared.frontmostApplication?.processIdentifier == self.pid &&
                NSWindow.windowNumber(at:screen, belowWindowWithWindowNumber:0) == Int(self.windowID)))
              let event: CGEvent? = index == 0 ? down : (try? mouse(.leftMouseDragged,p,1))
              let at: Double? = self.lock.withLock {
                guard validTarget, !self.closed, self.generation == ticket, let event, let current = self.latest,
                      current.binding == source.binding, current.width == source.width, current.height == source.height,
                      index > 0 || Self.accepts(c, source:source, latest:current)
                else { return nil }
                let stamp = CACurrentMediaTime()
                send(event)
                last = p
                return stamp
              }
              if let at {
                if index == 0 { began = at }
                motion(Double(c.x)+Double(c.x2-c.x)*Double(t), Double(c.y)+Double(c.y2-c.y)*Double(t),
                       index == 0 ? "drag_start" : "drag_move", at)
                if index < steps {
                  DispatchQueue.main.asyncAfter(deadline:.now() + 1.0/120) { advance(index+1) }
                  return
                }
              }
              if began > 0 {
                release.location = last
                let ended = CACurrentMediaTime()
                send(release)
                if at != nil { motion(Double(c.x2), Double(c.y2), "drag_end", ended) }
              }
              completion(at != nil, began)
            }
            advance(0)
            return
          } else {
            var events = [try mouse(right ? .rightMouseDown : .leftMouseDown, start, 1)]
            events.append(try mouse(right ? .rightMouseUp : .leftMouseUp, end, 1))
            if c.op == "doubleClick" {
              events += [try mouse(.leftMouseDown, start, 2), try mouse(.leftMouseUp, start, 2)]
            }
            batches = [events]
          }
        }
      } catch { completion(false, 0); return }

      var first = 0.0
      @MainActor func deliver(_ index: Int) {
        if keyboard {
          guard focusGuard?() ?? true, let focus, let current = self.focused(rect), CFEqual(focus, current)
          else { completion(false, first); return }
        }
        for p in start == end ? [start] : [start,end] {
          let screen = NSPoint(x: p.x, y: CGDisplayBounds(CGMainDisplayID()).height - p.y)
          guard self.workspace.isEmpty || (keyboard ? self.keyboardWindow == route : self.taskWindow(at:p) == route),
            rect.contains(p), self.valid(rect, at: p, unobstructed: keyboard || c.op == "drag"),
            self.displayID != nil || NSWindow.windowNumber(at: screen, belowWindowWithWindowNumber: 0) == Int(self.windowID)
          else { completion(false, first); return }
        }
        guard CGPreflightScreenCaptureAccess(), CGPreflightPostEventAccess(),
          self.displayID != nil || NSWorkspace.shared.frontmostApplication?.processIdentifier == self.pid
        else { completion(false, first); return }
        let packet: [CGEvent]
        do {
          if keyboard { packet = try keyPacket() }
          else { packet = batches[index] }
        }
        catch { completion(false, first); return }
        let sent = self.lock.withLock {
          guard !self.closed, ticket == self.generation, let latest = self.latest else { return false }
          if index == 0 {
            guard Self.accepts(c, source: source, latest: latest, desktop: self.displayID != nil && self.workspace.isEmpty) else { return false }
          } else {
            // Earlier chunks change pixels. Continue only in the same focused
            // element and capture geometry, never across a stream replacement.
            guard keyboard, latest.binding == source.binding, latest.seq >= source.seq,
              latest.width == source.width, latest.height == source.height else { return false }
          }
          if index == 0 { first = CACurrentMediaTime() }
          for event in packet {
            event.setIntegerValueField(.eventSourceUserData, value: self.marker)
            if let route, let owner { self.sendToTask(event,window:route,owner:owner,keyboard:keyboard) }
            else if self.displayID == nil { event.postToPid(self.pid) }
            else { event.post(tap: .cghidEventTap) }
          }
          return true
        }
        if sent && c.op == "typeText" && cursor != c.text.unicodeScalars.endIndex {
          DispatchQueue.main.async { deliver(index + 1) }
        } else { completion(sent, first) }
      }
      deliver(0)
    }
  }

  func post(x: Int, y: Int, source: RTFrame, completion: @escaping (Bool, Double) -> Void) throws {
    guard !desktop else { throw SurfaceError.invalidClick }
    try plainClick(x:x, y:y, source:source, clickWindow:nil, completion:completion)
  }

  // Both scopes post a complete down/up pair before returning on MainActor.
  // Desktop clicks use global Quartz coordinates, without a synthetic window ID.
  private func plainClick(x: Int, y: Int, source: RTFrame, clickWindow: UInt32?,
                          spatial: [String:Double]? = nil,
                          completion: @escaping (Bool, Double) -> Void) throws {
    let (rect, ticket) = try lock.withLock {
      guard !closed, source.binding == binding, let latest, source.agrees(with: latest, x: x, y: y)
      else { throw SurfaceError.invalidClick }
      return (bounds, generation)
    }
    let send: @MainActor () -> Void = { [self] in
      guard let rect = taskBounds(rect),
            source.displayBounds.isNull || source.displayBounds == CGDisplayBounds(displayID ?? CGMainDisplayID()),
            source.captureBounds.isNull || source.captureBounds == rect else { completion(false,0); return }
      let point: CGPoint
      if let spatial {
        guard gridOnly, grounding, !desktop, spatial["slq_ox"] == rect.minX, spatial["slq_oy"] == rect.minY,
              let px=spatial["slq_x"], let py=spatial["slq_y"],
              floor(px*Double(source.width)/rect.width)==Double(x),
              floor(py*Double(source.height)/rect.height)==Double(y)
        else { completion(false,0); return }
        point=CGPoint(x:rect.minX+px,y:rect.minY+py)
      } else {
        point=CGPoint(x:rect.minX+(CGFloat(x)+0.5)*rect.width/CGFloat(source.width),
                      y:rect.minY+(CGFloat(y)+0.5)*rect.height/CGFloat(source.height))
      }
      guard rect.contains(point),
        let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left),
        let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left)
      else { completion(false, 0); return }
      for event in [down, up] {
        event.setIntegerValueField(.eventSourceUserData, value: marker)
        event.flags = []
        if !desktop {
          event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(windowID))
          event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(windowID))
        }
        event.setIntegerValueField(.mouseEventClickState, value: 1)
      }
      // AppKit uses the bottom-left of the primary display, Quartz the top-left.
      let screenPoint = NSPoint(x: point.x, y: CGDisplayBounds(CGMainDisplayID()).height - point.y)
      guard CGPreflightScreenCaptureAccess(), CGPreflightPostEventAccess(), valid(rect, at: point),
        desktop || (NSWorkspace.shared.frontmostApplication?.processIdentifier == pid &&
          NSWindow.windowNumber(at: screenPoint, belowWindowWithWindowNumber: 0) == Int(windowID)),
        clickWindow == nil || foregroundWindow(at:point) == clickWindow
      else { completion(false, 0); return }
      let route = workspace.isEmpty ? nil : taskWindow(at:point)
      let owner = route.flatMap { workspace[$0] }
      guard workspace.isEmpty || (owner != nil && (clickWindow == nil || clickWindow == route))
      else { completion(false,0); return }
      let time: Double = lock.withLock {
        guard !closed, ticket == generation, let latest, source.agrees(with: latest, x: x, y: y),
              spatial == nil || !latest.changed(from:source) else { return 0 }
        let at = CACurrentMediaTime()
        if let limit=deadline(), at >= limit { return 0 }
        if let route, let owner {
          sendToTask(down,window:route,owner:owner)
          sendToTask(up,window:route,owner:owner)
          keyboardWindow = route
        } else {
          down.post(tap: .cghidEventTap)
          up.post(tap: .cghidEventTap)
        }
        return at
      }
      completion(time > 0, time)
    }
    // Keep MainActor authorization and posting in the same turn.
    if Thread.isMainThread {
      MainActor.assumeIsolated { send() }
    } else {
      DispatchQueue.main.async { send() }
    }
  }
}
#endif
