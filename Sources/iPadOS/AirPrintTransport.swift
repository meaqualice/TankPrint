import CoreGraphics
import Foundation
import PDFKit
#if canImport(UIKit)
import UIKit
#endif

struct SavedAirPrintPrinter: Codable, Equatable, Sendable {
  let urlString: String
  var name: String
  var makeAndModel: String
  var supportsDuplex: Bool
  var matchedPaperSummary: String?

  var url: URL? { URL(string: urlString) }

  func asPrinter(reportedOffline: Bool) -> Printer {
    Printer(
      id: urlString,
      name: name.isEmpty ? (url?.host ?? urlString) : name,
      isDefault: true,
      paused: false,
      accepting: true,
      reportedOffline: reportedOffline,
      network: true,
      reasons: reportedOffline ? "offline" : "",
      identity: Printer.fingerprint(uuid: "", uri: urlString, model: makeAndModel)
    )
  }
}

struct AirPrintContactResult: Sendable {
  let reachable: Bool
  let name: String?
  let makeAndModel: String?
  let supportsDuplex: Bool
}

struct AirPrintPaperMatch: Sendable {
  let paperSize: CGSize
  let printableRect: CGRect
  let summary: String
}

struct AirPrintHandoff: Sendable {
  fileprivate let gate: BackDispatch
  fileprivate let authorize: @Sendable () throws -> Void
  func checkWaiting() throws { try gate.checkWaiting() }
  func callAsFunction() throws { try authorize() }
}

enum AirPrintPickerResult: Equatable, Sendable {
  case selected(SavedAirPrintPrinter)
  case cancelled
  case unreachable(URL)
  case unavailable
  case timedOut
}

protocol AirPrintDriver: Sendable {
  @MainActor func pickPrinter(current: URL?) async -> AirPrintPickerResult
  @MainActor func presentSystemPrintSheet(
    packet: AirPrintPacket, request: Submission, attempt: UUID?
  ) async throws -> Bool
  func contact(url: URL, timeout: Double) -> AirPrintContactResult
  func printPDF(
    to url: URL, packet: AirPrintPacket, request: Submission, attempt: UUID?,
    authorizeHandoff: AirPrintHandoff
  ) throws -> AirPrintPaperMatch?
}

final class AirPrintLedger: @unchecked Sendable {
  private let lock = NSLock()
  private let defaults: UserDefaults
  private static let nextKey = "airPrintNextJobNumber"
  private static let statesKey = "airPrintJobStates"

  init(defaults: UserDefaults) {
    self.defaults = defaults
  }

  private func loadStatesLocked() -> [String: Int] {
    guard let data = defaults.data(forKey: Self.statesKey),
      let decoded = try? JSONDecoder().decode([String: Int].self, from: data)
    else { return [:] }
    return decoded
  }

  private func saveStatesLocked(_ states: [String: Int]) {
    if let data = try? JSONEncoder().encode(states) {
      defaults.set(data, forKey: Self.statesKey)
    }
  }

  func allocateNumber() -> Int32 {
    lock.withLock {
      let current = max(1, defaults.integer(forKey: Self.nextKey))
      defaults.set(current + 1, forKey: Self.nextKey)
      return Int32(current)
    }
  }

  func recordDispatched(_ number: Int32) {
    guard number > 0 else { return }
    lock.withLock {
      var states = loadStatesLocked()
      states[String(number)] = JobState.processing.rawValue
      saveStatesLocked(states)
    }
  }

  func markCompleted(_ number: Int32) {
    guard number > 0 else { return }
    lock.withLock {
      var states = loadStatesLocked()
      states[String(number)] = JobState.completed.rawValue
      saveStatesLocked(states)
    }
  }

  func markInterrupted(_ number: Int32) {
    guard number > 0 else { return }
    lock.withLock {
      var states = loadStatesLocked()
      states[String(number)] = JobState.aborted.rawValue
      saveStatesLocked(states)
    }
  }

  func state(for number: Int32) -> JobState {
    guard number > 0 else { return .unknown }
    return lock.withLock {
      let states = loadStatesLocked()
      guard let raw = states[String(number)], let state = JobState(rawValue: raw) else {
        return .processing
      }
      return state
    }
  }

