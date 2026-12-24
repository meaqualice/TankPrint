import PDFKit

@MainActor func checkTools() async throws {
  try await checkDiagnosticPrivacy()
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
  // Use the same shared worker as the production imposed thumbnails and
  // prove that a generated image has visible document content, not only bytes.
  func darkPixels(_ bitmap: NSBitmapImageRep) -> Int {
    guard let image = bitmap.cgImage else { return 0 }
    var pixels = [UInt8](repeating: 255, count: 64 * 64)
    let drawn = pixels.withUnsafeMutableBytes { storage -> Bool in
      guard let context = CGContext(data: storage.baseAddress, width: 64, height: 64,
        bitsPerComponent: 8, bytesPerRow: 64, space: CGColorSpaceCreateDeviceGray(),
        bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
      context.setFillColor(gray: 1, alpha: 1)
      let area = CGRect(x: 0, y: 0, width: 64, height: 64)
      context.fill(area)
      context.draw(image, in: area)
      return true
    }
    return drawn ? pixels.filter { $0 < 220 }.count : 0
  }
  let previewImage = try await BackgroundRead.run(seconds: 30) { _ in
    precondition(!Thread.isMainThread)
    return Platform.pdfThumbnailData(data, size: CGSize(width: 160, height: 192))
  }
  guard let previewImage, let imposed = NSBitmapImageRep(data: previewImage) else {
    throw Problem("Imposed thumbnail failed")
  }
  precondition(darkPixels(imposed) > 100)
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
  let fresh = Source(PDFDocument(data: s.docs[0].pdfData()!)!)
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
  precondition(chart.pageCount == 1 && feed.pageCount == 4)
  let pdf = chart.pdfData()!
  try pdf.write(to: temp.front)
  try pdf.write(to: URL(fileURLWithPath: "build/TankPrint-Grayscale.pdf"))
  try feed.pdfData()!.write(
    to: URL(fileURLWithPath: "build/TankPrint-Feed.pdf"))
  precondition(PDFDocument(data: pdf)?.string?.contains("1200") == true)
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
  let thumbnail = try await BackgroundRead.run(seconds: 30) { _ in
    precondition(!Thread.isMainThread)
    return Platform.pdfThumbnailData(pdf, size: CGSize(width: 200, height: 300))
  }
  guard let thumbnail, let image = NSBitmapImageRep(data: thumbnail) else {
    throw Problem("Chart thumbnail failed")
  }
  precondition(darkPixels(image) > 200)
  try image.representation(using: .png, properties: [:])!.write(to: png)
  print("PASS PDF thumbnail lifetime and nonwhite pixels for imposed and original chart images")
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
    blocked.errors.count == 2 && blocked.warnings.count == 2
      && blocked.files.first?.contains("1–4") == true)
  precondition(caps.mediaConflict(o))
  o.feed = "tray-1"
  o.mediaType = "recycled"
  precondition(!caps.mediaConflict(o))
  print("PASS 打印前检查、PDF 和图片变更、介质冲突和裁切风险")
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
    inputs: expanded.inputs, docs: [Source(PDFDocument(data: feed.pdfData()!)!)], plan: expanded.plan)
  precondition(!mismatched.check().errors.isEmpty)
  s.o.duplex = 0
  precondition(s.copies == 1)
  print("PASS P1 冻结计划、同页数换文件拒绝、设备份数限制和任务隔离")
  let id = "test-" + UUID().uuidString
  let defaults = UserDefaults.standard
  let previous = defaults.data(forKey: "duplexProfiles.v2")
  defer { defaults.set(previous, forKey: "duplexProfiles.v2") }
  let profile = FeedProfile(rotateSecond: true)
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
  restored.applyPreset(Options(duplex: 2))
  precondition(restored.o.duplex == 1 && restored.plan.second.allSatisfy(\.rotate))
  restored.o.duplex = 3
  precondition(restored.plan.second.isEmpty && !restored.plan.first.contains(where: \.rotate))
  let automatic = restored.reviewSnapshot()
  precondition(automatic.reloads == 0 && automatic.passSheets == [6])
  precondition(automatic.position(4, second: false)?.copy == 2)
  precondition(automatic.position(11, second: false)?.step.face.isPadding == true)
  let saved = try JSONDecoder().decode(
    Submission.self, from: JSONEncoder().encode(restored.submission))
  precondition(
    saved.feedProfile == nil && !restored.plan.rotateSecond && !restored.plan.reverseFirst)
  let exported = feed.pdfData()!
  precondition(PDFDocument(data: exported)?.pageCount == 4 && restored.history.isEmpty)
  print("PASS 四页方向样稿、队列隔离、翻转补偿、奇数面补白与多份")
  let report = DiagnosticCopy.ink(printer: printer, request: request) { _, _ in 0 }.text
  precondition(report.contains("1200dpi") && report.contains("monochrome"))
  precondition(report.contains(tr("Black ink only") + " · " + tr("Unknown")))
  precondition(report.contains(tr("Physical 1200 dpi") + " · " + tr("Unknown")))
  print("PASS 灰阶、文字、细线和二维码样稿、参数验证与物理证据分离")
}


