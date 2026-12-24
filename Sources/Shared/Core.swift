import CryptoKit
import Foundation
import PDFKit

struct Problem: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}

// IPP media dimensions and margins use hundredths of a millimetre.
struct Paper: Codable, Hashable, Identifiable {
  let id: String
  let width: Int
  let height: Int
  var margins: Margins? = nil
  struct Margins: Codable, Hashable {
    let left, bottom, right, top: Int
    var borderless: Bool { left == 0 && bottom == 0 && right == 0 && top == 0 }
  }
  var valid: Bool {
    guard (1000...200000).contains(width), (1000...200000).contains(height),
      !id.isEmpty, id.utf8.count <= 255
    else { return false }
    guard let m = margins else { return true }
    return [m.left, m.bottom, m.right, m.top].allSatisfy { (0...200000).contains($0) }
      && m.left + m.right + 500 <= width && m.bottom + m.top + 500 <= height
  }
  var borderless: Bool { margins?.borderless ?? id.lowercased().contains("fullbleed") }
  var label: String {
    let mm = String(format: "%g × %g mm", Double(width) / 100, Double(height) / 100)
    let known = [
      "21000x29700": "A4", "29700x42000": "A3", "14800x21000": "A5",
      "10500x14800": "A6", "21590x27940": "Letter", "21590x35560": "Legal", "18200x25700": "B5",
    ]
    let base = known["\(width)x\(height)"] ?? mm
    return borderless ? tr("%@ Borderless", base) : base
  }
  static let a4 = Paper(id: "iso_a4_210x297mm", width: 21000, height: 29700)
  static let legacy: [Paper] = [
    .a4,
    Paper(
      id: "A4.Fullbleed", width: 21000, height: 29700,
      margins: .init(left: 0, bottom: 0, right: 0, top: 0)),
    Paper(id: "iso_a5_148x210mm", width: 14800, height: 21000),
    Paper(id: "om_small-photo_100x150mm", width: 10000, height: 15000),
  ]
}

struct Layout: Codable, Hashable {
  enum Mode: String, Codable { case grid, repeatPage, booklet }
  var mode: Mode = .grid
  var columnFirst = false
  var border = false
  // Whole millimetres, in addition to hardware margins. nil keeps the original grid spacing.
  var gap: Int?
  var margin = 0
  var valid: Bool { (0...30).contains(gap ?? 0) && (0...50).contains(margin) }
}