  func snapshot(for jobs: [TrackedJob]) -> QueueSnapshot {
    lock.withLock {
      let states = loadStatesLocked()
      var result = QueueSnapshot()
      for job in jobs where job.number > 0 {
        let state: JobState
        if let raw = states[String(job.number)], let parsed = JobState(rawValue: raw) {
          state = parsed
        } else {
          state = .processing
        }
        result.states[job.queue, default: [:]][job.number] = state
      }
      return result
    }
  }
}

#if canImport(UIKit)
final class LiveAirPrintDriver: AirPrintDriver, @unchecked Sendable {
  private let spoolLock = NSLock()
  private let contactLock = NSLock()
  private let cacheLock = NSLock()
  // Reuse the live UIPrinter instances returned by UIPrinterPickerController so
  // PrintKit keeps resolved Bonjour TXT records and IPPS session state.
  @MainActor private var cachedPrinters = [String: UIPrinter]()
  private var pickerActive = false

  func setPickerActive(_ active: Bool) {
    cacheLock.withLock { pickerActive = active }
  }

  var isPickerActive: Bool {
    cacheLock.withLock { pickerActive }
  }

  @MainActor private func cachePrinter(_ printer: UIPrinter) {
    let key = printer.url.absoluteString
    cachedPrinters[key] = printer
  }

  @MainActor private func resolvePrinter(for url: URL) -> (UIPrinter, Bool) {
    if let cached = cachedPrinters[url.absoluteString] {
      return (cached, true)
    }
    return (UIPrinter(url: url), false)
  }

  @MainActor private func probe(_ printer: UIPrinter) -> AirPrintReply<Bool> {
    let reply = AirPrintReply<Bool>()
    printer.contactPrinter { reply.finish(.success($0)) }
    return reply
  }

  @MainActor
  func pickPrinter(current: URL?) async -> AirPrintPickerResult {
    guard !isPickerActive else {
      AppLog.shared.record(.pickerBusy)
      return .unavailable
    }
    setPickerActive(true)
    defer { setPickerActive(false) }

    let scene = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .first { $0.activationState == .foregroundActive }
      ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    guard let window = scene?.windows.first(where: \.isKeyWindow) ?? scene?.windows.first,
      let rootView = window.rootViewController?.view
    else {
      AppLog.shared.record(.pickerNoWindow)
      return .unavailable
    }

    let initial = current.map { resolvePrinter(for: $0).0 }
    let picker = UIPrinterPickerController(initiallySelectedPrinter: initial)
    let anchor = CGRect(x: rootView.bounds.midX, y: 80, width: 1, height: 1)

    // Only the selected URL may leave the main actor. UIPrinter remains in
    // its actor-isolated cache, including while the chooser is awaiting input.
    let choice = AirPrintReply<URL?>()
    let presented = picker.present(from: anchor, in: rootView, animated: true) { controller, selected, error in
      Task { @MainActor in
        if let error {
          choice.finish(.failure(error))
          return
        }
        guard selected else { choice.finish(.success(nil)); return }
        guard let printer = controller.selectedPrinter else {
          choice.finish(.failure(Problem("Printer picker returned no destination"))); return
        }
        if choice.finish(.success(printer.url)) { self.cachePrinter(printer) }
      }
    }
    guard presented else { return .unavailable }
    let selectedURL: URL
    do {
      guard let url = try await choice.value(seconds: 300), !Task.isCancelled else { return .cancelled }
      selectedURL = url
    } catch is CancellationError {
      picker.dismiss(animated: true)
      return .cancelled
    } catch {
      picker.dismiss(animated: true)
      // AirPrintReply supplies this exact sentinel when the chooser never responds.
      return (error as? SubmissionBlock) == .unavailable ? .timedOut : .unavailable
    }
    let printer = resolvePrinter(for: selectedURL).0
    let reachable = (try? await probe(printer).value(seconds: 30)) == true
    if Task.isCancelled { return .cancelled }
    AppLog.shared.record(reachable ? .probeReached : .probeUnreachable)
    guard reachable else { return .unreachable(selectedURL) }
    cachePrinter(printer)
    return .selected(SavedAirPrintPrinter(
      urlString: printer.url.absoluteString,
      name: printer.displayName,
      makeAndModel: printer.makeAndModel ?? "",
      supportsDuplex: printer.supportsDuplex,
      matchedPaperSummary: nil
    ))
  }

