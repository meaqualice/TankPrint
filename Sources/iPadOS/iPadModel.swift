import Combine
import Foundation
import SwiftUI
import UniformTypeIdentifiers

func ui(_ zh: String, _ en: String) -> String {
  AppLanguage.isEnglish ? en : zh
}

struct ExportedPDF: FileDocument {
  static var readableContentTypes: [UTType] { [.pdf] }
  let fileURL: URL

  init(fileURL: URL) {
    self.fileURL = fileURL
  }

  init(configuration: ReadConfiguration) throws {
    throw CocoaError(.fileReadUnsupportedScheme)
  }

  func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
    try FileWrapper(url: fileURL, options: .immediate)
  }
}

struct JSONDocument: FileDocument {
  static var readableContentTypes: [UTType] { [.json] }
  let data: Data

  init(data: Data) {
    self.data = data
  }

  init(configuration: ReadConfiguration) throws {
    guard let data = configuration.file.regularFileContents else {
      throw CocoaError(.fileReadCorruptFile)
    }
    self.data = data
  }

  func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
    FileWrapper(regularFileWithContents: data)
  }
}

@MainActor final class iPadModel: ObservableObject {
  enum Tab: Hashable {
    case studio, jobs, presets, settings
  }

  let context: WorkspaceContext
  let airPrint: AirPrintBackend
  let device: PrinterSession
  let document: DocumentSession
  let jobs: PrintJobManager
  private let activity: WindowActivity
  private var observations = Set<AnyCancellable>()

  @Published var activeTab: Tab = .studio
  @Published private var localBusy = false
  @Published var note = ""
  @Published var errorMessage: String?
  @Published var wordGuideFiles: [String] = []
  @Published var showWordGuide = false
  @Published var importFailureMessage: String?
  @Published var showImportFailure = false
  @Published var showImporter = false
  @Published var showExporter = false
  @Published var exportedPDF: ExportedPDF?
  @Published var exportFilename = "TankPrint.pdf"
  @Published var showPresetExporter = false
  @Published var presetExportDoc: JSONDocument?
  @Published var showPresetImporter = false
  @Published var showLargePreview = false
  @Published var isDropTargeted = false

  enum PendingReviewAction {
    case directPrint(ReviewSnapshot)
    case systemSheet(ReviewSnapshot)
  }

  @Published var reviewSnapshot: ReviewSnapshot?
  @Published var showPrintReview = false
  @Published var showReloadGuide = false
  @Published var showContinuationGuide = false
  @Published var showLogExporter = false
  @Published var logExportDoc: TextLogDocument?
  @Published var pickingPrinter = false

  private var pendingReviewAction: PendingReviewAction?

  private var stagedExportURL: URL?

  init(
    recovery: RecoveryStore = .live,
    driver: any AirPrintDriver = LiveAirPrintDriver(),
    context: WorkspaceContext? = nil
  ) {
    let context = context ?? WorkspaceContext()
    let airPrint = AirPrintBackend(defaults: context.settings.defaults, driver: driver)
    let service = airPrint.makeQueueService()
    let activity = WindowActivity()
    let device = PrinterSession(
      service: service,
      initialQueue: airPrint.savedPrinter?.urlString,
      defaults: context.settings.defaults
    )
    let document = DocumentSession(settings: context.settings, selectedQueue: { device.queue })
    let jobs = PrintJobManager(
      recovery: recovery,
      service: service,
      reservations: context.reservations,
      activity: activity
    )

    self.context = context
    self.airPrint = airPrint
    self.activity = activity
    self.device = device
    self.document = document
    self.jobs = jobs
    context.register(document)

    if let saved = airPrint.savedPrinter {
      device.printers = [saved.asPrinter(reportedOffline: false)]
      device.installCapabilities(AirPrintBackend.capabilities(supportsDuplex: saved.supportsDuplex))
      device.deviceState = .unknown
      AppLog.info("App", "launch restored printer=\(saved.name) duplex=\(saved.supportsDuplex)")
    } else {
      AppLog.info("App", "launch no saved printer")
    }

    for publisher in [
      context.settings.objectWillChange,
      activity.objectWillChange,
      device.objectWillChange,
      document.objectWillChange,
      jobs.objectWillChange,
    ] {
      publisher.sink { [weak self] in self?.objectWillChange.send() }
        .store(in: &observations)
    }

    context.settings.$language.dropFirst().sink { [weak self] _ in
      self?.note = ""
      self?.objectWillChange.send()
    }.store(in: &observations)

    if let defaultPreset = context.settings.presets.first(where: {
      $0.name == context.settings.defaultName
    }) {
      applyPreset(defaultPreset.settings)
    } else {
      document.o.quality = 1
    }

    if let saved = jobs.journal {
      airPrint.setActiveSubmission(saved.request)
    }
    if jobs.back != nil || jobs.damagedRecovery {
      activeTab = .jobs
      if jobs.back != nil {
        Task { await jobs.refreshJobs(manual: true) }
      }
    }
    if airPrint.savedPrinter != nil {
      refreshPrinter(automatic: true)
    }
  }