struct Options: Codable, Hashable {
  static var media: [String] {
    [tr("Plain paper"), tr("Lightweight paper"), tr("Glossy photo paper")]
  }
  static var colors: [String] {
    [
      tr("Color output"), tr("Monochrome"), tr("Black and white (binary)"),
      tr("Composite grayscale"), tr("Auto grayscale"), tr("Auto"),
    ]
  }
  static var quality: [String] { [tr("Draft"), tr("Normal"), tr("High")] }
  static var duplex: [String] {
    [
      tr("One-sided"), tr("Manual Duplex"), tr("Legacy manual duplex · Review settings"),
      tr("Automatic · Long edge"), tr("Automatic · Short edge"),
    ]
  }
  static let per = [1, 2, 4, 6, 8, 9, 12, 16, 25]
  var paper = 0, medium = 0, color = 1, quality = 1, duplex = 0, up = 1
  var landscape = false, fit = 0, resolution = 0, optimize = 0, intent = 0
  // Keep legacy indices decodable. New selections persist stable IPP keywords.
  var stock: Paper?
  var mediaType: String?
  var dpi: String?
  var feed: String?
  var arrangement: Layout?
  var layout: Layout {
    get { arrangement ?? Layout() }
    set { arrangement = newValue == Layout() ? nil : newValue }
  }
  var booklet: Bool { layout.mode == .booklet }
  mutating func setMode(_ mode: Layout.Mode, autoShort: Bool) {
    layout.mode = mode
    if booklet {
      up = 2
      landscape = true
      duplex = automatic && autoShort ? 4 : 1
      fit = 0
    } else if mode == .repeatPage && up == 1 {
      up = 2
    }
  }
  var selectedPaper: Paper { stock ?? Paper.legacy[paper] }
  var manual: Bool { duplex == 1 || duplex == 2 }
  var automatic: Bool { duplex == 3 || duplex == 4 }
  var sides: String {
    duplex == 3 ? "two-sided-long-edge" : duplex == 4 ? "two-sided-short-edge" : "one-sided"
  }
  var valid: Bool {
    (stock?.valid ?? true)
      && [4, 5, 6, 3, 5, 3, 4, 5, 2].enumerated().allSatisfy { i, n in
        (0..<n).contains(
          [paper, medium, color, quality, duplex, fit, resolution, optimize, intent][i])
      } && Self.per.contains(up) && layout.valid
      && (!booklet || (landscape && up == 2 && [1, 2, 4].contains(duplex)))
      && (layout.mode != .repeatPage || up > 1)
  }
  var size: CGSize {
    let sheet = selectedPaper
    return CGSize(
      width: CGFloat(landscape ? sheet.height : sheet.width) * 72 / 2540,
      height: CGFloat(landscape ? sheet.width : sheet.height) * 72 / 2540)
  }
  var area: CGRect {
    let printable = printableArea
    guard booklet else { return printable }
    // Keep the fold at the centre of the physical sheet even with asymmetric device margins.
    let inset = max(printable.minX, size.width - printable.maxX)
    return CGRect(
      x: inset, y: printable.minY, width: max(0, size.width - 2 * inset), height: printable.height)
  }
  private var printableArea: CGRect {
    let box = CGRect(origin: .zero, size: size)
    guard let m = selectedPaper.margins else {
      let inset = selectedPaper.borderless ? 0 : min(15, min(size.width, size.height) / 4)
      return box.insetBy(dx: inset, dy: inset)
    }
    let unit: CGFloat = 72 / 2540
    let left = landscape ? m.bottom : m.left
    let bottom = landscape ? m.right : m.bottom
    return CGRect(
      x: CGFloat(left) * unit, y: CGFloat(bottom) * unit,
      width: size.width - CGFloat(landscape ? m.bottom + m.top : m.left + m.right) * unit,
      height: size.height - CGFloat(landscape ? m.left + m.right : m.bottom + m.top) * unit)
  }
  var grid: (columns: Int, rows: Int) {
    let short = [1: 1, 2: 1, 4: 2, 6: 2, 8: 2, 9: 3, 12: 3, 16: 4, 25: 5][up] ?? 1
    return landscape ? (up / short, short) : (short, up / short)
  }
  var requestedInset: CGFloat { CGFloat(layout.margin) * 72 / 25.4 }
  var requestedGap: CGFloat { layout.gap.map { CGFloat($0) * 72 / 25.4 } ?? 0 }
  var fitsGrid: Bool {
    let (cols, rows) = grid
    return area.width - 2 * requestedInset - CGFloat(cols - 1) * requestedGap >= CGFloat(cols)
      && area.height - 2 * requestedInset - CGFloat(rows - 1) * requestedGap >= CGFloat(rows)
  }
  var slots: [CGRect] {
    let (cols, rows) = grid
    let frame = area
    let inset = fitsGrid ? requestedInset : 0
    let box = frame.insetBy(dx: inset, dy: inset)
    let gap = fitsGrid ? requestedGap : 0
    let w = (box.width - CGFloat(cols - 1) * gap) / CGFloat(cols)
    let h = (box.height - CGFloat(rows - 1) * gap) / CGFloat(rows)
    let oldInset = layout.gap == nil && up > 1 ? min(2, min(w, h) * 0.4) : 0
    return (0..<up).map { i in
      let col = layout.columnFirst ? i / rows : i % cols
      let row = layout.columnFirst ? i % rows : i / cols
      return CGRect(
        x: box.minX + CGFloat(col) * (w + gap), y: box.maxY - h - CGFloat(row) * (h + gap),
        width: w, height: h
      ).insetBy(dx: oldInset, dy: oldInset)
    }
  }

}

struct Preset: Codable, Identifiable, Equatable {
  var name: String
  var settings: Options
  var icon: String?
  var queue: String?
  var lastUsed: Date?
  static let icons = [
    "slider.horizontal.3", "doc.text", "book", "photo", "leaf", "printer", "graduationcap", "star",
  ]
  var symbol: String { icon.flatMap { Self.icons.contains($0) ? $0 : nil } ?? Self.icons[0] }
  func available(on id: String) -> Bool { queue == nil || queue == id }
  var id: String { name }
  // Stored names stay unchanged for compatibility with v0.4 presets.
  var displayName: String {
    switch name {
    case "日常文档": return tr("Everyday Documents")
    case "经济打印": return tr("Economy")
    case "高清文字": return tr("Sharp Text")
    case "双面文档": return tr("Two-Sided Documents")
    case "彩色文档": return tr("Color Documents")
    case "高清彩色": return tr("High-Quality Color")
    case "纯黑白文档": return tr("Black and White")
    default: return name
    }
  }
  static let standard = [
    Preset(name: "日常文档", settings: Options()),
    Preset(name: "经济打印", settings: Options(quality: 0)),
    Preset(name: "高清文字", settings: Options(quality: 2, optimize: 1)),
    Preset(name: "双面文档", settings: Options(duplex: 1)),
    Preset(name: "彩色文档", settings: Options(color: 0)),
    Preset(name: "高清彩色", settings: Options(color: 0, quality: 2)),
    Preset(name: "纯黑白文档", settings: Options(color: 2)),
  ]
}

