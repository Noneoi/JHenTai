import CoreGraphics
import Darwin
import Foundation

/// One small, upright sample per original revision. The channel runs this on
/// a single worker to bound ImageIO working memory.
final class ReaderWhiteMargins {
  private var cached = [String: [String: Any]]()
  private var order = [String]()
  private let cacheLimit = 96

  func detect(_ file: ReaderPageFile) throws -> [String: Any] {
    try file.checkRevision()
    if let hit = cached[file.revision] {
      order.removeAll { $0 == file.revision }
      order.append(file.revision)
      return hit
    }

    let response = try file.withReadDescriptor { descriptor, size -> [String: Any] in
      guard size <= 24 * 1_024 * 1_024,
            let raster = ReaderPageRaster(at: file.url),
            raster.fits(maxSide: 8_192, maxPixels: 16_000_000),
            min(raster.width, raster.height) >= 320,
            max(raster.width, raster.height) < 3 * min(raster.width, raster.height),
            raster.frameCount == 1,
            isStill(raster.type, descriptor: descriptor, size: size),
            let sample = raster.uprightImage(maxSide: 512),
            let bounds = cropBounds(sample) else {
        return ["status": "unchanged"]
      }
      return ["status": "cropped", "bounds": bounds, "width": raster.width, "height": raster.height]
    }

    if order.count == cacheLimit {
      cached.removeValue(forKey: order.removeFirst())
    }
    order.append(file.revision)
    cached[file.revision] = response
    return response
  }

  private func isStill(_ type: String, descriptor: Int32, size: Int) -> Bool {
    switch type {
    case "public.jpeg":
      return true
    case "org.webmproject.webp":
      var header = [UInt8](repeating: 0, count: 21)
      guard pread(descriptor, &header, header.count, 0) == header.count else { return false }
      let length = Int(header[4]) | Int(header[5]) << 8 | Int(header[6]) << 16 | Int(header[7]) << 24
      return length + 8 == size && (!header[12..<16].elementsEqual("VP8X".utf8) || header[20] & 0x02 == 0)
    case "public.png":
      // An APNG may declare only one display frame. Its acTL appears before IDAT.
      var chunk = [UInt8](repeating: 0, count: 8)
      var offset = 8
      for _ in 0..<64 {
        guard offset <= size - 12, pread(descriptor, &chunk, chunk.count, off_t(offset)) == chunk.count else { return false }
        let length = Int(chunk[0]) << 24 | Int(chunk[1]) << 16 | Int(chunk[2]) << 8 | Int(chunk[3])
        guard length <= size - offset - 12 else { return false }
        if chunk.suffix(4).elementsEqual("acTL".utf8) { return false }
        if chunk.suffix(4).elementsEqual("IDAT".utf8) { return true }
        offset += 12 + length
      }
      return false
    default:
      return false
    }
  }

  private func cropBounds(_ image: CGImage) -> [Double]? {
    let width = image.width
    let height = image.height
    let rowBytes = width * 4
    guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
          let bitmap = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: rowBytes, space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
          ),
          let pixels = bitmap.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
    bitmap.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

    var content = SampleBounds(width: width, height: height)
    var dark = SampleBounds(width: width, height: height)
    var darkCount = 0
    for y in 0..<height {
      let row = pixels + y * rowBytes
      for x in 0..<width {
        let pixel = row + x * 4
        guard pixel[3] == 255 else { return nil }
        let lowest = min(pixel[0], pixel[1], pixel[2])
        let highest = max(pixel[0], pixel[1], pixel[2])
        if lowest < 253 || highest - lowest > 2 {
          content.include(x, y)
        }
        if lowest < 208 {
          dark.include(x, y)
          darkCount += 1
        }
      }
    }

    // A few flecks, blank paper and low-contrast line drawings provide too
    // little evidence of a boundary. Retain a guard band around every mark.
    guard darkCount >= width * height / 100,
          dark.right - dark.left >= width / 4,
          dark.bottom - dark.top >= height / 4 else { return nil }
    let left = removable(content.left, along: width)
    let right = removable(width - content.right - 1, along: width)
    let top = removable(content.top, along: height)
    let bottom = removable(height - content.bottom - 1, along: height)
    guard left + right + top + bottom > 0 else { return nil }
    return [
      Double(left) / Double(width), Double(top) / Double(height),
      Double(width - right) / Double(width), Double(height - bottom) / Double(height),
    ]
  }

  private func removable(_ gap: Int, along dimension: Int) -> Int {
    guard gap >= max(6, (5 * dimension + 99) / 100) else { return 0 }
    let padding = max(3, (2 * dimension + 99) / 100)
    return min(gap - padding, dimension / 5)
  }
}

private struct SampleBounds {
  var left: Int
  var top: Int
  var right = -1
  var bottom = -1

  init(width: Int, height: Int) {
    left = width
    top = height
  }

  mutating func include(_ x: Int, _ y: Int) {
    left = min(left, x)
    right = max(right, x)
    top = min(top, y)
    bottom = max(bottom, y)
  }
}
