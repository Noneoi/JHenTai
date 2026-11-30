import Cocoa
import FlutterMacOS
import window_manager

class MainFlutterWindow: NSWindow {
  private let singleImageSaveDirectory = SingleImageSaveDirectory()

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController.init()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    let notifications = GalleryDownloadNotifications.shared
    let notificationsChannel = FlutterMethodChannel(
      name: "jhentai/gallery_download_notifications",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    notifications.onOpen = { [weak self] in
      NSApp.unhide(nil)
      self?.deminiaturize(nil)
      self?.makeKeyAndOrderFront(nil)
      NSApp.activate(ignoringOtherApps: true)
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
  
  override public func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
      super.order(place, relativeTo: otherWin)
      hiddenWindowAtLaunch()
   }
}
