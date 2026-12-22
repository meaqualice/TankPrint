import CoreGraphics
import Foundation

// Source coordinates are zero-based like PDFKit. A document slot and version
// together distinguish two imports, even if they share the same PDF data.
struct SourcePage: Hashable {
  let document: Int
  let version: UUID
  let index: Int
}

// One reading-order set, shared by all copies. Pairing restarts at every
// document boundary. Reading faces exclude printer-only padding.
struct SheetPlan {
  struct Sheet: Codable, Equatable {
    let number: Int  // one-based within this document
    let front: Face
    let back: Face
  }
  let documents: [UUID]
  let counts: [Int]
  let pages: [SourcePage]
  let faces: [Face]
  let set: [Sheet]
  let ranges: [Range<Int>]
  let blankBacks: Int

  init(
    counts: [Int], documents: [UUID], options o: Options,
    current: (Int, Int)?, selection: IndexSet?
  ) {
    self.counts = counts
    self.documents = documents
    var pages = [SourcePage]()
    var faces = [Face]()
    var sheets = [Sheet]()
    var ranges = [Range<Int>]()
    var offset = 0
    // Invalid ranges must not turn into a partial print or an all-pages job.
    let total = counts.reduce(0, +)
    let valid =
      documents.count == counts.count && o.valid
      && (selection?.last.map { $0 < total } ?? true)
      && (current.map { counts.indices.contains($0.0) && (0..<counts[$0.0]).contains($0.1) } ?? true)
    for d in counts.indices {
      let start = sheets.count
      defer {
        ranges.append(start..<sheets.count)
        offset += counts[d]
      }
      guard valid else { continue }
      let ids: [Int]
      if let current {
        guard current.0 == d else { continue }
        ids = [current.1]
      } else if let selection {
        ids = selection.intersection(IndexSet(integersIn: offset..<(offset + counts[d]))).map {
          $0 - offset
        }
      } else {
        ids = Array(0..<counts[d])
      }
      guard !ids.isEmpty else { continue }
      pages += ids.map { SourcePage(document: d, version: documents[d], index: $0) }
      var sides = [Face]()
      func page(_ n: Int) -> Int? { ids.indices.contains(n) ? ids[n] : nil }
      switch o.layout.mode {
      case .grid:
        sides = stride(from: 0, to: ids.count, by: o.up).map { first in
          Face(d, cells: (first..<(first + o.up)).map(page))
        }
      case .repeatPage:
        sides = ids.map { Face(d, Array(repeating: $0, count: o.up)) }
      case .booklet:
        let padded = ((ids.count + 3) / 4) * 4
        for sheet in 0..<(padded / 4) {
          let low = 2 * sheet
          let high = padded - 1 - low
          sides.append(Face(d, cells: [page(high), page(low)]))
          sides.append(Face(d, cells: [page(low + 1), page(high - 1)]))
        }
      }
      faces += sides
      for i in stride(from: 0, to: sides.count, by: o.duplex == 0 ? 1 : 2) {
        let back = o.duplex != 0 && i + 1 < sides.count ? sides[i + 1] : Face(d, [])
        sheets.append(Sheet(number: sheets.count - start + 1, front: sides[i], back: back))
      }
    }
    self.pages = pages
    self.faces = faces
    self.set = sheets
    self.ranges = ranges
    blankBacks = sheets.lazy.filter { $0.back.isPadding }.count
  }
}

struct DuplexPlanner {
  static let format = 2
  let version = Self.format
  let revision = UUID()
  private(set) var task = UUID()

  // Share the cached imposition but never reuse a task identity after a
  // cancellation, even when the user prints the exact same document again.
  func frozen() -> Self {
    var snapshot = self
    snapshot.task = UUID()
    return snapshot
  }
  let options: Options
  let copies: Int
  let layout: SheetPlan
  let reverseFirst: Bool
  let rotateSecond: Bool
  let padding: BlankPolicy
  var manualCopies: Int { options.manual ? copies : 1 }
  var faces: [Face] { layout.faces }
  var automatic: Bool { options.automatic }
  var sheets: Int { (1...99).contains(copies) ? layout.set.count * copies : 0 }
  var twoPass: Bool { options.manual && layout.blankBacks < layout.set.count }
  var blanks: Int { (twoPass || automatic) ? layout.blankBacks * copies : 0 }

  init(
    counts: [Int], options: Options, copies: Int = 1, current: (Int, Int)? = nil,
    reverseFirst: Bool = false, rotateSecond: Bool = false, selection: IndexSet? = nil,
    documents: [UUID]? = nil, padding: BlankPolicy = .blank, task: UUID = UUID()
  ) {
    self.task = task
    self.options = options
    self.copies = copies
    self.reverseFirst = reverseFirst
    self.rotateSecond = rotateSecond
    self.padding = options.duplex == 0 ? .blank : padding
    layout = SheetPlan(
      counts: counts, documents: documents ?? counts.map { _ in UUID() },
      options: options, current: current, selection: selection)
  }

  struct SheetID: Hashable, Codable {
    let task: UUID
    let copy: Int
    let document: Int
    let version: UUID
    let number: Int
  }
  enum Side { case front, back }
  enum Pass { case first, second }
  struct Step {
    let id: SheetID
    let side: Side
    let face: Face
  }