struct ExternalSource: Sendable {
  let url: URL
  let verify: @Sendable () throws -> Void
  let payload: any Sendable
}

// PDFKit objects aren't Sendable. Each owner takes exclusive possession on creation;
// every call into its document (including page lookup and thumbnail encoding)
// is synchronous under the same lock. No PDFDocument/PDFPage is returned.
private final class SourcePDF: @unchecked Sendable {
  private let lock = NSLock()
  private let pdf: PDFDocument
  let pageCount: Int
  init(_ document: sending PDFDocument) {
    pdf = document
    pageCount = document.pageCount
  }
  fileprivate func read<T: Sendable>(_ body: (PDFDocument) throws -> T) rethrows -> T {
    try lock.withLock { try body(pdf) }
  }
}

struct Source: Identifiable, Sendable {
  let id = UUID()
  let name: String
  private let content: SourcePDF
  var external: ExternalSource? = nil
  private var original: (URL, Data)?
  var originalURL: URL? { external?.url ?? original?.0 }
  var pageCount: Int { content.pageCount }
  func pdfData() -> Data? { content.read { $0.dataRepresentation() } }
  func thumbnailData(page: Int, size: CGSize) -> Data? {
    content.read { document in
      guard let image = document.page(at: page)?.thumbnail(of: size, for: .cropBox) else { return nil }
      #if os(macOS)
        return image.tiffRepresentation
      #else
        return image.pngData()
      #endif
    }
  }
  fileprivate func withPDF<T: Sendable>(_ body: (PDFDocument) throws -> T) rethrows -> T {
    try content.read(body)
  }
  func verifyOriginal() throws {
    if let external { try external.verify() }
    if let (url, digest) = original {
      guard try Self.fileDigest(url) == digest else {
        throw Problem(
          tr(
            "“%@” has changed. Remove the old copy and import the file again before printing.", name
          ))
      }
    }
  }
  private static func fileDigest(_ url: URL, checkCancellation: () throws -> Void = { try Task.checkCancellation() }) throws -> Data {
    let input = try FileHandle(forReadingFrom: url)
    defer { try? input.close() }
    var state = SHA256()
    while true {
      try checkCancellation()
      let eof = try autoreleasepool {
        let chunk = try input.read(upToCount: 512 * 1024) ?? Data()
        if chunk.isEmpty { return true }
        state.update(data: chunk)
        return false
      }
      if eof { return Data(state.finalize()) }
    }
  }
  init(url: URL, privateCopy: Bool = false,
    checkCancellation: () throws -> Void = { try Task.checkCancellation() },
    requireImageCapacity: (URL, Int) throws -> Void = { folder, bytes in
      let (required, overflow) = bytes.addingReportingOverflow(16 * 1024 * 1024)
      guard !overflow else { throw Problem(tr("Print data is too large to estimate safely.")) }
      guard let available = try Platform.availableDiskCapacity(at: folder) else { throw Problem(tr("Cannot determine free space for printing.")) }
      if available < required {
        throw Problem(tr("Low disk space. Free space and try again."))
      }
    }) throws {
    name = url.lastPathComponent
    // User-owned macOS inputs remain independent snapshots. An iPad import is
    // already an app-owned immutable copy: keep large PDFs file-backed.
    let data = try Data(contentsOf: url, options: privateCopy ? .alwaysMapped : [])
    original = (url, privateCopy ? try Self.fileDigest(url, checkCancellation: checkCancellation) : Data(SHA256.hash(data: data)))
    if url.pathExtension.lowercased() == "pdf"
      || data.prefix(1024).range(of: Data("%PDF-".utf8)) != nil,
      let pdf = privateCopy ? PDFDocument(url: url) : PDFDocument(data: data),
      pdf.pageCount > 0, !pdf.isLocked, pdf.allowsPrinting
    {
      content = SourcePDF(pdf)
    } else if privateCopy, url.pathExtension.lowercased() != "pdf",
      let pdf = try Platform.privateJPEGDocument(url: url, data: data, checkCancellation: checkCancellation,
        requireCapacity: requireImageCapacity)
    {
      content = SourcePDF(pdf)
    } else if privateCopy, url.pathExtension.lowercased() != "pdf",
      let pdf = try Platform.privatePNGDocument(url: url, checkCancellation: checkCancellation,
        requireCapacity: requireImageCapacity)
    {
      content = SourcePDF(pdf)
    } else if url.pathExtension.lowercased() != "pdf", let p = Platform.imagePDFPage(from: data) {
      let pdf = PDFDocument()
      pdf.insert(p, at: 0)
      content = SourcePDF(pdf)
    } else {
      throw Problem(
        tr("Cannot print “%@”. Check whether it is encrypted, restricted or damaged.", name))
    }
  }
  init(_ pdf: sending PDFDocument, name: String = tr("Sample.pdf")) {
    content = SourcePDF(pdf)
    self.name = name
  }
}
enum BlankPolicy: String, Codable {
  case blank, mark
  var label: String {
    self == .mark ? tr("Add a tiny anti-skip mark") : tr("Keep completely blank")
  }
}

