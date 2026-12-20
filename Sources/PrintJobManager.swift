import Combine
import Foundation

// Main-actor admission covers the entire interval from preparation through
// completion or explicit discard, including restored and damaged jobs.
@MainActor final class QueueReservations {
  private let owners = NSHashTable<PrintJobManager>.weakObjects()
  func register(_ owner: PrintJobManager) { owners.add(owner) }
  func allows(_ queue: String, for requester: PrintJobManager) -> Bool {
    !owners.allObjects.contains { owner in
      guard owner !== requester else { return false }
      guard let reserved = owner.reservedQueue else { return owner.damagedRecovery }
      return reserved.caseInsensitiveCompare(queue) == .orderedSame
    }
  }
}

// Owns the job state machine for one recovery directory. It accepts frozen
// plans and never reads the live document selection or printer controls.
@MainActor final class PrintJobManager: ObservableObject {
  private let service: QueueService
  private let reservations: QueueReservations
  private let activity: WindowActivity
  init(
    recovery: RecoveryStore, service: QueueService, reservations: QueueReservations,
    activity: WindowActivity
  ) {
    self.service = service
    self.recovery = recovery
    self.reservations = reservations
    self.activity = activity
    reservations.register(self)
    restoreBack()
  }

  private var busy: Bool {
    get { activity.busy }
    set { activity.busy = newValue }
  }
  private var note: String {
    get { activity.note }
    set { activity.note = newValue }
  }
  private var error: String {
    get { activity.error }
    set { activity.error = newValue }
  }
  @Published private(set) var history = [TrackedJob]()
  @Published private(set) var back: PendingBack?
  var frontJob: TrackedJob? { history.first { $0.id == back?.frontID } }
  @Published private(set) var backJobID: UUID?
  var backJob: TrackedJob? { history.first { $0.id == backJobID } }
  @Published private(set) var backConflict = false

  // A restored job holds its reservation even while no worker is running.
  // The transient phase stores only the data valid for the active operation.
  private enum Phase {
    case idle
    case preparing(String, UUID)
    case submitting(String)
    case sendingBack(String, BackDispatch, previousAttempt: Bool)

    var queue: String? {
      switch self {
      case .idle: return nil
      case .preparing(let id, _), .submitting(let id), .sendingBack(let id, _, _): return id
      }
    }
  }
  private var phase = Phase.idle
  fileprivate var reservedQueue: String? {
    back?.request.queue ?? phase.queue ?? (damagedRecovery ? recovery.queueHint : nil)
  }

  // Bind each cancel button to its own preparation. A delayed click must
  // never cancel the following job or reach an in-flight CUPS submission.
  @Published private var preparation: Task<PrintFiles, Error>?
  var preparationID: UUID? {
    guard case .preparing(_, let id) = phase, preparation != nil else { return nil }
    return id
  }
  func cancelPreparation(_ id: UUID) {
    if preparationID == id { preparation?.cancel() }
  }
  @Published private(set) var progress = 0.0
  @Published private(set) var uncertainBack = false
  @Published private(set) var damagedRecovery = false
  let recovery: RecoveryStore

  // Both windows run on the main actor. Reserve before the first suspension.
  private func reserve(_ next: Phase) -> Bool {
    guard !busy, case .idle = phase, let queue = next.queue else { return false }
    if !reservations.allows(queue, for: self) {
      error = tr("The other window is using %@. Finish or discard that job first.", queue)
      return false
    }
    phase = next
    busy = true
    return true
  }

  private func finishSubmission() {
    phase = .idle
    busy = false
  }

  private var lastPoll = Date.distantPast
  func pollJobs() async {
    let now = Date()
    guard now.timeIntervalSince(lastPoll) >= 2 else { return }
    lastPoll = now
    await refreshJobs()
  }
  @Published private(set) var checkingJobs = false
  func refreshJobs(manual: Bool = false) async {
    guard !checkingJobs else { return }
    let recheck = manual && backJobID == nil && frontJob?.state == .completed ? back?.frontID : nil
    let active = history.filter {
      $0.number > 0 && ($0.polling || (manual && !$0.state.terminal) || $0.id == recheck)
    }
    guard !active.isEmpty else { return }
    checkingJobs = true
    defer { checkingJobs = false }
    let read = service.readJobs
    let snapshot: QueueSnapshot
    do {
      snapshot = try await BackgroundRead.run(seconds: 12) { _ in read(active) }
    } catch is CancellationError { return } catch {
      if let recheck, recheck == back?.frontID {
        applyMissingRefresh(recheck)
      }
      if manual { self.error = error.localizedDescription }
      return
    }
    // A new submission may have arrived while CUPS was responding.
    let ids = Set(active.map { $0.id })
    for i in history.indices where ids.contains(history[i].id) {
      let job = history[i]
      history[i].detail = snapshot.details[job.id]
      history[i].reportedSheets = snapshot.reportedSheets[job.id]
      if job.id == recheck {
        // Never keep a stale green light after a manual refresh.
        history[i].state = snapshot.states[job.queue]?[job.number] ?? .unknown
      }
    }
    applyJobStates(snapshot.states, to: ids)
  }
  private func applyMissingRefresh(_ id: UUID) {
    if let index = history.firstIndex(where: { $0.id == id }) {
      history[index].state = .unknown
      history[index].reportedSheets = nil
    }
  }