  private var lastSceneRefresh = Date.distantPast

  var busy: Bool {
    localBusy || activity.busy
  }

  var displayNote: String {
    activity.note.isEmpty ? note : activity.note
  }

  var errorText: String {
    if !activity.error.isEmpty { return activity.error }
    return errorMessage ?? ""
  }

  var hasActiveRecovery: Bool {
    jobs.back != nil || jobs.damagedRecovery
  }

  var activeConfirmationJob: TrackedJob? {
    guard let pending = jobs.back else { return nil }
    if jobs.continuing, let attemptID = jobs.journal?.activeAttempt?.id,
      let job = jobs.history.first(where: { $0.attemptID == attemptID })
    {
      if job.state == .processing || job.state == .submitted || jobs.uncertainBack {
        return job
      }
      return nil
    }
    if let backJob = jobs.backJob, backJob.taskID == pending.taskID,
      backJob.state == .processing || backJob.state == .submitted || jobs.uncertainBack
    {
      return backJob
    }
    if let front = jobs.frontJob, front.taskID == pending.taskID,
      front.state == .processing || front.state == .submitted || (jobs.uncertainBack && jobs.backJobID == nil)
    {
      return front
    }
    return nil
  }

  var language: AppLanguage {
    get { context.settings.language }
    set { context.settings.language = newValue }
  }

  var presets: [Preset] {
    get { context.settings.presets }
    set { context.settings.presets = newValue }
  }

  var defaultName: String {
    get { context.settings.defaultName }
    set { context.settings.defaultName = newValue }
  }

  var corrections: FeedProfile {
    get { context.settings.calibrations[device.queue] ?? FeedProfile() }
    set {
      guard !device.queue.isEmpty else { return }
      context.settings.saveCalibration(newValue, for: device.queue)
    }
  }

  var padding: BlankPolicy {
    get { document.padding }
    set {
      guard !device.queue.isEmpty else { return }
      context.settings.setPadding(newValue, for: device.queue)
    }
  }

  var compensateAirPrintReverse: Bool {
    get {
      guard !device.queue.isEmpty else { return true }
      return airPrint.compensateFaceUpReverse(for: device.queue)
    }
    set {
      guard !device.queue.isEmpty else { return }
      airPrint.setCompensateFaceUpReverse(newValue, for: device.queue)
      objectWillChange.send()
    }
  }

  func resetDuplexPreferences() {
    guard !device.queue.isEmpty else { return }
    context.settings.saveCalibration(FeedProfile(), for: device.queue)
    context.settings.setPadding(.blank, for: device.queue)
    airPrint.setCompensateFaceUpReverse(true, for: device.queue)
    objectWillChange.send()
  }

  var paperChoices: [Paper] {
    AirPrintBackend.standardPapers
  }

  // MARK: - AirPrint Printer Management

  func pickPrinter() {
    guard !busy && !pickingPrinter else { return }
    device.cancelRefresh()
    pickingPrinter = true
    device.deviceState = .checking
    note = ui("正在连接打印机…", "Connecting to printer…")
    Task {
      defer { pickingPrinter = false }
      guard let picked = await airPrint.driver.pickPrinter(current: airPrint.savedPrinter?.url) else {
        device.deviceState = airPrint.savedPrinter == nil ? .unknown : .unreachable
        note = ""
        return
      }
      airPrint.savePrinter(picked)
      device.select(picked.urlString)
      device.printers = [picked.asPrinter(reportedOffline: false)]
      let caps = AirPrintBackend.capabilities(supportsDuplex: picked.supportsDuplex)
      device.installCapabilities(caps)
      device.deviceState = .ready
      if !caps.duplexChoices.contains(document.o.duplex) {
        document.o.duplex = document.o.booklet || document.o.manual ? 1 : 0
      }
      note = ui("已锁定打印机：\(picked.name)", "Locked printer: \(picked.name)")
    }
  }

