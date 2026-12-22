import CryptoKit
import Foundation

struct Printer: Identifiable, Equatable {
  let id: String
  let name: String
  let isDefault: Bool
  let paused: Bool
  let accepting: Bool
  let reportedOffline: Bool
  let network: Bool
  var reasons = ""
  // Store a fingerprint only. A device URI may contain private network details.
  var identity: Data?
  static func fingerprint(uuid: String, uri: String, model: String) -> Data? {
    guard !uuid.isEmpty || !uri.isEmpty else { return nil }
    return Data(SHA256.hash(data: Data([uuid, uri, model].joined(separator: "\0").utf8)))
  }
  var issue: String? {
    if reasons.contains("media-empty") || reasons.contains("media-needed") {
      return tr("Out of paper")
    }
    if reasons.contains("media-jam") { return tr("Paper jam") }
    if reportedOffline { return tr("Queue reports offline") }
    if !available { return queueStatus }
    if reasons.contains("-error") { return reasons }
    return nil
  }
  var available: Bool { !paused && accepting }
  var title: String {
    name
  }
  var queueStatus: String {
    if paused { return tr("Queue paused") }
    if !accepting { return tr("Queue rejecting jobs") }
    if reportedOffline { return tr("Queue reports offline") }
    return tr("Queue enabled")
  }
  static func preferred(_ list: [Printer], saved: String) -> String {
    // Never redirect a saved job to a different destination on disappearance.
    if !saved.isEmpty { return saved }
    let enabled = list.filter(\.available)
    return enabled.first(where: \.isDefault)?.id ?? enabled.first?.id ?? list.first?.id ?? ""
  }
}

enum DeviceState: Equatable {
  case checking, ready, printing, stopped, refusing, unreachable, unknown
  init(_ value: Int32) {
    switch value {
    case 3: self = .ready
    case 4: self = .printing
    case 5: self = .stopped
    case 6: self = .refusing
    case -1: self = .unreachable
    default: self = .unknown
    }
  }
  var label: String {
    switch self {
    case .checking: return tr("Checking…")
    case .ready: return tr("Online · Ready")
    case .printing: return tr("Online · Printing")
    case .stopped: return tr("Online · Stopped")
    case .refusing: return tr("Online · Not accepting jobs")
    case .unreachable: return tr("Offline or unreachable")
    case .unknown: return tr("Status unknown")
    }
  }
}