  func contact(url: URL, timeout: Double) -> AirPrintContactResult {
    let unavailable = AirPrintContactResult(
      reachable: false, name: nil, makeAndModel: nil, supportsDuplex: false)
    if Thread.isMainThread {
      AppLog.shared.record(.contactOnMainThread)
      return unavailable
    }
    // Serialize contactPrinter calls so HP/embedded IPPS servers and PrintKit
    // are never hammered with overlapping handshakes.
    guard !isPickerActive else {
      AppLog.shared.record(.contactDuringPicker)
      return unavailable
    }
    contactLock.lock()
    defer { contactLock.unlock() }
    guard !isPickerActive else { return unavailable }

    let reply = AirPrintReply<AirPrintContactResult>()
    DispatchQueue.main.async {
      guard reply.begin() else { return }
      guard !self.isPickerActive else { reply.finish(.success(unavailable)); return }
      let (printer, _) = self.resolvePrinter(for: url)
      let complete: @MainActor @Sendable (Bool) -> Void = { available in
        guard available else {
          reply.finish(.success(unavailable))
          return
        }
        let result = AirPrintContactResult(reachable: true, name: printer.displayName,
          makeAndModel: printer.makeAndModel, supportsDuplex: printer.supportsDuplex)
        if reply.finish(.success(result)) { self.cachePrinter(printer) }
      }
      // A cached UIPrinter retains discovery metadata, not proof of reachability.
      printer.contactPrinter { available in Task { @MainActor in complete(available) } }
    }
    return (try? reply.wait(seconds: min(timeout, 30))) ?? unavailable
  }

  // Device inspection has already contacted the selected printer. The final
  // PrintKit hand-off and all controller access belong to the main actor.
  @MainActor private func configure(
    _ packet: AirPrintPacket, data: Data?, request: Submission, attempt: UUID?
  ) throws -> PaperChoosingDelegate {
    let item: Any
    if let data, UIPrintInteractionController.canPrint(data) { item = data }
    else if UIPrintInteractionController.canPrint(packet.url) { item = packet.url }
    else { throw SubmissionBlock.unsupported }

    let info = UIPrintInfo(dictionary: nil)
    info.jobName = attempt.map { "TankPrint-" + $0.uuidString } ?? "TankPrint"
    // DeviceGray conversion is already complete. Keep HP inkjet output general.
    info.outputType = .general
    info.orientation = request.options.landscape ? .landscape : .portrait
    switch request.options.duplex {
    case 3: info.duplex = .longEdge
    case 4: info.duplex = .shortEdge
    default: info.duplex = .none
    }
    let delegate = PaperChoosingDelegate(targetSize: request.options.size)
    let controller = UIPrintInteractionController.shared
    controller.printInfo = info
    controller.printingItem = item
    controller.delegate = delegate
    return delegate
  }

  private static func smallPDF(_ packet: AirPrintPacket) -> Data? {
    guard let size = try? PrintSpace.size(packet.url), size <= 4 * 1024 * 1024 else { return nil }
    // The file URL is the normal path for larger payloads. Do not make a
    // second heap-sized copy merely to ask UIKit whether the PDF is printable.
    return try? Data(contentsOf: packet.url, options: .alwaysMapped)
  }

