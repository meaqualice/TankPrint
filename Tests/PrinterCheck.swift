import Foundation

@main struct PrinterCheck {
  static func main() {
    func make(_ id: String, _ paused: Bool = false, _ preferred: Bool = false) -> Printer {
      Printer(
        id: id, name: id, isDefault: preferred, paused: paused, accepting: true,
        reportedOffline: false, network: true)
    }
    let first = make("Printer_A")
    let formerSpecialCase = make("HP_Smart_Tank_510_series")
    precondition(formerSpecialCase.title == formerSpecialCase.name)
    precondition(Printer.preferred([first, formerSpecialCase], saved: "") == first.id)
    let other = make("Other")
    let stopped = make("Paused", true, true)
    let list = [stopped, other, first]
    precondition(Printer.preferred(list, saved: "") == other.id)
    precondition(Printer.preferred(list, saved: other.id) == other.id)
    precondition(Printer.preferred([stopped, other], saved: "") == other.id)
    precondition(Printer.preferred([other], saved: first.id) == first.id)
    precondition(Printer.preferred([], saved: "").isEmpty)
    precondition(!stopped.available && first.available)
    precondition(
      DeviceState(3) == .ready && DeviceState(4) == .printing && DeviceState(5) == .stopped)
    precondition(
      DeviceState(6) == .refusing && DeviceState(0) == .unknown && DeviceState(-1) == .unreachable)
    print("PASS 队列优先级、记忆选择、队列移除与 IPP 状态")
    precondition(Printer.preferred([first, make("Default", false, true)], saved: "") == "Default")
    checkCapabilities()
    guard CommandLine.arguments.contains("--live") else { return }
    let printers = PrinterService.list()
    for p in printers {
      print(
        p.id, p.name, p.queueStatus, "default", p.isDefault, "IPP", p.network,
        "queue identity available", p.identity != nil)
    }
    let id = Printer.preferred(printers, saved: "")
    if let p = printers.first(where: { $0.id == id }) {
      let (state, c) = PrinterService.inspect(p)
      print("selected", p.title, state.label, "CUPS", c.fromQueue, "IPP", c.fromDevice)
      print(
        "papers", c.papers.count, "borderless", c.papers.filter(\.borderless).count,
        "media", c.media.count, "sources", c.sources.count, "quality", c.quality, "colors",
        c.colors,
        "dpi", c.resolutions, "sides", c.sides)
      print("default job", c.arguments(for: Options()))
    }
  }
}

