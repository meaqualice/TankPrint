import PDFKit

struct PreviewRequest: Hashable {
  struct Key: Hashable {
    let document: UUID
    let cells: [Int?]
    var pages: [Int] { cells.compactMap { $0 } }
    let layout: Layout
    let rotate, landscape, marked: Bool
    let geometry: [CGFloat]
    let color, up, fit: Int
  }
  let key: Key
  let source: Source
  let options: Options
  init(
    _ source: Source, _ pages: [Int?], _ options: Options, rotate: Bool = false,
    padding: BlankPolicy = .blank
  ) {
    self.source = source
    self.options = options
    let a = options.area
    let s = options.size
    key = Key(
      document: source.id, cells: pages, layout: options.layout, rotate: rotate,
      landscape: options.landscape, marked: padding == .mark,
      geometry: [s.width, s.height, a.minX, a.minY, a.width, a.height],
      color: options.color, up: options.up, fit: options.fit)
  }
  static func == (lhs: Self, rhs: Self) -> Bool { lhs.key == rhs.key }
  func hash(into hasher: inout Hasher) { hasher.combine(key) }
}

// Store only immutable output. Each view opens its own PDFKit document.
actor PreviewCache {
  private let limit, budget: Int
  private var order = [PreviewRequest.Key]()
  private var data = [PreviewRequest.Key: Data]()
  private(set) var bytes = 0
  private(set) var renders = 0
  init(limit: Int = 12, budget: Int = 32 * 1024 * 1024) {
    self.limit = max(1, limit)
    self.budget = budget
  }
  func render(_ request: PreviewRequest) throws -> Data {
    try Task.checkCancellation()
    let key = request.key
    if let hit = data[key] {
      order.removeAll { $0 == key }
      order.append(key)
      return hit
    }
    let output = try Renderer.pdf(
      [request.source], [Face(0, cells: key.cells, rotate: key.rotate)], request.options,
      preview: true, padding: key.marked ? .mark : .blank)
    renders += 1
    guard output.count <= budget else { return output }
    while order.count >= limit || bytes + output.count > budget {
      bytes -= data.removeValue(forKey: order.removeFirst())!.count
    }
    order.append(key)
    data[key] = output
    bytes += output.count
    return output
  }
}

struct FeedProfile: Codable, Equatable {
  var reverseFirst = false
  var rotateSecond = false
}

struct ReviewInputs: Equatable {
  let job: Submission
  let documents: [UUID]
  let counts: [Int]
  let mode: PageMode
  let range: String
  let current: Int?
  let printer: Printer?
  let revision: Int
  let state: DeviceState
  let adjustment: String
  let rangeError: String?
  let checking: Bool
  let language: String

  func changes(from old: ReviewInputs) -> [String] {
    var changes = [String]()
    if job.feedProfile != old.job.feedProfile || job.padding != old.job.padding {
      changes.append(tr("Duplex settings changed. Check both passes."))
    }
    if job.queue != old.job.queue || printer != old.printer || state != old.state
      || job.profile != old.job.profile || revision != old.revision || checking != old.checking
    {
      changes.append(tr("Printer status or capabilities changed. Check the queue and paper."))
    }
    if documents != old.documents || counts != old.counts || mode != old.mode
      || range != old.range || current != old.current || job.options != old.job.options
      || job.copies != old.job.copies
    {
      changes.append(tr("Files, pages or print settings changed. Review the updated plan."))
    }
    return changes
  }
}

extension DuplexPlanner {
  // Validate the exact same inputs before preflight and before rendering.
  func matches(_ job: Submission, _ sources: [Source]) -> Bool {
    version == Self.format && options == job.options
      && padding == (job.padding ?? .blank)
      && copies == job.copies && (1...99).contains(copies)
      && reverseFirst == (job.feedProfile?.reverseFirst ?? false)
      && rotateSecond == (job.feedProfile?.rotateSecond ?? false)
      && layout.documents == sources.map(\.id)
      && layout.counts == sources.map { $0.document.pageCount }
  }
}