  func applyJobStates(_ results: [String: [Int32: JobState]], to ids: Set<UUID>) {

    for i in history.indices where ids.contains(history[i].id) {
      let job = history[i]
      history[i].update(results[job.queue]?[job.number])
    }
    guard let front = frontJob else { return }
    if !front.state.allowsBack && ids.contains(front.id) {
      let alreadyStarted: Bool
      if case .sendingBack(_, let gate, let previous) = phase, gate.cancelBeforeSend() {
        // Canceling a retry cannot rule out an earlier unacknowledged delivery.
        alreadyStarted = previous
      } else {
        alreadyStarted = uncertainBack || backJobID != nil
      }
      if alreadyStarted && front.state != .submitted {
        markConflict()
      } else if front.state.terminal && back?.paused != true {
        clearRecovery()
        back = nil
        uncertainBack = false
        note = tr("Second pass not sent")
        error = tr("The first pass failed or was canceled. The second pass was not sent.")
      }
    }
    if backConflict { return }
    if front.state == .completed, backJobID == nil, !busy, back?.paused != true {
      note = tr("Waiting for reload")
    }
    if let second = backJob, second.state == .completed {
      note = second.queue + " · " + second.status
      if let i = history.firstIndex(where: { $0.id == front.id }) { history[i].retry = nil }
      clearRecovery()
      backJobID = nil
      back = nil
      uncertainBack = false
    }
  }

  private func markConflict() {
    guard !backConflict else { return }
    backConflict = true
    uncertainBack = true
    error = tr(
      "First pass status changed after the second pass began. Check both jobs and the output.")
    if let i = history.firstIndex(where: { $0.id == back?.frontID }) { history[i].retry = nil }
    activity.attempt {
      var saved = try recovery.read()
      saved.conflict = true
      try recovery.save(saved)
    }
  }
  private func restoreBack() {
    guard recovery.exists else { return }
    do {
      let (record, files) = try recovery.restore()
      var front = TrackedJob(queue: record.request.queue, number: record.front, pass: .first)
      if record.front == 0 { front.state = .unknown }
      history.insert(front, at: 0)
      back = PendingBack(files: files, frontID: front.id, record: record)
      backConflict = record.conflict
      uncertainBack = record.sendingBack || backConflict
      if let number = record.backNumber {
        let job = TrackedJob(
          queue: record.request.queue, number: number, pass: .second,
          retry: RetryData(request: record.request, files: files))
        history.insert(job, at: 0)
        backJobID = job.id
      }
    } catch {
      damagedRecovery = true
      self.error =
        (error as? PrintSpaceError)?.localizedDescription
        ?? tr(
          "The saved second pass is damaged or from an older version. Check the queue before discarding."
        )
    }
  }

  private func clearRecovery() {
    do { try recovery.clear() } catch {
      damagedRecovery = true
      self.error = error.localizedDescription
    }
  }

  func discardBack() {
    guard !busy else { return }
    activity.attempt {
      try recovery.clear()
      damagedRecovery = false
      for i in history.indices where history[i].id == back?.frontID || history[i].id == backJobID {
        history[i].retry = nil
      }
      note =
        uncertainBack || backJobID != nil
        ? tr("Local recovery discarded. Check the queue.") : tr("Second pass not sent")
      backJobID = nil
      back = nil
      backConflict = false
      uncertainBack = false
    }
  }

  func control(_ action: JobAction, _ id: UUID) {
    guard !busy, let job = history.first(where: { $0.id == id }),
      job.state.actions.contains(action)
    else { return }
    busy = true
    let execute = service.controlJob
    Task {
      defer { busy = false }
      do {
        try await Task.detached { try execute(action, job) }.value
        await refreshJobs(manual: true)
      } catch { self.error = error.localizedDescription }
    }
  }

