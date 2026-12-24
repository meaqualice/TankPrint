import AppKit
import CryptoKit
import Darwin
import Foundation
import PDFKit
import os

struct WordReference: Sendable {
  let url: URL
  let digest: Data
  let engine: DocumentEngine
}

extension Source {
  var word: WordReference? {
    get { external?.payload as? WordReference }
    set {
      external = newValue.map { reference in
        ExternalSource(
          url: reference.url,
          verify: { try WordConverter.shared.verify(reference) },
          payload: reference)
      }
    }
  }
}

struct WordResult: Sendable {
  let pdf: Data
  let reference: WordReference
  let reused: Bool
}

private func checkConversion(_ operation: Operation?) throws {
  if operation?.isCancelled == true { throw CancellationError() }
}

// Only controls the child we spawned (osascript or the isolated headless soffice), never Word.app
// or another user's office session. A regular, unlinked file avoids a pipe/EOF deadlock if a
// modal dialog blocks automation or a descendant inherits its output descriptor.
enum ConversionProcess {
  struct Result {
    let status: Int32
    let output: String
  }
  static func run(
    executable: URL, arguments: [String], operation: Operation?,
    seconds: Double, timeoutMessage: String, captureOutput: Bool = false
  ) throws -> Result {
    try checkConversion(operation)
    let process = Process()
    process.executableURL = executable
    process.arguments = arguments
    process.standardInput = FileHandle.nullDevice
    let output: FileHandle
    if captureOutput {
      let temp = FileManager.default.temporaryDirectory.appendingPathComponent(
        "TankPrint-script-" + UUID().uuidString)
      let fd = Darwin.open(temp.path, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
      guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
      output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
      do { try FileManager.default.removeItem(at: temp) } catch {
        try? output.close()
        throw error
      }
    } else {
      output = .nullDevice
    }
    defer { if captureOutput { try? output.close() } }

    process.standardOutput = output
    process.standardError = output
    let done = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in done.signal() }
    try process.run()
    let deadline = DispatchTime.now() + seconds
    while done.wait(timeout: min(deadline, .now() + .milliseconds(40))) == .timedOut {
      if operation?.isCancelled == true || DispatchTime.now() >= deadline {
        if process.isRunning { process.terminate() }
        if done.wait(timeout: .now() + .milliseconds(750)) == .timedOut && process.isRunning {
          Darwin.kill(process.processIdentifier, SIGKILL)
        }
        process.waitUntilExit()
        try checkConversion(operation)
        throw Problem(timeoutMessage)
      }
    }
    try checkConversion(operation)
    if !captureOutput { return Result(status: process.terminationStatus, output: "") }
    try output.seek(toOffset: 0)
    let bytes = try output.read(upToCount: 16 * 1024) ?? Data()
    return Result(
      status: process.terminationStatus,
      output: String(decoding: bytes, as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines))
  }
}

