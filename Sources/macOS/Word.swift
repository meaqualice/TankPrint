import AppKit
import CryptoKit
import Foundation
import PDFKit

struct WordReference {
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

struct WordResult {
  let pdf: Data
  let reference: WordReference
  let reused: Bool
}

// Serializes access to Word. Never store document paths or rendered content in user defaults.
final class WordConverter {
  static let shared = WordConverter()
  private let lock = NSLock()
  private let cache = NSCache<NSData, NSData>()
  private let folder: URL
  private let libre: (Data) throws -> Data
  private let invoke: ([String]) throws -> String
  init(
    folder: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
      "Library/Caches/local.tankprint.desktop/Word"),
    libre: @escaping (Data) throws -> Data = LibreOffice.render,
    invoke: @escaping ([String]) throws -> String = WordConverter.script
  ) {
    self.libre = libre
    self.folder = folder
    self.invoke = invoke
    cache.countLimit = 12
    cache.totalCostLimit = 128 * 1024 * 1024
  }
  private static func script(_ args: [String]) throws -> String {
    if args.count == 1
      && NSRunningApplication.runningApplications(withBundleIdentifier: "com.microsoft.Word")
        .isEmpty
    {
      return "free"
    }
    guard let script = Bundle.main.url(forResource: "Word", withExtension: "applescript") else {
      throw Problem(tr("Word conversion script not found."))
    }
    let p = Process()
    let pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    p.arguments = [script.path] + args
    p.standardOutput = pipe
    p.standardError = pipe
    try p.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    let message = String(decoding: data, as: UTF8.self).trimmingCharacters(
      in: .whitespacesAndNewlines)
    if p.terminationStatus != 0 {
      if message.contains("-1743") {
        throw Problem(
          tr(
            "Allow TankPrint to control Microsoft Word in System Settings → Privacy & Security → Automation."
          ))
      }
      if message.contains("-1712") {
        throw Problem(tr("Word timed out. Check for an open dialog in Word."))
      }
      throw Problem(
        tr(
          "Word could not convert the file. Check that Microsoft Word is installed and activated.\n"
        ) + message)
    }
    return message
  }
  private func check(_ url: URL) throws {
    let result = try invoke([url.path])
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
  private func read(_ url: URL) throws -> Data {
    let data = try Data(contentsOf: url)
    guard data.starts(with: [0x50, 0x4b, 0x03, 0x04]) else {
      throw Problem(tr("Only unencrypted DOCX files are supported."))
    }
    return data
  }
  func verify(_ source: WordReference) throws {
    lock.lock()
    defer { lock.unlock() }
    try check(source.url)
    guard Data(SHA256.hash(data: try read(source.url))) == source.digest else {
      throw Problem(
        tr(
          "“%@” has changed. Remove the old copy and import the file again before printing.",
          source.url.lastPathComponent))
    }
  }
  func convert(
    _ original: URL, engine: DocumentEngine = .word,
    stage: (String) -> Void = { _ in }
  ) throws -> WordResult {
    lock.lock()
    defer { lock.unlock() }
    let url = original.standardizedFileURL.resolvingSymlinksInPath()
    stage(tr("Checking original"))
    try check(url)
    let data = try read(url)
    let digest = Data(SHA256.hash(data: data))
    let reference = WordReference(url: url, digest: digest, engine: engine)
    let key = (Data(engine.rawValue.utf8) + digest) as NSData
    stage(tr("Checking cache"))
    if let cached = cache.object(forKey: key) {
      return WordResult(pdf: cached as Data, reference: reference, reused: true)
    }
    stage(tr("Converting to PDF"))
    let pdf: Data
    switch engine {
    case .word: pdf = try renderWord(url, data)
    case .libre: pdf = try libre(data)
    }
    stage(tr("Checking converted pages"))
    guard let document = PDFDocument(data: pdf), document.pageCount > 0, document.allowsPrinting
    else {
      if engine == .word {
        throw WordExportFailure(reason: tr("Word did not produce a valid PDF."))
      }
      throw Problem(tr("LibreOffice did not produce a valid PDF."))
    }
    cache.setObject(pdf as NSData, forKey: key, cost: pdf.count)
    return WordResult(pdf: pdf, reference: reference, reused: false)
  }
  private func renderWord(_ url: URL, _ data: Data) throws -> Data {
    let fm = FileManager.default
    try fm.createDirectory(
      at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

    let stem = "TP-" + UUID().uuidString
    let input = folder.appendingPathComponent(stem + ".docx")
    let output = folder.appendingPathComponent(stem + ".pdf")
    defer {
      try? fm.removeItem(at: input)
      try? fm.removeItem(at: output)
    }
    try data.write(to: input, options: .atomic)
    let status: String
    do { status = try invoke([url.path, input.path, output.path, input.lastPathComponent]) } catch {
      throw WordExportFailure(reason: error.localizedDescription)
    }
    if status == "busy" { throw occupied(url) }
    guard status == "converted", let pdf = try? Data(contentsOf: output) else {
      throw WordExportFailure(
        reason: tr("Word did not return a printable PDF. Check for a prompt in Word."))
    }
    return pdf
  }
}

enum DocumentEngine: String, CaseIterable {
  case word = "Microsoft Word"
  case libre = "LibreOffice"
}

struct WordExportFailure: LocalizedError {
  let reason: String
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

  static func render(_ data: Data) throws -> Data {
    guard let binary = executable else {
      throw Problem(
        tr("LibreOffice was not found. Install it or select Microsoft Word in Settings."))
    }
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent(
      "TankPrint-LO-" + UUID().uuidString, isDirectory: true)
    try fm.createDirectory(
      at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: dir) }
    let input = dir.appendingPathComponent("source.docx")
    try data.write(to: input)
    // Isolate Writer from a user's open LibreOffice session and its preferences.
    let process = Process()
    process.executableURL = binary
    process.arguments = [
      "-env:UserInstallation=" + dir.appendingPathComponent("profile").absoluteString,
      "--headless", "--norestore", "--convert-to", "pdf:writer_pdf_Export", "--outdir", dir.path,
      input.path,
    ]
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    let finished = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in finished.signal() }
    try process.run()
    if finished.wait(timeout: .now() + 120) == .timedOut {
      if process.isRunning { process.terminate() }
      if finished.wait(timeout: .now() + 3) == .timedOut && process.isRunning {
        kill(process.processIdentifier, SIGKILL)
        process.waitUntilExit()
      }
      throw Problem(tr("LibreOffice conversion stopped after two minutes."))
    }
    guard process.terminationStatus == 0,
      let pdf = try? Data(contentsOf: dir.appendingPathComponent("source.pdf"))
    else {
      throw Problem(
        tr(
          "LibreOffice did not produce a PDF. Check whether the DOCX file is damaged or protected.")
      )
    }
    return pdf
  }
}