  func refreshPrinter(automatic: Bool = false) {
    guard airPrint.savedPrinter != nil else { return }
    if automatic && Date().timeIntervalSince(lastSceneRefresh) < 5 {
      return
    }
    lastSceneRefresh = Date()
    AppLog.info("Printer", "refresh start automatic=\(automatic)")
    device.refresh(
      automatic: automatic,
      seconds: 28,
      canAdjust: { [weak self] in self?.jobs.back == nil },
      apply: { [weak self] profile in
        guard let self else { return }
        self.device.installCapabilities(profile)
        if !profile.duplexChoices.contains(self.document.o.duplex) {
          self.document.o.duplex = self.document.o.booklet || self.document.o.manual ? 1 : 0
        }
        AppLog.info("Printer", "refresh done state=\(self.device.deviceState.label)")
      }
    )
  }

  func handleSceneActive() {
    if airPrint.savedPrinter != nil {
      refreshPrinter(automatic: true)
    }
    if jobs.back != nil && !jobs.checkingJobs && !busy {
      Task { await jobs.refreshJobs(manual: true) }
    }
  }

  // MARK: - Review & Printing

  func makeSubmission() -> Submission {
    let options = document.o
    return Submission(
      queue: device.queue,
      options: options,
      copies: document.copies,
      profile: device.capabilities,
      feedProfile: options.manual ? document.calibration : nil,
      identity: device.printer?.identity,
      padding: options.duplex == 0 ? .blank : document.padding
    )
  }

  func openPrintReview() {
    guard document.canPrint, !busy, jobs.back == nil, !jobs.damagedRecovery else { return }
    activity.error = ""
    errorMessage = nil
    let submission = makeSubmission()
    let inputs = ReviewInputs(
      job: submission,
      documents: document.docs.map(\.id),
      counts: document.counts,
      mode: document.pageMode,
      range: document.rangeText,
      current: document.only ? document.index : nil,
      printer: device.printer,
      revision: device.printerRevision,
      state: device.deviceState,
      adjustment: device.adjustment,
      rangeError: document.rangeError,
      checking: device.readingCapabilities,
      language: language.code
    )
    reviewSnapshot = ReviewSnapshot(
      inputs: inputs,
      docs: document.docs,
      plan: document.plan.frozen()
    )
    showPrintReview = true
  }

  func queuePrintAfterReviewDismiss(_ snapshot: ReviewSnapshot) {
    pendingReviewAction = .directPrint(snapshot)
  }

  func queueSystemSheetAfterReviewDismiss(_ snapshot: ReviewSnapshot) {
    pendingReviewAction = .systemSheet(snapshot)
  }

  func runPendingReviewAction() {
    guard let action = pendingReviewAction else { return }
    pendingReviewAction = nil
    Task {
      // Let SwiftUI finish dismissing PrintReviewSheet before UIPrintInteractionController starts.
      try? await Task.sleep(nanoseconds: 150_000_000)
      switch action {
      case .directPrint(let snapshot):
        confirmAndPrint(snapshot)
      case .systemSheet(let snapshot):
        await printViaSystemSheet(snapshot)
      }
    }
  }

  func printViaSystemSheet(_ snapshot: ReviewSnapshot) async {
    guard !busy else { return }
    let preflight = snapshot.check()
    guard preflight.errors.isEmpty else {
      let msg = preflight.errors.first ?? ""
      AppLog.error("Print", "systemSheet blocked by preflight: \(msg)")
      activity.error = msg
      return
    }
    guard let liveDriver = airPrint.driver as? LiveAirPrintDriver else {
      errorMessage = ui("当前驱动不支持系统打印面板。", "System print panel is unavailable for this driver.")
      return
    }
    activity.error = ""
    errorMessage = nil
    localBusy = true
    note = ui("正在准备系统打印面板…", "Preparing system print panel…")

    let plan = snapshot.plan.frozen()
    let docs = snapshot.docs
    let options = plan.options
    let faces = plan.twoPass ? Array(plan.first) : plan.faces
    let tempURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("TankPrintSheet-\(UUID().uuidString).pdf")

    defer {
      localBusy = false
      try? FileManager.default.removeItem(at: tempURL)
    }

    do {
      try await Task.detached(priority: .userInitiated) {
        try Renderer.write(docs, faces, options, to: tempURL)
      }.value
      note = ""
      let reversePages = snapshot.inputs.job.options.manual && compensateAirPrintReverse
      let completed = try await liveDriver.presentSystemPrintSheet(
        file: tempURL, request: snapshot.inputs.job, attempt: UUID(), reversePages: reversePages)
      note = completed
        ? ui("已通过系统打印面板提交", "Submitted via system AirPrint panel")
        : ui("已关闭系统打印面板", "System AirPrint panel dismissed")
    } catch {
      note = ""
      errorMessage = error.localizedDescription
    }
  }

