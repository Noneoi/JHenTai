import CoreGraphics
import CoreML
import CryptoKit
import Darwin
import Foundation
import ImageIO

enum ReaderUpscaleFailure: String, Error {
  case widthLimit
  case unsupportedImage
  case missingSource
  case sourceChanged
  case resourceLimit
  case cancelled
  case busy
  case modelUnavailable
  case failed
}

struct ReaderUpscaledImage {
  let url: URL
  let width: Int
  let height: Int
  let sourceDigest: String
  let modelID: String
  let cacheHit: Bool
}

/// Used by one worker queue. Model loading and cache I/O start with the first eligible request.
final class ReaderUpscaleEngine {
  private static let modelID = "waifu2x-art-upconv7-2x-v1"
  private let modelBundle: Bundle
  private let cacheDirectory: URL?
  private var model: Waifu2xArtModel?
  private var lastPrune = Date.distantPast

  init(modelBundle: Bundle = .main, cacheDirectory: URL? = nil) {
    self.modelBundle = modelBundle
    self.cacheDirectory = cacheDirectory
  }

  func run(
    source url: URL,
    widthLimit: Int,
    cancellation: ReaderUpscaleCancellation
  ) -> Result<ReaderUpscaledImage, ReaderUpscaleFailure> {
    do {
      return .success(try upscale(source: url, widthLimit: widthLimit, cancellation: cancellation))
    } catch let failure as ReaderUpscaleFailure {
      return .failure(failure)
    } catch {
      return .failure(.failed)
    }
  }

  private func upscale(
    source url: URL,
    widthLimit: Int,
    cancellation: ReaderUpscaleCancellation
  ) throws -> ReaderUpscaledImage {
    try cancellation.check()
    let source = try UpscaleSource(url: url, widthLimit: widthLimit)
    try cancellation.check()
    let digest = SHA256.hash(data: source.bytes).map { String(format: "%02x", Int($0)) }.joined()
    let files = FileManager.default
    let cache = try cacheDirectory ?? files.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
      .appendingPathComponent("ReaderSuperResolution", isDirectory: true)
    guard url.resolvingSymlinksInPath().deletingLastPathComponent().path != cache.resolvingSymlinksInPath().path else {
      throw ReaderUpscaleFailure.unsupportedImage
    }
    try files.createDirectory(at: cache, withIntermediateDirectories: true)

    let width = 2 * source.width
    let height = 2 * source.height
    let output = cache.appendingPathComponent("\(Self.modelID)-\(digest).png")
    let cacheHit = reusableOutput(at: output, width: width, height: height)
    if cacheHit {
      try? files.setAttributes([.modificationDate: Date()], ofItemAtPath: output.path)
    } else {
      let decoded = try source.decode()
      try cancellation.check()
      let enlarged = try loadedModel().upscale(decoded, cancellation: cancellation)
      try cancellation.check()
      try source.checkUnchanged()

      let temporary = cache.appendingPathComponent(UUID().uuidString + ".partial")
      defer { try? files.removeItem(at: temporary) }
      guard let writer = CGImageDestinationCreateWithURL(temporary as CFURL, "public.png" as CFString, 1, nil) else {
        throw ReaderUpscaleFailure.failed
      }
      CGImageDestinationAddImage(writer, enlarged, nil)
      guard CGImageDestinationFinalize(writer) else {
        throw ReaderUpscaleFailure.failed
      }
      try cancellation.check()
      try source.checkUnchanged()
      guard rename(temporary.path, output.path) == 0 else {
        throw ReaderUpscaleFailure.failed
      }
    }

    if !cacheHit || Date().timeIntervalSince(lastPrune) >= 3_600 {
      pruneCache(in: cache, preserving: output)
    }
    try cancellation.check()
    try source.checkUnchanged()
    return ReaderUpscaledImage(
      url: output, width: width, height: height, sourceDigest: digest, modelID: Self.modelID, cacheHit: cacheHit
    )
  }

