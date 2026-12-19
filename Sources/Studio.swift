import PDFKit
import SwiftUI
import UniformTypeIdentifiers

enum Spool {
  static func run(_ executable: String, _ args: [String], operation: BlockOperation? = nil) throws
    -> String
  {
    if operation?.isCancelled == true { throw CancellationError() }
    let p = Process()
    let pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/" + executable)
    p.arguments = args
    p.standardOutput = pipe
    p.standardError = pipe
    p.environment = ["LC_ALL": "C", "PATH": "/usr/bin:/bin"]
    try p.run()
    let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
    timer.schedule(deadline: .now() + .milliseconds(100), repeating: .milliseconds(100))
    timer.setEventHandler {
      if operation?.isCancelled == true && p.isRunning { p.terminate() }
    }
    timer.resume()
    defer { timer.cancel() }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    if operation?.isCancelled == true { throw CancellationError() }
    let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    guard p.terminationStatus == 0 else {
      throw Problem(text.isEmpty ? tr("Printing service unavailable") : text)
    }
    return text
  }

}

@MainActor final class Studio: ObservableObject {
  weak var peer: Studio?
  weak var sceneWindow: NSWindow?
  var independent = false
  var pendingImports = [[URL]]()
  @Published var thumbnails = false
  @Published var showLargePreview = false
  struct PageAnchor {
    let document: UUID
    let page: Int
  }
  private var anchor: PageAnchor?
  var selectionAnchor: Int? {
    get {
      guard let anchor else { return nil }
      var start = 0
      for doc in docs {
        if doc.id == anchor.document {
          return anchor.page < doc.document.pageCount ? start + anchor.page : nil
        }
        start += doc.document.pageCount
      }
      return nil
    }
    set {
      anchor = nil
      guard var page = newValue, page >= 0 else { return }
      for doc in docs {
        if page < doc.document.pageCount {
          anchor = PageAnchor(document: doc.id, page: page)
          return
        }
        page -= doc.document.pageCount
      }
    }
  }
  @Published var language = AppLanguage.current {
    didSet {
      UserDefaults.standard.set(language.rawValue, forKey: AppLanguage.key)
      if let peer, peer.language != language { peer.language = language }
      note = ""
    }
  }
  @Published var checkingUpdate = false
  @Published var latestRelease: StableVersion?
  @Published var updateFailed = false
  func checkUpdates() {
    guard !checkingUpdate else { return }
    checkingUpdate = true
    latestRelease = nil
    updateFailed = false
    Task {
      defer { checkingUpdate = false }
      do { latestRelease = try await Updates.latest() } catch { updateFailed = true }
    }
  }
  private var printerRevision = 0
  @Published var printers: [Printer] = [] {
    didSet {
      if oldValue.first(where: { $0.id == queue }) != printer { printerRevision += 1 }
    }
  }
  @Published private(set) var queue = UserDefaults.standard.string(forKey: "printQueue") ?? ""
  @Published var deviceState: DeviceState = .checking
  @Published var refreshing = false
  private var generation = 0
  @Published private(set) var capabilities = PrinterCapabilities()
  @Published private(set) var readingCapabilities = false
  @Published var adjustment = ""
  func applySettings(_ settings: Options) {
    guard !readingCapabilities else {
      o = settings
      return
    }
    let adjusted = capabilities.adjusted(settings)
    let changed =
      ((settings.stock != nil || settings.paper != 0)
        && settings.selectedPaper.id != adjusted.selectedPaper.id)
      || settings.duplex != adjusted.duplex || settings.color != adjusted.color
      || settings.quality != adjusted.quality || settings.medium >= 3
      || (settings.medium > 0 && adjusted.mediaType == "")
      || (settings.mediaType != nil && settings.mediaType != adjusted.mediaType)
      || (settings.dpi != nil && settings.dpi != adjusted.dpi)
      || (settings.resolution != 0 && adjusted.dpi == nil)
      || settings.feed != adjusted.feed || settings.optimize != adjusted.optimize
      || settings.intent != adjusted.intent
    adjustment =
      changed ? tr("Some settings were adjusted for this printer. Review before printing.") : ""
    o = adjusted
  }
  func installCapabilities(_ profile: PrinterCapabilities) {
    readingCapabilities = false
    if capabilities != profile { printerRevision += 1 }
    capabilities = profile
    applySettings(o)
    if copies > profile.maxCopies {
      copies = profile.maxCopies
      adjustment = tr("Some settings were adjusted for this printer. Review before printing.")
    }
  }
  var submission: Submission {
    Submission(
      queue: queue, options: o, copies: copies, profile: capabilities, feedProfile: calibration,
      identity: printer?.identity)
  }
  var printer: Printer? { printers.first { $0.id == queue } }
  var printerTitle: String { printer?.title ?? tr("No printer selected") }
  var canSubmit: Bool {
    importReview == nil && !damagedRecovery && !readingCapabilities && canPrint
      && printer?.available == true
      && deviceState != .refusing && capabilities.duplexChoices.contains(o.duplex)
      && (1...capabilities.maxCopies).contains(copies)
  }
  func selectPrinter(_ id: String) {
    guard !busy, back == nil, !confirm, printers.contains(where: { $0.id == id }) else { return }
    if queue != id { capabilities = PrinterCapabilities() }
    queue = id
    UserDefaults.standard.set(id, forKey: "printQueue")
    note = ""
    refreshPrinters()
  }
  private let transport: PrintTransport
  private var refreshTask: Task<Void, Never>?
  func cancelRefresh() {
    generation += 1
    refreshTask?.cancel()
    refreshTask = nil
    refreshing = false
    if readingCapabilities {
      readingCapabilities = false
      deviceState = .unknown
    }
  }

