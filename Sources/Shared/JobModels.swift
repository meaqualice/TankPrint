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
      plan.layout.counts == sources.map({ $0.pageCount })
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
  // Unlike a journaled manual pass, a single-pass retry must positively
  // identify the old canceled/aborted job. A purged history is not proof.
  struct RetryReceipt: Sendable {
    let attempt: UUID
    let number: Int32
    let state: JobState
  }
  let retryOf: RetryReceipt?
  private let stateChanged: @Sendable () -> Void
  init(attempt: UUID? = nil, prior: [RecoveryStore.Attempt] = [], requireAll: Bool = false,
       retryOf: RetryReceipt? = nil, stateChanged: @escaping @Sendable () -> Void = {}) {
    self.stateChanged = stateChanged
    self.retryOf = retryOf
    self.requireAll = requireAll
    self.attempt = attempt
    self.prior = prior
  }

  func validatePriorJobs(titles: [Int32: String], states: [Int32: JobState]) throws {
    if let old = retryOf {
      let name = "TankPrint-" + old.attempt.uuidString
      guard old.number > 0, titles[old.number] == name,
        titles.values.filter({ $0 == name }).count == 1 else { throw SubmissionBlock.replaced }
      guard old.state == .aborted || old.state == .canceled, states[old.number] == old.state
      else { throw SubmissionBlock.changed }
    }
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
  private var cancelObservers = [UUID: @Sendable () -> Void]()
  @discardableResult func observeCancellation(_ cancel: @escaping @Sendable () -> Void) -> UUID {
    let id = UUID()
    let alreadyCancelled = lock.withLock { () -> Bool in
      if phase == .waiting { cancelObservers[id] = cancel }
      return phase == .canceled
    }
    if alreadyCancelled { cancel() }
    return id
  }
  func forgetObserver(_ id: UUID) { lock.withLock { cancelObservers[id] = nil } }

  // Drive existing Task.checkCancellation() calls in hashing, extraction and
  // rendering from exactly the same gate as the final transport handoff.
  func value<T: Sendable>(of task: Task<T, Error>) async throws -> T {
    let token = observeCancellation { task.cancel() }
    defer { forgetObserver(token) }
    do { return try await task.value }
    catch is CancellationError { throw SubmissionBlock.canceled }
  }
  var hasBegun: Bool { lock.withLock { phase == .sending } }
  var canBegin: Bool { lock.withLock { phase == .waiting } }
  func checkWaiting() throws {
    try Task.checkCancellation()
    guard canBegin else { throw SubmissionBlock.canceled }
  }
  func begin() -> Bool {
    let changed = lock.withLock {
      guard phase == .waiting else { return false }
      phase = .sending
      cancelObservers.removeAll()
      return true
    }
    if changed { stateChanged() }
    return changed
  }
  func cancelBeforeSend() -> Bool {
    var callbacks = [@Sendable () -> Void]()
    let result = lock.withLock { () -> (accepted: Bool, changed: Bool) in
      switch phase {
      case .waiting:
        phase = .canceled
        callbacks = Array(cancelObservers.values)
        cancelObservers.removeAll()
        return (true, true)
      case .canceled: return (true, false)
      case .sending: return (false, false)
      }
    }
    for cancel in callbacks { cancel() } // never run callbacks while holding the dispatch lock
    if result.changed { stateChanged() }
    return result.accepted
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

// All these failures occur before spooling. They must never create
// an unacknowledged job or consume an existing retry.
enum SubmissionBlock: LocalizedError, Equatable {
  case unavailable, replaced, unknown, refused, unsupported, changed, canceled
  case preparation(String)
  var errorDescription: String? {
    switch self {
    case .preparation(let reason): return reason
    case .unavailable:
      #if os(macOS)
        return tr(
          "This queue is missing, paused or not accepting jobs. Check Printers & Scanners in System Settings."
        )
      #else
        return AppLanguage.isEnglish
          ? "The selected AirPrint printer is offline or unreachable. Check Wi-Fi and confirm the printer again."
          : "所选 AirPrint 打印机离线或无法连接。请检查 Wi-Fi 并重新确认打印机。"
      #endif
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

struct PrintTransport: Sendable {
  let list: @Sendable () -> [Printer]
  let inspect: @Sendable (Printer) -> (DeviceState, PrinterCapabilities)
  let spool: @Sendable (String, URL, [String]) throws -> Int32
  var spoolAttempt: (@Sendable (String, URL, [String], UUID) throws -> Int32)?
  // Backends without CUPS option strings receive the exact checked request.
  var spoolRequest: (@Sendable (Submission, URL, PrintFiles, BackDispatch) throws -> Int32)? = nil
  var checkPriorJobs: (@Sendable (String, BackDispatch) throws -> Void)? = nil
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
  // nil preserves the encoding/checksum of v2 records created before v0.7.3.
  var airPrintReverse: Bool?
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

  func send(_ file: URL, via transport: PrintTransport, gate: BackDispatch?, owner: PrintFiles? = nil) throws -> Int32 {
    try gate?.checkWaiting()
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
    if transport.spoolAttempt != nil, let gate {
      if gate.retryOf != nil && transport.checkPriorJobs == nil { throw SubmissionBlock.unknown }
      try transport.checkPriorJobs?(queue, gate)
    }
    _ = try destination()
    if let spool = transport.spoolRequest {
      // AirPrint still has reversible packet work (and a main-actor hop).
      // Only that backend knows the true handoff. Keep the referenced source
      // owner alive through the asynchronous PrintKit callback, not just wait().
      guard let owner, file == owner.front || file == owner.back else { throw SubmissionBlock.changed }
      let handoff = gate ?? BackDispatch()
      try handoff.checkWaiting()
      return try spool(self, file, owner, handoff)
    }
    // For synchronous CUPS the next call is the actual transport handoff.
    guard gate?.begin() != false else { throw SubmissionBlock.canceled }
    if let attempt = gate?.attempt, let spool = transport.spoolAttempt {
      return try spool(queue, file, fresh, attempt)
    }
    return try transport.spool(queue, file, fresh)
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
    case .completed:
      #if os(macOS)
        return tr("Completed by CUPS")
      #else
        return AppLanguage.isEnglish ? "Output confirmed" : "已确认出纸"
      #endif
    case .unknown: return tr("Status unavailable")
    }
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
  // A tagged single-pass receipt has no paper journal to reconcile. Revoke
  // actions immediately on missing evidence and accept only a verified row.
  mutating func observeReceipt(_ result: JobState?) {
    guard let result, result != .unknown else {
      state = .unknown
      misses += 1
      detail = nil
      reportedSheets = nil
      return
    }
    state = result
    misses = 0
    if result == .completed { retry = nil }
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
  private(set) var verified = Set<UUID>()

  // Only this row's device and unique title can authorize its numeric state.
  func verifiedState(for job: TrackedJob) -> JobState? {
    guard job.attemptID != nil, job.deviceID != nil, verified.contains(job.id),
      !conflicts.contains(job.id), !unavailable.contains(job.id)
    else { return nil }
    return states[job.queue]?[recovered[job.id] ?? job.number]
  }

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
    } else if let number = found.first, number > 0 {
      verified.insert(job.id)
      if job.number == 0 { recovered[job.id] = number }
    }
  }
}
