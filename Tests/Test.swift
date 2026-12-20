import AppKit
import PDFKit

@main struct Checks {
  static func main() throws {
    var b = CGRect(x: 0, y: 0, width: 240, height: 340)
    let data = NSMutableData()
    let g = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &b, nil)!
    for i in 0..<33 {
      g.beginPDFPage(nil)
      g.setFillColor(gray: CGFloat(i) / 40, alpha: 1)
      g.fill(b)
      g.endPDFPage()
    }
    g.closePDF()
    let src = Source(PDFDocument(data: data as Data)!)
    for landscape in [false, true] {
      for n in Options.per {
        let o = Options(color: 0, duplex: 1, up: n, landscape: landscape)
        let p = DuplexPlanner(counts: [33], options: o, rotateSecond: true)
        precondition(p.faces.flatMap { $0.pages } == Array(0..<33))
        precondition(p.first.count == (33 + 2 * n - 1) / (2 * n))
        precondition(
          p.second.count == p.first.count && p.first[0].isPadding == (p.faces.count % 2 == 1))
        precondition(p.second.allSatisfy { $0.rotate })
        let pdf = try Renderer.pdf([src], p.faces, o)
        let cg = CGPDFDocument(CGDataProvider(data: pdf as CFData)!)!
        precondition(cg.numberOfPages == p.faces.count)
        for (i, f) in p.faces.enumerated() {
          let ctx = CGContext(
            data: nil, width: 900, height: 900, bitsPerComponent: 8, bytesPerRow: 900,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
          ctx.setFillColor(gray: 1, alpha: 1)
          ctx.fill(CGRect(x: 0, y: 0, width: 900, height: 900))
          ctx.drawPDFPage(cg.page(at: i + 1)!)
          for (j, r) in o.slots.enumerated() {
            let color = ctx.data!.assumingMemoryBound(to: UInt8.self)[
              (899 - Int(r.midY)) * 900 + Int(r.midX)]
            let wanted = j < f.pages.count ? Int(Double(f.pages[j]) * 255 / 40) : 255
            precondition(
              abs(Int(color) - wanted) < 4,
              "\(n) up page \(i) slot \(j) actual \(color) expected \(wanted)")
          }
        }
        print("PASS", landscape ? "横向" : "纵向", n, "合一")
      }
    }
    let o = Options(color: 2, duplex: 1, up: 8)
    let p = DuplexPlanner(counts: [17, 1], options: o, copies: 2)
    precondition(p.sheets == 6 && p.first.count == 6 && p.second.count == 6)
    let one = DuplexPlanner(counts: [33], options: o, current: (0, 20))
    precondition(one.second.isEmpty && one.first[0].pages == [20])
    for c in 0...5 {
      var mode = o
      mode.color = c
      let rendered = try Renderer.pdf([src], Array(one.first), mode, preview: true)
      precondition(PDFDocument(data: rendered)?.pageCount == 1)
    }
    precondition(!Options(up: 3).valid)
    let big = DuplexPlanner(counts: [32], options: Options(color: 0, quality: 2), copies: 99)
    precondition(big.first.count == 32 && big.second.isEmpty && big.sheets == 3168)
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString + ".pdf")
    defer { try? FileManager.default.removeItem(at: file) }
    do {
      try Renderer.write([src], big.first, Options(color: 0), to: file)
      fatalError("Rendered a stream with different settings")
    } catch is Problem { precondition(!FileManager.default.fileExists(atPath: file.path)) }
    try Renderer.write([src], big.first, big.options, to: file)
    precondition(CGPDFDocument(file as CFURL)?.numberOfPages == 32)
    print("PASS 99 copies, 32 rendered pages, 3168 sheets")
    try checkCorners()
    try checkBands()
    print("PASS 颜色、批量、份数、选页和双面补白")
  }
}

private func checkCorners() throws {
  var box = CGRect(x: 0, y: 0, width: 400, height: 600)
  let d = NSMutableData()
  let cg = CGContext(consumer: CGDataConsumer(data: d)!, mediaBox: &box, nil)!
  cg.beginPDFPage(nil)
  for (j, r) in [box, CGRect(x: 100, y: 130, width: 200, height: 320)].enumerated() {
    for (i, x) in [r.minX + 6, r.maxX - 22].enumerated() {
      for (k, y) in [r.minY + 6, r.maxY - 22].enumerated() {
        cg.setFillColor(gray: CGFloat(1 + 2 * i + k + j * 4) / 10, alpha: 1)
        cg.fill(CGRect(x: x, y: y, width: 16, height: 16))
      }
    }
  }
  cg.endPDFPage()
  cg.closePDF()
  for rotation in [0, 90, 180, 270] {
    for cropped in [false, true] {
      let doc = PDFDocument(data: d as Data)!
      let page = doc.page(at: 0)!
      if cropped { page.setBounds(CGRect(x: 100, y: 130, width: 200, height: 320), for: .cropBox) }
      page.rotation = rotation
      let serialized = doc.dataRepresentation()!
      let reload = PDFDocument(data: serialized)!
      let o = Options(color: 0)
      let data = try Renderer.pdf([Source(reload)], [Face(0, [0])], o)
      let out = CGPDFDocument(CGDataProvider(data: data as CFData)!)!
      let ctx = CGContext(
        data: nil, width: 600, height: 850, bitsPerComponent: 8, bytesPerRow: 600,
        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
      ctx.setFillColor(gray: 1, alpha: 1)
      ctx.fill(CGRect(x: 0, y: 0, width: 600, height: 850))
      ctx.drawPDFPage(out.page(at: 1)!)
      let b = ctx.data!.assumingMemoryBound(to: UInt8.self)
      var hits = [Int](repeating: 0, count: 10)
      for i in 0..<(600 * 850) {
        let k = Int((Double(b[i]) / 25.5).rounded())
        if k < 10 { hits[k] += 1 }
      }
      let range = cropped ? 5...8 : 1...4
      precondition(
        range.allSatisfy { hits[$0] > 80 }, "Missing corner at rotation \(rotation) crop \(cropped)"
      )
    }
  }
  print("PASS crop offsets and rotations 0/90/180/270")
}

private func checkBands() throws {
  var box = CGRect(origin: .zero, size: Options().size)
  let data = NSMutableData()
  let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
  context.beginPDFPage(nil)
  context.setFillColor(gray: 0, alpha: 1)
  context.fill(box)
  context.setFillColor(gray: 1, alpha: 1)
  context.fill(CGRect(x: 20, y: 100, width: 200, height: 50))
  context.endPDFPage()
  context.closePDF()
  let source = Source(PDFDocument(data: data as Data)!)
  for color in [1, 2] {
    let options = Options(paper: 1, color: color, quality: 2)
    let output = try Renderer.pdf([source], [Face(0, [0])], options)
    let pdf = CGPDFDocument(CGDataProvider(data: output as CFData)!)!
    let image = CGContext(
      data: nil, width: 596, height: 842, bitsPerComponent: 8, bytesPerRow: 596,
      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
    image.setFillColor(gray: 1, alpha: 1)
    image.fill(box)
    image.drawPDFPage(pdf.page(at: 1)!)
    let pixels = image.data!.assumingMemoryBound(to: UInt8.self)
    for y in 3..<839 {
      precondition(pixels[y * 596 + 350] < 16, "Band gap at row \\(y)")
    }
    precondition(pixels[(842 - 125) * 596 + 100] > 240 && pixels[125 * 596 + 100] < 16)
  }
  print("PASS 600 DPI grayscale and binary band alignment")
}