  func refreshPrinters(automatic: Bool = false, seconds: Double = 12) {
    if automatic && (refreshing || showCalibration) { return }
    cancelRefresh()
    let request = generation
    let lookup = transport
    refreshing = true
    if !automatic {
      deviceState = .checking
      readingCapabilities = true
      adjustment = ""
    }
    refreshTask = Task {
      defer {
        if request == generation {
          refreshing = false
          readingCapabilities = false
          refreshTask = nil
        }
      }
      do {
        let list = try await BackgroundRead.run(seconds: seconds) { _ in lookup.list() }
        guard request == generation else { return }
        if queue.isEmpty { queue = Printer.preferred(list, saved: "") }
        printers = list
        guard let selected = printer else {
          deviceState = .unknown
          installCapabilities(PrinterCapabilities())
          return
        }
        let (state, profile) = try await BackgroundRead.run(seconds: seconds) { _ in
          lookup.inspect(selected)
        }
        guard request == generation, selected.id == queue else { return }
        deviceState = state
        if automatic && (busy || back != nil) { return }
        if !automatic || capabilities != profile { installCapabilities(profile) }
      } catch is CancellationError {
      } catch {
        guard request == generation else { return }
        deviceState = .unknown
        adjustment = error.localizedDescription
      }
    }
  }
  @Published var engine =
    DocumentEngine(rawValue: UserDefaults.standard.string(forKey: "docxEngine") ?? "") ?? .word
  {
    didSet {
      UserDefaults.standard.set(engine.rawValue, forKey: "docxEngine")
      if let peer, peer.engine != engine { peer.engine = engine }
    }
  }
  @Published var docs = [Source]()
  @Published var o = Options() {
    didSet {
      if only && o.booklet {
        let n = index
        pageMode = .ranges
        rangeText = String(n + 1)
      }
      guard !only, oldValue.up != o.up || oldValue.layout.mode != o.layout.mode else { return }
      let previous = Plan(counts: counts, options: oldValue, selection: chosen).faces
      guard previous.indices.contains(index), let anchor = previous[index].pages.first else {
        index = 0
        return
      }
      index = faces.firstIndex { $0.doc == previous[index].doc && $0.pages.contains(anchor) } ?? 0
    }
  }
  @Published var index = 0
  @Published var copies = 1
  @Published var tab = 0
  @Published var quick = false
  @Published var advanced = false
  @Published var pageMode: PageMode = .all {
    didSet {
      index = 0
      selectionAnchor = nil
    }
  }
  @Published var rangeText = "" {
    didSet {
      index = 0
      selectionAnchor = nil
    }
  }
  var only: Bool { pageMode == .single }
  var total: Int { counts.reduce(0, +) }
  private struct RangeKey: Equatable {
    let text: String
    let total: Int
    let language: String
  }
  private var parsed: (RangeKey, IndexSet, String?)?
  private var parsedRange: (RangeKey, IndexSet, String?) {
    let key = RangeKey(text: rangeText, total: total, language: language.code)
    if let parsed, parsed.0 == key { return parsed }
    let result: (RangeKey, IndexSet, String?)
    do { result = (key, try PageRanges.parse(rangeText, total: key.total), nil) } catch {
      result = (key, IndexSet(), error.localizedDescription)
    }
    parsed = result
    return result
  }
  var rangeError: String? { pageMode == .ranges && !docs.isEmpty ? parsedRange.2 : nil }
  var chosen: IndexSet? { pageMode == .ranges ? parsedRange.1 : nil }
  var canPrint: Bool { o.valid && o.fitsGrid && !docs.isEmpty && rangeError == nil && focus != nil }
  var isBack: Bool {
    let list = faces
    guard list.indices.contains(index) else { return false }
    var start = 0
    var end = index
    while start < end {
      let mid = (start + end) / 2
      if list[mid].doc < list[index].doc { start = mid + 1 } else { end = mid }
    }
    return (index - start) % 2 == 1
  }
  @Published var boundary = false
  @Published var zoom = 1.0
  @Published var note = ""
  @Published var error = ""
  @Published var history = [TrackedJob]()
  @Published var showFiles = false
  @Published var savePreset = false
  @Published var confirm = false
  @Published var busy = false
  @Published var back: PendingBack?
  var frontJob: TrackedJob? { history.first { $0.id == back?.frontID } }
  @Published private(set) var backJobID: UUID?
  var backJob: TrackedJob? { history.first { $0.id == backJobID } }
  @Published private(set) var backConflict = false
  private var dispatching: BackDispatch?
  private var preparingQueue: String?
  // Canceling a retry cannot rule out delivery of a previous, unacknowledged attempt.
  private var priorBackAttempt = false
  private var reservedQueue: String? {
    back?.request.queue ?? preparingQueue ?? (damagedRecovery ? recovery.queueHint : nil)
  }