  func confirmAndPrint(_ snapshot: ReviewSnapshot) {
    guard !busy, jobs.back == nil, !jobs.damagedRecovery else { return }
    let preflight = snapshot.check()
    guard preflight.errors.isEmpty else {
      let msg = preflight.errors.first ?? ""
      AppLog.error("Print", "confirmAndPrint blocked by preflight: \(msg)")
      activity.error = msg
      return
    }
    activity.error = ""
    errorMessage = nil
    AppLog.info("Print", "confirmAndPrint sheets=\(snapshot.plan.sheets) twoPass=\(snapshot.plan.twoPass) copies=\(snapshot.plan.copies)")
    airPrint.setActiveSubmission(snapshot.inputs.job)
    jobs.prepare(snapshot.plan.frozen(), snapshot.inputs.job, snapshot.docs)
    if snapshot.plan.twoPass {
      activeTab = .jobs
    }
  }

  func confirmAirPrintPassExited(_ job: TrackedJob) {
    guard !busy, !jobs.checkingJobs, job.number > 0 else { return }
    airPrint.ledger.markCompleted(job.number)
    localBusy = true
    Task {
      defer { localBusy = false }
      await jobs.refreshJobs(manual: true)
      if !jobs.continuing, !jobs.backConflict, !jobs.damagedRecovery,
        job.pass == .first, jobs.backJobID == nil, jobs.frontJob?.state == .completed
      {
        showReloadGuide = true
      }
    }
  }

  func reportAirPrintPassInterrupted(_ job: TrackedJob) {
    guard !busy, !jobs.checkingJobs, job.number > 0 else { return }
    airPrint.ledger.markInterrupted(job.number)
    localBusy = true
    Task {
      defer { localBusy = false }
      await jobs.refreshJobs(manual: true)
      if !jobs.backConflict, !jobs.damagedRecovery, jobs.continuationAction != .wait {
        showContinuationGuide = true
      }
    }
  }

  func continueSecondPass(task: UUID, manuallyVerified: Bool) {
    guard !busy, !jobs.continuing, let pending = jobs.back, pending.taskID == task,
      !jobs.damagedRecovery, !jobs.backConflict, !pending.paused,
      let front = jobs.frontJob, front.state.allowsBack, jobs.backJobID == nil
    else { return }
    if (jobs.uncertainBack || front.state == .unknown) && !manuallyVerified { return }
    activity.error = ""
    errorMessage = nil
    airPrint.setActiveSubmission(pending.request)
    jobs.submitBack()
  }

  func proceedContinuation(_ decision: PrintJobManager.Decision, from record: RecoveryStore.Record) {
    airPrint.setActiveSubmission(record.request)
    jobs.proceed(decision, from: record)
  }

  func retryJob(_ id: UUID) {
    guard !busy, let job = jobs.history.first(where: { $0.id == id }),
      let retry = job.retry
    else { return }
    activity.error = ""
    errorMessage = nil
    airPrint.setActiveSubmission(retry.request)
    jobs.retry(id)
  }

  func discardRecovery() {
    showReloadGuide = false
    showContinuationGuide = false
    jobs.discardBack()
  }

  // MARK: - Document Importing

  func importFiles(_ urls: [URL]) {
    guard !urls.isEmpty, !busy else { return }
    localBusy = true
    note = ui("正在导入文件…", "Importing files…")
    Task {
      let outcome = await Task.detached(priority: .userInitiated) {
        DocumentImporter.importURLs(urls)
      }.value
      localBusy = false
      if !outcome.sources.isEmpty {
        document.accept(outcome.sources, external: false, independent: true, queue: "")
        activeTab = .studio
        note = ui("已导入 \(outcome.sources.count) 个文件", "Imported \(outcome.sources.count) file(s)")
      } else {
        note = ""
      }
      if !outcome.wordFiles.isEmpty {
        wordGuideFiles = outcome.wordFiles
        showWordGuide = true
      }
      if !outcome.failures.isEmpty {
        importFailureMessage = outcome.failures.joined(separator: "\n")
        showImportFailure = true
      }
    }
  }

