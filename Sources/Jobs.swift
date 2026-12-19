import CoreGraphics
import Foundation

final class PrintFiles {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  var front: URL { folder.appendingPathComponent("front.pdf") }
  var back: URL { folder.appendingPathComponent("back.pdf") }
  init() throws {
    try FileManager.default.createDirectory(
      at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
  }
  deinit { try? FileManager.default.removeItem(at: folder) }
}

struct PendingBack {
  let files: PrintFiles
  let frontID: UUID
  let request: Submission
}

struct QueueUnavailable: LocalizedError {
  var errorDescription: String? {
    tr(
      "This queue is missing, paused or not accepting jobs. Check Printers & Scanners in System Settings."
    )
  }
}

struct Submission: Codable {
  let queue: String
  let options: Options
  let copies: Int
  // Snapshot the negotiated attributes for retries and the second manual pass.
  var profile: PrinterCapabilities?
  var feedProfile: FeedProfile?
  var calibrationTrial: Bool?
  var arguments: [String] {
    // Older pending backs only store their legacy paper index.
    let caps = profile ?? PrinterCapabilities(papers: Paper.legacy)
    return caps.arguments(for: options) + ["copies=\(copies)", "Collate=True"]
  }

  func validateDuplex(_ current: PrinterCapabilities) throws {
    guard options.automatic else { return }
    let checked = current.adjusted(options)
    guard current.duplexChoices.contains(options.duplex), copies <= current.maxCopies,
      checked.selectedPaper == options.selectedPaper,
      checked.mediaType == options.mediaType, checked.feed == options.feed
    else {
      throw Problem(tr("Refresh printer capabilities and review the print settings."))
    }
  }

  func send(_ file: URL) throws -> Int32 {
    guard let printer = PrinterService.list().first(where: { $0.id == queue && $0.available })
    else {
      throw QueueUnavailable()
    }
    guard (profile ?? PrinterCapabilities()).duplexChoices.contains(options.duplex),
      copies <= (profile?.maxCopies ?? 99)
    else {
      throw Problem(tr("Refresh printer capabilities and review the print settings."))
    }
    if options.automatic {
      // A queue may have been replaced while rendering, or since a failed job.
      try validateDuplex(PrinterService.inspect(printer).1)
    }
    var opts: UnsafeMutablePointer<cups_option_t>?
    var count: Int32 = 0
    defer { cupsFreeOptions(count, opts) }
    for arg in arguments {
      let pair = arg.split(separator: "=", maxSplits: 1)
      count = cupsAddOption(String(pair[0]), String(pair[1]), count, &opts)
    }
    let number = cupsPrintFile2(nil, queue, file.path, "TankPrint", count, opts)
    guard number > 0 else { throw Problem(String(cString: cupsLastErrorString())) }
    return number
  }
}

enum JobState: Int {
  case unknown = 0
  case submitted = 1
  case pending = 3
  case held, processing, stopped, canceled, aborted, completed
  var terminal: Bool { self == .completed || self == .canceled || self == .aborted }
  var allowsBack: Bool { self == .completed || self == .unknown }
  var label: String {
    switch self {
    case .submitted: return tr("Submitted")
    case .pending: return tr("Queued")
    case .held: return tr("Held")
    case .processing: return tr("Processing")
    case .stopped: return tr("Stopped")
    case .canceled: return tr("Canceled")
    case .aborted: return tr("Aborted")
    case .completed: return tr("Completed by CUPS")
    case .unknown: return tr("Status unavailable")
    }
  }
  static func read(_ queue: String) -> [Int32: JobState] {
    var jobs: UnsafeMutablePointer<cups_job_t>?
    let count = cupsGetJobs2(nil, &jobs, queue, 1, CUPS_WHICHJOBS_ALL)
    guard count > 0, let jobs else { return [:] }
    defer { cupsFreeJobs(count, jobs) }
    var states = [Int32: JobState]()
    for i in 0..<Int(count) {
      let job = jobs[i]
      guard let title = job.title, String(cString: title) == "TankPrint",
        let dest = job.dest, String(cString: dest) == queue
      else { continue }
      states[job.id] = JobState(rawValue: Int(job.state.rawValue)) ?? .unknown
    }
    return states
  }
}

struct TrackedJob: Identifiable {
  enum Pass {
    case single, fronts, backs, automatic
    var label: String {
      switch self {
      case .single: return tr("Single-sided")
      case .automatic: return tr("Automatic duplex")
      case .fronts: return tr("Front sides")
      case .backs: return tr("Back sides")
      }
    }
  }
  let id = UUID()
  let date = Date()
  let queue: String
  let number: Int32
  let pass: Pass
  var detail: String?
  var retry: RetryData?
  var canRetry: Bool { retry != nil && (state == .aborted || state == .canceled) }
  var state = JobState.submitted
  private(set) var misses = 0
  var polling: Bool { !state.terminal && misses < 10 }
  mutating func update(_ result: JobState?) {
    guard !state.terminal else { return }
    if let result, result != .unknown {
      state = result
      if result == .completed {
        if pass == .fronts, let files = retry?.files {
          try? FileManager.default.removeItem(at: files.front)
        }
        retry = nil
      }
      misses = 0
    } else {
      misses += 1
      if misses >= 3 { state = .unknown }
    }
  }
  var status: String {
    (number > 0 ? "#\(number) · " : "") + pass.label + " · " + state.label
  }
}

// Only the back PDF survives a normal exit. Publish the manifest and PDF together
// before contacting CUPS. A missing acknowledgement must never trigger a replay.
struct RecoveryStore {
  struct Record: Codable {
    let request: Submission
    var front: Int32 = 0
    var sendingBack = false
  }
  static let live = RecoveryStore(
    folder: FileManager.default.urls(
      for: .applicationSupportDirectory,
      in: .userDomainMask)[0].appendingPathComponent("local.tankprint.desktop/Pending"))
  let folder: URL
  private var manifest: URL { folder.appendingPathComponent("job.json") }
  var exists: Bool { FileManager.default.fileExists(atPath: folder.path) }

