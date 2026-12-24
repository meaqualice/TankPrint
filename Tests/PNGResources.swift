import CoreGraphics
import Darwin
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

enum PNGResources {
  private static let width = 6000, height = 4000

  private static func makeImage(width: Int, height: Int, alpha: Bool, p3: Bool) throws -> CGImage {
    let color = p3 ? CGColorSpace(name: CGColorSpace.displayP3)! : CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
      bytesPerRow: width * 4, space: color,
      bitmapInfo: (alpha ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue)
    else { throw Problem("image canvas") }
    let left = CGFloat(width) / 2, low = CGFloat(height) / 2
    for (x,y,r,g,b,a) in [(0,0,0.9,0.1,0.05,alpha ? 0.0 : 1),
      (left,0,0.1,0.9,0.2,alpha ? 0.45 : 1),
      (0,low,0.1,0.2,0.95,1), (left,low,0.95,0.65,0.1,1)] {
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

  static func imageChecks(at directory: URL) throws {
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
        guard zip(actual[idx..<idx+4], wanted[idx..<idx+4]).allSatisfy({ abs(Int($0)-Int($1)) <= 4 })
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

    // Native CGContext draw is synchronous. A drop/Task canceled while it is
    // completing must not publish the file, including a late completed page.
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
    print("PASS PNG 8 orientations, full pixel dimensions, lossless ICCBased/alpha XObject, budget and canceled-file cleanup")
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
    for i in 1...3 {
      guard let page = pdf.page(at: i) else { throw Problem("missing copy \(i)") }
      let pixels = try rendered(width: 96, height: 96) { ctx in
        ctx.concatenate(page.getDrawingTransform(.mediaBox, rect: box, rotate: 0, preserveAspectRatio: true))
        ctx.drawPDFPage(page)
      }
      if let reference { precondition(reference == pixels) } else { reference = pixels }
      let nonwhite = stride(from: 0, to: pixels.count, by: 4).filter { base in
        pixels[base+3] > 240 && (0...2).contains { pixels[base+$0] < 180 }
      }.count
      guard nonwhite > 500 else { throw Problem("missing photo ink") }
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