  // Only execution streams expand manual copies. A one-pass device job is
  // one set, with the same positions for each hardware copy.
  struct Stream: RandomAccessCollection {
    let plan: DuplexPlanner
    let pass: Pass
    var startIndex: Int { 0 }
    var endIndex: Int {
      if pass == .second && !plan.twoPass { return 0 }
      return plan.options.manual ? plan.sheets : plan.layout.set.count * (plan.automatic ? 2 : 1)
    }
    var descending: Bool {
      plan.options.manual && !(plan.twoPass && pass == .first && plan.reverseFirst)
    }
    var rotated: Bool {
      return pass == .second && plan.twoPass
        && plan.options.reloadDirection.rotateSecond(compensation: plan.rotateSecond)
    }
    func step(at index: Int) -> Step {
      precondition(indices.contains(index))
      let offset = descending ? endIndex - 1 - index : index
      let ordinal = plan.automatic ? offset / 2 : offset
      let count = plan.layout.set.count
      let sheet = plan.layout.set[ordinal % count]
      let d = sheet.front.doc
      let id = SheetID(
        task: plan.task, copy: ordinal / count + 1, document: d,
        version: plan.layout.documents[d], number: sheet.number)
      let back = plan.automatic ? index % 2 == 1 : plan.twoPass && pass == .first
      let face = back ? sheet.back : sheet.front
      return Step(
        id: id, side: back ? .back : .front,
        face: rotated ? Face(d, cells: face.cells, rotate: true) : face)
    }
    subscript(index: Int) -> Face { step(at: index).face }

    // Positions within a stream are zero-based. An automatic sheet occupies
    // two adjacent positions; a manual sheet has exactly one per active pass.
    func positions(of id: SheetID) -> Range<Int>? {
      let layout = plan.layout
      guard !isEmpty, id.task == plan.task, id.copy > 0, id.copy <= plan.copies,
        layout.ranges.indices.contains(id.document), layout.documents[id.document] == id.version
      else { return nil }
      let range = layout.ranges[id.document]
      guard id.number > 0, id.number <= range.count else { return nil }
      let local = range.lowerBound + id.number - 1
      if plan.automatic { return (2 * local)..<(2 * local + 2) }
      let ordinal = local + (plan.options.manual ? (id.copy - 1) * layout.set.count : 0)
      let index = descending ? endIndex - 1 - ordinal : ordinal
      return index..<(index + 1)
    }
  }

  var first: Stream { Stream(plan: self, pass: .first) }
  var second: Stream { Stream(plan: self, pass: .second) }
}

// Each copy has identical drawing operations. Render one set per pass, then
// stream its PDF pages in execution order without materializing all copies.
extension Renderer {
  static func write(
    _ docs: [Source], _ stream: DuplexPlanner.Stream, _ o: Options, to url: URL,
    space: PrintSpace = PrintSpace(), statistics: RenderStatistics? = nil,
    progress: (Int) throws -> Void = { _ in }
  ) throws {
    guard o == stream.plan.options, !stream.isEmpty else {
      throw Problem(tr("The print plan changed. Review it again before printing."))
    }
    let folder = url.deletingLastPathComponent()
    let budget = try PrintBudget(stream.plan)
    let padding = stream.plan.padding
    try Task.checkCancellation()
    try space.require(folder, PrintBudget.sum(budget.first, budget.cache))
    var complete = false
    defer { if !complete { try? FileManager.default.removeItem(at: url) } }
    guard stream.plan.manualCopies > 1 else {
      try write(docs, Array(stream), o, to: url, padding: padding) { done in
        statistics?.rendered(stream[done - 1])
        statistics?.wrote()
        try progress(done)
        try space.require(folder)
      }
      try statistics?.observeFiles?()
      try space.require(folder)
      complete = true
      return
    }
    let cache = folder.appendingPathComponent(UUID().uuidString + ".pdf")
    defer { try? FileManager.default.removeItem(at: cache) }
    let count = stream.plan.layout.set.count
    try write(docs, Array(stream.prefix(count)), o, to: cache, padding: padding) { done in
      statistics?.rendered(stream[done - 1])
      try space.require(folder, budget.first)
    }
    try Task.checkCancellation()
    let actual = try PrintSpace.size(cache)
    try space.require(
      folder, PrintBudget.sum(actual, PrintBudget.product(stream.count, PrintBudget.pageRecord)))
    guard let set = CGPDFDocument(cache as CFURL), set.numberOfPages == count else {
      throw Problem(tr("Could not create the print PDF."))
    }
    var box = CGRect(origin: .zero, size: o.size)
    guard let sink = CGDataConsumer(url: url as CFURL),
      let out = CGContext(consumer: sink, mediaBox: &box, nil)
    else {
      throw Problem(tr("Could not create the print PDF."))
    }
    do {
      defer { out.closePDF() }
      for index in stream.indices {
        try Task.checkCancellation()
        try autoreleasepool {
          guard let page = set.page(at: index % count + 1) else {
            throw Problem(tr("Could not create the print PDF."))
          }
          out.beginPDFPage(nil)
          out.drawPDFPage(page)
          out.endPDFPage()
        }
        statistics?.wrote()
        try progress(index + 1)
        try space.require(
          folder, PrintBudget.product(stream.count - index - 1, PrintBudget.pageRecord))
      }
    }
    guard CGPDFDocument(url as CFURL)?.numberOfPages == stream.count else {
      throw Problem(tr("Could not create the print PDF."))
    }
    try statistics?.observeFiles?()
    try space.require(folder)
    complete = true
  }
}

// Feed the same physical edge on both passes. The PDF already uses the
// landscape media box, so left-edge feed needs no additional half turn.
enum ReloadDirection {
  case top, left, bookletLeft

  func rotateSecond(compensation: Bool) -> Bool {
    switch self {
    case .top, .left, .bookletLeft: return compensation
    }
  }
}

extension Options {
  var reloadDirection: ReloadDirection {
    booklet ? .bookletLeft : (landscape ? .left : .top)
  }
}