// Engine invocations are serialized, including the fingerprint checks. Waiting for the engine
// is cancellable too. Temporary PDFKit objects stay on the calling worker; only immutable
// bytes, a URL and its fingerprint are returned. NSCache never escapes its short lock.
final class WordConverter: Sendable {
  static let shared = WordConverter()
  private let gate = DispatchSemaphore(value: 1)
  private let cache: OSAllocatedUnfairLock<NSCache<NSData, NSData>>
  private let folder: URL?
  typealias LibreDriver = @Sendable (Data, Operation?) throws -> Data
  typealias WordDriver = @Sendable ([String], Operation?) throws -> String
  private let libre: LibreDriver
  private let invoke: WordDriver
  init(
    folder: URL? = nil,
    libre: @escaping LibreDriver = { try LibreOffice.render($0, operation: $1) },
    invoke: @escaping WordDriver = { try WordConverter.script($0, operation: $1) }
  ) {
    self.libre = libre
    self.folder = folder
    self.invoke = invoke
    let stored = NSCache<NSData, NSData>()
    stored.countLimit = 12
    stored.totalCostLimit = 128 * 1024 * 1024
    cache = .init(uncheckedState: stored)
  }
  private static func script(_ args: [String], operation: Operation?) throws -> String {
    let cleanup = args.first == "--close-owned-copy"
    let tempQuery = args.first == "--temporary-items"
    if ((args.count == 1 && !tempQuery) || cleanup)
      && NSRunningApplication.runningApplications(withBundleIdentifier: "com.microsoft.Word")
        .isEmpty
    {
      return cleanup ? "closed" : "free"
    }
    guard let script = Bundle.main.url(forResource: "Word", withExtension: "applescript") else {
      throw Problem(tr("Word conversion script not found."))
    }
    let timeout = tr("Word timed out. Check for an open dialog in Word.")
    let result = try ConversionProcess.run(
      executable: URL(fileURLWithPath: "/usr/bin/osascript"), arguments: [script.path] + args,
      operation: operation, seconds: cleanup ? 3 : (args.count == 1 ? 10 : 95),
      timeoutMessage: timeout, captureOutput: true)
    if result.status != 0 { throw Self.automationError(result.output) }
    return result.output
  }
  // Only the dedicated marker from the PDF save call identifies this failure. A bare
  // -1708 can also come from Word opening, resolving or closing a document.
  static func automationError(_ output: String) -> WordAutomationFailure {
    if output.contains("TANKPRINT_WORD_PDF_EXPORT_UNHANDLED"), output.contains("(-1708)") {
      return WordAutomationFailure(
        tr(
          "Word opened its temporary copy but rejected PDF export (-1708). Save your open Word documents and quit Word completely (⌘Q), then retry this Word import. TankPrint can open Word again as needed. No extra folder access is required. If it still fails, check for official Word updates, or choose LibreOffice for this file."
        ), restartRecommended: true)
    }
    if output.contains("-1743") {
      return WordAutomationFailure(
        tr(
          "Allow TankPrint to control Microsoft Word in System Settings → Privacy & Security → Automation."
        ))
    }
    if output.contains("-1712") {
      return WordAutomationFailure(tr("Word timed out. Check for an open dialog in Word."))
    }
    return WordAutomationFailure(
      tr("Word could not convert the file. Check that Microsoft Word is installed and activated.\n")
        + output)
  }
  private func withEngine<T>(_ operation: Operation?, _ body: () throws -> T) throws -> T {
    try checkConversion(operation)
    while gate.wait(timeout: .now() + .milliseconds(40)) == .timedOut {
      try checkConversion(operation)
    }
    defer { gate.signal() }
    try checkConversion(operation)
    return try body()
  }
  private func check(_ url: URL, _ operation: Operation?) throws {
    try checkConversion(operation)
    let result = try invoke([url.path], operation)
    if result == "busy" { throw occupied(url) }
    guard result == "free" else {
      throw Problem(tr("Could not check whether the document is in use. Try again."))
    }
  }
  private func occupied(_ url: URL) -> Problem {
    Problem(
      tr(
        "“%@” is open in Word and cannot be printed. Close it in Word and try again.",
        url.lastPathComponent))
  }

