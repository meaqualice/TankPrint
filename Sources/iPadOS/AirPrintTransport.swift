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

protocol AirPrintDriver: Sendable {
  @MainActor func pickPrinter(current: URL?) async -> SavedAirPrintPrinter?
  @MainActor func presentSystemPrintSheet(
    packet: AirPrintPacket, request: Submission, attempt: UUID?
  ) async throws -> Bool
  func contact(url: URL, timeout: Double) -> AirPrintContactResult
  func printPDF(
    to url: URL, packet: AirPrintPacket, request: Submission, attempt: UUID?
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
  private var cachedPrinters = [String: UIPrinter]()
  private var lastVerifiedAt = [String: Date]()
  private var pickerActive = false

  func setPickerActive(_ active: Bool) {
    cacheLock.withLock { pickerActive = active }
  }

  var isPickerActive: Bool {
    cacheLock.withLock { pickerActive }
  }

  @MainActor private func cachePrinter(_ printer: UIPrinter, verified: Bool = false) {
    let key = printer.url.absoluteString
    cacheLock.withLock {
      cachedPrinters[key] = printer
      if verified { lastVerifiedAt[key] = Date() }
    }
  }

  @MainActor private func resolvePrinter(for url: URL) -> (UIPrinter, Bool) {
    if let cached = cacheLock.withLock({ cachedPrinters[url.absoluteString] }) {
      return (cached, true)
    }
    return (UIPrinter(url: url), false)
  }

  private func recentlyVerified(_ url: URL, within seconds: TimeInterval = 30) -> Bool {
    guard let date = cacheLock.withLock({ lastVerifiedAt[url.absoluteString] }) else {
      return false
    }
    return Date().timeIntervalSince(date) < seconds
  }

  private static func redactedURL(_ url: URL) -> String {
    let scheme = url.scheme ?? "?"
    let host = url.host ?? "?"
    let port = url.port.map { ":\($0)" } ?? ""
    return "\(scheme)://\(host)\(port)\(url.path)"
  }

  @MainActor private func probe(_ printer: UIPrinter) -> AirPrintReply<Bool> {
    let reply = AirPrintReply<Bool>()
    printer.contactPrinter { reply.finish(.success($0)) }
    return reply
  }

  @MainActor
  func pickPrinter(current: URL?) async -> SavedAirPrintPrinter? {
    guard !isPickerActive else {
      AppLog.info("AirPrint", "pickPrinter ignored: picker already active")
      return nil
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
      AppLog.error("AirPrint", "pickPrinter failed: no active window/rootView")
      return nil
    }

    let initial = current.map { resolvePrinter(for: $0).0 }
    let picker = UIPrinterPickerController(initiallySelectedPrinter: initial)
    let anchor = CGRect(x: rootView.bounds.midX, y: 80, width: 1, height: 1)

    let choice = AirPrintReply<UIPrinter?>()
    let presented = picker.present(from: anchor, in: rootView, animated: true) { controller, selected, _ in
      choice.finish(.success(selected ? controller.selectedPrinter : nil))
    }
    guard presented else { return nil }
    guard let selectedPrinter = try? await choice.value(seconds: 300) else {
      picker.dismiss(animated: true)
      return nil
    }
    cachePrinter(selectedPrinter)
    let start = Date()
    let reachable = (try? await probe(selectedPrinter).value(seconds: 30)) == true
    let ms = Int(Date().timeIntervalSince(start) * 1000)
    AppLog.info(
      "AirPrint",
      "pick contact url=\(Self.redactedURL(selectedPrinter.url)) reachable=\(reachable) supportsDuplex=\(selectedPrinter.supportsDuplex) model=\(selectedPrinter.makeAndModel ?? "-") elapsedMs=\(ms)"
    )
    guard reachable else { return nil }
    cachePrinter(selectedPrinter, verified: true)

    return SavedAirPrintPrinter(
      urlString: selectedPrinter.url.absoluteString,
      name: selectedPrinter.displayName,
      makeAndModel: selectedPrinter.makeAndModel ?? "",
      supportsDuplex: selectedPrinter.supportsDuplex,
      matchedPaperSummary: nil
    )
  }

  func contact(url: URL, timeout: Double) -> AirPrintContactResult {
    let unavailable = AirPrintContactResult(
      reachable: false, name: nil, makeAndModel: nil, supportsDuplex: false)
    if Thread.isMainThread {
      AppLog.error("AirPrint", "contact skipped: called on main thread")
      return unavailable
    }
    // Serialize contactPrinter calls so HP/embedded IPPS servers and PrintKit
    // are never hammered with overlapping handshakes.
    guard !isPickerActive else {
      AppLog.info("AirPrint", "contact skipped: picker is currently active")
      return unavailable
    }
    contactLock.lock()
    defer { contactLock.unlock() }

    let reply = AirPrintReply<AirPrintContactResult>()
    DispatchQueue.main.async {
      guard reply.begin() else { return }
      let (printer, cached) = self.resolvePrinter(for: url)
      let complete: (Bool) -> Void = { available in
        guard available else {
          reply.finish(.success(unavailable))
          return
        }
        let result = AirPrintContactResult(reachable: true, name: printer.displayName,
          makeAndModel: printer.makeAndModel, supportsDuplex: printer.supportsDuplex)
        if reply.finish(.success(result)), !cached || !self.recentlyVerified(url, within: 120) {
          self.cachePrinter(printer, verified: true)
        }
      }
      if cached && self.recentlyVerified(url, within: 120) { complete(true) }
      else { printer.contactPrinter(complete) }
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
    guard let size = try? PrintSpace.size(packet.url), size <= 128 * 1024 * 1024 else { return nil }
    return try? Data(contentsOf: packet.url)
  }

  func printPDF(
    to url: URL, packet: AirPrintPacket, request: Submission, attempt: UUID?
  ) throws -> AirPrintPaperMatch? {
    guard !Thread.isMainThread else { throw SubmissionBlock.unavailable }
    spoolLock.lock()
    defer { spoolLock.unlock() }
    let data = Self.smallPDF(packet)
    let reply = AirPrintReply<AirPrintPaperMatch?>()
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
        guard reply.begin() else { session.end(); return }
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
        AppLog.info("AirPrint", "started=\(started) pages=\(packet.pages)")
      } catch { reply.finish(.failure(error)) }
    }
    defer { DispatchQueue.main.async { session.end() } }
    return try reply.wait(seconds: 180)
  }

