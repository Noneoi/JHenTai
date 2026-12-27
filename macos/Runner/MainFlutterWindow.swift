import Cocoa
import FlutterMacOS
import window_manager

class MainFlutterWindow: NSWindow {
  private let singleImageSaveDirectory = SingleImageSaveDirectory()
  private var fullScreenTransition: FullScreenTransition?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController.init()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    ReaderUpscaleChannel.register(with: flutterViewController.engine.binaryMessenger)
    ReaderPageOperationsChannel.register(with: flutterViewController.engine.binaryMessenger)
    ReaderLanguageChannel.register(with: flutterViewController.engine.binaryMessenger, window: self)

    let windowRegistrar = flutterViewController.registrar(forPlugin: "JHenTaiWindow")
    let windowChannel = FlutterMethodChannel(name: "jhentai/window", binaryMessenger: windowRegistrar.messenger)
    windowChannel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "contentSize" else {
        result(FlutterMethodNotImplemented)
        return
      }
      let readContentSize = { result(MainFlutterWindow.contentSize(of: windowRegistrar.view)) }
      if let transition = self?.fullScreenTransition {
        transition.completions.append(readContentSize)
      } else {
        readContentSize()
      }
    }

    GalleryLinks.shared.register(with: flutterViewController.engine.binaryMessenger) { [weak self] in
      self?.showMainWindow()
    }

    let notifications = GalleryDownloadNotifications.shared
    let notificationsChannel = FlutterMethodChannel(
      name: "jhentai/gallery_download_notifications",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    notifications.onOpen = { [weak self] in
      self?.showMainWindow()
      notificationsChannel.invokeMethod("openDownloads", arguments: nil)
    }
    notificationsChannel.setMethodCallHandler { call, result in
      switch call.method {
      case "status", "requestAuthorization":
        notifications.getStatus(requestPermission: call.method == "requestAuthorization") { result($0) }
      case "setEnabled":
        guard let enabled = call.arguments as? Bool else {
          result(FlutterError(code: "invalid_arguments", message: nil, details: nil))
          return
        }
        notifications.setEnabled(enabled)
        result(nil)
      case "takeOpenRequest":
        result(notifications.takeOpenRequest())
      case "showSummary":
        guard let arguments = call.arguments as? [String: Any],
              let id = arguments["id"] as? String, !id.isEmpty,
              let completed = arguments["completed"] as? Int, completed >= 0,
              let failed = arguments["failed"] as? Int, failed >= 0,
              completed > 0 || failed > 0,
              let language = arguments["language"] as? String else {
          result(FlutterError(code: "invalid_arguments", message: nil, details: nil))
          return
        }
        notifications.showSummary(id: id, completed: completed, failed: failed, language: language) { delivery, status in
          result(["delivery": delivery, "status": status])
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    let directoryChannel = FlutterMethodChannel(
      name: "jhentai/single_image_save_directory",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    directoryChannel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(FlutterError(code: "window_unavailable", message: nil, details: nil))
        return
      }

      func sendError(_ error: Error) {
        result(FlutterError(code: "single_image_save_directory", message: error.localizedDescription, details: nil))
      }

      switch call.method {
      case "restore":
        do {
          result(try self.singleImageSaveDirectory.restore())
        } catch {
          sendError(error)
        }
      case "choose":
        self.singleImageSaveDirectory.choose(for: self) { selection in
          switch selection {
          case .success(let path): result(path)
          case .failure(let error): sendError(error)
          }
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    let saveAsChannel = FlutterMethodChannel(
      name: "jhentai/single_image_save_as",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    saveAsChannel.setMethodCallHandler { [weak self] call, result in
      if call.method == "cloneCache" {
        cloneSingleImageCache(call.arguments, result: result)
        return
      }
      guard call.method == "save" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard let window = self else {
        result(FlutterError(code: "window_unavailable", message: nil, details: nil))
        return
      }
      guard let arguments = call.arguments as? [String: String],
            let fileName = arguments["fileName"], let sourcePath = arguments["sourcePath"],
            (sourcePath as NSString).isAbsolutePath else {
        result(FlutterError(code: "invalid_arguments", message: nil, details: nil))
        return
      }

      presentSingleImageSavePanel(for: window, source: URL(fileURLWithPath: sourcePath), fileName: fileName) { saved in
        switch saved {
        case .success(let didSave): result(didSave)
        case .failure(let error): result(FlutterError(code: "single_image_save_as", message: error.localizedDescription, details: nil))
        }
      }
    }

    super.awakeFromNib()
  }

  private func showMainWindow() {
    NSApp.unhide(nil)
    deminiaturize(nil)
    makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }

  // Match the embedder's integer backing pixels and devicePixelRatio on the rendering view.
  // NSWindow.frame includes the title bar and can have a different orientation near a square.
  private static func contentSize(of view: NSView?) -> [Double]? {
    guard let view = view, let scale = view.layer?.contentsScale, scale > 0 else { return nil }
    let pixels = view.convertToBacking(view.bounds).size
    return [Double(Int(pixels.width)) / scale, Double(Int(pixels.height)) / scale]
  }

  override func toggleFullScreen(_ sender: Any?) {
    guard fullScreenTransition == nil, isVisible, !isMiniaturized,
          !collectionBehavior.contains(.fullScreenNone), !collectionBehavior.contains(.fullScreenAuxiliary) else {
      super.toggleFullScreen(sender)
      return
    }
    let transition = FullScreenTransition(forwardingTo: delegate)
    fullScreenTransition = transition
    transition.completions.append { [weak self, weak transition] in
      if self?.delegate === transition { self?.delegate = transition?.previous }
      self?.fullScreenTransition = nil
    }
    delegate = transition
    super.toggleFullScreen(sender)
  }
  
  override public func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
      super.order(place, relativeTo: otherWin)
      hiddenWindowAtLaunch()
   }
}

/// toggleFullScreen returns before the space transition. Keep the window manager's delegate
/// callbacks intact and release pending viewport reads on success, failure or window closure.
private final class FullScreenTransition: NSObject, NSWindowDelegate {
  let previous: NSWindowDelegate?
  var completions: [() -> Void] = []

  init(forwardingTo previous: NSWindowDelegate?) {
    self.previous = previous
  }

  private func finish() {
    let callbacks = completions
    completions.removeAll()
    callbacks.forEach { $0() }
  }

  override func responds(to selector: Selector!) -> Bool {
    super.responds(to: selector) || previous?.responds(to: selector) == true
  }

  override func forwardingTarget(for selector: Selector!) -> Any? { previous }

  func windowDidEnterFullScreen(_ notification: Notification) {
    previous?.windowDidEnterFullScreen?(notification)
    finish()
  }

  func windowDidFailToEnterFullScreen(_ window: NSWindow) {
    previous?.windowDidFailToEnterFullScreen?(window)
    finish()
  }

  func windowDidExitFullScreen(_ notification: Notification) {
    previous?.windowDidExitFullScreen?(notification)
    finish()
  }

  func windowDidFailToExitFullScreen(_ window: NSWindow) {
    previous?.windowDidFailToExitFullScreen?(window)
    finish()
  }

  func windowWillClose(_ notification: Notification) {
    previous?.windowWillClose?(notification)
    finish()
  }
}
