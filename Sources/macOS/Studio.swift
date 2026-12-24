import Combine
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

// SwiftUI facade. Owns the window lifecycle and translates UI intents into
// document edits, device changes or immutable submissions to the job manager.
@MainActor final class Studio: ObservableObject {
  weak var sceneWindow: NSWindow?
  var independent = false
  var pendingImports = [[URL]]()
  let context: WorkspaceContext
  let document: DocumentSession
  let device: PrinterSession
  let jobs: PrintJobManager
  private let activity = WindowActivity()
  private var observations = Set<AnyCancellable>()
  typealias ImportBatch = DocumentSession.ImportBatch

  convenience init(
    recovery: RecoveryStore = .live, initialQueue: String? = nil,
    context: WorkspaceContext? = nil,
    readJobs: @escaping @Sendable ([TrackedJob]) -> QueueSnapshot = { QueueSnapshot.read($0) },
    send: ((Submission, URL) throws -> Int32)? = nil,
    transport: PrintTransport = .live,
    control: @escaping (JobAction, TrackedJob) throws -> Void = { try $0.run($1) }
  ) {
    self.init(
      recovery: recovery, initialQueue: initialQueue, context: context ?? WorkspaceContext(),
      service: QueueService(readJobs: readJobs, send: send, transport: transport, control: control))
  }

  init(
    recovery: RecoveryStore, initialQueue: String? = nil, context: WorkspaceContext,
    service: QueueService
  ) {
    self.context = context
    let settings = context.settings
    let device = PrinterSession(
      service: service, initialQueue: initialQueue, defaults: settings.defaults)
    self.device = device
    document = DocumentSession(settings: settings, selectedQueue: { device.queue })
    jobs = PrintJobManager(
      recovery: recovery, service: service, reservations: context.reservations,
      activity: activity)
    context.register(document)
    for changes in [
      settings.objectWillChange, activity.objectWillChange, device.objectWillChange,
      document.objectWillChange, jobs.objectWillChange, context.updates.objectWillChange,
    ] {
      changes.sink { [weak self] in self?.objectWillChange.send() }.store(in: &observations)
    }
    settings.$language.dropFirst().sink { [weak self] _ in self?.note = "" }.store(
      in: &observations)
    o = reviewedMode(visiblePresets.first { $0.name == defaultName }?.settings ?? Options())
  }

