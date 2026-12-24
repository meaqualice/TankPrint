import PDFKit

private final class ReturnedState: @unchecked Sendable {
  private let lock = NSLock()
  private var current: JobState?
  var value: JobState? {
    get { lock.withLock { current } }
    set { lock.withLock { current = newValue } }
  }
}

private final class Destination {
  var printer = Printer(
    id: "Lab", name: "Lab", isDefault: false, paused: false, accepting: true,
    reportedOffline: false, network: true,
    identity: Printer.fingerprint(uuid: "queue-a", uri: "ipp://lab.local/test", model: "A"))
  var state = DeviceState.ready
  var caps = PrinterCapabilities(
    mediaRules: [.init(width: 21000, height: 29700, type: "glossy", source: "tray-1")],
    papers: [.a4], media: ["glossy"], sources: ["tray-1"], resolutions: ["1200dpi"],
    quality: [2], colors: ["color"],
    sides: ["one-sided", "two-sided-long-edge", "two-sided-short-edge"],
    scaling: ["none"], maxCopies: 5, fromQueue: true)
  var duringInspection: (() -> Void)?
  var sent: [(String, [String])] = []
  var transport: PrintTransport {
    PrintTransport(
      list: { [self] in [printer] },
      inspect: { [self] _ in
        duringInspection?()
        return (state, caps)
      },
      spool: { [self] queue, url, args in
        precondition(queue == printer.id)
        sent.append((url.lastPathComponent, args))
        return Int32(sent.count)
      })
  }
}

