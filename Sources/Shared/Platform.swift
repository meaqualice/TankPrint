import CoreGraphics
import Foundation
import ImageIO
import zlib
import PDFKit

#if canImport(AppKit)
  import AppKit
#elseif canImport(UIKit)
  import CoreText
  import UIKit
#endif

enum Platform {
  // PDFPage's document reference does not keep its owner alive. Keep the
  // complete PDFDocument through both drawing and platform image encoding.
  // Callers can do this work off the UI actor without sending PDFKit objects.
  static func pdfThumbnailData(_ data: Data, page index: Int = 0,
    size: CGSize, box: PDFDisplayBox = .mediaBox) -> Data? {
    guard let document = PDFDocument(data: data), let page = document.page(at: index) else { return nil }
    defer { withExtendedLifetime(document) {} }
    let image = page.thumbnail(of: size, for: box)
    #if canImport(AppKit)
      return image.tiffRepresentation
    #elseif canImport(UIKit)
      return image.pngData()
    #else
      return nil
    #endif
  }

  static func imagePDFPage(from data: Data) -> PDFPage? {
    #if canImport(AppKit)
      guard let image = NSImage(data: data) else { return nil }
      return PDFPage(image: image)
    #elseif canImport(UIKit)
      guard let image = UIImage(data: data) else { return nil }
      return PDFPage(image: image)
    #else
      return nil
    #endif
  }

  static func availableDiskCapacity(at directory: URL) throws -> Int? {
    #if os(macOS)
      return try directory.resourceValues(forKeys: [.volumeAvailableCapacityKey])
        .volumeAvailableCapacity
    #else
      guard
        let bytes = try directory.resourceValues(forKeys: [
          .volumeAvailableCapacityForImportantUsageKey
        ]).volumeAvailableCapacityForImportantUsage
      else { return nil }
      return Int(clamping: bytes)
    #endif
  }

  static func withMonospacedText(
    in context: CGContext,
    _ draw: (_ drawText: (String, CGFloat, CGFloat, CGFloat) -> Void) -> Void
  ) {
    #if canImport(AppKit)
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
      defer { NSGraphicsContext.restoreGraphicsState() }
      draw { string, x, y, size in
        (string as NSString).draw(
          at: NSPoint(x: x, y: y),
          withAttributes: [
            .font: NSFont.monospacedSystemFont(ofSize: size, weight: .medium),
            .foregroundColor: NSColor.black,
          ])
      }
    #elseif canImport(UIKit)
      draw { string, x, y, size in
        let font = UIFont.monospacedSystemFont(ofSize: size, weight: .medium)
        let attributed = NSAttributedString(
          string: string,
          attributes: [
            .font: font,
            .foregroundColor: UIColor.black,
          ])
        let line = CTLineCreateWithAttributedString(attributed)
        context.saveGState()
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: x, y: y - font.descender)
        CTLineDraw(line, context)
        context.restoreGState()
      }
    #endif
  }
}


// Avoid retaining a decoded 24 MP bitmap in PDFPage(image:) when the source
// is an app-owned immutable JPEG. A file-backed DCT page retains full pixels.
extension Platform {
  static func privateJPEGDocument(url: URL, data: Data, checkCancellation: () throws -> Void,
    requireCapacity: (URL, Int) throws -> Void) throws -> PDFDocument? {
    guard data.count >= 4, data[0] == 0xff, data[1] == 0xd8,
      let jpeg = try PrintableJPEG(data, checkCancellation: checkCancellation)
    else { return nil }
    let folder = url.deletingLastPathComponent()
    let converted = folder.appendingPathComponent(".image-\(UUID().uuidString).pdf")
    do {
      let (bytes, overflow) = data.count.addingReportingOverflow(8192 + (jpeg.icc?.count ?? 0))
      guard !overflow else { throw Problem(tr("Print data is too large to estimate safely.")) }
      try checkCancellation()
      try requireCapacity(folder, bytes)
      try jpeg.write(to: converted, data: data, checkCancellation: checkCancellation)
      try checkCancellation()
      try requireCapacity(folder, 0)
      guard let pdf = PDFDocument(url: converted), pdf.pageCount == 1 else {
        try FileManager.default.removeItem(at: converted)
        return nil
      }
      return pdf
    } catch {
      try? FileManager.default.removeItem(at: converted)
      throw error
    }
  }
}

