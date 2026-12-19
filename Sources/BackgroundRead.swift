import Combine
import Foundation

// Some framework reads cannot be interrupted. Bound their concurrency and let
// the caller leave immediately on timeout or cancellation. Never use this for
// an irreversible action (printing, canceling a job, or replacing a file).
enum BackgroundRead {
  private static let workers: OperationQueue = {
    let q = OperationQueue()
    q.name = "TankPrint reads"
    q.qualityOfService = .userInitiated
    q.maxConcurrentOperationCount = 4
    return q
  }()

  static func run<T>(seconds: Double, _ work: @escaping (BlockOperation) throws -> T) async throws
    -> T
  {
    try Task.checkCancellation()
    let (stream, output) = AsyncThrowingStream<T, Error>.makeStream()
    let operation = BlockOperation()
    operation.addExecutionBlock { [weak operation] in
      guard let operation, !operation.isCancelled else { return }
      do {
        let result = try work(operation)
        if !operation.isCancelled { output.yield(result) }
        output.finish()
      } catch { output.finish(throwing: error) }
    }
    let timeout = Task {
      try await Task.sleep(for: .seconds(seconds))
      output.finish(throwing: Problem(tr("The operation timed out. Try again.")))
    }
    defer {
      operation.cancel()
      timeout.cancel()
      output.finish()
    }
    workers.addOperation(operation)
    for try await result in stream {
      try Task.checkCancellation()
      return result
    }
    throw CancellationError()
  }
}

// For informational queries only. Changing the selected printer invalidates
// both the running read and its result, even when switching back to the same ID.
@MainActor final class QueueReport: ObservableObject {
  @Published private(set) var text = ""
  @Published private(set) var running = false
  private var task: Task<Void, Never>?
  private var generation = 0

  func cancel() {
    generation += 1
    task?.cancel()
    task = nil
    running = false
    text = ""
  }

  func read(seconds: Double = 12, _ work: @escaping (BlockOperation) throws -> String) {
    cancel()
    let id = generation
    running = true
    task = Task {
      defer {
        if id == generation {
          running = false
          task = nil
        }
      }
      do {
        let output = try await BackgroundRead.run(seconds: seconds, work)
        if id == generation { text = output }
      } catch is CancellationError {
      } catch {
        if id == generation { text = error.localizedDescription }
      }
    }
  }
}