  // Keep existing bindings stable without mirroring published state.
  var language: AppLanguage {
    get { context.settings.language }
    set { context.settings.language = newValue }
  }
  var engine: DocumentEngine {
    get { context.settings.engine }
    set { context.settings.engine = newValue }
  }
  var presets: [Preset] {
    get { context.settings.presets }
    set { context.settings.presets = newValue }
  }
  var defaultName: String {
    get { context.settings.defaultName }
    set { context.settings.defaultName = newValue }
  }
  var busy: Bool {
    get { activity.busy }
    set { activity.busy = newValue }
  }
  var note: String {
    get { activity.note }
    set { activity.note = newValue }
  }
  var error: String {
    get { activity.error }
    set { activity.error = newValue }
  }
  var printers: [Printer] {
    get { device.printers }
    set { device.printers = newValue }
  }
  var deviceState: DeviceState {
    get { device.deviceState }
    set { device.deviceState = newValue }
  }
  var adjustment: String {
    get {
      guard legacyMode && o.manual else { return device.adjustment }
      return [
        device.adjustment, tr("This preset used manual short edge. Review direction and rotation."),
      ]
      .filter { !$0.isEmpty }.joined(separator: " ")
    }
    set { device.adjustment = newValue }
  }
  var queue: String { device.queue }
  var printer: Printer? { device.printer }
  var printerTitle: String { device.printerTitle }
  var capabilities: PrinterCapabilities { device.capabilities }
  var refreshing: Bool { device.refreshing }
  var readingCapabilities: Bool { device.readingCapabilities }
  var docs: [Source] {
    get { document.docs }
    set { document.docs = newValue }
  }
  var o: Options {
    get { document.o }
    set {
      document.o = newValue
      if copies > copyLimit {
        copies = copyLimit
        adjustment = tr("Some settings were adjusted for this printer. Review before printing.")
      }
    }
  }
  var index: Int {
    get { document.index }
    set { document.index = newValue }
  }
  var copies: Int {
    get { document.copies }
    set { document.copies = newValue }
  }
  var tab: Int {
    get { document.tab }
    set { document.tab = newValue }
  }
  var quick: Bool {
    get { document.quick }
    set { document.quick = newValue }
  }
  var advanced: Bool {
    get { document.advanced }
    set { document.advanced = newValue }
  }
  var pageMode: PageMode {
    get { document.pageMode }
    set { document.pageMode = newValue }
  }
  var rangeText: String {
    get { document.rangeText }
    set { document.rangeText = newValue }
  }
  var boundary: Bool {
    get { document.boundary }
    set { document.boundary = newValue }
  }
  var zoom: Double {
    get { document.zoom }
    set { document.zoom = newValue }
  }
  var thumbnails: Bool {
    get { document.thumbnails }
    set { document.thumbnails = newValue }
  }
  var showLargePreview: Bool {
    get { document.showLargePreview }
    set { document.showLargePreview = newValue }
  }
  var importReview: ImportBatch? {
    get { document.importReview }
    set { document.importReview = newValue }
  }
  var calibration: FeedProfile? { document.calibration }
  var counts: [Int] { document.counts }
  var faces: [Face] { document.faces }
  var focus: Face? { document.focus }
  var plan: DuplexPlanner { document.plan }
  var only: Bool { document.only }
  var total: Int { document.total }
  var rangeError: String? { document.rangeError }
  var chosen: IndexSet? { document.chosen }
  var canPrint: Bool { document.canPrint }
  var isBack: Bool { document.isBack }
  var summary: String { document.summary }
  var previewCache: PreviewCache { document.previewCache }
  var hasDraft: Bool { document.hasDraft }
  var selectionAnchor: Int? { document.selectionAnchor }
  var planBuilds: Int { document.planBuilds }
  var focusedPages: IndexSet { document.focusedPages }
  var includedPages: IndexSet { document.includedPages }
  var recovery: RecoveryStore { jobs.recovery }
  var history: [TrackedJob] { jobs.history }
  var back: PendingBack? { jobs.back }
  var frontJob: TrackedJob? { jobs.frontJob }
  var backJob: TrackedJob? { jobs.backJob }
  var backJobID: UUID? { jobs.backJobID }
  var backConflict: Bool { jobs.backConflict }
  var damagedRecovery: Bool { jobs.damagedRecovery }
  var uncertainBack: Bool { jobs.uncertainBack }
  var progress: Double { jobs.progress }

  func saveCalibration(_ profile: FeedProfile, for id: String) {
    context.settings.saveCalibration(profile, for: id)
  }
  func previewRequests() -> [PreviewRequest] { document.previewRequests() }
  func selectPage(_ n: Int, command: Bool = false, shift: Bool = false, exclude: Bool = false) {
    document.selectPage(n, command: command, shift: shift, exclude: exclude)
  }
  func jump(to page: Int) { document.jump(to: page) }
  func turn(_ delta: Int) { document.turn(delta) }
  func magnify(_ delta: Double) { document.magnify(delta) }
  func editQueue(_ change: (inout [Source]) -> Void) { document.editQueue(change) }

  func pollJobs() async { await jobs.pollJobs() }
  func refreshJobs(manual: Bool = false) async { await jobs.refreshJobs(manual: manual) }
  func applyJobStates(_ results: [String: [Int32: JobState]], to ids: Set<UUID>) {
    jobs.applyJobStates(results, to: ids)
  }
  func control(_ action: JobAction, _ id: UUID) { jobs.control(action, id) }
  func canReleaseLocal(_ id: UUID) -> Bool { jobs.canReleaseLocal(id) }
  func forgetRetry(_ id: UUID) { jobs.forgetRetry(id) }
  func retry(_ id: UUID) { jobs.retry(id) }
  func discardBack() { jobs.discardBack() }

