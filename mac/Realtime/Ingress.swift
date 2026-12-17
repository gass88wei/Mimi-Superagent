#if MIMI_REALTIME
import Foundation
import QuartzCore
import ImageIO

@available(macOS 14.0, *)
struct RTVisionImage: Sendable {
  let data: Data
  let mime: String
  let width, height: Int
  let base64: String
  let rect: CGRect
}

@available(macOS 14.0, *)
struct RTPrepared: Sendable {
  let images: [RTVisionImage]
  let frameSequence: Int
  let shown: Double
  let bounds: CGRect
  let timings: [String: Double]

  func sourcePoint(x: Int, y: Int) throws -> (Int, Int) {
    guard let first = images.first, (0..<first.width).contains(x),
      (0..<first.height).contains(y) else { throw RTIngressError.coordinate }
    let rect = first.rect
    return (Int(rect.minX + (Double(x) + 0.5) * rect.width / Double(first.width)),
            Int(rect.minY + (Double(y) + 0.5) * rect.height / Double(first.height)))
  }
}

@available(macOS 14.0, *)
enum RTIngressError: Error { case coordinate, configuration, unsupportedWebP, encoding }

@available(macOS 14.0, *)
final class RTIngress: @unchecked Sendable {
  private let queue = DispatchQueue(label: "mimi.rt.ingress", qos: .utility)
  private let lock = NSLock()
  private var pending: RTFrame?
  private var scheduled = false
  private var cancelled = false
  private var newest: RTFrame?
  var latestOffered: RTFrame? { lock.withLock { newest } }

  // Only the utility queue touches decoded history and encoded output.
  private var cache: (frame: RTFrame, output: RTPrepared, speculative: Bool)?
  private let policy, format, preencode: String
  private let edge, quality: Int

  convenience init() { self.init(environment: ProcessInfo.processInfo.environment) }

  init(environment: [String: String]) {
    func setting(_ key: String, _ fallback: String) -> String {
      environment["MIMI_RT_" + key] ?? fallback
    }
    policy = setting("POLICY", "full")
    format = setting("FORMAT", "png")
    edge = Int(setting("EDGE", "0")) ?? -1
    quality = Int(setting("QUALITY", "85")) ?? -1
    preencode = setting("PREENCODE", "1")
  }

  func offer(_ frame: RTFrame) {
    lock.lock()
    defer { lock.unlock() }
    guard !cancelled, newest.map({ frame.seq > $0.seq }) ?? true else { return }
    newest = frame
    guard preencode == "1" else { return }
    pending = frame
    if !scheduled {
      scheduled = true
      queue.async { self.consume() }
    }
  }

  private func consume() {
    let frame = lock.withLock { () -> RTFrame? in
      defer { pending = nil }
      return pending
    }
    if let frame {
      autoreleasepool { _ = try? process(frame, speculative: true) }
    }
    lock.withLock {
      if pending == nil { scheduled = false }
      else { queue.async { self.consume() } }
    }
  }

  func prepare(_ frame: RTFrame) async throws -> RTPrepared {
    try Task.checkCancellation()
    let result: RTPrepared = try await withCheckedThrowingContinuation { continuation in
      queue.async {
        continuation.resume(with: Result {
          try autoreleasepool { try self.process(frame, speculative: false) }
        })
      }
    }
    try Task.checkCancellation()
    return result
  }

  func cancel() {
    lock.withLock {
      cancelled = true
      newest = nil
      pending = nil
    }
    queue.async { self.cache = nil }
  }

  private func check() throws {
    if lock.withLock({ cancelled }) { throw CancellationError() }
  }

