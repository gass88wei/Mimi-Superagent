#if MIMI_WEBP
import CoreGraphics
import Foundation

@_silgen_name("WebPEncodeRGBA")
private func encodeRGBA(_ pixels: UnsafePointer<UInt8>, _ width: Int32, _ height: Int32,
  _ stride: Int32, _ quality: Float, _ output: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>) -> Int

@_silgen_name("WebPEncodeLosslessRGBA")
private func encodeLosslessRGBA(_ pixels: UnsafePointer<UInt8>, _ width: Int32, _ height: Int32,
  _ stride: Int32, _ output: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>) -> Int

@_silgen_name("WebPFree")
private func webPFree(_ data: UnsafeMutableRawPointer)

enum RTWebP {
  enum Failure: Error { case invalidInput, rasterization, encoding }

  static func encode(_ image: CGImage, quality: Int) throws -> Data {
    let w = image.width, h = image.height
    guard (1...100).contains(quality), (1...16383).contains(w), (1...16383).contains(h)
    else { throw Failure.invalidInput }
    let stride = w * 4
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
        bytesPerRow: stride, space: space, bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue |
          CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw Failure.rasterization }
    context.setBlendMode(.copy)
    context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    guard let pixels = context.data?.assumingMemoryBound(to: UInt8.self)
    else { throw Failure.rasterization }
    defer { withExtendedLifetime(context) {} }
    // WebP expects straight alpha. Opaque capture pixels need no conversion.
    if image.alphaInfo != .none && image.alphaInfo != .noneSkipFirst && image.alphaInfo != .noneSkipLast {
      for i in Swift.stride(from: 0, to: h * stride, by: 4) {
        let a = Int(pixels[i + 3])
        if a == 255 || a == 0 { continue }
        for j in i..<(i + 3) {
          pixels[j] = UInt8(clamping: (Int(pixels[j]) * 255 + a / 2) / a)
        }
      }
    }
    var output: UnsafeMutablePointer<UInt8>?
    let size = quality == 100
      ? encodeLosslessRGBA(pixels, Int32(w), Int32(h), Int32(stride), &output)
      : encodeRGBA(pixels, Int32(w), Int32(h), Int32(stride), Float(quality), &output)
    guard let bytes = output else { throw Failure.encoding }
    defer { webPFree(bytes) }
    guard size > 0 else { throw Failure.encoding }
    return Data(bytes: bytes, count: size)
  }
}
#endif