  var updateState: UpdateCheckState { context.updates.state }
  var checkingUpdate: Bool { updateState == .checking }
  func checkUpdates() { context.updates.check() }
  @Published private(set) var legacyMode = false
  private func reviewedMode(_ settings: Options) -> Options {
    var value = settings
    if value.duplex == 2 {
      value.duplex = 1
      legacyMode = true
    }
    return value
  }
  func applySettings(_ settings: Options) {
    o = device.adjusted(reviewedMode(settings))
  }
  func applyPreset(_ settings: Options) {
    legacyMode = false
    applySettings(settings)
  }
  var corrections: FeedProfile {
    get { calibration ?? FeedProfile() }
    set { saveCalibration(newValue, for: queue) }
  }
  func resetDuplex() {
    corrections = FeedProfile()
    padding = .blank
  }
  func installCapabilities(_ profile: PrinterCapabilities) {
    device.installCapabilities(profile)
    applySettings(o)
  }
  var padding: BlankPolicy {
    get { document.padding }
    set { context.settings.setPadding(newValue, for: queue) }
  }
  var submission: Submission {
    Submission(
      queue: queue, options: o, copies: copies, profile: capabilities,
      feedProfile: o.manual ? calibration : nil,
      identity: printer?.identity, padding: o.duplex != 0 && padding == .mark ? .mark : nil)
  }
  var duplexChoices: [Int] {
    capabilities.duplexChoices.filter { !o.booklet || [1, 4].contains($0) }
  }
  var requiresDuplexChoice: Bool {
    !readingCapabilities && o.automatic && !duplexChoices.contains(o.duplex)
  }
  var copyLimit: Int { o.manual || requiresDuplexChoice ? 99 : capabilities.maxCopies }
  var canSubmit: Bool {
    importReview == nil && !damagedRecovery && !readingCapabilities && canPrint
      && printer?.available == true
      && deviceState != .refusing && duplexChoices.contains(o.duplex)
      && (1...copyLimit).contains(copies)
  }
  func selectPrinter(_ id: String) {
    guard !busy, back == nil, !confirm, printers.contains(where: { $0.id == id }) else { return }
    device.select(id)
    note = ""
    refreshPrinters()
  }
  func cancelRefresh() { device.cancelRefresh() }
  func refreshPrinters(automatic: Bool = false, seconds: Double = 12) {
    device.refresh(
      automatic: automatic, seconds: seconds,
      canAdjust: { [weak self] in
        guard let self else { return false }
        return !self.busy && self.back == nil
      }, apply: { [weak self] in self?.installCapabilities($0) })
  }
  @Published var showFiles = false
  @Published var savePreset = false
  @Published var confirm = false
  enum ReloadWindow { case document, center }
  @Published var reloadWindow: ReloadWindow?
  @Published var continuationWindow: ReloadWindow?

  func continueSecondPass(task: UUID, manuallyVerified: Bool) {
    guard let pending = back, task == pending.taskID, !pending.paused,
      manuallyVerified || (!uncertainBack && frontJob?.state == .completed)
    else { return }
    printJob(verified: true)
  }
  func loadChart() {
    guard !busy, !confirm, back == nil else { return }
    attempt {
      let sample = try TestCharts.make(calibration: false)
      accept([sample], external: true)
      o.layout = Layout()
      o.duplex = 0
      o.up = 1
      o.landscape = false
      o.fit = 0
      o.color = 1
    }
  }
  @Published private(set) var importing = false
  private var importTask: Task<Void, Never>?
  private var conversionID: UUID?
  // A closed document window still has a retained Studio for reopening.
  // Cancel only reversible work, never a job already handed to the queue.
  func windowDidClose() {
    pendingImports.removeAll()
    cancelImport()
    exportTask?.cancel()
    cancelRefresh()
    if let id = jobs.preparationID { jobs.cancelPreparation(id) }
    confirm = false
  }

  func cancelImport() {
    conversionID = nil
    importTask?.cancel()
  }
  var importFile: @Sendable (URL) throws -> Source = { try Source(url: $0) }
  var fileTimeout: Double = 90
  private func convertDocument(_ url: URL, _ engine: DocumentEngine, _ index: Int, _ count: Int)
    async throws -> WordResult
  {
    let id = UUID()
    conversionID = id
    defer { conversionID = nil }
    return try await BackgroundRead.run(seconds: 180) { operation in
      try WordConverter.shared.convert(url, engine: engine, operation: operation) { stage in
        Task { @MainActor in
          guard self.conversionID == id else { return }
          self.note = tr("%@ · %@ · %@/%@", engine.rawValue, stage, index, count)
        }
      }
    }
  }
  var reviewInputs: ReviewInputs {
    ReviewInputs(
      job: submission, documents: docs.map(\.id), counts: counts, mode: pageMode,
      range: rangeText, current: only ? index : nil, printer: printer,
      revision: device.printerRevision, state: deviceState, adjustment: adjustment,
      rangeError: rangeError, checking: readingCapabilities, language: language.code)
  }

  func reviewSnapshot() -> ReviewSnapshot {
    ReviewSnapshot(inputs: reviewInputs, docs: docs, plan: plan.frozen())
  }