struct Face: Codable, Equatable {
  let doc: Int
  let cells: [Int?]
  var isPadding: Bool { cells.allSatisfy { $0 == nil } }
  var pages: [Int] { cells.compactMap { $0 } }
  let rotate: Bool
  init(_ doc: Int, _ pages: [Int], _ rotate: Bool = false) {
    self.doc = doc
    self.cells = pages
    self.rotate = rotate
  }
  init(_ doc: Int, cells: [Int?], rotate: Bool = false) {
    self.doc = doc
    self.cells = cells
    self.rotate = rotate
  }
}
enum Renderer {
  static func pdf(
    _ docs: [Source], _ faces: [Face], _ o: Options, preview: Bool = false,
    padding: BlankPolicy = .blank
  ) throws -> Data {
    let result = NSMutableData()
    guard let sink = CGDataConsumer(data: result) else {
      throw Problem(tr("Could not create the print PDF."))
    }
    try render(docs, faces, o, preview: preview, sink: sink, padding: padding)
    return result as Data
  }

  // Print and export write directly to a file. Only previews need a Data buffer.
  static func write(
    _ docs: [Source], _ faces: [Face], _ o: Options, to url: URL,
    padding: BlankPolicy = .blank, progress: (Int) throws -> Void = { _ in }
  ) throws {
    try checkSpace(url)
    guard let sink = CGDataConsumer(url: url as CFURL) else {
      throw Problem(tr("Could not create the print PDF."))
    }
    try render(
      docs, faces, o, preview: false, sink: sink, padding: padding,
      progress: { done in
        try progress(done)
        try checkSpace(url)
      })
    guard let check = CGPDFDocument(url as CFURL), check.numberOfPages == faces.count else {
      throw Problem(tr("Could not create the print PDF."))
    }
  }
  static func checkSpace(_ url: URL) throws {
    let folder = url.deletingLastPathComponent()
    let available = try Platform.availableDiskCapacity(at: folder)
    if let available, available < 16 * 1024 * 1024 {
      throw Problem(tr("Low disk space. Free space and try again."))
    }
  }

