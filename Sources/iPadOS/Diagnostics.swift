import Foundation
import OSLog

// Store bounded counts, never printer URLs/names, paths, free-form errors or
// timestamps. Older raw log files are not read or included in the new format.
struct AppLog: Sendable {
  static let shared = Self(
    suiteName: nil,
    legacyURL: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)
      .first?.appendingPathComponent("TankPrint-diag.log"))
  let suiteName: String?
  let legacyURL: URL?
  private var defaults: UserDefaults? {
    if let suiteName { return UserDefaults(suiteName: suiteName) }
    return .standard
  }
  private static let logger = Logger(subsystem: "local.tankprint.ipad", category: "app")
  private static let lock = NSLock()
  private static let key = "TankPrint.diagnosticEventCounts.v1"

  private static func sanitized(_ defaults: UserDefaults?) -> [DiagnosticEvent: Int] {
    let stored = defaults?.dictionary(forKey: key) ?? [:]
    var result = [DiagnosticEvent: Int]()
    for event in DiagnosticEvent.allCases {
      if let count = stored[event.rawValue] as? Int, count > 0 {
        result[event] = min(count, 9999)
      }
    }
    return result
  }

  func counts() -> [DiagnosticEvent: Int] {
    Self.lock.withLock { Self.sanitized(defaults) }
  }

  func record(_ event: DiagnosticEvent) {
    Self.logger.info("\(event.rawValue, privacy: .public)")
    Self.lock.withLock {
      guard let defaults else { return }
      var counts = Self.sanitized(defaults)
      counts[event] = min((counts[event] ?? 0) + 1, 9999)
      defaults.set(
        Dictionary(uniqueKeysWithValues: counts.map { ($0.key.rawValue, $0.value) }),
        forKey: Self.key)
    }
  }

  func clear() throws {
    try Self.lock.withLock {
      defaults?.removeObject(forKey: Self.key)
      if let legacyURL, FileManager.default.fileExists(atPath: legacyURL.path) {
        try FileManager.default.removeItem(at: legacyURL)
      }
    }
  }
}