  // Chunk input so that canceling a large DOCX also interrupts hashing. The final check needs
  // only the digest, not a second in-memory copy of the document.
  private func read(_ url: URL, keepingBytes: Bool, operation: Operation?) throws
    -> (bytes: Data, digest: Data)
  {
    let reader = try FileHandle(forReadingFrom: url)
    defer { try? reader.close() }
    var bytes = Data()
    var hash = SHA256()
    var prefix = Data()
    while true {
      try checkConversion(operation)
      guard let chunk = try reader.read(upToCount: 512 * 1024), !chunk.isEmpty else { break }
      if prefix.count < 4 { prefix.append(contentsOf: chunk.prefix(4 - prefix.count)) }
      hash.update(data: chunk)
      if keepingBytes { bytes.append(chunk) }
    }
    guard Array(prefix) == [0x50, 0x4b, 0x03, 0x04] else {
      throw Problem(tr("Only unencrypted DOCX files are supported."))
    }
    return (bytes, Data(hash.finalize()))
  }
  private func verifyCurrent(_ source: WordReference, _ operation: Operation?) throws {
    try check(source.url, operation)
    guard try read(source.url, keepingBytes: false, operation: operation).digest == source.digest
    else {
      throw Problem(
        tr(
          "“%@” has changed. Remove the old copy and import the file again before printing.",
          source.url.lastPathComponent))
    }
  }
  func verify(_ source: WordReference) throws {
    try withEngine(nil) { try verifyCurrent(source, nil) }
  }
  func convert(
    _ original: URL, engine: DocumentEngine = .word, operation: Operation? = nil,
    stage: (String) -> Void = { _ in }
  ) throws -> WordResult {
    try withEngine(operation) {
      let url = original.standardizedFileURL.resolvingSymlinksInPath()
      stage(tr("Checking original"))
      try check(url, operation)
      let input = try read(url, keepingBytes: true, operation: operation)
      let reference = WordReference(url: url, digest: input.digest, engine: engine)
      let key = (Data(engine.rawValue.utf8) + input.digest) as NSData
      stage(tr("Checking cache"))
      try checkConversion(operation)
      if let cached = cache.withLockUnchecked({ $0.object(forKey: key) as Data? }) {
        return WordResult(pdf: cached, reference: reference, reused: true)
      }
      stage(tr("Converting to PDF"))
      let pdf: Data
      switch engine {
      case .word: pdf = try renderWord(url, input.bytes, operation)
      case .libre: pdf = try libre(input.bytes, operation)
      }
      try checkConversion(operation)
      stage(tr("Checking converted pages"))
      // A standard Save Apple event can report success while writing zero bytes, or save
      // an OOXML ZIP with a .pdf suffix. Neither the extension nor exit status is proof.
      guard pdf.starts(with: "%PDF-".utf8), let document = PDFDocument(data: pdf),
        document.pageCount > 0, !document.isLocked, document.allowsPrinting
      else {
        if engine == .word {
          throw WordExportFailure(reason: tr("Word did not produce a valid PDF."))
        }
        throw Problem(tr("LibreOffice did not produce a valid PDF."))
      }
      // The external engine may have taken minutes. A changed or newly open original must not
      // be accepted or cached as though this were a rendering of its current contents.
      try verifyCurrent(reference, operation)
      try checkConversion(operation)
      cache.withLockUnchecked { $0.setObject(pdf as NSData, forKey: key, cost: pdf.count) }
      return WordResult(pdf: pdf, reference: reference, reused: false)
    }
  }
  // Word is sandboxed even when TankPrint is not. Ask Word for its standard Temporary
  // Items directory rather than assuming it can open TankPrint's private caches. Do not
  // infer permission, enumerate its directory, or fall back to a user's Documents folder.
  private func wordScratchFolder(_ operation: Operation?) throws -> URL {
    if let folder { return folder }
    let answer = try invoke(["--temporary-items"], operation)
    try checkConversion(operation)
    guard answer.hasPrefix("/") else {
      throw Problem(tr("Word could not provide a standard temporary folder."))
    }
    let requested = URL(fileURLWithPath: answer, isDirectory: true).standardizedFileURL
      .resolvingSymlinksInPath()
    let fm = FileManager.default
    let standard = [
      fm.homeDirectoryForCurrentUser.appendingPathComponent(
        "Library/Containers/com.microsoft.Word/Data/tmp/TemporaryItems", isDirectory: true),
      fm.temporaryDirectory.appendingPathComponent("TemporaryItems", isDirectory: true),
    ].map { $0.standardizedFileURL.resolvingSymlinksInPath().path }
    guard standard.contains(requested.path) else {
      throw Problem(tr("Word could not provide a standard temporary folder."))
    }
    return requested
  }

