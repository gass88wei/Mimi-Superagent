#if MIMI_REALTIME
import Foundation
import AppKit
import ScreenCaptureKit
import CoreGraphics
import QuartzCore
import ImageIO

@available(macOS 14.0, *)
fileprivate enum SurfaceError: Error {
  case target, captureAccess, postAccess, monitor, inactive, invalidClick, encoding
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

  func png() throws -> Data {
    let output = NSMutableData()
    guard let provider = CGDataProvider(data: pixels as CFData),
      let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: stride, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: [.byteOrder32Little, CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue)],
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
      let destination = CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil)
    else { throw SurfaceError.encoding }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw SurfaceError.encoding }
    return output as Data
  }

  fileprivate func contains(_ x: Int, _ y: Int) -> Bool {
    (0..<width).contains(x) && (0..<height).contains(y)
  }

  func agrees(with newer: RTFrame, x: Int, y: Int) -> Bool {
    guard contains(x, y), binding == newer.binding, width == newer.width, height == newer.height,
      seq <= newer.seq, shown <= newer.shown else { return false }
    if seq == newer.seq { return true }
    let left = max(0, x - 16)
    return matches(newer, left, min(width, x + 17), max(0, y - 16), min(height, y + 17))
  }

  func changed(from old: RTFrame) -> Bool {
    binding != old.binding || width != old.width || height != old.height ||
      !matches(old, 0, width, 0, height)
  }

  private func matches(_ other: RTFrame, _ left: Int, _ right: Int, _ top: Int, _ bottom: Int) -> Bool {
    pixels.withUnsafeBytes { (a: UnsafeRawBufferPointer) in
      other.pixels.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
        for row in top..<bottom {
          let p = a.baseAddress!.advanced(by: row * stride + left * 4)
          let q = b.baseAddress!.advanced(by: row * other.stride + left * 4)
          if memcmp(p, q, (right - left) * 4) != 0 { return false }
        }
        return true
      }
    }
  }
}