private struct PrintableJPEG {
  let width, height, orientation, components, transform: Int
  let ranges: [Range<Int>]
  let icc: Data?

  // Retain just the coding markers and entropy stream. EXIF, GPS, XMP, IPTC,
  // thumbnails, comments and all other APPn/COM segments never enter the PDF.
  // Preserve a validated ICC profile separately for faithful color.
  init?(_ data: Data, checkCancellation: () throws -> Void) throws {
    guard
      let source = CGImageSourceCreateWithData(
        data as CFData,
        [
          kCGImageSourceShouldCache: false
        ] as CFDictionary),
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? Int,
      let height = properties[kCGImagePropertyPixelHeight] as? Int,
      let depth = properties[kCGImagePropertyDepth] as? Int, depth == 8,
      (1...14400).contains(width), (1...14400).contains(height),
      let model = properties[kCGImagePropertyColorModel] as? String,
      model == "RGB" || model == "Gray"
    else { return nil }
    let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
    guard (1...8).contains(orientation) else { return nil }
    let components = model == "RGB" ? 3 : 1
    var ranges = [0..<2], start = 2, ended = false, frame = false, scan = false
    var jfif = false, adobe: Int?, identifiers = [UInt8]()
    var iccParts = [Int: Data](), iccCount: Int?
    func keep(_ range: Range<Int>) {
      if let last = ranges.last, last.upperBound == range.lowerBound {
        ranges[ranges.count - 1] = last.lowerBound..<range.upperBound
      } else {
        ranges.append(range)
      }
    }
    func word(_ at: Int) -> Int { Int(data[at]) * 256 + Int(data[at + 1]) }
    while start < data.count {
      try checkCancellation()
      guard data[start] == 0xff else { return nil }
      var marker = start + 1
      while marker < data.count && data[marker] == 0xff { marker += 1 }
      guard marker < data.count else { return nil }
      let code = data[marker]
      if code == 0xd9 {
        keep(start..<(marker + 1)); ended = true; break
      }
      guard marker + 2 < data.count else { return nil }
      let length = word(marker + 1), body = marker + 3, end = marker + 1 + length
      guard length >= 2, end <= data.count else { return nil }
      switch code {
      case 0xe0:
        if end - body >= 14, data[body..<(body + 5)] == Data([74, 70, 73, 70, 0]) { jfif = true }
      case 0xee:
        if end - body == 12, data[body..<(body + 5)] == Data("Adobe".utf8) {
          adobe = Int(data[end - 1])
        }
      case 0xe2:
        if end - body >= 14, data[body..<(body + 12)] == Data("ICC_PROFILE\0".utf8) {
          let index = Int(data[body + 12]), count = Int(data[body + 13])
          guard index > 0, index <= count, iccCount == nil || iccCount == count,
            iccParts[index] == nil
          else { return nil }
          iccCount = count
          iccParts[index] = data[(body + 14)..<end]
        }
      case 0xe1...0xef, 0xfe:
        break
      case 0xc0, 0xc2:
        guard !frame, end - body == 6 + 3 * components, data[body] == 8,
          word(body + 1) == height, word(body + 3) == width,
          data[body + 5] == components
        else { return nil }
        identifiers = (0..<components).map { data[body + 6 + $0 * 3] }
        frame = true
        keep(start..<end)
      case 0xdb, 0xc4, 0xdd:
        keep(start..<end)
      case 0xda:
        guard frame else { return nil }
        scan = true
        // Preserve all entropy data, including stuffed FFs and restarts;
        // continue parsing real markers in subsequent progressive scans.
        var position = end
        while position < data.count {
          try checkCancellation()
          guard let ff = data[position...].firstIndex(of: 0xff) else { return nil }
          var next = ff + 1
          while next < data.count && data[next] == 0xff { next += 1 }
          guard next < data.count else { return nil }
          let value = data[next]
          if value == 0 || (0xd0...0xd7).contains(value) {
            position = next + 1
          } else {
            position = ff
            break
          }
        }
        guard position < data.count else { return nil }
        keep(start..<position)
        start = position
        continue
      default:
        return nil
      }
      start = end
    }
    guard ended, frame, scan else { return nil }
    let transform: Int
    if components == 1 {
      transform = 0
    } else if let adobe {
      guard adobe == 0 || adobe == 1 else { return nil }; transform = adobe
    } else if jfif || identifiers == [1, 2, 3] {
      transform = 1
    } else if identifiers == [82, 71, 66] {
      transform = 0
    } else {
      return nil
    }

    var profile: Data?
    if let count = iccCount {
      guard iccParts.count == count else { return nil }
      let value = (1...count).reduce(into: Data()) { $0.append(iccParts[$1]!) }
      guard let color = CGColorSpace(iccData: value as CFData),
        color.numberOfComponents == components
      else { return nil }
      profile = value
    } else {
      // EXIF can indicate a color space even without an APP2 profile. Ask
      // ImageIO for the same lazy color choice it would use for decoding,
      // but never cache the full raster. Unsupported models fall back.
      let settings =
        [kCGImageSourceShouldCache: false, kCGImageSourceShouldCacheImmediately: false]
        as CFDictionary
      guard let image = CGImageSourceCreateImageAtIndex(source, 0, settings),
        let color = image.colorSpace, color.numberOfComponents == components
      else { return nil }
      profile = color.copyICCData().map { $0 as Data }
    }
    self.width = width; self.height = height
    self.orientation = orientation; self.components = components; self.transform = transform
    self.ranges = ranges; icc = profile
  }