@MainActor func checkDiagnosticPrivacy() async throws {
  let folder = try PrintFiles()
  defer { withExtendedLifetime(folder) {} }
  let suite = UUID().uuidString
  let defaults = UserDefaults(suiteName: suite)!
  defer { defaults.removePersistentDomain(forName: suite) }
  let secrets = [
    "PrivateQueue42", "QuietWard42", "fixture-host42.invalid", "/Users/PrivateHome42/",
    "private-token42", "PrivatePatient42.pdf", "SecretTray42", "PrivatePreset42",
  ]
  var options = Options(duplex: 3, up: 4)
  options.stock = Paper(id: secrets[3] + secrets[5], width: 21000, height: 29700)
  options.feed = secrets[6]
  options.mediaType = "stationery\n" + secrets[1]
  options.dpi = "1200dpi\n" + secrets[5]
  let queue = secrets[0] + "\nipp://user:" + secrets[4] + "@" + secrets[2] + "/print"
  let printer = Printer(
    id: queue, name: secrets[1], isDefault: true, paused: false, accepting: true,
    reportedOffline: false, network: true, reasons: secrets[5])
  let studio = Studio(
    recovery: RecoveryStore(folder: folder.folder.appendingPathComponent("Pending")),
    initialQueue: queue,
    context: WorkspaceContext(defaults: defaults), readJobs: { _ in QueueSnapshot() },
    transport: PrintTransport(
      list: { [] }, inspect: { _ in (.unknown, PrinterCapabilities()) },
      spool: { _, _, _ in fatalError("No printing in privacy tests") }))
  studio.printers = [printer]
  studio.docs = [Source(PDFDocument(), name: secrets[3] + secrets[5])]
  let backupPreset = Preset(
    name: secrets[7], settings: Options(duplex: 1, feed: secrets[6]), queue: queue)
  studio.presets = [backupPreset]
  studio.o = options
  studio.copies = 3
  studio.deviceState = .ready
  let summary = studio.diagnosticCopy()
  let probe = DiagnosticCopy.ink(
    printer: printer,
    request: Submission(
      queue: queue, options: options, copies: 3,
      profile: PrinterCapabilities(
        resolutions: [secrets[2], "1200dpi"], colors: [secrets[4], "monochrome"]))
  ) { mode, direct in direct ? 0x040B : (mode == 2 ? nil : 0) }
  precondition(summary.text.contains("macOS") && summary.text.contains(tr("Copies: %@", "3")))
  precondition(probe.text.contains("client-error-attributes-or-values-not-supported"))
  precondition(probe.text.contains("successful-ok") && probe.text.contains(tr("Unknown")))
  for copy in [summary, probe] {
    for secret in secrets {
      precondition(!copy.text.contains(secret), "Leaked synthetic identifier: \(secret)")
    }
    let file = folder.folder.appendingPathComponent("diagnostic-\(copy.id).txt")
    try DiagnosticTextFile(copy).contents.write(
      to: file, options: .atomic, originalContentsURL: nil)
    let actual = try Data(contentsOf: file)
    precondition(actual == Data(copy.text.utf8))
  }
  let backup = try studio.context.settings.presetBackup()
  studio.presets = []
  try studio.context.settings.importPresets(backup)
  precondition(studio.presets == [backupPreset])
  // A finished probe disappears on selection and a late A result cannot replace a fresh B result,
  // even when selection has changed twice before any SwiftUI view updates.
  let report = studio.device.inkReport
  func wait(_ test: () -> Bool) async throws {
    for _ in 0..<300 {
      if test() { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    throw Problem("Diagnostic probe did not finish")
  }
  report.read { _ in probe }
  try await wait { !report.running }
  precondition(report.result?.id == probe.id)
  studio.device.select("Other")
  precondition(report.result == nil && !report.running)
  let started = DispatchSemaphore(value: 0), finish = DispatchSemaphore(value: 0),
    done = DispatchSemaphore(value: 0)
  report.read { _ in
    started.signal()
    _ = finish.wait(timeout: .now() + 5)
    done.signal()
    return probe
  }
  try await wait { started.wait(timeout: .now()) == .success }
  studio.device.select(queue)
  studio.device.select("Other")
  report.read { _ in summary }
  try await wait { !report.running }
  finish.signal()
  try await wait { done.wait(timeout: .now()) == .success }
  precondition(report.result?.id == summary.id && summary.text.contains(tr("Copies: %@", "3")))
  report.read { _ in throw Problem(secrets[3] + secrets[5]) }
  try await wait { !report.running }
  precondition(report.result == nil && report.error.contains(secrets[5]))
  print(
    "PASS P2-4 macOS: preview/export byte parity, private fields omitted, backup intact, stale and failed reports unshareable"
  )
}
