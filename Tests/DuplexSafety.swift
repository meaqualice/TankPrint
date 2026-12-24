import PDFKit

// Only this injected sender may be called. The semaphores provide a deterministic
// point after the send has started but before CUPS returns its job number.
private final class PaperlessQueue {
  let entered = DispatchSemaphore(value: 0)
  func started() -> Bool { entered.wait(timeout: .now()) == .success }
  let resume = DispatchSemaphore(value: 0)
  var holdBack = false
  private(set) var files = [String]()
  func send(_ request: Submission, _ url: URL) throws -> Int32 {
    if holdBack && url.lastPathComponent == "back.pdf" {
      entered.signal()
      precondition(resume.wait(timeout: .now() + 10) == .success)
    }
    files.append(url.lastPathComponent)
    return Int32(files.count)
  }
}

@MainActor func checkDuplexSafety() async throws {
  let temp = try PrintFiles()
  defer { withExtendedLifetime(temp) {} }
  let id = UUID().uuidString
  let fake = PaperlessQueue()
  let source = try TestCharts.make(calibration: true)
  func session(_ name: String, queue: String? = nil, context: WorkspaceContext? = nil) -> Studio {
    let key = queue ?? id
    let s = Studio(
      recovery: RecoveryStore(folder: temp.folder.appendingPathComponent(name)),
      initialQueue: key, context: context, readJobs: { _ in QueueSnapshot() }, send: fake.send)
    s.printers = [
      Printer(
        id: key, name: key, isDefault: true, paused: false, accepting: true,
        reportedOffline: false, network: false)
    ]
    s.deviceState = .ready
    s.docs = [source]
    s.o = Options(color: 0, duplex: 1)
    return s
  }
  func update(_ s: Studio, _ state: JobState, _ job: TrackedJob) {
    s.applyJobStates([job.queue: [job.number: state]], to: [job.id])
  }
  for state in [JobState.canceled, .aborted] {
    let s = session("early")
    s.printJob()
    try await idle(s)
    let before = fake.files.count
    for _ in 0..<3 { await s.refreshJobs() }
    let front = s.frontJob!
    precondition(front.state == .unknown)
    s.printJob(verified: true)
    s.printJob(verified: true)
    update(s, state, front)
    try await idle(s)
    precondition(fake.files.count == before && s.back != nil && s.recovery.exists)
    s.discardBack()
  }
  let late = session("late")
  late.printJob()
  try await idle(late)
  for _ in 0..<3 { await late.refreshJobs() }
  fake.holdBack = true
  late.printJob(verified: true)
  var started = false
  for _ in 0..<1000 {
    started = fake.started()
    if started { break }
    try await Task.sleep(for: .milliseconds(5))
  }
  precondition(started, "Back worker timed out")
  update(late, .canceled, late.frontJob!)
  fake.resume.signal()
  try await idle(late)
  fake.holdBack = false
  let reopened = session("late")
  let count = fake.files.count
  precondition(late.uncertainBack && reopened.uncertainBack && fake.files.last == "back.pdf")
  precondition(late.error != tr("Front job failed or was canceled. Backs were not sent."))
  reopened.printJob(verified: true)
  precondition(!reopened.busy && fake.files.count == count)
  reopened.discardBack()
  print("PASS P0-1 正面取消和中止、重复确认、发送途中迟到取消、重启防重发")

  let a = session("main")
  let b = session("quick", context: a.context)
  b.quick = true
  b.independent = true
  b.o.duplex = 0
  b.printJob()
  try await idle(b)
  let failed = b.history[0]
  update(b, .aborted, failed)
  a.printJob()
  b.printJob()
  precondition(!b.busy && !b.error.isEmpty)
  try await idle(a)
  b.printJob()
  precondition(!b.busy)
  b.retry(failed.id)
  precondition(!b.busy)
  b.o.duplex = 1
  b.printJob()
  precondition(!b.busy && b.canPrint)
  let other = session("other", queue: "Other", context: a.context)
  other.printJob()
  try await idle(other)
  precondition(other.back != nil)
  other.discardBack()
  update(a, .completed, a.frontJob!)
  a.printJob(verified: true)
  try await idle(a)
  b.printJob()
  precondition(!b.busy)
  let active = session("main")
  precondition(active.history.first?.pass == .second)
  let received = active.history[0]
  update(active, .completed, active.frontJob!)
  update(active, .aborted, received)
  precondition(active.recovery.exists && active.backJob?.canRetry == true)
  let beforeRetry = fake.files.count
  active.retry(received.id)
  try await idle(active)
  precondition(fake.files.count == beforeRetry + 1 && fake.files.last == "back.pdf")
  update(active, .completed, active.history[0])
  precondition(!active.recovery.exists)
  let reopenedQuick = session("quick", context: active.context)
  reopenedQuick.printJob()
  try await idle(reopenedQuick)
  precondition(reopenedQuick.back != nil)
  let separate = session("main")
  separate.printJob()
  try await idle(separate)
  let first = session("main")
  let second = session("quick", context: first.context)
  update(first, .completed, first.frontJob!)
  first.printJob(verified: true)
  precondition(!first.busy && second.back != nil)
  second.discardBack()
  first.printJob(verified: true)
  try await idle(first)
  update(first, .completed, first.history[0])
  print("PASS P0-2 双窗口准备、单面、重试、翻纸和背面在途互斥，异队列及双记录恢复")

  // A known physical stack can differ from both the plan and scheduler counts.
  let batch = session("batch")
  func sample(_ pages: Int) -> Source {
    let original = PDFDocument(data: source.pdfData()!)!
    let document = PDFDocument()
    for i in 0..<pages {
      document.insert(original.page(at: i % 4)!.copy() as! PDFPage, at: i)
    }
    return Source(document, name: "\(pages).pdf")
  }
  batch.docs = [sample(8), sample(9)]
  batch.copies = 3
  batch.o.landscape = true
  let review = batch.reviewSnapshot()
  precondition(
    review.documentCount == 2 && review.originalPages == 17 && review.selectedPages == 17)
  precondition(review.passSheets == [27, 27] && review.reloads == 1 && review.plan.blanks == 3)
  for i in 0..<27 {
    let first = review.position(i, second: false)!
    let second = review.position(i, second: true)!
    precondition(first.copy == 3 - i / 9 && first.step.id == second.step.id)
    precondition(first.step.face.isPadding == (i % 9 == 0))
    precondition(second.step.face.pages == [i % 9 < 5 ? 8 - (i % 9) * 2 : 16 - (i % 9) * 2])
    precondition(second.preview.key.document == batch.docs[i % 9 < 5 ? 1 : 0].id)
  }
  precondition(review.position(27, second: true) == nil)
  let sent = fake.files.count
  batch.printReviewed(review)
  try await idle(batch)
  let task = review.plan.task
  let pending = batch.back!
  precondition(pending.sheets == 27 && pending.blanks == 3 && pending.taskID == task)
  precondition(pending.possibleBlankSkip("24") && !pending.possibleBlankSkip("25"))
  precondition(!pending.possibleBlankSkip("") && !pending.possibleBlankSkip("-1"))
  update(batch, .completed, batch.frontJob!)
  batch.jobs.setQuantityMismatch(true, task: task)
  batch.printJob(verified: true)
  precondition(!batch.busy && fake.files.count == sent + 1)
  let resumed = Studio(
    recovery: batch.recovery, initialQueue: id,
    readJobs: { jobs in
      precondition(jobs.count == 1)
      return QueueSnapshot(
        states: [id: [jobs[0].number: .completed]], reportedSheets: [jobs[0].id: 27])
    }, send: fake.send)
  await resumed.refreshJobs(manual: true)
  precondition(resumed.back?.paused == true && resumed.frontJob?.reportedSheets == 27)
  precondition(resumed.back?.request.options.reloadDirection == .left && resumed.back?.blanks == 3)
  resumed.jobs.setQuantityMismatch(false, task: UUID())
  resumed.continueSecondPass(task: task, manuallyVerified: true)
  precondition(resumed.back?.paused == true && !resumed.busy)
  resumed.jobs.setQuantityMismatch(false, task: task)
  resumed.continueSecondPass(task: UUID(), manuallyVerified: true)
  precondition(!resumed.busy && fake.files.count == sent + 1)
  resumed.continueSecondPass(task: task, manuallyVerified: false)
  resumed.continueSecondPass(task: task, manuallyVerified: false)
  try await idle(resumed)
  precondition(fake.files.count == sent + 2 && resumed.backJob != nil)
  update(resumed, .completed, resumed.backJob!)
  precondition(!resumed.recovery.exists && resumed.back == nil)
  let single = session("single")
  single.docs = [sample(1), sample(1)]
  single.copies = 3
  let flat = single.reviewSnapshot()
  precondition(flat.passSheets == [6] && flat.reloads == 0 && flat.positions(second: true) == 0)
  single.printReviewed(flat)
  try await idle(single)
  precondition(single.back == nil && single.history.count == 1 && !single.recovery.exists)
  let stopped = session("stopped")
  stopped.printJob()
  try await idle(stopped)
  let paused = stopped.back!
  update(stopped, .completed, stopped.frontJob!)
  stopped.jobs.setQuantityMismatch(true, task: paused.taskID)
  await stopped.refreshJobs(manual: true)
  precondition(stopped.frontJob?.state == .unknown && stopped.back?.paused == true)
  stopped.jobs.setQuantityMismatch(false, task: paused.taskID)
  stopped.continueSecondPass(task: paused.taskID, manuallyVerified: false)
  precondition(!stopped.busy)
  stopped.jobs.setQuantityMismatch(true, task: paused.taskID)
  stopped.discardBack()
  precondition(stopped.back == nil && !stopped.recovery.exists && fake.files.count == sent + 4)
  print("PASS P3 冻结逐面预览、27 张三份一次翻纸、全空单趟、数量异常暂停恢复与放弃")

  let defaults = UserDefaults.standard
  let previous = defaults.data(forKey: "duplexProfiles.v2")
  defer { defaults.set(previous, forKey: "duplexProfiles.v2") }
  let main = session("review-main")
  let quick = session("review-quick", context: main.context)
  main.saveCalibration(FeedProfile(reverseFirst: false), for: id)
  quick.confirm = true
  let shown = quick.reviewSnapshot()
  precondition(shown.check().errors.isEmpty && shown.plan.first.map(\.pages) == [[3], [1]])
  main.saveCalibration(FeedProfile(reverseFirst: true, rotateSecond: true), for: id)
  quick.printReviewed(shown)
  precondition(!quick.busy && !quick.error.isEmpty)
  let changed = quick.reviewSnapshot()
  precondition(
    changed.plan.first.map(\.pages) == [[1], [3]] && changed.plan.second.map(\.pages) == [[2], [0]]
      && changed.plan.second.allSatisfy(\.rotate))
  let printers = quick.printers
  quick.printers = []
  quick.printers = printers
  quick.printReviewed(changed)
  precondition(!quick.busy)
  let prior = quick.reviewSnapshot()
  quick.rangeText = "1-2"
  quick.pageMode = .ranges
  quick.printReviewed(prior)
  precondition(!quick.busy)
  quick.pageMode = .all
  let current = quick.reviewSnapshot()
  quick.installCapabilities(PrinterCapabilities(maxCopies: 2))
  quick.printReviewed(current)
  precondition(!quick.busy)
  let accepted = quick.reviewSnapshot()
  quick.printReviewed(accepted)
  main.saveCalibration(FeedProfile(reverseFirst: false), for: id)
  try await idle(quick)
  precondition(quick.back?.request.feedProfile == accepted.inputs.job.feedProfile)
  print("PASS P0-3 跨窗口校准、队列消失又恢复、能力变化撤销确认，已提交计划保持不变")

  let savedPlan = try quick.recovery.read()
  precondition(savedPlan.taskID == accepted.plan.task && savedPlan.version == accepted.plan.version)
  let saved = quick.recovery.directory(savedPlan.taskID).appendingPathComponent("second-pass.pdf")
  let manifest = quick.recovery.manifest(savedPlan.taskID)
  let valid = try Data(contentsOf: saved)
  let contents = try Data(contentsOf: manifest)
  for data in [
    try Renderer.pdf([source], [Face(0, [0])], quick.o),
    try Renderer.pdf([source], [Face(0, [0]), Face(0, [2])], quick.o), Data([42]),
  ] {
    try data.write(to: saved, options: .atomic)
    let broken = session("review-quick")
    precondition(broken.damagedRecovery && broken.back == nil && broken.recovery.exists)
  }
  try valid.write(to: saved, options: .atomic)
  var record = try JSONSerialization.jsonObject(with: contents) as! [String: Any]
  var previousVersion = record
  previousVersion["version"] = 1
  try JSONSerialization.data(withJSONObject: previousVersion).write(to: manifest, options: .atomic)
  precondition(session("review-quick").damagedRecovery)
  var job = record["request"] as! [String: Any]
  var opts = job["options"] as! [String: Any]
  opts["landscape"] = true
  job["options"] = opts
  record["request"] = job
  try JSONSerialization.data(withJSONObject: record).write(to: manifest, options: .atomic)
  precondition(session("review-quick").damagedRecovery)
  let legacy = (try JSONSerialization.jsonObject(with: contents) as! [String: Any]).filter {
    ["request", "front", "sendingBack"].contains($0.key)
  }
  try JSONSerialization.data(withJSONObject: legacy).write(to: manifest, options: .atomic)
  let old = session("review-quick")
  precondition(old.damagedRecovery && old.recovery.exists)
  let blocked = session("review-main", context: old.context)
  blocked.printJob()
  precondition(!blocked.busy && !blocked.error.isEmpty)
  old.discardBack()
  precondition(!old.recovery.exists)
  print("PASS P0-4 恢复拒绝不同页数、同页数替换、损坏、纸张不符和旧格式，明确放弃后清理")

  for count in [2, 6, 8, 12] {
    var square = Options(color: 0, up: count)
    square.stock = Paper(id: "square", width: 10000, height: 10000)
    var horizontal = square
    horizontal.landscape = true
    let cache = PreviewCache()
    let cells = (0..<count).map { Optional($0 % 4) }
    let portrait = try await cache.render(PreviewRequest(source, cells, square))
    let landscape = try await cache.render(PreviewRequest(source, cells, horizontal))
    let renders = await cache.renders
    precondition(portrait != landscape && renders == 2)
  }
  try await checkRotatedMargins(session("geometry"))
}