  func write(to url: URL, data: Data, checkCancellation: () throws -> Void) throws {
    guard
      FileManager.default.createFile(
        atPath: url.path, contents: nil,
        attributes: [.posixPermissions: 0o600])
    else { throw CocoaError(.fileWriteUnknown) }
    let file = try FileHandle(forWritingTo: url)
    defer { try? file.close() }
    var offsets = [0], offset = 0
    func emit(_ data: Data) throws {
      try checkCancellation()
      try file.write(contentsOf: data)
      offset += data.count
    }
    func line(_ s: String) throws { try emit(Data(s.utf8)) }
    func object(_ id: Int) throws {
      precondition(offsets.count == id)
      offsets.append(offset)
      try line("\(id) 0 obj\n")
    }
    let w = width, h = height
    let pageW = orientation >= 5 ? h : w, pageH = orientation >= 5 ? w : h
    let matrix = [
      [w, 0, 0, h, 0, 0], [-w, 0, 0, h, w, 0], [-w, 0, 0, -h, w, h], [w, 0, 0, -h, 0, h],
      [0, -w, -h, 0, h, w], [0, -w, h, 0, 0, w], [0, w, h, 0, 0, 0], [0, w, -h, 0, h, 0],
    ][orientation - 1].map(String.init).joined(separator: " ")
    let drawing = "q\n\(matrix) cm\n/Photo Do\nQ\n"
    let color = components == 3 ? "/DeviceRGB" : "/DeviceGray"
    try line("%PDF-1.4\n")
    try object(1); try line("<< /Type /Catalog /Pages 2 0 R >>\nendobj\n")
    try object(2); try line("<< /Type /Pages /Kids [3 0 R] /Count 1 >>\nendobj\n")
    try object(3)
    try line(
      "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 \(pageW) \(pageH)] /Resources << /XObject << /Photo 5 0 R >> >> /Contents 4 0 R >>\nendobj\n"
    )
    try object(4);
    try line("<< /Length \(drawing.utf8.count) >>\nstream\n\(drawing)endstream\nendobj\n")
    try object(5)
    let length = ranges.reduce(0) { $0 + $1.count }
    let colorSpace = icc == nil ? color : "[/ICCBased 6 0 R]"
    try line(
      "<< /Type /XObject /Subtype /Image /Width \(w) /Height \(h) /BitsPerComponent 8 /ColorSpace \(colorSpace) /Filter /DCTDecode /DecodeParms << /ColorTransform \(transform) >> /Length \(length) >>\nstream\n"
    )
    for range in ranges {
      for start in stride(from: range.lowerBound, to: range.upperBound, by: 512 * 1024) {
        try emit(data[start..<min(start + 512 * 1024, range.upperBound)])
      }
    }
    try line("\nendstream\nendobj\n")
    if let icc {
      try object(6);
      try line("<< /N \(components) /Alternate \(color) /Length \(icc.count) >>\nstream\n")
      try emit(icc); try line("\nendstream\nendobj\n")
    }
    let xref = offset
    try line("xref\n0 \(offsets.count)\n0000000000 65535 f \n")
    for index in offsets.dropFirst() { try line(String(format: "%010d 00000 n \n", index)) }
    try line("trailer\n<< /Size \(offsets.count) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n")
    try file.synchronize()
  }
}