  private func loadedModel() throws -> Waifu2xArtModel {
    if let model = model { return model }
    guard let url = modelBundle.url(forResource: "Waifu2xArt2x", withExtension: "mlmodelc"),
          let loaded = try? Waifu2xArtModel(url: url) else {
      throw ReaderUpscaleFailure.modelUnavailable
    }
    model = loaded
    return loaded
  }

  private static let cacheLifetime: TimeInterval = 7 * 24 * 3_600
  private static let cacheByteLimit = 256 * 1_024 * 1_024
  private static let cacheFileLimit = 128
  private static let cacheKeys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]

  private func reusableOutput(at url: URL, width: Int, height: Int) -> Bool {
    guard let info = try? url.resourceValues(forKeys: Self.cacheKeys), info.isRegularFile == true,
          let date = info.contentModificationDate, Date().timeIntervalSince(date) < Self.cacheLifetime,
          let size = info.fileSize, size > 0, size <= Self.cacheByteLimit,
          let image = CGImageSourceCreateWithURL(url as CFURL, imageMetadataOptions),
          CGImageSourceGetType(image) as String? == "public.png",
          CGImageSourceGetCount(image) == 1,
          CGImageSourceGetStatus(image) == .statusComplete,
          let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, imageMetadataOptions) as? [CFString: Any] else {
      return false
    }
    return properties[kCGImagePropertyPixelWidth] as? Int == width
      && properties[kCGImagePropertyPixelHeight] as? Int == height
  }

  private func pruneCache(in cache: URL, preserving output: URL) {
    let files = FileManager.default
    guard let entries = try? files.contentsOfDirectory(at: cache, includingPropertiesForKeys: Array(Self.cacheKeys)) else {
      return
    }
    let now = Date()
    lastPrune = now
    let candidates = entries.compactMap { url -> (url: URL, date: Date, size: Int)? in
      guard let info = try? url.resourceValues(forKeys: Self.cacheKeys), info.isRegularFile == true,
            let date = info.contentModificationDate, let size = info.fileSize else { return nil }
      if url.pathExtension == "partial" {
        // A different process using the same app container might still be writing this file.
        if now.timeIntervalSince(date) >= Self.cacheLifetime { try? files.removeItem(at: url) }
        return nil
      }
      guard url.pathExtension == "png", url.lastPathComponent.hasPrefix("waifu2x-art-upconv7-") else { return nil }
      return (url, date, size)
    }.sorted { $0.date > $1.date }

    var count = 1
    var bytes = (try? output.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
    for entry in candidates where entry.url.path != output.path {
      if now.timeIntervalSince(entry.date) >= Self.cacheLifetime
        || count >= Self.cacheFileLimit || entry.size > Self.cacheByteLimit - bytes {
        try? files.removeItem(at: entry.url)
      } else {
        count += 1
        bytes += entry.size
      }
    }
  }
}

private let imageMetadataOptions = [kCGImageSourceShouldCache: false] as CFDictionary

private struct UpscaleSource {
  // Input RGBA and the 2× output RGBA together use at most 140 MB.
  private static let pixelLimit = 7_000_000
  private static let dimensionLimit = 8_192
  private static let byteLimit = 24 * 1_024 * 1_024

  let bytes: Data
  let width: Int
  let height: Int
  private let url: URL
  private let stamp: FileStamp
  private let image: CGImageSource
  private let orientation: Int