  // Both windows run on the main actor. Reserve before the first suspension.
  private func reserve(_ queue: String) -> Bool {
    if let peer,
      peer.reservedQueue?.caseInsensitiveCompare(queue) == .orderedSame
        || (peer.damagedRecovery && peer.reservedQueue == nil)
    {
      error = tr("The other window is using %@. Finish or discard that job first.", queue)
      return false
    }
    preparingQueue = queue
    busy = true
    return true
  }

  private func releasePreparation() {
    preparingQueue = nil
    busy = false
  }

  private var lastPoll = Date.distantPast
  func pollJobs() async {
    let now = Date()
    guard now.timeIntervalSince(lastPoll) >= 2 else { return }
    lastPoll = now
    await refreshJobs()
  }
  private var checkingJobs = false
  func refreshJobs(manual: Bool = false) async {
    guard !checkingJobs else { return }
    let active = history.filter { $0.number > 0 && ($0.polling || (manual && !$0.state.terminal)) }
    guard !active.isEmpty else { return }
    checkingJobs = true
    defer { checkingJobs = false }
    let read = readJobs
    let snapshot: QueueSnapshot
    do {
      snapshot = try await BackgroundRead.run(seconds: 12) { _ in read(active) }
    } catch is CancellationError { return } catch {
      if manual { self.error = error.localizedDescription }
      return
    }
    // A new submission may have arrived while CUPS was responding.
    let ids = Set(active.map { $0.id })
    for i in history.indices where ids.contains(history[i].id) {
      history[i].detail = snapshot.details[history[i].id]
    }
    applyJobStates(snapshot.states, to: ids)
  }
  func applyJobStates(_ results: [String: [Int32: JobState]], to ids: Set<UUID>) {

    for i in history.indices where ids.contains(history[i].id) {
      let job = history[i]
      history[i].update(results[job.queue]?[job.number])
    }
    guard let front = frontJob else { return }
    if !front.state.allowsBack && ids.contains(front.id) {
      let stopped = dispatching?.cancelBeforeSend() ?? false
      let alreadyStarted = stopped ? priorBackAttempt : (uncertainBack || backJobID != nil)
      if alreadyStarted && front.state != .submitted {
        markConflict()
      } else if front.state.terminal {
        clearRecovery()
        back = nil
        uncertainBack = false
        note = tr("Backs not sent")
        error = tr("Front job failed or was canceled. Backs were not sent.")
      }
    }
    if backConflict { return }
    if backJob?.state == .completed {
      if let i = history.firstIndex(where: { $0.id == front.id }) { history[i].retry = nil }
      clearRecovery()
      backJobID = nil
      back = nil
      uncertainBack = false
    }
  }

