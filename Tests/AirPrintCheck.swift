import PDFKit
import UniformTypeIdentifiers

// This executable has no UIKit or CUPS driver. Inspect the final PDF at
// both hand-offs, not just the planning metadata.
private final class DirectProbe: @unchecked Sendable {
  enum Stage { case page, beforeHandoff, afterHandoff, contact }
  private let lock = NSLock()
  private var expected: Stage?, active: Stage?
  private let resume = DispatchSemaphore(value: 0)
  private var outputs = [URL]()
  func arm(_ stage: Stage) { lock.withLock { expected = stage; active = nil } }
  func pause(_ stage: Stage) {
    let stop = lock.withLock { () -> Bool in
      guard expected == stage else { return false }
      expected = nil; active = stage; return true
    }
    if stop {
      precondition(resume.wait(timeout: .now() + 10) == .success, "blocked fixture not released")
      lock.withLock { active = nil }
    }
  }
  func release() { resume.signal() }
  func wait(_ stage: Stage) async throws {
    for _ in 0..<1000 {
      if lock.withLock({ active == stage }) { return }
      try await Task.sleep(for: .milliseconds(4))
    }
    throw Problem("Direct AirPrint did not reach \(stage)")
  }
  func makeFiles() throws -> PrintFiles {
    let files = try PrintFiles()
    lock.withLock { outputs.append(files.folder) }
    return files
  }
  var cleaned: Bool { lock.withLock { outputs.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) } } }
}

private final class FakeAirPrint: AirPrintDriver, @unchecked Sendable {
  enum Failure { case none, refused, lost, holdAfterTimeout }
  let probe = DirectProbe()
  private var entered = 0
  private var heldPacket: AirPrintPacket?
  var invocations: Int { lock.withLock { entered } }
  var heldURL: URL? { lock.withLock { heldPacket?.url } }
  func finishLateCallback() { lock.withLock { heldPacket = nil } }
  let printer = SavedAirPrintPrinter(urlString: "ipps://fixture.invalid/print",
    name: "Simulated", makeAndModel: "Test", supportsDuplex: true)
  private let lock = NSLock()
  private var failure = Failure.none
  private var direct = [[Int?]]()
  var packets: [[Int?]] { lock.withLock { direct } }
  @MainActor var panels = [[Int?]]()
  func failNext(_ value: Failure) { lock.withLock { failure = value } }

  @MainActor var nextPickerResult: AirPrintPickerResult?
  @MainActor var pickerInputs: [URL?] = []
  private var reachable = true
  private var contacts: [URL] = []
  var contacted: [URL] { lock.withLock { contacts } }
  func setReachable(_ value: Bool) { lock.withLock { reachable = value } }
  @MainActor func pickPrinter(current: URL?) async -> AirPrintPickerResult {
    pickerInputs.append(current)
    defer { nextPickerResult = nil }
    return nextPickerResult ?? .selected(printer)
  }
  func contact(url: URL, timeout: Double) -> AirPrintContactResult {
    let connected = lock.withLock { contacts.append(url); return reachable }
    probe.pause(.contact)
    return AirPrintContactResult(reachable: connected, name: nil, makeAndModel: nil, supportsDuplex: true)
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

  func printPDF(to url: URL, packet: AirPrintPacket, request: Submission, attempt: UUID?,
    authorizeHandoff: AirPrintHandoff) throws -> AirPrintPaperMatch?
  {
    precondition(url == printer.url && request.queue == printer.urlString)
    let response = lock.withLock { () -> Failure in
      entered += 1
      defer { failure = .none }
      return failure
    }
    let pages = try read(packet, request)
    probe.pause(.beforeHandoff)
    if response == .refused { throw SubmissionBlock.unavailable }
    try authorizeHandoff()
    lock.withLock {
      direct.append(pages)
      if response == .holdAfterTimeout { heldPacket = packet } // models PrintKit's late callback
    }
    probe.pause(.afterHandoff)
    if response == .lost || response == .holdAfterTimeout { throw Problem("Lost receipt") }
    return nil
  }

  @MainActor func presentSystemPrintSheet(packet: AirPrintPacket, request: Submission, attempt: UUID?)
    async throws -> Bool
  {
    panels.append(try read(packet, request))
    return true
  }
}

// Withhold a provider's callback until the test releases it. The test can
// close the window and start another import while the previous provider hangs.
private final class ControlledDrop: @unchecked Sendable {
  private let lock = NSLock()
  private var done: ((Data?, Error?) -> Void)?
  let progress = Progress(totalUnitCount: 1)