  init(url: URL, widthLimit: Int) throws {
    let descriptor = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
    guard descriptor >= 0 else { throw ReaderUpscaleFailure.missingSource }
    defer { close(descriptor) }
    var info = stat()
    guard fstat(descriptor, &info) == 0, (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) else {
      throw ReaderUpscaleFailure.missingSource
    }
    guard info.st_size > 0 else { throw ReaderUpscaleFailure.unsupportedImage }
    guard info.st_size <= Self.byteLimit else { throw ReaderUpscaleFailure.resourceLimit }
    let stamp = FileStamp(info)
    let bytes = try Self.readBytes(from: descriptor, size: Int(info.st_size))
    guard fstat(descriptor, &info) == 0, stamp == FileStamp(info) else {
      throw ReaderUpscaleFailure.sourceChanged
    }

    guard let type = Self.stillImageType(bytes),
          let image = CGImageSourceCreateWithData(bytes as CFData, imageMetadataOptions),
          CGImageSourceGetType(image) as String? == type,
          CGImageSourceGetCount(image) == 1, CGImageSourceGetStatus(image) == .statusComplete,
          let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, imageMetadataOptions) as? [CFString: Any],
          let rawWidth = properties[kCGImagePropertyPixelWidth] as? Int, rawWidth > 0,
          let rawHeight = properties[kCGImagePropertyPixelHeight] as? Int, rawHeight > 0 else {
      throw ReaderUpscaleFailure.unsupportedImage
    }
    guard rawWidth < widthLimit else { throw ReaderUpscaleFailure.widthLimit }
    guard rawWidth <= Self.dimensionLimit, rawHeight <= Self.dimensionLimit, rawWidth * rawHeight <= Self.pixelLimit else {
      throw ReaderUpscaleFailure.resourceLimit
    }
    let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
    guard (1...8).contains(orientation) else { throw ReaderUpscaleFailure.unsupportedImage }

    self.url = url
    self.stamp = stamp
    self.bytes = bytes
    self.image = image
    self.orientation = orientation
    self.width = orientation >= 5 ? rawHeight : rawWidth
    self.height = orientation >= 5 ? rawWidth : rawHeight
    try checkUnchanged()
  }

  private static func readBytes(from descriptor: Int32, size: Int) throws -> Data {
    // Read one byte past the checked size to detect growth without an unbounded read.
    var bytes = Data(count: size + 1)
    let count = try bytes.withUnsafeMutableBytes { buffer in
      var offset = 0
      while offset < buffer.count {
        let length = min(buffer.count - offset, 256 * 1_024)
        let read = Darwin.read(descriptor, buffer.baseAddress!.advanced(by: offset), length)
        if read > 0 {
          offset += read
        } else if read == 0 {
          break
        } else if errno != EINTR {
          throw ReaderUpscaleFailure.failed
        }
      }
      return offset
    }
    guard count == size else { throw ReaderUpscaleFailure.sourceChanged }
    bytes.count = size
    return bytes
  }

  func checkUnchanged() throws {
    var info = stat()
    guard fstatat(AT_FDCWD, url.path, &info, 0) == 0, stamp == FileStamp(info) else {
      throw ReaderUpscaleFailure.sourceChanged
    }
  }

  func decode() throws -> CGImage {
    let decoded: CGImage?
    if orientation == 1 {
      decoded = CGImageSourceCreateImageAtIndex(image, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    } else {
      decoded = CGImageSourceCreateThumbnailAtIndex(image, 0, [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: max(width, height),
        kCGImageSourceShouldCacheImmediately: true,
      ] as CFDictionary)
    }
    guard let decoded = decoded, decoded.width == width, decoded.height == height,
          CGImageSourceGetStatusAtIndex(image, 0) == .statusComplete else {
      throw ReaderUpscaleFailure.unsupportedImage
    }
    return decoded
  }

  private static func stillImageType(_ bytes: Data) -> String? {
    if bytes.count >= 4, bytes.starts(with: [0xff, 0xd8, 0xff]),
       bytes[bytes.count - 2] == 0xff, bytes[bytes.count - 1] == 0xd9 {
      return "public.jpeg"
    }
    if bytes.starts(with: [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]) {
      // APNG's animation control chunk precedes the first IDAT, even for one frame.
      var offset = 8
      while offset <= bytes.count - 12 {
        let length = Int(bytes[offset]) << 24 | Int(bytes[offset + 1]) << 16
          | Int(bytes[offset + 2]) << 8 | Int(bytes[offset + 3])
        guard length <= bytes.count - offset - 12 else { return nil }
        let name = bytes[(offset + 4)..<(offset + 8)]
        if name.elementsEqual("acTL".utf8) { return nil }
        if name.elementsEqual("IDAT".utf8) { return "public.png" }
        offset += 12 + length
      }
      return nil
    }
    if bytes.count >= 21, bytes.prefix(4).elementsEqual("RIFF".utf8),
       bytes[8..<12].elementsEqual("WEBP".utf8) {
      let length = Int(bytes[4]) | Int(bytes[5]) << 8 | Int(bytes[6]) << 16 | Int(bytes[7]) << 24
      guard length + 8 == bytes.count else { return nil }
      if bytes[12..<16].elementsEqual("VP8X".utf8), bytes[20] & 0x02 != 0 { return nil }
      return "org.webmproject.webp"
    }
    return nil
  }
}