@available(macOS 14.0, *)
final class RTSurface: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
  private let pid: Int32
  private let windowID: UInt32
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

  init(pid: Int32, windowID: UInt32) {
    self.pid = pid
    self.windowID = windowID
    super.init()
  }

  @MainActor private func monitor() throws {
    guard !lock.withLock({ closed }) else { throw SurfaceError.inactive }
    let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, .mouseMoved, .scrollWheel,
      .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown,
      .otherMouseUp, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
    let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
    guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
      options: .listenOnly, eventsOfInterest: mask, callback: { _, type, event, context in
        let surface = Unmanaged<RTSurface>.fromOpaque(context!).takeUnretainedValue()
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
          surface.finish("monitor_lost")
        } else if event.getIntegerValueField(.eventSourceUserData) != surface.marker {
          surface.finish("takeover")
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
    guard CGPreflightScreenCaptureAccess() else { throw SurfaceError.captureAccess }
    guard CGPreflightPostEventAccess() else { throw SurfaceError.postAccess }
    try lock.withLock {
      guard !started, !closed else { throw SurfaceError.inactive }
      started = true
      frameHandler = onFrame
      stopHandler = onStop
    }
    do {
      try await monitor()
      let list = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
      guard pid > 0, windowID != 0,
        let target = list.windows.first(where: { $0.windowID == windowID && $0.owningApplication?.processID == pid }),
        target.frame.width >= 1, target.frame.height >= 1, valid(target.frame)
      else { throw SurfaceError.target }
      let config = SCStreamConfiguration()
      let scale = min(1, 1280 / max(target.frame.width, target.frame.height))
      config.width = max(1, Int((target.frame.width * scale).rounded()))
      config.height = max(1, Int((target.frame.height * scale).rounded()))
      config.minimumFrameInterval = CMTime(value: 1, timescale: 120)
      config.pixelFormat = kCVPixelFormatType_32BGRA
      config.showsCursor = false
      config.ignoreShadowsSingleWindow = true
      let session = SCStream(filter: SCContentFilter(desktopIndependentWindow: target),
        configuration: config, delegate: self)
      try session.addStreamOutput(self, type: .screen, sampleHandlerQueue: capture)
      try lock.withLock {
        guard !closed else { throw SurfaceError.inactive }
        bounds = target.frame
        stream = session
      }
      try await session.startCapture()
      let timer = DispatchSource.makeTimerSource(queue: input)
      timer.schedule(deadline: .now(), repeating: .milliseconds(250))
      timer.setEventHandler { [weak self] in
        guard let self else { return }
        if !self.valid(target.frame) { self.finish("target_lost") }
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
        try? await session.stopCapture()
        throw SurfaceError.inactive
      }
    } catch {
      stop()
      throw error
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

  func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
    let received = CACurrentMediaTime()
    guard type == .screen, let image = sample.imageBuffer,
      let meta = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
        as? [[SCStreamFrameInfo: Any]])?.first,
      let status = meta[.status] as? Int, status == SCFrameStatus.complete.rawValue,
      let raw = meta[.displayTime] as? UInt64, raw > 0,
      CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_32BGRA
    else { return }
    var info = mach_timebase_info_data_t()
    mach_timebase_info(&info)
    let shown = Double(raw) * Double(info.numer) / Double(info.denom) / 1e9
    let width = CVPixelBufferGetWidth(image), height = CVPixelBufferGetHeight(image)
    let stride = CVPixelBufferGetBytesPerRow(image)
    guard CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess else { return }
    // Own a snapshot so outstanding model requests never pin the stream's buffer pool.
    let data = CVPixelBufferGetBaseAddress(image).map { Data(bytes: $0, count: stride * height) }
    CVPixelBufferUnlockBaseAddress(image, .readOnly)
    guard let data else { return }
    lock.lock()
    guard !closed, shown >= (latest?.shown ?? 0) else { lock.unlock(); return }
    let frame = RTFrame(seq: (latest?.seq ?? 0) + 1, shown: shown, received: received,
      width: width, height: height, binding: binding, stride: stride, pixels: data)
    latest = frame
    let handler = frameHandler
    lock.unlock()
    handler?(frame)
  }

  private static func systemSurface(bundle: String?, layer: Int, area: CGRect, display: CGRect) -> Bool {
    area == display && ((layer == 23 && bundle == "com.apple.notificationcenterui") ||
      (layer == 20 && bundle == "com.apple.dock"))
  }

  // Front to back. Even a recognized display surface needs a separate mouse-down hit test.
  private func valid(_ rect: CGRect, at point: CGPoint? = nil) -> Bool {
    guard let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID)
      as? [[String: Any]] else { return false }
    for window in windows {
      guard let dict = window[kCGWindowBounds as String] as? NSDictionary,
        let area = CGRect(dictionaryRepresentation: dict) else { return false }
      if window[kCGWindowNumber as String] as? UInt32 == windowID {
        return window[kCGWindowOwnerPID as String] as? Int32 == pid && rect == area &&
          (window[kCGWindowAlpha as String] as? Double ?? 0) > 0
      }
      if let point, area.contains(point) {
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

  func post(x: Int, y: Int, source: RTFrame, completion: @escaping (Bool, Double) -> Void) throws {
    let rect = try lock.withLock {
      guard !closed, source.binding == binding, let latest, source.agrees(with: latest, x: x, y: y)
      else { throw SurfaceError.invalidClick }
      return bounds
    }
    let send: @MainActor () -> Void = { [self] in
      let point = CGPoint(x: rect.minX + (CGFloat(x) + 0.5) * rect.width / CGFloat(source.width),
        y: rect.minY + (CGFloat(y) + 0.5) * rect.height / CGFloat(source.height))
      guard rect.contains(point),
        let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left),
        let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left)
      else { completion(false, 0); return }
      for event in [down, up] {
        event.setIntegerValueField(.eventSourceUserData, value: marker)
        event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(windowID))
        event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(windowID))
        event.setIntegerValueField(.mouseEventClickState, value: 1)
      }
      // AppKit uses the bottom-left of the primary display, Quartz the top-left.
      let screenPoint = NSPoint(x: point.x, y: CGDisplayBounds(CGMainDisplayID()).height - point.y)
      guard CGPreflightScreenCaptureAccess(), CGPreflightPostEventAccess(), valid(rect, at: point),
        NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
        NSWindow.windowNumber(at: screenPoint, belowWindowWithWindowNumber: 0) == Int(windowID)
      else { completion(false, 0); return }
      let time: Double = lock.withLock {
        guard !closed, let latest, source.agrees(with: latest, x: x, y: y) else { return 0 }
        let at = CACurrentMediaTime()
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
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