@MainActor func checkReliability() async throws {
  try await checkSinglePassReceipts()
  let files = try PrintFiles()
  defer { withExtendedLifetime(files) {} }
  let source = try TestCharts.make(calibration: true)
  let lab = Destination()
  let reviewed = lab.caps
  let original = lab.printer
  func request(_ duplex: Int) -> Submission {
    let o = reviewed.adjusted(
      Options(
        color: 0, quality: 2, duplex: duplex, mediaType: "glossy",
        dpi: "1200dpi", feed: "tray-1"))
    return Submission(
      queue: original.id, options: o, copies: 2, profile: reviewed, identity: original.identity)
  }
  func reject(_ job: Submission, _ reason: SubmissionBlock, gate: BackDispatch? = nil) throws {
    let before = lab.sent.count
    do {
      _ = try job.send(files.front, via: lab.transport, gate: gate)
      fatalError("stale submission reached spooler")
    } catch let error as SubmissionBlock { precondition(error == reason) }
    precondition(lab.sent.count == before)
  }
  precondition(request(2).options.duplex == 1)
  for duplex in [0, 1, 3, 4] {
    let job = request(duplex)
    let changes: [(inout PrinterCapabilities) -> Void] = [
      { $0.colors = ["monochrome"] }, { $0.resolutions = ["600dpi"] }, { $0.quality = [0] },
      { $0.media = ["plain"] }, { $0.sources = ["tray-2"] },
      { $0.papers = [Paper.legacy[2]] },
      { $0.mediaRules = [.init(width: 21000, height: 29700, type: "glossy", source: "tray-2")] },
    ]
    lab.caps = reviewed
    lab.caps.maxCopies = 1
    if job.options.manual {
      let args = try job.checkedArguments(lab.caps)
      precondition(args.contains("copies=1"))
    } else {
      try reject(job, .unsupported)
    }
    for change in changes {
      lab.caps = reviewed
      change(&lab.caps)
      try reject(job, .unsupported)
    }
    lab.caps = reviewed
    lab.caps.papers[0].margins = .init(left: 20, bottom: 50, right: 100, top: 20)
    try reject(job, .changed)
    lab.caps = .init()
    try reject(job, .unknown)
    lab.caps = reviewed
    lab.state = .refusing
    try reject(job, .refused)
    lab.state = .ready
    lab.duringInspection = { lab.printer.identity = Data([42]) }
    try reject(job, .replaced)
    lab.printer = original
    lab.duringInspection = nil
    let gate = BackDispatch()
    lab.duringInspection = { _ = gate.cancelBeforeSend() }
    try reject(job, .canceled, gate: gate)
    lab.duringInspection = nil
    lab.caps.resolutions.append("600dpi")
    _ = try job.send(files.front, via: lab.transport, gate: nil)
    precondition(lab.sent.last?.1 == job.arguments)
  }
  lab.caps = reviewed
  let pending = RecoveryStore(folder: files.folder.appendingPathComponent("pending"))
  func session() -> Studio {
    let s = Studio(
      recovery: pending, initialQueue: original.id, readJobs: { _ in QueueSnapshot() },
      transport: lab.transport)
    s.printers = [original]
    s.docs = [source]
    s.installCapabilities(reviewed)
    s.o = request(1).options
    return s
  }
  let s = session()
  lab.caps.quality = [0]
  s.printJob()
  try await idle(s)
  precondition(s.history.isEmpty && !pending.exists && !s.error.isEmpty)
  lab.caps = reviewed
  s.error = ""
  s.printJob()
  try await idle(s)
  let restored = session()
  let front = restored.frontJob!
  restored.applyJobStates([original.id: [front.number: .completed]], to: [front.id])
  let before = lab.sent.count
  lab.caps.colors = ["monochrome"]
  restored.printJob(verified: true)
  try await idle(restored)
  let saved = try pending.read()
  precondition(!restored.uncertainBack && !saved.sendingBack && lab.sent.count == before)
  lab.caps = reviewed
  restored.printJob(verified: true)
  try await idle(restored)
  let back = restored.backJob!
  restored.applyJobStates([original.id: [back.number: .aborted]], to: [back.id])
  lab.caps.resolutions = ["600dpi"]
  restored.retry(back.id)
  try await idle(restored)
  let afterRetry = try pending.read()
  precondition(restored.backJob?.canRetry == true && afterRetry.backNumber == back.number)
  precondition(lab.sent.count == before + 1 && lab.sent.last?.0 == "back.pdf")
  restored.discardBack()
  print("PASS P1-1 五种模式与恢复、重试共用能力复核，队列替换、拒收、未知、查询中取消均不发送")

  var controls = 0
  let returned = ReturnedState()
  let quick = Studio(
    recovery: pending, initialQueue: "Lab", context: restored.context,
    readJobs: { _ in
      var states = QueueSnapshot()
      if let value = returned.value { states.states["Lab"] = [42: value] }
      return states
    }, send: { _, _ in 42 }, control: { _, _ in controls += 1 })
  quick.independent = true
  quick.printers = [original]
  quick.docs = [source]
  quick.o = Options(color: 0)
  quick.printJob()
  try await idle(quick)
  precondition(quick.history.count == 1, quick.error)
  let id = quick.history[0].id
  let path = quick.history[0].retry!.files.front.path
  for _ in 0..<10 { await quick.refreshJobs() }
  precondition(
    !quick.history[0].polling && quick.canReleaseLocal(id) && !restored.canReleaseLocal(id))
  returned.value = .processing
  await quick.refreshJobs(manual: true)
  precondition(quick.history[0].state == .processing && !quick.canReleaseLocal(id))
  returned.value = nil
  for _ in 0..<10 { await quick.refreshJobs() }
  restored.forgetRetry(id)
  precondition(FileManager.default.fileExists(atPath: path))
  quick.forgetRetry(id)
  precondition(!FileManager.default.fileExists(atPath: path) && controls == 0)
  precondition(quick.history[0].state == .unknown && !quick.history[0].canRetry)
  returned.value = .completed
  await quick.refreshJobs(manual: true)
  precondition(quick.history[0].state == .completed)
  print("PASS P1-4 快速窗口作业归属、十次未查到后手动刷新、仅清理本地副本且仍可跟踪")

  let doc = files.folder.appendingPathComponent("four.pdf")
  let other = files.folder.appendingPathComponent("one.pdf")
  let originalData = source.pdfData()!
  try originalData.write(to: doc)
  try Renderer.write([source], [Face(0, [0])], Options(color: 0), to: other)
  let missing = files.folder.appendingPathComponent("missing.pdf")
  let missingWord = files.folder.appendingPathComponent("missing.docx")
  let originalIDs = quick.docs.map(\.id)
  for batch in [[doc, missing], [missingWord, doc, missing]] {
    quick.load(batch)
    try await idle(quick)
    let staged = quick.importReview!
    precondition(staged.failures.count == batch.count - 1 && staged.sources.count == 1)
    precondition(!quick.canSubmit && quick.docs.map(\.id) == originalIDs)
    quick.resolveImport(staged, includeSuccessful: false)
    precondition(quick.docs.map(\.id) == originalIDs)
  }
  quick.load([doc, missing], external: true)
  try await idle(quick)
  let accepted = quick.importReview!
  quick.resolveImport(accepted, includeSuccessful: true)
  precondition(quick.hasDraft && quick.docs.count == 1 && quick.docs[0].name == "four.pdf")
  restored.docs = [try Source(url: other)]
  let export = quick.exportPlan
  let link = files.folder.appendingPathComponent("link.pdf")
  try FileManager.default.linkItem(at: doc, to: link)
  let symbolic = files.folder.appendingPathComponent("alias.pdf")
  try FileManager.default.createSymbolicLink(at: symbolic, withDestinationURL: doc)
  for target in [doc, link, symbolic, other] {
    do {
      try export.write(to: target)
      fatalError("overwrote original")
    } catch PDFExport.Conflict.original {}
  }
  let blocked = files.folder.appendingPathComponent("occupied.pdf")
  try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: false)
  let marker = blocked.appendingPathComponent("marker")
  try Data([42]).write(to: marker)
  do {
    try export.write(to: blocked)
    fatalError("replaced a directory")
  } catch is POSIXError {}
  precondition(FileManager.default.fileExists(atPath: marker.path))
  let existing = Data([1, 2, 3])
  try existing.write(to: files.back)
  try Data([55]).write(to: doc, options: .atomic)
  do {
    try export.write(to: files.back)
    fatalError("stale export")
  } catch PDFExport.Conflict.changed {}
  let untouched = try Data(contentsOf: files.back)
  precondition(untouched == existing)
  let canceled = Task {
    withUnsafeCurrentTask { $0?.cancel() }
    try export.write(to: files.back, useSnapshot: true)
  }
  do {
    try await canceled.value
    fatalError()
  } catch is CancellationError {}
  let afterCancel = try Data(contentsOf: files.back)
  precondition(afterCancel == existing)
  try export.write(to: files.back, useSnapshot: true)
  precondition(CGPDFDocument(files.back as CFURL)?.numberOfPages == 4)
  try originalData.write(to: doc)
  print("PASS P1-5 部分导入确认与取消、DOCX 混合批次、原稿与硬链接保护、变更复核和取消导出")

  quick.docs = [try Source(url: doc), try Source(url: other)]
  quick.pageMode = .all
  quick.selectPage(4)
  quick.editQueue { $0.removeLast() }
  precondition(quick.selectionAnchor == nil)
  quick.selectPage(1, shift: true)
  precondition(quick.rangeError == nil && !quick.includedPages.contains(4))
  quick.pageMode = .all
  quick.selectPage(2)
  let added = try Source(url: other)
  quick.editQueue {
    $0.append(added)
    $0.reverse()
  }
  precondition(quick.selectionAnchor == 3)
  quick.load([doc], external: true)
  try await idle(quick)
  quick.leaveQuick()
  precondition(quick.selectionAnchor == 3)
  quick.selectPage(1, shift: true)
  precondition(quick.chosen == IndexSet(integersIn: 1...3))
  quick.rangeText = "1-99"
  precondition(quick.selectionAnchor == nil && quick.rangeError != nil)
  quick.selectPage(2)
  precondition(quick.chosen == IndexSet(integer: 2) && quick.rangeError == nil)
  print("PASS P1-6 删除选择起点、换序、草稿恢复、Shift 连选和无效范围修正")
}


