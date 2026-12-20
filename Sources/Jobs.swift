import CoreGraphics
import CryptoKit
import Foundation

// Immutable directory owner shared by the renderer, submission and retry.
// Keep the owner alive for every I/O operation. Paths alone do not retain it.
final class PrintFiles: Sendable {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  var front: URL { folder.appendingPathComponent("front.pdf") }
  var back: URL { folder.appendingPathComponent("back.pdf") }
  init() throws {
    try FileManager.default.createDirectory(
      at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
  }
  deinit { try? FileManager.default.removeItem(at: folder) }

  func render(
    _ plan: DuplexPlanner, sources: [Source], store: RecoveryStore,
    statistics: RenderStatistics? = nil,
    progress: (TrackedJob.Pass, Int, Int) -> Void = { _, _, _ in }
  ) throws {
    try Task.checkCancellation()
    try store.space.checkStart(plan, work: folder, recovery: store.folder)
    let firstPass: TrackedJob.Pass = plan.automatic ? .automatic : (plan.twoPass ? .first : .single)
    for (pass, stream, url) in [(firstPass, plan.first, front), (.second, plan.second, back)]
    where !stream.isEmpty {
      try Renderer.write(
        sources, stream, plan.options, to: url, space: store.space, statistics: statistics
      ) { count in
        if count == stream.count || count % max(1, stream.count / 100) == 0 {
          progress(pass, count, stream.count)
        }
      }
    }
    try Task.checkCancellation()
  }
}

// The last cancellation point is on the worker, immediately before invoking
// the synchronous sender. Never hold this lock over I/O.
final class BackDispatch: @unchecked Sendable {
  private let lock = NSLock()
  private enum Phase { case waiting, canceled, sending }
  private var phase = Phase.waiting
  func begin() -> Bool {
    lock.withLock {
      guard phase == .waiting else { return false }
      phase = .sending
      return true
    }
  }
  func cancelBeforeSend() -> Bool {
    lock.withLock {
      if phase == .sending { return false }
      phase = .canceled
      return true
    }
  }
}

struct PendingBack {
  let files: PrintFiles
  let frontID: UUID
  let taskID: UUID
  let request: Submission
  let sheets: Int
  let blanks: Int?
  var paused: Bool

  init(files: PrintFiles, frontID: UUID, record: RecoveryStore.Record) {
    self.files = files
    self.frontID = frontID
    taskID = record.taskID
    request = record.request
    sheets = record.pages
    blanks = record.blanks
    paused = record.quantityMismatch == true
  }

  func possibleBlankSkip(_ count: String) -> Bool {
    guard let actual = Int(count), actual >= 0, let blanks, blanks > 0 else { return false }
    return actual == sheets - blanks
  }
}

// All these failures occur before cupsPrintFile2. They must never create
// an unacknowledged job or consume an existing retry.
enum SubmissionBlock: LocalizedError {
  case unavailable, replaced, unknown, refused, unsupported, changed, canceled
  var errorDescription: String? {
    switch self {
    case .unavailable:
      return tr(
        "This queue is missing, paused or not accepting jobs. Check Printers & Scanners in System Settings."
      )
    case .replaced:
      return tr(
        "The queue identity changed or cannot be verified. Check the printer and start a new job.")
    case .unknown:
      return tr(
        "Cannot verify the previously selected printer capabilities. Refresh and try again.")
    case .refused: return tr("The printer is not accepting jobs. Check the queue and try again.")
    case .unsupported:
      return tr(
        "The printer no longer supports these settings. Review paper, tray, color, quality and copies."
      )
    case .changed: return tr("The print plan changed. Review it again before printing.")
    case .canceled: return tr("Second pass not sent")
    }
  }
}

struct PrintTransport {
  let list: () -> [Printer]
  let inspect: (Printer) -> (DeviceState, PrinterCapabilities)
  let spool: (String, URL, [String]) throws -> Int32
  static let live = PrintTransport(
    list: PrinterService.list, inspect: PrinterService.inspect,
    spool: { try Submission.spool($0, $1, $2, connection: nil) })
}

struct Submission: Codable, Equatable {
  let queue: String
  let options: Options
  let copies: Int
  // Snapshot the negotiated attributes for retries and the second manual pass.
  var profile: PrinterCapabilities?
  var feedProfile: FeedProfile?
  var identity: Data?
  var padding: BlankPolicy?
  var deviceCopies: Int { options.manual ? 1 : copies }
  var arguments: [String] {
    // Diagnostics also work before the first capabilities query.
    let caps = profile ?? PrinterCapabilities(papers: Paper.legacy)
    return caps.arguments(for: options) + ["copies=\(deviceCopies)", "Collate=True"]
  }

