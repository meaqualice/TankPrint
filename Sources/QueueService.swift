import Combine
import Foundation

// All device and job I/O enters through the same client. Production sends
// retain Submission's fresh capability check and final cancellation gate.
struct QueueService {
  let transport: PrintTransport
  let diagnostics: QueueDiagnostics
  let readJobs: ([TrackedJob]) -> QueueSnapshot
  let sendFile: (Submission, URL, BackDispatch?) throws -> Int32
  let controlJob: (JobAction, TrackedJob) throws -> Void

  init(
    diagnostics: QueueDiagnostics = .live,
    readJobs: @escaping ([TrackedJob]) -> QueueSnapshot = QueueSnapshot.read,
    send: ((Submission, URL) throws -> Int32)? = nil,
    transport: PrintTransport = .live,
    control: @escaping (JobAction, TrackedJob) throws -> Void = { try $0.run($1) }
  ) {
    self.diagnostics = diagnostics
    // Never accept status from a replacement queue as proof of completion.
    self.readJobs = { jobs in
      let tracked = jobs.filter { $0.deviceID != nil }
      guard !tracked.isEmpty else { return readJobs(jobs) }
      let before = transport.list()
      var result = readJobs(jobs)
      let after = transport.list()
      for job in tracked {
        for list in [before, after] {
          guard let device = list.first(where: { $0.id == job.queue }),
            let fingerprint = device.identity
          else {
            result.unavailable.insert(job.id)
            continue
          }
          if job.deviceID != fingerprint { result.conflicts.insert(job.id) }
        }
      }
      return result
    }
    self.transport = transport
    self.sendFile = { job, file, gate in
      if let send {
        guard gate?.begin() != false else { throw SubmissionBlock.canceled }
        return try send(job, file)
      }
      return try job.send(file, via: transport, gate: gate)
    }
    self.controlJob = { action, job in
      if let original = job.deviceID,
        transport.list().first(where: { $0.id == job.queue })?.identity != original
      {
        throw SubmissionBlock.replaced
      }
      try control(action, job)
    }
  }
}

struct QueueDiagnostics: Sendable {
  let options: @Sendable (String, BlockOperation) throws -> String
  let pending: @Sendable (String, BlockOperation) throws -> String
  let ink: @Sendable (Printer, Submission) -> String

  static let live = QueueDiagnostics(
    options: { queue, operation in
      try Spool.run("lpstat", ["-p", queue], operation: operation) + "\n"
        + Spool.run("lpoptions", ["-p", queue, "-l"], operation: operation)
    },
    pending: { queue, operation in
      let result = try Spool.run("lpstat", ["-o", queue], operation: operation)
      return result.isEmpty ? tr("No pending jobs") : result
    },
    ink: { InkExperiment.run($0, $1) })
}

// Queue selection, stale-read rejection and capability revisions are per window.
@MainActor final class PrinterSession: ObservableObject {
  let diagnostics: QueueDiagnostics
  private let transport: PrintTransport
  private let defaults: UserDefaults
  init(service: QueueService, initialQueue: String?, defaults: UserDefaults) {
    diagnostics = service.diagnostics
    transport = service.transport
    self.defaults = defaults
    queue = initialQueue ?? defaults.string(forKey: "printQueue") ?? ""
  }
  private(set) var printerRevision = 0
  @Published var printers: [Printer] = [] {
    didSet {
      if oldValue.first(where: { $0.id == queue }) != printer { printerRevision += 1 }
    }
  }
  @Published private(set) var queue: String
  @Published var deviceState: DeviceState = .checking
  @Published private(set) var refreshing = false
  private var generation = 0
  @Published private(set) var capabilities = PrinterCapabilities()
  @Published private(set) var readingCapabilities = false
  @Published var adjustment = ""
  var printer: Printer? { printers.first { $0.id == queue } }
  var printerTitle: String { printer?.title ?? tr("No printer selected") }

  func select(_ id: String) {
    cancelRefresh()
    if queue != id {
      printerRevision += 1
      capabilities = PrinterCapabilities()
    }
    queue = id
    defaults.set(id, forKey: "printQueue")
  }

