import Foundation

func writeSingleImageSave(from source: URL, to destination: URL) throws {
  let data = try Data(contentsOf: source, options: .mappedIfSafe)
  guard !data.isEmpty else {
    throw CocoaError(.fileReadCorruptFile)
  }

  // Foundation stages the replacement before updating the selected file.
  try data.write(to: destination, options: .atomic)
}