  func checkedArguments(_ current: PrinterCapabilities) throws -> [String] {
    guard let reviewed = profile, options.valid, options.fitsGrid else {
      throw SubmissionBlock.unknown
    }
    // An empty report is distinct from a negative capability. Basic fallback
    // printing is allowed only if those same limits were shown at review.
    if (reviewed.fromQueue && !current.fromQueue) || (reviewed.fromDevice && !current.fromDevice)
      || (!reviewed.papers.isEmpty && current.papers.isEmpty)
      || (!reviewed.colors.isEmpty && current.colors.isEmpty && !current.colorConflict)
      || (!reviewed.quality.isEmpty && current.quality.isEmpty)
      || (options.automatic && current.sides.isEmpty)
      || (options.dpi != nil && current.resolutions.isEmpty)
      || (options.feed != nil && current.sources.isEmpty)
      || (options.mediaType?.isEmpty == false && current.media.isEmpty)
      || (reviewed.mediaRules?.isEmpty == false && current.mediaRules?.isEmpty != false)
    {
      throw SubmissionBlock.unknown
    }
    guard current.maxCopies >= deviceCopies, (1...99).contains(copies),
      current.duplexChoices.contains(options.duplex), current.colorChoices.contains(options.color),
      current.qualityChoices.contains(options.quality), !current.mediaConflict(options)
    else { throw SubmissionBlock.unsupported }
    let matched = current.adjusted(options)
    guard matched.selectedPaper.id == options.selectedPaper.id,
      matched.feed == options.feed, (matched.mediaType ?? "") == (options.mediaType ?? ""),
      matched.dpi == options.dpi, matched.optimize == options.optimize,
      matched.intent == options.intent
    else { throw SubmissionBlock.unsupported }
    let fresh = current.arguments(for: options) + ["copies=\(deviceCopies)", "Collate=True"]
    guard matched.selectedPaper == options.selectedPaper, fresh == arguments else {
      throw SubmissionBlock.changed
    }
    return fresh
  }

  func send(_ file: URL, via transport: PrintTransport, gate: BackDispatch?) throws -> Int32 {
    func destination() throws -> Printer {
      guard let printer = transport.list().first(where: { $0.id == queue }), !printer.paused else {
        throw SubmissionBlock.unavailable
      }
      guard printer.accepting else { throw SubmissionBlock.refused }
      guard let identity, printer.identity == identity else { throw SubmissionBlock.replaced }
      return printer
    }
    let (state, current) = transport.inspect(try destination())
    guard state != .refusing else { throw SubmissionBlock.refused }
    let fresh = try checkedArguments(current)
    // Inspection can block on network I/O. Recheck identity and the cancel gate
    // after it, before the only call that can create a job.
    _ = try destination()
    guard gate?.begin() != false else { throw SubmissionBlock.canceled }
    return try transport.spool(queue, file, fresh)
  }

