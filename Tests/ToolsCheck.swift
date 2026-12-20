import PDFKit

@MainActor func checkTools() async throws {
  let temp = try PrintFiles()
  defer { withExtendedLifetime(temp) {} }
  let store = RecoveryStore(folder: temp.folder.appendingPathComponent("Pending"))
  let printer = Printer(
    id: "Test", name: "Office", isDefault: true, paused: false, accepting: true,
    reportedOffline: false, network: true)
  let s = Studio(recovery: store, initialQueue: printer.id)
  s.printers = [printer]
  s.sample()
  s.o = Options(color: 0)
  s.index = 1
  let neighbors = s.previewRequests()
  precondition(neighbors.map(\.key.pages) == [[1], [0], [2]])
  let cache = PreviewCache(limit: 2)
  let data = try await cache.render(neighbors[0])
  s.zoom = 2
  s.copies = 99
  s.o.quality = 2
  s.o.stock = Paper(id: "another-queue", width: 21000, height: 29700)
  let same = s.previewRequests()[0]
  let hit = try await cache.render(same)
  precondition(same == neighbors[0] && hit == data)
  for request in neighbors.dropFirst() { _ = try await cache.render(request) }
  _ = try await cache.render(same)
  let count = await cache.renders
  precondition(count == 4)
  let tiny = PreviewCache(budget: 1)
  _ = try await tiny.render(same)
  let cost = await tiny.bytes
  precondition(cost == 0)
  s.o.color = 1
  precondition(s.previewRequests()[0] != same)
  s.o.color = 0
  s.o.landscape = true
  precondition(s.previewRequests()[0] != same)
  s.o.landscape = false
  s.o.up = 4
  precondition(s.previewRequests()[0] != same)
  let fresh = Source(s.docs[0].document)
  precondition(PreviewRequest(fresh, same.key.pages, same.options) != same)
  let canceled = Task { try await cache.render(same) }
  canceled.cancel()
  do {
    _ = try await canceled.value
    fatalError("stale preview")
  } catch is CancellationError {}
  print("PASS 预览复用、前后预取、容量与字节淘汰、原稿版本、颜色、拼版和取消")

  let chart = try TestCharts.make(calibration: false)
  let feed = try TestCharts.make(calibration: true)
  precondition(chart.document.pageCount == 1 && feed.document.pageCount == 4)
  let pdf = chart.document.dataRepresentation()!
  try pdf.write(to: temp.front)
  try pdf.write(to: URL(fileURLWithPath: "build/TankPrint-Grayscale.pdf"))
  try feed.document.dataRepresentation()!.write(
    to: URL(fileURLWithPath: "build/TankPrint-Feed.pdf"))
  precondition(chart.document.string?.contains("1200") == true)
  let imported = try Source(url: temp.front)
  let request = Submission(queue: "Test", options: Options(fit: 1), copies: 1)
  func check(_ doc: Source) -> Preflight {
    Preflight(
      plan: DuplexPlanner(counts: [1], options: request.options, documents: [doc.id]), docs: [doc],
      job: request, printer: printer, state: .ready, adjustment: "",
      rangeError: nil)
  }
  precondition(check(imported).errors.isEmpty && check(imported).warnings.count == 2)
  try Data([42]).write(to: temp.front)
  precondition(!check(imported).errors.isEmpty)
  let png = temp.folder.appendingPathComponent("test.png")
  let image = chart.document.page(at: 0)!.thumbnail(
    of: CGSize(width: 200, height: 300), for: .mediaBox)
  try NSBitmapImageRep(data: image.tiffRepresentation!)!.representation(
    using: .png, properties: [:])!.write(to: png)
  let photo = try Source(url: png)
  precondition(check(photo).errors.isEmpty)
  try Data([1]).write(to: png)
  precondition(!check(photo).errors.isEmpty)
  let caps = PrinterCapabilities(
    mediaRules: [.init(width: 21000, height: 29700, type: "recycled", source: "tray-1")],
    media: ["recycled", "stationery"], sources: ["tray-1", "tray-2"])
  var o = caps.adjusted(Options(duplex: 1))
  o.feed = "tray-2"
  let manual = DuplexPlanner(counts: [4], options: o, documents: [feed.id])
  let blocked = Preflight(
    plan: manual, docs: [feed],
    job: Submission(queue: "Test", options: o, copies: 1, profile: caps),
    printer: printer, state: .refusing, adjustment: "", rangeError: nil)
  precondition(
    blocked.errors.count == 2 && blocked.warnings.count == 3
      && blocked.files.first?.contains("1–4") == true)
  precondition(caps.mediaConflict(o))
  o.feed = "tray-1"
  o.mediaType = "recycled"
  precondition(!caps.mediaConflict(o))
  print("PASS 打印前检查、PDF 和图片变更、介质冲突、校准提醒和裁切风险")
  s.docs = [feed]
  s.o = Options(color: 0, duplex: 1)
  s.copies = 99
  s.installCapabilities(PrinterCapabilities(maxCopies: 1))
  let expanded = s.reviewSnapshot()
  precondition(expanded.check().errors.isEmpty && expanded.plan.first.count == 198)
  precondition(expanded.inputs.job.deviceCopies == 1 && expanded.plan.copies == 99)
  let repeated = s.reviewSnapshot()
  precondition(
    repeated.plan.task != expanded.plan.task && repeated.plan.revision == expanded.plan.revision)
  let mismatched = ReviewSnapshot(
    inputs: expanded.inputs, docs: [Source(feed.document)], plan: expanded.plan)
  precondition(!mismatched.check().errors.isEmpty)
  s.o.duplex = 0
  precondition(s.copies == 1)
  print("PASS P1 冻结计划、同页数换文件拒绝、设备份数限制和任务隔离")
  let id = "test-" + UUID().uuidString
  let defaults = UserDefaults.standard
  let previous = defaults.data(forKey: "duplexProfiles.v2")
  defer { defaults.set(previous, forKey: "duplexProfiles.v2") }
  let profile = FeedProfile(
    outputFaceUp: false, firstOnTop: false, blankFaceUp: true, topFirst: false, reverseFirst: false,
    rotateSecond: true)
  s.saveCalibration(profile, for: id)
  let restored = Studio(recovery: store, initialQueue: id)
  precondition(restored.calibration == profile && s.calibration == nil)
  restored.docs = [feed]
  restored.pageMode = .ranges
  restored.rangeText = "1-3"
  restored.copies = 3
  restored.o = Options(duplex: 1)
  precondition(
    restored.plan.sheets == 6 && restored.plan.first.map(\.pages) == [[], [1], [], [1], [], [1]])
  precondition(restored.plan.second.allSatisfy(\.rotate))
  restored.o.duplex = 2
  precondition(!restored.plan.second.contains(where: \.rotate))
  restored.o.duplex = 3
  precondition(restored.plan.second.isEmpty && !restored.plan.first.contains(where: \.rotate))
  let saved = try JSONDecoder().decode(
    Submission.self, from: JSONEncoder().encode(restored.submission))
  precondition(saved.feedProfile == profile)
  let trial = Studio(
    recovery: store, initialQueue: printer.id,
    send: { job, file in
      precondition(job.copies == 1 && job.calibrationTrial == true)
      precondition(CGPDFDocument(file as CFURL)?.numberOfPages == 2)
      return file.lastPathComponent == "front.pdf" ? 101 : 102
    })
  trial.printers = [printer]
  trial.docs = [chart]
  trial.copies = 7
  trial.startTrial()
  try await idle(trial)
  precondition(trial.back?.request.calibrationTrial == true && trial.docs.first?.id == chart.id)
  trial.applyJobStates([printer.id: [101: .completed]], to: Set(trial.history.map(\.id)))
  trial.printJob(verified: true)
  try await idle(trial)
  precondition(
    trial.copies == 7 && trial.showCalibration && trial.trialQueue == printer.id && store.exists)
  trial.applyJobStates([printer.id: [102: .completed]], to: [trial.history[0].id])
  precondition(!store.exists)
  print("PASS 双面校准样稿、队列隔离、翻转补偿、奇数面补白与多份")
  let report = InkExperiment.report(printer, request) { _, _ in "successful-ok" }
  precondition(report.contains("1200dpi") && report.contains("monochrome"))
  precondition(report.contains(tr("Black ink only") + " · " + tr("Unknown")))
  precondition(report.contains(tr("Physical 1200 dpi") + " · " + tr("Unknown")))
  print("PASS 灰阶、文字、细线和二维码样稿、参数验证与物理证据分离")
}
