import AppKit
import AVFoundation
import FlutterMacOS

extension ReaderTextLanguage {
  func deviceVoice() -> AVSpeechSynthesisVoice? {
    let locales = self == .japanese ? ["ja-JP"] : ["zh-CN", "zh-TW", "zh-Hans", "zh-Hant"]
    for locale in locales {
      if let preferred = AVSpeechSynthesisVoice(language: locale), locales.contains(preferred.language),
         let installed = AVSpeechSynthesisVoice(identifier: preferred.identifier) {
        return installed
      }
    }
    return AVSpeechSynthesisVoice.speechVoices().first { voice in
      locales.contains(voice.language) && AVSpeechSynthesisVoice(identifier: voice.identifier) != nil
    }
  }
}

@MainActor
final class ReaderLanguageChannel: NSObject, AVSpeechSynthesizerDelegate {
  static func register(with messenger: FlutterBinaryMessenger, window: NSWindow) {
    #if arch(arm64)
    let worker = ReaderLanguageChannel(window: window)
    FlutterMethodChannel(name: "jhentai/reader_language", binaryMessenger: messenger)
      .setMethodCallHandler { call, result in worker.handle(call, result: result) }
    #endif
  }

  private final class Work {
    let id: Int
    let result: FlutterResult
    var stop: (() -> Void)?

    init(id: Int, result: @escaping FlutterResult) {
      self.id = id
      self.result = result
    }
  }

  // Keep the callback's object alive across queues. Only the main actor
  // compares it with the utterance belonging to the active request.
  private struct UtteranceReference: @unchecked Sendable {
    let utterance: AVSpeechUtterance
  }

  private weak var window: NSWindow?
  private var work: Work?
  private let recognitionQueue = DispatchQueue(label: "jhentai.reader.text-recognition", qos: .userInitiated)
  private var speech: (utterance: AVSpeechUtterance, startTimeout: DispatchWorkItem)?
  private lazy var synthesizer: AVSpeechSynthesizer = {
    let synthesizer = AVSpeechSynthesizer()
    synthesizer.delegate = self
    return synthesizer
  }()

  private init(window: NSWindow) {
    self.window = window
    super.init()
    let center = NotificationCenter.default
    for name in [NSApplication.didHideNotification, NSApplication.willTerminateNotification] {
      center.addObserver(self, selector: #selector(readerBecameHidden), name: name, object: NSApp)
    }
    for name in [NSWindow.didMiniaturizeNotification, NSWindow.willCloseNotification] {
      center.addObserver(self, selector: #selector(readerBecameHidden), name: name, object: window)
    }
  }

  @objc private func readerBecameHidden(_ notification: Notification) {
    cancelWork()
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard ["recognize", "speak", "translate", "cancel"].contains(call.method) else {
      result(FlutterMethodNotImplemented)
      return
    }
    guard let arguments = call.arguments as? [String: Any], let id = arguments["id"] as? Int, id > 0 else {
      result(FlutterError(code: "invalid_arguments", message: nil, details: nil))
      return
    }
    if call.method == "cancel" {
      if work?.id == id { cancelWork() }
      result(nil)
      return
    }
    guard let window, window.isVisible, !window.isMiniaturized, !NSApp.isHidden else {
      result(ReaderLanguageOutcome.status(.cancelled).reply)
      return
    }

    cancelWork()
    let request = Work(id: id, result: result)
    work = request
    let language = (arguments["language"] as? String).flatMap(ReaderTextLanguage.init(rawValue:))
    if call.method == "recognize" {
      guard let path = arguments["path"] as? String, ReaderPageFile.isFilePath(path) else {
        finish(request, .status(.failed))
        return
      }
      recognize(path, language: language, request: request)
      return
    }
    guard let text = arguments["text"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      finish(request, .status(.noText))
      return
    }
    if call.method == "speak" {
      speak(text, language: language, request: request)
    } else {
      let task = Task { [weak self, weak request] in
        let outcome = await ReaderPageTranslation.translateJapanese(text)
        if let request { self?.finish(request, outcome) }
      }
      request.stop = { task.cancel() }
    }
  }

  private func recognize(_ path: String, language: ReaderTextLanguage?, request: Work) {
    let recognition = ReaderTextRecognition()
    let item = DispatchWorkItem { [weak self, weak request] in
      let outcome = autoreleasepool { recognition.recognize(at: path, language: language) }
      DispatchQueue.main.async {
        if let request { self?.finish(request, outcome) }
      }
    }
    request.stop = {
      item.cancel()
      recognition.cancel()
    }
    recognitionQueue.async(execute: item)
  }

  private func speak(_ text: String, language: ReaderTextLanguage?, request: Work) {
    guard let voice = language?.deviceVoice() else {
      finish(request, .status(.noVoice))
      return
    }
    let utterance = AVSpeechUtterance(string: text)
    utterance.voice = voice
    let startTimeout = DispatchWorkItem { [weak self, weak request] in
      guard let self, let request, self.work === request else { return }
      self.stopSpeech()
      self.finish(request, .status(.noVoice))
    }
    speech = (utterance, startTimeout)
    request.stop = { [weak self] in self?.stopSpeech() }
    DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(12), execute: startTimeout)
    synthesizer.speak(utterance)
  }

  nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
    let reference = UtteranceReference(utterance: utterance)
    DispatchQueue.main.async { [weak self] in
      guard let speech = self?.speech, speech.utterance === reference.utterance else { return }
      speech.startTimeout.cancel()
    }
  }

  nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
    let reference = UtteranceReference(utterance: utterance)
    DispatchQueue.main.async { [weak self] in self?.speechEnded(reference.utterance, status: .ready) }
  }

  nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
    let reference = UtteranceReference(utterance: utterance)
    DispatchQueue.main.async { [weak self] in self?.speechEnded(reference.utterance, status: .cancelled) }
  }

  private func speechEnded(_ utterance: AVSpeechUtterance, status: ReaderTextStatus) {
    guard let speech, speech.utterance === utterance, let request = work else { return }
    speech.startTimeout.cancel()
    self.speech = nil
    finish(request, .status(status))
  }

  private func stopSpeech() {
    guard let speech else { return }
    speech.startTimeout.cancel()
    self.speech = nil
    _ = synthesizer.stopSpeaking(at: .immediate)
  }

  private func finish(_ request: Work, _ outcome: ReaderLanguageOutcome) {
    guard work === request else { return }
    work = nil
    request.result(outcome.reply)
  }

  private func cancelWork() {
    guard let request = work else { return }
    work = nil
    request.stop?()
    request.result(ReaderLanguageOutcome.status(.cancelled).reply)
  }
}