struct ReviewSnapshot {
  let inputs: ReviewInputs
  let docs: [Source]
  let plan: DuplexPlanner

  var documentCount: Int { plan.layout.ranges.filter { !$0.isEmpty }.count }
  var originalPages: Int { inputs.counts.reduce(0, +) }
  var selectedPages: Int { plan.layout.pages.count }
  var reloads: Int { plan.twoPass ? 1 : 0 }
  var passSheets: [Int] { plan.twoPass ? [plan.sheets, plan.sheets] : [plan.sheets] }

  // Hardware copies repeat one stream. Keep the preview lazy even for 99 copies.
  func positions(second: Bool) -> Int {
    (second ? plan.second : plan.first).count * inputs.job.deviceCopies
  }

  func position(_ index: Int, second: Bool) -> (
    copy: Int, step: DuplexPlanner.Step, preview: PreviewRequest
  )? {
    guard (0..<positions(second: second)).contains(index) else { return nil }
    let stream = second ? plan.second : plan.first
    let step = stream.step(at: index % stream.count)
    let face = step.face
    let preview = PreviewRequest(
      docs[face.doc], face.cells, plan.options, rotate: face.rotate,
      padding: face.isPadding ? plan.padding : .blank)
    return (step.id.copy + index / stream.count, step, preview)
  }

  func check() -> Preflight {
    Preflight(
      plan: plan, docs: docs, job: inputs.job, printer: inputs.printer,
      state: inputs.state, adjustment: inputs.adjustment, rangeError: inputs.rangeError)
  }
}

struct Preflight {
  init(failure: String) { errors = [failure] }
  var errors = [String]()
  var warnings = [String]()
  var files = [String]()
  init(
    plan: DuplexPlanner, docs: [Source], job: Submission, printer: Printer?, state: DeviceState,
    adjustment: String, rangeError: String?
  ) {
    guard plan.matches(job, docs) else {
      errors.append(tr("The print plan changed. Review it again before printing."))
      return
    }
    let options = job.options
    if !options.fitsGrid { errors.append(tr("Reduce spacing or margins to fit this paper.")) }
    if let rangeError {
      errors.append(rangeError)
    } else if plan.faces.isEmpty {
      errors.append(tr("No printable pages."))
    }
    if let printer, printer.id == job.queue {
      if !printer.available {
        errors.append(printer.queueStatus)
      } else if let issue = printer.issue {
        warnings.append(issue)
      }
    } else {
      errors.append(tr("Queue unavailable"))
    }
    switch state {
    case .refusing: errors.append(state.label)
    case .stopped, .unreachable, .unknown, .checking: warnings.append(state.label)
    default: break
    }
    if !adjustment.isEmpty { warnings.append(adjustment) }
    if let c = job.profile {
      if !c.fromQueue && !c.fromDevice {
        warnings.append(
          tr("Printer capabilities are unknown. Check basic settings before continuing."))
      }
      let match = c.adjusted(options)
      if !c.duplexChoices.contains(options.duplex) || !(1...c.maxCopies).contains(job.deviceCopies)
        || match.selectedPaper.id != options.selectedPaper.id
        || (options.mediaType != nil && match.mediaType != options.mediaType)
        || match.feed != options.feed || match.dpi != options.dpi
      {
        errors.append(tr("Refresh printer capabilities and review the print settings."))
      }
      if c.mediaConflict(options) {
        errors.append(tr("The printer does not list this paper, tray and media combination."))
      }
    }
    if options.selectedPaper.margins == nil {
      warnings.append(tr("Printable margins are unknown. Check the page edges."))
    }
    let selected = Dictionary(grouping: plan.faces, by: { $0.doc })
    if selected.keys.contains(where: { docs[$0].word != nil }) {
      warnings.append(tr("Check DOCX comments, revisions and page breaks in the preview."))
    }
    for id in selected.keys.sorted() {
      guard let group = selected[id] else { continue }
      let doc = docs[id]
      files.append(doc.name + " · " + PageRanges.label(group.flatMap { $0.pages }))
      do { try doc.verifyOriginal() } catch { errors.append(error.localizedDescription) }
      if options.fit != 0 && group.contains(where: { Renderer.mayClip(doc, $0, options) }) {
        warnings.append(tr("Scaling may crop content in “%@”.", doc.name))
      }
    }
  }
}

