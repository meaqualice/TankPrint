import CoreGraphics
import Darwin
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import zlib

enum PNGResources {
  private static let width = 6000, height = 4000

  private static func makeImage(width: Int, height: Int, alpha: Bool, p3: Bool) throws -> CGImage {
    let color = p3 ? CGColorSpace(name: CGColorSpace.displayP3)! : CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
      bytesPerRow: width * 4, space: color,
      bitmapInfo: (alpha ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue)
    else { throw Problem("image canvas") }
    let left = CGFloat(width) / 2, low = CGFloat(height) / 2
    let quadrants: [(CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat)] = [
      (0,0,0.9,0.1,0.05,alpha ? 0.0 : 1),
      (left,0,0.1,0.9,0.2,alpha ? 0.45 : 1),
      (0,low,0.1,0.2,0.95,1), (left,low,0.95,0.65,0.1,1)
    ]
    for (x,y,r,g,b,a) in quadrants {
      let fill = CGColor(colorSpace: color, components: [r,g,b,a])!
      ctx.setFillColor(fill)
      ctx.fill(CGRect(x: x, y: y, width: left, height: low))
    }
    guard let image = ctx.makeImage() else { throw Problem("fixture image") }
    return image
  }

  private static func write(_ image: CGImage, to url: URL, kind: UTType, orientation: Int = 1) throws {
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, kind.identifier as CFString, 1, nil)
    else { throw Problem("fixture encoder") }
    CGImageDestinationAddImage(destination, image, [
      kCGImagePropertyOrientation: orientation,
      kCGImageDestinationLossyCompressionQuality: 1,
    ] as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { throw Problem("fixture writing") }
  }

  static func fixtures(at directory: URL) throws {
    for (name, kind, alpha) in [("24MP.png", UTType.png, false),
      ("24MP-alpha.png", UTType.png, true)] {
      try autoreleasepool {
        let image = try makeImage(width: width, height: height, alpha: alpha, p3: alpha)
        try write(image, to: directory.appendingPathComponent(name), kind: kind)
      }
    }
  }

