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
        network: ipp, reasons: reasons,
        identity: Printer.fingerprint(
          uuid: option("printer-uuid"), uri: option("device-uri"),
          model: option("printer-make-and-model")))
    }.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
  }
  static func inspect(_ printer: Printer) -> (DeviceState, PrinterCapabilities) {
    let fallback: DeviceState = printer.reportedOffline ? .unreachable : .unknown
    guard let dest = cupsGetNamedDest(nil, printer.id, nil) else { return (fallback, .init()) }
    defer { cupsFreeDests(1, dest) }
    var queue = PrinterCapabilities()
    if let response = tp_attributes(dest, 0) {
      let attributes = IPPAttributes(response)
      queue = attributes.capabilities()
      queue.fromQueue = true
      let refused = attributes.state == .refusing
      ippDelete(response)
      if refused { return (.refusing, queue) }
    }
    guard printer.network else { return (fallback, queue) }
    guard let response = tp_attributes(dest, 1) else { return (.unreachable, queue) }
    defer { ippDelete(response) }
    let live = IPPAttributes(response)
    var device = live.capabilities()
    device.fromDevice = true
    return (live.state, queue.merging(device))
  }
}

// Borrow the response only while decoding. No CUPS pointers escape the worker.
struct IPPAttributes {
  let response: OpaquePointer
  init(_ response: OpaquePointer) { self.response = response }
  func integer(_ key: String) -> Int? {
    guard let a = ippFindAttribute(response, key, IPP_TAG_INTEGER) else { return nil }
    return Int(ippGetInteger(a, 0))
  }
  var state: DeviceState {
    if let accept = ippFindAttribute(response, "printer-is-accepting-jobs", IPP_TAG_BOOLEAN),
      ippGetBoolean(accept, 0) == 0
    {
      return .refusing
    }
    guard let a = ippFindAttribute(response, "printer-state", IPP_TAG_ENUM) else { return .unknown }
    return DeviceState(ippGetInteger(a, 0))
  }
  func values<T: Hashable>(_ key: String, _ tag: ipp_tag_t, _ read: (OpaquePointer, Int32) -> T?)
    -> [T]
  {
    guard let attr = ippFindAttribute(response, key, tag) else { return [] }
    var seen = Set<T>()
    return (0..<ippGetCount(attr)).compactMap { index in
      guard let value = read(attr, index), seen.insert(value).inserted else { return nil }
      return value
    }
  }
  func keys(_ key: String) -> [String] {
    values(key, IPP_TAG_KEYWORD) { a, i in
      guard let raw = ippGetString(a, i, nil) else { return nil }
      let value = String(cString: raw)
      guard !value.isEmpty, value.utf8.count <= 255,
        !value.contains(where: { $0.isWhitespace || $0 == "," || $0 == "=" })
      else { return nil }
      return value
    }
  }
  private func papers() -> [Paper] {
    let database: [Paper] = values("media-col-database", IPP_TAG_BEGIN_COLLECTION) { a, i in
      guard let item = ippGetCollection(a, i),
        let dims = ippFindAttribute(item, "media-size", IPP_TAG_BEGIN_COLLECTION),
        let pair = ippGetCollection(dims, 0)
      else { return nil }
      let size = IPPAttributes(pair)
      let data = IPPAttributes(item)
      guard let w = size.integer("x-dimension"), let h = size.integer("y-dimension"),
        let left = data.integer("media-left-margin"),
        let bottom = data.integer("media-bottom-margin"),
        let right = data.integer("media-right-margin"), let top = data.integer("media-top-margin")
      else { return nil }
      let sheet = Paper(
        id: data.keys("media-size-name").first ?? "-", width: w, height: h,
        margins: .init(left: left, bottom: bottom, right: right, top: top))
      return sheet.valid ? sheet : nil
    }
    let names = keys("media-supported")
    if names.isEmpty {
      var seen = Set<String>()
      return database.filter { $0.id != "-" && seen.insert($0.id).inserted }
    }
    return names.compactMap { key in
      guard !key.hasPrefix("custom_min_"), !key.hasPrefix("custom_max_") else { return nil }
      guard let m = pwgMediaForPWG(key) ?? pwgMediaForLegacy(key) ?? pwgMediaForPPD(key) else {
        return database.first { $0.id == key }
      }
      var paper = Paper(id: key, width: Int(m.pointee.width), height: Int(m.pointee.length))
      guard paper.valid else { return nil }
      let matches = database.filter { $0.width == paper.width && $0.height == paper.height }
      let zero = paper.borderless || key.lowercased().contains("borderless")
      let variants = matches.filter { $0.borderless == zero }
      // Some devices describe several trays with different margins for a single size.
      // Use their common printable area until more specific combinations are known.
      let exact = variants.filter { $0.id == key }
      let candidates = exact.isEmpty ? variants : exact
      if !candidates.isEmpty {
        let edges = candidates.compactMap(\.margins)
        paper.margins = .init(
          left: edges.map(\.left).max() ?? 0, bottom: edges.map(\.bottom).max() ?? 0,
          right: edges.map(\.right).max() ?? 0, top: edges.map(\.top).max() ?? 0)
      } else if matches.count == 1 {
        paper.margins = matches.first?.margins
      }
      if !paper.valid { return nil }
      return paper
    }
  }
  func capabilities() -> PrinterCapabilities {
    var c = PrinterCapabilities()
    c.papers = papers()
    c.mediaRules = values("media-col-database", IPP_TAG_BEGIN_COLLECTION) { a, i in
      guard let item = ippGetCollection(a, i),
        let dims = ippFindAttribute(item, "media-size", IPP_TAG_BEGIN_COLLECTION),
        let pair = ippGetCollection(dims, 0)
      else { return nil }
      let size = IPPAttributes(pair)
      let data = IPPAttributes(item)
      guard let w = size.integer("x-dimension"), let h = size.integer("y-dimension") else {
        return nil
      }
      return PrinterCapabilities.MediaRule(
        width: w, height: h, type: data.keys("media-type").first,
        source: data.keys("media-source").first)
    }
    c.defaultPaper = keys("media-default").first
    c.media = keys("media-type-supported").filter { $0 != "auto" }
    c.sources = keys("media-source-supported").filter { $0 != "auto" }
    c.sides = keys("sides-supported")
    c.colors = keys("print-color-mode-supported")
    c.quality = values("print-quality-supported", IPP_TAG_ENUM) { a, i in
      let value = Int(ippGetInteger(a, i)) - 3
      return (0...2).contains(value) ? value : nil
    }
    c.resolutions = values("printer-resolution-supported", IPP_TAG_RESOLUTION) { a, i in
      var y: Int32 = 0
      var units = IPP_RES_PER_INCH
      let x = ippGetResolution(a, i, &y, &units)
      guard x > 0, y > 0 else { return nil }
      return (x == y ? "\(x)" : "\(x)x\(y)") + (units == IPP_RES_PER_INCH ? "dpi" : "dpcm")
    }
    if let a = ippFindAttribute(response, "copies-supported", IPP_TAG_RANGE) {
      var upper: Int32 = 0
      _ = ippGetRange(a, 0, &upper)
      if upper > 0 { c.maxCopies = min(99, Int(upper)) }
    }
    c.optimization = keys("print-content-optimize-supported")
    c.intent = keys("print-rendering-intent-supported")
    c.scaling = keys("print-scaling-supported")
    // Optional queue extension. Require both a job attribute and an
    // advertised Boolean false value, never infer it from the printer model.
    if keys("job-creation-attributes-supported").contains("skip-blank-pages") {
      let values: [Bool] = values("skip-blank-pages-supported", IPP_TAG_BOOLEAN) {
        ippGetBoolean($0, $1) != 0
      }
      c.canDisableBlankSkipping = values.contains(false)
    }
    return c
  }
}