  func printPDF(
    to url: URL, packet: AirPrintPacket, request: Submission, attempt: UUID?,
    authorizeHandoff: AirPrintHandoff
  ) throws -> AirPrintPaperMatch? {
    guard !Thread.isMainThread else { throw SubmissionBlock.unavailable }
    // Do not strand a canceled preparation behind another printer callback.
    while !spoolLock.lock(before: Date(timeIntervalSinceNow: 0.05)) { try authorizeHandoff.checkWaiting() }
    defer { spoolLock.unlock() }
    try authorizeHandoff.checkWaiting()
    let data = Self.smallPDF(packet)
    let reply = AirPrintReply<AirPrintPaperMatch?>()
    let observer = authorizeHandoff.gate.observeCancellation { reply.finish(.failure(SubmissionBlock.canceled)) }
    defer { authorizeHandoff.gate.forgetObserver(observer) }
    let session = PrintSession()
    DispatchQueue.main.async {
      guard reply.pending else { return }
      let printer = self.resolvePrinter(for: url).0
      do {
        let delegate = try self.configure(packet, data: data, request: request, attempt: attempt)
        session.delegate = delegate
        session.background = UIApplication.shared.beginBackgroundTask(withName: "TankPrintAirPrint") {
          reply.finish(.failure(Problem(ui("后台时间已到，请核对实际出纸。",
            "Background time expired. Check actual output."))))
          session.end()
        }
        let controller = UIPrintInteractionController.shared
        // Expiry during PDF validation must not start a late job.
        guard try reply.begin(authorizedBy: {
          guard printer.url.absoluteString == request.queue, let expected = request.identity,
            Printer.fingerprint(uuid: "", uri: printer.url.absoluteString, model: printer.makeAndModel ?? "") == expected
          else { throw SubmissionBlock.replaced }
          try authorizeHandoff()
        }) else { session.end(); return }
        let started = controller.print(to: printer) { [packet] _, completed, error in
          defer { withExtendedLifetime(packet) {} }
          if let error { reply.finish(.failure(error)) }
          else if completed { reply.finish(.success(delegate.matched)) }
          else {
            reply.finish(.failure(Problem(ui("未收到完成确认，请核对实际出纸。",
              "Completion was not confirmed. Check actual output."))))
          }
        }
        if !started { reply.finish(.failure(SubmissionBlock.unavailable)) }
        AppLog.shared.record(started ? .printStarted : .printNotStarted)
      } catch { reply.finish(.failure(error)) }
    }
    defer { DispatchQueue.main.async { session.end() } }
    return try reply.wait(seconds: 180)
  }

  @MainActor func presentSystemPrintSheet(
    packet: AirPrintPacket, request: Submission, attempt: UUID?
  ) async throws -> Bool {
    let data = try await BackgroundPreparation.run { Self.smallPDF(packet) }
    guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
      .first(where: { $0.activationState == .foregroundActive }),
      let root = scene.windows.first(where: \.isKeyWindow)?.rootViewController?.view
    else { throw SubmissionBlock.unavailable }
    let delegate = try configure(packet, data: data, request: request, attempt: attempt)
    let controller = UIPrintInteractionController.shared
    let reply = AirPrintReply<Bool>()
    let anchor = CGRect(x: root.bounds.midX, y: 80, width: 1, height: 1)
    defer {
      if controller.delegate === delegate { controller.delegate = nil }
      withExtendedLifetime(packet) {}
    }
    try Task.checkCancellation()
    _ = reply.begin()
    let presented = controller.present(from: anchor, in: root, animated: true) { _, done, error in
      if let error { reply.finish(.failure(error)) }
      else { reply.finish(.success(done)) }
    }
    if !presented { reply.finish(.failure(SubmissionBlock.unavailable)) }
    do { return try await reply.value(seconds: 300) }
    catch {
      if controller.delegate === delegate { controller.dismiss(animated: true) }
      throw error
    }
  }
}

private final class PrintSession: Sendable {
  @MainActor var background: UIBackgroundTaskIdentifier = .invalid
  @MainActor var delegate: PaperChoosingDelegate?

  @MainActor func end() {
    let controller = UIPrintInteractionController.shared
    if let delegate, controller.delegate === delegate { controller.delegate = nil }
    delegate = nil
    if background != .invalid {
      UIApplication.shared.endBackgroundTask(background)
      background = .invalid
    }
  }
}

private final class PaperChoosingDelegate: NSObject, UIPrintInteractionControllerDelegate {
  private let targetSize: CGSize
  private(set) var matched: AirPrintPaperMatch?

