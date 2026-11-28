import Cocoa
import UniformTypeIdentifiers

@MainActor
func presentSingleImageSavePanel(
  for window: NSWindow,
  source: URL,
  fileName: String,
  completion: @escaping (Result<Bool, Error>) -> Void
) {
  guard window.attachedSheet == nil else {
    completion(.failure(CocoaError(.fileWriteUnknown)))
    return
  }

  let name = fileName as NSString
  let fileExtension = name.pathExtension
  guard name.lastPathComponent == fileName, !fileExtension.isEmpty else {
    completion(.failure(CocoaError(.fileWriteInvalidFileName)))
    return
  }

  let panel = NSSavePanel()
  // AppKit restores this panel's directory and grants fresh access to each chosen file.
  panel.identifier = NSUserInterfaceItemIdentifier("JHenTaiSingleImageSaveAs")
  if #available(macOS 11.0, *) {
    guard let type = UTType(filenameExtension: fileExtension) else {
      completion(.failure(CocoaError(.fileWriteInvalidFileName)))
      return
    }
    panel.allowedContentTypes = [type]
  } else {
    panel.allowedFileTypes = [fileExtension]
  }
  panel.allowsOtherFileTypes = false
  panel.isExtensionHidden = false
  panel.showsTagField = false
  panel.nameFieldStringValue = fileName

  panel.beginSheetModal(for: window) { response in
    if response == .cancel {
      completion(.success(false))
      return
    }
    guard response == .OK, let destination = panel.url else {
      completion(.failure(CocoaError(.fileWriteUnknown)))
      return
    }

    DispatchQueue.global(qos: .userInitiated).async {
      let saved = Result {
        // AppKit starts security-scoped access for the URL returned by the panel.
        defer { destination.stopAccessingSecurityScopedResource() }
        try writeSingleImageSave(from: source, to: destination)
        return true
      }
      DispatchQueue.main.async { completion(saved) }
    }
  }
}
