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