  private func markConflict() {
    guard !backConflict else { return }
    backConflict = true
    uncertainBack = true
    error = tr("Front status changed after back submission began. Check both jobs and the output.")
    if let i = history.firstIndex(where: { $0.id == back?.frontID }) { history[i].retry = nil }
    attempt {
      var saved = try recovery.read()
      saved.conflict = true
      try recovery.save(saved)
    }
  }
  @Published var presets = Preset.standard {
    didSet {
      UserDefaults.standard.set(try? JSONEncoder().encode(presets), forKey: "presets")
      if let peer, peer.presets != presets { peer.presets = presets }
    }
  }
  @Published var defaultName = "日常文档" {
    didSet {
      UserDefaults.standard.set(defaultName, forKey: "defaultName")
      if let peer, peer.defaultName != defaultName { peer.defaultName = defaultName }
    }
  }
  let previewCache = PreviewCache()
  func previewRequests() -> [PreviewRequest] {
    let list = faces
    return [index, index - 1, index + 1].compactMap { i in
      guard list.indices.contains(i) else { return nil }
      let f = list[i]
      let cells =
        only && o.layout.mode == .repeatPage ? Array(repeating: f.cells[0], count: o.up) : f.cells
      return PreviewRequest(docs[f.doc], cells, o, rotate: f.rotate)
    }
  }
  private let legacyReverse: Bool
  @Published private var calibrations = [String: FeedProfile]()
  @Published var showCalibration = false
  @Published var trialQueue: String?
  var calibration: FeedProfile? { calibrations[queue] }
  var reverse: Bool { calibration?.reverse ?? legacyReverse }
  func saveCalibration(_ profile: FeedProfile, for id: String) {
    guard !id.isEmpty else { return }
    calibrations[id] = profile
    peer?.calibrations[id] = profile
    UserDefaults.standard.set(try? JSONEncoder().encode(calibrations), forKey: "feedProfiles")
  }
  func startTrial() {
    guard !busy, back == nil, printer?.available == true, deviceState != .refusing,
      !damagedRecovery, !readingCapabilities, !confirm
    else { return }
    attempt {
      let sample = try TestCharts.make(calibration: true)
      var options = capabilities.adjusted(Options(duplex: 1))
      options.stock = o.selectedPaper
      options.feed = o.feed
      options.mediaType = o.mediaType
      let job = Plan(counts: [4], options: options, reverse: false)
      let request = Submission(
        queue: queue, options: options, copies: 1, profile: capabilities, calibrationTrial: true,
        identity: printer?.identity)
      prepare(job, request, [sample])
    }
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
  func cancelImport() {
    conversionID = nil
    importTask?.cancel()
  }
  var importFile: (URL) throws -> Source = { try Source(url: $0) }
  var fileTimeout: Double = 90
  private func convertDocument(_ url: URL, _ engine: DocumentEngine, _ index: Int, _ count: Int)
    async throws -> WordResult
  {
    let id = UUID()
    conversionID = id
    defer { conversionID = nil }
    return try await BackgroundRead.run(seconds: 180) { _ in
      try WordConverter.shared.convert(url, engine: engine) { stage in
        Task { @MainActor in
          guard self.conversionID == id else { return }
          self.note = tr("%@ · %@ · %@/%@", engine.rawValue, stage, index, count)
        }
      }
    }
  }
  let readJobs: ([TrackedJob]) -> QueueSnapshot
  init(
    recovery: RecoveryStore = .live, initialQueue: String? = nil,
    readJobs: @escaping ([TrackedJob]) -> QueueSnapshot = QueueSnapshot.read,
    send: ((Submission, URL) throws -> Int32)? = nil,
    transport: PrintTransport = .live,
    control: @escaping (JobAction, TrackedJob) throws -> Void = { try $0.run($1) }
  ) {
    legacyReverse = UserDefaults.standard.object(forKey: "reverse") as? Bool ?? true
    self.readJobs = readJobs
    self.transport = transport
    self.recovery = recovery
    self.sendFile = { job, file, gate in
      if let send {
        guard gate?.begin() != false else { throw SubmissionBlock.canceled }
        return try send(job, file)
      }
      return try job.send(file, via: transport, gate: gate)
    }
    self.controlJob = control
    if let initialQueue { queue = initialQueue }
    let d = UserDefaults.standard
    if let data = d.data(forKey: "presets"),
      let list = try? JSONDecoder().decode([Preset].self, from: data), !list.isEmpty,
      list.allSatisfy({ $0.settings.valid })
    {
      presets = list
    }
    defaultName = d.string(forKey: "defaultName") ?? "日常文档"
    if let data = d.data(forKey: "feedProfiles"),
      let saved = try? JSONDecoder().decode([String: FeedProfile].self, from: data)
    {
      calibrations = saved
    }
    o = visiblePresets.first { $0.name == defaultName }?.settings ?? Options()
    restoreBack()
  }
  var counts: [Int] { docs.map { $0.document.pageCount } }
  private struct PlanKey: Equatable {
    let documents: [UUID], counts: [Int]
    let options: Options
    let selected: IndexSet?
    let single, reverse, rotate: Bool
    let copies: Int
  }
  // One full imposition per session. Single-page navigation still shows all
  // originals, while its small print plan contains only the chosen page.
  private var lastPlan: (PlanKey, Plan, [Face])?
  private(set) var planBuilds = 0
  private var imposition: (PlanKey, Plan, [Face]) {
    var layout = o
    if only {
      layout.layout.mode = .grid
      layout.up = 1
    }
    let key = PlanKey(
      documents: docs.map(\.id), counts: counts, options: layout,
      selected: chosen, single: only, reverse: reverse, rotate: calibration?.rotate ?? false,
      copies: copies)
    if let lastPlan, lastPlan.0 == key { return lastPlan }
    let value = Plan(
      counts: key.counts, options: layout, copies: copies,
      reverse: reverse, rotateBack: key.rotate, selection: key.selected)
    planBuilds += 1
    let result = (key, value, only ? value.faces : value.previewFaces)
    lastPlan = result
    return result
  }
  var faces: [Face] { imposition.2 }
  var focus: Face? {
    let f = faces
    return f.indices.contains(index) ? f[index] : nil
  }
  var plan: Plan {
    if !only { return imposition.1 }
    let selected = focus.map { ($0.doc, $0.pages[0]) }
    return Plan(
      counts: counts, options: o, copies: copies, current: selected,
      reverse: reverse, rotateBack: calibration?.rotate ?? false)
  }
  var reviewInputs: ReviewInputs {
    ReviewInputs(
      job: submission, documents: docs.map(\.id), counts: counts, mode: pageMode,
      range: rangeText, current: only ? index : nil, reverse: reverse, printer: printer,
      revision: printerRevision, state: deviceState, adjustment: adjustment,
      rangeError: rangeError, checking: readingCapabilities, language: language.code)
  }

  func reviewSnapshot() -> ReviewSnapshot {
    ReviewSnapshot(inputs: reviewInputs, docs: docs, plan: plan)
  }

  func printReviewed(_ snapshot: ReviewSnapshot) {
    guard !busy, back == nil else { return }
    guard snapshot.inputs == reviewInputs, canSubmit else {
      error = tr("The print plan changed. Review it again before printing.")
      return
    }
    prepare(snapshot.plan, snapshot.inputs.job, snapshot.docs)
  }

  var selection: String {
    if let recent = recentPresets.first(where: { capabilities.adjusted($0.settings) == o }) {
      return recent.name
    }
    return visiblePresets.first { capabilities.adjusted($0.settings) == o }?.name ?? ""
  }
  var summary: String {
    if let chosen {
      return tr(
        "Selected pages: %@ · Copies: %@ · Sheets: %@", chosen.count, copies, plan.sheets)
    }
    return tr(
      "Files: %@ · Copies: %@ · Sheets: %@", only ? 1 : docs.count, copies, plan.sheets)
  }
  func attempt(_ block: () throws -> Void) {
    do { try block() } catch { self.error = error.localizedDescription }
  }
  func copyDraft(from source: Studio) {
    guard idle, docs.isEmpty else { return }
    docs = source.docs
    cancelRefresh()
    queue = source.queue
    deviceState = source.deviceState
    printers = source.printers
    capabilities = source.capabilities
    o = source.o
    pageMode = source.pageMode
    rangeText = source.rangeText
    index = source.index
    anchor = source.anchor
    copies = source.copies
    zoom = source.zoom
    advanced = source.advanced
    boundary = source.boundary
    quick = true
  }
  private struct Draft {
    let docs: [Source], options: Options, mode: PageMode, range: String
    let index: Int, copies: Int, zoom: Double, quick: Bool, tab: Int, queue: String
    let boundary: Bool, advanced: Bool, thumbnails: Bool
    let anchor: PageAnchor?
  }
  private var drafts = [Draft]()
  var hasDraft: Bool { !drafts.isEmpty }
  func leaveQuick() {
    guard !busy, back == nil else { return }
    if let draft = drafts.popLast() {
      docs = draft.docs
      pageMode = .all
      o = draft.options
      pageMode = draft.mode
      rangeText = draft.range
      index = draft.index
      anchor = draft.anchor
      copies = draft.copies
      zoom = draft.zoom
      boundary = draft.boundary
      advanced = draft.advanced
      thumbnails = draft.thumbnails
      tab = draft.tab
      quick = draft.quick
      if !draft.queue.isEmpty && queue != draft.queue {
        // Restore even a missing printer so we cannot silently redirect the original job.
        queue = draft.queue
        capabilities = PrinterCapabilities()
        UserDefaults.standard.set(queue, forKey: "printQueue")
        refreshPrinters()
      } else if printer != nil {
        applySettings(o)
      }
    } else {
      quick = false
      tab = 0
    }
    note = ""
  }

  struct ImportBatch: Identifiable {
    let id = UUID()
    let sources: [Source]
    let failures: [String]
    let external: Bool
  }
  @Published var importReview: ImportBatch?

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
    do { return try await convertDocument(url, engine, index, count) } catch let error
      as WordExportFailure
    {
      guard LibreOffice.executable != nil else { throw error }
      let alert = NSAlert()
      alert.messageText = tr("Open “%@” with LibreOffice?", url.lastPathComponent)
      alert.informativeText =
        error.reason
        + tr(
          "\n\nThis changes the engine for this file only. Layout and page breaks may differ. Check the preview before printing."
        )
      alert.addButton(withTitle: tr("Use LibreOffice"))
      alert.addButton(withTitle: tr("Cancel Import")).keyEquivalent = "\u{1b}"
      guard alert.runModal() == .alertFirstButtonReturn else { throw CancellationError() }
      note = tr("Converting with LibreOffice…")
      return try await convertDocument(url, .libre, index, count)
    }
  }

