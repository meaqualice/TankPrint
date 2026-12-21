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

  @discardableResult
  func render(
    _ plan: DuplexPlanner, sources: [Source], store: RecoveryStore,
    statistics: RenderStatistics? = nil,
    progress: (TrackedJob.Pass, Int, Int) -> Void = { _, _, _ in }
  ) throws -> RenderedPair? {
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
    guard plan.twoPass else { return nil }
    guard plan.layout.documents == sources.map(\.id),
      plan.layout.counts == sources.map({ $0.document.pageCount })
    else { throw SubmissionBlock.changed }
    return try RenderedPair(
      files: self, plan: plan, first: RecoveryStore.digest(front),
      second: RecoveryStore.digest(back))
  }
}

// Only the renderer pairs a frozen mapping with the two exact output byte streams.
struct RenderedPair: Sendable {
  let files: PrintFiles
  let plan: DuplexPlanner
  let first, second: Data
  fileprivate init(files: PrintFiles, plan: DuplexPlanner, first: Data, second: Data) {
    self.files = files
    self.plan = plan
    self.first = first
    self.second = second
  }
}

// The last cancellation point is on the worker, immediately before invoking
// the synchronous sender. Never hold this lock over I/O.
final class BackDispatch: @unchecked Sendable {
  let attempt: UUID?
  let prior: [RecoveryStore.Attempt]
  let requireAll: Bool
  init(attempt: UUID? = nil, prior: [RecoveryStore.Attempt] = [], requireAll: Bool = false) {
    self.requireAll = requireAll
    self.attempt = attempt
    self.prior = prior
  }

  // Production-only last look after device inspection. A reused number or
  // newly visible unacknowledged job must never authorize another send.
  func checkPriorJobs(_ queue: String) throws {
    guard !prior.isEmpty else { return }
    var titles = [Int32: String]()
    let states = JobState.scan(queue) { titles[$0] = $1 }
    guard cupsLastError().rawValue < 0x400 else { throw SubmissionBlock.unavailable }
    try validatePriorJobs(titles: titles, states: states)
  }

  func validatePriorJobs(titles: [Int32: String], states: [Int32: JobState]) throws {
    for old in prior where old.result != .blocked {
      let expected = "TankPrint-" + old.id.uuidString
      let matches = titles.filter { $0.value == expected }.keys
      if let number = old.number {
        guard matches.count <= 1, matches.first.map({ $0 == number }) ?? true,
          titles[number].map({ $0 == expected }) ?? true
        else { throw SubmissionBlock.replaced }
        if let state = states[number] {
          guard state == old.state && state.terminal else { throw SubmissionBlock.changed }
        } else if requireAll
          || (old.state != .unknown && old.state != .aborted && old.state != .canceled)
        {
          throw SubmissionBlock.changed
        }
      } else if !matches.isEmpty {
        throw SubmissionBlock.changed
      }
    }
  }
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
  var spoolAttempt: ((String, URL, [String], UUID) throws -> Int32)?
  static let live = PrintTransport(
    list: PrinterService.list, inspect: PrinterService.inspect,
    spool: { try Submission.spool($0, $1, $2, connection: nil) },
    spoolAttempt: { try Submission.spool($0, $1, $2, connection: nil, attempt: $3) })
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
    if transport.spoolAttempt != nil { try gate?.checkPriorJobs(queue) }
    _ = try destination()
    guard gate?.begin() != false else { throw SubmissionBlock.canceled }
    if let attempt = gate?.attempt, let spool = transport.spoolAttempt {
      return try spool(queue, file, fresh, attempt)
    }
    return try transport.spool(queue, file, fresh)
  }

  static func spool(
    _ queue: String, _ file: URL, _ arguments: [String], connection: OpaquePointer?,
    attempt: UUID? = nil
  )
    throws -> Int32
  {
    var opts: UnsafeMutablePointer<cups_option_t>?
    var count: Int32 = 0
    defer { cupsFreeOptions(count, opts) }
    for arg in arguments {
      let pair = arg.split(separator: "=", maxSplits: 1)
      count = cupsAddOption(String(pair[0]), String(pair[1]), count, &opts)
    }
    let title = attempt.map { "TankPrint-" + $0.uuidString } ?? "TankPrint"
    let number = cupsPrintFile2(connection, queue, file.path, title, count, opts)
    guard number > 0 else { throw Problem(String(cString: cupsLastErrorString())) }
    return number
  }
}