// A scheduler that can reuse an ID, hide a title, or accept bytes and lose
// the reply. It never invokes a process or opens a connection.
private final class ReceiptFixture: @unchecked Sendable {
  struct Ledger {
    var printer = Printer(id: "Test", name: "Test", isDefault: false, paused: false,
      accepting: true, reportedOffline: false, network: false, identity: Data([1]))
    var titles = [Int32: String]()
    var states = [Int32: JobState]()
    var sent = [UUID]()
    var controls = [JobAction]()
    var number: Int32 = 42
    var loseReply = false, swapOnRead = false, reactivateOnInspect = false
  }
  private let lock = NSLock()
  private var value = Ledger()
  let profile = PrinterCapabilities(papers: [.a4], colors: ["color"],
    sides: ["one-sided", "two-sided-long-edge", "two-sided-short-edge"], maxCopies: 5, fromQueue: true)
  func with<T>(_ body: (inout Ledger) throws -> T) rethrows -> T {
    try lock.withLock { try body(&value) }
  }
  var transport: PrintTransport {
    PrintTransport(list: { [self] in with { [$0.printer] } }, inspect: { [self] _ in
      with { if $0.reactivateOnInspect { $0.states[42] = .processing } }
      return (.ready, profile)
    }, spool: { _, _, _ in fatalError("Untagged CUPS submission") },
    spoolAttempt: { [self] queue, _, _, token in
      try with { v in
        precondition(queue == v.printer.id && !v.sent.contains(token))
        v.sent.append(token)
        v.titles[v.number] = "TankPrint-" + token.uuidString
        v.states[v.number] = .pending
        if v.loseReply { throw Problem("Accepted, but no receipt") }
        return v.number
      }
    }, checkPriorJobs: { [self] _, gate in
      try with { try gate.validatePriorJobs(titles: $0.titles, states: $0.states) }
    })
  }
  func read(_ jobs: [TrackedJob]) -> QueueSnapshot {
    with { v in
      var result = QueueSnapshot(states: [v.printer.id: v.states])
      for job in jobs {
        result.match(job, titles: v.titles)
        // Even if a lower layer returned details, never expose unverified data.
        result.details[job.id] = "scheduler message"
        result.reportedSheets[job.id] = 3
      }
      if v.swapOnRead { v.printer.identity = Data([9]); v.swapOnRead = false }
      return result
    }
  }
  func control(_ action: JobAction, _: TrackedJob) { with { $0.controls.append(action) } }
}

