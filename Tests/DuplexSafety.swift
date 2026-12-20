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
    precondition(fake.files.count == before && s.back == nil && !s.recovery.exists)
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
  b.startTrial()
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
  print("PASS P0-2 双窗口准备、试印、重试、翻纸和背面在途互斥，异队列及双记录恢复")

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
  let saved = quick.recovery.folder.appendingPathComponent("back.pdf")
  let manifest = quick.recovery.folder.appendingPathComponent("job.json")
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
    for edge in [1, 2] {
      for compensation in [false, true] {
        for booklet in [false, true] where !booklet || (landscape && edge == 2) {
          var o = Options(color: 0, duplex: edge, landscape: landscape)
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
            FeedProfile(reverseFirst: false, rotateSecond: compensation), for: s.queue)
          s.o = o
          s.index = 0
          let front = s.plan.second.last!
          precondition(front.rotate == ((edge == 2 && !booklet) != compensation))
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
  print("PASS P0-5 非对称四边距逐像素核对，纵横向、长短边、校准、小册子与预览")
}