  private static func render(
    _ docs: [Source], _ faces: [Face], _ o: Options, preview: Bool, sink: CGDataConsumer,
    padding: BlankPolicy = .blank, progress: (Int) throws -> Void = { _ in }
  ) throws {
    guard o.fitsGrid else { throw Problem(tr("Reduce spacing or margins to fit this paper.")) }
    var box = CGRect(origin: .zero, size: o.size)
    guard !faces.isEmpty, let out = CGContext(consumer: sink, mediaBox: &box, nil) else {
      throw Problem(tr("Could not create the print PDF."))
    }
    defer { out.closePDF() }
    for (index, face) in faces.enumerated() {
      try Task.checkCancellation()
      try autoreleasepool {
        out.beginPDFPage(nil)
        defer { out.endPDFPage() }
        if face.isPadding {
          out.setFillColor(gray: 1, alpha: 1)
          out.fill(box)
          // Only print streams opt in. A vector square stays black even for
          // binary output and is independent of content scaling or rotation.
          if padding == .mark {
            let area = o.area
            guard area.width >= 8, area.height >= 8 else {
              throw Problem(tr("Reduce spacing or margins to fit this paper."))
            }
            out.setFillColor(gray: 0, alpha: 1)
            out.fill(CGRect(x: area.minX + 3, y: area.minY + 3, width: 2, height: 2))
          }
        } else if [1, 2, 3, 4].contains(o.color) {
          let s: CGFloat = preview ? 2 : (o.quality == 2 ? 600 : 300) / 72.0
          let w = Int(ceil(box.width * s))
          let h = Int(ceil(box.height * s))
          // Bound high-resolution bitmap allocations. Share pixel edges between adjacent bands.
          let rows = h * w > 10_000_000 ? 1024 : h
          for start in stride(from: 0, to: h, by: rows) {
            try Task.checkCancellation()
            try autoreleasepool {
              let height = min(rows, h - start)
              guard
                let bitmap = CGContext(
                  data: nil, width: w, height: height, bitsPerComponent: 8, bytesPerRow: w,
                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
              else { throw Problem(tr("Not enough memory for grayscale conversion.")) }
              // The physical page can end inside the last pixel. Initialize
              // the complete band before scaling so its fractional edge is white.
              bitmap.setFillColor(gray: 1, alpha: 1)
              bitmap.fill(CGRect(x: 0, y: 0, width: w, height: height))
              bitmap.translateBy(x: 0, y: -CGFloat(start))
              bitmap.scaleBy(x: s, y: s)
              try draw(bitmap, docs, face, o)
              if o.color == 2, let bytes = bitmap.data?.assumingMemoryBound(to: UInt8.self) {
                for i in 0..<(w * height) { bytes[i] = bytes[i] < 152 ? 0 : 255 }
              }
              guard let image = bitmap.makeImage() else {
                throw Problem(tr("Grayscale conversion failed."))
              }
              let unit = box.height / CGFloat(h)
              out.draw(
                image,
                in: CGRect(
                  x: 0, y: CGFloat(start) * unit, width: box.width,
                  height: CGFloat(height) * unit))
            }
          }
        } else {
          try draw(out, docs, face, o)
        }
      }
      try progress(index + 1)
    }
  }
  static func mayClip(_ doc: Source, _ face: Face, _ o: Options) -> Bool {
    doc.withPDF { pdf in
      for (i, r) in zip(face.cells, o.slots) {
        guard let i else { continue }
        guard let page = pdf.page(at: i) else { return true }
        let crop = page.bounds(for: .cropBox)
        var w = crop.width
        var h = crop.height
        if page.rotation % 180 != 0 { swap(&w, &h) }
        if o.up > 1 && (r.width > r.height) != (w > h) { swap(&w, &h) }
        if o.fit == 1 && o.up == 1 && (w > r.width + 0.1 || h > r.height + 0.1) { return true }
        if o.fit == 2 && abs(w * r.height - h * r.width) > 0.1 * max(w, h) { return true }
      }
      return false
    }
  }

  static func draw(_ c: CGContext, _ docs: [Source], _ face: Face, _ o: Options) throws {
    c.saveGState()
    defer { c.restoreGState() }
    c.setFillColor(gray: 1, alpha: 1)
    c.fill(CGRect(origin: .zero, size: o.size))
    if face.rotate {
      // Rotate within the printable layout (including the centred booklet fold).
      // A sheet-centred turn would swap asymmetric hardware margins.
      c.translateBy(x: 2 * o.area.midX, y: 2 * o.area.midY)
      c.rotate(by: .pi)
    }
    let source = docs[face.doc]
    try source.withPDF { pdf in
      for (index, r) in zip(face.cells, o.slots) {
        guard let index else { continue }
        guard let p = pdf.page(at: index) else {
          throw Problem(tr("Could not read page %@.", index + 1))
        }
        // PDFPage.draw handles the crop offset and rotation. Center its displayed extent once.
        let crop = p.bounds(for: .cropBox)
        let rotated = p.rotation % 180 != 0
        let b = CGRect(
          origin: .zero, size: rotated ? CGSize(width: crop.height, height: crop.width) : crop.size)
        guard b.width > 0, b.height > 0 else { throw Problem(tr("Invalid source page size.")) }
        let turn = o.up > 1 && (r.width > r.height) != (b.width > b.height)
        let sx = (turn ? r.height : r.width) / b.width
        let sy = (turn ? r.width : r.height) / b.height
        let k = o.fit == 2 ? max(sx, sy) : (o.fit == 1 && o.up == 1 ? 1 : min(sx, sy))
        c.saveGState()
        c.clip(to: r)
        c.translateBy(x: r.midX, y: r.midY)
        if turn { c.rotate(by: .pi / 2) }
        c.scaleBy(x: k, y: k)
        c.translateBy(x: -b.midX, y: -b.midY)
        p.draw(with: .cropBox, to: c)
        c.restoreGState()
        if o.layout.border {
          c.setStrokeColor(gray: 0, alpha: 1)
          c.stroke(r.insetBy(dx: 0.25, dy: 0.25), width: 0.5)
        }
      }
    }
  }
}

enum PageMode { case all, single, ranges }

enum PageRanges {
  static func parse(_ input: String, total: Int) throws -> IndexSet {
    let text = input.replacingOccurrences(of: "，", with: ",").replacingOccurrences(
      of: "、", with: ","
    )
    .replacingOccurrences(of: "–", with: "-").replacingOccurrences(of: "—", with: "-")
    .replacingOccurrences(of: "－", with: "-")
    var result = IndexSet()
    for part in text.split(separator: ",", omittingEmptySubsequences: false) {
      let pair = part.split(separator: "-", omittingEmptySubsequences: false)
      let numbers = pair.map { $0.trimmingCharacters(in: .whitespaces) }
      guard (1...2).contains(numbers.count), let a = Int(numbers[0]), let b = Int(numbers.last!)
      else {
        throw Problem(tr("Enter page numbers or ranges, such as 2-5, 8, 11-13."))
      }
      guard a > 0 && b > 0 && a <= total && b <= total else {
        throw Problem(tr("Enter page numbers from 1 to %@.", total))
      }
      guard a <= b else { throw Problem(tr("The first page cannot exceed the last page.")) }
      result.insert(integersIn: (a - 1)..<b)
    }
    return result
  }
  static func label(_ pages: [Int]) -> String {
    IndexSet(pages).rangeView.map { r in
      r.count == 1 ? String(r.lowerBound + 1) : "\(r.lowerBound+1)–\(r.upperBound)"
    }.joined(separator: AppLanguage.isEnglish ? ", " : "、")
  }
}

// Write beside the destination so the final replacement is atomic. An imported
// snapshot may be exported under another name only after explicit confirmation.
struct PDFExport {
  enum Conflict: Error {
    case original
    case changed(String)
  }
  let docs: [Source]
  let faces: [Face]
  let options: Options
  let protected: [URL]

