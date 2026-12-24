import Combine
import Foundation
import SwiftUI
import UniformTypeIdentifiers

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

// SwiftUI cancels the old task when the page key changes, but a cooperative
// render may still return (or throw) later. Only the newest request can
// publish, including repeated A -> B -> A flips and late cancel failures.
@MainActor final class LargePreviewLoad: ObservableObject {
  private enum Output {
    case ready(PreviewRequest.Key, Data)
    case failed(PreviewRequest.Key, String)
  }

  @Published private var output: Output?
  private var revision = 0

  func data(for key: PreviewRequest.Key?) -> Data? {
    guard let key, case let .ready(result, bytes) = output, result == key else { return nil }
    return bytes
  }

  func error(for key: PreviewRequest.Key?) -> String? {
    guard let key, case let .failed(result, message) = output, result == key else { return nil }
    return message
  }

  static func destination(_ input: String, count: Int) -> Int? {
    guard let face = Int(input.trimmingCharacters(in: .whitespacesAndNewlines)), (1...max(1, count)).contains(face), count > 0 else { return nil }
    return face - 1
  }

  func clear() {
    revision &+= 1
    output = nil
  }

  func load(
    _ request: PreviewRequest?, current: () -> PreviewRequest.Key?,
    render: (PreviewRequest) async throws -> Data
  ) async {
    let key = request?.key
    guard !Task.isCancelled, current() == key else { return }
    clear()
    let ticket = revision
    guard let request else { return }
    do {
      let bytes = try await render(request)
      guard !Task.isCancelled, revision == ticket, current() == key else { return }
      // A single generated side should stay within the cache budget. An unusually
      // expensive side must not be retained by both preview viewers on iPadOS.
      guard bytes.count <= 32 * 1024 * 1024 else {
        output = .failed(request.key, ui("该面的预览超出内存预算。请尝试更少的每面页数或导出 PDF 后在其他阅读器查看。", "This side exceeds the preview memory budget. Try fewer pages per side or export the PDF and view it in another reader."))
        return
      }
      output = .ready(request.key, bytes)
    } catch is CancellationError {
      // The next request (or a closed preview) owns the display.
    } catch {
      guard !Task.isCancelled, revision == ticket, current() == key else { return }
      output = .failed(request.key, error.localizedDescription)
    }
  }
}

@MainActor final class iPadModel: ObservableObject {
  enum Tab: Hashable {
    case studio, jobs, presets, settings
  }

  let context: WorkspaceContext
  let airPrint: AirPrintBackend
  private let diagnosticLog: AppLog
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
  @Published var pickingPrinter = false
  @Published private(set) var pickerIssue: AirPrintPickerResult? = nil

  var printerStatus: String {
    device.printer == nil ? ui("未选择打印机", "No printer selected") : device.deviceState.label
  }
  var printerGuidance: String? {
    switch pickerIssue {
    case .some(.unreachable):
      return ui("未能连接所选打印机。确认打印机已开机、与 iPad 位于同一局域网，再重试选择。", "Could not reach the selected printer. Turn it on, check the same local network, then select again.")
    case .some(.unavailable):
      return ui("系统选机面板暂不可用。关闭其他系统面板后重试选择。", "The system printer picker is unavailable. Close other system panels and select again.")
    case .some(.timedOut):
      return ui("选机等待超时。请重试，并等待系统选机列表显示。", "Printer selection timed out. Select again and wait for the system list.")
    default:
      if device.printer == nil {
        return ui("首次打印前请选择打印机；不连接也可导入、拼版和导出 PDF。", "Select a printer before printing. Import, layout and PDF export also work without one.")
      }
      if device.deviceState == .unreachable || device.deviceState == .unknown {
        return ui("确认打印机已开机且在同一局域网，在系统设置中检查 TankPrint 的本地网络权限，再点重试连接或更换打印机。", "Check power and the same local network. Check TankPrint’s Local Network permission in Settings, then reconnect or change printers.")
      }
      return nil
    }
  }
  var canReviewPrint: Bool {
    document.canPrint && !busy && !pickingPrinter && !device.refreshing && device.printer != nil
      && device.deviceState == .ready && !hasActiveRecovery
  }

  private var pendingReviewAction: PendingReviewAction?

  private var stagedExportURL: URL?
  private var pickerTask: Task<Void, Never>?
  private var reviewActionTask: Task<Void, Never>?
  private var fileWork: Task<Void, Never>?
  private var dropBatch: DocumentImporter.DropBatch?
  private var windowGeneration = 0