  init(targetSize: CGSize) {
    self.targetSize = targetSize
  }

  func printInteractionController(
    _ printInteractionController: UIPrintInteractionController,
    choosePaper paperList: [UIPrintPaper]
  ) -> UIPrintPaper {
    guard !paperList.isEmpty else {
      return .bestPaper(forPageSize: targetSize, withPapersFrom: paperList)
    }
    func distance(_ paper: UIPrintPaper) -> CGFloat {
      let s = paper.paperSize
      let direct = abs(s.width - targetSize.width) + abs(s.height - targetSize.height)
      let swapped = abs(s.width - targetSize.height) + abs(s.height - targetSize.width)
      return min(direct, swapped)
    }
    let best = paperList.min { distance($0) < distance($1) } ?? paperList[0]
    let widthMM = Int(round(best.paperSize.width * 25.4 / 72.0))
    let heightMM = Int(round(best.paperSize.height * 25.4 / 72.0))
    let rect = best.printableRect
    let leftMM = Int(round(rect.minX * 25.4 / 72.0))
    let topMM = Int(round(rect.minY * 25.4 / 72.0))
    AppLog.shared.record(.paperChosen)
    matched = AirPrintPaperMatch(
      paperSize: best.paperSize,
      printableRect: rect,
      summary: ui(
        "\(widthMM) × \(heightMM) mm（边距约 \(leftMM)/\(topMM) mm）",
        "\(widthMM) × \(heightMM) mm (margins ~\(leftMM)/\(topMM) mm)"
      )
    )
    return best
  }

  func printInteractionControllerWillPresentPrinterOptions(
    _ printInteractionController: UIPrintInteractionController
  ) {
    AppLog.shared.record(.optionsPresented)
  }

  func printInteractionControllerDidDismissPrinterOptions(
    _ printInteractionController: UIPrintInteractionController
  ) {
    AppLog.shared.record(.optionsDismissed)
  }

  func printInteractionControllerWillStartJob(
    _ printInteractionController: UIPrintInteractionController
  ) {
    AppLog.shared.record(.jobStarted)
  }

  func printInteractionControllerDidFinishJob(
    _ printInteractionController: UIPrintInteractionController
  ) {
    AppLog.shared.record(.jobFinished)
  }
}

#endif

final class AirPrintBackend: @unchecked Sendable {
  private static let savedPrinterKey = "airPrintSavedPrinter"
  private static let faceUpReverseKey = "airPrintFaceUpReverse"
  private let lock = NSLock()
  private let defaults: UserDefaults
  let ledger: AirPrintLedger
  let driver: any AirPrintDriver
  private let packetPreparation: AirPrintPacket.DirectPreparation
  private let packetSpace: PrintSpace
  private var storedPrinter: SavedAirPrintPrinter?
  private var storedOffline = false
  private var selectionGeneration = 0
  private var statusReadsSuspended = false

  init(defaults: UserDefaults, driver: any AirPrintDriver, space: PrintSpace = PrintSpace(),
    packetPreparation: AirPrintPacket.DirectPreparation = .init()) {
    self.packetPreparation = packetPreparation
    self.packetSpace = space
    self.defaults = defaults
    self.ledger = AirPrintLedger(defaults: defaults)
    self.driver = driver
    if let data = defaults.data(forKey: Self.savedPrinterKey),
      let saved = try? JSONDecoder().decode(SavedAirPrintPrinter.self, from: data)
    {
      storedPrinter = saved
    }
  }

  var savedPrinter: SavedAirPrintPrinter? {
    lock.withLock { storedPrinter }
  }

  var isOffline: Bool {
    lock.withLock { storedOffline }
  }

  func savePrinter(_ printer: SavedAirPrintPrinter?) {
    lock.withLock {
      selectionGeneration &+= 1
      storedPrinter = printer
      storedOffline = false
      if let printer, let data = try? JSONEncoder().encode(printer) {
        defaults.set(data, forKey: Self.savedPrinterKey)
      } else {
        defaults.removeObject(forKey: Self.savedPrinterKey)
      }
    }
  }

