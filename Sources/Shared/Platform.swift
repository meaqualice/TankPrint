import CoreGraphics
import Foundation
import ImageIO
import PDFKit

#if canImport(AppKit)
  import AppKit
#elseif canImport(UIKit)
  import CoreText
  import UIKit
#endif

enum Platform {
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
        // A large alpha plane can make Quartz retain separate RGB and mask
        // buffers while encoding. Bound the PDF resources to original-pixel
        // strips, with no resampling, and check cancellation between strips.
        let alpha = image.alphaInfo == .premultipliedLast || image.alphaInfo == .premultipliedFirst
          || image.alphaInfo == .last || image.alphaInfo == .first
        if alpha && pixels > 8_000_000 {
          let rows = max(1, min(512, 3_000_000 / width))
          for start in stride(from: 0, to: height, by: rows) {
            try checkCancellation()
            try autoreleasepool {
              let count = min(rows, height - start)
              guard let strip = image.cropping(to: CGRect(x: 0, y: start, width: width, height: count))
              else { throw Problem(tr("Could not create the print PDF.")) }
              output.draw(strip, in: CGRect(x: 0, y: height - start - count, width: width, height: count))
            }
            try requireCapacity(folder, (height - min(height, start + rows)) * width * 6)
          }
        } else {
          output.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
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
