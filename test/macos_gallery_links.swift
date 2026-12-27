// Standalone Runner protocol smoke test. Link with FlutterMacOS and compile
// alongside macos/Runner/GalleryLinks.swift. No application or window is run.
import FlutterMacOS
import Foundation

private final class Messenger: NSObject, FlutterBinaryMessenger {
  let codec = FlutterStandardMethodCodec.sharedInstance()
  var handler: FlutterBinaryMessageHandler?
  var batches: [[String]] = []
  var reply: FlutterBinaryReply?

  func send(onChannel channel: String, message: Data?) { preconditionFailure() }

  func send(onChannel channel: String, message: Data?, binaryReply callback: FlutterBinaryReply?) {
    precondition(channel == "jhentai/gallery_links")
    let call = codec.decodeMethodCall(message!)
    precondition(call.method == "open")
    batches.append(call.arguments as! [String])
    reply = callback
  }

  func setMessageHandlerOnChannel(_ channel: String, binaryMessageHandler handler: FlutterBinaryMessageHandler?) -> FlutterBinaryMessengerConnection {
    precondition(channel == "jhentai/gallery_links")
    self.handler = handler
    return 1
  }

  func cleanUpConnection(_ connection: FlutterBinaryMessengerConnection) {}
}

@main
struct GalleryLinksSmokeTest {
  static func main() {
    let messenger = Messenger()
    let receiver = GalleryLinks()
    let delegate: FlutterAppLifecycleDelegate = receiver
    var activations = 0
    func link(_ id: Int) -> URL {
      URL(string: "jhentai://open?url=https%3A%2F%2Fe-hentai.org%2Fg%2F\(id)%2Fabcdef1234%2F")!
    }

    precondition(delegate.handleOpen?([URL(string: "other://open")!]) == false)
    precondition(delegate.handleOpen?([link(1), link(1)]) == true)
    receiver.register(with: messenger) { activations += 1 }
    precondition(messenger.batches.isEmpty)
    let ready = FlutterMethodCall(methodName: "ready", arguments: nil)
    var acknowledged = false
    messenger.handler!(messenger.codec.encode(ready)) { data in
      acknowledged = data == messenger.codec.encodeSuccessEnvelope(nil)
    }
    precondition(acknowledged && messenger.batches == [[link(1).absoluteString]])
    precondition(delegate.handleOpen?((2...12).map(link)) == true)
    precondition(messenger.batches.count == 1)
    messenger.reply!(messenger.codec.encodeSuccessEnvelope(true))
    precondition(activations == 1)
    precondition(messenger.batches.last == (5...12).map { link($0).absoluteString })
    messenger.reply!(messenger.codec.encodeSuccessEnvelope(false))
    precondition(activations == 1)
    precondition(delegate.handleOpen?([link(13)]) == true)
    messenger.reply!(messenger.codec.encodeSuccessEnvelope(true))
    precondition(activations == 2 && messenger.batches.count == 3)
    print("GalleryLinks protocol and delivery checks passed")
  }
}