private func checkCapabilities() {
  // Real libcups IPP collections without an installed printer.
  let message = ippNew()!
  let item = ippNew()!
  let dims = ippNew()!
  defer {
    ippDelete(message)
    ippDelete(item)
    ippDelete(dims)
  }
  func key(_ name: String, _ value: String) {
    ippAddString(message, IPP_TAG_PRINTER, IPP_TAG_KEYWORD, name, nil, value)
  }
  key("media-supported", "na_letter_8.5x11in")
  key("media-default", "na_letter_8.5x11in")
  key("media-type-supported", "recycled")
  key("media-source-supported", "tray-2")
  key("sides-supported", "two-sided-long-edge")
  key("print-color-mode-supported", "monochrome")
  ippAddInteger(message, IPP_TAG_PRINTER, IPP_TAG_ENUM, "print-quality-supported", 4)
  ippAddResolution(
    message, IPP_TAG_PRINTER, "printer-resolution-supported", IPP_RES_PER_INCH, 600, 1200)
  ippAddRange(message, IPP_TAG_PRINTER, "copies-supported", 1, 15)
  ippAddInteger(dims, IPP_TAG_ZERO, IPP_TAG_INTEGER, "x-dimension", 21590)
  ippAddInteger(dims, IPP_TAG_ZERO, IPP_TAG_INTEGER, "y-dimension", 27940)
  ippAddCollection(item, IPP_TAG_ZERO, "media-size", dims)
  for (index, edge) in ["left", "bottom", "right", "top"].enumerated() {
    ippAddInteger(
      item, IPP_TAG_ZERO, IPP_TAG_INTEGER, "media-\(edge)-margin", Int32(index + 1) * 100)
  }
  ippAddCollection(message, IPP_TAG_PRINTER, "media-col-database", item)
  let mono = IPPAttributes(message).capabilities()
  let duplex = Options(duplex: 1)
  let control = "skip-blank-pages=false"
  precondition(!mono.arguments(for: duplex).contains(control))
  key("job-creation-attributes-supported", "skip-blank-pages")
  precondition(IPPAttributes(message).capabilities().canDisableBlankSkipping == false)
  ippAddBoolean(message, IPP_TAG_PRINTER, "skip-blank-pages-supported", 0)
  var explicit = IPPAttributes(message).capabilities()
  precondition(explicit.canDisableBlankSkipping == true)
  precondition(!mono.merging(explicit).arguments(for: duplex).contains(control))
  explicit.fromQueue = true
  precondition(explicit.arguments(for: duplex).contains(control))
  precondition(!explicit.arguments(for: Options()).contains(control))
  let skipConflict = PrinterCapabilities(canDisableBlankSkipping: false, fromDevice: true)
  precondition(!explicit.merging(skipConflict).arguments(for: duplex).contains(control))
  print("PASS P2 队列显式声明可关闭跳白、未知能力、单面和设备冲突保护")
  precondition(mono.papers.count == 1 && mono.maxCopies == 15)
  precondition(mono.duplexChoices == [0, 1, 2, 3] && mono.colorChoices == [1, 2])
  precondition(mono.resolutions == ["600x1200dpi"] && mono.qualityChoices == [1])
  var options = mono.adjusted(Options(color: 0, quality: 2, duplex: 4))
  precondition(options.color == 1 && options.quality == 1 && options.duplex == 0)
  precondition(options.size == CGSize(width: 612, height: 792))
  precondition(abs(options.area.minX - 72 / 25.4) < 0.001)
  options.landscape = true
  precondition(options.size == CGSize(width: 792, height: 612))
  precondition(abs(options.area.minX - 144 / 25.4) < 0.001)
  options.duplex = 3
  options.dpi = "600x1200dpi"
  options.feed = "tray-2"
  options.mediaType = "recycled"
  let args = mono.arguments(for: options)
  for value in [
    "media=na_letter_8.5x11in", "media-type=recycled", "media-source=tray-2",
    "sides=two-sided-long-edge", "print-color-mode=monochrome", "print-quality=4",
    "printer-resolution=600x1200dpi",
  ] { precondition(args.contains(value), value) }

  let border = Paper(
    id: "om_a-4-fullbleed_210x297mm", width: 21000, height: 29700,
    margins: .init(left: 0, bottom: 0, right: 0, top: 0))
  let inkjet = PrinterCapabilities(
    papers: [.a4, border], media: ["stationery", "com.hp.specialty-glossy"],
    resolutions: ["600dpi"], quality: [0, 1, 2], colors: ["monochrome", "color"],
    sides: ["one-sided"], fromQueue: true)
  var photo = inkjet.adjusted(Options(paper: 1, medium: 3, resolution: 3))
  precondition(photo.stock == border && photo.area.size == photo.size && photo.dpi == nil)
  precondition(photo.mediaType == "" && inkjet.duplexChoices == [0, 1, 2])
  photo.mediaType = inkjet.media[1]
  precondition(inkjet.arguments(for: photo).contains("media-type=com.hp.specialty-glossy"))
  precondition(!mono.arguments(for: photo).joined().contains("com.hp"))
  var direct = PrinterCapabilities(
    resolutions: ["600dpi", "1200dpi"],
    sides: ["one-sided", "two-sided-short-edge"], fromDevice: true)
  let merged = inkjet.merging(direct)
  precondition(merged.resolutions == ["600dpi"] && merged.duplexChoices == [0, 1, 2])
  direct.sides.append("two-sided-long-edge")
  precondition(mono.merging(direct).duplexChoices == [0, 1, 2, 3])
  let conflict = mono.merging(PrinterCapabilities(colors: ["color"]))
  precondition(conflict.colorChoices == [1, 2])
  precondition(
    !conflict.arguments(for: options).contains(where: { $0.hasPrefix("print-color-mode=") }))
  let empty = PrinterCapabilities()
  let conservative = empty.adjusted(options)
  precondition(conservative.duplex == 0 && conservative.dpi == nil && conservative.feed == nil)
  precondition(
    empty.arguments(for: options) == [
      "sides=one-sided", "number-up=1", "outputorder=normal", "media=na_letter_8.5x11in",
    ])
  precondition(empty.merging(direct).duplexChoices == [0, 1, 2, 3, 4])
  print("PASS IPP 纸张、边距、纸盒、分辨率、单色、双面、跨品牌切换与能力未知回退")
}