  func canReleaseLocal(_ id: UUID) -> Bool {
    guard let job = history.first(where: { $0.id == id }) else { return false }
    if id == back?.frontID && backJobID != nil { return false }
    return job.canRetry
      || (job.state == .unknown && (job.retry != nil || id == back?.frontID || id == backJobID))
  }

  func forgetRetry(_ id: UUID) {
    guard !busy, canReleaseLocal(id), let i = history.firstIndex(where: { $0.id == id }) else {
      return
    }
    if id == backJobID || id == back?.frontID { discardBack() } else { history[i].retry = nil }
  }

  func retry(_ id: UUID) {
    guard !busy, !damagedRecovery, !backConflict, back == nil || id == backJobID,
      let index = history.firstIndex(where: { $0.id == id }),
      history[index].canRetry, let saved = history[index].retry
    else { return }
    let pass = history[index].pass
    if pass == .second {
      guard id == backJobID, let pending = back else { return }
      sendBack(pending, retrying: id)
      return
    }
    guard reserve(.submitting(saved.request.queue)) else { return }
    Task {
      defer { finishSubmission() }
      do {
        try await submit(saved, pass: pass)
        if let i = history.firstIndex(where: { $0.id == id }) { history[i].retry = nil }
      } catch { self.error = error.localizedDescription }
    }
  }

  private func reportProgress(_ id: UUID, _ pass: TrackedJob.Pass, _ done: Int, _ total: Int) {
    guard case .preparing(_, let current) = phase, current == id else { return }
    note = tr("Preparing to print…") + " " + tr("%@ · %@ of %@", pass.label, done, total)
    progress = Double(done) / Double(total)
  }

  func setQuantityMismatch(_ paused: Bool, task: UUID) {
    guard let pending = back, pending.taskID == task, !busy, !backConflict,
      backJobID == nil, pending.paused != paused
    else { return }
    // Fail closed even when a full disk prevents saving the pause.
    if paused { back?.paused = true }
    activity.attempt {
      var saved = try recovery.read()
      guard saved.taskID == task, saved.backNumber == nil, !saved.conflict else {
        throw CocoaError(.fileReadCorruptFile)
      }
      saved.quantityMismatch = paused
      try recovery.save(saved)
      if !paused { back?.paused = false }
    }
  }

  func submitBack() {
    guard !busy, !damagedRecovery, let pending = back, backJobID == nil,
      frontJob?.state.allowsBack == true
    else { return }
    sendBack(pending)
  }

  func prepare(_ job: DuplexPlanner, _ request: Submission, _ sources: [Source]) {
    guard !busy, !damagedRecovery, back == nil else { return }
    guard job.matches(request, sources), !job.first.isEmpty else {
      error = tr("The print plan changed. Review it again before printing.")
      return
    }
    let id = UUID()
    guard reserve(.preparing(request.queue, id)) else { return }
    let pass: TrackedJob.Pass = job.automatic ? .automatic : (job.second.isEmpty ? .single : .first)
    progress = 0
    note = tr("Preparing to print…")
    let store = recovery
    let worker = Task.detached(priority: .userInitiated) {
      for doc in Set(job.faces.map { $0.doc }) {
        try Task.checkCancellation()
        try sources[doc].verifyOriginal()
      }
      let files = try PrintFiles()
      try files.render(job, sources: sources, store: store) { side, count, total in
        Task { @MainActor in self.reportProgress(id, side, count, total) }
      }
      for doc in Set(job.faces.map { $0.doc }) {
        try Task.checkCancellation()
        try sources[doc].verifyOriginal()
      }
      return files
    }
    preparation = worker
    Task {
      defer {
        preparation = nil
        finishSubmission()
      }
      do {
        let files = try await worker.value
        // Close the cancel window and check the worker in the same main-actor turn.
        guard !worker.isCancelled else { throw CancellationError() }
        preparation = nil
        phase = .submitting(request.queue)
        try await submit(
          RetryData(blanks: job.blanks, request: request, files: files), pass: pass, task: job.task)
      } catch is CancellationError {
        note = tr("Preparation canceled")
      } catch {
        self.error = error.localizedDescription
        note =
          error is SubmissionBlock || error is PrintSpaceError
          ? tr("No job was sent.") : tr("Submission failed. Check the print queue before retrying.")
      }
    }
  }

