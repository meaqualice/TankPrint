import Foundation
import OSLog
import SwiftUI
import UniformTypeIdentifiers

enum AppLog {
  private static let logger = Logger(subsystem: "local.tankprint.ipad", category: "app")
  private static let lock = NSLock()
  private static let maxBytes = 256 * 1024

  static var fileURL: URL {
    let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
    return caches.appendingPathComponent("TankPrint-diag.log")
  }

  private static let formatter: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f
  }()

  static func info(_ category: String, _ message: String) {
    logger.info("[\(category, privacy: .public)] \(message, privacy: .public)")
    append(level: "INFO", category: category, message: message)
  }

  static func error(_ category: String, _ message: String) {
    logger.error("[\(category, privacy: .public)] \(message, privacy: .public)")
    append(level: "ERROR", category: category, message: message)
  }

  static func readAll() -> String {
    lock.withLock {
      (try? String(contentsOf: fileURL, encoding: .utf8)) ?? ""
    }
  }

  static func clear() {
    lock.withLock {
      try? FileManager.default.removeItem(at: fileURL)
    }
  }

  private static func append(level: String, category: String, message: String) {
    let timestamp = formatter.string(from: Date())
    let line = "\(timestamp) [\(level)] [\(category)] \(message)\n"
    guard let data = line.data(using: .utf8) else { return }
    lock.withLock {
      let fm = FileManager.default
      let url = fileURL
      try? fm.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      if let attrs = try? fm.attributesOfItem(atPath: url.path),
        let size = attrs[.size] as? Int, size > maxBytes,
        let existing = try? Data(contentsOf: url)
      {
        let keep = existing.suffix(maxBytes / 2)
        try? keep.write(to: url, options: .atomic)
      }
      if fm.fileExists(atPath: url.path), let handle = try? FileHandle(forWritingTo: url) {
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data)
      } else {
        try? data.write(to: url, options: .atomic)
      }
    }
  }
}

struct TextLogDocument: FileDocument {
  static var readableContentTypes: [UTType] { [.plainText] }
  let text: String

  init(text: String) {
    self.text = text
  }

  init(configuration: ReadConfiguration) throws {
    guard let data = configuration.file.regularFileContents,
      let text = String(data: data, encoding: .utf8)
    else { throw CocoaError(.fileReadCorruptFile) }
    self.text = text
  }

  func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
    FileWrapper(regularFileWithContents: Data(text.utf8))
  }
}