@MainActor private func checkSinglePassReceipts() async throws {
  let root = try PrintFiles()
  defer { withExtendedLifetime(root) {} }
  let f = ReceiptFixture()
  let printer = f.with { $0.printer }
  let s = Studio(
    recovery: RecoveryStore(folder: root.folder.appendingPathComponent("receipt-test")),
    initialQueue: printer.id, readJobs: { f.read($0) }, transport: f.transport, control: f.control)
  s.printers = [printer]
  s.docs = [try TestCharts.make(calibration: true)]
  s.installCapabilities(f.profile)
  s.deviceState = .ready
  for edge in [0, 3] {
    s.applySettings(Options(color: 0, duplex: edge))
    s.printJob()
    try await idle(s)
  }
  precondition(s.history.count == 2, s.error)
  let now = s.history[0], old = s.history[1]
  precondition(now.number == old.number && now.number == 42 && now.pass == .automatic && old.pass == .single)
  precondition(now.deviceID == printer.identity && old.deviceID == printer.identity)
  precondition(now.attemptID != nil && old.attemptID != nil && now.attemptID != old.attemptID)
  let title = "TankPrint-" + now.attemptID!.uuidString
  await s.refreshJobs()
  precondition(s.history[0].state == .pending && s.history[1].state == .unknown)
  precondition(s.history[1].detail == nil && s.history[1].reportedSheets == nil)

  // Change the scheduler after the UI enabled Cancel. No stale button can
  // issue the control, even if the replacement has a TankPrint-like name.
  f.with { $0.titles[42] = "TankPrint" }
  s.control(.cancel, now.id)
  try await idle(s)
  precondition(f.with { $0.controls.isEmpty } && s.history[0].state == .unknown)
  for titles in [[:], [42: ""], [42: title, 99: title], [99: title]] as [[Int32: String]] {
    f.with { $0.titles = titles }
    await s.refreshJobs(manual: true)
    precondition(s.history[0].state == .unknown && s.history[0].reportedSheets == nil)
  }
  // Recreated identically named queue and missing/changed fingerprints.
  for identity in [nil, Data([8])] as [Data?] {
    f.with { $0.titles = [42: title]; $0.printer.identity = identity }
    await s.refreshJobs(manual: true)
    precondition(s.history[0].state == .unknown)
  }
  f.with { $0.printer = printer; $0.swapOnRead = true }
  await s.refreshJobs(manual: true)
  precondition(s.history[0].state == .unknown)
  f.with { $0.printer = printer; $0.states[42] = .aborted }
  await s.refreshJobs(manual: true)
  precondition(s.jobs.canRetry(s.history[0]))
  f.with { $0.reactivateOnInspect = true }
  s.retry(now.id)
  try await idle(s)
  precondition(f.with { $0.sent.count == 2 } && s.history[0].state == .processing)
  f.with { $0.reactivateOnInspect = false; $0.states[42] = .canceled }
  await s.refreshJobs(manual: true)
  f.with { $0.titles.removeAll() } // purged history is not authorization
  s.retry(now.id)
  try await idle(s)
  precondition(f.with { $0.sent.count == 2 } && s.history[0].state == .unknown)

  // Lost reply on a verified retry: transfer ownership once, recover only a
  // unique title on the same device, never resend the old row.
  f.with { $0.titles[42] = title }
  await s.refreshJobs(manual: true)
  f.with { $0.number = 43; $0.loseReply = true }
  s.retry(now.id)
  try await idle(s)
  let lost = s.history[0]
  guard let lostID = lost.attemptID else { throw Problem("Missing lost-receipt token") }
  precondition(lost.number == 0 && lost.state == .unknown && !s.jobs.canRetry(lost))
  precondition(lostID != now.attemptID && s.history[1].retry == nil && f.with { $0.sent.count == 3 })
  s.retry(now.id)
  f.with { $0.titles[99] = $0.titles[43]; $0.loseReply = false }
  await s.refreshJobs(manual: true)
  precondition(s.history[0].number == 0 && f.with { $0.sent.count == 3 })
  f.with { $0.titles[99] = nil }
  await s.refreshJobs(manual: true)
  precondition(s.history[0].number == 43 && s.history[0].state == .pending)

  // A recycled standalone receipt must never freeze an unrelated manual
  // duplex journal when both rows are present in the same Get-Jobs result.
  f.with { $0.number = 44; $0.titles[42] = "unrelated" }
  s.applySettings(Options(color: 0, duplex: 1))
  s.printJob()
  try await idle(s)
  await s.refreshJobs(manual: true)
  precondition(s.frontJob?.number == 44 && s.frontJob?.state == .pending && !s.backConflict, s.error)
  s.discardBack()
  let service = QueueService(readJobs: { f.read($0) }, transport: f.transport, control: f.control)
  do {
    try service.controlJob(.cancel, TrackedJob(queue: printer.id, number: 43, pass: .single))
    fatalError("Untagged historical row authorized a mutation")
  } catch {}
  precondition(f.with { $0.controls.isEmpty && $0.sent.count == 4 })
  print("PASS v0.7.4 单面与自动双面：复用编号按回执行隔离、拒绝无标识/重复/换机控制与陈旧重试，丢回执不重发且可找回，手动双面不受干扰")
}
