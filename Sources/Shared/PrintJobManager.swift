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

  // The transient activity owns the cancellation gate. The persistent stage
  // owns the slot after a worker exits, including across application restarts.
  private enum Phase {
    case idle
    case preparing(String, UUID)
    case submitting(String, UUID, TrackedJob.Pass, BackDispatch)
    var queue: String? {
      switch self {
      case .idle: return nil
      case .preparing(let q, _), .submitting(let q, _, _, _): return q
      }
    }
  }
  @Published private var phase = Phase.idle
  private var phaseIsPreparation: Bool {
    if case .preparing = phase { return true }
    return false
  }
  @Published private(set) var journal: RecoveryStore.Record?
  var continuing: Bool { journal?.checks != nil }

  // A saved terminal state alone is insufficient after restart. Wait for
  // every acknowledged attempt to be reconciled with the original queue.
  var continuationAction: RecoveryStore.Action {
    guard !damagedRecovery, !backConflict, let saved = journal,
      saved.taskID == back?.taskID, !saved.terminal
    else { return .wait }
    for attempt in saved.attempts where attempt.result == .acknowledged {
      guard attempt.state.terminal,
        history.contains(where: { $0.attemptID == attempt.id && $0.state == attempt.state })
      else { return .wait }
    }
    return saved.action
  }

  enum Decision {
    case confirm(RecoveryStore.Checkpoint)
    case send(RecoveryStore.Work)
    case review(UUID, good: Bool)
    case assembled
  }

  func proceed(_ decision: Decision, from snapshot: RecoveryStore.Record) {
    guard !busy, !checkingJobs, let pending = back, var saved = journal,
      saved.sameRevision(as: snapshot), continuationAction != .wait
    else { return }
    do {
      switch decision {
      case .confirm(let check):
        try saved.confirm(check)
      case .send(let work):
        guard saved.action == .send(work) else { return }
        dispatch(pending, pass: work.pass, work: work)
        return
      case .review(let id, let good):
        try saved.reviewRepair(id, good: good)
      case .assembled:
        guard saved.action == .assemble else { return }
        saved.stage = .completed
      }
      try persist(&saved)
      error = ""
      if saved.terminal {
        try release()
        note = tr("Stack verified")
      }
    } catch let block as SubmissionBlock { error = block.localizedDescription } catch {
      failedRecovery(error)
    }
  }
  fileprivate var reservedQueue: String? { back?.request.queue ?? phase.queue }
  private struct Prepared {
    let files: PrintFiles
    let record: RecoveryStore.Record?
  }
  @Published private var preparation: Task<Prepared, Error>?
  var preparationID: UUID? {
    switch phase {
    case .preparing(_, let id) where preparation != nil: return id
    case .submitting(_, let id, _, let gate) where service.transport.spoolRequest != nil && gate.canBegin:
      return id
    default: return nil
    }
  }
  func cancelPreparation(_ id: UUID) {
    guard preparationID == id else { return }
    switch phase {
    case .preparing: preparation?.cancel()
    case .submitting(_, _, _, let gate): _ = gate.cancelBeforeSend()
    case .idle: break
    }
  }
  private func handoff(attempt: UUID?, prior: [RecoveryStore.Attempt] = [], requireAll: Bool = false,
    retryOf: BackDispatch.RetryReceipt? = nil) -> BackDispatch {
    BackDispatch(attempt: attempt, prior: prior, requireAll: requireAll, retryOf: retryOf) { [weak self] in
      // The final gate may transition on a worker. Drop the Cancel action on the
      // main actor; a stale button can never reopen the gate or cancel a sent job.
      Task { @MainActor in self?.objectWillChange.send() }
    }
  }
  @Published private(set) var progress = 0.0
  @Published private(set) var uncertainBack = false
  @Published private(set) var damagedRecovery = false
  @Published private(set) var checkingJobs = false
  let recovery: RecoveryStore

  private func reserve(_ next: Phase) -> Bool {
    guard !busy, !damagedRecovery, case .idle = phase, let queue = next.queue else { return false }
    guard reservations.allows(queue, for: self) else {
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

  private func failedRecovery(_ failure: Error) {
    damagedRecovery = true
    error = (failure as? PrintSpaceError)?.localizedDescription ?? recoveryWarning
  }
  var recoveryWarning: String {
    #if os(macOS)
      recovery.legacy
        ? tr("Legacy job. Check the paper and system queue. Only local removal is available.")
        : tr("Cannot verify the saved job. Check the paper and system queue before discarding.")
    #else
      return AppLanguage.isEnglish
        ? "Cannot verify the saved recovery record. Check printed sheets before discarding."
        : "无法校验已保存的恢复记录。放弃前请先核对已出纸张。"
    #endif
  }

  private func persist(_ record: inout RecoveryStore.Record) throws {
    try recovery.save(&record)
    journal = record
  }

  private func tracked(
    _ attempt: RecoveryStore.Attempt?, record: RecoveryStore.Record,
    files: PrintFiles, latest: Bool = true
  ) -> TrackedJob {
    var job = TrackedJob(
      queue: record.request.queue, number: attempt?.number ?? 0,
      pass: attempt?.pass ?? .first, taskID: record.taskID, attemptID: attempt?.id,
      deviceID: record.request.identity)
    job.replacement = attempt?.repair != nil
    // Re-read acknowledged jobs, even if the saved state was terminal.
    job.state = attempt == nil ? .prepared : attempt?.number == nil ? .unknown : .submitted
    if latest { job.retry = RetryData(request: record.request, files: files) }
    return job
  }

  private func restoreBack() {
    guard recovery.exists else { return }
    do {
      let (record, files) = try recovery.restore()
      if record.terminal {
        try recovery.clear()
        return
      }
      journal = record
      let first = record.latest(.first)
      let second = record.latest(.second)
      if first == nil {
        let ready = tracked(nil, record: record, files: files)
        history.insert(ready, at: 0)
        back = PendingBack(files: files, frontID: ready.id, record: record)
      }
      for attempt in record.attempts
      where attempt.result == .acknowledged || attempt.result == .intent {
        let active = attempt.id == first?.id || attempt.id == second?.id
        let job = tracked(attempt, record: record, files: files, latest: active)
        history.insert(job, at: 0)
        if attempt.id == first?.id {
          back = PendingBack(files: files, frontID: job.id, record: record)
        } else if attempt.id == second?.id && attempt.number != nil {
          backJobID = job.id
        }
      }
      backConflict = record.conflict
      uncertainBack = record.sendingBack || backConflict
    } catch { failedRecovery(error) }
  }

  private func release() throws {
    if let expected = journal, recovery.exists, !damagedRecovery {
      guard try recovery.read().taskID == expected.taskID else {
        throw CocoaError(.fileReadCorruptFile)
      }
    }
    try recovery.clear()
    let task = back?.taskID
    for i in history.indices where task != nil && history[i].taskID == task {
      history[i].retry = nil
    }
    backJobID = nil
    back = nil
    journal = nil
    backConflict = false
    uncertainBack = false
    damagedRecovery = false
  }

  func discardBack() {
    guard !busy, back != nil || damagedRecovery else { return }
    do {
      if var record = journal, !damagedRecovery, !record.terminal {
        record.stage = .abandoned
        try persist(&record)
      }
      try release()
      note = tr("Local recovery discarded. Check the queue.")
    } catch { failedRecovery(error) }
  }

  private func markConflict() {
    guard !backConflict, var record = journal else { return }
    backConflict = true
    uncertainBack = true
    if case .submitting(_, _, _, let gate) = phase { _ = gate.cancelBeforeSend() }
    error = tr(
      "The saved queue or job identity conflicts with current status. Check both passes and the paper."
    )
    record.conflict = true
    do { try persist(&record) } catch { failedRecovery(error) }
  }

  private var lastPoll = Date.distantPast
  func pollJobs() async {
    let now = Date()
    guard now.timeIntervalSince(lastPoll) >= 2 else { return }
    lastPoll = now
    await refreshJobs()
  }
  func refreshJobs(manual: Bool = false) async {
    guard !checkingJobs else { return }
    let pending = back?.taskID
    let active = history.filter { job in
      if let task = job.taskID {
        guard pending == task, job.attemptID != nil, !damagedRecovery, !backConflict else {
          return false
        }
        if continuing {
          return manual || job.polling
            || (job.number > 0 && journal?.activeAttempt?.state.terminal == false)
        }
        if job.number == 0 && journal?.latest(job.pass)?.id != job.attemptID { return false }
        return manual || job.polling || (job.id == back?.frontID && backJobID != nil)
      }
      if service.tagsSinglePass && job.attemptID != nil {
        return job.polling || (manual && (job.state != .completed || job.retry != nil))
      }
      return job.number > 0 && (job.polling || (manual && !job.state.terminal))
    }
    guard !active.isEmpty else { return }
    checkingJobs = true
    defer { checkingJobs = false }
    let read = service.readJobs
    let snapshot: QueueSnapshot
    do {
      snapshot = try await BackgroundRead.run(seconds: 12) { _ in read(active) }
    } catch is CancellationError { return } catch {
      if service.tagsSinglePass {
        let affected = Set(active.filter { $0.taskID == nil }.map(\.id))
        for i in history.indices where affected.contains(history[i].id) {
          history[i].observeReceipt(nil)
        }
      }
      if manual {
        self.error = error.localizedDescription
        if continuing {
          applyJobStates([:], to: Set(active.map(\.id)), recheck: true)
        } else if let id = back?.frontID, pending == back?.taskID, frontJob?.state == .completed {
          applyJobStates([:], to: [id], recheck: true)
        }
      }
      return
    }
    var ids = Set(active.filter { $0.taskID == nil || $0.taskID == back?.taskID }.map(\.id))
    // Don't let a recycled number on a past single-sided/automatic job
    // poison another row with that number or freeze an unrelated manual job.
    if service.tagsSinglePass {
      for i in history.indices where history[i].taskID == nil && ids.remove(history[i].id) != nil {
        let job = history[i]
        if let state = snapshot.verifiedState(for: job), state != .unknown {
          if let number = snapshot.recovered[job.id], job.number == 0 { history[i].number = number }
          history[i].detail = snapshot.details[job.id]
          history[i].reportedSheets = snapshot.reportedSheets[job.id]
          history[i].observeReceipt(state)
        } else {
          history[i].observeReceipt(nil)
        }
      }
    }
    if !snapshot.conflicts.isDisjoint(with: ids) {
      markConflict()
      return
    }
    var states = snapshot.states
    for i in history.indices where ids.contains(history[i].id) {
      let job = history[i]
      history[i].detail = snapshot.details[job.id]
      history[i].reportedSheets = snapshot.reportedSheets[job.id]
      if snapshot.unavailable.contains(job.id) {
        states[job.queue]?[job.number] = nil
        continue
      }
      if let number = snapshot.recovered[job.id], number > 0, job.number == 0, !busy,
        var saved = journal, let attempt = job.attemptID,
        let index = saved.attempts.firstIndex(where: { $0.id == attempt && $0.result == .intent })
      {
        guard !saved.attempts.contains(where: { $0.number == number }) else {
          markConflict()
          return
        }
        saved.attempts[index].number = number
        saved.attempts[index].result = .acknowledged
        do { try persist(&saved) } catch {
          failedRecovery(error)
          return
        }
        history[i].number = number
        if job.pass == .second && saved.attempts[index].repair == nil {
          backJobID = job.id
          uncertainBack = false
        }
      }
    }
    applyJobStates(states, to: ids, recheck: manual || !snapshot.unavailable.isEmpty)
  }

  func applyJobStates(
    _ results: [String: [Int32: JobState]], to ids: Set<UUID>,
    recheck: Bool = false
  ) {
    var changed = false
    var saved = journal
    for i in history.indices where ids.contains(history[i].id) {
      let job = history[i]
      let state = results[job.queue]?[job.number]
      guard let task = job.taskID else {
        // Untagged backends have their own ledger. CUPS standalone rows can
        // only be updated by refreshJobs after per-receipt verification.
        if !service.tagsSinglePass { history[i].update(state) }
        continue
      }
      guard task == back?.taskID, let attempt = job.attemptID, !damagedRecovery, !backConflict,
        let index = saved?.attempts.firstIndex(where: { $0.id == attempt })
      else { continue }
      if let record = saved, record.checks != nil {
        guard record.attempts[index].result == .acknowledged else { continue }
        let old = record.attempts[index]
        // Once a physical decision depends on a terminal report, never
        // rewrite that evidence. Missing status locks the guide until a
        // fresh read; a contradictory report freezes the entire task.
        if old.state.terminal {
          if let state, state != .unknown, state != old.state {
            markConflict()
            return
          }
          history[i].state = state ?? .unknown
          if history[i].state == .unknown, case .submitting(_, _, _, let gate) = phase {
            _ = gate.cancelBeforeSend()
          }
        } else {
          history[i].update(state)
          if old.state != history[i].state {
            saved?.attempts[index].state = history[i].state
            changed = true
          }
        }
        continue
      }
      if saved?.latest(job.pass)?.id != attempt {
        if let state, state != .unknown && state != .aborted && state != .canceled {
          markConflict()
          return
        }
        history[i].update(state)
        continue
      }
      if job.state == .submitted && state == nil && saved?.attempts[index].state == .completed {
        history[i].state = .unknown
      }
      if job.state.terminal && ((state != nil && state != job.state) || recheck && state == nil) {
        history[i].state = state ?? .unknown
      }
      history[i].update(state)
      let current = history[i].state
      if current == .aborted || current == .canceled, let pending = back {
        history[i].retry = RetryData(request: pending.request, files: pending.files)
      }
      // A missing status on restart cannot be treated as a new submission.
      if saved?.attempts[index].state != current, current != .submitted {
        saved?.attempts[index].state = current
        changed = true
      }
    }
    guard let front = frontJob, var record = saved, !backConflict, !damagedRecovery else { return }
    if record.checks != nil {
      if changed {
        do { try persist(&record) } catch { failedRecovery(error) }
      }
      return
    }
    if ids.contains(front.id), !front.state.allowsBack,
      front.state != .submitted && front.state != .prepared
    {
      var sent = record.latest(.second) != nil
      if case .submitting(_, _, .second, let gate) = phase, gate.cancelBeforeSend() {
        sent = record.attempts.contains { $0.pass == .second && $0.result == .acknowledged }
      }
      if sent {
        markConflict()
        return
      }
      if front.state.terminal {
        note = tr("Second pass not sent")
        error = tr("The first pass failed or was canceled. The second pass was not sent.")
      }
    }
    if front.state == .completed, backJobID == nil, !busy, !record.quantityMismatch {
      note = tr("Waiting for reload")
    }
    do {
      if changed { try persist(&record) }
      if let second = backJob, second.state == .completed, record.stage == .completed,
        front.state.allowsBack
      {
        note = second.queue + " · " + second.status
        try release()
      }
    } catch { failedRecovery(error) }
  }

  #if os(iOS) || AIRPRINT_TEST
  // v0.7.2 did not record the spool-time reversal. Require a choice before
  // sending anything else, then keep it in the same checksummed manifest.
  func pinAirPrintOrder(_ reverse: Bool, task: UUID) {
    guard !busy, !checkingJobs, !damagedRecovery, !backConflict,
      let pending = back, pending.taskID == task, var saved = journal,
      saved.taskID == task, saved.request.airPrintReverse == nil
    else { return }
    saved.request.airPrintReverse = reverse
    do {
      try persist(&saved)
      back = PendingBack(files: pending.files, frontID: pending.frontID, record: saved)
    } catch { failedRecovery(error) }
  }

  // AirPrint has no job lookup. A human may resolve only the latest
  // unacknowledged attempt. Never call the transport or replay bytes here.
  func reconcileAirPrintIntent(_ job: TrackedJob, localNumber: Int32) -> Bool {
    guard !busy, !checkingJobs, !damagedRecovery, !backConflict, localNumber > 0,
      var saved = journal, saved.taskID == back?.taskID, saved.taskID == job.taskID,
      let last = saved.attempts.last, last.result == .intent, last.id == job.attemptID,
      let i = history.firstIndex(where: { $0.id == job.id && $0.number == 0 }),
      !saved.attempts.contains(where: { $0.number == localNumber })
    else { return false }
    do {
      try saved.finish(last.id, number: localNumber)
      try persist(&saved)
      history[i].number = localNumber
      history[i].state = .submitted
      if last.pass == .second && last.repair == nil { backJobID = job.id }
      uncertainBack = false
      return true
    } catch {
      failedRecovery(error)
      return false
    }
  }
  #endif

  func control(_ action: JobAction, _ id: UUID) {
    guard !busy, let job = history.first(where: { $0.id == id }),
      job.state.actions.contains(action), job.number > 0,
      job.taskID == nil || (job.taskID == back?.taskID && !backConflict && !damagedRecovery)
    else { return }
    busy = true
    let execute = service.controlJob
    Task {
      defer { busy = false }
      do {
        try await Task.detached { try execute(action, job) }.value
        await refreshJobs(manual: true)
      } catch {
        self.error = error.localizedDescription
        if service.tagsSinglePass && job.taskID == nil { await refreshJobs(manual: true) }
      }
    }
  }

  func canReleaseLocal(_ id: UUID) -> Bool {
    guard let job = history.first(where: { $0.id == id }) else { return false }
    if job.taskID != nil { return false }
    return job.canRetry || (job.state == .unknown && job.retry != nil)
  }

  func forgetRetry(_ id: UUID) {
    guard !busy, canReleaseLocal(id), let i = history.firstIndex(where: { $0.id == id }) else {
      return
    }
    history[i].retry = nil
  }

  func canRetry(_ job: TrackedJob) -> Bool {
    guard !continuing, job.canRetry, !backConflict, !damagedRecovery else { return false }
    guard let pending = back else {
      return job.taskID == nil && (!service.tagsSinglePass ||
        (job.attemptID != nil && job.deviceID != nil && job.number > 0))
    }
    guard !pending.paused, !checkingJobs, job.taskID == pending.taskID else { return false }
    if job.pass == .second { return job.id == backJobID && frontJob?.state == .completed }
    return job.id == pending.frontID && backJobID == nil && !uncertainBack
  }

  func retry(_ id: UUID) {
    guard !busy, let job = history.first(where: { $0.id == id }), canRetry(job),
      let saved = job.retry
    else { return }
    if let pending = back {
      dispatch(pending, pass: job.pass, retrying: id)
      return
    }
    var prior: BackDispatch.RetryReceipt?
    if service.tagsSinglePass {
      guard let token = job.attemptID, job.deviceID != nil, job.number > 0 else { return }
      prior = .init(attempt: token, number: job.number, state: job.state)
    }
    let gate = handoff(attempt: service.tagsSinglePass ? UUID() : nil, retryOf: prior)
    guard reserve(.submitting(saved.request.queue, UUID(), job.pass, gate)) else {
      return
    }
    Task {
      defer { finishSubmission() }
      do {
        try await single(saved, pass: job.pass, gate: gate)
        if let i = history.firstIndex(where: { $0.id == id }) { history[i].retry = nil }
      } catch {
        if gate.attempt != nil && gate.hasBegun, let i = history.firstIndex(where: { $0.id == id }) {
          history[i].retry = nil // uncertain replacement owns the files; never resend the old row
        }
        self.error = error.localizedDescription
        if gate.attempt != nil && !gate.hasBegun { await refreshJobs(manual: true) }
      }
    }
  }

  private func reportProgress(_ id: UUID, _ pass: TrackedJob.Pass, _ done: Int, _ total: Int) {
    guard case .preparing(_, let active) = phase, active == id else { return }
    note = tr("Preparing to print…") + " " + tr("%@ · %@ of %@", pass.label, done, total)
    progress = Double(done) / Double(total)
  }

  func setQuantityMismatch(_ paused: Bool, task: UUID) {
    guard !continuing, let pending = back, pending.taskID == task, !busy, !backConflict,
      !damagedRecovery,
      backJobID == nil, pending.paused != paused, var saved = journal
    else { return }
    if paused { back?.paused = true }
    saved.quantityMismatch = paused
    do {
      try persist(&saved)
      back?.paused = paused
    } catch { failedRecovery(error) }
  }

  func submitBack() {
    guard !continuing, !busy, !damagedRecovery, let pending = back, backJobID == nil,
      frontJob?.state.allowsBack == true
    else { return }
    dispatch(pending, pass: .second, verified: true)
  }

  func prepare(_ job: DuplexPlanner, _ request: Submission, _ sources: [Source]) {
    guard !busy, !damagedRecovery, back == nil else { return }
    guard job.matches(request, sources), !job.first.isEmpty else {
      error = tr("The print plan changed. Review it again before printing.")
      return
    }
    let id = job.task
    guard reserve(.preparing(request.queue, id)) else { return }
    let pass: TrackedJob.Pass = job.automatic ? .automatic : (job.twoPass ? .first : .single)
    progress = 0
    note = tr("Preparing to print…")
    let store = recovery
    let worker = Task.detached(priority: .userInitiated) {
      func verifySources() throws {
        for doc in Set(job.faces.map { $0.doc }) {
          try Task.checkCancellation()
          try sources[doc].verifyOriginal()
        }
      }
      try verifySources()
      let files = try PrintFiles()
      let pair = try files.render(job, sources: sources, store: store) { side, count, total in
        Task { @MainActor in self.reportProgress(id, side, count, total) }
      }
      try verifySources()
      let record = try pair.map { try store.stage($0, request) }
      return Prepared(files: files, record: record)
    }
    preparation = worker
    Task {
      defer {
        preparation = nil
        finishSubmission()
      }
      do {
        let prepared = try await worker.value
        if worker.isCancelled {
          if prepared.record != nil { try store.clear() }
          throw CancellationError()
        }
        preparation = nil
        let files = prepared.files
        if let record = prepared.record {
          journal = record
          let gate = handoff(attempt: UUID())
          phase = .submitting(request.queue, id, pass, gate)
          try await sendPass(files, pass: pass, gate: gate, originals: sources)
        } else {
          let gate = handoff(attempt: service.tagsSinglePass ? UUID() : nil)
          phase = .submitting(request.queue, id, pass, gate)
          try await single(RetryData(request: request, files: files), pass: pass, gate: gate)
        }
      } catch is CancellationError {
        note = tr("Preparation canceled")
      } catch {
        if back == nil && store.exists {
          if journal?.stage == .ready && !damagedRecovery {
            do { try release() } catch { failedRecovery(error) }
          } else {
            failedRecovery(error)
          }
        }
        if (error as? SubmissionBlock) == .canceled && !damagedRecovery {
          self.error = ""
          note = tr("Preparation canceled")
          return
        }
        self.error = error.localizedDescription
        let definitelyNotSent =
          error is SubmissionBlock || error is PrintSpaceError || phaseIsPreparation
        note =
          definitelyNotSent
          ? tr("No job was sent.") : tr("Submission failed. Check the print queue before retrying.")
      }
    }
  }

  private func single(_ data: RetryData, pass: TrackedJob.Pass, gate: BackDispatch) async throws {
    let send = service.sendFile
    #if os(macOS)
      note = tr("Submitting to CUPS…")
    #else
      note = AppLanguage.isEnglish ? "Submitting to AirPrint…" : "正在提交至 AirPrint…"
    #endif
    try recovery.space.require(data.files.folder)
    func row(_ number: Int32) -> TrackedJob {
      TrackedJob(queue: data.request.queue, number: number, pass: pass, attemptID: gate.attempt,
        deviceID: gate.attempt == nil ? nil : data.request.identity, retry: data)
    }
    let number: Int32
    do {
      number = try await gate.value(of: Task.detached { try send(data.request, data.files.front, data.files, gate) })
      guard number > 0 else { throw Problem(tr("Submission failed. Check the print queue before retrying.")) }
    } catch {
      if gate.attempt != nil && gate.hasBegun {
        var uncertain = row(0)
        uncertain.state = .unknown
        history.insert(uncertain, at: 0)
      }
      throw error
    }
    history.insert(row(number), at: 0)
    #if os(macOS)
      note = tr("Sent to print queue") + " #\(number)"
    #else
      note = AppLanguage.isEnglish
        ? "Sent to AirPrint. Visually confirm output."
        : "已发送至 AirPrint，请肉眼确认出纸"
    #endif
  }

  private func dispatch(
    _ pending: PendingBack, pass: TrackedJob.Pass, retrying previous: UUID? = nil,
    verified: Bool = false, work: RecoveryStore.Work? = nil
  ) {
    guard !backConflict, !pending.paused, !checkingJobs, !damagedRecovery else { return }
    let gate = handoff(
      attempt: UUID(), prior: journal?.attempts ?? [], requireAll: work != nil)
    guard reserve(.submitting(pending.request.queue, pending.taskID, pass, gate)) else { return }
    Task {
      defer { finishSubmission() }
      do {
        try await sendPass(
          pending.files, pass: pass, gate: gate, previous: previous, verified: verified, work: work)
      } catch {
        if (error as? SubmissionBlock) != .canceled { self.error = error.localizedDescription }
      }
    }
  }

  // This is the only path to the transport for a two-pass job, including a
  // restored tasks, whole-pass retries, continuations and single-sheet repairs.
  private func sendPass(
    _ files: PrintFiles, pass: TrackedJob.Pass, gate: BackDispatch,
    previous: UUID? = nil, verified: Bool = false, originals: [Source]? = nil,
    work: RecoveryStore.Work? = nil
  ) async throws {
    guard let original = journal, let attemptID = gate.attempt else {
      throw SubmissionBlock.changed
    }
    let store = recovery
    let request = original.request
    let initial = originals != nil
    try gate.checkWaiting()
    do {
      try await gate.value(of: Task.detached {
        let disk = try store.read()
        guard disk.taskID == original.taskID, disk.request == request else {
          throw CocoaError(.fileReadCorruptFile)
        }
        try store.verify(disk)
        try disk.verify(first: files.front, second: files.back)
        try store.space.require(files.folder)
      })
    } catch {
      if (error as? SubmissionBlock) != .canceled && !(error is PrintSpaceError) { failedRecovery(error) }
      throw error
    }
    try gate.checkWaiting()
    let subset: PrintFiles?
    if let work {
      subset = try await gate.value(of: Task.detached {
        try work.extract(from: files, size: request.options.size, space: store.space, checkWaiting: { try gate.checkWaiting() })
      })
    } else {
      subset = nil
    }
    defer { withExtendedLifetime(subset) {} }
    if let originals {
      try await gate.value(of: Task.detached {
        for i in Set(original.sheets.map { $0.front.doc }) {
          try Task.checkCancellation()
          try originals[i].verifyOriginal()
        }
      })
    }
    guard var intent = journal, intent.taskID == original.taskID, !backConflict, !damagedRecovery,
      intent.latest(.first) == original.latest(.first),
      intent.latest(.second) == original.latest(.second),
      !intent.quantityMismatch, !intent.terminal,
      work != nil || pass == .first || (frontJob?.state.allowsBack == true && backJobID == previous)
    else { throw SubmissionBlock.canceled }
    try gate.checkWaiting()
    if let previous {
      guard let current = history.first(where: { $0.id == previous }), current.canRetry,
        current.attemptID == intent.latest(pass)?.id
      else { throw SubmissionBlock.canceled }
    }
    if let work {
      guard intent.sameRevision(as: original), continuationAction == .send(work)
      else { throw SubmissionBlock.canceled }
      try intent.begin(work, id: attemptID)
    } else {
      try intent.begin(pass, id: attemptID, verified: verified)
    }
    do { try persist(&intent) } catch {
      if !(error is PrintSpaceError) { failedRecovery(error) }
      throw error
    }
    let send = service.sendFile
    let url = subset?.front ?? (pass == .first ? files.front : files.back)
    #if os(macOS)
      note = tr("Submitting to CUPS…")
    #else
      note = AppLanguage.isEnglish ? "Submitting to AirPrint…" : "正在提交至 AirPrint…"
    #endif
    if pass == .second && work?.repair == nil { uncertainBack = true }
    let number: Int32?
    let failure: Error?
    do {
      let owner = subset ?? files
      let answer = try await gate.value(of: Task.detached { try send(request, url, owner, gate) })
      guard answer > 0 else { throw CocoaError(.fileReadCorruptFile) }
      number = answer
      failure = nil
    } catch {
      number = nil
      failure = error
    }
    // A poll may have recorded a conflict while the synchronous sender ran.
    guard var updated = journal, updated.taskID == original.taskID,
      updated.attempts.last?.id == attemptID
    else { throw SubmissionBlock.changed }
    if let block = failure as? SubmissionBlock {
      if !initial && block == .replaced {
        updated.conflict = true
        backConflict = true
      }
      try updated.finish(attemptID, number: nil)
      do {
        try persist(&updated)
        if initial { try release() }
      } catch {
        failedRecovery(error)
        throw error
      }
      uncertainBack = updated.sendingBack || updated.conflict
      note = tr("No job was sent.")
      throw block
    }
    if let number {
      try updated.finish(attemptID, number: number)
      do { try persist(&updated) } catch { failedRecovery(error) }
    }
    guard let attempt = updated.activeAttempt, attempt.id == attemptID else {
      throw SubmissionBlock.changed
    }
    let job = tracked(attempt, record: updated, files: files, latest: attempt.repair == nil)
    if let previous, let index = history.firstIndex(where: { $0.id == previous }) {
      if history[index].state == .prepared {
        history.remove(at: index)
      } else {
        history[index].retry = nil
      }
    }
    history.insert(job, at: 0)
    if attempt.repair == nil {
      if pass == .first {
        back = PendingBack(files: files, frontID: job.id, record: updated)
      } else {
        backJobID = number == nil ? nil : job.id
      }
    }
    backConflict = updated.conflict
    uncertainBack = updated.sendingBack || updated.conflict
    if updated.conflict {
      error = tr(
        "The saved queue or job identity conflicts with current status. Check both passes and the paper."
      )
    }
    if let failure {
      note = tr("Submission failed. Check the print queue before retrying.")
      throw failure
    }
    #if os(macOS)
      note = tr("Sent to print queue") + " #\(job.number)"
    #else
      note = AppLanguage.isEnglish
        ? "Sent to AirPrint. Visually confirm output."
        : "已发送至 AirPrint，请肉眼确认出纸"
    #endif
  }
}
