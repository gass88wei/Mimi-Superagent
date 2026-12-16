// Compile alongside WebP.swift with -D MIMI_WEBP and the staged libwebp.7.dylib.
#if MIMI_WEBP
import Foundation
import CoreGraphics

@_silgen_name("WebPDecodeRGBAInto")
private func decodeInto(_ bytes: UnsafePointer<UInt8>, _ count: Int,
  _ output: UnsafeMutablePointer<UInt8>, _ capacity: Int, _ stride: Int32) -> UnsafeMutablePointer<UInt8>?

@main
struct WebPTests {
  static func main() throws {
    let rgba: [UInt8] = [255,0,0,255, 0,255,0,255, 0,0,255,255, 255,0,0,128]
    let image = CGImage(width: 2, height: 2, bitsPerComponent: 8, bitsPerPixel: 32,
      bytesPerRow: 8, space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
      provider: CGDataProvider(data: Data(rgba) as CFData)!, decode: nil,
      shouldInterpolate: false, intent: .defaultIntent)!
    for quality in [0, 101] {
      do {
        _ = try RTWebP.encode(image, quality: quality)
        fatalError("accepted invalid quality")
      } catch RTWebP.Failure.invalidInput {}
    }
    for quality in [1, 80, 99, 100] {
      let data = try RTWebP.encode(image, quality: quality)
      precondition(data.starts(with: "RIFF".utf8))
      precondition(data.range(of: Data((quality == 100 ? "VP8L" : "VP8 ").utf8)) != nil)
      var output = [UInt8](repeating: 0, count: 16)
      let ok = data.withUnsafeBytes {
        decodeInto($0.bindMemory(to: UInt8.self).baseAddress!, data.count, &output, 16, 8) != nil
      }
      precondition(ok && output[15] == 128)
      if quality == 100 { precondition(output == rgba) }
    }
    print("WebP fixture PASS")
  }
}
#endif