// Preserve original SDR PNG samples, alpha, color profile and orientation without retaining a UI bitmap.
extension Platform {
  static func privatePNGDocument(url: URL, checkCancellation: () throws -> Void,
    requireCapacity: (URL, Int) throws -> Void) throws -> PDFDocument? {
    let options = [kCGImageSourceShouldCache: false] as CFDictionary
    guard let source = CGImageSourceCreateWithURL(url as CFURL, options),
      let kind = CGImageSourceGetType(source) as String?,
      kind == "public.png",
      CGImageSourceGetCount(source) == 1,
      let metadata = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
      let width = metadata[kCGImagePropertyPixelWidth] as? Int, width > 0,
      let height = metadata[kCGImagePropertyPixelHeight] as? Int, height > 0,
      (metadata[kCGImagePropertyDepth] as? Int ?? 8) <= 8
    else { return nil }
    let folder = url.deletingLastPathComponent()
    let converted = folder.appendingPathComponent(".image-\(UUID().uuidString).pdf")
    let (pixels, overflow) = width.multipliedReportingOverflow(by: height)
    let (imageBytes, overflow2) = pixels.multipliedReportingOverflow(by: 6)
    guard !overflow, !overflow2 else { return nil }
    do {
      try checkCancellation()
      try requireCapacity(folder, imageBytes)
      let supported = try autoreleasepool { () throws -> Bool in
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, options),
          image.width == width, image.height == height, image.bitsPerComponent <= 8,
          !image.bitmapInfo.contains(.floatComponents), let color = image.colorSpace,
          color.model == .rgb || color.model == .monochrome,
          !CGColorSpaceUsesITUR_2100TF(color), !CGColorSpaceUsesExtendedRange(color)
        else { return false }
        let orientation = metadata[kCGImagePropertyOrientation] as? Int ?? 1
        guard (1...8).contains(orientation) else { return false }
        let w = CGFloat(width), h = CGFloat(height)
        if let alpha = try PNGAlphaStreams(url: url, width: width, height: height,
            color: color, orientation: orientation)
        {
          let (peak, overflow) = pixels.multipliedReportingOverflow(by: 10)
          guard !overflow else { throw Problem(tr("Image is too large.")) }
          try requireCapacity(folder, peak)
          try alpha.write(to: converted, checkCancellation: checkCancellation, requireCapacity: requireCapacity)
          return true
        }
        let swapsAxes = (5...8).contains(orientation)
        var box = CGRect(x: 0, y: 0, width: swapsAxes ? h : w, height: swapsAxes ? w : h)
        guard let sink = CGDataConsumer(url: converted as CFURL),
          let output = CGContext(consumer: sink, mediaBox: &box, nil)
        else { throw Problem(tr("Could not create the print PDF.")) }
        defer { output.closePDF() }
        try checkCancellation()
        output.beginPDFPage(nil)
        switch orientation {
        case 2: output.concatenate(.init(a: -1, b: 0, c: 0, d: 1, tx: w, ty: 0))
        case 3: output.concatenate(.init(a: -1, b: 0, c: 0, d: -1, tx: w, ty: h))
        case 4: output.concatenate(.init(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: h))
        case 5: output.concatenate(.init(a: 0, b: -1, c: -1, d: 0, tx: h, ty: w))
        case 6: output.concatenate(.init(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: w))
        case 7: output.concatenate(.init(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0))
        case 8: output.concatenate(.init(a: 0, b: 1, c: -1, d: 0, tx: h, ty: 0))
        default: break
        }
        output.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        output.endPDFPage()
        try checkCancellation()
        try requireCapacity(folder, 0)
        return true
      }
      guard supported else { return nil }
      try checkCancellation()
      try requireCapacity(folder, 0)
      guard let document = PDFDocument(url: converted), document.pageCount == 1 else {
        throw Problem(tr("Could not create the print PDF."))
      }
      return document
    } catch {
      try? FileManager.default.removeItem(at: converted)
      throw error
    }
  }
}

