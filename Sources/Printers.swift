import Foundation

struct Printer: Identifiable, Equatable {
  let id: String
  let name: String
  let isDefault: Bool
  let paused: Bool
  let accepting: Bool
  let reportedOffline: Bool
  let network: Bool
  var available: Bool { !paused && accepting }
  var title: String {
    id == "HP_Smart_Tank_510_series" ? "HP Smart Tank 519" : name
  }
  var queueStatus: String {
    if paused { return "队列已停用" }
    if !accepting { return "队列不接收任务" }
    if reportedOffline { return "队列报告离线" }
    return "队列已启用"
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
    case .checking: return "正在检测…"
    case .ready: return "在线 · 就绪"
    case .printing: return "在线 · 打印中"
    case .stopped: return "在线 · 已停止"
    case .refusing: return "在线 · 不接收任务"
    case .unreachable: return "离线或无法连接"
    case .unknown: return "在线状态未知"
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
        network: ipp)
    }.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
  }
  static func probe(_ printer: Printer) -> DeviceState {
    guard printer.network else { return printer.reportedOffline ? .unreachable : .unknown }
    guard let dest = cupsGetNamedDest(nil, printer.id, nil) else { return .unknown }
    defer { cupsFreeDests(1, dest) }
    return DeviceState(tp_device_state(dest))
  }
}
