import CoreGraphics
import Foundation
import PDFKit
import UIKit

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
  func contact(url: URL, timeout: Double) -> AirPrintContactResult
  func printPDF(
    to url: URL, file: URL, request: Submission, attempt: UUID?, reversePages: Bool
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

  private func cachePrinter(_ printer: UIPrinter, verified: Bool = false) {
    let key = printer.url.absoluteString
    cacheLock.withLock {
      cachedPrinters[key] = printer
      if verified { lastVerifiedAt[key] = Date() }
    }
  }

  private func resolvePrinter(for url: URL) -> (UIPrinter, Bool) {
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

    let selectedPrinter: UIPrinter? = await withCheckedContinuation { continuation in
      picker.present(from: anchor, in: rootView, animated: true) { controller, userDidSelect, err in
        if let err {
          AppLog.error("AirPrint", "picker error: \(err.localizedDescription)")
        }
        AppLog.info("AirPrint", "picker closed userDidSelect=\(userDidSelect) hasPrinter=\(controller.selectedPrinter != nil)")
        continuation.resume(returning: userDidSelect ? controller.selectedPrinter : nil)
      }
    }
    guard let selectedPrinter else { return nil }

    cachePrinter(selectedPrinter)
    let start = Date()
    let reachable: Bool = await withCheckedContinuation { continuation in
      selectedPrinter.contactPrinter { available in
        continuation.resume(returning: available)
      }
    }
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

    let (printer, cached) = resolvePrinter(for: url)
    if cached && recentlyVerified(url, within: 120) {
      let cachedResult = AirPrintContactResult(
        reachable: true,
        name: printer.displayName,
        makeAndModel: printer.makeAndModel,
        supportsDuplex: printer.supportsDuplex
      )
      AppLog.info(
        "AirPrint",
        "contact REUSED recent verification url=\(Self.redactedURL(url)) duplex=\(cachedResult.supportsDuplex)"
      )
      return cachedResult
    }

    let waitBudget = max(10.0, min(timeout, 30.0))
    let start = Date()
    let semaphore = DispatchSemaphore(value: 0)
    let box = ResultBox<AirPrintContactResult>(unavailable)
    DispatchQueue.main.async {
      printer.contactPrinter { available in
        if available {
          self.cachePrinter(printer, verified: true)
          box.set(
            AirPrintContactResult(
              reachable: true,
              name: printer.displayName,
              makeAndModel: printer.makeAndModel,
              supportsDuplex: printer.supportsDuplex))
        }
        semaphore.signal()
      }
    }
    let waitResult = semaphore.wait(timeout: .now() + waitBudget)
    let ms = Int(Date().timeIntervalSince(start) * 1000)
    let result = box.get()
    if waitResult == .timedOut {
      AppLog.error(
        "AirPrint",
        "contact TIMEOUT url=\(Self.redactedURL(url)) cached=\(cached) budgetMs=\(Int(waitBudget * 1000)) elapsedMs=\(ms)"
      )
      return unavailable
    } else if result.reachable {
      AppLog.info(
        "AirPrint",
        "contact OK url=\(Self.redactedURL(url)) cached=\(cached) duplex=\(result.supportsDuplex) elapsedMs=\(ms)"
      )
      return result
    } else {
      AppLog.error(
        "AirPrint",
        "contact UNREACHABLE url=\(Self.redactedURL(url)) cached=\(cached) elapsedMs=\(ms)"
      )
      return unavailable
    }
  }

  func printPDF(
    to url: URL, file: URL, request: Submission, attempt: UUID?, reversePages: Bool
  ) throws -> AirPrintPaperMatch? {
    spoolLock.lock()
    defer { spoolLock.unlock() }

    if Thread.isMainThread {
      throw Problem(ui("打印提交不能在主线程阻塞执行。", "Print submission cannot block the main thread."))
    }

    let bgTask = ResultBox<UIBackgroundTaskIdentifier>(.invalid)
    let beginSem = DispatchSemaphore(value: 0)
    DispatchQueue.main.async {
      var id: UIBackgroundTaskIdentifier = .invalid
      id = UIApplication.shared.beginBackgroundTask(withName: "TankPrintAirPrint") {
        let current = bgTask.get()
        if current != .invalid {
          UIApplication.shared.endBackgroundTask(current)
          bgTask.set(.invalid)
        }
      }
      bgTask.set(id)
      beginSem.signal()
    }
    beginSem.wait()
    defer {
      let id = bgTask.get()
      if id != .invalid {
        bgTask.set(.invalid)
        DispatchQueue.main.async {
          UIApplication.shared.endBackgroundTask(id)
        }
      }
    }

    // UIPrintInfo has no copies field when printing directly to a UIPrinter.
    var tempCollatedURL: URL?
    var tempReversedURL: URL?
    var workingFile = file
    if request.deviceCopies > 1 {
      let collated = try Self.makeCollatedPDF(from: file, copies: request.deviceCopies)
      tempCollatedURL = collated
      workingFile = collated
    }
    defer {
      if let tempCollatedURL {
        try? FileManager.default.removeItem(at: tempCollatedURL)
      }
      if let tempReversedURL {
        try? FileManager.default.removeItem(at: tempReversedURL)
      }
    }

    let sourcePageCount = CGPDFDocument(workingFile as CFURL)?.numberOfPages ?? -1
    let didReverse = reversePages && sourcePageCount > 1
    let printFile: URL
    if didReverse {
      let reversed = try Self.makeReversedPDF(from: workingFile)
      tempReversedURL = reversed
      printFile = reversed
    } else {
      printFile = workingFile
    }

    let maxDataBytes = 128 * 1024 * 1024
    let pdfSize = (try? FileManager.default.attributesOfItem(atPath: printFile.path)[.size] as? Int) ?? -1
    let pdfPages = CGPDFDocument(printFile as CFURL)?.numberOfPages ?? -1
    let printingItem: Any
    let itemMode: String
    if pdfSize > 0 && pdfSize <= maxDataBytes, let pdfData = try? Data(contentsOf: printFile),
      UIPrintInteractionController.canPrint(pdfData)
    {
      printingItem = pdfData
      itemMode = "data"
    } else if UIPrintInteractionController.canPrint(printFile) {
      printingItem = printFile
      itemMode = "url"
    } else {
      AppLog.error("AirPrint", "canPrint returned false pdfBytes=\(pdfSize)")
      throw Problem(
        ui("系统无法打印此 PDF 文件。", "The system cannot print this PDF file."))
    }

    let semaphore = DispatchSemaphore(value: 0)
    let outcome = ResultBox<Result<AirPrintPaperMatch?, Error>>(
      .failure(SubmissionBlock.unavailable))
    let paperDelegate = PaperChoosingDelegate(targetSize: request.options.size)

    let (printer, cached) = resolvePrinter(for: url)
    let skipRecontact = cached && recentlyVerified(url, within: 120)
    AppLog.info(
      "AirPrint",
      "printPDF start url=\(Self.redactedURL(url)) cached=\(cached) skipRecontact=\(skipRecontact) itemMode=\(itemMode) reversePages=\(didReverse) pdfBytes=\(pdfSize) pdfPages=\(pdfPages) copies=\(request.deviceCopies) duplex=\(request.options.duplex) color=\(request.options.color) quality=\(request.options.quality)"
    )

    DispatchQueue.main.async {
      let submitPrint: () -> Void = {
        let info = UIPrintInfo(dictionary: nil)
        info.jobName = attempt.map { "TankPrint-" + $0.uuidString } ?? "TankPrint"
        // Renderer already converts monochrome/binary PDFs to DeviceGray.
        // Using .general avoids HP color inkjet rejections triggered by .grayscale.
        info.outputType = .general
        info.orientation = request.options.landscape ? .landscape : .portrait
        switch request.options.duplex {
        case 3:
          info.duplex = .longEdge
        case 4:
          info.duplex = .shortEdge
        default:
          info.duplex = .none
        }

        let controller = UIPrintInteractionController.shared
        controller.printInfo = info
        controller.printingItem = printingItem
        controller.delegate = paperDelegate

        let printStart = Date()
        let appState = UIApplication.shared.applicationState.rawValue
        let started = controller.print(to: printer) { _, completed, error in
          controller.delegate = nil
          let ms = Int(Date().timeIntervalSince(printStart) * 1000)
          if let error {
            let nsErr = error as NSError
            AppLog.error(
              "AirPrint",
              "print(to:) error domain=\(nsErr.domain) code=\(nsErr.code) msg=\(error.localizedDescription) elapsedMs=\(ms)"
            )
            outcome.set(.failure(Problem(error.localizedDescription)))
          } else if completed {
            AppLog.info(
              "AirPrint",
              "print(to:) completed paper=\(paperDelegate.matched?.summary ?? "-") elapsedMs=\(ms)"
            )
            outcome.set(.success(paperDelegate.matched))
          } else {
            AppLog.error(
              "AirPrint",
              "print(to:) returned completed=false error=nil itemMode=\(itemMode) appState=\(appState) elapsedMs=\(ms)"
            )
            outcome.set(
              .failure(
                Problem(
                  ui(
                    "AirPrint 未完成本次打印（连接中断、超时或被系统取消）。请先核对打印机是否实际出纸。",
                    "AirPrint did not complete this print job (interrupted, timed out, or canceled). Check printer output before retrying."
                  ))))
          }
          semaphore.signal()
        }
        AppLog.info("AirPrint", "print(to:) dispatched started=\(started) itemMode=\(itemMode) appState=\(appState)")
      }

      if skipRecontact {
        submitPrint()
        return
      }

      let contactStart = Date()
      printer.contactPrinter { available in
        let contactMs = Int(Date().timeIntervalSince(contactStart) * 1000)
        guard available else {
          AppLog.error(
            "AirPrint",
            "printPDF contactPrinter=false url=\(Self.redactedURL(url)) cached=\(cached) elapsedMs=\(contactMs)"
          )
          outcome.set(.failure(SubmissionBlock.unavailable))
          semaphore.signal()
          return
        }
        AppLog.info("AirPrint", "printPDF contactPrinter=true elapsedMs=\(contactMs)")
        self.cachePrinter(printer, verified: true)
        submitPrint()
      }
    }

    semaphore.wait()
    return try outcome.get().get()
  }

  @MainActor
  func presentSystemPrintSheet(
    file: URL, request: Submission, attempt: UUID?, reversePages: Bool = false
  ) async throws -> Bool {
    var tempCollatedURL: URL?
    var tempReversedURL: URL?
    var workingFile = file
    if request.deviceCopies > 1 {
      let collated = try Self.makeCollatedPDF(from: file, copies: request.deviceCopies)
      tempCollatedURL = collated
      workingFile = collated
    }
    defer {
      if let tempCollatedURL {
        try? FileManager.default.removeItem(at: tempCollatedURL)
      }
      if let tempReversedURL {
        try? FileManager.default.removeItem(at: tempReversedURL)
      }
    }

    let sourcePageCount = CGPDFDocument(workingFile as CFURL)?.numberOfPages ?? -1
    let didReverse = reversePages && sourcePageCount > 1
    let printFile: URL
    if didReverse {
      let reversed = try Self.makeReversedPDF(from: workingFile)
      tempReversedURL = reversed
      printFile = reversed
    } else {
      printFile = workingFile
    }

    let maxDataBytes = 128 * 1024 * 1024
    let pdfSize = (try? FileManager.default.attributesOfItem(atPath: printFile.path)[.size] as? Int) ?? -1
    let printingItem: Any
    let itemMode: String
    if pdfSize > 0 && pdfSize <= maxDataBytes, let pdfData = try? Data(contentsOf: printFile),
      UIPrintInteractionController.canPrint(pdfData)
    {
      printingItem = pdfData
      itemMode = "data"
    } else if UIPrintInteractionController.canPrint(printFile) {
      printingItem = printFile
      itemMode = "url"
    } else {
      AppLog.error("AirPrint", "systemSheet canPrint returned false pdfBytes=\(pdfSize)")
      throw Problem(ui("系统无法打印此 PDF 文件。", "The system cannot print this PDF file."))
    }

    let scene = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .first { $0.activationState == .foregroundActive }
      ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    guard let window = scene?.windows.first(where: \.isKeyWindow) ?? scene?.windows.first,
      let rootView = window.rootViewController?.view
    else {
      AppLog.error("AirPrint", "systemSheet failed: no active window/rootView")
      throw Problem(ui("无法打开系统打印面板。", "Could not open the system print panel."))
    }

    let info = UIPrintInfo(dictionary: nil)
    info.jobName = attempt.map { "TankPrint-" + $0.uuidString } ?? "TankPrint"
    info.outputType = .general
    info.orientation = request.options.landscape ? .landscape : .portrait
    switch request.options.duplex {
    case 3:
      info.duplex = .longEdge
    case 4:
      info.duplex = .shortEdge
    default:
      info.duplex = .none
    }

    let paperDelegate = PaperChoosingDelegate(targetSize: request.options.size)
    let controller = UIPrintInteractionController.shared
    controller.printInfo = info
    controller.printingItem = printingItem
    controller.delegate = paperDelegate

    let start = Date()
    AppLog.info(
      "AirPrint",
      "systemSheet present start itemMode=\(itemMode) reversePages=\(didReverse) pdfBytes=\(pdfSize) copies=\(request.deviceCopies) duplex=\(request.options.duplex)"
    )

    let anchor = CGRect(x: rootView.bounds.midX, y: 80, width: 1, height: 1)
    let completed: Bool = try await withCheckedThrowingContinuation { continuation in
      let presented = controller.present(from: anchor, in: rootView, animated: true) {
        _, done, error in
        controller.delegate = nil
        let ms = Int(Date().timeIntervalSince(start) * 1000)
        if let error {
          let nsErr = error as NSError
          AppLog.error(
            "AirPrint",
            "systemSheet error domain=\(nsErr.domain) code=\(nsErr.code) msg=\(error.localizedDescription) elapsedMs=\(ms)"
          )
          continuation.resume(throwing: Problem(error.localizedDescription))
        } else {
          AppLog.info(
            "AirPrint",
            "systemSheet finished completed=\(done) paper=\(paperDelegate.matched?.summary ?? "-") elapsedMs=\(ms)"
          )
          continuation.resume(returning: done)
        }
      }
      if !presented {
        controller.delegate = nil
        AppLog.error("AirPrint", "systemSheet present returned false")
        continuation.resume(
          throwing: Problem(ui("无法弹出系统打印面板。", "Could not present the system print panel.")))
      }
    }
    return completed
  }

  private static func makeCollatedPDF(from sourceURL: URL, copies: Int) throws -> URL {
    guard let pdf = CGPDFDocument(sourceURL as CFURL), pdf.numberOfPages > 0,
      let firstPage = pdf.page(at: 1)
    else {
      throw Problem(tr("Could not create the print PDF."))
    }
    var mediaBox = firstPage.getBoxRect(.mediaBox)
    let outputURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("TankPrintAirPrintCopies-\(UUID().uuidString).pdf")
    guard let sink = CGDataConsumer(url: outputURL as CFURL),
      let context = CGContext(consumer: sink, mediaBox: &mediaBox, nil)
    else {
      throw Problem(tr("Could not create the print PDF."))
    }
    do {
      defer { context.closePDF() }
      for _ in 0..<copies {
        for pageIndex in 1...pdf.numberOfPages {
          try autoreleasepool {
            guard let page = pdf.page(at: pageIndex) else {
              throw Problem(tr("Could not create the print PDF."))
            }
            var pageBox = page.getBoxRect(.mediaBox)
            let data: NSDictionary = [kCGPDFContextMediaBox as String: NSData(bytes: &pageBox, length: MemoryLayout<CGRect>.size)]
            context.beginPDFPage(data)
            context.drawPDFPage(page)
            context.endPDFPage()
          }
        }
      }
    }
    return outputURL
  }

  static func makeReversedPDF(from sourceURL: URL) throws -> URL {
    guard let pdf = CGPDFDocument(sourceURL as CFURL), pdf.numberOfPages > 0,
      let firstPage = pdf.page(at: pdf.numberOfPages)
    else {
      throw Problem(tr("Could not create the print PDF."))
    }
    var mediaBox = firstPage.getBoxRect(.mediaBox)
    let outputURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("TankPrintAirPrintRev-\(UUID().uuidString).pdf")
    guard let sink = CGDataConsumer(url: outputURL as CFURL),
      let context = CGContext(consumer: sink, mediaBox: &mediaBox, nil)
    else {
      throw Problem(tr("Could not create the print PDF."))
    }
    do {
      defer { context.closePDF() }
      for pageIndex in stride(from: pdf.numberOfPages, through: 1, by: -1) {
        try autoreleasepool {
          guard let page = pdf.page(at: pageIndex) else {
            throw Problem(tr("Could not create the print PDF."))
          }
          var pageBox = page.getBoxRect(.mediaBox)
          let data: NSDictionary = [
            kCGPDFContextMediaBox as String: NSData(
              bytes: &pageBox, length: MemoryLayout<CGRect>.size)
          ]
          context.beginPDFPage(data)
          context.drawPDFPage(page)
          context.endPDFPage()
        }
      }
    }
    return outputURL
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

private final class ResultBox<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private var value: Value

  init(_ initial: Value) {
    self.value = initial
  }

  func set(_ newValue: Value) {
    lock.withLock { value = newValue }
  }

  func get() -> Value {
    lock.withLock { value }
  }
}

final class AirPrintBackend: @unchecked Sendable {
  private static let savedPrinterKey = "airPrintSavedPrinter"
  private static let faceUpReverseKey = "airPrintFaceUpReverse"
  private let lock = NSLock()
  private let defaults: UserDefaults
  let ledger: AirPrintLedger
  let driver: any AirPrintDriver
  private var storedPrinter: SavedAirPrintPrinter?
  private var storedOffline = false

  init(defaults: UserDefaults, driver: any AirPrintDriver = LiveAirPrintDriver()) {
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
      spool: { queue, file, _ in
        try backend.performSpool(queue: queue, file: file, attempt: nil)
      },
      spoolAttempt: { queue, file, _, attempt in
        try backend.performSpool(queue: queue, file: file, attempt: attempt)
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

  private func performSpool(queue: String, file: URL, attempt: UUID?) throws -> Int32 {
    guard let saved = savedPrinter, saved.urlString == queue, let url = saved.url else {
      AppLog.error("AirPrint", "performSpool blocked: printer identity/URL replaced")
      throw SubmissionBlock.replaced
    }
    if isOffline {
      AppLog.error("AirPrint", "performSpool blocked: printer marked offline by inspect")
      throw SubmissionBlock.unavailable
    }
    let request = pendingSubmission(for: queue, file: file, attempt: attempt)
    let reversePages = request.options.manual && compensateFaceUpReverse(for: queue)
    let match = try driver.printPDF(
      to: url, file: file, request: request, attempt: attempt, reversePages: reversePages)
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

  private var activeSubmission: Submission?

  func setActiveSubmission(_ submission: Submission?) {
    lock.withLock { activeSubmission = submission }
  }

  private func pendingSubmission(for queue: String, file: URL, attempt: UUID?) -> Submission {
    lock.withLock {
      if let activeSubmission, activeSubmission.queue == queue {
        return activeSubmission
      }
      var fallback = Options()
      fallback.color = 0
      fallback.quality = 1
      return Submission(
        queue: queue,
        options: fallback,
        copies: 1,
        profile: storedPrinter.map { Self.capabilities(supportsDuplex: $0.supportsDuplex) },
        feedProfile: nil,
        identity: storedPrinter?.asPrinter(reportedOffline: false).identity,
        padding: .blank
      )
    }
  }
}
