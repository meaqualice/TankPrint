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
        let o = Options(color: 0, duplex: 2, up: n, landscape: landscape)
        let p = Plan(counts: [33], options: o)
        precondition(p.faces.flatMap { $0.pages } == Array(0..<33))
        precondition(p.fronts.count == (33 + 2 * n - 1) / (2 * n))
        precondition(p.backs.count == p.fronts.count && p.backs[0].pages.isEmpty)
        precondition(p.backs.allSatisfy { $0.rotate })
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
    let p = Plan(counts: [17, 1], options: o, copies: 2)
    precondition(p.fronts.count == 6 && p.backs.count == 6)
    let one = Plan(counts: [33], options: o, current: (0, 20))
    precondition(one.backs.isEmpty && one.fronts[0].pages == [20])
    for c in 0...5 {
      var mode = o
      mode.color = c
      let rendered = try Renderer.pdf([src], one.fronts, mode, preview: true)
      precondition(PDFDocument(data: rendered)?.pageCount == 1)
    }
    precondition(!Options(up: 3).valid)
    print("PASS 颜色、批量、份数、选页和双面补白")
  }
}
