import Foundation

// Keep the queue's vocabulary: it is CUPS that consumes our job attributes.
// Device data can fill gaps or narrow choices when both endpoints report them.
struct PrinterCapabilities: Codable, Equatable {
  struct MediaRule: Codable, Equatable, Hashable {
    let width, height: Int
    let type, source: String?
  }
  var mediaRules: [MediaRule]?
  func mediaConflict(_ o: Options) -> Bool {
    let rules = (mediaRules ?? []).filter {
      $0.width == o.selectedPaper.width && $0.height == o.selectedPaper.height
    }
    return !rules.isEmpty
      && !rules.contains { rule in
        (rule.type == nil || o.mediaType?.isEmpty != false || rule.type == o.mediaType)
          && (rule.source == nil || o.feed == nil || rule.source == o.feed)
      }
  }
  var papers: [Paper] = []
  var defaultPaper: String?
  var media: [String] = []
  var sources: [String] = []
  var resolutions: [String] = []
  var quality: [Int] = []
  var colors: [String] = []
  var sides: [String] = []
  var optimization: [String] = []
  var intent: [String] = []
  var scaling: [String] = []
  var canDisableBlankSkipping: Bool?
  var maxCopies = 99
  var colorConflict = false
  var fromQueue = false
  var fromDevice = false

  static let colorModes = [
    "color", "monochrome", "monochrome", "process-monochrome", "auto-monochrome", "auto",
  ]
  static let optimizeModes = ["auto", "text", "graphics", "text-and-graphics", "photo"]
  static let intents = ["auto", "perceptual"]
  static let standardMedia = ["stationery", "stationery-lightweight", "photographic-glossy"]
  static func mediaLabel(_ key: String) -> String {
    if let i = standardMedia.firstIndex(of: key) { return Options.media[i] }
    return key
  }

  var paperChoices: [Paper] {
    if !papers.isEmpty { return papers }
    return [
      .a4, Paper.legacy[2], Paper.legacy[3],
      Paper(id: "na_letter_8.5x11in", width: 21590, height: 27940),
    ]
  }
  var duplexChoices: [Int] {
    var choices = [0, 1]
    if sides.contains("two-sided-long-edge") { choices.append(3) }
    if sides.contains("two-sided-short-edge") { choices.append(4) }
    return choices
  }
  var colorChoices: [Int] {
    // Grayscale and binary can always be rendered locally.
    if colorConflict { return [1, 2] }
    if colors.isEmpty { return [0, 1, 2] }
    return Self.colorModes.indices.filter {
      [1, 2].contains($0) || colors.contains(Self.colorModes[$0])
    }
  }
  var qualityChoices: [Int] { quality.isEmpty ? [0, 1, 2] : quality }
  var optimizeChoices: [Int] {
    Self.optimizeModes.indices.filter { $0 == 0 || optimization.contains(Self.optimizeModes[$0]) }
  }
  var intentChoices: [Int] {
    Self.intents.indices.filter { $0 == 0 || intent.contains(Self.intents[$0]) }
  }