private struct FileStamp: Equatable {
  private let device: dev_t
  private let inode: ino_t
  private let size: off_t
  private let modifiedSeconds: Int
  private let modifiedNanoseconds: Int
  private let changedSeconds: Int
  private let changedNanoseconds: Int

  init(_ info: stat) {
    device = info.st_dev
    inode = info.st_ino
    size = info.st_size
    modifiedSeconds = info.st_mtimespec.tv_sec
    modifiedNanoseconds = info.st_mtimespec.tv_nsec
    changedSeconds = info.st_ctimespec.tv_sec
    changedNanoseconds = info.st_ctimespec.tv_nsec
  }
}

private final class Waifu2xArtModel {
  private static let tileSide = 128
  private static let halo = 7
  private static let inputSide = tileSide + 2 * halo
  private let model: MLModel
  private let input: MLMultiArray
  private let features: MLDictionaryFeatureProvider

  init(url: URL) throws {
    let configuration = MLModelConfiguration()
    configuration.computeUnits = .all
    model = try MLModel(contentsOf: url, configuration: configuration)
    input = try MLMultiArray(
      shape: [1, 3, NSNumber(value: Self.inputSide), NSNumber(value: Self.inputSide)], dataType: .float32
    )
    features = try MLDictionaryFeatureProvider(dictionary: ["rgb": MLFeatureValue(multiArray: input)])
  }

  func upscale(_ image: CGImage, cancellation: ReaderUpscaleCancellation) throws -> CGImage {
    try cancellation.check()
    let width = image.width
    let height = image.height
    let hasAlpha = ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
    guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
          let source = Self.raster(width: width, height: height, alpha: true, colorSpace: colorSpace),
          let pixels = source.data?.assumingMemoryBound(to: UInt8.self),
          let output = Self.raster(width: width * 2, height: height * 2, alpha: hasAlpha, colorSpace: colorSpace),
          let result = output.data?.assumingMemoryBound(to: UInt8.self) else {
      throw ReaderUpscaleFailure.resourceLimit
    }
    source.setBlendMode(.copy)
    source.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    defer { withExtendedLifetime(source) {} }

    for y in stride(from: 0, to: height, by: Self.tileSide) {
      for x in stride(from: 0, to: width, by: Self.tileSide) {
        try cancellation.check()
        try autoreleasepool {
          fillTile(from: pixels, width: width, height: height, x: x, y: y)
          let prediction = try model.prediction(from: features)
          try cancellation.check()
          guard let values = prediction.featureValue(for: "upscaled")?.multiArrayValue,
                values.dataType == .float32,
                values.shape.map(\.intValue) == [1, 3, Self.tileSide * 2, Self.tileSide * 2] else {
            throw ReaderUpscaleFailure.modelUnavailable
          }
          writeTile(values, to: result, source: pixels, width: width, height: height, x: x, y: y, hasAlpha: hasAlpha)
        }
      }
    }
    guard let resultImage = output.makeImage() else { throw ReaderUpscaleFailure.resourceLimit }
    return resultImage
  }