// PNG RGBA/gray-alpha rows retain their *unassociated* original 8-bit samples.
// A single PDF image and its single SMask avoid seams at arbitrary print
// scales. Only the ordinary noninterlaced formats enter this direct writer;
// exotic PNGs retain the framework path above.
private struct PNGAlphaStreams {
  let input: Data, ranges: [Range<Int>], width: Int, height: Int, components: Int, orientation: Int
  let icc: Data?
  init?(url: URL, width: Int, height: Int, color: CGColorSpace, orientation: Int) throws {
    let data = try Data(contentsOf: url, options: .alwaysMapped)
    guard data.count > 33, data.prefix(8) == Data([137,80,78,71,13,10,26,10]),
      data[24] == 8, data[25] == 4 || data[25] == 6,
      data[26] == 0, data[27] == 0, data[28] == 0 else { return nil }
    let count = data[25] == 6 ? 3 : 1
    guard color.numberOfComponents == count else { return nil }
    var offset = 8, chunks = [Range<Int>](), ended = false
    while offset <= data.count - 12 {
      let size = (0..<4).reduce(0) { $0 * 256 + Int(data[offset+$1]) }
      guard size <= data.count - offset - 12, size <= Int(Int32.max) - 4 else {
        throw CocoaError(.fileReadCorruptFile)
      }
      let kind = data[(offset+4)..<(offset+8)]
      let start = offset+8, end = start+size
      if kind == Data("IDAT".utf8) {
        let expected = (0..<4).reduce(UInt32(0)) { ($0 << 8) | UInt32(data[end+$1]) }
        let actual = data.withUnsafeBytes { raw in
          crc32(0, raw.bindMemory(to: UInt8.self).baseAddress!.advanced(by: offset+4), UInt32(size+4))
        }
        guard UInt32(truncatingIfNeeded: actual) == expected else { throw CocoaError(.fileReadCorruptFile) }
        chunks.append(start..<end)
      } else if kind == Data("IEND".utf8) { ended = true; break }
      offset = end+4
    }
    guard ended, !chunks.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
    input = data; ranges = chunks; self.width = width; self.height = height
    components = count; self.orientation = orientation
    icc = color.copyICCData().map { $0 as Data }
  }

  private final class Deflater {
    private var stream = z_stream()
    private let file: FileHandle
    private var output = [UInt8](repeating: 0, count: 64*1024)
    private(set) var bytes = 0
    init(url: URL) throws {
      guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
      else { throw CocoaError(.fileWriteUnknown) }
      file = try FileHandle(forWritingTo: url)
      guard deflateInit_(&stream, Z_BEST_SPEED, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK
      else { throw CocoaError(.fileWriteUnknown) }
    }
    deinit { deflateEnd(&stream); try? file.close() }
    func append(_ row: inout [UInt8], final: Bool = false) throws {
      try row.withUnsafeMutableBufferPointer { input in
        stream.next_in = input.baseAddress
        stream.avail_in = UInt32(input.count)
        repeat {
          var emitted = 0
          let result = output.withUnsafeMutableBufferPointer { buffer in
            stream.next_out = buffer.baseAddress
            stream.avail_out = UInt32(buffer.count)
            let status = deflate(&stream, final ? Z_FINISH : Z_NO_FLUSH)
            emitted = buffer.count - Int(stream.avail_out)
            return status
          }
          guard result == Z_OK || result == Z_STREAM_END else { throw CocoaError(.fileWriteUnknown) }
          if emitted > 0 {
            try file.write(contentsOf: Data(output.prefix(emitted)))
            bytes += emitted
          }
          if result == Z_STREAM_END { break }
        } while stream.avail_in > 0 || final
      }
    }
    func finish() throws {
      var empty = [UInt8]()
      try append(&empty, final: true)
      try file.synchronize()
      try file.close()
    }
  }