  private func submit(_ data: RetryData, pass: TrackedJob.Pass, task: UUID = UUID()) async throws {
    precondition(pass != .second)
    let request = data.request
    let files = data.files
    let send = service.sendFile
    let store = recovery
    note = tr("Submitting to CUPS…")
    try store.space.require(files.folder)
    var staged: RecoveryStore.Record?
    if pass == .first {
      staged = try await Task.detached {
        try store.stage(files, request, task: task, blanks: data.blanks)
      }.value
    }
    let number: Int32
    do {
      number = try await Task.detached { try send(request, files.front, nil) }.value
    } catch {
      if pass == .first {
        if error is SubmissionBlock { clearRecovery() } else { restoreBack() }
      }
      note =
        error is SubmissionBlock
        ? tr("No job was sent.") : tr("Submission failed. Check the print queue before retrying.")
      throw error
    }
    let job = TrackedJob(queue: request.queue, number: number, pass: pass, retry: data)
    history.insert(job, at: 0)
    if var record = staged {
      uncertainBack = false
      back = PendingBack(files: files, frontID: job.id, record: record)
      record.front = number
      do { try store.save(record) } catch {
        damagedRecovery = true
        self.error = error.localizedDescription
      }
    }
    note = tr("Sent to print queue") + " #\(number)"
  }

  private func sendBack(_ pending: PendingBack, retrying previous: UUID? = nil) {
    guard !backConflict, !pending.paused, !checkingJobs else { return }
    guard frontJob?.state.allowsBack == true else {
      error = tr("Refresh the queue and check the job status.")
      return
    }
    let gate = BackDispatch()
    guard
      reserve(
        .sendingBack(
          pending.request.queue, gate,
          previousAttempt: uncertainBack || backJobID != nil))
    else { return }
    let store = recovery
    let send = service.sendFile
    Task {
      defer { finishSubmission() }
      @MainActor func current() -> Bool {
        back?.taskID == pending.taskID && back?.frontID == pending.frontID
          && frontJob?.state.allowsBack == true && backJobID == previous && !backConflict
      }
      guard current() else { return }
      let original: RecoveryStore.Record
      do {
        original = try await Task.detached {
          let saved = try store.read()
          guard saved.taskID == pending.taskID, saved.request == pending.request else {
            throw CocoaError(.fileReadCorruptFile)
          }
          try saved.verify(pending.files.back)
          return saved
        }.value
      } catch {
        guard current() else { return }
        damagedRecovery = true
        self.error = tr(
          "The saved second pass is damaged or from an older version. Check the queue before discarding."
        )
        return
      }
      guard current() else { return }
      guard original.front == frontJob?.number, !original.conflict,
        original.quantityMismatch != true,
        original.backNumber == backJob?.number
      else {
        damagedRecovery = true
        error = tr(
          "The saved second pass is damaged or from an older version. Check the queue before discarding."
        )
        return
      }
      var record = original
      record.sendingBack = true
      record.backNumber = nil
      do {
        try store.space.require(pending.files.folder)
        try store.save(record)
      } catch {
        self.error = error.localizedDescription
        return
      }
      uncertainBack = true
      note = tr("Submitting to CUPS…")
      do {
        let number = try await Task.detached {
          try send(pending.request, pending.files.back, gate)
        }.value
        let data = RetryData(request: pending.request, files: pending.files)
        let job = TrackedJob(
          queue: pending.request.queue, number: number, pass: .second, retry: data)
        history.insert(job, at: 0)
        if let i = history.firstIndex(where: { $0.id == previous }) { history[i].retry = nil }
        backJobID = job.id
        record.backNumber = number
        record.sendingBack = false
        record.conflict = backConflict
        do { try store.save(record) } catch {
          self.error = error.localizedDescription
          note = tr("Sent to print queue") + " #\(number)"
          return
        }
        uncertainBack = backConflict
        note = tr("Sent to print queue") + " #\(number)"
      } catch let block as SubmissionBlock {
        guard back?.taskID == pending.taskID, !backConflict else { return }
        do { try store.save(original) } catch {
          damagedRecovery = true
          self.error = error.localizedDescription
          return
        }
        uncertainBack = original.sendingBack
        note = tr("No job was sent.")
        if block != .canceled { error = block.localizedDescription }
      } catch {
        if let i = history.firstIndex(where: { $0.id == previous }) {
          history[i].retry = nil
          backJobID = nil
        }
        note = tr("Submission failed. Check the print queue before retrying.")
        self.error = error.localizedDescription
      }
    }
  }
}
