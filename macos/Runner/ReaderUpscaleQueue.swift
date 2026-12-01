import Foundation

final class ReaderUpscaleCancellation {
  private let lock = NSLock()
  private var cancelled = false

  var isCancelled: Bool {
    lock.lock()
    defer { lock.unlock() }
    return cancelled
  }

  func cancel() {
    lock.lock()
    cancelled = true
    lock.unlock()
  }

  func check() throws {
    if isCancelled { throw ReaderUpscaleFailure.cancelled }
  }
}

/// Main-queue scheduling and replies, with a single utility worker for model work.
final class ReaderUpscaleQueue {
  typealias Outcome = Result<ReaderUpscaledImage, ReaderUpscaleFailure>
  typealias Process = (ReaderPageFile, Int, ReaderUpscaleCancellation) -> Outcome

  static let shared = ReaderUpscaleQueue(process: ReaderUpscaleEngine().run)
  private static let maximumPending = 3

  private let worker = DispatchQueue(label: "jhentai.reader-super-resolution", qos: .utility)
  private let process: Process
  private var active: Job?
  private var pending: [Job] = []

  init(process: @escaping Process) {
    self.process = process
  }

  func submit(id: Int, source: ReaderPageFile, widthLimit: Int, foreground: Bool, completion: @escaping (Outcome) -> Void) {
    guard active?.id != id, !pending.contains(where: { $0.id == id }) else {
      completion(.failure(.busy))
      return
    }
    if pending.count == Self.maximumPending {
      guard foreground, let displaced = pending.lastIndex(where: { !$0.foreground }) else {
        completion(.failure(.busy))
        return
      }
      pending.remove(at: displaced).completion(.failure(.cancelled))
    }

    let job = Job(id: id, source: source, widthLimit: widthLimit, foreground: foreground, completion: completion)
    pending.append(job)
    yieldTo(job)
    startNext()
  }

  func promote(id: Int) {
    if active?.id == id {
      active?.foreground = true
    } else if let job = pending.first(where: { $0.id == id }) {
      job.foreground = true
      yieldTo(job)
    }
  }

  func cancel(id: Int) {
    if active?.id == id {
      active?.cancellation.cancel()
    } else if let index = pending.firstIndex(where: { $0.id == id }) {
      pending.remove(at: index).completion(.failure(.cancelled))
    }
  }

  private func yieldTo(_ job: Job) {
    if job.foreground, let active = active, !active.foreground, active.source != job.source {
      active.cancellation.cancel()
    }
  }

  private func startNext() {
    guard active == nil, !pending.isEmpty else { return }
    let index = pending.firstIndex(where: { $0.foreground }) ?? pending.startIndex
    let job = pending.remove(at: index)
    active = job
    worker.async {
      let outcome = autoreleasepool { self.process(job.source, job.widthLimit, job.cancellation) }
      DispatchQueue.main.async {
        self.active = nil
        job.completion(job.cancellation.isCancelled ? .failure(.cancelled) : outcome)
        self.startNext()
      }
    }
  }

  private final class Job {
    let id: Int
    let source: ReaderPageFile
    let widthLimit: Int
    let cancellation = ReaderUpscaleCancellation()
    let completion: (Outcome) -> Void
    var foreground: Bool

    init(id: Int, source: ReaderPageFile, widthLimit: Int, foreground: Bool, completion: @escaping (Outcome) -> Void) {
      self.id = id
      self.source = source
      self.widthLimit = widthLimit
      self.foreground = foreground
      self.completion = completion
    }
  }
}