  func printReviewed(_ snapshot: ReviewSnapshot) {
    guard !busy, back == nil else { return }
    guard snapshot.inputs == reviewInputs, snapshot.plan.revision == plan.revision, canSubmit else {
      error = tr("The print plan changed. Review it again before printing.")
      return
    }
    legacyMode = false
    jobs.prepare(snapshot.plan, snapshot.inputs.job, snapshot.docs)
  }

  var selection: String {
    if let recent = recentPresets.first(where: { capabilities.draft($0.settings) == o }) {
      return recent.name
    }
    return visiblePresets.first { capabilities.draft($0.settings) == o }?.name ?? ""
  }
  func attempt(_ block: () throws -> Void) {
    activity.attempt(block)
  }
  func copyDraft(from source: Studio) {
    guard idle, docs.isEmpty else { return }
    device.copySelection(from: source.device)
    document.copyDraft(from: source.document)
  }

  func leaveQuick() {
    guard !busy, back == nil else { return }
    if let id = document.restoreDraft() {
      if !id.isEmpty && queue != id {
        // Never redirect a draft silently when the saved queue is missing.
        device.select(id)
        refreshPrinters()
      } else if printer != nil {
        applySettings(o)
      }
    }
    note = ""
  }

  private func accept(_ added: [Source], external: Bool) {
    guard !added.isEmpty else { return }
    document.accept(added, external: external, independent: independent, queue: queue)
    note = ""
  }

  func resolveImport(_ batch: ImportBatch, includeSuccessful: Bool) {
    guard batch.id == importReview?.id else { return }
    importReview = nil
    if includeSuccessful {
      accept(batch.sources, external: batch.external)
    } else {
      note = tr("Batch import canceled")
    }
  }

  private func converted(_ url: URL, engine: DocumentEngine, index: Int, count: Int)
    async throws -> WordResult
  {
    var offeredRestart = false
    while true {
      do { return try await convertDocument(url, engine, index, count) } catch let error
        as WordExportFailure
      {
        try Task.checkCancellation()
        let hasLibre = LibreOffice.executable != nil
        // A native PDF-export refusal may be a poisoned Word process. Offer at most one
        // explicit retry, even if LibreOffice is not installed. Never quit/relaunch Word,
        // dismiss its dialogs, switch engines or change the user's system preferences here.
        if engine == .word && error.restartRecommended && !offeredRestart {
          offeredRestart = true
          let alert = NSAlert()
          alert.messageText = tr("Restart Word, then retry “%@”", url.lastPathComponent)
          alert.informativeText = error.reason
            + (hasLibre ? tr("\n\nSwitching to LibreOffice affects only this file. Check the preview before printing.") : "")
          alert.addButton(withTitle: tr("Retry Word"))
          if hasLibre { alert.addButton(withTitle: tr("Use LibreOffice")) }
          alert.addButton(withTitle: tr("Cancel Import")).keyEquivalent = "\u{1b}"
          let choice = alert.runModal()
          try Task.checkCancellation()
          if choice == .alertFirstButtonReturn { continue }
          guard hasLibre && choice == .alertSecondButtonReturn else { throw CancellationError() }
        } else {
          guard hasLibre else { throw error }
          let alert = NSAlert()
          alert.messageText = tr("Open “%@” with LibreOffice?", url.lastPathComponent)
          alert.informativeText = error.reason
            + tr("\n\nThis changes the engine for this file only. Layout and page breaks may differ. Check the preview before printing.")
          alert.addButton(withTitle: tr("Use LibreOffice"))
          alert.addButton(withTitle: tr("Cancel Import")).keyEquivalent = "\u{1b}"
          guard alert.runModal() == .alertFirstButtonReturn else { throw CancellationError() }
          try Task.checkCancellation()
        }
        note = tr("Converting with LibreOffice…")
        return try await convertDocument(url, .libre, index, count)
      }
    }
  }

