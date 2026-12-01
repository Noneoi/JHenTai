import AppKit
import CoreServices
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct ReaderClipboardSource {
  let pageIndex: Int
  let name: String
  let file: ReaderPageFile

  init?(arguments: [String: Any]) {
    guard let index = arguments["index"] as? Int, index >= 0,
          let name = arguments["name"] as? String, name.hasPrefix("page-"), name.utf8.count < 80,
          (name as NSString).lastPathComponent == name, !name.utf8.contains(0),
          let file = ReaderPageFile(arguments: arguments) else { return nil }
    pageIndex = index
    self.name = name
    self.file = file
  }
}

struct ReaderClipboardFailure: Error {
  let error: ReaderPageFileError
  let pageIndex: Int?

  var reply: [String: Any] {
    var result: [String: Any] = ["status": error.rawValue]
    if let index = pageIndex { result["index"] = index }
    return result
  }
}

struct ReaderClipboardBatch {
  let directory: URL
  let items: [Item]
  let bytes: Int

  struct Item {
    let source: ReaderClipboardSource
    let staged: ReaderPageFile
    let png: Data
  }

  /// Call on the main thread only, after all files and image representations
  /// are ready. The caller can inject a named pasteboard in tests.
  func publish(to pasteboard: NSPasteboard) throws {
    let objects = try items.map { item in
      let object = NSPasteboardItem()
      guard object.setString(item.staged.url.absoluteString, forType: .fileURL),
            object.setData(item.png, forType: .png) else {
        throw ReaderClipboardFailure(error: .failed, pageIndex: item.source.pageIndex)
      }
      return object
    }
    for item in items {
      do {
        try item.source.file.checkRevision()
        try item.staged.checkRevision()
      } catch {
        throw ReaderClipboardFailure(error: (error as? ReaderPageFileError) ?? .failed, pageIndex: item.source.pageIndex)
      }
    }
    pasteboard.prepareForNewContents(with: .currentHostOnly)
    guard pasteboard.writeObjects(objects) else {
      throw ReaderClipboardFailure(error: .failed, pageIndex: nil)
    }
  }
}

/// Staged URL files survive the originating reader and the application. The
/// destination directory has a separate lifetime from the source cache.
final class ReaderPageClipboard {
  static let pageLimit = 32
  private static let fileBudget = 128 * 1_024 * 1_024
  private static let pngBudget = 96 * 1_024 * 1_024
  private static let retainedBudget = 256 * 1_024 * 1_024
  private static let retainedCount = 4
  private static let lifetime: TimeInterval = 24 * 3_600
  private static let pngIdentifier = "public.png"

  private let directory: URL
  private let files = FileManager.default

  init(directory: URL) {
    self.directory = directory
  }

  static func applicationDirectory() throws -> URL {
    let caches = try FileManager.default.url(
      for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true
    )
    return caches
      .appendingPathComponent(Bundle.main.bundleIdentifier ?? "JHenTai", isDirectory: true)
      .appendingPathComponent("ReaderClipboard", isDirectory: true)
  }

  func prepare(_ sources: [ReaderClipboardSource]) throws -> ReaderClipboardBatch {
    guard !sources.isEmpty, sources.count <= Self.pageLimit else {
      throw ReaderClipboardFailure(error: .tooLarge, pageIndex: nil)
    }
    let ordered = sources.sorted { $0.pageIndex < $1.pageIndex }
    guard Set(ordered.map { $0.pageIndex }).count == sources.count else {
      throw ReaderClipboardFailure(error: .changed, pageIndex: nil)
    }

    let target = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try files.createDirectory(at: target, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    var items = [ReaderClipboardBatch.Item]()
    var fileBytes = 0
    var pngBytes = 0
    do {
      for source in ordered {
        do {
          let item = try autoreleasepool {
            let staged = target.appendingPathComponent(source.name, isDirectory: false)
            fileBytes += try snapshot(source.file, at: staged, limit: Self.fileBudget - fileBytes)
            return try imageItem(for: source, staged: staged, pngLimit: Self.pngBudget - pngBytes)
          }
          pngBytes += item.png.count
          items.append(item)
        } catch {
          throw ReaderClipboardFailure(error: (error as? ReaderPageFileError) ?? .failed, pageIndex: source.pageIndex)
        }
      }
      return ReaderClipboardBatch(directory: target, items: items, bytes: fileBytes)
    } catch {
      try? files.removeItem(at: target)
      throw error
    }
  }

  func discard(_ batch: ReaderClipboardBatch) {
    try? files.removeItem(at: batch.directory)
  }

  /// Only remove aged handoffs and the oldest batches when over budget. Prune
  /// after publication so a failed/cancelled attempt cannot remove old URLs.
  func prune(keeping batch: ReaderClipboardBatch) {
    let keys: Set<URLResourceKey> = [.isDirectoryKey, .contentModificationDateKey, .fileSizeKey]
    guard let entries = try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys)) else { return }
    let candidates = entries.compactMap { entry -> (url: URL, touched: Date)? in
      guard entry.lastPathComponent != batch.directory.lastPathComponent,
            UUID(uuidString: entry.lastPathComponent) != nil,
            let meta = try? entry.resourceValues(forKeys: keys), meta.isDirectory == true,
            let touched = meta.contentModificationDate else { return nil }
      return (url: entry, touched: touched)
    }.sorted { $0.touched > $1.touched }

