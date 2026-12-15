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
    id == "HP_Smart_Tank_510_series" ? "HP Smart Tank 519" : name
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
    return enabled.first { $0.id == "HP_Smart_Tank_510_series" }?.id
      ?? enabled.first(where: \.isDefault)?.id ?? enabled.first?.id ?? list.first?.id ?? ""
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

enum PrinterService {
  static func list() -> [Printer] {
    var dests: UnsafeMutablePointer<cups_dest_t>?
    let count = cupsGetDests2(nil, &dests)
    guard let dests, count > 0 else { return [] }
    defer { cupsFreeDests(count, dests) }
    return (0..<Int(count)).compactMap { i -> Printer? in
      let d = dests[i]
      guard d.instance == nil, let raw = d.name else { return nil }
      let id = String(cString: raw)
      func option(_ name: String) -> String {
        guard let value = cupsGetOption(name, d.num_options, d.options) else { return "" }
        return String(cString: value)
      }
      let uri = option("device-uri").lowercased()
      let info = option("printer-info")
      let reasons = option("printer-state-reasons")
      let ipp =
        uri.hasPrefix("ipp://") || uri.hasPrefix("ipps://")
        || (uri.hasPrefix("dnssd://") && (uri.contains("._ipp.") || uri.contains("._ipps.")))
      return Printer(
        id: id, name: info.isEmpty ? id : info, isDefault: d.is_default != 0,
        paused: option("printer-state") == "5" || reasons.contains("paused"),
        accepting: option("printer-is-accepting-jobs") != "false",
        reportedOffline: reasons.contains("offline") || reasons.contains("not-connected"),
        network: ipp, reasons: reasons)
    }.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
  }
  static func probe(_ printer: Printer) -> DeviceState {
    guard printer.network else { return printer.reportedOffline ? .unreachable : .unknown }
    guard let dest = cupsGetNamedDest(nil, printer.id, nil) else { return .unknown }
    defer { cupsFreeDests(1, dest) }
    return DeviceState(tp_device_state(dest))
  }
}
