import AppKit
import FlutterMacOS
import Foundation

final class ReaderPageOperationsChannel {
  static func register(with messenger: FlutterBinaryMessenger) {
    #if arch(arm64)
    let worker = ReaderPageOperationsChannel()
    FlutterMethodChannel(name: "jhentai/reader_page_operations", binaryMessenger: messenger)
      .setMethodCallHandler(worker.handle)
    #endif
  }

  private let cropWorker = DispatchQueue(label: "jhentai.reader.margin-detection", qos: .userInitiated)
  private let clipboardWorker = DispatchQueue(label: "jhentai.reader.clipboard", qos: .userInitiated)
  private let detector = ReaderWhiteMargins()
  private var outstandingCrops = 0
  private var decoding = [String: ReaderPageDecodeFile]()
  private var preparingCopy = false
  private var pendingCopy: (id: String, clipboard: ReaderPageClipboard, batch: ReaderClipboardBatch)?

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "openForDecode":
      guard let path = call.arguments as? String, ReaderPageFile.isFilePath(path) else { return invalidArguments(result) }
      DispatchQueue.global(qos: .userInitiated).async {
        let file = ReaderPageDecodeFile(path: path)
        DispatchQueue.main.async {
          guard let file = file else { return result(nil) }
          let id = UUID().uuidString
          self.decoding[id] = file
          result([id, "/dev/fd/\(file.descriptor)"])
        }
      }
    case "finishDecode":
      guard let id = call.arguments as? String else { return invalidArguments(result) }
      guard let file = decoding.removeValue(forKey: id) else { return result(nil) }
      DispatchQueue.global(qos: .userInitiated).async {
        let stamp = file.unchangedStamp
        DispatchQueue.main.async { result(stamp.map { [$0.revision, $0.contentID] }) }
      }
    case "fileStamps":
      guard let paths = call.arguments as? [String], paths.count <= 48,
            paths.allSatisfy(ReaderPageFile.isFilePath) else { return invalidArguments(result) }
      DispatchQueue.global(qos: .userInitiated).async {
        let stamps: [Any] = paths.map { path in
          guard let stamp = ReaderPageFileStamp.read(at: path) else { return NSNull() }
          return [stamp.revision, stamp.contentID]
        }
        DispatchQueue.main.async { result(stamps) }
      }
    case "detectWhiteMargins":
      guard let arguments = call.arguments as? [String: Any], let file = ReaderPageFile(arguments: arguments) else {
        return invalidArguments(result)
      }
      detectMargins(file, result: result)
    case "prepareClipboard":
      guard let arguments = call.arguments as? [[String: Any]] else { return invalidArguments(result) }
      let sources = arguments.compactMap(ReaderClipboardSource.init(arguments:))
      guard sources.count == arguments.count else { return invalidArguments(result) }
      prepareClipboard(sources, result: result)
    case "commitClipboard", "discardClipboard":
      guard let id = pendingCopy?.id, id == call.arguments as? String, let pending = pendingCopy else {
        if call.method == "discardClipboard" {
          result(nil)
        } else {
          result(["status": "cancelled"])
        }
        return
      }
      pendingCopy = nil
      if call.method == "discardClipboard" {
        clipboardWorker.async { pending.clipboard.discard(pending.batch) }
        result(nil)
      } else {
        commitClipboard(pending.batch, clipboard: pending.clipboard, result: result)
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func invalidArguments(_ result: FlutterResult) {
    result(FlutterError(code: "invalid_arguments", message: nil, details: nil))
  }

  private func detectMargins(_ file: ReaderPageFile, result: @escaping FlutterResult) {
    guard outstandingCrops < 4 else {
      result(["status": "cancelled"])
      return
    }
    outstandingCrops += 1
    cropWorker.async {
      let reply = autoreleasepool { () -> [String: Any] in
        do {
          return try self.detector.detect(file)
        } catch {
          return ["status": ((error as? ReaderPageFileError) ?? .failed).rawValue]
        }
      }
      DispatchQueue.main.async {
        self.outstandingCrops -= 1
        result(reply)
      }
    }
  }

  private func prepareClipboard(_ sources: [ReaderClipboardSource], result: @escaping FlutterResult) {
    guard !preparingCopy, pendingCopy == nil else {
      result(["status": "failed"])
      return
    }
    preparingCopy = true
    clipboardWorker.async {
      do {
        let clipboard = try ReaderPageClipboard(directory: ReaderPageClipboard.applicationDirectory())
        let batch = try clipboard.prepare(sources)
        let id = UUID().uuidString
        DispatchQueue.main.async {
          self.preparingCopy = false
          self.pendingCopy = (id, clipboard, batch)
          self.expireClipboardPreparation(id)
          result(["id": id])
        }
      } catch {
        let failure = (error as? ReaderClipboardFailure) ?? ReaderClipboardFailure(error: .failed, pageIndex: nil)
        DispatchQueue.main.async {
          self.preparingCopy = false
          result(failure.reply)
        }
      }
    }
  }

  private func expireClipboardPreparation(_ id: String) {
    DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in
      guard let self = self, let pending = self.pendingCopy, pending.id == id else { return }
      self.pendingCopy = nil
      self.clipboardWorker.async { pending.clipboard.discard(pending.batch) }
    }
  }

  private func commitClipboard(_ batch: ReaderClipboardBatch, clipboard: ReaderPageClipboard, result: FlutterResult) {
    do {
      try batch.publish(to: .general)
      clipboardWorker.async { clipboard.prune(keeping: batch) }
      result(["status": "copied", "count": batch.items.count])
    } catch {
      clipboardWorker.async { clipboard.discard(batch) }
      result(((error as? ReaderClipboardFailure) ?? ReaderClipboardFailure(error: .failed, pageIndex: nil)).reply)
    }
  }
}