  private static func rendered(width: Int, height: Int, draw: (CGContext) -> Void) throws -> [UInt8] {
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    try pixels.withUnsafeMutableBytes { buffer in
      guard let ctx = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
        bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.displayP3)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { throw Problem("pixel oracle") }
      ctx.interpolationQuality = .none
      draw(ctx)
    }
    return pixels
  }

  // Locate the actual PDF image resource. The original pixel dimensions,
  // lossless image filter, alpha soft mask and ICCBased stream must survive.
  private static func imageResource(of page: CGPDFPage, width: Int, height: Int, alpha: Bool) throws {
    var resources: CGPDFDictionaryRef?, objects: CGPDFDictionaryRef?
    guard let dictionary = page.dictionary, CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources),
      let resources, CGPDFDictionaryGetDictionary(resources, "XObject", &objects), let objects
    else { throw Problem("missing image XObject") }
    var passed = false
    CGPDFDictionaryApplyBlock(objects, { _, object, _ in
      var source: CGPDFStreamRef?
      guard CGPDFObjectGetValue(object, .stream, &source), let source,
        let image = CGPDFStreamGetDictionary(source) else { return true }
      var subtype: UnsafePointer<CChar>?, w = 0, h = 0, bits = 0
      guard CGPDFDictionaryGetName(image, "Subtype", &subtype), let subtype, String(cString: subtype) == "Image",
        CGPDFDictionaryGetInteger(image, "Width", &w), w == width,
        CGPDFDictionaryGetInteger(image, "Height", &h), h == height,
        CGPDFDictionaryGetInteger(image, "BitsPerComponent", &bits), bits == 8
      else { return true }
      var filter: UnsafePointer<CChar>?
      guard CGPDFDictionaryGetName(image, "Filter", &filter), let filter,
        String(cString: filter) == "FlateDecode" else { return true }
      // Display P3 colors must remain color-managed (not DeviceRGB).
      var space: CGPDFArrayRef?, kind: UnsafePointer<CChar>?, profile: CGPDFStreamRef?
      var colorOK = false
      var profileFormat = CGPDFDataFormat.raw
      if CGPDFDictionaryGetArray(image, "ColorSpace", &space), let space,
        CGPDFArrayGetName(space, 0, &kind), let kind, String(cString: kind) == "ICCBased",
        CGPDFArrayGetStream(space, 1, &profile), let profile,
        let profileData = CGPDFStreamCopyData(profile, &profileFormat),
        CGColorSpace(iccData: profileData) != nil { colorOK = true }
      var mask: CGPDFStreamRef?
      let alphaOK = !alpha || CGPDFDictionaryGetStream(image, "SMask", &mask)
      if colorOK && alphaOK { passed = true; return false }
      return true
    }, nil)
    guard passed else { throw Problem("lossless full-size ICC image/alpha stream missing") }
  }

  // Exercise every PNG row filter and awkward IDAT boundaries, checking
  // decoded PDF color/alpha streams byte-for-byte (including alpha=0 samples
  // that a rendered-pixel oracle cannot see).
  private static func exactSamples(at directory: URL, components: Int) throws {
    let w = 7, h = 5, pixelStride = components+1, n = w*pixelStride
    var filtered = [UInt8](), expectedColor = [UInt8](), expectedAlpha = [UInt8]()
    var previous = [UInt8](repeating: 0, count: n)
    for y in 0..<h {
      let row = (0..<n).map { index in UInt8(truncatingIfNeeded: index*71 + y*43) }
      filtered.append(UInt8(y))
      for i in 0..<n {
        let a = i >= pixelStride ? Int(row[i-pixelStride]) : 0
        let b = Int(previous[i]), c = i >= pixelStride ? Int(previous[i-pixelStride]) : 0
        let pa = abs(b-c), pb = abs(a-c), pc = abs(a+b-2*c)
        let paeth: Int = pa <= pb && pa <= pc ? a : (pb <= pc ? b : c)
        let predictors: [Int] = [0, a, b, (a+b)/2, paeth]
        let prediction = predictors[y]
        filtered.append(row[i] &- UInt8(prediction))
      }
      for x in 0..<w {
        expectedColor += Array(row[(x*pixelStride)..<(x*pixelStride+components)])
        expectedAlpha.append(row[x*pixelStride+components])
      }
      previous = row
    }
    var compressed = [UInt8](repeating: 0, count: Int(compressBound(UInt(filtered.count))))
    var length = UInt(compressed.count)
    let rc = compressed.withUnsafeMutableBufferPointer { dst in
      filtered.withUnsafeBufferPointer { src in
        compress2(dst.baseAddress, &length, src.baseAddress, UInt(src.count), Z_BEST_SPEED)
      }
    }
    precondition(rc == Z_OK)
    compressed = Array(compressed.prefix(Int(length)))
    func be(_ n: UInt32) -> Data { Data([UInt8(n >> 24), UInt8(truncatingIfNeeded: n >> 16),
      UInt8(truncatingIfNeeded: n >> 8), UInt8(truncatingIfNeeded: n)]) }
    func chunk(_ kind: String, _ value: Data) -> Data {
      let body = Data(kind.utf8) + value
      let crc = body.withUnsafeBytes { raw in crc32(0, raw.bindMemory(to: UInt8.self).baseAddress!, UInt32(raw.count)) }
      return be(UInt32(value.count)) + body + be(UInt32(crc))
    }
    var header = be(UInt32(w))
    header.append(be(UInt32(h)))
    let colorType: UInt8 = components == 3 ? 6 : 4
    header.append(contentsOf: [8, colorType, 0, 0, 0])
    var data = Data([137,80,78,71,13,10,26,10])
    data.append(chunk("IHDR", header))
    data.append(chunk("IDAT", Data(compressed.prefix(1))))
    data.append(chunk("IDAT", Data(compressed[1..<3])))
    data.append(chunk("IDAT", Data(compressed.dropFirst(3))))
    data.append(chunk("IEND", Data()))
    let url = directory.appendingPathComponent("exact-\(components).png")
    try data.write(to: url)
    let source = try DocumentImporter.importFile(url, named: url.lastPathComponent)
    defer { DocumentImporter.removeLocalCopy(for: source) }
    let folder = source.originalURL!.deletingLastPathComponent()
    guard let backing = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
      .first(where: { $0.lastPathComponent.hasPrefix(".image-") }),
      let pdf = CGPDFDocument(backing as CFURL), let page = pdf.page(at: 1), let dict = page.dictionary
    else { throw Problem("exact sample backing") }
    var resources: CGPDFDictionaryRef?, objects: CGPDFDictionaryRef?, image: CGPDFStreamRef?, mask: CGPDFStreamRef?
    guard CGPDFDictionaryGetDictionary(dict, "Resources", &resources), let resources,
      CGPDFDictionaryGetDictionary(resources, "XObject", &objects), let objects,
      CGPDFDictionaryGetStream(objects, "Im0", &image), let image, let entries = CGPDFStreamGetDictionary(image),
      CGPDFDictionaryGetStream(entries, "SMask", &mask), let mask else { throw Problem("exact image/mask streams") }
    var format = CGPDFDataFormat.raw
    guard let samples = CGPDFStreamCopyData(image, &format) as Data?, format == .raw,
      let alpha = CGPDFStreamCopyData(mask, &format) as Data?, format == .raw,
      samples == Data(expectedColor), alpha == Data(expectedAlpha)
    else { throw Problem("8-bit PNG original samples differ for \(components) components") }
  }

  // Check each RGBA component explicitly. Keep this expression simple enough
  // for the slow Intel Swift frontend as well as Apple Silicon.
  private static func pixelMatches(
    _ actual: [UInt8], _ expected: [UInt8], at base: Int, tolerance: Int
  ) -> Bool {
    for channel: Int in 0..<4 {
      let observed: Int = Int(actual[base + channel])
      let reference: Int = Int(expected[base + channel])
      if abs(observed - reference) > tolerance { return false }
    }
    return true
  }

  static func imageChecks(at directory: URL) throws {
    try exactSamples(at: directory, components: 3)
    try exactSamples(at: directory, components: 1)
    let image = try makeImage(width: 40, height: 24, alpha: true, p3: true)
    for orientation in 1...8 {
      let url = directory.appendingPathComponent("orientation-\(orientation).png")
      try write(image, to: url, kind: .png, orientation: orientation)
      guard let original = CGImageSourceCreateWithURL(url as CFURL, nil),
        let properties = CGImageSourceCopyPropertiesAtIndex(original, 0, nil) as? [CFString: Any],
        (properties[kCGImagePropertyOrientation] as? Int ?? 1) == orientation,
        let expected = CGImageSourceCreateThumbnailAtIndex(original, 0, [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceThumbnailMaxPixelSize: 40,
        ] as CFDictionary)
      else { throw Problem("fixture does not encode orientation \(orientation)") }
      let imported = try DocumentImporter.importFile(url, named: url.lastPathComponent)
      defer { DocumentImporter.removeLocalCopy(for: imported) }
      let folder = imported.originalURL!.deletingLastPathComponent()
      guard let derived = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        .first(where: { $0.lastPathComponent.hasPrefix(".image-") }),
        let pdf = CGPDFDocument(derived as CFURL), let page = pdf.page(at: 1)
      else { throw Problem("private PDF missing; PNG unexpectedly fell back") }
      let w = expected.width, h = expected.height
      precondition(page.getBoxRect(.mediaBox).size == CGSize(width: w, height: h))
      try imageResource(of: page, width: image.width, height: image.height, alpha: true)
      let actual = try rendered(width: w, height: h) { $0.drawPDFPage(page) }
      let wanted = try rendered(width: w, height: h) {
        $0.draw(expected, in: CGRect(x: 0, y: 0, width: w, height: h))
      }
      // Sample away from quadrant edges. The fully transparent, semi-transparent,
      // P3 colored corners and all eight orientation/mirror cases must agree.
      for y in [h/4, h*3/4] { for x in [w/4, w*3/4] {
        let idx = (y*w+x)*4
        guard pixelMatches(actual, wanted, at: idx, tolerance: 4)
        else { throw Problem("orientation/color/alpha mismatch \(orientation) at \(x),\(y): \(actual[idx..<idx+4]) vs \(wanted[idx..<idx+4])") }
      }}
    }
    // Space exhaustion is admissible before the original is copied; the
    // significant extra space for expanding a compressed PNG must also be
    // reserved before opening Quartz' sink, with no published partial copy.
    let input = directory.appendingPathComponent("24MP.png")
    let compressed = try PrintSpace.size(input)
    let before = (try? FileManager.default.contentsOfDirectory(atPath: DocumentImporter.importsDirectory.path)) ?? []
    do {
      _ = try DocumentImporter.importFile(input, named: "limited.png",
        space: PrintSpace(available: { _ in compressed + PrintBudget.reserve + 1 }))
      throw Problem("PNG image budget bypass")
    } catch PrintSpaceError.low {}
    let after = (try? FileManager.default.contentsOfDirectory(atPath: DocumentImporter.importsDirectory.path)) ?? []
    precondition(Set(before) == Set(after))

    // Cancel during alpha row extraction. Neither the temporary color/mask
    // streams nor a partly constructed output may remain visible.
    var checks = 0
    let small = directory.appendingPathComponent("orientation-1.png")
    let prior = try FileManager.default.contentsOfDirectory(atPath: directory.path)
    do {
      _ = try Platform.privatePNGDocument(url: small, checkCancellation: {
        checks += 1
        if checks == 3 { throw CancellationError() }
      }, requireCapacity: { _, _ in })
      throw Problem("late PNG cancellation bypass")
    } catch is CancellationError {}
    let remaining = try FileManager.default.contentsOfDirectory(atPath: directory.path)
    precondition(checks == 3 && Set(prior) == Set(remaining))
    print("PASS PNG 8 orientations, full pixel dimensions, lossless ICCBased/alpha XObject, five filters and exact samples, budget and canceled-file cleanup")
  }

  static func stress(_ which: String, at directory: URL) throws {
    let name = which == "heic" ? "24MP.heic" : which == "png-alpha" ? "24MP-alpha.png" : "24MP.png"
    let url = directory.appendingPathComponent(name)
    guard let original = CGImageSourceCreateWithURL(url as CFURL, nil),
      let properties = CGImageSourceCopyPropertiesAtIndex(original, 0, nil) as? [CFString: Any],
      properties[kCGImagePropertyPixelWidth] as? Int == width,
      properties[kCGImagePropertyPixelHeight] as? Int == height
    else { throw Problem("resource fixture is not 24 MP") }
    func report(_ step: String) {
      var usage = rusage()
      if getrusage(RUSAGE_SELF, &usage) == 0 {
        print(String(format: "%@ %@: %.1f MiB peak", which, step, Double(usage.ru_maxrss)/1_048_576))
        fflush(stdout)
      }
    }
    report("begin")
    let source = try DocumentImporter.importFile(url, named: name)
    report("import")
    defer { DocumentImporter.removeLocalCopy(for: source) }
    if which == "png-alpha" {
      let folder = source.originalURL!.deletingLastPathComponent()
      guard let backing = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        .first(where: { $0.lastPathComponent.hasPrefix(".image-") }),
        let pdf = CGPDFDocument(backing as CFURL), let page = pdf.page(at: 1)
      else { throw Problem("streamed alpha PNG backing missing") }
      try imageResource(of: page, width: width, height: height, alpha: true)
    }
    try source.verifyOriginal()
    report("verify")
    precondition(source.pageCount == 1)
    let files = try PrintFiles()
    defer { withExtendedLifetime(files) {} }
    try Renderer.write([source], [Face(0, [0])], Options(color: 0), to: files.front)
    report("render")
    let packet = try AirPrintPacket(source: files.front,
      request: Submission(queue: "fixture", options: Options(), copies: 3), owner: files)
    report("packet")
    guard packet.pages == 3, let pdf = CGPDFDocument(packet.url as CFURL), pdf.numberOfPages == 3
    else { throw Problem("photo packet") }
    // Check all three physical streams' visible content, including the transparent
    // corner against renderer's white paper, not only their page count.
    var reference: [UInt8]?
    let box = CGRect(x: 0, y: 0, width: 96, height: 96)
    let tiny = try makeImage(width: 60, height: 40, alpha: which == "png-alpha", p3: which == "png-alpha")
    let tinyFiles = try PrintFiles()
    defer { withExtendedLifetime(tinyFiles) {} }
    let tinyURL = tinyFiles.folder.appendingPathComponent("tiny.png")
    try write(tiny, to: tinyURL, kind: .png)
    let tinySource = try DocumentImporter.importFile(tinyURL, named: "reference.png")
    defer { DocumentImporter.removeLocalCopy(for: tinySource) }
    let referencePDF = try Renderer.pdf([tinySource], [Face(0, [0])], Options(color: 0))
    guard let referenceDoc = CGPDFDocument(CGDataProvider(data: referencePDF as CFData)!),
      let referencePage = referenceDoc.page(at: 1) else { throw Problem("tiny reference PDF") }
    let slot = Options(color: 0).slots[0]
    let scale = min(slot.width / CGFloat(width), slot.height / CGFloat(height))
    let fitted = CGRect(x: slot.midX - CGFloat(width)*scale/2, y: slot.midY - CGFloat(height)*scale/2,
      width: CGFloat(width)*scale, height: CGFloat(height)*scale)
    for i in 1...3 {
      guard let page = pdf.page(at: i) else { throw Problem("missing copy \(i)") }
      let pixels = try rendered(width: 96, height: 96) { ctx in
        ctx.concatenate(page.getDrawingTransform(.mediaBox, rect: box, rotate: 0, preserveAspectRatio: true))
        ctx.drawPDFPage(page)
      }
      if let reference { precondition(reference == pixels) } else { reference = pixels }
      var nonwhite = 0
      for base in stride(from: 0, to: pixels.count, by: 4) {
        if pixels[base + 3] > 240 {
          let hasInk = pixels[base] < 180 || pixels[base + 1] < 180 || pixels[base + 2] < 180
          if hasInk { nonwhite += 1 }
        }
      }
      guard nonwhite > 500 else { throw Problem("missing photo ink") }
      // An identical blank/wrong copy would pass the equality check above.
      // Compare against the tiny *independently generated* color oracle at
      // every inner pixel row. This samples across band seams, not just four
      // corners, and catches a vertically flipped/omitted/misordered strip.
      let transform = page.getDrawingTransform(.mediaBox, rect: box, rotate: 0, preserveAspectRatio: true)
      let imageBounds = fitted.applying(transform)
      // Use the same PDF paper compositor for the non-banded small image.
      // Comparing directly to a bitmap would use a different blend space.
      let oracle = try rendered(width: 96, height: 96) { ctx in
        ctx.concatenate(referencePage.getDrawingTransform(.mediaBox, rect: box, rotate: 0, preserveAspectRatio: true))
        ctx.drawPDFPage(referencePage)
      }
      let tolerance: Int = which == "heic" ? 13 : 6
      for y in 0..<96 {
        let center = CGFloat(96 - y) - 0.5
        guard center > imageBounds.minY + 2, center < imageBounds.maxY - 2,
          abs(center - imageBounds.midY) > 2 else { continue }
        let fractions: [CGFloat] = [0.25, 0.75]
        for fraction in fractions {
          let x: Int = Int(imageBounds.minX + imageBounds.width * fraction)
          let base: Int = (y * 96 + x) * 4
          guard pixelMatches(pixels, oracle, at: base, tolerance: tolerance)
          else {
            throw Problem("copy \(i) \(which) reference color/band at \(x),\(y): \(pixels[base..<base+4]) vs \(oracle[base..<base+4])")
          }
        }
      }
    }
    var usage = rusage()
    guard getrusage(RUSAGE_SELF, &usage) == 0 else { throw Problem("getrusage") }
    let mib = Double(usage.ru_maxrss) / 1_048_576
    let cap = 256.0
    guard mib > 0, mib <= cap else { throw Problem("\(which) peak RSS \(mib) MiB > \(cap)") }
    #if targetEnvironment(simulator)
      let platform = "iPad simulator"
    #else
      let platform = "macOS host"
    #endif
    print(String(format: "PASS %@ 24 MP %@ import, copy pixels and three faces: %.1f MiB peak RSS (budget 256 MiB)", platform, which.uppercased(), mib))
  }
}
