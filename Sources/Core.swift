import AppKit
import PDFKit

struct Problem: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}

struct Options: Codable, Hashable {
  static var papers: [String] { ["A4", tr("A4 Borderless"), "A5", "10 × 15 cm"] }
  static var media: [String] {
    [
      tr("Plain paper"), tr("Lightweight paper"), tr("Glossy photo paper"),
      tr("HP specialty glossy"), tr("HP specialty matte"),
    ]
  }
  static var colors: [String] {
    [
      tr("Color output"), tr("Monochrome"), tr("Black and white (binary)"),
      tr("Composite grayscale"), tr("Auto grayscale"), tr("Auto"),
    ]
  }
  static var quality: [String] { [tr("Draft"), tr("Normal"), tr("High")] }
  static var duplex: [String] {
    [tr("One-sided"), tr("Manual · Long edge"), tr("Manual · Short edge")]
  }
  static let per = [1, 2, 4, 8, 16]
  var paper = 0, medium = 0, color = 1, quality = 1, duplex = 0, up = 1
  var landscape = false, fit = 0, resolution = 0, optimize = 0, intent = 0
  var valid: Bool {
    [4, 5, 6, 3, 3, 3, 4, 5, 2].enumerated().allSatisfy { i, n in
      (0..<n).contains(
        [paper, medium, color, quality, duplex, fit, resolution, optimize, intent][i])
    } && Self.per.contains(up)
  }
  var size: CGSize {
    let mm = [(210.0, 297.0), (210, 297), (148, 210), (100, 150)][paper]
    return CGSize(
      width: (landscape ? mm.1 : mm.0) * 72 / 25.4, height: (landscape ? mm.0 : mm.1) * 72 / 25.4)
  }
  var area: CGRect {
    let m: CGFloat = paper == 1 ? 0 : 15
    return CGRect(origin: .zero, size: size).insetBy(dx: m, dy: m)
  }
  var slots: [CGRect] {
    let short = up >= 16 ? 4 : up >= 4 ? 2 : 1
    let cols = landscape ? up / short : short
    let rows = up / cols
    let w = area.width / CGFloat(cols)
    let h = area.height / CGFloat(rows)
    return (0..<up).map { i in
      CGRect(
        x: area.minX + CGFloat(i % cols) * w, y: area.minY + CGFloat(rows - 1 - i / cols) * h,
        width: w, height: h
      )
      .insetBy(dx: up == 1 ? 0 : 2, dy: up == 1 ? 0 : 2)
    }
  }
  var arguments: [String] {
    let gray = [1, 2, 4].contains(color)
    var a = [
      "sides=one-sided", "number-up=1", "outputorder=normal", "print-scaling=none",
      "PageSize=" + ["A4", "A4.Fullbleed", "A5", "100x150mm"][paper],
      "MediaType="
        + [
          "stationery", "stationery-lightweight", "photographic-glossy", "com.hp.specialty-glossy",
          "com.hp.specialty-matte",
        ][medium],
      "ColorModel=" + (gray ? "Gray" : "RGB"),
      "cupsPrintQuality=" + ["Draft", "Normal", "High"][quality],
      "print-quality=\(quality+3)",
      "print-color-mode="
        + ["color", "monochrome", "monochrome", "process-monochrome", "auto-monochrome", "auto"][
          color],
      "print-content-optimize="
        + ["auto", "text", "graphics", "text-and-graphics", "photo"][optimize],
      "print-rendering-intent=" + ["auto", "perceptual"][intent],
    ]
    if resolution > 0 {
      a.append("printer-resolution=" + ["", "300dpi", "600dpi", "1200dpi"][resolution])
    }
    return a
  }
}

