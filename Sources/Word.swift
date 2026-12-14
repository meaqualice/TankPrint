import AppKit
import CryptoKit
import Foundation
import PDFKit

struct WordReference {
  let url: URL
  let digest: Data
  let engine: DocumentEngine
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
      throw Problem("未找到 Word 转换脚本。")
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
        throw Problem("请在系统设置 → 隐私与安全性 → 自动化中允许 TankPrint 控制 Microsoft Word。")
      }
      if message.contains("-1712") { throw Problem("Word 响应超时，请检查是否有待处理的 Word 对话框。") }
      throw Problem("Word 未能完成转换，请确认已安装并激活 Microsoft Word。\n" + message)
    }
    return message
  }
  private func check(_ url: URL) throws {
    let result = try invoke([url.path])
    if result == "busy" { throw occupied(url) }
    guard result == "free" else { throw Problem("无法确认文档是否正在使用，请重试。") }
  }
  private func occupied(_ url: URL) -> Problem {
    Problem("《\(url.lastPathComponent)》正在 Word 中使用，不可打印。请关闭该文档后重试。")
  }
  private func read(_ url: URL) throws -> Data {
    let data = try Data(contentsOf: url)
    guard data.starts(with: [0x50, 0x4b, 0x03, 0x04]) else { throw Problem("仅支持未加密的 DOCX 文件。") }
    return data
  }
  func verify(_ source: WordReference) throws {
    lock.lock()
    defer { lock.unlock() }
    try check(source.url)
    guard Data(SHA256.hash(data: try read(source.url))) == source.digest else {
      throw Problem("《\(source.url.lastPathComponent)》已更改，请移除旧文档并重新导入后再打印。")
    }
  }
  func convert(_ original: URL, engine: DocumentEngine = .word) throws -> WordResult {
    lock.lock()
    defer { lock.unlock() }
    let url = original.standardizedFileURL.resolvingSymlinksInPath()
    try check(url)
    let data = try read(url)
    let digest = Data(SHA256.hash(data: data))
    let reference = WordReference(url: url, digest: digest, engine: engine)
    let key = (Data(engine.rawValue.utf8) + digest) as NSData
    if let cached = cache.object(forKey: key) {
      return WordResult(pdf: cached as Data, reference: reference, reused: true)
    }
    let pdf: Data
    switch engine {
    case .word: pdf = try renderWord(url, data)
    case .libre: pdf = try libre(data)
    }
    guard let document = PDFDocument(data: pdf), document.pageCount > 0, document.allowsPrinting
    else {
      if engine == .word { throw WordExportFailure(reason: "Word 未生成有效 PDF。") }
      throw Problem("LibreOffice 未生成有效 PDF。")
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
      throw WordExportFailure(reason: "Word 没有返回可打印的 PDF，请检查 Word 中的提示。")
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
      throw Problem("未找到 LibreOffice。请安装后重试，或在设置中选择 Microsoft Word。")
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
      throw Problem("LibreOffice 转换超过两分钟，已停止。")
    }
    guard process.terminationStatus == 0,
      let pdf = try? Data(contentsOf: dir.appendingPathComponent("source.pdf"))
    else {
      throw Problem("LibreOffice 未生成 PDF，请检查 DOCX 是否损坏或受保护。")
    }
    return pdf
  }
}