  // A timed-out worker may finish rendering, but only the waiting caller can
  // commit the staged file. Dropping it cleans up without touching the target.
  final class Staged: Sendable {
    let destination: URL
    let temporary: URL
    init(_ destination: URL) {
      self.destination = destination
      temporary = destination.deletingLastPathComponent().appendingPathComponent(
        "." + UUID().uuidString + ".pdf")
    }
    deinit { try? FileManager.default.removeItem(at: temporary) }
    func commit() throws {
      try Task.checkCancellation()
      guard rename(temporary.path, destination.path) == 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      }
    }
  }

  func write(to destination: URL, useSnapshot: Bool = false) throws {
    try stage(to: destination, useSnapshot: useSnapshot).commit()
  }

  func stage(to destination: URL, useSnapshot: Bool = false, operation: BlockOperation? = nil)
    throws -> Staged
  {
    func checkCancellation() throws {
      try Task.checkCancellation()
      if operation?.isCancelled == true { throw CancellationError() }
    }
    func check() throws {
      try checkCancellation()
      let target = destination.standardizedFileURL.resolvingSymlinksInPath()
      let fm = FileManager.default
      func fileID(_ url: URL) -> [UInt64]? {
        guard let attrs = try? fm.attributesOfItem(atPath: url.path),
          let device = attrs[.systemNumber] as? NSNumber,
          let inode = attrs[.systemFileNumber] as? NSNumber
        else { return nil }
        return [device.uint64Value, inode.uint64Value]
      }
      let id = fileID(target)
      for original in protected + docs.compactMap(\.originalURL) {
        let source = original.standardizedFileURL.resolvingSymlinksInPath()
        guard source != target, id == nil || fileID(source) != id else { throw Conflict.original }
      }
      for index in Set(faces.map(\.doc)) {
        try checkCancellation()
        let source = docs[index]
        if source.external != nil {
          try source.verifyOriginal()
        } else if !useSnapshot {
          do { try source.verifyOriginal() } catch { throw Conflict.changed(source.name) }
        }
      }
    }
    try check()
    let staged = Staged(destination)
    try Renderer.write(docs, faces, options, to: staged.temporary) { _ in try checkCancellation() }
    try check()
    return staged
  }
}