  // A disconnected window cannot present a late panel or submit a stale review.
  // Leave a handed-off print or a recoverable two-pass record alone.
  func windowDidClose() {
    windowGeneration += 1
    pendingReviewAction = nil
    reviewActionTask?.cancel()
    reviewActionTask = nil
    pickerTask?.cancel()
    pickerTask = nil
    if pickingPrinter { airPrint.resumeStatusReads() }
    pickingPrinter = false
    fileWork?.cancel()
    fileWork = nil
    cancelDrop()
    device.cancelRefresh()
    if let id = jobs.preparationID { jobs.cancelPreparation(id) }
    showPrintReview = false
    reviewSnapshot = nil
    showExporter = false
    cleanupStagedExport()
    localBusy = false
    note = ""
  }

  init(
    recovery: RecoveryStore = .live,
    driver: any AirPrintDriver,
    context: WorkspaceContext? = nil, diagnosticLog: AppLog = .shared,
    directPreparation: AirPrintPacket.DirectPreparation = .init()
  ) {
    self.diagnosticLog = diagnosticLog
    let context = context ?? WorkspaceContext()
    let airPrint = AirPrintBackend(defaults: context.settings.defaults, driver: driver, space: recovery.space,
      packetPreparation: directPreparation)
    let service = airPrint.makeQueueService()
    let activity = WindowActivity()
    let device = PrinterSession(
      service: service,
      initialQueue: airPrint.savedPrinter?.urlString ?? "",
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
      diagnosticLog.record(.launchWithPrinter)
    } else {
      diagnosticLog.record(.launchWithoutPrinter)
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
    guard let pending = jobs.back, let attempt = jobs.journal?.activeAttempt,
      let job = jobs.history.first(where: { $0.attemptID == attempt.id }),
      job.taskID == pending.taskID, !jobs.damagedRecovery, !jobs.backConflict,
      attempt.result == .intent || job.state == .processing || job.state == .submitted
    else { return nil }
    return job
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
    airPrint.suspendStatusReads()
    pickingPrinter = true
    pickerIssue = nil
    note = ""
    let generation = windowGeneration
    pickerTask = Task {
      defer { if generation == windowGeneration {
        airPrint.resumeStatusReads()
        pickingPrinter = false; pickerTask = nil
      } }
      let selection = await airPrint.driver.pickPrinter(current: airPrint.savedPrinter?.url)
      guard !Task.isCancelled, generation == windowGeneration else { return }
      switch selection {
      case .selected(let picked):
        airPrint.savePrinter(picked)
        device.select(picked.urlString)
        device.printers = [picked.asPrinter(reportedOffline: false)]
        let caps = AirPrintBackend.capabilities(supportsDuplex: picked.supportsDuplex)
        device.installCapabilities(caps)
        device.deviceState = .ready
        if !caps.duplexChoices.contains(document.o.duplex) {
          document.o.duplex = 1
        }
        note = ui("已锁定打印机：\(picked.name)", "Locked printer: \(picked.name)")
      case .cancelled:
        // Closing the system chooser is not a connection failure.
        break
      case .unreachable(let url):
        if let saved = airPrint.savedPrinter, saved.url == url {
          airPrint.markOffline(ifSelected: url)
          device.deviceState = .unreachable
          device.printers = [saved.asPrinter(reportedOffline: true)]
        }
        pickerIssue = selection
      case .unavailable, .timedOut:
        pickerIssue = selection
      }
    }
  }

  func refreshPrinter(automatic: Bool = false) {
    guard airPrint.savedPrinter != nil, !pickingPrinter, !device.refreshing else { return }
    if automatic && (busy || Date().timeIntervalSince(lastSceneRefresh) < 5) { return }
    pickerIssue = nil
    lastSceneRefresh = Date()
    diagnosticLog.record(.refreshStarted)
    device.refresh(
      automatic: automatic,
      seconds: 28,
      canAdjust: { [weak self] in self?.jobs.back == nil },
      didInspect: { [weak self] in
        guard let self, let saved = self.airPrint.savedPrinter, saved.urlString == self.device.queue else { return }
        self.device.printers = [saved.asPrinter(reportedOffline: self.device.deviceState == .unreachable)]
        self.diagnosticLog.record(.refreshFinished)
      },
      apply: { [weak self] profile in
        guard let self else { return }
        self.device.installCapabilities(profile)
        if !profile.duplexChoices.contains(self.document.o.duplex) {
          self.document.o.duplex = 1
        }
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
      padding: options.duplex == 0 ? .blank : document.padding,
      airPrintReverse: options.manual ? compensateAirPrintReverse : nil
    )
  }

  var reviewInputs: ReviewInputs {
    ReviewInputs(
      job: makeSubmission(),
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
  }

  private func current(_ snapshot: ReviewSnapshot) -> Bool {
    guard !hasActiveRecovery, !pickingPrinter, !device.refreshing, device.deviceState == .ready,
      snapshot.inputs == reviewInputs,
      snapshot.plan.revision == document.plan.revision else {
      activity.error = SubmissionBlock.changed.localizedDescription
      return false
    }
    return true
  }

  func openPrintReview() {
    guard canReviewPrint else { return }
    activity.error = ""
    errorMessage = nil
    reviewSnapshot = ReviewSnapshot(
      inputs: reviewInputs,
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
    reviewActionTask?.cancel()
    reviewActionTask = Task {
      // Let SwiftUI finish dismissing PrintReviewSheet before UIPrintInteractionController starts.
      do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
      switch action {
      case .directPrint(let snapshot):
        await confirmAndPrint(snapshot)
      case .systemSheet(let snapshot):
        await printViaSystemSheet(snapshot)
      }
    }
  }

  func printViaSystemSheet(_ snapshot: ReviewSnapshot) async {
    guard !busy, current(snapshot), !snapshot.plan.twoPass else { return }
    activity.error = ""
    activity.note = ""
    errorMessage = nil
    localBusy = true
    note = ui("正在准备系统打印面板…", "Preparing system print panel…")
    let generation = windowGeneration
    defer { if generation == windowGeneration { localBusy = false } }
    do {
      let packet = try await BackgroundPreparation.run { try AirPrintPacket.panel(snapshot) }
      try Task.checkCancellation()
      guard generation == windowGeneration else { return }
      note = ""
      guard current(snapshot) else { return }
      let completed = try await airPrint.driver.presentSystemPrintSheet(
        packet: packet, request: snapshot.inputs.job, attempt: snapshot.plan.task)
      guard generation == windowGeneration, !Task.isCancelled else { return }
      note = completed
        ? ui("已通过系统打印面板提交", "Submitted via system AirPrint panel")
        : ui("已关闭系统打印面板", "System AirPrint panel dismissed")
    } catch is CancellationError {
      if generation == windowGeneration { note = "" }
    } catch {
      guard generation == windowGeneration, !Task.isCancelled else { return }
      note = ""
      errorMessage = error.localizedDescription
    }
  }

  func confirmAndPrint(_ snapshot: ReviewSnapshot) async {
    guard !busy, jobs.back == nil, !jobs.damagedRecovery else { return }
    guard current(snapshot) else { return }
    let generation = windowGeneration
    localBusy = true
    defer { if generation == windowGeneration { localBusy = false } }
    let preflight: Preflight
    do {
      preflight = try await snapshot.airPrintPreflight()
      try Task.checkCancellation()
    } catch is CancellationError { return }
    catch {
      if generation == windowGeneration, !Task.isCancelled { activity.error = error.localizedDescription }
      return
    }
    guard generation == windowGeneration, current(snapshot),
      !activity.busy, jobs.back == nil, !jobs.damagedRecovery else { return }
    guard preflight.errors.isEmpty else {
      let msg = preflight.errors.first ?? ""
      diagnosticLog.record(.preflightBlocked)
      activity.error = msg
      return
    }
    activity.error = ""
    errorMessage = nil
    diagnosticLog.record(.printPrepared)
    jobs.prepare(snapshot.plan, snapshot.inputs.job, snapshot.docs)
    if snapshot.plan.twoPass {
      activeTab = .jobs
    }
  }

  func confirmAirPrintPassExited(_ job: TrackedJob) {
    recordOutput(job, complete: true)
  }

  func reportAirPrintPassInterrupted(_ job: TrackedJob) {
    recordOutput(job, complete: false)
  }

  private func recordOutput(_ job: TrackedJob, complete: Bool) {
    guard !busy, !jobs.checkingJobs,
      let latest = jobs.history.first(where: { $0.id == job.id }),
      latest.number == job.number, !latest.state.terminal,
      job.taskID == nil || activeConfirmationJob?.id == job.id
    else { return }
    let number = job.number == 0 ? airPrint.ledger.allocateNumber() : job.number
    if complete { airPrint.ledger.markCompleted(number) }
    else { airPrint.ledger.markInterrupted(number) }
    if job.number == 0 && !jobs.reconcileAirPrintIntent(job, localNumber: number) { return }
    activity.error = ""
    activity.note = ""
    localBusy = true
    Task {
      defer { localBusy = false }
      await jobs.refreshJobs(manual: true)
      guard job.taskID != nil, !jobs.backConflict, !jobs.damagedRecovery,
        jobs.back?.request.airPrintReverse != nil else { return }
      if complete, !jobs.continuing, job.pass == .first,
        jobs.backJobID == nil, jobs.frontJob?.state == .completed {
        showReloadGuide = true
      } else if !complete && jobs.continuationAction != .wait {
        showContinuationGuide = true
      }
    }
  }

  func continueSecondPass(task: UUID, manuallyVerified: Bool) {
    guard !busy, !jobs.continuing, let pending = jobs.back, pending.taskID == task,
      !jobs.damagedRecovery, !jobs.backConflict, !pending.paused,
      pending.request.airPrintReverse != nil, jobs.journal?.activeAttempt?.result != .intent,
      let front = jobs.frontJob, front.state.allowsBack, jobs.backJobID == nil
    else { return }
    if (jobs.uncertainBack || front.state == .unknown) && !manuallyVerified { return }
    activity.error = ""
    errorMessage = nil
    jobs.submitBack()
  }

  func proceedContinuation(_ decision: PrintJobManager.Decision, from record: RecoveryStore.Record) {
    guard record.request.airPrintReverse != nil else { return }
    jobs.proceed(decision, from: record)
  }

  func retryJob(_ id: UUID) {
    guard !busy, let job = jobs.history.first(where: { $0.id == id }),
      job.retry != nil, jobs.back?.request.airPrintReverse != nil
    else { return }
    activity.error = ""
    errorMessage = nil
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
    let generation = windowGeneration
    fileWork = Task {
      defer { if generation == windowGeneration { localBusy = false; fileWork = nil } }
      let worker = Task.detached(priority: .userInitiated) { DocumentImporter.importURLs(urls) }
      let outcome = await withTaskCancellationHandler {
        await worker.value
      } onCancel: { worker.cancel() }
      guard generation == windowGeneration, !Task.isCancelled else {
        for source in outcome.sources { DocumentImporter.removeLocalCopy(for: source) }
        return
      }
      finishImport(outcome)
    }
  }

  private func finishImport(_ outcome: DocumentImporter.Outcome) {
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

  func handleDrop(providers: [NSItemProvider]) -> Bool {
    guard !busy else { return false }
    let accepted = providers.filter { provider in
      DocumentImporter.dropTypes.contains { provider.hasItemConformingToTypeIdentifier($0.identifier) }
    }
    guard !accepted.isEmpty else { return false }
    localBusy = true
    note = ui("正在导入文件…", "Importing files…")
    let generation = windowGeneration
    dropBatch = DocumentImporter.loadDrop(accepted) { [weak self] outcome in
      guard let self, self.windowGeneration == generation else {
        for source in outcome.sources { DocumentImporter.removeLocalCopy(for: source) }
        return
      }
      self.dropBatch = nil
      self.finishImport(outcome)
    }
    return true
  }

  func cancelDrop() {
    guard let batch = dropBatch else { return }
    dropBatch = nil
    batch.cancel()
    localBusy = false
    note = ""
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
    let next = AirPrintBackend.draft(settings,
      supportsDuplex: device.capabilities.duplexChoices.contains(4))
    let adjusted = settings.duplex != next.duplex || settings.selectedPaper != next.selectedPaper
      || settings.feed != nil || settings.dpi != nil || settings.resolution != 0
      || settings.mediaType?.isEmpty == false || settings.medium != 0
      || settings.optimize != next.optimize || settings.intent != next.intent
      || settings.color != next.color || settings.quality != next.quality
    device.adjustment = adjusted
      ? tr("Some settings were adjusted for this printer. Review before printing.") : ""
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
    let generation = windowGeneration
    fileWork = Task {
      var published = false
      defer {
        if !published { try? FileManager.default.removeItem(at: destination) }
        if generation == windowGeneration { localBusy = false; fileWork = nil; note = "" }
      }
      do {
        try await BackgroundPreparation.run { try Renderer.write(docs, faces, options, to: destination) }
        try Task.checkCancellation()
        guard generation == windowGeneration else { return }
        stagedExportURL = destination
        exportedPDF = ExportedPDF(fileURL: destination)
        showExporter = true
        published = true
      } catch is CancellationError {} catch {
        if generation == windowGeneration { errorMessage = error.localizedDescription }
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
      let data = try context.settings.presetBackup(formatting: [.prettyPrinted, .sortedKeys])
      presetExportDoc = JSONDocument(data: data)
      showPresetExporter = true
    } catch {
      errorMessage = error.localizedDescription
    }
  }

  func diagnosticCopy() -> DiagnosticCopy {
    .summary(.iPadOS, selected: airPrint.savedPrinter != nil, state: device.deviceState,
             options: document.o, copies: document.copies, events: diagnosticLog.counts())
  }

  func clearDiagnosticLog() {
    do {
      try diagnosticLog.clear()
      note = ui("诊断日志已清空", "Diagnostic log cleared")
    } catch {
      errorMessage = ui("无法清理旧的本地日志；脱敏副本仍不会包含这些日志。", "Could not clear the old local log. Redacted copies still exclude it.")
    }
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