  func handleDrop(providers: [NSItemProvider]) -> Bool {
    guard !providers.isEmpty else { return false }
    var matched = false
    let group = DispatchGroup()
    let lock = NSLock()
    var urls: [URL] = []
    var sources: [Source] = []
    var failures: [String] = []

    for provider in providers {
      if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
        matched = true
        group.enter()
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, err in
          defer { group.leave() }
          if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
            lock.withLock { urls.append(url) }
          } else if let url = item as? URL {
            lock.withLock { urls.append(url) }
          } else if let err {
            lock.withLock { failures.append(err.localizedDescription) }
          }
        }
      } else if provider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier) {
        matched = true
        group.enter()
        let name = provider.suggestedName ?? "DroppedPDF"
        provider.loadDataRepresentation(forTypeIdentifier: UTType.pdf.identifier) { data, err in
          defer { group.leave() }
          if let data {
            do {
              let source = try DocumentImporter.importData(data, suggestedName: name, ext: "pdf")
              lock.withLock { sources.append(source) }
            } catch {
              lock.withLock { failures.append("\(name): \(error.localizedDescription)") }
            }
          } else if let err {
            lock.withLock { failures.append(err.localizedDescription) }
          }
        }
      } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
        matched = true
        group.enter()
        let name = provider.suggestedName ?? "DroppedImage"
        let utType = provider.registeredContentTypes.first { $0.conforms(to: .image) } ?? .png
        let ext = utType.preferredFilenameExtension ?? "png"
        provider.loadDataRepresentation(forTypeIdentifier: utType.identifier) { data, err in
          defer { group.leave() }
          if let data {
            do {
              let source = try DocumentImporter.importData(data, suggestedName: name, ext: ext)
              lock.withLock { sources.append(source) }
            } catch {
              lock.withLock { failures.append("\(name): \(error.localizedDescription)") }
            }
          } else if let err {
            lock.withLock { failures.append(err.localizedDescription) }
          }
        }
      }
    }

    guard matched else { return false }
    group.notify(queue: .main) { [weak self] in
      guard let self else { return }
      if !sources.isEmpty {
        self.document.accept(sources, external: false, independent: true, queue: "")
        self.activeTab = .studio
        self.note = ui("已导入 \(sources.count) 个文件", "Imported \(sources.count) file(s)")
      }
      if !urls.isEmpty {
        self.importFiles(urls)
      }
      if !failures.isEmpty {
        self.importFailureMessage = failures.joined(separator: "\n")
        self.showImportFailure = true
      }
    }
    return true
  }

  func removeSources(at offsets: IndexSet) {
    let removed = offsets.compactMap { document.docs.indices.contains($0) ? document.docs[$0] : nil }
    document.editQueue { list in
      for index in offsets.sorted(by: >) where list.indices.contains(index) {
        list.remove(at: index)
      }
    }
    for source in removed {
      DocumentImporter.removeLocalCopy(for: source)
    }
  }

  func moveSources(from source: IndexSet, to destination: Int) {
    document.editQueue { list in
      list.move(fromOffsets: source, toOffset: destination)
    }
  }

  func clearDocuments() {
    let previous = document.docs
    document.editQueue { $0.removeAll() }
    for source in previous {
      DocumentImporter.removeLocalCopy(for: source)
    }
    note = ""
  }

  func changeMode(_ mode: Layout.Mode) {
    var next = document.o
    let autoShort = device.capabilities.duplexChoices.contains(4)
    next.setMode(mode, autoShort: autoShort)
    if !device.capabilities.duplexChoices.contains(next.duplex) {
      next.duplex = next.booklet || next.manual ? 1 : 0
    }
    document.o = next
  }

  func applyPreset(_ settings: Options) {
    var next = settings
    if !device.capabilities.duplexChoices.contains(next.duplex) {
      next.duplex = next.booklet || next.manual ? 1 : 0
    }
    document.o = next
  }

  func usePreset(_ item: Preset) {
    guard let index = presets.firstIndex(where: { $0.name == item.name }) else { return }
    applyPreset(item.settings)
    presets[index].lastUsed = Date()
    activeTab = .studio
  }

  func duplicatePreset(_ item: Preset) {
    var copy = item
    var n = 1
    repeat {
      copy.name = tr("%@ copy %@", item.displayName, n)
      n += 1
    } while presets.contains { $0.name == copy.name || $0.displayName == copy.name }
    copy.lastUsed = nil
    do {
      try context.settings.storePreset(copy)
    } catch {
      errorMessage = error.localizedDescription
    }
  }

  func loadTestChart(calibration: Bool) {
    guard !busy else { return }
    do {
      let chart = try TestCharts.make(calibration: calibration)
      document.accept([chart], external: false, independent: true, queue: "")
      activeTab = .studio
      note = calibration
        ? ui("已生成四页方向测试稿", "Generated 4-page orientation chart")
        : ui("已生成灰阶与细线测试稿", "Generated grayscale test chart")
    } catch {
      errorMessage = error.localizedDescription
    }
  }

  // MARK: - PDF & Preset Export

  func preparePDFExport() {
    guard document.canPrint, !busy else { return }
    let plan = document.plan
    let docs = document.docs
    let options = document.o
    let faces = plan.faces
    guard !faces.isEmpty else { return }

    cleanupStagedExport()
    let stem: String
    if let first = docs.first {
      let base = URL(fileURLWithPath: first.name).deletingPathExtension().lastPathComponent
      stem = base.isEmpty ? "TankPrint" : base
    } else {
      stem = "TankPrint"
    }
    exportFilename = "\(stem)-imposed.pdf"
    let destination = FileManager.default.temporaryDirectory
      .appendingPathComponent("TankPrintExport-\(UUID().uuidString).pdf")

    localBusy = true
    note = ui("正在生成导出 PDF…", "Generating export PDF…")
    Task {
      defer { localBusy = false }
      do {
        try await Task.detached(priority: .userInitiated) {
          try Renderer.write(docs, faces, options, to: destination)
        }.value
        stagedExportURL = destination
        exportedPDF = ExportedPDF(fileURL: destination)
        showExporter = true
        note = ""
      } catch {
        try? FileManager.default.removeItem(at: destination)
        errorMessage = error.localizedDescription
        note = ""
      }
    }
  }

  func finishPDFExport(_ result: Result<URL, Error>) {
    defer { cleanupStagedExport() }
    switch result {
    case .success:
      note = ui("PDF 已导出", "PDF exported")
    case .failure(let error):
      if (error as? CocoaError)?.code != .userCancelled {
        errorMessage = error.localizedDescription
      }
    }
  }

  private func cleanupStagedExport() {
    if let stagedExportURL {
      try? FileManager.default.removeItem(at: stagedExportURL)
      self.stagedExportURL = nil
    }
    exportedPDF = nil
  }

  func preparePresetExport() {
    do {
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
      let data = try encoder.encode(presets)
      presetExportDoc = JSONDocument(data: data)
      showPresetExporter = true
    } catch {
      errorMessage = error.localizedDescription
    }
  }

  func prepareDiagnosticLogExport() {
    let disk: String
    do {
      let bytes = try Platform.availableDiskCapacity(at: FileManager.default.temporaryDirectory)
      disk = bytes.map { "\($0 / (1024 * 1024)) MiB" } ?? "nil"
    } catch {
      disk = "error: \(error.localizedDescription)"
    }
    let header = [
      "TankPrint iPadOS Diagnostics \(Updates.installed)",
      "Printer: \(airPrint.savedPrinter?.name ?? "none")",
      "State: \(device.deviceState.label)",
      "DiskAvailable(tmp): \(disk)",
      "---",
      "",
    ].joined(separator: "\n")
    logExportDoc = TextLogDocument(text: header + AppLog.readAll())
    showLogExporter = true
  }

  func clearDiagnosticLog() {
    AppLog.clear()
    note = ui("诊断日志已清空", "Diagnostic log cleared")
  }

  func importPresets(from url: URL) {
    let scoped = url.startAccessingSecurityScopedResource()
    defer {
      if scoped { url.stopAccessingSecurityScopedResource() }
    }
    do {
      let data = try Data(contentsOf: url)
      try context.settings.importPresets(data)
      note = ui("预设已导入", "Presets imported")
    } catch {
      errorMessage = error.localizedDescription
    }
  }
}
