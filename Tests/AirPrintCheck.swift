import PDFKit
import UniformTypeIdentifiers

// This executable has no UIKit or CUPS driver. Inspect the final PDF at
// both hand-offs, not just the planning metadata.
private final class FakeAirPrint: AirPrintDriver, @unchecked Sendable {
  enum Failure { case none, refused, lost }
  let printer = SavedAirPrintPrinter(urlString: "ipps://fixture.invalid/print",
    name: "Simulated", makeAndModel: "Test", supportsDuplex: true)
  private let lock = NSLock()
  private var failure = Failure.none
  private var direct = [[Int?]]()
  var packets: [[Int?]] { lock.withLock { direct } }
  @MainActor var panels = [[Int?]]()
  func failNext(_ value: Failure) { lock.withLock { failure = value } }

  @MainActor func pickPrinter(current: URL?) async -> SavedAirPrintPrinter? { printer }
  func contact(url: URL, timeout: Double) -> AirPrintContactResult {
    AirPrintContactResult(reachable: true, name: printer.name,
      makeAndModel: printer.makeAndModel, supportsDuplex: true)
  }

  func read(_ packet: AirPrintPacket, _ request: Submission) throws -> [Int?] {
    let pdf = CGPDFDocument(packet.url as CFURL)!
    precondition(packet.pages == pdf.numberOfPages)
    let cell = request.options.slots[0]
    let scale = max(240 / cell.width, 320 / cell.height)
    let transform = CGAffineTransform(translationX: 120, y: 160)
      .scaledBy(x: scale, y: scale).translatedBy(x: -cell.midX, y: -cell.midY)
    return try (1...pdf.numberOfPages).map { n in
      let page = pdf.page(at: n)!
      let label = try PhysicalPrinterPDF.decode(page, transform: transform)
      if label == nil {
        let ink = CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8,
          bytesPerRow: 16, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
        ink.setFillColor(gray: 1, alpha: 1)
        ink.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        ink.scaleBy(x: 2, y: 2)
        ink.translateBy(x: -request.options.area.minX, y: -request.options.area.minY)
        ink.drawPDFPage(page)
        let pixels = UnsafeBufferPointer(start: ink.data!.assumingMemoryBound(to: UInt8.self), count: 256)
        precondition(pixels.contains { $0 < 128 } == (request.padding == .mark))
      }
      return label.map { ($0.document - 1) * 1000 + $0.page }
    }
  }

  func printPDF(to url: URL, packet: AirPrintPacket, request: Submission, attempt: UUID?)
    throws -> AirPrintPaperMatch?
  {
    precondition(url == printer.url && request.queue == printer.urlString)
    let pages = try read(packet, request)
    try lock.withLock {
      defer { failure = .none }
      if failure == .refused { throw SubmissionBlock.unavailable }
      direct.append(pages)
      if failure == .lost { throw Problem("Lost receipt") }
    }
    return nil
  }

  @MainActor func presentSystemPrintSheet(packet: AirPrintPacket, request: Submission, attempt: UUID?)
    async throws -> Bool
  {
    panels.append(try read(packet, request))
    return true
  }
}

@main struct AirPrintCheck {
  static func original(_ doc: Int, _ count: Int) throws -> Source {
    let labels = (1...count).map { PhysicalPrinterPDF.Label(document: doc, page: $0) }
    return Source(PDFDocument(data: try PhysicalPrinterPDF.generate(labels))!)
  }

  @MainActor static func idle(_ model: iPadModel) async throws {
    for _ in 0..<1500 {
      if !model.busy && !model.pickingPrinter && !model.jobs.checkingJobs && !model.device.refreshing {
        return
      }
      try await Task.sleep(for: .milliseconds(5))
    }
    throw Problem("Timed out: " + model.errorText)
  }

