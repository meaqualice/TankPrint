import PDFKit

// The sender observes the durable state at exactly the boundary at which a real
// scheduler could accept bytes. No production CUPS operations are used here.
private final class RecoveryQueue {
  var printer = Printer(
    id: "Frozen", name: "Frozen", isDefault: false, paused: false,
    accepting: true, reportedOffline: false, network: false,
    identity: Printer.fingerprint(uuid: "first", uri: "ipp://fixture.invalid", model: "Sim"))
  var states = [Int32: JobState]()
  var titles = [Int32: String]()
  var sent = [UUID]()
  var loseReply = false
  var duplicate = false
  var interruptWrite = false
  var observed = Set<Int32>()

  @MainActor func session(_ store: RecoveryStore) -> Studio {
    let transport = PrintTransport(
      list: { [self.printer] }, inspect: { _ in (.ready, PrinterCapabilities()) },
      spool: { _, _, _ in fatalError("Unexpected transport") })
    return Studio(
      recovery: store, initialQueue: "Another",
      readJobs: { jobs in
        self.observed = Set(jobs.map(\.number))
        var snapshot = QueueSnapshot(states: ["Frozen": self.states])
        for job in jobs {
          precondition(job.queue == "Frozen")
          snapshot.match(job, titles: self.titles)
        }
        return snapshot
      },
      send: { request, url in
        let saved = try store.read()
        let attempt = saved.attempts.last!
        precondition(saved.request == request && request.queue == "Frozen" && request.copies == 3)
        precondition(attempt.range == 0..<saved.pages && attempt.result == .intent)
        precondition(saved.stage == (attempt.pass == .first ? .sendingFirst : .sendingSecond))
        let fingerprint = try RecoveryStore.digest(url)
        precondition(
          fingerprint == (attempt.pass == .first ? saved.firstDigest : saved.secondDigest))
        precondition(!self.sent.contains(attempt.id))
        self.sent.append(attempt.id)
        let number = self.duplicate ? Int32(1) : Int32(self.sent.count)
        self.titles[number] = "TankPrint-" + attempt.id.uuidString
        self.states[number] = .processing
        if self.interruptWrite {
          let manifest = store.manifest(saved.taskID)
          try FileManager.default.moveItem(
            at: manifest, to: manifest.appendingPathExtension("prior"))
        }
        if self.loseReply { throw Problem("No acknowledgment") }
        return number
      }, transport: transport, control: { _, _ in fatalError("Local removal canceled a job") })
  }
}