  func merging(_ device: Self) -> Self {
    func shared<T: Equatable>(_ q: [T], _ d: [T]) -> [T] {
      if q.isEmpty { return d }
      return d.isEmpty ? q : q.filter(d.contains)
    }
    var result = self
    result.fromDevice = device.fromDevice
    if papers.isEmpty {
      result.papers = device.papers
      result.defaultPaper = device.defaultPaper
    }
    if !device.papers.isEmpty {
      result.papers = result.papers.map { paper in
        guard paper.margins == nil else { return paper }
        var updated = paper
        updated.margins =
          device.papers.first {
            $0.width == paper.width && $0.height == paper.height
              && $0.borderless == paper.borderless
          }?.margins
        return updated
      }
    }
    if mediaRules?.isEmpty != false { result.mediaRules = device.mediaRules }
    result.sides = shared(sides, device.sides)
    result.colors = shared(colors, device.colors)
    // Conflicting color declarations must not re-enable color on a mono device.
    if result.colors.isEmpty && (!colors.isEmpty || !device.colors.isEmpty) {
      result.colorConflict = true
    }
    result.quality = shared(quality, device.quality)
    result.resolutions = shared(resolutions, device.resolutions)
    result.optimization = shared(optimization, device.optimization)
    result.intent = shared(intent, device.intent)
    result.scaling = shared(scaling, device.scaling)
    // Jobs go through the queue. A direct device probe alone cannot grant
    // permission to forward an extension the queue did not advertise.
    if device.canDisableBlankSkipping == false { result.canDisableBlankSkipping = false }
    // Driver media and tray names may be aliases, not raw device keywords.
    if media.isEmpty { result.media = device.media }
    if sources.isEmpty { result.sources = device.sources }
    result.maxCopies = min(maxCopies, device.maxCopies)
    return result
  }

  // Preserve an unavailable automatic edge in the editable draft until the
  // operator chooses a replacement. Device argument defaults stay conservative.
  func draft(_ original: Options) -> Options {
    var result = adjusted(original)
    if original.automatic { result.duplex = original.duplex }
    return result
  }

  func adjusted(_ original: Options) -> Options {
    var o = original
    let wanted = o.selectedPaper
    let sheets = paperChoices
    let useDefault = o.stock == nil && o.paper == 0
    let preferred = useDefault ? (defaultPaper ?? wanted.id) : wanted.id
    o.stock =
      sheets.first { $0.id == preferred }
      ?? sheets.first {
        $0.width == wanted.width && $0.height == wanted.height && $0.borderless == wanted.borderless
      }
      ?? sheets.first { $0.id == defaultPaper }
      ?? sheets.first { !$0.borderless } ?? sheets[0]
    o.paper = 0
    let legacyMedia =
      Self.standardMedia.indices.contains(o.medium) ? Self.standardMedia[o.medium] : nil
    let kind = o.mediaType ?? legacyMedia
    o.mediaType = media.first { $0 == kind } ?? ""
    o.medium = 0
    let resolution = o.dpi ?? ["", "300dpi", "600dpi", "1200dpi"][o.resolution]
    o.dpi = resolutions.first { $0 == resolution }
    o.resolution = 0
    o.feed = sources.first { $0 == original.feed }
    if !duplexChoices.contains(o.duplex) { o.duplex = o.booklet || o.manual ? 1 : 0 }
    if !colorChoices.contains(o.color) { o.color = 1 }
    if !qualityChoices.contains(o.quality) {
      o.quality = qualityChoices.contains(1) ? 1 : qualityChoices[0]
    }
    if !optimizeChoices.contains(o.optimize) { o.optimize = 0 }
    if !intentChoices.contains(o.intent) { o.intent = 0 }
    return o
  }

  func arguments(for options: Options) -> [String] {
    let o = adjusted(options)
    var result = [
      "sides=" + o.sides, "number-up=1", "outputorder=normal",
      "media=" + o.selectedPaper.id,
    ]
    if o.duplex != 0 && fromQueue && canDisableBlankSkipping == true {
      result.append("skip-blank-pages=false")
    }
    if scaling.contains("none") { result.append("print-scaling=none") }
    if let value = o.mediaType, !value.isEmpty { result.append("media-type=" + value) }
    if let value = o.feed { result.append("media-source=" + value) }
    if let value = o.dpi { result.append("printer-resolution=" + value) }
    if quality.contains(o.quality) { result.append("print-quality=\(o.quality + 3)") }
    let mode = Self.colorModes[o.color]
    if colors.contains(mode) { result.append("print-color-mode=" + mode) }
    if o.optimize != 0 { result.append("print-content-optimize=" + Self.optimizeModes[o.optimize]) }
    if o.intent != 0 { result.append("print-rendering-intent=" + Self.intents[o.intent]) }
    return result
  }
}