  func load(_ urls: [URL], external: Bool = false) {
    guard !busy, back == nil, !confirm, importReview == nil else {
      error = tr("Finish the current print job first.")
      return
    }
    guard !urls.isEmpty else { return }
    busy = true
    showFiles = false
    let preferred = engine
    let read = importFile
    importing = true
    importTask = Task {
      defer {
        importing = false
        importTask = nil
        busy = false
        processImports()
      }
      var added = [Source]()
      var failures = [String]()
      var hits = 0
      for (i, url) in urls.enumerated() {
        do {
          try Task.checkCancellation()
          if url.pathExtension.lowercased() == "docx" {
            let exists = try await BackgroundRead.run(seconds: fileTimeout) { _ in
              FileManager.default.fileExists(atPath: url.path)
            }
            guard exists else {
              throw CocoaError(.fileReadNoSuchFile)
            }
            note = tr("Converting with %@ (%@/%@)", preferred.rawValue, i + 1, urls.count)
            let result = try await converted(
              url, engine: preferred, index: i + 1, count: urls.count)
            guard let pdf = PDFDocument(data: result.pdf), pdf.pageCount > 0 else {
              throw Problem(tr("Could not read the converted file."))
            }
            var source = Source(pdf, name: url.lastPathComponent)
            source.word = result.reference
            added.append(source)
            if result.reused { hits += 1 }
          } else {
            note = tr("Opening %@ of %@", i + 1, urls.count)
            let source = try await BackgroundRead.run(seconds: fileTimeout) { _ in try read(url) }
            added.append(source)
          }
        } catch is CancellationError {
          note = tr("Batch import canceled")
          return
        } catch {
          failures.append(url.lastPathComponent + " — " + error.localizedDescription)
        }
      }
      guard !Task.isCancelled else {
        note = tr("Batch import canceled")
        return
      }
      if !failures.isEmpty {
        note = tr("Import incomplete")
        if added.isEmpty {
          error = failures.joined(separator: "\n")
        } else {
          importReview = ImportBatch(sources: added, failures: failures, external: external)
        }
        return
      }
      accept(added, external: external)
      if added.contains(where: { $0.word != nil }) {
        note = hits > 0 ? tr("Cached DOCX files reused: %@", hits) : tr("DOCX conversion complete")
        if added.contains(where: { $0.word?.engine == .libre }) {
          note = tr("LibreOffice · Check page breaks")
        }
      }
    }
  }
  func open() {
    let p = NSOpenPanel()
    p.allowedContentTypes = [
      .pdf, .jpeg, .png, .heic, .tiff,
      UTType(filenameExtension: "docx")
        ?? UTType(importedAs: "org.openxmlformats.wordprocessingml.document"),
    ]
    p.allowsMultipleSelection = true
    if p.runModal() == .OK { load(p.urls) }
  }
  func sample() {
    attempt {
      var box = CGRect(x: 0, y: 0, width: 595, height: 842)
      let data = NSMutableData()
      guard let ctx = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil) else {
        throw Problem(tr("Could not create the sample."))
      }
      for i in 1...32 {
        ctx.beginPDFPage(nil)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        let blue = NSColor(srgbRed: 0.06, green: 0.22, blue: 0.32, alpha: 1)
        func text(_ s: String, _ y: CGFloat, _ n: CGFloat) {
          (s as NSString).draw(
            at: NSPoint(x: 42, y: y),
            withAttributes: [
              .font: NSFont.systemFont(ofSize: n, weight: .medium), .foregroundColor: blue,
            ])
        }
        text("COASTAL     /     FIELD NOTES                                     VOL.  01", 772, 14)
        text(tr("Coastal Field Notes"), 675, 46)
        text(String(format: tr("Islands and Tides    /    Page %02d"), i), 627, 18)
        ctx.saveGState()
        ctx.clip(to: CGRect(x: 42, y: 195, width: 511, height: 396))
        let grad = CGGradient(
          colorsSpace: CGColorSpaceCreateDeviceRGB(),
          colors: [NSColor.systemTeal.cgColor, NSColor.systemOrange.cgColor] as CFArray,
          locations: nil)!
        ctx.drawLinearGradient(
          grad, start: CGPoint(x: 0, y: 591), end: CGPoint(x: 0, y: 260),
          options: .drawsAfterEndLocation)
        ctx.setFillColor(NSColor(srgbRed: 1, green: 0.94, blue: 0.73, alpha: 1).cgColor)
        ctx.fillEllipse(in: CGRect(x: 390 - i * 8, y: 409, width: 82, height: 82))
        for k in 0...3 {
          ctx.beginPath()
          ctx.move(to: CGPoint(x: 0, y: 170))
          for x in stride(from: 0, through: 600, by: 3) {
            let y =
              365 - Double(k) * 46 + sin(Double(x) / 88 + Double(i + k)) * 43 + cos(Double(x) / 43)
              * 10
            ctx.addLine(to: CGPoint(x: Double(x), y: y))
          }
          ctx.addLine(to: CGPoint(x: 600, y: 170))
          ctx.setFillColor(blue.withAlphaComponent(0.35 + Double(k) * 0.2).cgColor)
          ctx.fillPath()
        }
        ctx.restoreGState()
        text(tr("Light shifts across the water, the ridgeline and the sky."), 123, 17)
        text(
          String(
            format:
              "FIELD JOURNAL                                                        %02d / 32", i),
          53, 14)
        NSGraphicsContext.restoreGraphicsState()
        ctx.endPDFPage()
      }
      ctx.closePDF()
      guard let pdf = PDFDocument(data: data as Data) else {
        throw Problem(tr("Could not generate the sample."))
      }
      pageMode = .all
      rangeText = ""
      index = faces.count
      docs.append(Source(pdf, name: tr("Coastal Field Notes.pdf")))
      tab = 0

    }
  }
  var exportPlan: PDFExport {
    PDFExport(
      docs: docs, faces: plan.faces, options: o,
      protected: context.protectedURLs)
  }

  @Published private(set) var exportTask: Task<Void, Never>?

  func exportPDF() {
    guard canPrint, !busy, importReview == nil else { return }
    let panel = NSSavePanel()
    panel.allowedContentTypes = [.pdf]
    panel.nameFieldStringValue = "TankPrint.pdf"
    guard panel.runModal() == .OK, let url = panel.url else { return }
    prepareExport(to: url)
  }

  func prepareExport(to url: URL, seconds: Double = 300) {
    guard canPrint, !busy, importReview == nil else { return }
    let export = exportPlan
    busy = true
    note = tr("Exporting PDF…")
    exportTask = Task {
      defer {
        exportTask = nil
        busy = false
      }
      do {
        let staged: PDFExport.Staged
        do {
          staged = try await BackgroundRead.run(seconds: seconds) { operation in
            try export.stage(to: url, operation: operation)
          }
        } catch PDFExport.Conflict.changed(let name) {
          let alert = NSAlert()
          alert.messageText = tr("Cannot verify the current file “%@”.", name)
          alert.informativeText = tr(
            "Cancel to reimport the files, or export the previously imported copies of all selected pages."
          )
          alert.addButton(withTitle: tr("Cancel"))
          alert.addButton(withTitle: tr("Export Imported Copies"))
          guard alert.runModal() == .alertSecondButtonReturn else {
            note = ""
            return
          }
          staged = try await BackgroundRead.run(seconds: seconds) { operation in
            try export.stage(to: url, useSnapshot: true, operation: operation)
          }
        }
        try Task.checkCancellation()
        guard export.protected == context.protectedURLs else {
          throw PDFExport.Conflict.original
        }
        // Close the cancellation window before the atomic rename.
        exportTask = nil
        try await Task.detached { try staged.commit() }.value
        note = tr("Exported one PDF in reading order")
      } catch is CancellationError {
        note = tr("Preparation canceled")
      } catch PDFExport.Conflict.original {
        note = ""
        let alert = NSAlert()
        alert.messageText = tr(
          "This file is an original in a queue or draft. Export again with a different name.")
        alert.addButton(withTitle: tr("Choose Another Name"))
        alert.addButton(withTitle: tr("Cancel")).keyEquivalent = "\u{1b}"
        if alert.runModal() == .alertFirstButtonReturn {
          Task { @MainActor in self.exportPDF() }
        }
      } catch {
        self.error = error.localizedDescription
        note = ""
      }
    }
  }
  func printJob(verified: Bool = false) {
    guard !busy, !damagedRecovery else { return }
    if verified {
      jobs.submitBack()
      return
    }
    guard back == nil else { return }
    guard canSubmit else {
      error = tr("Select an available print queue first.")
      return
    }
    printReviewed(reviewSnapshot())
  }

  func service() {
    attempt {
      let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
        "Library/PDF Services")
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let target = folder.appendingPathComponent("TankPrint")
      guard !FileManager.default.fileExists(atPath: target.path) else {
        throw Problem(tr("A PDF menu item with that name already exists. It was left unchanged."))
      }
      let data = try Bundle.main.bundleURL.bookmarkData(
        options: .suitableForBookmarkFile, includingResourceValuesForKeys: nil, relativeTo: nil)
      try URL.writeBookmarkData(data, to: target)
      note = tr("Added TankPrint to the PDF menu")
    }
  }
}

extension Studio {
  func diagnosticCopy() -> DiagnosticCopy {
    .summary(.macOS, selected: printer != nil, state: deviceState, options: o, copies: copies)
  }
}