  // PrintKit automatically reverses single-sided PDFs sent to printers that
  // advertise output-bin=face-up (most inkjets), because UIPrintInfo lacks an
  // outputorder=normal option. Default to true to match TankPrint's Model A.
  func compensateFaceUpReverse(for queue: String) -> Bool {
    guard !queue.isEmpty else { return true }
    return lock.withLock {
      guard let data = defaults.data(forKey: Self.faceUpReverseKey),
        let map = try? JSONDecoder().decode([String: Bool].self, from: data),
        let value = map[queue]
      else { return true }
      return value
    }
  }

  func setCompensateFaceUpReverse(_ enabled: Bool, for queue: String) {
    guard !queue.isEmpty else { return }
    lock.withLock {
      var map = [String: Bool]()
      if let data = defaults.data(forKey: Self.faceUpReverseKey),
        let existing = try? JSONDecoder().decode([String: Bool].self, from: data)
      {
        map = existing
      }
      map[queue] = enabled
      if let encoded = try? JSONEncoder().encode(map) {
        defaults.set(encoded, forKey: Self.faceUpReverseKey)
      }
    }
  }

  static var standardPapers: [Paper] {
    [
      .a4,
      Paper.legacy[1],
      Paper.legacy[2],
      Paper(id: "na_letter_8.5x11in", width: 21590, height: 27940),
      Paper.legacy[3],
    ]
  }

  static func capabilities(supportsDuplex: Bool) -> PrinterCapabilities {
    PrinterCapabilities(
      papers: standardPapers,
      defaultPaper: Paper.a4.id,
      media: [],
      sources: [],
      resolutions: [],
      quality: [0, 1, 2],
      colors: ["color", "monochrome"],
      sides: supportsDuplex
        ? ["one-sided", "two-sided-long-edge", "two-sided-short-edge"]
        : ["one-sided"],
      optimization: [],
      intent: [],
      scaling: [],
      canDisableBlankSkipping: false,
      maxCopies: 99,
      colorConflict: false,
      fromQueue: false,
      fromDevice: true
    )
  }

  func suspendStatusReads() {
    lock.withLock { statusReadsSuspended = true; selectionGeneration &+= 1 }
  }

  func resumeStatusReads() {
    lock.withLock { statusReadsSuspended = false; selectionGeneration &+= 1 }
  }

  func markOffline(ifSelected url: URL) {
    lock.withLock {
      if storedPrinter?.url == url { storedOffline = true }
    }
  }

  func makeQueueService() -> QueueService {
    let backend = self
    let transport = PrintTransport(
      list: {
        backend.lock.withLock {
          guard let saved = backend.storedPrinter else { return [] }
          return [saved.asPrinter(reportedOffline: backend.storedOffline)]
        }
      },
      inspect: { printer in
        guard let url = URL(string: printer.id) else { return (.unreachable, PrinterCapabilities()) }
        guard let generation = backend.lock.withLock({
          backend.statusReadsSuspended || backend.storedPrinter?.urlString != printer.id ? nil : backend.selectionGeneration
        }) else { return (.unknown, PrinterCapabilities()) }
        let result = backend.driver.contact(url: url, timeout: 25)
        return backend.lock.withLock {
          // Finishing a stale read must not alter a newly selected device (even A → B → A).
          guard !backend.statusReadsSuspended, generation == backend.selectionGeneration, var saved = backend.storedPrinter,
            saved.urlString == printer.id else { return (.unknown, PrinterCapabilities()) }
          backend.storedOffline = !result.reachable
          guard result.reachable else {
            return (.unreachable, Self.capabilities(supportsDuplex: saved.supportsDuplex))
          }
          if let name = result.name, !name.isEmpty { saved.name = name }
          if let model = result.makeAndModel { saved.makeAndModel = model }
          saved.supportsDuplex = result.supportsDuplex
          backend.storedPrinter = saved
          if let data = try? JSONEncoder().encode(saved) {
            backend.defaults.set(data, forKey: Self.savedPrinterKey)
          }
          return (.ready, Self.capabilities(supportsDuplex: result.supportsDuplex))
        }
      },
      spool: { _, _, _ in throw SubmissionBlock.changed },
      spoolRequest: { request, file, owner, gate in
        try backend.performSpool(request: request, file: file, owner: owner, gate: gate)
      }
    )

    let diagnostics = QueueDiagnostics(
      options: { _, _ in
        ui(
          "AirPrint 设备不提供 CUPS 队列参数详情。",
          "AirPrint printers do not expose CUPS queue option details.")
      },
      pending: { _, _ in
        ui(
          "AirPrint 不提供后台队列查询，请肉眼确认出纸。",
          "AirPrint does not expose remote queue counts. Confirm physical output visually.")
      },
      ink: { _, _ in .unsupportedProbe }
    )

    return QueueService(
      diagnostics: diagnostics,
      readJobs: { backend.ledger.snapshot(for: $0) },
      transport: transport,
      control: { _, _ in
        throw Problem(
          ui(
            "AirPrint 不支持暂停、继续或取消已提交的打印作业。",
            "AirPrint does not support pausing, resuming, or canceling submitted jobs."))
      }
    )
  }