  private func process(_ frame: RTFrame, speculative: Bool) throws -> RTPrepared {
    try check()
    guard ["full","focus","hybrid","adaptive","temporal"].contains(policy),
      edge >= 0, (1...100).contains(quality),
      ["0","1"].contains(preencode) else { throw RTIngressError.configuration }
    let old = cache?.frame
    if let cache, frame.sameCapture(as: cache.frame) {
      var times = cache.output.timings
      times["preencode_hit"] = cache.speculative ? 1 : 0
      return RTPrepared(images: cache.output.images, frameSequence:frame.seq, shown:frame.shown, bounds:frame.captureBounds, timings: times)
    }
    let full = CGRect(x: 0, y: 0, width: frame.width, height: frame.height)
    var previous: RTFrame?
    var diff: CGRect?
    // Out-of-order requests get a standalone image and cannot replace history.
    let advances = old.map { frame.seq > $0.seq && frame.shown >= $0.shown } ?? true
    if advances, let cache, frame.sameGeometry(as:cache.frame) {
      // Full-frame sessions only need a changed/unchanged answer. Avoid
      // scanning every tile to construct a crop that will never be used.
      let change = policy == "full"
        ? (frame.changed(from: cache.frame) ? full : nil)
        : frame.changedRegion(from: cache.frame)
      if let change {
        if policy != "full", change != full { previous = cache.frame; diff = change }
      } else {
        try check()
        // Keep the entire policy context, including the previous temporal image.
        var times = cache.output.timings
        let now = CACurrentMediaTime()
        for key in ["policy_at", "encode_start", "encode_end", "base64_end"] { times[key] = now }
        times["preencode_hit"] = 0
        times["unchanged_reuse"] = 1
        let output = RTPrepared(images: cache.output.images, frameSequence:frame.seq, shown:frame.shown, bounds:frame.captureBounds, timings: times)
        self.cache = (frame, output, speculative)
        return output
      }
    }
    var inputs: [(RTFrame, CGRect)] = [(frame, full)]
    if policy == "temporal", let previous {
      inputs.append((previous, full))
    } else if let diff {
      let crop = diff.insetBy(dx: -48, dy: -48).intersection(full).integral
      let fraction = crop.width * crop.height / (full.width * full.height)
      switch policy {
      case "focus" where crop != full: inputs = [(frame, crop), (frame, full)]
      case "hybrid" where crop != full: inputs.append((frame, crop))
      case "adaptive" where fraction < 0.25 && edge > 0 && max(frame.width, frame.height) > edge:
        inputs.append((frame, crop))
      default: break
      }
    }
    let policyAt = CACurrentMediaTime()
    let start = CACurrentMediaTime()
    let encoded = try inputs.map { source, rect in
      try check()
      return try encode(source, rect)
    }
    let end = CACurrentMediaTime()
    let images = zip(inputs, encoded).map { input, item in
      RTVisionImage(data: item.data, mime: "image/" + format, width: item.width,
        height: item.height, base64: item.data.base64EncodedString(), rect: input.1)
    }
    try check()
    let output = RTPrepared(images: images, frameSequence:frame.seq, shown:frame.shown, bounds:frame.captureBounds, timings: [
      "policy_at": policyAt, "encode_start": start, "encode_end": end,
      "base64_end": CACurrentMediaTime(), "preencode_hit": 0,
      "image_bytes": Double(images.reduce(0) { $0 + $1.data.count }),
      "encoded_bytes": Double(images.reduce(0) { $0 + $1.base64.utf8.count }),
      "image_width": Double(images[0].width), "image_height": Double(images[0].height)
    ])
    if advances {
      cache = (frame, output, speculative)
    }
    return output
  }

  private func encode(_ frame: RTFrame, _ rect: CGRect) throws -> (data: Data, width: Int, height: Int) {
    let types = ["png":"public.png", "jpeg":"public.jpeg", "gif":"com.compuserve.gif",
                 "webp":"org.webmproject.webp"]
    guard let type = types[format] else { throw RTIngressError.configuration }
    #if !MIMI_WEBP
    if format == "webp", !(CGImageDestinationCopyTypeIdentifiers() as! [String]).contains(type) {
      throw RTIngressError.unsupportedWebP
    }
    #endif
    var image = try frame.cgImage()
    if rect.width != CGFloat(image.width) || rect.height != CGFloat(image.height) {
      guard let cropped = image.cropping(to: rect) else { throw RTIngressError.encoding }
      image = cropped
    }
    let longest = max(image.width, image.height)
    if edge > 0 && longest > edge {
      let scale = Double(edge) / Double(longest)
      let w = max(1, Int((Double(image.width) * scale).rounded()))
      let h = max(1, Int((Double(image.height) * scale).rounded()))
      guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
        bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw RTIngressError.encoding }
      context.interpolationQuality = .high
      context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
      guard let scaled = context.makeImage() else { throw RTIngressError.encoding }
      image = scaled
    }
    #if MIMI_WEBP
    if format == "webp" {
      return (try RTWebP.encode(image, quality: quality), image.width, image.height)
    }
    #endif
    let output = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(output, type as CFString, 1, nil)
      else { throw RTIngressError.encoding }
    let options = [kCGImageDestinationLossyCompressionQuality: Double(quality) / 100]
    CGImageDestinationAddImage(destination, image,
      format == "jpeg" || format == "webp" ? options as CFDictionary : nil)
    guard CGImageDestinationFinalize(destination) else { throw RTIngressError.encoding }
    return (output as Data, image.width, image.height)
  }
}
#endif
