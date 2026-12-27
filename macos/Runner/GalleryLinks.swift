import FlutterMacOS
import Foundation

/// FlutterAppDelegate forwards application(_:open:) to weak lifecycle delegates.
/// Only keep requests in memory, including during a cold launch behind the lock.
final class GalleryLinks: NSObject, FlutterAppLifecycleDelegate {
  static let shared = GalleryLinks()
  private var pending: [String] = []
  private var sending = false
  private var send: (([String], @escaping () -> Void) -> Void)?

  func register(with messenger: FlutterBinaryMessenger, activate: @escaping () -> Void) {
    let channel = FlutterMethodChannel(name: "jhentai/gallery_links", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "ready" else {
        result(FlutterMethodNotImplemented)
        return
      }
      self?.send = { links, done in
        channel.invokeMethod("open", arguments: links) { accepted in
          // The Dart handler validates the entire address before requesting focus.
          if accepted as? Bool == true { activate() }
          done()
        }
      }
      result(nil)
      self?.flush()
    }
  }

  func handleOpen(_ urls: [URL]) -> Bool {
    var handled = false
    for url in urls {
      let value = url.absoluteString
      guard value.utf8.count <= 4096, value.hasPrefix("jhentai://open?url=") else { continue }
      handled = true
      pending.removeAll { $0 == value }
      pending.append(value)
      if pending.count > 8 { pending.removeFirst() }
    }
    flush()
    return handled
  }

  private func flush() {
    guard let send = send, !sending, !pending.isEmpty else { return }
    let batch = pending
    pending.removeAll()
    sending = true
    send(batch) { [weak self] in
      self?.sending = false
      self?.flush()
    }
  }
}
