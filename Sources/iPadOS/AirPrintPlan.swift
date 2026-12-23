import CoreGraphics
import Foundation

func ui(_ zh: String, _ en: String) -> String {
  AppLanguage.isEnglish ? en : zh
}

extension AirPrintBackend {
  // Keep the original JSON portable. Only the active draft is adapted.
  static func draft(_ original: Options, supportsDuplex: Bool) -> Options {
    let caps = capabilities(supportsDuplex: supportsDuplex)
    var draft = caps.adjusted(original)
    // A desktop preset can carry driver-specific paper IDs and margins.
    // Prefer equivalent physical dimensions before falling back to A4.
    let wanted = original.selectedPaper
    let matches = standardPapers.filter { $0.width == wanted.width && $0.height == wanted.height }
    draft.stock = matches.first { $0.borderless == wanted.borderless } ?? matches.first ?? .a4
    draft.color = original.color == 5 ? 0 : draft.color
    draft.quality = original.quality == 2 ? 2 : 1
    if original.automatic && !supportsDuplex { draft.duplex = 1 }
    if original.booklet && draft.duplex != 4 { draft.duplex = 1 }
    return draft
  }
}

extension ReviewSnapshot {
  func airPrintCheck() -> Preflight {
    var result = check()
    guard let profile = inputs.job.profile else {
      result.errors.append(SubmissionBlock.unknown.localizedDescription)
      return result
    }
    do { _ = try inputs.job.checkedArguments(profile) }
    catch {
      if result.errors.isEmpty { result.errors.append(error.localizedDescription) }
    }
    return result
  }
}

// The direct path receives the exact pass file produced by PrintFiles (or the
// extracted continuation). The panel must render that same execution stream.
// Only copy counts delegated to hardware are expanded here, exactly once.
struct AirPrintPacket: Sendable {
  let url: URL
  let pages: Int
  private let owner: PrintFiles?

  static func panel(_ snapshot: ReviewSnapshot) throws -> Self {
    guard !snapshot.plan.twoPass, snapshot.plan.matches(snapshot.inputs.job, snapshot.docs),
      snapshot.airPrintCheck().errors.isEmpty
    else { throw SubmissionBlock.changed }
    let files = try PrintFiles()
    try Renderer.write(snapshot.docs, snapshot.plan.first, snapshot.plan.options, to: files.front)
    return try Self(source: files.front, request: snapshot.inputs.job, owner: files)
  }

  init(source: URL, request: Submission, owner: PrintFiles? = nil) throws {
    guard let pdf = CGPDFDocument(source as CFURL), pdf.numberOfPages > 0,
      (1...99).contains(request.copies),
      !request.options.manual || request.airPrintReverse != nil
    else { throw SubmissionBlock.changed }
    let count = pdf.numberOfPages
    let reverse = request.options.manual && request.airPrintReverse == true && count > 1
    pages = try PrintBudget.product(count, request.deviceCopies)
    guard reverse || request.deviceCopies > 1 else {
      url = source
      self.owner = owner
      return
    }
    let files = try PrintFiles()
    self.owner = files
    url = files.front
    let space = PrintSpace()
    try space.require(files.folder, PrintBudget.sum(PrintSpace.size(source),
      PrintBudget.product(pages, PrintBudget.pageRecord)))
    var box = CGRect(origin: .zero, size: request.options.size)
    guard let sink = CGDataConsumer(url: url as CFURL),
      let out = CGContext(consumer: sink, mediaBox: &box, nil)
    else { throw Problem(tr("Could not create the print PDF.")) }
    do {
      defer { out.closePDF() }
      for i in 0..<pages {
        try Task.checkCancellation()
        try autoreleasepool {
          let index = reverse ? count - (i % count) : i % count + 1
          guard let page = pdf.page(at: index) else { throw SubmissionBlock.changed }
          out.beginPDFPage(nil)
          out.drawPDFPage(page)
          out.endPDFPage()
        }
        try space.require(files.folder)
      }
    }
    guard CGPDFDocument(url as CFURL)?.numberOfPages == pages else {
      throw Problem(tr("Could not create the print PDF."))
    }
  }
}

extension RecoveryStore.Record {
  func airPrintCounts(for id: UUID?) -> (sheets: Int, blanks: Int)? {
    guard let id, let attempt = attempts.first(where: { $0.id == id }) else { return nil }
    let skipped = Set(attempt.excluded ?? [])
    var blanks = 0
    for position in attempt.range where !skipped.contains(position) {
      let sheet = sheets[ordinal(position, attempt.pass) % sheets.count]
      if (attempt.pass == .first ? sheet.back : sheet.front).isPadding { blanks += 1 }
    }
    return (attempt.range.count - skipped.count, blanks)
  }
}

// Linearize timeout, immediate start failure and callbacks. Once expired,
// queued work cannot start and a late callback cannot complete a newer job.
final class AirPrintReply<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private let signal = DispatchSemaphore(value: 0)
  private var started = false
  private var answer: Result<Value, Error>?

  var pending: Bool { lock.withLock { answer == nil } }

  func begin() -> Bool {
    lock.withLock {
      guard !started, answer == nil else { return false }
      started = true
      return true
    }
  }

  @discardableResult
  func finish(_ result: Result<Value, Error>) -> Bool {
    lock.withLock {
      guard answer == nil else { return false }
      answer = result
      signal.signal()
      return true
    }
  }

  func value(seconds: Double) async throws -> Value {
    try await withCheckedThrowingContinuation { continuation in
      DispatchQueue.global(qos: .utility).async {
        continuation.resume(with: Result { try self.wait(seconds: seconds) })
      }
    }
  }

  func wait(seconds: Double) throws -> Value {
    _ = signal.wait(timeout: .now() + seconds)
    return try lock.withLock {
      if answer == nil {
        answer = started ? .failure(Problem(ui(
          "未收到 AirPrint 回执。请先确认设备停止出纸并核对纸叠，切勿直接重发。",
          "No AirPrint receipt. Wait for output to stop and inspect the stack before retrying."
        ))) : .failure(SubmissionBlock.unavailable)
      }
      return try answer!.get()
    }
  }
}