enum TestCharts {
  // Draw at fixed physical dimensions on the A4 master. The normal print path
  // applies the selected paper and scaling.
  static func make(calibration: Bool) throws -> Source {
    var box = CGRect(x: 0, y: 0, width: 595, height: 842)
    let data = NSMutableData()
    guard let sink = CGDataConsumer(data: data),
      let c = CGContext(consumer: sink, mediaBox: &box, nil)
    else { throw Problem(tr("Could not create the sample.")) }
    // Fixed Core Image QR (level M, "TankPrint grayscale test 01").
    // Draw as vector modules even on headless machines without a CIContext.
    let qr: [UInt32] = [
      0b0000000_00000000_00000000_00000000,
      0b0111111_10001110_01100110_11111110,
      0b0100000_10011110_00011010_10000010,
      0b0101110_10101000_10100010_10111010,
      0b0101110_10100110_00110000_10111010,
      0b0101110_10110011_11000110_10111010,
      0b0100000_10101011_11100000_10000010,
      0b0111111_10101010_10101010_11111110,
      0b0000000_00111001_01001010_00000000,
      0b0101111_10000100_11011010_11111000,
      0b0111101_01011110_01101111_11101110,
      0b0011110_11011110_00001001_00011000,
      0b0110001_01111100_10101000_00110110,
      0b0111001_10111000_00111000_01010010,
      0b0110010_01100111_11000100_11100110,
      0b0111101_11010001_11101011_11000000,
      0b0011100_01111001_01001010_01110000,
      0b0001000_10010000_11011000_00011100,
      0b0101111_00010100_01100110_11100110,
      0b0101011_11000010_00001001_00101000,
      0b0101111_01011000_10100010_10110100,
      0b0100100_11001100_00101111_11101000,
      0b0000000_00101001_11011010_00101000,
      0b0111111_10011101_11110110_10110000,
      0b0100000_10111111_01011110_00110010,
      0b0101110_10101000_11000011_11101110,
      0b0101110_10101010_01101100_00011000,
      0b0101110_10100111_10001001_10101100,
      0b0100000_10000010_00100011_00110100,
      0b0111111_10101111_00101100_11111000,
      0b0000000_00000000_00000000_00000000,
    ]
    for n in 1...(calibration ? 4 : 1) {
      c.beginPDFPage(nil)
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
      defer {
        NSGraphicsContext.restoreGraphicsState()
        c.endPDFPage()
      }
      func text(_ string: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat) {
        (string as NSString).draw(
          at: NSPoint(x: x, y: y),
          withAttributes: [
            .font: NSFont.monospacedSystemFont(ofSize: size, weight: .medium),
            .foregroundColor: NSColor.black,
          ])
      }
      c.setFillColor(gray: 1, alpha: 1)
      c.fill(box)
      c.setFillColor(gray: 0, alpha: 1)
      c.setStrokeColor(gray: 0, alpha: 1)
      if calibration {
        text("TANKPRINT   /   " + (n % 2 == 1 ? tr("Front sides") : tr("Back sides")), 58, 753, 18)
        c.setLineWidth(10)
        c.move(to: CGPoint(x: 298, y: 563))
        c.addLine(to: CGPoint(x: 298, y: 703))
        c.move(to: CGPoint(x: 247, y: 650))
        c.addLine(to: CGPoint(x: 298, y: 703))
        c.addLine(to: CGPoint(x: 349, y: 650))
        c.strokePath()
        text("\(n)", 211, 214, 280)
        text(n < 3 ? "A   /   1 + 2" : "B   /   3 + 4", 167, 120, 30)
        text(tr("TOP"), 270, 713, 22)
      } else {
        text("TANKPRINT   /   01", 48, 755, 28)
        text(tr("Grayscale and fine detail"), 49, 716, 16)
        for i in 0...10 {
          let x = CGFloat(i) * 45 + 48
          c.setFillColor(gray: CGFloat(i) / 10, alpha: 1)
          c.fill(CGRect(x: x, y: 591, width: 45, height: 88))
          text("\(i*10)%", x, 564, 12)
        }
        c.stroke(CGRect(x: 48, y: 591, width: 495, height: 88))
        for (i, size) in [6, 8, 10, 12, 16].enumerated() {
          text("\(size) pt   AaBb 0123456789   黑白打印测试", 48, 512 - CGFloat(i) * 32, CGFloat(size))
        }
        for (i, dpi) in [150, 300, 600, 1200].enumerated() {
          let y = CGFloat(286 - i * 58)
          text("1/\(dpi) in", 48, y + 30, 11)
          c.setLineWidth(72 / CGFloat(dpi))
          for j in 0..<100 {
            let x = 48 + CGFloat(j) * 144 / CGFloat(dpi)
            c.move(to: CGPoint(x: x, y: y))
            c.addLine(to: CGPoint(x: x, y: y + 24))
          }
          c.strokePath()
        }
        c.setFillColor(gray: 0, alpha: 1)
        for (row, bits) in qr.enumerated() {
          for col in 0..<31 where bits & (1 << (30 - col)) != 0 {
            c.fill(CGRect(x: 345 + col * 5, y: 123 + (30 - row) * 5, width: 5, height: 5))
          }
        }
        text("QR   /   01", 366, 83, 14)
        text(tr("Nominal spacing at actual size. Visual inspection cannot prove DPI."), 48, 39, 10)
      }
    }
    c.closePDF()
    guard let pdf = PDFDocument(data: data as Data) else {
      throw Problem(tr("Could not create the sample."))
    }
    return Source(pdf, name: calibration ? "TankPrint-Feed.pdf" : "TankPrint-Grayscale.pdf")
  }
}