  static func spool(_ queue: String, _ file: URL, _ arguments: [String], connection: OpaquePointer?)
    throws -> Int32
  {
    var opts: UnsafeMutablePointer<cups_option_t>?
    var count: Int32 = 0
    defer { cupsFreeOptions(count, opts) }
    for arg in arguments {
      let pair = arg.split(separator: "=", maxSplits: 1)
      count = cupsAddOption(String(pair[0]), String(pair[1]), count, &opts)
    }
    let number = cupsPrintFile2(connection, queue, file.path, "TankPrint", count, opts)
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
    case single, first, second, automatic
    var label: String {
      switch self {
      case .single: return tr("Single-sided")
      case .automatic: return tr("Automatic duplex")
      case .first: return tr("First pass")
      case .second: return tr("Second pass")
      }
    }
  }
  let id = UUID()
  let date = Date()
  let queue: String
  let number: Int32
  let pass: Pass
  var detail: String?
  var reportedSheets: Int?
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
        if pass == .first, let files = retry?.files {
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

// Only the second-pass PDF survives a normal exit. Publish the manifest and PDF together
// before contacting CUPS. A missing acknowledgement must never trigger a replay.
struct RecoveryStore {
  struct Record: Codable {
    let request: Submission
    let version: Int
    let taskID: UUID
    let pages: Int
    let digest: Data
    var front: Int32 = 0
    var sendingBack = false
    var backNumber: Int32?
    var conflict = false
    // Older records have no padding metadata. Do not guess from PDF pixels.
    var blanks: Int?
    var quantityMismatch: Bool?

    func verify(_ file: URL) throws {
      guard try RecoveryStore.digest(file) == digest, pages > 0,
        let pdf = CGPDFDocument(file as CFURL), pdf.numberOfPages == pages
      else { throw CocoaError(.fileReadCorruptFile) }
      let size = request.options.size
      for i in 1...pages {
        guard let page = pdf.page(at: i) else { throw CocoaError(.fileReadCorruptFile) }
        let box = page.getBoxRect(.mediaBox)
        guard abs(box.width - size.width) < 0.1, abs(box.height - size.height) < 0.1,
          box.origin == .zero, page.rotationAngle == 0
        else { throw CocoaError(.fileReadCorruptFile) }
      }
    }
  }
  static let live = RecoveryStore(
    folder: FileManager.default.urls(
      for: .applicationSupportDirectory,
      in: .userDomainMask)[0].appendingPathComponent("local.tankprint.desktop/Pending"))
  let folder: URL
  var space = PrintSpace()
  private var manifest: URL { folder.appendingPathComponent("job.json") }
  var exists: Bool { FileManager.default.fileExists(atPath: folder.path) }

  // A queue name from an unverified legacy record can only block a conflicting
  // print. Never use this hint to construct a submission.
  var queueHint: String? {
    struct Header: Decodable {
      struct Request: Decodable { let queue: String }
      let request: Request
    }
    return try? JSONDecoder().decode(Header.self, from: Data(contentsOf: manifest)).request.queue
  }

  static func digest(_ file: URL) throws -> Data {
    let input = try FileHandle(forReadingFrom: file)
    defer { try? input.close() }
    var hash = SHA256()
    while let block = try input.read(upToCount: 1024 * 1024), !block.isEmpty {
      hash.update(data: block)
    }
    return Data(hash.finalize())
  }

  func stage(_ files: PrintFiles, _ request: Submission, task: UUID = UUID(), blanks: Int? = nil)
    throws -> Record
  {
    let fm = FileManager.default
    let parent = folder.deletingLastPathComponent()
    try space.require(
      parent, PrintBudget.sum(PrintSpace.size(files.back), PrintBudget.manifest * 2))
    let staging = parent.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(
      at: staging, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: staging) }
    let saved = staging.appendingPathComponent("back.pdf")
    try fm.copyItem(at: files.back, to: saved)
    guard let first = CGPDFDocument(files.front as CFURL) else {
      throw CocoaError(.fileReadCorruptFile)
    }
    let record = Record(
      request: request, version: DuplexPlanner.format, taskID: task,
      pages: first.numberOfPages, digest: try Self.digest(files.back), blanks: blanks)
    try record.verify(saved)
    try RecoveryStore(folder: staging, space: space).save(record)
    try space.require(staging, PrintBudget.manifest)
    try fm.moveItem(at: staging, to: folder)
    return record
  }
  func save(_ record: Record) throws {
    let data = try JSONEncoder().encode(record)
    // Always try to persist an acknowledgement or conflict even if free
    // space has fallen below the preparation floor after spooling.
    if record.sendingBack && !record.conflict {
      try space.require(folder, PrintBudget.sum(data.count, PrintBudget.manifest))
    }
    try data.write(to: manifest, options: .atomic)
  }
  func read() throws -> Record {
    let record = try JSONDecoder().decode(Record.self, from: Data(contentsOf: manifest))
    guard record.version == DuplexPlanner.format, record.pages > 0, record.digest.count == 32,
      record.blanks.map({ (0..<record.pages).contains($0) }) ?? true,
      [1, 2].contains(record.request.options.duplex),
      record.backNumber.map({ $0 > 0 && !record.sendingBack }) ?? true,
      record.request.options.valid, (1...99).contains(record.request.copies),
      !record.request.queue.isEmpty, record.front >= 0
    else { throw CocoaError(.fileReadCorruptFile) }
    return record
  }
  func restore() throws -> (Record, PrintFiles) {
    let record = try read()
    let files = try PrintFiles()
    let saved = folder.appendingPathComponent("back.pdf")
    try space.require(files.folder, PrintSpace.size(saved))
    try FileManager.default.copyItem(at: saved, to: files.back)
    try space.require(files.folder)
    try record.verify(files.back)
    return (record, files)
  }
  func clear() throws {
    if exists { try FileManager.default.removeItem(at: folder) }
  }
}

struct RetryData {
  var blanks: Int?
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
  var reportedSheets = [UUID: Int]()
  static func read(_ jobs: [TrackedJob]) -> QueueSnapshot {
    var snapshot = QueueSnapshot()
    for queue in Set(jobs.map { $0.queue }) { snapshot.states[queue] = JobState.read(queue) }
    for job in jobs {
      guard let state = snapshot.states[job.queue]?[job.number],
        job.pass == .first || job.pass == .second
          || [.aborted, .stopped, .held, .canceled].contains(state)
      else { continue }
      var buffer = [CChar](repeating: 0, count: 1024)
      var sheets: Int32 = -1
      tp_job_detail(job.number, &buffer, buffer.count, &sheets)
      if sheets >= 0 { snapshot.reportedSheets[job.id] = Int(sheets) }
      if buffer[0] != 0 { snapshot.details[job.id] = String(cString: buffer) }
    }
    return snapshot
  }
}
