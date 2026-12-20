import CoreGraphics
import Foundation

// A test target with a black head arrow, four distinct corner codes (1,2,3,4)
// and a 24-bit payload. Source ID occupies the high byte, page the low 16 bits.
// Render back to pixels so a rotated, mirrored or substituted PDF cannot pass
// by carrying the correct filename, page metadata or input-side labels.
enum PhysicalPrinterPDF {
  struct Label: Equatable {
    let document: Int
    let page: Int
  }
  enum Failure: Error {
    case invalidPDF, badCorners, badArrow, badLabel
  }

  static func generate(_ labels: [Label]) throws -> Data {
    var box = CGRect(x: 0, y: 0, width: 240, height: 320)
    let buffer = NSMutableData()
    guard let sink = CGDataConsumer(data: buffer),
      let context = CGContext(consumer: sink, mediaBox: &box, nil)
    else { throw Failure.invalidPDF }
    for label in labels {
      guard (1...255).contains(label.document), (1...65535).contains(label.page)
      else { throw Failure.badLabel }
      context.beginPDFPage(nil)
      context.setFillColor(gray: 1, alpha: 1)
      context.fill(box)
      context.setFillColor(gray: 0, alpha: 1)
      for (n, corner) in [(1, (16, 296)), (2, (196, 296)), (3, (196, 16)), (4, (16, 16))] {
        for i in 0..<n {
          context.fill(CGRect(x: corner.0 + 8 * i, y: corner.1, width: 5, height: 8))
        }
      }
      context.fill(CGRect(x: 115, y: 215, width: 10, height: 46))
      context.move(to: CGPoint(x: 120, y: 290))
      context.addLine(to: CGPoint(x: 90, y: 255))
      context.addLine(to: CGPoint(x: 150, y: 255))
      context.closePath()
      context.fillPath()
      let bits = label.document << 16 | label.page
      for index in 0..<24 where bits & (1 << (23 - index)) != 0 {
        context.fill(
          CGRect(x: 28 + 24 * (index % 8), y: 164 - 28 * (index / 8), width: 16, height: 16))
      }
      context.endPDFPage()
    }
    context.closePDF()
    return buffer as Data
  }

  static func read(_ data: Data, transform: CGAffineTransform = .identity) throws -> [Label] {
    guard let provider = CGDataProvider(data: data as CFData),
      let document = CGPDFDocument(provider), document.numberOfPages > 0
    else { throw Failure.invalidPDF }
    return try (1...document.numberOfPages).map { index in
      guard let page = document.page(at: index), let label = try decode(page, transform: transform)
      else { throw Failure.invalidPDF }
      return label
    }
  }

  static func decode(_ page: CGPDFPage, transform: CGAffineTransform) throws -> Label? {
    guard
      let image = CGContext(
        data: nil, width: 240, height: 320, bitsPerComponent: 8,
        bytesPerRow: 240, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
    else { throw Failure.invalidPDF }
    image.setFillColor(gray: 1, alpha: 1)
    image.fill(CGRect(x: 0, y: 0, width: 240, height: 320))
    image.concatenate(transform)
    image.drawPDFPage(page)
    guard let pixels = image.data?.assumingMemoryBound(to: UInt8.self) else {
      throw Failure.invalidPDF
    }
    if UnsafeBufferPointer(start: pixels, count: 240 * 320).allSatisfy({ $0 == 255 }) { return nil }
    func black(_ x: Int, _ y: Int) -> Bool {
      pixels[(319 - y) * 240 + x] < 128
    }
    for (x, y, count) in [(18, 300, 1), (198, 300, 2), (198, 20, 3), (18, 20, 4)] {
      for i in 0..<4 where black(x + 8 * i, y) != (i < count) { throw Failure.badCorners }
    }
    guard black(120, 225), black(120, 280), black(105, 260), !black(105, 225)
    else { throw Failure.badArrow }
    var code = 0
    for y in [172, 144, 116] {
      for x in stride(from: 36, through: 204, by: 24) {
        code = code << 1 | (black(x, y) ? 1 : 0)
      }
    }
    return Label(document: code >> 16, page: code & 0xffff)
  }
}
