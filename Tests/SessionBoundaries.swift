import Combine
import PDFKit

private final class SessionCanceledID: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: Int32?
  var value: Int32? {
    get { lock.withLock { stored } }
    set { lock.withLock { stored = newValue } }
  }
}

@MainActor func checkSessionBoundaries() async throws {
  let root = try PrintFiles()
  let suite = "TankPrint.tests." + UUID().uuidString
  let defaults = UserDefaults(suiteName: suite)!
  defer {
    defaults.removePersistentDomain(forName: suite)
    withExtendedLifetime(root) {}
  }
  func renderedFiles() async throws -> PrintFiles {
    try await Task.detached {
      let files = try PrintFiles()
      try Data([17]).write(to: files.front)
      return files
    }.value
  }
  var owner: PrintFiles? = try await renderedFiles()
  let rendered = owner!.front
  var retry: RetryData? = RetryData(
    request: Submission(queue: "Office", options: Options(), copies: 1), files: owner!)
  owner = nil
  let retained = try Data(contentsOf: retry!.files.front)
  precondition(retained == Data([17]))
  retry = nil
  for _ in 0..<100 {
    if !FileManager.default.fileExists(atPath: rendered.path) { break }
    try await Task.sleep(for: .milliseconds(10))
  }
  precondition(!FileManager.default.fileExists(atPath: rendered.path))
  print("PASS P2-1 后台渲染文件在重试期间保留，最后一个持有者释放时清理")
  let context = WorkspaceContext(defaults: defaults)
  let queues = ["Office", "Photo", "OFFICE"].map {
    Printer(
      id: $0, name: $0, isDefault: $0 == "Office", paused: false, accepting: true,
      reportedOffline: false, network: false)
  }
  let started = DispatchSemaphore(value: 0)
  let resume = DispatchSemaphore(value: 0)
  let returned = DispatchSemaphore(value: 0)
  let transport = PrintTransport(
    list: { queues },
    inspect: { printer in
      if printer.id == "Photo" {
        started.signal()
        _ = resume.wait(timeout: .now() + 10)
        returned.signal()
        return (.refusing, PrinterCapabilities(maxCopies: 1))
      }
      return (.ready, PrinterCapabilities(maxCopies: 7))
    },
    spool: { _, _, _ in fatalError("Unexpected spool call") })
  // Read and write these counters only across synchronized, completed actions.
  var sent = [String]()
  let canceled = SessionCanceledID()
  let service = QueueService(
    diagnostics: QueueDiagnostics(
      options: { id, _ in "options " + id }, pending: { id, _ in "pending " + id },
      ink: { printer, request in
        precondition(printer.id == "Office" && request.queue == "Office")
        return .unsupportedProbe
      }),
    readJobs: { active in
      var snapshot = QueueSnapshot()
      for job in active {
        snapshot.states[job.queue, default: [:]][job.number] =
          job.number == canceled.value ? .canceled : .pending
      }
      return snapshot
    },
    send: { request, file in
      sent.append(request.queue + "/" + file.lastPathComponent)
      return Int32(sent.count)
    }, transport: transport,
    control: { action, job in
      precondition(action == .cancel)
      canceled.value = job.number
    })
  func window(_ name: String) -> Studio {
    Studio(
      recovery: RecoveryStore(folder: root.folder.appendingPathComponent(name)),
      initialQueue: "Office", context: context, service: service)
  }
  let pair = Workspace(main: window("Main"), quick: window("Quick"))
  let main = pair.main
  let quick = pair.quick
  func wait(_ stage: String, _ done: () -> Bool) async throws {
    for _ in 0..<500 {
      if done() { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    throw Problem(
      "\(stage) timeout, queues=\(main.queue)/\(quick.queue), busy=\(main.busy)/\(quick.busy), refreshing=\(quick.refreshing), error=\(quick.error)"
    )
  }

  main.refreshPrinters()
  try await wait("initial device") { !main.refreshing }
  main.docs = [try TestCharts.make(calibration: true)]
  main.o = Options(color: 0, duplex: 1)
  main.selectPage(1)
  pair.openQuick()
  var mainUpdates = 0
  var quickUpdates = 0
  let observers = [
    main.objectWillChange.sink { mainUpdates += 1 },
    quick.objectWillChange.sink { quickUpdates += 1 },
  ]
  defer { withExtendedLifetime(observers) {} }
  quick.selectPage(3, shift: true)
  quick.copies = 3
  precondition(quick.chosen == IndexSet(integersIn: 1...3) && quick.plan.sheets == 6)
  precondition(main.chosen == nil && main.selectionAnchor == 1 && main.copies == 1)
  precondition(mainUpdates == 0 && quickUpdates > 0)
  let quickCount = quickUpdates
  main.selectPage(0, shift: true)
  precondition(main.chosen == IndexSet([0, 1]) && mainUpdates > 0 && quickUpdates == quickCount)
  precondition(main.document !== quick.document && main.previewCache !== quick.previewCache)
  print("PASS P2-1 两窗口复制草稿后独立选页、份数、缓存和界面通知")

  main.pageMode = .all
  quick.pageMode = .all
  let v1 = Data(
    #"{"Office":{"outputFaceUp":true,"firstOnTop":true,"blankFaceUp":false,"topFirst":true,"reverse":true,"rotate":true}}"#
      .utf8)
  defaults.set(v1, forKey: "feedProfiles")
  defaults.set(true, forKey: "reverse")
  let clean = WorkspaceSettings(defaults: defaults)
  precondition(clean.calibrations.isEmpty)
  main.saveCalibration(FeedProfile(reverseFirst: false), for: main.queue)
  precondition(defaults.data(forKey: "feedProfiles") == v1)
  let shown = quick.reviewSnapshot()
  let before = (mainUpdates, quickUpdates)
  let profile = FeedProfile(reverseFirst: true, rotateSecond: true)
  main.saveCalibration(profile, for: main.queue)
  precondition(mainUpdates > before.0 && quickUpdates > before.1)
  precondition(shown.inputs != quick.reviewInputs && quick.calibration == profile)
  precondition(
    quick.plan.second.allSatisfy(\.rotate) && !shown.plan.second.contains(where: \.rotate))
  main.engine = .libre
  let item = Preset(name: "Local", settings: Options(color: 0))
  try quick.storePreset(item)
  main.defaultName = item.name
  precondition(
    main.presets.last == item && quick.defaultName == item.name && quick.engine == .libre)
  main.note = "main"
  quick.note = "quick"
  quick.language = .english
  precondition(main.language == .english && main.note.isEmpty && quick.note.isEmpty)
  let restored = WorkspaceSettings(defaults: defaults)
  precondition(restored.calibrations["Office"] == profile && restored.engine == .libre)
  precondition(restored.defaultName == item.name && restored.presets.last == item)
  quick.padding = .mark
  precondition(main.padding == .mark)
  quick.resetDuplex()
  precondition(main.corrections == FeedProfile() && main.padding == .blank)
  main.corrections = profile
  let savedProfiles = defaults.data(forKey: "duplexProfiles.v2.backup")
  precondition(savedProfiles != nil && defaults.data(forKey: "feedProfiles") == v1)
  print("PASS P3 双窗口独立补白、恢复默认、旧校准备份")
  print("PASS P2-1 校准、引擎、语言和预设共享，变更使旧确认失效并持久化")

  quick.selectPrinter("Photo")
  try await wait("slow profile") { started.wait(timeout: .now()) == .success }
  precondition(quick.calibration == nil && main.calibration == profile && !main.refreshing)
  quick.selectPrinter("OFFICE")
  try await wait("replacement profile") { !quick.refreshing }
  resume.signal()
  try await wait("stale result") { returned.wait(timeout: .now()) == .success }
  precondition(quick.queue == "OFFICE" && main.queue == "Office" && quick.deviceState == .ready)
  precondition(quick.capabilities.maxCopies == 7 && quick.copies == 3)
  let query = quick.device.diagnostics
  let options = try query.options(quick.queue, BlockOperation())
  let pending = try query.pending(main.queue, BlockOperation())
  precondition(options == "options OFFICE" && pending == "pending Office")
  precondition(query.ink(main.printer!, main.submission).text == DiagnosticCopy.unsupportedProbe.text)
  print("PASS P2-1 注入设备及诊断服务，切换队列丢弃迟到能力，窗口间互不影响")

  quick.o = Options(color: 0)
  main.printJob()
  guard let canceledID = main.jobs.preparationID else { throw Problem("No preparation") }
  main.jobs.cancelPreparation(canceledID)
  quick.printJob()
  precondition(!quick.busy && !quick.error.isEmpty)
  try await idle(main)
  precondition(sent.isEmpty && main.history.isEmpty)
  quick.error = ""
  main.printJob()
  precondition(main.jobs.preparationID != nil && main.jobs.preparationID != canceledID)
  main.jobs.cancelPreparation(canceledID)
  try await idle(main)
  quick.printJob()
  precondition(!quick.busy && quick.history.isEmpty && sent == ["Office/front.pdf"])
  quick.error = ""
  let front = main.frontJob!
  await main.refreshJobs()
  precondition(main.frontJob?.state == .pending)
  main.control(.cancel, front.id)
  try await idle(main)
  precondition(canceled.value == front.number && main.back != nil && main.recovery.exists)
  quick.printJob()
  precondition(!quick.busy && quick.history.isEmpty)
  main.discardBack()
  quick.error = ""
  quick.printJob()
  try await idle(quick)
  precondition(sent == ["Office/front.pdf", "OFFICE/front.pdf"])
  precondition(main.history.count == 1 && main.history.first?.state == .canceled)
  precondition(quick.history.count == 1 && quick.history.first?.number == 2)
  print("PASS P2-1 队列按名称忽略大小写互斥，取消准备或明确放弃后释放，历史和控制独立")
}
