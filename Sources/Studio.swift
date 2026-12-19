import PDFKit
import SwiftUI
import UniformTypeIdentifiers

enum Spool {
  static func run(_ executable: String, _ args: [String]) throws -> String {
    let p = Process()
    let pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/" + executable)
    p.arguments = args
    p.standardOutput = pipe
    p.standardError = pipe
    p.environment = ["LC_ALL": "C", "PATH": "/usr/bin:/bin"]
    try p.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    guard p.terminationStatus == 0 else {
      throw Problem(text.isEmpty ? tr("Printing service unavailable") : text)
    }
    return text
  }

}

@MainActor final class Studio: ObservableObject {
  weak var peer: Studio?
  var independent = false
  var pendingImports = [[URL]]()
  @Published var thumbnails = false
  @Published var showLargePreview = false
  var selectionAnchor: Int?
  @Published var language = AppLanguage.current {
    didSet {
      UserDefaults.standard.set(language.rawValue, forKey: AppLanguage.key)
      if let peer, peer.language != language { peer.language = language }
      note = ""
      report = ""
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
  @Published var printers: [Printer] = []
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
    capabilities = profile
    applySettings(o)
    if copies > profile.maxCopies {
      copies = profile.maxCopies
      adjustment = tr("Some settings were adjusted for this printer. Review before printing.")
    }
  }
  var submission: Submission {
    Submission(
      queue: queue, options: o, copies: copies, profile: capabilities, feedProfile: calibration)
  }
  var printer: Printer? { printers.first { $0.id == queue } }
  var printerTitle: String { printer?.title ?? tr("No printer selected") }
  var canSubmit: Bool {
    !damagedRecovery && !readingCapabilities && canPrint && printer?.available == true
      && deviceState != .refusing && capabilities.duplexChoices.contains(o.duplex)
      && (1...capabilities.maxCopies).contains(copies)
  }
  func selectPrinter(_ id: String) {
    guard !busy, back == nil, !confirm, printers.contains(where: { $0.id == id }) else { return }
    queue = id
    UserDefaults.standard.set(id, forKey: "printQueue")
    report = ""
    note = ""
    refreshPrinters()
  }
  func refreshPrinters(automatic: Bool = false) {
    if automatic && (refreshing || showCalibration) { return }
    generation += 1
    let request = generation
    refreshing = true
    if !automatic {
      deviceState = .checking
      readingCapabilities = true
      adjustment = ""
    }
    Task {
      let list = await Task.detached(priority: .utility) { PrinterService.list() }.value
      guard request == generation else { return }
      if queue.isEmpty { queue = Printer.preferred(list, saved: "") }
      printers = list
      guard let selected = printer else {
        deviceState = .unknown
        installCapabilities(PrinterCapabilities())
        refreshing = false
        report = ""
        return
      }
      let (state, profile) = await Task.detached(priority: .utility) {
        PrinterService.inspect(selected)
      }.value
      guard request == generation, selected.id == queue else { return }
      deviceState = state
      refreshing = false
      if automatic && (busy || confirm || back != nil) { return }
      if !automatic || capabilities != profile { installCapabilities(profile) }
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
  var rangeError: String? {
    guard pageMode == .ranges, !docs.isEmpty else { return nil }
    do {
      _ = try PageRanges.parse(rangeText, total: total)
      return nil
    } catch { return error.localizedDescription }
  }
  var chosen: IndexSet? {
    guard pageMode == .ranges else { return nil }
    return (try? PageRanges.parse(rangeText, total: total)) ?? IndexSet()
  }
  var canPrint: Bool { o.valid && o.fitsGrid && !docs.isEmpty && rangeError == nil && focus != nil }
  var isBack: Bool {
    let list = faces
    guard list.indices.contains(index) else { return false }
    return list.prefix(index).filter { $0.doc == list[index].doc }.count % 2 == 1
  }
  @Published var boundary = false
  @Published var zoom = 1.0
  @Published var note = ""
  @Published var error = ""
  @Published var report = ""
  @Published var history = [TrackedJob]()
  @Published var showFiles = false
  @Published var savePreset = false
  @Published var confirm = false
  @Published var busy = false
  @Published var back: PendingBack?
  var frontJob: TrackedJob? { history.first { $0.id == back?.frontID } }
  private var checkingJobs = false
  func refreshJobs(manual: Bool = false) async {
    guard !checkingJobs else { return }
    let active = history.filter { $0.number > 0 && ($0.polling || (manual && !$0.state.terminal)) }
    guard !active.isEmpty else { return }
    checkingJobs = true
    defer { checkingJobs = false }
    let read = readJobs
    let snapshot = await Task.detached(priority: .utility) { read(active) }.value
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
    if let front = frontJob, front.state.terminal && !front.state.allowsBack {
      clearRecovery()
      back = nil
      note = tr("Backs not sent")
      error = tr("Front job failed or was canceled. Backs were not sent.")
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
      return PreviewRequest(docs[f.doc], cells, o)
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
        queue: queue, options: options, copies: 1, profile: capabilities, calibrationTrial: true)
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
  private var conversionID: UUID?
  private func convertDocument(_ url: URL, _ engine: DocumentEngine, _ index: Int, _ count: Int)
    async throws -> WordResult
  {
    let id = UUID()
    conversionID = id
    defer { conversionID = nil }
    return try await Task.detached {
      try WordConverter.shared.convert(url, engine: engine) { stage in
        Task { @MainActor in
          guard self.conversionID == id else { return }
          self.note = tr("%@ · %@ · %@/%@", engine.rawValue, stage, index, count)
        }
      }
    }.value
  }
  let readJobs: ([TrackedJob]) -> QueueSnapshot
  init(
    recovery: RecoveryStore = .live, initialQueue: String? = nil,
    readJobs: @escaping ([TrackedJob]) -> QueueSnapshot = QueueSnapshot.read,
    send: @escaping (Submission, URL) throws -> Int32 = { try $0.send($1) },
    control: @escaping (JobAction, TrackedJob) throws -> Void = { try $0.run($1) }
  ) {
    legacyReverse = UserDefaults.standard.object(forKey: "reverse") as? Bool ?? true
    self.readJobs = readJobs
    self.recovery = recovery
    self.sendFile = send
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
  var faces: [Face] {
    var layout = o
    if only {
      layout.layout.mode = .grid
      layout.up = 1
    }
    return Plan(counts: counts, options: layout, selection: chosen).faces
  }
  var focus: Face? {
    let f = faces
    return f.indices.contains(index) ? f[index] : nil
  }
  var plan: Plan {
    let selected = only ? focus.map { ($0.doc, $0.pages[0]) } : nil
    return Plan(
      counts: counts, options: o, copies: copies, current: selected, reverse: reverse,
      rotateBack: calibration?.rotate ?? false,
      selection: chosen)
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
    generation += 1
    refreshing = false
    readingCapabilities = false
    queue = source.queue
    deviceState = source.deviceState
    printers = source.printers
    capabilities = source.capabilities
    o = source.o
    pageMode = source.pageMode
    rangeText = source.rangeText
    index = source.index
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
        UserDefaults.standard.set(queue, forKey: "printQueue")
        report = ""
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

  func load(_ urls: [URL], external: Bool = false) {
    guard !busy && back == nil && !confirm && !showCalibration else {
      error = tr("Finish the current print job first.")
      return
    }
    let word = urls.contains { $0.pathExtension.lowercased() == "docx" }
    if word {
      busy = true
      showFiles = false
      note = tr("Checking DOCX files…")
      let preferred = engine
      Task {
        defer { busy = false }
        var added = [Source]()
        var hits = 0
        do {
          for (i, url) in urls.enumerated() {
            if url.pathExtension.lowercased() == "docx" {
              note = tr("Converting with %@ (%@/%@)", preferred.rawValue, i + 1, urls.count)
              let result: WordResult
              do {
                result = try await convertDocument(url, preferred, i + 1, urls.count)
              } catch let error as WordExportFailure {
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
                guard alert.runModal() == .alertFirstButtonReturn else {
                  note = tr("Batch import canceled")
                  return
                }
                note = tr("Converting with LibreOffice…")
                result = try await convertDocument(url, .libre, i + 1, urls.count)
              }
              guard let pdf = PDFDocument(data: result.pdf) else {
                throw Problem(tr("Could not read the converted file."))
              }
              var source = Source(pdf, name: url.lastPathComponent)
              source.word = result.reference
              added.append(source)
              if result.reused { hits += 1 }
            } else {
              added.append(try Source(url: url))
            }
          }
          accept(added, external: external)
          note =
            hits > 0 ? tr("Cached DOCX files reused: %@", hits) : tr("DOCX conversion complete")
          if added.contains(where: { $0.word?.engine == .libre }) {
            note = tr("LibreOffice · Check page breaks")
          }
        } catch {
          self.error = error.localizedDescription
          note = tr("Import incomplete")
        }
      }
      return
    }
    var added = [Source]()
    for url in urls { attempt { added.append(try Source(url: url)) } }
    accept(added, external: external)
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
            advanced: advanced, thumbnails: thumbnails))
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
  func exportPDF() {
    guard canPrint else { return }
    let panel = NSSavePanel()
    panel.allowedContentTypes = [.pdf]
    panel.nameFieldStringValue = "TankPrint.pdf"
    guard panel.runModal() == .OK, let url = panel.url else { return }
    let output = only ? plan.faces : faces
    let sources = docs
    let options = o
    busy = true
    note = tr("Exporting PDF…")
    Task {
      defer { busy = false }
      do {
        try await Task.detached(priority: .userInitiated) {
          let temp = url.deletingLastPathComponent().appendingPathComponent(
            "." + UUID().uuidString + ".pdf")
          defer { try? FileManager.default.removeItem(at: temp) }
          try Renderer.write(sources, output, options, to: temp)
          guard rename(temp.path, url.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
          }
        }.value
        note = tr("Exported one PDF in reading order")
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
  let sendFile: (Submission, URL) throws -> Int32
  let controlJob: (JobAction, TrackedJob) throws -> Void
  private var preparationID: UUID?

  private func restoreBack() {
    guard recovery.exists else { return }
    do {
      let (record, files) = try recovery.restore()
      var front = TrackedJob(queue: record.request.queue, number: record.front, pass: .fronts)
      if record.front == 0 { front.state = .unknown }
      history.insert(front, at: 0)
      back = PendingBack(files: files, frontID: front.id, request: record.request)
      uncertainBack = record.sendingBack
    } catch {
      damagedRecovery = true
      self.error = error.localizedDescription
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
      if let i = history.firstIndex(where: { $0.id == back?.frontID }) { history[i].retry = nil }
      back = nil
      uncertainBack = false
      note = tr("Backs not sent")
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

  func forgetRetry(_ id: UUID) {
    guard !busy, let i = history.firstIndex(where: { $0.id == id }), history[i].canRetry else {
      return
    }
    history[i].retry = nil
  }

  func retry(_ id: UUID) {
    guard !busy, !damagedRecovery, back == nil,
      let index = history.firstIndex(where: { $0.id == id }),
      history[index].canRetry, let saved = history[index].retry
    else { return }
    let pass = history[index].pass
    busy = true
    Task {
      defer { busy = false }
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
    guard !busy else { return }
    if let pending = back {
      guard verified, frontJob?.state.allowsBack == true else { return }
      busy = true
      Task {
        defer { busy = false }
        do {
          try await submit(RetryData(request: pending.request, files: pending.files), pass: .backs)
        } catch { self.error = error.localizedDescription }
      }
      return
    }
    guard !verified else { return }
    guard canSubmit else {
      error = tr("Select an available print queue first.")
      return
    }
    prepare(plan, submission, docs)
  }

  private func prepare(_ job: Plan, _ request: Submission, _ sources: [Source]) {
    busy = true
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
        busy = false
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
        note = tr("Submission failed. Check the print queue before retrying.")
      }
    }
  }

  private func submit(_ data: RetryData, pass: TrackedJob.Pass) async throws {
    let request = data.request
    let files = data.files
    let send = sendFile
    let store = recovery
    let pending = pass == .backs && back != nil
    note = tr("Submitting to CUPS…")
    if pass == .fronts {
      try await Task.detached { try store.stage(files, request) }.value
    } else if pending {
      var record = try store.read()
      record.sendingBack = true
      try store.save(record)
      uncertainBack = true
    }
    let number: Int32
    do {
      number = try await Task.detached {
        try send(request, pass == .backs ? files.back : files.front)
      }.value
    } catch {
      if pass == .fronts {
        if error is QueueUnavailable { clearRecovery() } else { restoreBack() }
      }
      note = tr("Submission failed. Check the print queue before retrying.")
      throw error
    }
    let record = TrackedJob(queue: request.queue, number: number, pass: pass, retry: data)
    history.insert(record, at: 0)
    if pass == .fronts {
      uncertainBack = false
      back = PendingBack(files: files, frontID: record.id, request: request)
      attempt { try store.save(.init(request: request, front: number)) }
    } else if pending {
      back = nil
      uncertainBack = false
      clearRecovery()
      if request.calibrationTrial == true {
        trialQueue = request.queue
        showCalibration = true
      }
    }
    note = tr("Sent to print queue") + " #\(number)"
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