  func copySelection(from source: PrinterSession) {
    cancelRefresh()
    queue = source.queue
    deviceState = source.deviceState
    printers = source.printers
    capabilities = source.capabilities
    printerRevision += 1
  }

  func adjusted(_ settings: Options) -> Options {
    guard !readingCapabilities else {
      return settings
    }
    let adjusted = capabilities.adjusted(settings)
    let changed =
      ((settings.stock != nil || settings.paper != 0)
        && settings.selectedPaper.id != adjusted.selectedPaper.id)
      || settings.duplex != adjusted.duplex || settings.color != adjusted.color
      || settings.quality != adjusted.quality || settings.medium >= 3
      || (settings.medium > 0 && adjusted.mediaType == "")
      || (settings.mediaType != nil && settings.mediaType != adjusted.mediaType)
      || (settings.dpi != nil && settings.dpi != adjusted.dpi)
      || (settings.resolution != 0 && adjusted.dpi == nil)
      || settings.feed != adjusted.feed || settings.optimize != adjusted.optimize
      || settings.intent != adjusted.intent
    adjustment =
      changed ? tr("Some settings were adjusted for this printer. Review before printing.") : ""
    return adjusted
  }
  func installCapabilities(_ profile: PrinterCapabilities) {
    readingCapabilities = false
    if capabilities != profile { printerRevision += 1 }
    capabilities = profile
  }
  private var refreshTask: Task<Void, Never>?
  func cancelRefresh() {
    generation += 1
    refreshTask?.cancel()
    refreshTask = nil
    refreshing = false
    if readingCapabilities {
      readingCapabilities = false
      deviceState = .unknown
    }
  }

  func refresh(
    automatic: Bool, seconds: Double,
    canAdjust: @escaping () -> Bool, apply: @escaping (PrinterCapabilities) -> Void
  ) {
    if automatic && refreshing { return }
    cancelRefresh()
    let request = generation
    let lookup = transport
    refreshing = true
    if !automatic {
      deviceState = .checking
      readingCapabilities = true
      adjustment = ""
    }
    refreshTask = Task {
      defer {
        if request == generation {
          refreshing = false
          readingCapabilities = false
          refreshTask = nil
        }
      }
      do {
        let list = try await BackgroundRead.run(seconds: seconds) { _ in lookup.list() }
        guard request == generation else { return }
        if queue.isEmpty { queue = Printer.preferred(list, saved: "") }
        printers = list
        guard let selected = printer else {
          deviceState = .unknown
          apply(PrinterCapabilities())
          return
        }
        let (state, profile) = try await BackgroundRead.run(seconds: seconds) { _ in
          lookup.inspect(selected)
        }
        guard request == generation, selected.id == queue else { return }
        deviceState = state
        if automatic && !canAdjust() { return }
        if !automatic || capabilities != profile { apply(profile) }
      } catch is CancellationError {
      } catch {
        guard request == generation else { return }
        deviceState = .unknown
        adjustment = error.localizedDescription
      }
    }
  }
}

enum Spool {
  static func run(_ executable: String, _ args: [String], operation: BlockOperation? = nil) throws
    -> String
  {
    if operation?.isCancelled == true { throw CancellationError() }
    let p = Process()
    let pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/" + executable)
    p.arguments = args
    p.standardOutput = pipe
    p.standardError = pipe
    p.environment = ["LC_ALL": "C", "PATH": "/usr/bin:/bin"]
    try p.run()
    let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
    timer.schedule(deadline: .now() + .milliseconds(100), repeating: .milliseconds(100))
    timer.setEventHandler {
      if operation?.isCancelled == true && p.isRunning { p.terminate() }
    }
    timer.resume()
    defer { timer.cancel() }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    if operation?.isCancelled == true { throw CancellationError() }
    let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    guard p.terminationStatus == 0 else {
      throw Problem(text.isEmpty ? tr("Printing service unavailable") : text)
    }
    return text
  }

}