  private func renderWord(_ url: URL, _ data: Data, _ operation: Operation?) throws -> Data {
    let fm = FileManager.default
    let stem = "TP-" + UUID().uuidString
    let job: URL
    do {
      let base = try wordScratchFolder(operation)
      try checkConversion(operation)
      job = base.appendingPathComponent(stem, isDirectory: true)
      try fm.createDirectory(
        at: job, withIntermediateDirectories: folder != nil,
        attributes: [.posixPermissions: 0o700])
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      try checkConversion(operation)
      throw WordExportFailure(
        reason:
          tr(
            "Word’s temporary folder could not be used. Check folder access in Word or use LibreOffice."
          )
          + "\n" + error.localizedDescription)
    }
    defer { try? fm.removeItem(at: job) }
    let input = job.appendingPathComponent(stem + ".docx")
    let output = job.appendingPathComponent(stem + ".pdf")
    try checkConversion(operation)
    do { try data.write(to: input, options: .atomic) } catch {
      try checkConversion(operation)
      throw WordExportFailure(
        reason: tr(
          "Word’s temporary folder could not be used. Check folder access in Word or use LibreOffice."
        )
          + "\n" + error.localizedDescription)
    }
    let status: String
    do {
      status = try invoke([url.path, input.path, output.path, input.lastPathComponent], operation)
    } catch {
      // osascript exiting does not quit Word. Tell it to close *only* this UUID/path if open.
      // A modal user dialog can prevent this best-effort cleanup; never dismiss it or quit the
      // user's app. The per-job directory is still unlinked and this result is never cached.
      _ = try? invoke(["--close-owned-copy", input.path], nil)
      if error is CancellationError || operation?.isCancelled == true { throw CancellationError() }
      throw WordExportFailure(
        reason: error.localizedDescription,
        restartRecommended: (error as? WordAutomationFailure)?.restartRecommended == true)
    }
    try checkConversion(operation)
    if status == "busy" { throw occupied(url) }
    guard status == "converted", let pdf = try? Data(contentsOf: output) else {
      throw WordExportFailure(
        reason: tr("Word did not return a printable PDF. Check for a prompt in Word."))
    }
    return pdf
  }
}

enum DocumentEngine: String, CaseIterable, Sendable {
  case word = "Microsoft Word"
  case libre = "LibreOffice"
}

struct WordAutomationFailure: LocalizedError {
  let message: String
  let restartRecommended: Bool
  init(_ message: String, restartRecommended: Bool = false) {
    self.message = message
    self.restartRecommended = restartRecommended
  }
  var errorDescription: String? { message }
}

struct WordExportFailure: LocalizedError {
  let reason: String
  let restartRecommended: Bool
  init(reason: String, restartRecommended: Bool = false) {
    self.reason = reason
    self.restartRecommended = restartRecommended
  }
  var errorDescription: String? { reason }
}

enum LibreOffice {
  static var executable: URL? {
    var apps = [
      "/Applications/LibreOffice.app",
      FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
        "Applications/LibreOffice.app"
      ).path,
    ].map { URL(fileURLWithPath: $0) }
    if let registered = NSWorkspace.shared.urlForApplication(
      withBundleIdentifier: "org.libreoffice.script")
    {
      apps.append(registered)
    }
    return apps.map { $0.appendingPathComponent("Contents/MacOS/soffice") }.first {
      FileManager.default.isExecutableFile(atPath: $0.path)
    }
  }
  static func render(_ data: Data, operation: Operation?) throws -> Data {
    guard let binary = executable else {
      throw Problem(
        tr("LibreOffice was not found. Install it or select Microsoft Word in Settings."))
    }
    return try render(
      data, operation: operation, binary: binary, root: FileManager.default.temporaryDirectory)
  }

  // The per-invocation profile prevents a user's running soffice from receiving this job.
  static func render(
    _ data: Data, operation: Operation?, binary: URL, root: URL, seconds: Double = 120
  ) throws -> Data {
    let fm = FileManager.default
    let dir = root.appendingPathComponent("TankPrint-LO-" + UUID().uuidString, isDirectory: true)
    try checkConversion(operation)
    try fm.createDirectory(
      at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: dir) }
    let input = dir.appendingPathComponent("source.docx")
    try data.write(to: input)
    let run = try ConversionProcess.run(
      executable: binary,
      arguments: [
        "-env:UserInstallation=" + dir.appendingPathComponent("profile").absoluteString,
        "--headless", "--norestore", "--convert-to", "pdf:writer_pdf_Export", "--outdir", dir.path,
        input.path,
      ], operation: operation, seconds: seconds,
      timeoutMessage: tr("LibreOffice conversion stopped after two minutes."))
    guard run.status == 0, let pdf = try? Data(contentsOf: dir.appendingPathComponent("source.pdf"))
    else {
      throw Problem(
        tr(
          "LibreOffice did not produce a PDF. Check whether the DOCX file is damaged or protected.")
      )
    }
    try checkConversion(operation)
    return pdf
  }
}