  var waiting: Bool { lock.withLock { done != nil } }

  func provider() -> NSItemProvider {
    let provider = NSItemProvider()
    provider.registerDataRepresentation(forTypeIdentifier: UTType.pdf.identifier, visibility: .all) { callback in
      self.lock.withLock { self.done = callback }
      return self.progress
    }
    return provider
  }

  func finish(_ data: Data) {
    let callback = lock.withLock {
      let callback = done
      done = nil
      return callback
    }
    callback?(data, nil)
  }
}

private final class CopyCancelProbe: @unchecked Sendable {
  private let lock = NSLock()
  private var reads = 0
  var count: Int { lock.withLock { reads } }
  func space(_ batch: DocumentImporter.DropBatch) -> PrintSpace {
    PrintSpace(available: { [self] _ in
      let n = lock.withLock { reads += 1; return reads }
      if n == 2 { batch.cancel() }
      return .max
    })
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

  @MainActor private static func waitUntil(_ ready: () -> Bool) async throws {
    for _ in 0..<1000 {
      if ready() { return }
      try await Task.sleep(for: .milliseconds(5))
    }
    throw Problem("Controlled drop did not reach the expected state")
  }

  @MainActor private static func checkDropCancellation(_ model: iPadModel, root: PrintFiles) async throws {
    let a = try original(1, 1)
    let b = try original(2, 2)
    let data = a.pdfData()!
    try b.pdfData()!.write(to: root.front)
    func names() -> Set<String> {
      Set((try? FileManager.default.contentsOfDirectory(atPath: DocumentImporter.importsDirectory.path)) ?? [])
    }
    let before = names()
    let stalled = ControlledDrop()
    let file = NSItemProvider(item: root.front as NSURL, typeIdentifier: UTType.fileURL.identifier)
    let batch = DocumentImporter.loadDrop([file, stalled.provider()]) { _ in
      preconditionFailure("Canceled transfer published a result")
    }
    try await waitUntil { batch.finishedCount == 1 && stalled.waiting }
    precondition(names().count == before.count + 1)
    batch.cancel() // Do not release the stalled provider first.
    precondition(names() == before && batch.takeOutcome() == nil && batch.finishedCount == 0)
    batch.cancel()
    // Late callbacks, even those that have already finished copying, must
    // dispose their private output without waiting for the other provider.
    let late = try DocumentImporter.importFile(root.front, named: "late.pdf")
    batch.store(.init(sources: [late]), at: 0)
    precondition(names() == before)
    stalled.finish(data)

    // Swift task itself is NOT canceled: the synchronous per-chunk token
    // must stop the provider at the first disk budget recheck.
    try Data(repeating: 0x61, count: 2 * 1024 * 1024).write(to: root.back)
    let interrupted = DocumentImporter.DropBatch(count: 2)
    let probe = CopyCancelProbe()
    let progress = Progress(totalUnitCount: 1)
    interrupted.register(progress, at: 1)
    do {
      _ = try DocumentImporter.importFile(root.back, named: "partial.pdf",
        space: probe.space(interrupted), checkCancellation: interrupted.checkCancellation)
      preconditionFailure("Canceled provider continued copying")
    } catch is CancellationError {}
    precondition(probe.count == 2 && progress.isCancelled && names() == before)

    // UI integration: close a window while a provider waits, start a new
    // request immediately, then let the earlier provider respond.
    let hanging = ControlledDrop()
    precondition(model.handleDrop(providers: [hanging.provider()]))
    try await waitUntil { hanging.waiting }
    model.windowDidClose()
    precondition(!model.busy)
    let new = NSItemProvider(item: root.front as NSURL, typeIdentifier: UTType.fileURL.identifier)
    precondition(model.handleDrop(providers: [new]))
    try await idle(model)
    precondition(model.document.docs.map(\.pageCount) == [2])
    hanging.finish(data)
    try await Task.sleep(for: .milliseconds(150))
    precondition(!model.busy && model.document.docs.map(\.pageCount) == [2])
    model.clearDocuments()
    precondition(names() == before)
    print("PASS AirPrint drop cancellation: immediate cleanup before pending provider finishes, per-chunk cancellation, late callbacks isolated from next window")
  }

  @MainActor private static func checkReviewLifecycle(_ model: iPadModel, driver: FakeAirPrint, root: PrintFiles) async throws {
    let documents = model.document.docs
    let beforeDirect = driver.packets.count, beforePanels = driver.panels.count
    let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
    var held = try original(1, 2)
    held.external = ExternalSource(url: root.front, verify: {
      precondition(!Thread.isMainThread, "iPad preflight must never block UIKit")
      entered.signal()
      precondition(release.wait(timeout: .now() + 10) == .success, "main actor could not release worker")
    }, payload: 0)
    func startedNow() -> Bool { entered.wait(timeout: .now()) == .success }
    func waitForRead() async throws {
      for _ in 0..<1000 {
        if startedNow() { return }
        try await Task.sleep(for: .milliseconds(3))
      }
      throw Problem("preflight did not start")
    }

    model.document.docs = [held]
    model.document.o = Options(color: 0, duplex: 0)
    model.document.copies = 1
    model.openPrintReview()
    let first = model.reviewSnapshot!
    let dismissed = Task { try await first.airPrintPreflight() }
    try await waitForRead()
    dismissed.cancel()
    do { _ = try await dismissed.value; throw Problem("dismissed review returned a result") }
    catch is CancellationError {}
    // The worker is still blocked here. The canceled view did not wait for PDFKit.
    release.signal()

    let stale = Task { await model.confirmAndPrint(first) }
    try await waitForRead()
    model.document.copies = 2
    release.signal()
    await stale.value
    precondition(driver.packets.count == beforeDirect && !model.busy)

    // Exercise the actual post-dismiss path, including its short UIKit handoff.
    model.openPrintReview()
    model.queueSystemSheetAfterReviewDismiss(model.reviewSnapshot!)
    model.runPendingReviewAction()
    try await waitForRead()
    model.windowDidClose()
    release.signal()
    try await Task.sleep(for: .milliseconds(100))
    precondition(driver.panels.count == beforePanels && driver.packets.count == beforeDirect)
    precondition(!model.busy && !model.showPrintReview && model.reviewSnapshot == nil)

    model.document.docs = documents
    model.preparePDFExport()
    try await idle(model)
    guard let url = model.exportedPDF?.fileURL, FileManager.default.fileExists(atPath: url.path)
    else { throw Problem("export did not stage its file") }
    model.windowDidClose()
    precondition(!FileManager.default.fileExists(atPath: url.path) && model.exportedPDF == nil)
    print("PASS iPad background preflight, immediate cancellation, changed draft rejection, closed-window panel suppression and export cleanup")
  }

  @MainActor private static func checkDiagnosticPrivacy(
    _ model: iPadModel, root: URL, driver: FakeAirPrint,
    log: AppLog, defaults: UserDefaults
  ) throws {
    let marker = "/Users/PrivateWard42/private-chart42.pdf"
    // The injected log store lives under our private temp folder, never in the user's actual cache.
    let oldLog = log.legacyURL!
    try Data(("ipps://fixture.invalid/private?token=token42 " + marker).utf8).write(to: oldLog)
    let countsKey = "TankPrint.diagnosticEventCounts.v1"
    defaults.set(["preflightBlocked": 2, marker: 100, "pickerBusy": "token42"], forKey: countsKey)
    let privatePreset = Preset(
      name: "PrivatePreset42", settings: Options(duplex: 1, feed: "privateTray42"),
      queue: driver.printer.urlString)
    try model.context.settings.importPresets(JSONEncoder().encode([privatePreset]))
    model.preparePresetExport()
    let backups = try JSONDecoder().decode([Preset].self, from: model.presetExportDoc!.data)
    precondition(backups.contains(privatePreset))
    model.errorMessage = marker
    let copy = model.diagnosticCopy()
    let exported = root.appendingPathComponent("Shared-Diagnostics.txt")
    try DiagnosticTextFile(copy).contents.write(
      to: exported, options: .atomic, originalContentsURL: nil)
    let contents = try Data(contentsOf: exported)
    precondition(contents == Data(copy.text.utf8))
    precondition(copy.text.contains("iPadOS") && copy.text.contains("preflightBlocked: 2"))
    for secret in [
      marker, driver.printer.name, driver.printer.urlString, "fixture.invalid", "token42",
      "private-chart42",
      privatePreset.name, "privateTray42",
    ] {
      precondition(!copy.text.contains(secret), "Sensitive value in diagnostic copy")
    }
    log.record(.preflightBlocked)
    precondition(
      model.diagnosticCopy().text.contains("preflightBlocked: 3")
        && copy.text.contains("preflightBlocked: 2"))
    model.clearDiagnosticLog()
    precondition(log.counts().isEmpty && !FileManager.default.fileExists(atPath: oldLog.path))
    model.errorMessage = nil
    model.showPresetExporter = false
    print("PASS P2-4 iPadOS: old logs and unknown fields excluded, byte-identical export, backup restorable, clear works")
  }

  @MainActor private static func checkDirectHandoff(_ root: PrintFiles) async throws {
    let suite = UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = RecoveryStore(folder: root.folder.appendingPathComponent("direct-gate"))
    let driver = FakeAirPrint(), probe = driver.probe
    let worker = AirPrintPacket.DirectPreparation(makeFiles: { try probe.makeFiles() },
      didWrite: { if $0 == 1 { probe.pause(.page) } })
    let model = iPadModel(recovery: store, driver: driver, context: WorkspaceContext(defaults: defaults),
      directPreparation: worker)
    model.pickPrinter()
    try await idle(model)
    model.compensateAirPrintReverse = true
    model.document.docs = [try original(1, 4)]
    func submit(_ duplex: Int, _ copies: Int) async throws -> UUID {
      model.document.o = Options(color: 0, duplex: duplex)
      model.document.copies = copies
      model.openPrintReview()
      guard let review = model.reviewSnapshot else { throw Problem("No direct review") }
      await model.confirmAndPrint(review)
      return review.plan.task
    }

    probe.arm(.page)
    let initial = try await submit(0, 3)
    try await probe.wait(.page)
    precondition(model.jobs.preparationID == initial && driver.invocations == 0)
    model.jobs.cancelPreparation(initial)
    probe.release()
    try await idle(model)
    precondition(probe.cleaned && driver.invocations == 0 && model.jobs.history.isEmpty && !store.exists)
    precondition(model.errorText.isEmpty && model.displayNote == tr("Preparation canceled"))
    _ = try await submit(0, 3)
    try await idle(model)
    precondition(driver.packets == [Array(repeating: [1, 2, 3, 4], count: 3).flatMap { $0 }])
    print("PASS direct copy expansion canceled mid-page stream through the model: zero driver calls, clean retry")

    probe.arm(.page)
    _ = try await submit(1, 1)
    try await probe.wait(.page)
    let before = driver.invocations
    model.windowDidClose()
    probe.release()
    try await idle(model)
    precondition(driver.invocations == before && probe.cleaned && !store.exists && model.jobs.back == nil)

    // The identity can change during slow PrintKit validation, after the packet
    // is ready but before UIKit is allowed to create a job.
    probe.arm(.beforeHandoff)
    let beforeSwap = driver.packets.count
    let pending = try await submit(0, 1)
    try await probe.wait(.beforeHandoff)
    precondition(model.jobs.preparationID == pending)
    var replacement = driver.printer
    replacement.makeAndModel = "Replacement at same queue URL"
    model.airPrint.savePrinter(replacement)
    probe.release()
    try await idle(model)
    precondition(driver.packets.count == beforeSwap && !store.exists)
    model.airPrint.savePrinter(driver.printer)

    probe.arm(.afterHandoff)
    let previousRows = model.jobs.history.count
    let sent = try await submit(0, 1)
    try await probe.wait(.afterHandoff)
    precondition(model.jobs.preparationID == nil && driver.packets.count == beforeSwap + 1)
    model.jobs.cancelPreparation(sent)
    model.windowDidClose()
    probe.release()
    try await idle(model)
    precondition(model.jobs.history.count == previousRows + 1 && (model.jobs.history.first?.number ?? 0) > 0)
    print("PASS direct reversed first pass closes without sending; final identity gate rejects replacement; sent job cannot be canceled")

    // Passthrough has no conversion owner. PrintKit may retain its callback
    // after timeout; it must own the precise front/back file as long as needed.
    driver.failNext(.holdAfterTimeout)
    _ = try await submit(0, 1)
    try await idle(model)
    guard let url = driver.heldURL, CGPDFDocument(url as CFURL)?.numberOfPages == 4 else {
      throw Problem("Timed-out print packet lost its source owner")
    }
    driver.finishLateCallback()
    precondition(!FileManager.default.fileExists(atPath: url.path))
    print("PASS direct passthrough survives missing receipt until late callback releases its file")

    // A contradictory first-pass receipt must invalidate the *in-flight*
    // preparation of the second pass without reaching the driver.
    _ = try await submit(1, 1)
    try await idle(model)
    let front = model.activeConfirmationJob!
    model.confirmAirPrintPassExited(front)
    try await idle(model)
    let task = model.jobs.back!.taskID
    let prior = driver.invocations
    probe.arm(.page)
    model.continueSecondPass(task: task, manuallyVerified: false)
    try await probe.wait(.page)
    model.jobs.applyJobStates([front.queue: [front.number: .aborted]], to: [front.id], recheck: true)
    probe.release()
    try await idle(model)
    precondition(driver.invocations == prior && probe.cleaned && store.exists)
    precondition(model.jobs.journal?.attempts.last(where: { $0.pass == .second })?.result == .blocked
      && (model.jobs.frontJob?.state == .aborted || model.jobs.backConflict))
    model.discardRecovery()
    print("PASS prior-pass conflict cancels direct second-pass transformation and preserves recovery")
  }

  // Force arbitrary return order without sleeping or relying on PDF render
  // duration. A canceled render deliberately ignores cancellation until released.
  @MainActor private final class PreviewGate {
    private var continuation: CheckedContinuation<Data, Error>?
    var entered: Bool { continuation != nil }
    func render(_ request: PreviewRequest) async throws -> Data {
      try await withCheckedThrowingContinuation { continuation = $0 }
    }
    func finish(_ result: Result<Data, Error>) {
      let pending = continuation
      continuation = nil
      pending!.resume(with: result)
    }
  }

  @MainActor private static func checkPickerLifecycle() async throws {
    let suite = UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let root = try PrintFiles(), driver = FakeAirPrint()
    let store = RecoveryStore(folder: root.folder.appendingPathComponent("picker-lifecycle"))
    let model = iPadModel(recovery: store, driver: driver, context: WorkspaceContext(defaults: defaults))
    model.document.docs = [try original(1, 4)]
    var other = driver.printer
    other = SavedAirPrintPrinter(urlString: "ipps://different.invalid/print", name: "Different fixture",
      makeAndModel: "Fixture", supportsDuplex: false)
    @MainActor func pick(_ result: AirPrintPickerResult) async throws {
      driver.nextPickerResult = result
      model.pickPrinter()
      try await idle(model)
    }
    precondition(model.device.printer == nil && !model.canReviewPrint && model.document.canPrint)
    for result in [AirPrintPickerResult.cancelled, .unavailable, .timedOut, .unreachable(other.url!)] {
      try await pick(result)
      precondition(model.airPrint.savedPrinter == nil && model.device.printer == nil && !model.canReviewPrint)
      precondition(model.printerGuidance != nil && driver.contacted.isEmpty)
      model.openPrintReview()
      precondition(model.reviewSnapshot == nil && !model.showPrintReview)
    }
    try await pick(.selected(driver.printer))
    precondition(model.airPrint.savedPrinter == driver.printer && model.device.deviceState == .ready && model.canReviewPrint)
    try await pick(.cancelled)
    precondition(model.airPrint.savedPrinter == driver.printer && model.device.deviceState == .ready)
    try await pick(.unreachable(other.url!))
    precondition(model.airPrint.savedPrinter == driver.printer && model.device.deviceState == .ready && model.printerGuidance != nil)
    model.openPrintReview()
    guard let stale = model.reviewSnapshot else { throw Problem("Missing ready review") }
    driver.setReachable(false)
    model.refreshPrinter()
    try await idle(model)
    precondition(model.airPrint.savedPrinter == driver.printer && model.airPrint.isOffline && !model.canReviewPrint)
    precondition(model.device.printer?.reportedOffline == true && model.device.deviceState == .unreachable && model.printerGuidance != nil)
    await model.confirmAndPrint(stale)
    await model.printViaSystemSheet(stale)
    precondition(driver.invocations == 0 && driver.panels.isEmpty && model.document.canPrint)
    // Same printer is retained and can reconnect; changing the picker selection
    // while a stale read is finishing cannot mark the replacement offline.
    driver.setReachable(true)
    model.refreshPrinter()
    try await idle(model)
    precondition(model.canReviewPrint && model.device.printer?.reportedOffline == false && driver.contacted.count == 2)
    try await pick(.unreachable(driver.printer.url!))
    precondition(model.airPrint.isOffline && model.device.deviceState == .unreachable && !model.canReviewPrint)
    driver.setReachable(false)
    driver.probe.arm(.contact)
    // Wait for the actual stale backend inspect to finish, not an arbitrary
    // sleep that could pass before the late contact result reaches the backend.
    let probeTransport = model.airPrint.makeQueueService().transport
    guard let originalDevice = model.device.printer else { throw Problem("Missing saved device") }
    let pending = Task.detached { probeTransport.inspect(originalDevice).0 == .unknown }
    try await driver.probe.wait(.contact)
    try await pick(.selected(other))
    try await pick(.selected(driver.printer))
    driver.probe.release()
    let staleRejected = await pending.value
    precondition(staleRejected && model.airPrint.savedPrinter == driver.printer && !model.airPrint.isOffline && model.canReviewPrint)
    precondition(driver.invocations == 0 && driver.panels.isEmpty && model.document.docs.count == 1)
    model.windowDidClose()
    print("PASS M4 selection/offline/reconnect: no default target, cancel/error preserve selection, explicit status probe, stale A-B-A rejected, zero print calls")
  }

  @MainActor private static func checkLargePreviewPublication() async throws {
    let source = try original(1, 2)
    let a = PreviewRequest(source, [0], Options())
    let b = PreviewRequest(source, [1], Options())
    let first = Data([1]), second = Data([2]), latestA = Data([3])
    let display = LargePreviewLoad()
    var current: PreviewRequest.Key? = a.key
    func entered(_ gate: PreviewGate) async throws {
      for _ in 0..<1000 {
        if gate.entered { return }
        await Task.yield()
      }
      throw Problem("Large preview fixture did not enter renderer")
    }
    func load(_ request: PreviewRequest, _ gate: PreviewGate) -> Task<Void, Never> {
      Task { await display.load(request, current: { current }, render: gate.render) }
    }
    func publish(_ request: PreviewRequest, _ bytes: Data) async {
      current = request.key
      await display.load(request, current: { current }, render: { _ in bytes })
    }
    for late: Result<Data, Error> in [.success(first), .failure(Problem("stale PDF decode")), .failure(CancellationError())] {
      current = a.key
      let gate = PreviewGate(), old = load(a, gate)
      try await entered(gate)
      await publish(b, second)
      old.cancel() // SwiftUI cancels on id change, even if its renderer is still running.
      gate.finish(late)
      await old.value
      precondition(display.data(for: b.key) == second && display.data(for: a.key) == nil)
    }

    // Reusing the same key must still invalidate the original render.
    current = a.key
    let gate = PreviewGate(), old = load(a, gate)
    try await entered(gate)
    await publish(b, second)
    await publish(a, latestA)
    gate.finish(.success(first))
    await old.value
    precondition(display.data(for: a.key) == latestA)

    // Clear data for an actual current failure; a closed/missing page also clears
    // the display, and late completion cannot reintroduce the deleted page.
    await display.load(a, current: { current }, render: { _ in throw Problem("current") })
    precondition(display.data(for: a.key) == nil && display.error(for: a.key) == "current")
    await display.load(a, current: { current }, render: { _ in Data(count: 32 * 1024 * 1024 + 1) })
    precondition(display.data(for: a.key) == nil && display.error(for: a.key) != nil)
    precondition(LargePreviewLoad.destination(" 4096 ", count: 4096) == 4095
      && LargePreviewLoad.destination("1", count: 4096) == 0
      && LargePreviewLoad.destination("0", count: 4096) == nil
      && LargePreviewLoad.destination("4097", count: 4096) == nil
      && LargePreviewLoad.destination("1", count: 0) == nil
      && LargePreviewLoad.destination("9999999999999999999999", count: 4096) == nil)
    let closingGate = PreviewGate(), closing = load(a, closingGate)
    try await entered(closingGate)
    current = nil
    await display.load(nil, current: { current }, render: { _ in preconditionFailure("Empty preview rendered") })
    closing.cancel()
    closingGate.finish(.success(first))
    await closing.value
    precondition(display.data(for: a.key) == nil && display.data(for: nil) == nil)
    await publish(b, second)
    precondition(display.data(for: b.key) == second)
    print("PASS iPad large preview: late success/failure/cancel, A-B-A revision, current failure and closed-page clearing")
  }

  @MainActor static func main() async throws {
    if CommandLine.arguments.count == 3 {
      let directory = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
      switch CommandLine.arguments[1] {
      case "--fixtures": try AirPrintResources.fixtures(at: directory)
      case "--large": try AirPrintResources.stress("large", at: directory)
      case "--preview-large": try await AirPrintResources.previewLarge(at: directory)
      case "--photo": try AirPrintResources.stress("photo", at: directory)
      case "--png-fixtures": try PNGResources.fixtures(at: directory)
      case "--png-profile": try PNGResources.imageChecks(at: directory)
      case "--png-alpha": try PNGResources.stress("png-alpha", at: directory)
      case "--png": try PNGResources.stress("png", at: directory)
      case "--heic": try PNGResources.stress("heic", at: directory)
      default: throw Problem("Unknown resource test")
      }
      return
    }
    try await checkLargePreviewPublication()
    try await checkPickerLifecycle()
    let root = try PrintFiles()
    defer { withExtendedLifetime(root) {} }
    try await checkDirectHandoff(root)
    let store = RecoveryStore(folder: root.folder.appendingPathComponent("Pending"))
    let suite = UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let driver = FakeAirPrint()
    let log = AppLog(suiteName: suite, legacyURL: root.folder.appendingPathComponent("old-diag.log"))
    @MainActor func open() -> iPadModel {
      iPadModel(recovery: store, driver: driver, context: WorkspaceContext(defaults: defaults), diagnosticLog: log)
    }
    var model = open()
    model.pickPrinter()
    try await idle(model)
    model.document.docs = [try original(1, 3), try original(2, 2)]
    try await checkReviewLifecycle(model, driver: driver, root: root)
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
    try checkDiagnosticPrivacy(model, root: root.folder, driver: driver, log: log, defaults: defaults)

    @MainActor func review(_ duplex: Int, _ copies: Int) -> ReviewSnapshot {
      model.document.o = Options(color: 0, duplex: duplex)
      model.document.copies = copies
      model.openPrintReview()
      return model.reviewSnapshot!
    }
    try await AirPrintResources.failures(panel: review(0, 3))
    for mode in [0, 3, 4] {
      model.padding = mode == 4 ? .mark : .blank
      let r = review(mode, 2)
      precondition(r.inputs.job.padding == (mode == 4 ? .mark : .blank))
      let one: [Int?] = mode == 0 ? [1, 2, 3, 1001, 1002] : [1, 2, 3, nil, 1001, 1002]
      await model.printViaSystemSheet(r)
      await model.confirmAndPrint(r)
      try await idle(model)
      precondition(driver.panels.last == one + one && driver.packets.last == one + one)
    }
    model.document.docs = [try original(1, 1)]
    let one = review(1, 3)
    await model.printViaSystemSheet(one)
    await model.confirmAndPrint(one)
    try await idle(model)
    precondition(driver.panels.last == [1, 1, 1] && driver.packets.last == [1, 1, 1])
    print("PASS AirPrint panel/direct PDF pixels, both edges, cross-file padding and marks, single-pass copies")

    model.document.docs = [try original(1, 4)]
    let stale = review(1, 1)
    await model.printViaSystemSheet(stale)
    precondition(driver.panels.count == 4)
    model.compensateAirPrintReverse = false
    await model.confirmAndPrint(stale)
    precondition(!model.busy && driver.packets.count == 4)
    model.compensateAirPrintReverse = true
    driver.failNext(.refused)
    await model.confirmAndPrint(review(1, 1))
    try await idle(model)
    precondition(!store.exists && driver.packets.count == 4)
    driver.failNext(.lost)
    await model.confirmAndPrint(review(1, 1))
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
    await model.confirmAndPrint(review(1, 1))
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
    precondition((try? expired.wait(seconds: 0.001)) == nil)
    var authorizedLate = false
    precondition(!expired.begin(authorizedBy: { authorizedLate = true }) && !authorizedLate)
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
    let cancelledReply = AirPrintReply<Int>()
    let waiting = Task { try await cancelledReply.value(seconds: 30) }
    waiting.cancel()
    do { _ = try await waiting.value; throw Problem("canceled callback was delivered") }
    catch is CancellationError {}
    precondition(!cancelledReply.finish(.success(7)))
    print("PASS AirPrint timeout before/after dispatch, cancellation, late and duplicate callbacks")

    let batch = DocumentImporter.DropBatch(count: 4)
    let a = try original(1, 1), b = try original(2, 2)
    batch.store(.init(sources: [b]), at: 3)
    batch.store(.init(failures: ["bad"]), at: 2)
    batch.store(.init(wordFiles: ["word"]), at: 1)
    batch.store(.init(sources: [a]), at: 0)
    let outcome = batch.takeOutcome()!
    precondition(batch.takeOutcome() == nil)
    precondition(outcome.sources.map(\.id) == [a.id, b.id])
    precondition(outcome.failures == ["bad"] && outcome.wordFiles == ["word"])
    model.clearDocuments()
    try b.pdfData()!.write(to: root.front)
    let file = NSItemProvider(item: root.front as NSURL, typeIdentifier: UTType.fileURL.identifier)
    let slow = NSItemProvider()
    let data = a.pdfData()!
    slow.registerDataRepresentation(forTypeIdentifier: UTType.pdf.identifier, visibility: .all) { done in
      DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { done(data, nil) }
      return nil
    }
    let bad = NSItemProvider(item: NSData(), typeIdentifier: UTType.pdf.identifier)
    precondition(model.handleDrop(providers: [slow, bad, file]))
    try await idle(model)
    precondition(model.showImportFailure && model.document.docs.map { $0.pageCount } == [1, 2])
    model.clearDocuments()
    print("PASS AirPrint mixed URL and delayed data drops, partial failures, stable order")
    try await checkDropCancellation(model, root: root)
  }
}