enum InkExperiment {
  static func report(_ printer: Printer, _ request: Submission, validate: (Int32, Bool) -> String)
    -> String
  {
    let unknown = tr("Unknown")
    var lines = [
      "TankPrint · \(Date().ISO8601Format())", printer.title, request.queue,
      tr("Current application settings"), request.arguments.joined(separator: " "),
      tr("Advertised modes"), request.profile?.colors.joined(separator: ", ") ?? unknown,
      request.profile?.resolutions.joined(separator: ", ") ?? unknown,
      tr("Independent IPP checks without document data"),
    ]
    for mode: Int32 in 1...3 {
      var fields = ["ipp-attribute-fidelity=true"]
      if mode & 1 != 0 { fields.append("print-color-mode=monochrome") }
      if mode & 2 != 0 { fields.append("printer-resolution=1200dpi") }
      let local = validate(mode, false)
      let direct = printer.network ? validate(mode, true) : unknown
      lines += [
        "", fields.joined(separator: " "), "CUPS Validate-Job · " + local,
        "IPP Validate-Job · " + direct,
      ]
    }
    lines += ["", tr("Validation does not confirm forwarding, ink use or physical resolution.")]
    for field in [
      tr("CUPS forwarding"), tr("Device receipt"), tr("Black ink only"), tr("Physical 1200 dpi"),
    ] {
      lines.append(field + " · " + unknown)
    }
    return lines.joined(separator: "\n")
  }
  static func run(_ printer: Printer, _ request: Submission) -> String {
    let dest = cupsGetNamedDest(nil, printer.id, nil)
    defer { if let dest { cupsFreeDests(1, dest) } }
    var offline = false
    return report(printer, request) { mode, device in
      guard let dest, !(device && offline),
        let response = tp_query(dest, device ? 1 : 0, mode)
      else {
        if device { offline = true }
        return tr("Unknown")
      }
      defer { ippDelete(response) }
      return String(cString: ippErrorString(ippGetStatusCode(response)))
    }
  }
}