  private static func raster(width: Int, height: Int, alpha: Bool, colorSpace: CGColorSpace) -> CGContext? {
    let alphaInfo: CGImageAlphaInfo = alpha ? .premultipliedLast : .noneSkipLast
    return CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
      space: colorSpace, bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | alphaInfo.rawValue
    )
  }

  private func fillTile(from pixels: UnsafePointer<UInt8>, width: Int, height: Int, x: Int, y: Int) {
    let destination = input.dataPointer.assumingMemoryBound(to: Float.self)
    let steps = input.strides.dropFirst().map(\.intValue)
    let normalize: Float = 1 / 255
    for row in 0..<Self.inputSide {
      let sourceRow = min(height - 1, max(0, y + row - Self.halo)) * width * 4
      for column in 0..<Self.inputSide {
        // The seven-pixel halo comes from the original image. Replicate at the outer border.
        let source = sourceRow + 4 * min(width - 1, max(0, x + column - Self.halo))
        let target = row * steps[1] + column * steps[2]
        destination[target] = Float(pixels[source]) * normalize
        destination[target + steps[0]] = Float(pixels[source + 1]) * normalize
        destination[target + 2 * steps[0]] = Float(pixels[source + 2]) * normalize
      }
    }
  }

  private func writeTile(
    _ values: MLMultiArray, to output: UnsafeMutablePointer<UInt8>, source: UnsafePointer<UInt8>,
    width: Int, height: Int, x: Int, y: Int, hasAlpha: Bool
  ) {
    let samples = values.dataPointer.assumingMemoryBound(to: Float.self)
    let steps = values.strides.dropFirst().map(\.intValue)
    let tileWidth = 2 * min(Self.tileSide, width - x)
    let tileHeight = 2 * min(Self.tileSide, height - y)
    defer { withExtendedLifetime(values) {} }
    for row in 0..<tileHeight {
      for column in 0..<tileWidth {
        let outputX = 2 * x + column
        let outputY = 2 * y + row
        let target = (outputY * width * 2 + outputX) * 4
        let sample = row * steps[1] + column * steps[2]
        let alpha = hasAlpha ? Self.alpha(atX: outputX, y: outputY, in: source, width: width, height: height) : 255
        output[target] = Self.colorByte(samples[sample], alpha: alpha)
        output[target + 1] = Self.colorByte(samples[sample + steps[0]], alpha: alpha)
        output[target + 2] = Self.colorByte(samples[sample + 2 * steps[0]], alpha: alpha)
        output[target + 3] = alpha
      }
    }
  }

  // RGB is premultiplied. Resample only the alpha plane with bilinear weights.
  private static func alpha(atX x: Int, y: Int, in source: UnsafePointer<UInt8>, width: Int, height: Int) -> UInt8 {
    let column = x / 2
    let row = y / 2
    let adjacentColumn = x.isMultiple(of: 2) ? max(0, column - 1) : min(width - 1, column + 1)
    let adjacentRow = y.isMultiple(of: 2) ? max(0, row - 1) : min(height - 1, row + 1)
    let center = Int(source[(row * width + column) * 4 + 3])
    let horizontal = Int(source[(row * width + adjacentColumn) * 4 + 3])
    let vertical = Int(source[(adjacentRow * width + column) * 4 + 3])
    let diagonal = Int(source[(adjacentRow * width + adjacentColumn) * 4 + 3])
    return UInt8((9 * center + 3 * horizontal + 3 * vertical + diagonal + 8) / 16)
  }

  private static func colorByte(_ value: Float, alpha: UInt8) -> UInt8 {
    guard value.isFinite else { return 0 }
    return UInt8(min(Float(alpha), max(0, (value * 255).rounded())))
  }
}