enum JobState: Int, Codable {
  case prepared = -1
  case unknown = 0
  case submitted = 1
  case pending = 3
  case held, processing, stopped, canceled, aborted, completed
  var terminal: Bool { self == .completed || self == .canceled || self == .aborted }
  var allowsBack: Bool { self == .completed || self == .unknown }
  var label: String {
    switch self {
    case .prepared: return tr("Prepared · Not sent")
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
    scan(queue) { _, _ in }
  }
  static func scan(_ queue: String, report: (Int32, String) -> Void) -> [Int32: JobState] {
    var jobs: UnsafeMutablePointer<cups_job_t>?
    let count = cupsGetJobs2(nil, &jobs, queue, 1, CUPS_WHICHJOBS_ALL)
    guard count > 0, let jobs else { return [:] }
    defer { cupsFreeJobs(count, jobs) }
    var states = [Int32: JobState]()
    for i in 0..<Int(count) {
      let job = jobs[i]
      guard let dest = job.dest, String(cString: dest) == queue else { continue }
      let name = job.title.map { String(cString: $0) } ?? ""
      report(job.id, name)
      guard name == "TankPrint" || name.hasPrefix("TankPrint-") else { continue }
      states[job.id] = JobState(rawValue: Int(job.state.rawValue)) ?? .unknown
    }
    return states
  }
}

struct TrackedJob: Identifiable {
  enum Pass: String, Codable {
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
  var number: Int32
  let pass: Pass
  var taskID: UUID?
  var attemptID: UUID?
  var deviceID: Data?
  var replacement = false
  var detail: String?
  var reportedSheets: Int?
  var retry: RetryData?
  var canRetry: Bool {
    retry != nil && (state == .aborted || state == .canceled || state == .prepared)
  }
  var retryLabel: String { state == .prepared ? tr("Send first pass") : tr("Retry") }
  var state = JobState.submitted
  private(set) var misses = 0
  var polling: Bool { !state.terminal && misses < 10 }
  mutating func update(_ result: JobState?) {
    guard !state.terminal else { return }
    if let result, result != .unknown {
      state = result
      if result == .completed {
        retry = nil
      }
      misses = 0
    } else {
      misses += 1
      if misses >= 3 { state = .unknown }
    }
  }
  var status: String {
    (number > 0 ? "#\(number) · " : "") + (replacement ? tr("Replacement sheet") + " · " : "")
      + pass.label + " · " + state.label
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
    let check = QueueSnapshot.read([job])
    guard check.conflicts.isEmpty, let state = check.states[job.queue]?[job.number],
      state.actions.contains(self)
    else {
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
  var conflicts = Set<UUID>()
  var recovered = [UUID: Int32]()
  var unavailable = Set<UUID>()

  mutating func match(_ job: TrackedJob, titles: [Int32: String]) {
    guard let attempt = job.attemptID else { return }
    let title = "TankPrint-" + attempt.uuidString
    let found = titles.filter { $0.value == title }.keys
    if found.count > 1
      || (job.number > 0
        && (titles[job.number].map { $0 != title } == true
          || found.first.map { $0 != job.number } == true))
    {
      conflicts.insert(job.id)
    } else if job.number == 0, let number = found.first {
      recovered[job.id] = number
    }
  }
  static func read(_ jobs: [TrackedJob]) -> QueueSnapshot {
    var snapshot = QueueSnapshot()
    for queue in Set(jobs.map { $0.queue }) {
      var titles = [Int32: String]()
      snapshot.states[queue] = JobState.scan(queue) { titles[$0] = $1 }
      for job in jobs where job.queue == queue { snapshot.match(job, titles: titles) }
    }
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