    var bytes = batch.bytes
    var count = 1
    let now = Date()
    for candidate in candidates {
      let contents = (try? files.contentsOfDirectory(at: candidate.url, includingPropertiesForKeys: Array(keys))) ?? []
      let size = contents.reduce(0) { total, item in
        total + ((try? item.resourceValues(forKeys: keys).fileSize) ?? 0)
      }
      if now.timeIntervalSince(candidate.touched) >= Self.lifetime
        || count >= Self.retainedCount || size > Self.retainedBudget - bytes {
        try? files.removeItem(at: candidate.url)
      } else {
        bytes += size
        count += 1
      }
    }
  }

  private func snapshot(_ file: ReaderPageFile, at url: URL, limit: Int) throws -> Int {
    try file.withReadDescriptor { input, size in
      guard size <= limit else { throw ReaderPageFileError.tooLarge }
      // COPYFILE_DATA produces an independent file even when an original page
      // is a symlink. Supplying the checked descriptor avoids reopening it.
      let output = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
      guard output >= 0 else { throw ReaderPageFileError.failed }
      defer { close(output) }
      guard fcopyfile(input, output, nil, UInt32(COPYFILE_DATA)) == 0 else { throw ReaderPageFileError.failed }
      var info = stat()
      guard fstat(output, &info) == 0, info.st_size == size else { throw ReaderPageFileError.changed }
      return size
    }
  }

  private func imageItem(for input: ReaderClipboardSource, staged: URL, pngLimit: Int) throws -> ReaderClipboardBatch.Item {
    guard let raster = ReaderPageRaster(at: staged),
          let fileExtension = Self.filenameExtension(for: raster.type, keeping: staged.pathExtension) else {
      throw ReaderPageFileError.unsupported
    }
    guard raster.fits(maxSide: 16_384, maxPixels: 20_000_000), pngLimit > 0 else {
      throw ReaderPageFileError.tooLarge
    }
    let png: Data
    if raster.type == Self.pngIdentifier, raster.orientation == 1, raster.frameCount == 1 {
      // PNG sources already have a pasteable image representation.
      let size = try staged.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
      guard size <= pngLimit else { throw ReaderPageFileError.tooLarge }
      png = try Data(contentsOf: staged, options: [.mappedIfSafe])
    } else {
      guard let image = raster.uprightImage(maxSide: max(raster.width, raster.height)) else {
        throw ReaderPageFileError.unsupported
      }
      let output = NSMutableData()
      guard let writer = CGImageDestinationCreateWithData(output, Self.pngIdentifier as CFString, 1, nil) else {
        throw ReaderPageFileError.failed
      }
      CGImageDestinationAddImage(writer, image, nil)
      guard CGImageDestinationFinalize(writer) else { throw ReaderPageFileError.failed }
      guard output.length <= pngLimit else { throw ReaderPageFileError.tooLarge }
      png = output as Data
    }

    var url = staged
    if staged.pathExtension != fileExtension {
      url = staged.deletingPathExtension().appendingPathExtension(fileExtension)
      try files.moveItem(at: staged, to: url)
    }
    guard let stamp = ReaderPageFileStamp.read(at: url.path) else { throw ReaderPageFileError.failed }
    let snapshot = ReaderPageFile(path: url.path, revision: stamp.revision)
    return ReaderClipboardBatch.Item(source: input, staged: snapshot, png: png)
  }

  private static func filenameExtension(for identifier: String, keeping current: String) -> String? {
    if #available(macOS 11.0, *) {
      guard let type = UTType(identifier), let preferred = type.preferredFilenameExtension else { return nil }
      return UTType(filenameExtension: current) == type ? current : preferred
    }

    let type = identifier as CFString
    guard let preferred = UTTypeCopyPreferredTagWithClass(type, kUTTagClassFilenameExtension)?.takeRetainedValue() else {
      return nil
    }
    if let currentType = UTTypeCreatePreferredIdentifierForTag(
      kUTTagClassFilenameExtension, current as CFString, nil
    )?.takeRetainedValue(), UTTypeEqual(currentType, type) {
      return current
    }
    return preferred as String
  }
}