@MainActor private func checkRotatedMargins(_ s: Studio) async throws {
  // At 72 dpi one bitmap pixel is one PDF point. Allow one antialiasing pixel.
  func pixels(_ data: Data, _ o: Options) -> [UInt8] {
    let pdf = CGPDFDocument(CGDataProvider(data: data as CFData)!)!
    let w = Int(ceil(o.size.width))
    let h = Int(ceil(o.size.height))
    let bitmap = CGContext(
      data: nil, width: w, height: h, bitsPerComponent: 8,
      bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
    bitmap.setFillColor(gray: 1, alpha: 1)
    bitmap.fill(CGRect(x: 0, y: 0, width: w, height: h))
    bitmap.drawPDFPage(pdf.page(at: 1)!)
    let buffer = bitmap.data!.assumingMemoryBound(to: UInt8.self)
    let safe = o.area.insetBy(dx: -1, dy: -1)
    var dark = 0
    for y in 0..<h {
      for x in 0..<w where buffer[(h - y - 1) * w + x] < 128 {
        precondition(safe.contains(CGPoint(x: x, y: y)), "Ink outside printable area")
        dark += 1
      }
    }
    precondition(dark > w * h / 3)
    return Array(UnsafeBufferPointer(start: buffer, count: w * h))
  }
  for landscape in [false, true] {
    for reversed in [false, true] {
      for compensation in [false, true] {
        for booklet in [false, true] where !booklet || landscape {
          var o = Options(color: 0, duplex: 1, landscape: landscape)
          if booklet { o.setMode(.booklet, autoShort: false) }
          o.stock = Paper(
            id: "offset", width: 21000, height: 29700,
            margins: .init(left: 400, bottom: 1200, right: 700, top: 200))
          var box = CGRect(origin: .zero, size: o.slots[0].size)
          let data = NSMutableData()
          let c = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
          for _ in 0..<4 {
            c.beginPDFPage(nil)
            c.setFillColor(gray: 0, alpha: 1)
            c.fill(box)
            c.setFillColor(gray: 1, alpha: 1)
            c.fill(CGRect(x: 0, y: 0, width: 60, height: 90))
            c.endPDFPage()
          }
          c.closePDF()
          s.docs = [Source(PDFDocument(data: data as Data)!)]
          s.saveCalibration(
            FeedProfile(reverseFirst: reversed, rotateSecond: compensation), for: s.queue)
          s.o = o
          s.index = 0
          let front = s.plan.second.last!
          precondition(front.rotate == compensation && s.plan.reverseFirst == reversed)
          precondition(o.reloadDirection == (booklet ? .bookletLeft : landscape ? .left : .top))
          precondition(!s.plan.first.contains(where: \.rotate))
          precondition(!Renderer.mayClip(s.docs[0], front, o))
          let reading = s.plan.faces[0]
          let original = try Renderer.pdf(s.docs, [reading], o)
          let preview = try await s.previewCache.render(s.previewRequests()[0])
          precondition(!reading.rotate && pixels(original, o) == pixels(preview, o))
          let output = try Renderer.pdf(s.docs, [front], o)
          precondition((pixels(output, o) != pixels(original, o)) == front.rotate)
        }
      }
    }
  }
  print("PASS P0-5 非对称四边距逐像素核对，纵横向、四种纸路纠错、小册子与预览")
}