  func stage(_ files: PrintFiles, _ request: Submission) throws {
    let fm = FileManager.default
    let staging = folder.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(
      at: staging, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: staging) }
    try fm.copyItem(at: files.back, to: staging.appendingPathComponent("back.pdf"))
    try RecoveryStore(folder: staging).save(Record(request: request))
    try fm.moveItem(at: staging, to: folder)
  }
  func save(_ record: Record) throws {
    try JSONEncoder().encode(record).write(to: manifest, options: .atomic)
  }
  func read() throws -> Record {
    let record = try JSONDecoder().decode(Record.self, from: Data(contentsOf: manifest))
    guard record.request.options.valid, (1...99).contains(record.request.copies),
      !record.request.queue.isEmpty, record.front >= 0
    else { throw CocoaError(.fileReadCorruptFile) }
    return record
  }
  func restore() throws -> (Record, PrintFiles) {
    let record = try read()
    let files = try PrintFiles()
    try FileManager.default.copyItem(at: folder.appendingPathComponent("back.pdf"), to: files.back)
    guard let pdf = CGPDFDocument(files.back as CFURL), pdf.numberOfPages > 0 else {
      throw CocoaError(.fileReadCorruptFile)
    }
    return (record, files)
  }
  func clear() throws {
    if exists { try FileManager.default.removeItem(at: folder) }
  }
}

struct RetryData {
  let request: Submission
  let files: PrintFiles
}

enum JobAction: Hashable {
  case hold, resume, cancel
  var label: String {
    switch self {
    case .hold: return tr("Pause")
    case .resume: return tr("Resume")
    case .cancel: return tr("Cancel Job")
    }
  }
  func run(_ job: TrackedJob) throws {
    guard let state = JobState.read(job.queue)[job.number], state.actions.contains(self) else {
      throw Problem(tr("Refresh the queue and check the job status."))
    }
    let target = "\(job.queue)-\(job.number)"
    switch self {
    case .hold, .resume:
      _ = try Spool.run("lp", ["-i", target, "-H", self == .hold ? "hold" : "resume"])
    case .cancel: _ = try Spool.run("cancel", [target])
    }
  }
}
extension JobState {
  var actions: [JobAction] {
    switch self {
    case .pending, .processing: return [.hold, .cancel]
    case .held: return [.resume, .cancel]
    case .stopped, .submitted: return [.cancel]
    default: return []
    }
  }
}

struct QueueSnapshot {
  var states = [String: [Int32: JobState]]()
  var details = [UUID: String]()
  static func read(_ jobs: [TrackedJob]) -> QueueSnapshot {
    var snapshot = QueueSnapshot()
    for queue in Set(jobs.map { $0.queue }) { snapshot.states[queue] = JobState.read(queue) }
    for job in jobs {
      guard let state = snapshot.states[job.queue]?[job.number],
        [.aborted, .stopped, .held, .canceled].contains(state)
      else { continue }
      var buffer = [CChar](repeating: 0, count: 1024)
      tp_job_detail(job.number, &buffer, buffer.count)
      if buffer[0] != 0 { snapshot.details[job.id] = String(cString: buffer) }
    }
    return snapshot
  }
}