  @MainActor func presentSystemPrintSheet(
    packet: AirPrintPacket, request: Submission, attempt: UUID?
  ) async throws -> Bool {
    let data = await Task.detached { Self.smallPDF(packet) }.value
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

private final class PrintSession: @unchecked Sendable {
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
    AppLog.info(
      "AirPrint",
      "choosePaper candidates=\(paperList.count) picked=\(widthMM)x\(heightMM)mm target=\(Int(round(targetSize.width * 25.4 / 72.0)))x\(Int(round(targetSize.height * 25.4 / 72.0)))mm"
    )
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
    AppLog.info("AirPrint", "delegate willPresentPrinterOptions")
  }

  func printInteractionControllerDidDismissPrinterOptions(
    _ printInteractionController: UIPrintInteractionController
  ) {
    AppLog.info("AirPrint", "delegate didDismissPrinterOptions")
  }

  func printInteractionControllerWillStartJob(
    _ printInteractionController: UIPrintInteractionController
  ) {
    AppLog.info("AirPrint", "delegate willStartJob")
  }

  func printInteractionControllerDidFinishJob(
    _ printInteractionController: UIPrintInteractionController
  ) {
    AppLog.info("AirPrint", "delegate didFinishJob")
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
  private var storedPrinter: SavedAirPrintPrinter?
  private var storedOffline = false

  init(defaults: UserDefaults, driver: any AirPrintDriver) {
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
        guard let url = URL(string: printer.id) else {
          backend.lock.withLock { backend.storedOffline = true }
          return (.unreachable, PrinterCapabilities())
        }
        let result = backend.driver.contact(url: url, timeout: 25)
        guard result.reachable else {
          backend.lock.withLock { backend.storedOffline = true }
          let lastDuplex = backend.savedPrinter?.supportsDuplex ?? false
          return (.unreachable, Self.capabilities(supportsDuplex: lastDuplex))
        }
        backend.lock.withLock {
          backend.storedOffline = false
          if var saved = backend.storedPrinter, saved.urlString == printer.id {
            if let name = result.name, !name.isEmpty { saved.name = name }
            if let model = result.makeAndModel { saved.makeAndModel = model }
            saved.supportsDuplex = result.supportsDuplex
            backend.storedPrinter = saved
            if let data = try? JSONEncoder().encode(saved) {
              backend.defaults.set(data, forKey: Self.savedPrinterKey)
            }
          }
        }
        return (.ready, Self.capabilities(supportsDuplex: result.supportsDuplex))
      },
      spool: { _, _, _ in throw SubmissionBlock.changed },
      spoolRequest: { request, file, attempt in
        try backend.performSpool(request: request, file: file, attempt: attempt)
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
      ink: { _, _ in
        ui(
          "AirPrint 不支持 IPP Validate-Job 探测。",
          "AirPrint does not support IPP Validate-Job probes.")
      }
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

  private func performSpool(request: Submission, file: URL, attempt: UUID?) throws -> Int32 {
    let queue = request.queue
    guard let saved = savedPrinter, saved.urlString == queue, let url = saved.url else {
      AppLog.error("AirPrint", "performSpool blocked: printer identity/URL replaced")
      throw SubmissionBlock.replaced
    }
    if isOffline {
      AppLog.error("AirPrint", "performSpool blocked: printer marked offline by inspect")
      throw SubmissionBlock.unavailable
    }
    let packet: AirPrintPacket
    do {
      packet = try AirPrintPacket(source: file, request: request)
    } catch {
      // No hand-off to PrintKit yet. Do not create an ambiguous intent.
      throw SubmissionBlock.changed
    }
    let match = try driver.printPDF(
      to: url, packet: packet, request: request, attempt: attempt)
    if let match {
      lock.withLock {
        if var current = storedPrinter, current.urlString == queue {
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
