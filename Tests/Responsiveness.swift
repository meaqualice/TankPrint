import PDFKit

@MainActor func checkResponsiveness() async throws {
  let temp = try PrintFiles()
  defer { withExtendedLifetime(temp) {} }
  let store = RecoveryStore(folder: temp.folder.appendingPathComponent("Pending"))
  let s = Studio(recovery: store)
  let original = try TestCharts.make(calibration: true)
  s.docs = [original]
  s.o = Options(color: 0, duplex: 2)
  s.pageMode = .ranges
  s.rangeText = "1-4"
  let initial = s.planBuilds
  for n in 0..<50 {
    s.index = n % 4
    _ = s.summary
    _ = s.previewRequests()
    _ = s.focus
    precondition(s.plan.sheets == 2 && s.faces.count == 4)
  }
  precondition(s.planBuilds == initial + 1)
  s.rangeText = "1-2"
  precondition(s.plan.sheets == 1 && s.planBuilds == initial + 2)
  s.docs = [Source(PDFDocument(data: original.pdfData()!)!)]
  precondition(s.faces.count == 2 && s.planBuilds == initial + 3)
  s.copies = 3
  precondition(s.plan.sheets == 3)
  s.pageMode = .single
  s.index = 3
  precondition(s.plan.first[0].pages == [3] && s.faces.count == 4)
  s.index = 0
  precondition(s.plan.first[0].pages == [0])
  print("PASS P1-7 拼版按文档版本、选页、份数缓存，保持单页定位")

  func wait(_ label: String, _ ready: () -> Bool) async throws {
    for _ in 0..<500 {
      if ready() { return }
      try await Task.sleep(for: .milliseconds(5))
    }
    throw Problem("\(label) timeout, busy=\(s.busy), importing=\(s.importing), error=\(s.error)")
  }
  let before = s.docs.map(\.id)
  let release = DispatchSemaphore(value: 0)
  let started = DispatchSemaphore(value: 0)
  s.importFile = { _ in
    precondition(!Thread.isMainThread)
    started.signal()
    _ = release.wait(timeout: .now() + 5)
    return original
  }
  s.load([temp.front])
  try await wait("import start") { started.wait(timeout: .now()) == .success }
  s.cancelImport()
  try await idle(s)
  precondition(s.docs.map(\.id) == before && !s.importing && s.error.isEmpty)
  release.signal()
  s.fileTimeout = 0.03
  s.load([temp.front])
  try await wait("import timeout start") { started.wait(timeout: .now()) == .success }
  try await idle(s)
  precondition(!s.error.isEmpty && s.docs.map(\.id) == before)
  release.signal()
  s.fileTimeout = 2
  s.error = ""
  s.importFile = { _ in original }
  s.load([temp.front], external: true)
  try await idle(s)
  precondition(s.docs.map(\.id) == [original.id])
  print("PASS P1-7 后台导入取消、超时、迟到结果丢弃与再次导入")

  let sentinel = Data([0x41])
  try sentinel.write(to: temp.front)
  s.prepareExport(to: temp.front)
  s.exportTask?.cancel()
  try await idle(s)
  let unchanged = try Data(contentsOf: temp.front)
  precondition(unchanged == sentinel && s.error.isEmpty)
  let staged = try s.exportPlan.stage(to: temp.front)
  let waiting = try Data(contentsOf: temp.front)
  precondition(waiting == sentinel)
  try staged.commit()
  precondition(CGPDFDocument(temp.front as CFURL)?.numberOfPages == 4)
  print("PASS P1-7 取消导出及临时文件在确认提交前保护目标文件")

  let report = QueueReport()
  report.read { _ in
    started.signal()
    _ = release.wait(timeout: .now() + 5)
    return "stale"
  }
  try await wait("stale query started") { started.wait(timeout: .now()) == .success }
  report.read { _ in "current" }
  try await wait("report refresh") { !report.running }
  release.signal()
  precondition(report.text == "current")
  try Data().write(to: temp.back)
  report.read(seconds: 0.1) { operation in
    try Spool.run("tail", ["-f", temp.back.path], operation: operation)
  }
  try await wait("command deadline") { !report.running }
  precondition(report.text == tr("The operation timed out. Try again."))
  let printer = Printer(
    id: "Slow", name: "Slow", isDefault: true, paused: false,
    accepting: true, reportedOffline: false, network: false)
  let transport = PrintTransport(
    list: { [printer] },
    inspect: { _ in
      precondition(!Thread.isMainThread)
      started.signal()
      _ = release.wait(timeout: .now() + 5)
      return (.refusing, PrinterCapabilities(maxCopies: 1))
    }, spool: { _, _, _ in fatalError("No printing during query tests") })
  let device = Studio(recovery: store, initialQueue: printer.id, transport: transport)
  device.refreshPrinters()
  try await wait("inspect start") { started.wait(timeout: .now()) == .success }
  device.cancelRefresh()
  precondition(!device.refreshing && !device.readingCapabilities)
  release.signal()
  device.refreshPrinters(seconds: 0.08)
  try await wait("inspect timeout start") { started.wait(timeout: .now()) == .success }
  try await wait("inspect deadline") { !device.refreshing }
  release.signal()
  try await Task.sleep(for: .milliseconds(120))
  precondition(device.deviceState == .unknown && device.capabilities.maxCopies == 99)
  precondition(
    !device.adjustment.isEmpty && report.text == tr("The operation timed out. Try again."))
  print("PASS P1-7 慢队列、进程超时、主动取消、过期结果不覆盖当前设备")
  try await checkConcurrentWindows()
}