  // Caller holds the backend lock. No I/O or UIKit call is made while holding it.
  private func checkedDestination(_ request: Submission) throws -> URL {
    guard let saved = storedPrinter, saved.urlString == request.queue, let url = saved.url,
      let identity = request.identity, saved.asPrinter(reportedOffline: storedOffline).identity == identity
    else { throw SubmissionBlock.replaced }
    guard !storedOffline else { throw SubmissionBlock.unavailable }
    return url
  }

  private func performSpool(request: Submission, file: URL, owner: PrintFiles, gate: BackDispatch) throws -> Int32 {
    let queue = request.queue
    try gate.checkWaiting()
    let url: URL
    do { url = try lock.withLock { try self.checkedDestination(request) } }
    catch let block as SubmissionBlock {
      if block == .replaced { AppLog.shared.record(.identityMismatch) }
      if block == .unavailable { AppLog.shared.record(.printerOffline) }
      throw block
    }
    let packet: AirPrintPacket
    do {
      packet = try AirPrintPacket(source: file, request: request, owner: owner, space: packetSpace,
        makeFiles: packetPreparation.makeFiles, didWrite: packetPreparation.didWrite,
        checkWaiting: { try gate.checkWaiting() })
    } catch let block as SubmissionBlock {
      throw block
    } catch is CancellationError {
      throw SubmissionBlock.canceled
    } catch {
      // No hand-off to PrintKit. Preserve an actionable storage/error reason
      // and clear the durable send intent rather than recording a lost receipt.
      throw SubmissionBlock.preparation(error.localizedDescription)
    }
    try gate.checkWaiting()
    // Refuse before even entering the driver when the long transform raced a
    // device switch. Repeat under the lock immediately before controller.print.
    _ = try lock.withLock { try self.checkedDestination(request) }
    let match: AirPrintPaperMatch?
    do {
      let authorization = AirPrintHandoff(gate: gate) {
        try self.lock.withLock {
          _ = try self.checkedDestination(request)
          guard gate.begin() else { throw SubmissionBlock.canceled }
        }
      }
      match = try driver.printPDF(to: url, packet: packet, request: request, attempt: gate.attempt,
        authorizeHandoff: authorization)
      guard gate.hasBegun else { throw SubmissionBlock.canceled }
    } catch let block as SubmissionBlock { throw block }
    catch {
      if !gate.hasBegun { throw SubmissionBlock.preparation(error.localizedDescription) }
      throw error // actual handoff, missing receipt: do not invite a blind retry
    }
    if let match {
      lock.withLock {
        if var current = storedPrinter, current.urlString == queue,
          current.asPrinter(reportedOffline: storedOffline).identity == request.identity {
          current.matchedPaperSummary = match.summary
          storedPrinter = current
          if let data = try? JSONEncoder().encode(current) {
            defaults.set(data, forKey: Self.savedPrinterKey)
          }
        }
      }
    }
    let number = ledger.allocateNumber()
    ledger.recordDispatched(number)
    return number
  }

}