@MainActor func checkDuplexRecovery() async throws {
  let root = try PrintFiles()
  defer { withExtendedLifetime(root) {} }
  let fm = FileManager.default
  let name = "private-source-\(UUID()).pdf"
  let original = root.folder.appendingPathComponent(name)
  try TestCharts.make(calibration: true).document.dataRepresentation()!.write(to: original)
  let src = try Source(url: original)
  let options = Options(color: 0, duplex: 1, landscape: true)
  let plan = DuplexPlanner(
    counts: [4, 4], options: options, copies: 3, reverseFirst: true,
    rotateSecond: true, selection: IndexSet([0, 1, 3, 4, 6]), documents: [src.id, src.id],
    padding: .mark)
  let queue = RecoveryQueue()
  let request = Submission(
    queue: "Frozen", options: options, copies: 3, profile: PrinterCapabilities(),
    feedProfile: FeedProfile(reverseFirst: true, rotateSecond: true),
    identity: queue.printer.identity, padding: .mark)
  func slot(_ name: String, _ owner: RecoveryStore.Owner = .main) -> RecoveryStore {
    RecoveryStore(folder: root.folder.appendingPathComponent(name), owner: owner)
  }
  let store = slot("Pending")
  let pair = try root.render(plan, sources: [src, src], store: store)!
  let ready = try store.stage(pair, request)
  try fm.removeItem(at: original)
  precondition(
    ready.stage == .ready && ready.attempts.isEmpty && ready.pages == 9 && ready.blanks == 3)
  let frozen = try ready.rebuild()
  for (left, right) in [(plan.first, frozen.first), (plan.second, frozen.second)] {
    for i in left.indices {
      precondition(left.step(at: i).id == right.step(at: i).id && left[i] == right[i])
    }
  }
  let data = try Data(contentsOf: store.manifest(plan.task))
  let text = String(decoding: data, as: UTF8.self)
  precondition(
    !text.contains(name) && !text.contains("fixture.invalid") && !text.contains(root.folder.path))
  let permissions = try fm.attributesOfItem(atPath: store.directory(plan.task).path)
  precondition((permissions[.posixPermissions] as? NSNumber)?.intValue == 0o700)
  let swapped = queue.session(slot("Pending", .quick))
  precondition(swapped.damagedRecovery && store.exists)
  let session = queue.session(store)
  let prepared = session.frontJob!
  precondition(prepared.state == .prepared && queue.sent.isEmpty)
  session.printJob(verified: true)
  precondition(!session.busy)
  session.retry(prepared.id)
  session.retry(prepared.id)
  try await idle(session)
  let first = try store.read()
  precondition(first.stage == .trackingFirst && first.front == 1 && first.attempts.count == 1)
  queue.states[1] = .completed
  await session.refreshJobs()
  let waiting = try store.read()
  precondition(waiting.stage == .waitingReload)
  let resumed = queue.session(store)
  precondition(resumed.docs.isEmpty && resumed.queue != "Frozen" && queue.sent.count == 1)
  await resumed.refreshJobs()
  resumed.printJob(verified: true)
  resumed.printJob(verified: true)
  try await idle(resumed)
  let second = try store.read()
  precondition(
    second.stage == .trackingSecond && second.confirmedFirst == 9 && second.backNumber == 2)
  let tracking = queue.session(store)
  await tracking.refreshJobs()
  precondition(queue.observed == [1, 2] && tracking.backJob?.state == .processing)
  queue.states[2] = .aborted
  await tracking.refreshJobs()
  let aborted = try store.read()
  precondition(aborted.stage == .interrupted && store.exists)
  let interrupted = queue.session(store)
  await interrupted.refreshJobs()
  interrupted.retry(interrupted.backJob!.id)
  try await idle(interrupted)
  let retry = try store.read()
  precondition(retry.attempts.map(\.number) == [1, 2, 3] && Set(queue.sent).count == 3)
  let final = queue.session(store)
  queue.states[3] = .completed
  await final.refreshJobs()
  precondition(queue.observed == [1, 2, 3] && !store.exists && final.back == nil)
  print("PASS P4 两趟完整落盘、选页映射、原稿删除、准备后重启、原队列复查与整趟重试日志")

  for pass in [TrackedJob.Pass.first, .second] {
    let target = slot(pass.rawValue)
    var before = try target.stage(pair, request)
    if pass == .second {
      let id = UUID()
      try before.begin(.first, id: id)
      try target.save(&before)
      try before.finish(id, number: 1)
      before.attempts[0].state = .completed
      try target.save(&before)
    }
    try before.begin(pass, id: UUID(), verified: true)
    try target.save(&before)
    let missing = RecoveryQueue()
    missing.states[1] = .completed
    let crashed = missing.session(target)
    await crashed.refreshJobs()
    precondition(crashed.back != nil && missing.sent.isEmpty && target.exists)
    if pass == .first {
      precondition(crashed.frontJob?.state == .unknown)
    } else {
      precondition(crashed.uncertainBack)
    }
    crashed.discardBack()
    precondition(!target.exists)
  }
  for brokenWrite in [false, true] {
    let target = slot("Lost")
    let lost = RecoveryQueue()
    lost.loseReply = !brokenWrite
    lost.interruptWrite = brokenWrite
    _ = try target.stage(pair, request)
    let first = lost.session(target)
    first.retry(first.frontJob!.id)
    try await idle(first)
    if brokenWrite {
      precondition(first.damagedRecovery)
      let manifest = target.manifest(plan.task)
      try fm.moveItem(at: manifest.appendingPathExtension("prior"), to: manifest)
    }
    let restored = lost.session(target)
    precondition(restored.frontJob?.number == 0 && restored.frontJob?.state == .unknown)
    await restored.refreshJobs()
    let now = try target.read()
    precondition(now.front == 1 && now.stage == .trackingFirst && lost.sent.count == 1)
    restored.printJob(verified: true)
    precondition(!restored.busy)
    restored.discardBack()
  }
  print("PASS P4 两趟发送意图后退出、系统无应答与确认写入中断，按尝试标识找回作业，无自动重发")

  for fault in ["device", "number", "duplicate", "late"] {
    let target = slot("Conflict", .quick)
    let test = RecoveryQueue()
    _ = try target.stage(pair, request)
    let s = test.session(target)
    s.retry(s.frontJob!.id)
    try await idle(s)
    test.states[1] = .completed
    if fault == "device" { test.printer.identity = Data([8]) }
    if fault == "number" { test.titles[1] = "TankPrint-" + UUID().uuidString }
    let active = test.session(target)
    await active.refreshJobs()
    if fault == "duplicate" || fault == "late" {
      test.duplicate = fault == "duplicate"
      active.printJob(verified: true)
      try await idle(active)
      if fault == "late" {
        test.states = [1: .canceled, 2: .completed]
        await active.refreshJobs(manual: true)
      }
    }
    precondition(active.backConflict && target.exists, fault)
    let after = test.session(target)
    precondition(after.backConflict && !after.canSubmit)
    after.printJob(verified: true)
    precondition(!after.busy && test.sent.count == (fault == "device" || fault == "number" ? 1 : 2))
    after.discardBack()
  }
  print("PASS P4 设备替换、作业号复用与重复、第二趟完成同时第一趟迟到取消，冲突跨重启保留")

  let delayed = slot("Delayed")
  let path = RecoveryQueue()
  _ = try delayed.stage(pair, request)
  let waitingForReply = path.session(delayed)
  waitingForReply.retry(waitingForReply.frontJob!.id)
  try await idle(waitingForReply)
  path.states[1] = .completed
  await waitingForReply.refreshJobs()
  path.loseReply = true
  waitingForReply.printJob(verified: true)
  try await idle(waitingForReply)
  let noReply = try delayed.read()
  precondition(noReply.sendingBack && path.sent.count == 2)
  let gate = BackDispatch(attempt: UUID(), prior: noReply.attempts)
  do {
    try gate.validatePriorJobs(titles: path.titles, states: path.states)
    fatalError("Visible unacknowledged attempt was eligible for replay")
  } catch SubmissionBlock.changed {}
  let found = path.session(delayed)
  await found.refreshJobs()
  precondition(found.backJob?.number == 2 && !found.uncertainBack)
  found.printJob(verified: true)
  precondition(!found.busy && path.sent.count == 2)
  path.states = [2: .completed]
  await found.refreshJobs(manual: true)
  precondition(delayed.exists && found.frontJob?.state == .unknown)
  path.states[1] = .completed
  await found.refreshJobs(manual: true)
  precondition(!delayed.exists)

  let stale = slot("Stale")
  var revision = try stale.stage(pair, request)
  var older = revision
  try revision.begin(.first, id: UUID())
  try stale.save(&revision)
  do {
    try older.begin(.first, id: UUID())
    try stale.save(&older)
    fatalError("Overwrote a newer attempt")
  } catch {}
  let retained = try stale.read()
  precondition(retained.attempts == revision.attempts)
  let abandoned = slot("Abandoned")
  var finished = try abandoned.stage(pair, request)
  finished.stage = .abandoned
  try abandoned.save(&finished)
  let resumedCleanup = path.session(abandoned)
  precondition(!abandoned.exists && resumedCleanup.history.isEmpty && path.sent.count == 2)
  print("PASS P4 未应答第二趟重新识别、首趟状态缺失时保留、过期写入拦截与放弃后清理")

  let legacy = slot("Legacy")
  try fm.createDirectory(at: legacy.folder, withIntermediateDirectories: false)
  let old = legacy.folder.appendingPathComponent("job.json")
  try Data(#"{"version":1,"front":1}"#.utf8).write(to: old)
  let previous = queue.session(legacy)
  precondition(legacy.legacy && previous.damagedRecovery && fm.fileExists(atPath: old.path))
  previous.discardBack()
  precondition(!legacy.exists)
  for file in ["first-pass.pdf", "second-pass.pdf", "manifest.json"] {
    let target = slot("Tampered")
    _ = try target.stage(pair, request)
    let url = target.directory(plan.task).appendingPathComponent(file)
    if file == "manifest.json" {
      var body = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
      body["selection"] = [0, 1, 2, 4, 6]
      try JSONSerialization.data(withJSONObject: body).write(to: url, options: .atomic)
    } else {
      try Data(contentsOf: file == "first-pass.pdf" ? root.back : root.front).write(
        to: url, options: .atomic)
    }
    let damaged = queue.session(target)
    precondition(damaged.damagedRecovery && damaged.history.isEmpty && target.exists)
    damaged.discardBack()
  }
  let bad = slot("BeforeFirst")
  try Data([0]).write(to: root.front)
  do {
    _ = try bad.stage(pair, request)
    fatalError("Published corrupted first PDF")
  } catch {}
  precondition(!bad.exists)
  print("PASS P4 v1 主动清理、两趟文件互换、映射篡改及发布前文件损坏均拒绝发送")
}