// The same retained Source is shared by two windows and their independent
// preview caches. Neither a canceled export nor a late flip may win a race.
@MainActor private func checkConcurrentWindows() async throws {
  let files = try PrintFiles()
  defer { withExtendedLifetime(files) {} }
  let context = WorkspaceContext()
  let main = Studio(recovery: RecoveryStore(folder: files.folder.appendingPathComponent("main")), context: context)
  let quick = Studio(recovery: RecoveryStore(folder: files.folder.appendingPathComponent("quick")), context: context)
  let labels = (1...4).map { PhysicalPrinterPDF.Label(document: 5, page: $0) }
  let data = try PhysicalPrinterPDF.generate(labels)
  let gate = DispatchSemaphore(value: 0), started = DispatchSemaphore(value: 0)
  var source = Source(PDFDocument(data: data)!)
  source.external = ExternalSource(url: files.folder.appendingPathComponent("input"), verify: {
    precondition(!Thread.isMainThread)
    started.signal()
    precondition(gate.wait(timeout: .now() + 10) == .success)
  }, payload: 0)
  for window in [main, quick] { window.docs = [source]; window.o = Options(color: 0, duplex: 0) }
  let sentinel = Data([0x31])
  try sentinel.write(to: files.front)
  main.prepareExport(to: files.front)
  quick.prepareExport(to: files.back)
  func startedNow() -> Bool { started.wait(timeout: .now()) == .success }
  for _ in 0..<2 {
    var entered = false
    for _ in 0..<1500 {
      if startedNow() { entered = true; break }
      try await Task.sleep(for: .milliseconds(3))
    }
    precondition(entered, "exports should run concurrently")
  }
  // Both renderers were admitted. Closing one window must cancel only its side.
  main.windowDidClose()
  for _ in 0..<8 { gate.signal() }
  try await idle(main)
  try await idle(quick)
  let original = try Data(contentsOf: files.front)
  precondition(original == sentinel && !quick.busy)
  let slot = main.o.slots[0]
  let k = max(240 / slot.width, 320 / slot.height)
  let transform = CGAffineTransform(translationX: 120, y: 160).scaledBy(x: k, y: k)
    .translatedBy(x: -slot.midX, y: -slot.midY)
  let finished = try PhysicalPrinterPDF.read(Data(contentsOf: files.back), transform: transform)
  precondition(finished == labels)

  // Rapid paging while the second window exports the same PDFKit source.
  // SwiftUI's .task(id:) uses this same cancel/render/check sequence.
  quick.prepareExport(to: files.back)
  var latest: Task<Data, Error>?
  for i in 0..<40 {
    main.index = i % 4
    let request = main.previewRequests()[0], cache = main.previewCache
    latest?.cancel()
    latest = Task {
      let result = try await cache.render(request)
      try Task.checkCancellation()
      return result
    }
    await Task.yield()
  }
  let image = try await latest!.value
  let visible = try PhysicalPrinterPDF.read(image, transform: transform)
  precondition(visible == [labels[3]])
  try await idle(quick)
  let leftover = try FileManager.default.contentsOfDirectory(atPath: files.folder.path)
  precondition(!leftover.contains { $0.hasPrefix(".") && $0.hasSuffix(".pdf") })
  print("PASS rapid flips and shared PDFKit source across concurrent exports; closing one window protects its target and preserves the other")
}
