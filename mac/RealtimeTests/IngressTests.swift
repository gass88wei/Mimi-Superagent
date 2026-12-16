// d=$(mktemp -d)
// swiftc -O -module-cache-path "$d/cache" -swift-version 5 -target arm64-apple-macos12 -D MIMI_REALTIME -D MIMI_FRAME_TESTS mac/Realtime/{Surface,Ingress}.swift mac/RealtimeTests/IngressTests.swift -o "$d/test"
// "$d/test" && "$d/test" --bench
// With lib set to the absolute staged libwebp.7.dylib path:
// swiftc -O -module-cache-path "$d/cache" -swift-version 5 -target arm64-apple-macos12 -D MIMI_REALTIME -D MIMI_FRAME_TESTS -D MIMI_WEBP mac/Realtime/{Surface,Ingress,WebP}.swift mac/RealtimeTests/IngressTests.swift "$lib" -Xlinker -rpath -Xlinker "$(dirname "$lib")" -o "$d/webp"
// (export DYLD_LIBRARY_PATH="$(dirname "$lib")" && "$d/webp" && "$d/webp" --bench && "$d/webp" --bench --square)
#if MIMI_REALTIME && MIMI_FRAME_TESTS
import Foundation
import ImageIO

@available(macOS 14.0, *)
@main
struct IngressTests {
  static func main() async throws {
    let id = UUID()
    func gui(_ seq: Int, _ highlight: Bool, binding: UUID = id) -> RTFrame {
      let w = 1600, h = 900
      var data = Data(repeating: 255, count: w*h*4)
      data.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
        let pixels = raw.bindMemory(to: UInt32.self)
        for y in 0..<h {
          for x in 0..<w {
            var color: UInt32 = x < 300 ? 0xffdee4ea : 0xfffafafa
            if y < 60 { color = 0xff253140 }
            else if y % 42 < 9 && x % 300 < 200 && x % 12 < 9 { color = 0xff455567 }
            if highlight && (100..<110).contains(x) && (100..<110).contains(y) { color = 0xffff0000 }
            pixels[y*w+x] = color
          }
        }
      }
      return .fixture(seq: seq, shown: Double(seq), width: w, height: h,
        binding: binding, stride: w*4, pixels: data)
    }
    let a = gui(1,false), b = gui(2,true), c = gui(3,true)
    func squareUI() -> RTFrame {
      let side = 1280
      var data = Data(count: side * side * 4)
      data.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
        let pixels = raw.bindMemory(to: UInt32.self)
        func fill(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ color: UInt32) {
          for row in y..<(y+h) {
            for col in x..<(x+w) { pixels[row*side+col] = color }
          }
        }
        fill(0, 0, side, side, 0xffd8dfe8)
        fill(0, 0, side, 64, 0xff253140)
        for tab in 0..<6 { fill(24+tab*208, 26, 128, 12, 0xffdae7fa) }
        let colors: [UInt32] = [0xffd73251, 0xff138b61, 0xff2468ef, 0xffed9415]
        // Eight columns, nineteen rows, with variable-length 5x7 bitmap labels.
        for row in 0..<19 {
          for col in 0..<8 {
            let x = col*160, y = 64+row*64, index = row*8+col
            fill(x, y, 159, 63, row.isMultiple(of: 2) ? 0xffffffff : 0xfff4f7fb)
            for line in 0..<2 {
              let ink: UInt32 = line == 0 ? 0xff253140 : 0xff768597
              for glyph in 0..<(5+(index+line*3)%5) {
                let left = x+10+glyph*13, top = y+12+line*23
                let mask = (index*17+glyph*7+line)%16
                fill(left, top, 2, 14, ink)
                for bar in 0..<3 where mask & (1 << bar) != 0 {
                  fill(left, top+bar*6, 10, 2, ink)
                }
                if mask & 8 != 0 { fill(left+8, top, 2, 14, ink) }
              }
            }
            let size = 6+2*(row%4)
            fill(x+140, y+24, size, size, colors[(row+col)%4])
          }
        }
      }
      return .fixture(seq: 4, shown: 4, width: side, height: side,
        binding: id, stride: side*4, pixels: data)
    }
    let square = CommandLine.arguments.contains("--square")
    if square || CommandLine.arguments.contains("--bench") {
      let frame = square ? squareUI() : b
      let edges = square ? [320,384,448,512,544,640,768,896,1024,1280] : [0,320,480,640,768,960,1024,1280]
      let sampleCount = square ? 10 : 20
      print("format,edge,quality,n,width,height,bytes_p50,bytes_p95,base64_bytes_p50,base64_bytes_p95,encode_ms_p50,encode_ms_p95,base64_ms_p50,base64_ms_p95,total_ms_p50,total_ms_p95")
      for format in ["webp","png","jpeg","gif"] {
        var qualities = [100,85,50,1]
        if square {
          qualities = [50,65,75,85,95]
          if format == "webp" { qualities.append(100) }
        }
        if format == "png" || format == "gif" { qualities = [100] }
        for edge in edges {
          for q in qualities {
            var samples = [[Double]]()
            var dimensions = ""
            for trial in 0...sampleCount {
              let ingress = RTIngress(environment: ["MIMI_RT_FORMAT":format,
                "MIMI_RT_EDGE":String(edge),"MIMI_RT_QUALITY":String(q)])
              do {
                let output = try await ingress.prepare(frame)
                let i = output.images[0], t = output.timings
                if trial == 0 {
                  let source = CGImageSourceCreateWithData(i.data as CFData,nil)!
                  let decoded = CGImageSourceCreateImageAtIndex(source,0,nil)!
                  precondition(decoded.width == i.width && decoded.height == i.height)
                  precondition(i.width == (edge == 0 ? frame.width : edge))
                  if square { precondition(i.height == edge) }
                  dimensions = "\(i.width),\(i.height)"
                  continue
                }
                let ms = (t["encode_end"]! - t["encode_start"]!) * 1000
                let base = (t["base64_end"]! - t["encode_end"]!) * 1000
                samples.append([Double(i.data.count), Double(i.base64.utf8.count), ms, base, ms+base])
              } catch RTIngressError.unsupportedWebP {
                print("webp,\(edge),\(q),0,unsupported" + String(repeating: ",", count: 11))
                break
              }
            }
            guard let first = samples.first else { continue }
            let stats = first.indices.flatMap { column -> [String] in
              let sorted = samples.map { $0[column] }.sorted()
              return [50,95].map { String(sorted[(sorted.count * $0 + 99) / 100 - 1]) }
            }
            print("\(format),\(edge),\(q),\(samples.count),\(dimensions)," + stats.joined(separator: ","))
          }
        }
      }
      return
    }
    do {
      let webp = RTIngress(environment: ["MIMI_RT_FORMAT":"webp","MIMI_RT_QUALITY":"100","MIMI_RT_EDGE":"320"])
      let result = try await webp.prepare(b)
      let image = result.images[0]
      precondition(image.mime == "image/webp" && image.width == 320 && image.height == 180)
      let source = CGImageSourceCreateWithData(image.data as CFData,nil)!
      let decoded = CGImageSourceCreateImageAtIndex(source,0,nil)!
      precondition(decoded.width == 320 && decoded.height == 180)
      #if MIMI_WEBP
      precondition(image.data[12..<16] == Data("VP8L".utf8))
      #endif
    } catch RTIngressError.unsupportedWebP {
      #if MIMI_WEBP
      fatalError("linked WebP encoder unavailable")
      #else
      precondition(!(CGImageDestinationCopyTypeIdentifiers() as! [String]).contains("org.webmproject.webp"))
      #endif
    }
    for policy in ["full","hybrid","focus","temporal","adaptive"] {
      let ingress = RTIngress(environment:["MIMI_RT_POLICY":policy,"MIMI_RT_EDGE":"320"])
      ingress.offer(a)
      let first = try await ingress.prepare(a)
      precondition(first.timings["preencode_hit"] == 1)
      let collision = try await ingress.prepare(gui(1,true))
      precondition(collision.timings["preencode_hit"] == 0 && collision.images[0].data != first.images[0].data)
      let changed = try await ingress.prepare(b)
      let stable = try await ingress.prepare(c)
      precondition(changed.images.count == (policy == "full" ? 1 : 2))
      precondition(stable.timings["unchanged_reuse"] == 1)
      precondition(stable.images.map(\.data) == changed.images.map(\.data))
      if policy == "temporal" { precondition(changed.images[1].data == first.images[0].data) }
      let img = changed.images[0]
      precondition(Data(base64Encoded: img.base64) == img.data)
      let point = try changed.sourcePoint(x: 0, y: 0)
      if policy == "focus" { precondition(point == (52,52)) }
      else { precondition(point == (2,2) && img.width == 320 && img.height == 180) }
      do { _ = try changed.sourcePoint(x: img.width, y: 0); fatalError() }
      catch RTIngressError.coordinate {}
      let rebound = try await ingress.prepare(gui(3,false,binding:UUID()))
      precondition(rebound.images.count == 1 && rebound.images[0].data == first.images[0].data)
      _ = try await ingress.prepare(a)
      let retained = try await ingress.prepare(c)
      precondition(retained.timings == stable.timings)
      ingress.cancel()
      do { _ = try await ingress.prepare(a); fatalError() } catch is CancellationError {}
    }
    print("Ingress tests passed")
  }
}
#endif