  func load(_ urls: [URL], external: Bool = false) {
    guard !busy, back == nil, !confirm, !showCalibration, importReview == nil else {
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
  private func accept(_ added: [Source], external: Bool) {
    guard !added.isEmpty else { return }
    // A print-dialog job must never include earlier documents.
    if external || (quick && !independent) {
      if !docs.isEmpty {
        drafts.append(
          Draft(
            docs: docs, options: o, mode: pageMode, range: rangeText, index: index, copies: copies,
            zoom: zoom, quick: quick, tab: tab, queue: queue, boundary: boundary,
            advanced: advanced, thumbnails: thumbnails, anchor: anchor))
      }
      docs = added
      quick = true
    } else if !docs.isEmpty {
      editQueue { $0 += added }
      tab = 0
      note = ""
      return
    } else {
      docs = added
    }
    tab = 0
    index = 0
    pageMode = .all
    rangeText = ""
    copies = 1
    note = ""
  }
  // Preserve the same source pages when the user reorders files in the queue.
  func editQueue(_ change: (inout [Source]) -> Void) {
    let oldAnchor = self.anchor
    let oldDocs = docs
    let selected = chosen
    let anchor = focus
    var updated = docs
    change(&updated)
    docs = updated
    index = 0
    if let selected {
      var starts = [UUID: Int]()
      var start = 0
      for doc in oldDocs {
        starts[doc.id] = start
        start += doc.document.pageCount
      }
      var kept = [Int]()
      var base = 0
      for doc in updated {
        let length = doc.document.pageCount
        if let old = starts[doc.id] {
          for i in 0..<length where selected.contains(old + i) { kept.append(base + i) }
        }
        base += length
      }
      rangeText = PageRanges.label(kept)
    }
    if let oldAnchor, updated.contains(where: { $0.id == oldAnchor.document }) {
      self.anchor = oldAnchor
    } else {
      self.anchor = nil
    }
    if let anchor, let first = anchor.pages.first,
      let source = updated.firstIndex(where: { $0.id == oldDocs[anchor.doc].id })
    {
      index = faces.firstIndex { $0.doc == source && $0.pages.contains(first) } ?? 0
    } else if only && !updated.isEmpty {
      pageMode = .ranges
      rangeText = ""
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
  private var sourceURLs: [URL] {
    var urls = docs.compactMap(\.originalURL)
    urls += drafts.flatMap { $0.docs.compactMap(\.originalURL) }
    urls += importReview?.sources.compactMap(\.originalURL) ?? []
    return urls
  }
  var exportPlan: PDFExport {
    PDFExport(
      docs: docs, faces: plan.faces, options: o,
      protected: sourceURLs + (peer?.sourceURLs ?? []))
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
        guard export.protected == sourceURLs + (peer?.sourceURLs ?? []) else {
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
  @Published var preparation: Task<PrintFiles, Error>?
  @Published var progress = 0.0
  @Published var uncertainBack = false
  @Published var damagedRecovery = false
  let recovery: RecoveryStore
  let sendFile: (Submission, URL, BackDispatch?) throws -> Int32
  let controlJob: (JobAction, TrackedJob) throws -> Void
  private var preparationID: UUID?

  private func restoreBack() {
    guard recovery.exists else { return }
    do {
      let (record, files) = try recovery.restore()
      var front = TrackedJob(queue: record.request.queue, number: record.front, pass: .fronts)
      if record.front == 0 { front.state = .unknown }
      history.insert(front, at: 0)
      back = PendingBack(
        files: files, frontID: front.id, taskID: record.taskID, request: record.request)
      backConflict = record.conflict
      uncertainBack = record.sendingBack || backConflict
      if let number = record.backNumber {
        let job = TrackedJob(
          queue: record.request.queue, number: number, pass: .backs,
          retry: RetryData(request: record.request, files: files))
        history.insert(job, at: 0)
        backJobID = job.id
      }
    } catch {
      damagedRecovery = true
      self.error = tr(
        "Saved backs are damaged or from an older version. Check the queue before discarding.")
    }
  }

  private func clearRecovery() {
    do { try recovery.clear() } catch {
      damagedRecovery = true
      self.error = error.localizedDescription
    }
  }

  func discardBack() {
    guard !busy else { return }
    attempt {
      try recovery.clear()
      damagedRecovery = false
      for i in history.indices where history[i].id == back?.frontID || history[i].id == backJobID {
        history[i].retry = nil
      }
      note =
        uncertainBack || backJobID != nil
        ? tr("Local recovery discarded. Check the queue.") : tr("Backs not sent")
      backJobID = nil
      back = nil
      backConflict = false
      uncertainBack = false
    }
  }

  func control(_ action: JobAction, _ id: UUID) {
    guard !busy, let job = history.first(where: { $0.id == id }),
      job.state.actions.contains(action)
    else { return }
    busy = true
    let execute = controlJob
    Task {
      defer { busy = false }
      do {
        try await Task.detached { try execute(action, job) }.value
        await refreshJobs(manual: true)
      } catch { self.error = error.localizedDescription }
    }
  }

  func canReleaseLocal(_ id: UUID) -> Bool {
    guard let job = history.first(where: { $0.id == id }) else { return false }
    if id == back?.frontID && backJobID != nil { return false }
    return job.canRetry
      || (job.state == .unknown && (job.retry != nil || id == back?.frontID || id == backJobID))
  }

  func forgetRetry(_ id: UUID) {
    guard !busy, canReleaseLocal(id), let i = history.firstIndex(where: { $0.id == id }) else {
      return
    }
    if id == backJobID || id == back?.frontID { discardBack() } else { history[i].retry = nil }
  }

  func retry(_ id: UUID) {
    guard !busy, !damagedRecovery, !backConflict, back == nil || id == backJobID,
      let index = history.firstIndex(where: { $0.id == id }),
      history[index].canRetry, let saved = history[index].retry
    else { return }
    let pass = history[index].pass
    if pass == .backs {
      guard id == backJobID, let pending = back else { return }
      sendBack(pending, retrying: id)
      return
    }
    guard reserve(saved.request.queue) else { return }
    Task {
      defer { releasePreparation() }
      do {
        try await submit(saved, pass: pass)
        if let i = history.firstIndex(where: { $0.id == id }) { history[i].retry = nil }
      } catch { self.error = error.localizedDescription }
    }
  }

  private func reportProgress(_ id: UUID, _ pass: TrackedJob.Pass, _ done: Int, _ total: Int) {
    guard preparationID == id else { return }
    note = tr("%@ · %@ of %@", pass.label, done, total)
    progress = Double(done) / Double(total)
  }

  func printJob(verified: Bool = false) {
    guard !busy, !damagedRecovery else { return }
    if let pending = back {
      guard verified, backJobID == nil, frontJob?.state.allowsBack == true else { return }
      sendBack(pending)
      return
    }
    guard !verified else { return }
    guard canSubmit else {
      error = tr("Select an available print queue first.")
      return
    }
    printReviewed(reviewSnapshot())
  }

  private func prepare(_ job: Plan, _ request: Submission, _ sources: [Source]) {
    guard reserve(request.queue) else { return }
    let pass: TrackedJob.Pass = job.automatic ? .automatic : (job.backs.isEmpty ? .single : .fronts)
    let id = UUID()
    preparationID = id
    progress = 0
    note = tr("Preparing to print…")
    let worker = Task.detached(priority: .userInitiated) {
      for doc in Set(job.faces.map { $0.doc }) {
        try Task.checkCancellation()
        try sources[doc].verifyOriginal()
      }
      let files = try PrintFiles()
      for (side, faces, url) in [(pass, job.fronts, files.front), (.backs, job.backs, files.back)]
      where !faces.isEmpty {
        try Renderer.write(sources, faces, request.options, to: url) { count in
          Task { @MainActor in self.reportProgress(id, side, count, faces.count) }
        }
      }
      for doc in Set(job.faces.map { $0.doc }) {
        try Task.checkCancellation()
        try sources[doc].verifyOriginal()
      }
      return files
    }
    preparation = worker
    Task {
      defer {
        releasePreparation()
        preparation = nil
        preparationID = nil
      }
      do {
        let files = try await worker.value
        // Close the cancel window and check the worker in the same main-actor turn.
        guard !worker.isCancelled else { throw CancellationError() }
        preparation = nil
        preparationID = nil
        try await submit(RetryData(request: request, files: files), pass: pass)
      } catch is CancellationError {
        note = tr("Preparation canceled")
      } catch {
        self.error = error.localizedDescription
        note =
          error is SubmissionBlock
          ? tr("No job was sent.") : tr("Submission failed. Check the print queue before retrying.")
      }
    }
  }

  private func submit(_ data: RetryData, pass: TrackedJob.Pass) async throws {
    precondition(pass != .backs)
    let request = data.request
    let files = data.files
    let send = sendFile
    let store = recovery
    note = tr("Submitting to CUPS…")
    var staged: RecoveryStore.Record?
    if pass == .fronts {
      staged = try await Task.detached { try store.stage(files, request) }.value
    }
    let number: Int32
    do {
      number = try await Task.detached { try send(request, files.front, nil) }.value
    } catch {
      if pass == .fronts {
        if error is SubmissionBlock { clearRecovery() } else { restoreBack() }
      }
      note =
        error is SubmissionBlock
        ? tr("No job was sent.") : tr("Submission failed. Check the print queue before retrying.")
      throw error
    }
    let job = TrackedJob(queue: request.queue, number: number, pass: pass, retry: data)
    history.insert(job, at: 0)
    if var record = staged {
      uncertainBack = false
      back = PendingBack(files: files, frontID: job.id, taskID: record.taskID, request: request)
      record.front = number
      do { try store.save(record) } catch {
        damagedRecovery = true
        self.error = error.localizedDescription
      }
    }
    note = tr("Sent to print queue") + " #\(number)"
  }

  private func sendBack(_ pending: PendingBack, retrying previous: UUID? = nil) {
    guard !backConflict else { return }
    guard frontJob?.state.allowsBack == true else {
      error = tr("Refresh the queue and check the job status.")
      return
    }
    guard reserve(pending.request.queue) else { return }
    priorBackAttempt = uncertainBack || backJobID != nil
    let store = recovery
    let send = sendFile
    let gate = BackDispatch()
    dispatching = gate
    Task {
      defer {
        dispatching = nil
        releasePreparation()
      }
      @MainActor func current() -> Bool {
        back?.taskID == pending.taskID && back?.frontID == pending.frontID
          && frontJob?.state.allowsBack == true && backJobID == previous && !backConflict
      }
      guard current() else { return }
      let original: RecoveryStore.Record
      do {
        original = try await Task.detached {
          let saved = try store.read()
          guard saved.taskID == pending.taskID, saved.request == pending.request else {
            throw CocoaError(.fileReadCorruptFile)
          }
          try saved.verify(pending.files.back)
          return saved
        }.value
      } catch {
        guard current() else { return }
        damagedRecovery = true
        self.error = tr(
          "Saved backs are damaged or from an older version. Check the queue before discarding.")
        return
      }
      guard current() else { return }
      guard original.front == frontJob?.number, !original.conflict,
        original.backNumber == backJob?.number
      else {
        damagedRecovery = true
        error = tr(
          "Saved backs are damaged or from an older version. Check the queue before discarding.")
        return
      }
      var record = original
      record.sendingBack = true
      record.backNumber = nil
      do {
        try store.save(record)
      } catch {
        self.error = error.localizedDescription
        return
      }
      uncertainBack = true
      note = tr("Submitting to CUPS…")
      do {
        let number = try await Task.detached {
          try send(pending.request, pending.files.back, gate)
        }.value
        let data = RetryData(request: pending.request, files: pending.files)
        let job = TrackedJob(
          queue: pending.request.queue, number: number, pass: .backs, retry: data)
        history.insert(job, at: 0)
        if let i = history.firstIndex(where: { $0.id == previous }) { history[i].retry = nil }
        backJobID = job.id
        record.backNumber = number
        record.sendingBack = false
        record.conflict = backConflict
        do { try store.save(record) } catch {
          self.error = error.localizedDescription
          note = tr("Sent to print queue") + " #\(number)"
          return
        }
        uncertainBack = backConflict
        note = tr("Sent to print queue") + " #\(number)"
        if pending.request.calibrationTrial == true && !backConflict {
          trialQueue = pending.request.queue
          showCalibration = true
        }
      } catch let block as SubmissionBlock {
        guard back?.taskID == pending.taskID, !backConflict else { return }
        do { try store.save(original) } catch {
          damagedRecovery = true
          self.error = error.localizedDescription
          return
        }
        uncertainBack = original.sendingBack
        note = tr("No job was sent.")
        if block != .canceled { error = block.localizedDescription }
      } catch {
        if let i = history.firstIndex(where: { $0.id == previous }) {
          history[i].retry = nil
          backJobID = nil
        }
        note = tr("Submission failed. Check the print queue before retrying.")
        self.error = error.localizedDescription
      }
    }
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