struct Preset: Codable, Identifiable, Equatable {
  var name: String
  var settings: Options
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

struct Source: Identifiable {
  let id = UUID()
  let name: String
  let document: PDFDocument
  var word: WordReference? = nil
  init(url: URL) throws {
    name = url.lastPathComponent
    let data = try Data(contentsOf: url)
    if let pdf = PDFDocument(data: data), pdf.pageCount > 0, !pdf.isLocked, pdf.allowsPrinting {
      document = pdf
    } else if url.pathExtension.lowercased() != "pdf", let img = NSImage(data: data),
      let p = PDFPage(image: img)
    {
      document = PDFDocument()
      document.insert(p, at: 0)
    } else {
      throw Problem(
        tr("Cannot print “%@”. Check whether it is encrypted, restricted or damaged.", name))
    }
  }
  init(_ pdf: PDFDocument, name: String = tr("Sample.pdf")) {
    document = pdf
    self.name = name
  }
}
struct Face {
  let doc: Int
  let pages: [Int]
  let rotate: Bool
  init(_ doc: Int, _ pages: [Int], _ rotate: Bool = false) {
    self.doc = doc
    self.pages = pages
    self.rotate = rotate
  }
}
struct Plan {
  var faces = [Face](), fronts = [Face](), backs = [Face]()
  let copies: Int
  var sheets: Int { fronts.count * copies }
  init(
    counts: [Int], options o: Options, copies: Int = 1, current: (Int, Int)? = nil,
    reverse: Bool = true, selection: IndexSet? = nil
  ) {
    // Never combine different documents or copies on one physical sheet.
    var pairs = [(Face, Face)]()
    var offset = 0
    for d in counts.indices {
      defer { offset += counts[d] }
      if let c = current, c.0 != d { continue }
      let ids: [Int]
      if let current {
        ids = [current.1]
      } else if let selection {
        ids = selection.intersection(IndexSet(integersIn: offset..<(offset + counts[d]))).map {
          $0 - offset
        }
      } else {
        ids = Array(0..<counts[d])
      }
      if ids.isEmpty { continue }
      let sides = stride(from: 0, to: ids.count, by: o.up).map {
        Face(d, Array(ids[$0..<min($0 + o.up, ids.count)]))
      }
      faces += sides
      for i in stride(from: 0, to: sides.count, by: o.duplex == 0 ? 1 : 2) {
        let back = o.duplex != 0 && i + 1 < sides.count ? sides[i + 1].pages : []
        pairs.append((sides[i], Face(d, back, o.duplex == 2)))
      }
    }
    // Both passes use the same number of collated copies. Each copy has its own trailing blank.
    self.copies = copies
    fronts = pairs.map { $0.0 }
    backs = pairs.map { $0.1 }
    if backs.allSatisfy({ $0.pages.isEmpty }) { backs = [] }
    if reverse { backs.reverse() }
  }
}

enum Renderer {
  static func pdf(_ docs: [Source], _ faces: [Face], _ o: Options, preview: Bool = false) throws
    -> Data
  {
    let result = NSMutableData()
    guard let sink = CGDataConsumer(data: result) else {
      throw Problem(tr("Could not create the print PDF."))
    }
    try render(docs, faces, o, preview: preview, sink: sink)
    return result as Data
  }

  // Print and export write directly to a file. Only previews need a Data buffer.
  static func write(
    _ docs: [Source], _ faces: [Face], _ o: Options, to url: URL,
    progress: (Int) -> Void = { _ in }
  ) throws {
    try checkSpace(url)
    guard let sink = CGDataConsumer(url: url as CFURL) else {
      throw Problem(tr("Could not create the print PDF."))
    }
    try render(
      docs, faces, o, preview: false, sink: sink,
      progress: { done in
        progress(done)
        try checkSpace(url)
      })
    guard let check = CGPDFDocument(url as CFURL), check.numberOfPages == faces.count else {
      throw Problem(tr("Could not create the print PDF."))
    }
  }
  static func checkSpace(_ url: URL) throws {
    let folder = url.deletingLastPathComponent()
    let available = try folder.resourceValues(forKeys: [.volumeAvailableCapacityKey])
      .volumeAvailableCapacity
    if let available, available < 16 * 1024 * 1024 {
      throw Problem(tr("Low disk space. Free space and try again."))
    }
  }

  private static func render(
    _ docs: [Source], _ faces: [Face], _ o: Options, preview: Bool, sink: CGDataConsumer,
    progress: (Int) throws -> Void = { _ in }
  ) throws {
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
        if [1, 2, 3, 4].contains(o.color) && !face.pages.isEmpty {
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
  static func draw(_ c: CGContext, _ docs: [Source], _ face: Face, _ o: Options) throws {
    c.saveGState()
    defer { c.restoreGState() }
    c.setFillColor(gray: 1, alpha: 1)
    c.fill(CGRect(origin: .zero, size: o.size))
    if face.rotate {
      c.translateBy(x: o.size.width, y: o.size.height)
      c.rotate(by: .pi)
    }
    for (index, r) in zip(face.pages, o.slots) {
      guard let p = docs[face.doc].document.page(at: index) else {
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