  @inline(__always) private static func paeth(_ a: Int, _ b: Int, _ c: Int) -> UInt8 {
    let p = a + b - c, pa = abs(p - a), pb = abs(p - b), pc = abs(p - c)
    return UInt8(pa <= pb && pa <= pc ? a : pb <= pc ? b : c)
  }

  func write(to destination: URL, checkCancellation: () throws -> Void,
    requireCapacity: (URL, Int) throws -> Void) throws {
    let folder = destination.deletingLastPathComponent()
    let rgbURL = folder.appendingPathComponent(".rgb-\(UUID().uuidString)")
    let maskURL = folder.appendingPathComponent(".alpha-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: rgbURL); try? FileManager.default.removeItem(at: maskURL) }
    let rgb = try Deflater(url: rgbURL), mask = try Deflater(url: maskURL)
    let stride = components + 1, n = width * stride
    guard n < Int(UInt32.max) else { throw CocoaError(.fileReadCorruptFile) }
    var prior = [UInt8](repeating: 0, count: n+1), row = prior
    var colors = [UInt8](repeating: 0, count: width * components)
    var alphas = [UInt8](repeating: 0, count: width)
    var stream = z_stream(), rows = 0, used = 0, ended = false
    guard inflateInit_(&stream, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK
    else { throw CocoaError(.fileReadCorruptFile) }
    defer { inflateEnd(&stream) }
    func decodeRow() throws {
      let mode = row[0]
      guard mode <= 4, rows < height else { throw CocoaError(.fileReadCorruptFile) }
      row.withUnsafeMutableBufferPointer { current in
        prior.withUnsafeBufferPointer { previous in
          let cur = current.baseAddress!, prev = previous.baseAddress!
          // Filter reconstruction operates on exactly one scanline.
          for i in 1...n {
            let left = i > stride ? cur[i-stride] : 0
            let up = prev[i]
            let diagonal = i > stride ? prev[i-stride] : 0
            let predictor: UInt8
            switch mode {
            case 1: predictor = left
            case 2: predictor = up
            case 3: predictor = UInt8((Int(left) + Int(up)) / 2)
            case 4: predictor = Self.paeth(Int(left), Int(up), Int(diagonal))
            default: predictor = 0
            }
            cur[i] = cur[i] &+ predictor
          }
          colors.withUnsafeMutableBufferPointer { c in
            alphas.withUnsafeMutableBufferPointer { a in
              let dst = c.baseAddress!, alpha = a.baseAddress!
              for x in 0..<width {
                let source = 1+x*stride
                for channel in 0..<components { dst[x*components+channel] = cur[source+channel] }
                alpha[x] = cur[source+components]
              }
            }
          }
        }
      }
      try rgb.append(&colors); try mask.append(&alphas)
      swap(&row, &prior); rows += 1; used = 0
      try checkCancellation()
      if rows % 32 == 0 {
        // Reserve the remaining raw bytes and final copy of compressed streams.
        try requireCapacity(folder, (height-rows)*width*stride*2 + rgb.bytes + mask.bytes)
      }
    }
    try input.withUnsafeBytes { raw in
      let base = raw.bindMemory(to: UInt8.self).baseAddress!
      for range in ranges {
        guard !ended || range.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        stream.next_in = UnsafeMutablePointer(mutating: base.advanced(by: range.lowerBound))
        stream.avail_in = UInt32(range.count)
        repeat {
          let previousIn = stream.avail_in
          var produced = 0
          let result = row.withUnsafeMutableBufferPointer { output in
            stream.next_out = output.baseAddress!.advanced(by: used)
            stream.avail_out = UInt32(output.count-used)
            let code = inflate(&stream, Z_NO_FLUSH)
            produced = output.count-used-Int(stream.avail_out)
            return code
          }
          if result == Z_BUF_ERROR && produced == 0 && stream.avail_in == 0 { break }
          guard result == Z_OK || result == Z_STREAM_END else { throw CocoaError(.fileReadCorruptFile) }
          used += produced
          if used == n+1 { try decodeRow() }
          if result == Z_STREAM_END {
            guard stream.avail_in == 0 else { throw CocoaError(.fileReadCorruptFile) }
            ended = true; break
          }
          guard produced > 0 || stream.avail_in < previousIn else { throw CocoaError(.fileReadCorruptFile) }
        } while stream.avail_in > 0 || used == 0
      }
    }
    guard ended, rows == height, used == 0 else { throw CocoaError(.fileReadCorruptFile) }
    try rgb.finish(); try mask.finish()
    try requireCapacity(folder, rgb.bytes + mask.bytes)
    try makePDF(destination, rgb: rgbURL, rgbBytes: rgb.bytes, mask: maskURL, maskBytes: mask.bytes,
      checkCancellation: checkCancellation)
  }

  private func makePDF(_ url: URL, rgb: URL, rgbBytes: Int, mask: URL, maskBytes: Int,
    checkCancellation: () throws -> Void) throws {
    guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
    else { throw CocoaError(.fileWriteUnknown) }
    let file = try FileHandle(forWritingTo: url)
    defer { try? file.close() }
    var offsets = [0], offset = 0
    func put(_ data: Data) throws { try checkCancellation(); try file.write(contentsOf: data); offset += data.count }
    func line(_ text: String) throws { try put(Data(text.utf8)) }
    func begin(_ number: Int) throws { precondition(offsets.count == number); offsets.append(offset); try line("\(number) 0 obj\n") }
    func copy(_ source: URL) throws {
      let input = try FileHandle(forReadingFrom: source)
      defer { try? input.close() }
      while true {
        let count = try autoreleasepool {
          let bytes = try input.read(upToCount: 512*1024) ?? Data()
          try put(bytes); return bytes.count
        }
        if count == 0 { return }
      }
    }
    let w = width, h = height, pageW = orientation >= 5 ? h : w, pageH = orientation >= 5 ? w : h
    let matrix = [[w,0,0,h,0,0],[-w,0,0,h,w,0],[-w,0,0,-h,w,h],[w,0,0,-h,0,h],
      [0,-w,-h,0,h,w],[0,-w,h,0,0,w],[0,w,h,0,0,0],[0,w,-h,0,h,0]][orientation-1]
      .map(String.init).joined(separator: " ")
    let drawing = "q\n\(matrix) cm\n/Im0 Do\nQ\n"
    let color = components == 3 ? "/DeviceRGB" : "/DeviceGray"
    let space = icc == nil ? color : "[/ICCBased 7 0 R]"
    try line("%PDF-1.4\n")
    try begin(1); try line("<< /Type /Catalog /Pages 2 0 R >>\nendobj\n")
    try begin(2); try line("<< /Type /Pages /Count 1 /Kids [3 0 R] >>\nendobj\n")
    try begin(3); try line("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 \(pageW) \(pageH)] /Resources << /XObject << /Im0 5 0 R >> >> /Contents 4 0 R >>\nendobj\n")
    try begin(4); try line("<< /Length \(drawing.utf8.count) >>\nstream\n\(drawing)endstream\nendobj\n")
    try begin(5); try line("<< /Type /XObject /Subtype /Image /Width \(w) /Height \(h) /BitsPerComponent 8 /ColorSpace \(space) /Filter /FlateDecode /SMask 6 0 R /Length \(rgbBytes) >>\nstream\n")
    try copy(rgb); try line("\nendstream\nendobj\n")
    try begin(6); try line("<< /Type /XObject /Subtype /Image /Width \(w) /Height \(h) /BitsPerComponent 8 /ColorSpace /DeviceGray /Filter /FlateDecode /Length \(maskBytes) >>\nstream\n")
    try copy(mask); try line("\nendstream\nendobj\n")
    if let icc {
      try begin(7); try line("<< /N \(components) /Alternate \(color) /Length \(icc.count) >>\nstream\n")
      try put(icc); try line("\nendstream\nendobj\n")
    }
    let xref = offset
    try line("xref\n0 \(offsets.count)\n0000000000 65535 f \n")
    for position in offsets.dropFirst() { try line(String(format: "%010d 00000 n \n", position)) }
    try line("trailer\n<< /Size \(offsets.count) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n")
    try file.synchronize()
  }
}
