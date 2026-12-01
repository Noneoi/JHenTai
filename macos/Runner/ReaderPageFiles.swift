import CoreGraphics
import Darwin
import Foundation
import ImageIO

enum ReaderPageFileError: String, Error {
  case unavailable
  case changed
  case tooLarge
  case unsupported
  case failed
}

struct ReaderPageFileStamp {
  let revision: String
  let contentID: String
  let size: Int

  init?(_ info: stat) {
    guard info.st_mode & S_IFMT == S_IFREG, info.st_size > 0 else { return nil }
    size = Int(info.st_size)
    // The inode, creation and modification times survive renaming on the same
    // volume. Once published, ctime also guards against in-place modification.
    contentID = "\(info.st_dev):\(info.st_ino):\(size):\(info.st_birthtimespec.tv_sec):\(info.st_birthtimespec.tv_nsec):\(info.st_mtimespec.tv_sec):\(info.st_mtimespec.tv_nsec)"
    revision = "\(contentID):\(info.st_ctimespec.tv_sec):\(info.st_ctimespec.tv_nsec)"
  }

  static func read(at path: String) -> ReaderPageFileStamp? {
    let descriptor = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
    guard descriptor >= 0 else { return nil }
    defer { close(descriptor) }
    return read(descriptor)
  }

  static func read(_ descriptor: Int32) -> ReaderPageFileStamp? {
    var info = stat()
    return fstat(descriptor, &info) == 0 ? ReaderPageFileStamp(info) : nil
  }
}

/// Holds the open original while Dart reads its descriptor through Darwin's
/// /dev/fd. A concurrent rename cannot redirect that read to another file.
final class ReaderPageDecodeFile {
  let descriptor: Int32
  private let stamp: ReaderPageFileStamp

  init?(path: String) {
    let fd = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
    guard fd >= 0 else { return nil }
    guard let stamp = ReaderPageFileStamp.read(fd) else {
      close(fd)
      return nil
    }
    descriptor = fd
    self.stamp = stamp
  }

  var unchangedStamp: ReaderPageFileStamp? {
    ReaderPageFileStamp.read(descriptor)?.revision == stamp.revision ? stamp : nil
  }

  deinit { close(descriptor) }
}

struct ReaderPageFile: Equatable {
  let path: String
  let revision: String
  var url: URL { URL(fileURLWithPath: path) }

  init(path: String, revision: String) {
    self.path = path
    self.revision = revision
  }

  init?(arguments: [String: Any]) {
    guard let path = arguments["path"] as? String, Self.isFilePath(path),
          let revision = arguments["revision"] as? String, !revision.isEmpty else { return nil }
    self.init(path: path, revision: revision)
  }

  static func isFilePath(_ path: String) -> Bool {
    path.hasPrefix("/") && !path.utf8.contains(0)
  }

  func checkRevision() throws {
    var info = stat()
    guard fstatat(AT_FDCWD, path, &info, 0) == 0, let stamp = ReaderPageFileStamp(info) else {
      throw ReaderPageFileError.unavailable
    }
    guard stamp.revision == revision else { throw ReaderPageFileError.changed }
  }

  func withReadDescriptor<T>(_ work: (Int32, Int) throws -> T) throws -> T {
    let descriptor = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
    guard descriptor >= 0 else { throw ReaderPageFileError.unavailable }
    defer { close(descriptor) }
    guard let stamp = ReaderPageFileStamp.read(descriptor) else { throw ReaderPageFileError.unavailable }
    guard stamp.revision == revision else { throw ReaderPageFileError.changed }
    let value = try work(descriptor, stamp.size)
    guard ReaderPageFileStamp.read(descriptor)?.revision == revision else { throw ReaderPageFileError.changed }
    try checkRevision()
    return value
  }
}

private let readerPageImageOptions = [kCGImageSourceShouldCache: false] as CFDictionary

/// ImageIO applies EXIF orientation at thumbnail creation for both callers.
struct ReaderPageRaster {
  let source: CGImageSource
  let type: String
  let frameCount: Int
  let width: Int
  let height: Int
  let orientation: Int

  init?(at url: URL) {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, readerPageImageOptions),
          let type = CGImageSourceGetType(source) as String?,
          CGImageSourceGetStatus(source) == .statusComplete,
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, readerPageImageOptions) as? [CFString: Any],
          let width = properties[kCGImagePropertyPixelWidth] as? Int, width > 0,
          let height = properties[kCGImagePropertyPixelHeight] as? Int, height > 0 else { return nil }
    let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
    guard (1...8).contains(orientation) else { return nil }
    self.source = source
    self.type = type
    frameCount = CGImageSourceGetCount(source)
    self.width = orientation >= 5 ? height : width
    self.height = orientation >= 5 ? width : height
    self.orientation = orientation
  }

  func fits(maxSide: Int, maxPixels: Int) -> Bool {
    max(width, height) <= maxSide && width <= maxPixels / height
  }

  func uprightImage(maxSide: Int) -> CGImage? {
    let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: maxSide,
      kCGImageSourceShouldCacheImmediately: true,
    ] as CFDictionary)
    return CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete ? image : nil
  }
}
