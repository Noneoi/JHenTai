import Foundation
import Vision

#if compiler(>=6.2) && canImport(Translation)
import Translation
#endif

enum ReaderTextLanguage: String {
  case chinese
  case japanese

  var visionLanguages: [String] {
    switch self {
    case .chinese: return ["zh-Hans", "zh-Hant"]
    case .japanese: return ["ja"]
    }
  }

  static func suggested(for lines: [String]) -> Self? {
    var containsHan = false
    for line in lines {
      for scalar in line.unicodeScalars {
        switch scalar.value {
        case 0x3041...0x309F, 0x30A1...0x30FA, 0x31F0...0x31FF, 0xFF66...0xFF9D:
          return .japanese
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2FA1F:
          containsHan = true
        default:
          continue
        }
      }
    }
    return containsHan ? .chinese : nil
  }
}

enum ReaderTextStatus: String {
  case ready
  case noText
  case unavailable
  case cancelled
  case unsupported
  case oldSystem
  case missingLanguagePack
  case noVoice
  case failed
}

enum ReaderLanguageOutcome {
  case status(ReaderTextStatus)
  case recognized([String], ReaderTextLanguage?)
  case translated(String)

  var reply: [String: Any] {
    switch self {
    case .status(let status):
      return ["status": status.rawValue]
    case .recognized(let lines, let language):
      var reply: [String: Any] = ["status": ReaderTextStatus.ready.rawValue, "lines": lines]
      reply["language"] = language?.rawValue
      return reply
    case .translated(let translation):
      return ["status": ReaderTextStatus.ready.rawValue, "translation": translation]
    }
  }
}

final class ReaderTextRecognition {
  private let request = VNRecognizeTextRequest()

  func cancel() {
    request.cancel()
  }

  func recognize(at path: String, language: ReaderTextLanguage?) -> ReaderLanguageOutcome {
    guard #available(macOS 12, *) else { return .status(.unsupported) }
    guard let stamp = ReaderPageFileStamp.read(at: path) else { return .status(.unavailable) }
    // Limit source decoding and send only an upright single-frame raster to Vision.
    guard stamp.size <= 32 * 1_024 * 1_024,
          let raster = ReaderPageRaster(at: URL(fileURLWithPath: path)),
          raster.frameCount == 1, raster.fits(maxSide: 8_192, maxPixels: 24_000_000),
          let image = raster.uprightImage(maxSide: 4_096) else {
      return .status(.unsupported)
    }
    do {
      request.recognitionLevel = .accurate
      request.usesLanguageCorrection = true
      let supported = try request.supportedRecognitionLanguages()
      let requested = language?.visionLanguages ?? (ReaderTextLanguage.japanese.visionLanguages + ReaderTextLanguage.chinese.visionLanguages)
      let languages = requested.filter(supported.contains)
      guard !languages.isEmpty else { return .status(.unsupported) }
      request.recognitionLanguages = languages
      if #available(macOS 13, *), language == nil {
        request.automaticallyDetectsLanguage = true
      }
      try VNImageRequestHandler(cgImage: image).perform([request])
      let lines = readingOrder(request.results ?? [])
      guard !lines.isEmpty else { return .status(.noText) }
      return .recognized(lines, language ?? ReaderTextLanguage.suggested(for: lines))
    } catch {
      return .status(.failed)
    }
  }

  private func readingOrder(_ observations: [VNRecognizedTextObservation]) -> [String] {
    typealias Line = (text: String, bounds: CGRect)
    let lines = observations.compactMap { observation -> Line? in
      guard let text = observation.topCandidates(1).first?.string.trimmingCharacters(in: .whitespacesAndNewlines),
            !text.isEmpty else { return nil }
      return (text, observation.boundingBox)
    }.sorted { $0.bounds.midY > $1.bounds.midY }

    // Vision uses a lower-left origin. Group slightly misaligned segments into
    // a row before sorting left to right, without a fuzzy sort comparator.
    var rows = [[Line]]()
    for line in lines {
      if let first = rows.last?.first,
         first.bounds.midY - line.bounds.midY <= min(first.bounds.height, line.bounds.height) / 2 {
        rows[rows.count - 1].append(line)
      } else {
        rows.append([line])
      }
    }
    return rows.flatMap { $0.sorted { $0.bounds.minX < $1.bounds.minX }.map(\.text) }
  }
}

@MainActor
enum ReaderPageTranslation {
  static func translateJapanese(_ text: String) async -> ReaderLanguageOutcome {
    guard #available(macOS 26, *) else { return .status(.oldSystem) }
    #if compiler(>=6.2) && canImport(Translation)
    return await translate(text, from: Locale.Language(identifier: "ja"), to: Locale.Language(identifier: "zh-Hans"))
    #else
    return .status(.unsupported)
    #endif
  }

  #if compiler(>=6.2) && canImport(Translation)
  @available(macOS 26, *)
  static func translate(_ text: String, from source: Locale.Language, to target: Locale.Language) async -> ReaderLanguageOutcome {
    let availability = await LanguageAvailability().status(from: source, to: target)
    guard !Task.isCancelled else { return .status(.cancelled) }
    switch availability {
    case .installed: break
    case .supported: return .status(.missingLanguagePack)
    case .unsupported: return .status(.unsupported)
    @unknown default: return .status(.unsupported)
    }

    let session = TranslationSession(installedSource: source, target: target)
    guard !session.canRequestDownloads else { return .status(.unsupported) }
    return await withTaskCancellationHandler {
      guard await session.isReady else { return .status(.missingLanguagePack) }
      guard !Task.isCancelled else { return .status(.cancelled) }
      do {
        let response = try await session.translate(text)
        let translation = response.targetText.trimmingCharacters(in: .whitespacesAndNewlines)
        return translation.isEmpty ? .status(.failed) : .translated(translation)
      } catch TranslationError.notInstalled {
        return .status(.missingLanguagePack)
      } catch TranslationError.alreadyCancelled {
        return .status(.cancelled)
      } catch {
        return .status(.failed)
      }
    } onCancel: {
      Task { @MainActor in session.cancel() }
    }
  }
  #endif
}