  @MainActor static func main() async throws {
    let root = try PrintFiles()
    defer { withExtendedLifetime(root) {} }
    let store = RecoveryStore(folder: root.folder.appendingPathComponent("Pending"))
    let suite = UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let driver = FakeAirPrint()
    @MainActor func open() -> iPadModel {
      iPadModel(recovery: store, driver: driver, context: WorkspaceContext(defaults: defaults))
    }
    var model = open()
    model.pickPrinter()
    try await idle(model)
    model.document.docs = [try original(1, 3), try original(2, 2)]
    for item in Preset.standard {
      model.usePreset(item)
      model.openPrintReview()
      let r = model.reviewSnapshot!
      precondition(r.airPrintCheck().errors.isEmpty, item.name)
      _ = try r.inputs.job.checkedArguments(model.device.capabilities)
    }
    let desktop = Preset(name: "Mac", settings: Options(color: 3, duplex: 4, optimize: 1,
      intent: 1, stock: Paper(id: "desktop", width: 14800, height: 21000),
      mediaType: "glossy", dpi: "1200dpi", feed: "tray-2"), queue: "CUPS")
    try model.context.settings.importPresets(JSONEncoder().encode([desktop]))
    model.usePreset(desktop)
    precondition(model.document.o.selectedPaper == Paper.legacy[2] && model.document.o.color == 1)
    precondition(model.presets.last?.settings == desktop.settings && !model.device.adjustment.isEmpty)
    _ = try model.makeSubmission().checkedArguments(model.device.capabilities)
    precondition(AirPrintBackend.draft(desktop.settings, supportsDuplex: false).manual)
    print("PASS AirPrint seven presets, desktop JSON adaptation, original retained")

    @MainActor func review(_ duplex: Int, _ copies: Int) -> ReviewSnapshot {
      model.document.o = Options(color: 0, duplex: duplex)
      model.document.copies = copies
      model.openPrintReview()
      return model.reviewSnapshot!
    }
    for mode in [0, 3, 4] {
      model.padding = mode == 4 ? .mark : .blank
      let r = review(mode, 2)
      precondition(r.inputs.job.padding == (mode == 4 ? .mark : .blank))
      let one: [Int?] = mode == 0 ? [1, 2, 3, 1001, 1002] : [1, 2, 3, nil, 1001, 1002]
      await model.printViaSystemSheet(r)
      model.confirmAndPrint(r)
      try await idle(model)
      precondition(driver.panels.last == one + one && driver.packets.last == one + one)
    }
    model.document.docs = [try original(1, 1)]
    let one = review(1, 3)
    await model.printViaSystemSheet(one)
    model.confirmAndPrint(one)
    try await idle(model)
    precondition(driver.panels.last == [1, 1, 1] && driver.packets.last == [1, 1, 1])
    print("PASS AirPrint panel/direct PDF pixels, both edges, cross-file padding and marks, single-pass copies")

    model.document.docs = [try original(1, 4)]
    let stale = review(1, 1)
    await model.printViaSystemSheet(stale)
    precondition(driver.panels.count == 4)
    model.compensateAirPrintReverse = false
    model.confirmAndPrint(stale)
    precondition(!model.busy && driver.packets.count == 4)
    model.compensateAirPrintReverse = true
    driver.failNext(.refused)
    model.confirmAndPrint(review(1, 1))
    try await idle(model)
    precondition(!store.exists && driver.packets.count == 4)
    driver.failNext(.lost)
    model.confirmAndPrint(review(1, 1))
    try await idle(model)
    precondition(driver.packets.last == [2, 4] && model.activeConfirmationJob?.number == 0)
    model.compensateAirPrintReverse = false
    model = open()
    await Task.yield()
    try await idle(model)
    let first = model.activeConfirmationJob!
    let task = model.jobs.back!.taskID
    model.continueSecondPass(task: task, manuallyVerified: true)
    precondition(!model.busy && driver.packets.count == 5)
    model.confirmAirPrintPassExited(first)
    try await idle(model)
    precondition(model.jobs.frontJob?.state == .completed)
    driver.failNext(.lost)
    model.continueSecondPass(task: task, manuallyVerified: false)
    try await idle(model)
    precondition(driver.packets.last == [1, 3] && model.activeConfirmationJob?.number == 0)
    model.confirmAirPrintPassExited(first)
    precondition(!model.busy && driver.packets.count == 6)
    model.confirmAirPrintPassExited(model.activeConfirmationJob!)
    try await idle(model)
    precondition(!store.exists && driver.packets.count == 6)
    print("PASS AirPrint two-pass panel blocked, stale review, refusal, frozen reversal and lost receipts")

    model.document.docs = [try original(1, 19)]
    model.confirmAndPrint(review(1, 1))
    try await idle(model)
    let main = model.activeConfirmationJob!
    let counts = model.jobs.journal!.airPrintCounts(for: main.attemptID)!
    precondition(counts.sheets == 10 && counts.blanks == 1)
    model.compensateAirPrintReverse = true
    model.reportAirPrintPassInterrupted(main)
    try await idle(model)
    let before = model.jobs.journal!
    model.proceedContinuation(.confirm(try before.checkpoint(prefix: 4, damaged: [], kept: [])), from: before)
    guard case .send(let work) = model.jobs.continuationAction else { fatalError("No work") }
    driver.failNext(.lost)
    model.proceedContinuation(.send(work), from: model.jobs.journal!)
    try await idle(model)
    precondition(driver.packets.last == [12, 10, 8, 6, 4, 2])
    model = open()
    await Task.yield()
    try await idle(model)
    let lost = model.activeConfirmationJob!
    let remainder = model.jobs.journal!.airPrintCounts(for: lost.attemptID)!
    precondition(lost.number == 0 && remainder.sheets == 6 && remainder.blanks == 0)
    model.reportAirPrintPassInterrupted(lost)
    try await idle(model)
    let next = model.jobs.journal!
    model.proceedContinuation(.confirm(try next.checkpoint(prefix: 5, damaged: [5], kept: [6])), from: next)
    guard case .send(let repair) = model.jobs.continuationAction else { fatalError("No repair") }
    model.proceedContinuation(.send(repair), from: model.jobs.journal!)
    try await idle(model)
    let repaired = model.jobs.journal!
    precondition(repaired.airPrintCounts(for: repaired.activeAttempt!.id)?.sheets == 1)
    precondition(driver.packets.count == 9 && driver.packets.last == [10])
    model.discardRecovery()
    print("PASS AirPrint 10 → 6 → 1 sheet confirmations, interrupted continuation after restart, no replay")

    model.document.docs = [try original(1, 4)]
    let legacy = review(1, 1)
    var request = legacy.inputs.job
    request.airPrintReverse = nil
    let files = try PrintFiles()
    let pair = try files.render(legacy.plan, sources: legacy.docs, store: store)!
    let staged = try store.stage(pair, request)
    model = open()
    await Task.yield()
    try await idle(model)
    precondition(model.jobs.back?.request.airPrintReverse == nil)
    model.jobs.pinAirPrintOrder(true, task: staged.taskID)
    model.jobs.pinAirPrintOrder(false, task: staged.taskID)
    let pinned = try store.read()
    precondition(pinned.request.airPrintReverse == true && driver.packets.count == 9)
    model.discardRecovery()
    print("PASS AirPrint legacy recovery: one explicit reversal choice, no submission")

    let expired = AirPrintReply<Int>()
    precondition((try? expired.wait(seconds: 0.001)) == nil && !expired.begin())
    let lostReply = AirPrintReply<Int>()
    precondition(lostReply.begin() && !lostReply.begin())
    do {
      _ = try lostReply.wait(seconds: 0.001)
      fatalError("No deadline")
    } catch is Problem {}
    precondition(!lostReply.finish(.success(42)))
    let immediate = AirPrintReply<Int>()
    precondition(immediate.finish(.success(7)) && !immediate.finish(.success(8)))
    let result = try await immediate.value(seconds: 1)
    precondition(result == 7)
    print("PASS AirPrint timeout before/after dispatch, late and duplicate callbacks")

    let batch = DocumentImporter.DropBatch(count: 4)
    let a = try original(1, 1), b = try original(2, 2)
    batch.store(.init(sources: [b]), at: 3)
    batch.store(.init(failures: ["bad"]), at: 2)
    batch.store(.init(wordFiles: ["word"]), at: 1)
    batch.store(.init(sources: [a]), at: 0)
    let outcome = batch.outcome
    precondition(outcome.sources.map(\.id) == [a.id, b.id])
    precondition(outcome.failures == ["bad"] && outcome.wordFiles == ["word"])
    model.clearDocuments()
    try b.document.dataRepresentation()!.write(to: root.front)
    let file = NSItemProvider(item: root.front as NSURL, typeIdentifier: UTType.fileURL.identifier)
    let slow = NSItemProvider()
    let data = a.document.dataRepresentation()!
    slow.registerDataRepresentation(forTypeIdentifier: UTType.pdf.identifier, visibility: .all) { done in
      DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { done(data, nil) }
      return nil
    }
    let bad = NSItemProvider(item: NSData(), typeIdentifier: UTType.pdf.identifier)
    precondition(model.handleDrop(providers: [slow, bad, file]))
    try await idle(model)
    precondition(model.showImportFailure && model.document.docs.map { $0.document.pageCount } == [1, 2])
    model.clearDocuments()
    print("PASS AirPrint mixed URL and delayed data drops, partial failures, stable order")
  }
}
