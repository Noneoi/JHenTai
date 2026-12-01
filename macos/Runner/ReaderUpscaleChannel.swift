import FlutterMacOS
import Foundation

enum ReaderUpscaleChannel {
  static func register(with messenger: FlutterBinaryMessenger) {
    #if arch(arm64)
    let channel = FlutterMethodChannel(name: "jhentai/reader_super_resolution", binaryMessenger: messenger)
    channel.setMethodCallHandler(handle)
    #endif
  }

  private static func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "request", "cancel", "promote":
      break
    default:
      result(FlutterMethodNotImplemented)
      return
    }
    guard let arguments = call.arguments as? [String: Any], let id = arguments["id"] as? Int, id > 0 else {
      result(FlutterError(code: "invalid_arguments", message: nil, details: nil))
      return
    }

    switch call.method {
    case "cancel":
      ReaderUpscaleQueue.shared.cancel(id: id)
      result(nil)
    case "promote":
      ReaderUpscaleQueue.shared.promote(id: id)
      result(nil)
    default:
      guard let path = arguments["path"] as? String, (path as NSString).isAbsolutePath,
            let widthLimit = arguments["widthLimit"] as? Int, (1...2_160).contains(widthLimit),
            let foreground = arguments["foreground"] as? Bool else {
        result(FlutterError(code: "invalid_arguments", message: nil, details: nil))
        return
      }
      ReaderUpscaleQueue.shared.submit(
        id: id, source: URL(fileURLWithPath: path), widthLimit: widthLimit, foreground: foreground
      ) { outcome in
        switch outcome {
        case .success(let image):
          result([
            "status": "ready", "path": image.url.path, "width": image.width, "height": image.height,
            "sourceDigest": image.sourceDigest, "modelId": image.modelID, "cacheHit": image.cacheHit,
          ])
        case .failure(let failure):
          result(["status": failure.rawValue])
        }
      }
    }
  }
}
