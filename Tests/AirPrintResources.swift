import CoreGraphics
import Darwin
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

// Only synthetic inputs, private files and the packet builder. This suite
// never instantiates a printer or presents a print sheet.
enum AirPrintResources {
  private final class Probe: @unchecked Sendable {
    private let lock = NSLock()
    private var folders: [URL] = []
    private var free: Int = .max
    func set(_ value: Int) { lock.withLock { self.free = value } }
    var space: PrintSpace { PrintSpace(available: { _ in self.lock.withLock { self.free } }) }
    func make() throws -> PrintFiles {
      let files = try PrintFiles()
      lock.withLock { folders.append(files.folder) }
      return files
    }
    var clean: Bool { lock.withLock { !folders.isEmpty && folders.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) } } }
  }

  static func failures(panel snapshot: ReviewSnapshot) async throws {
    let files = try PrintFiles()
    defer { withExtendedLifetime(files) {} }
    try Renderer.write(snapshot.docs, snapshot.plan.first, snapshot.plan.options, to: files.front)
    let job = snapshot.inputs.job, n = snapshot.plan.first.count
    precondition(job.deviceCopies > 1)
    let size = try PrintSpace.size(files.front)
    let expected = try AirPrintPacket.outputBudget(bytes: size, count: n, copies: job.deviceCopies)
    precondition(expected == (size + n * PrintBudget.pageRecord) * job.deviceCopies)
    do { _ = try AirPrintPacket.outputBudget(bytes: .max, count: 2, copies: 2); preconditionFailure("overflow") }
    catch PrintSpaceError.overflow {}
    let short = Probe()
    short.set(expected + PrintBudget.reserve - 1)
    do {
      _ = try AirPrintPacket(source: files.front, request: job, space: short.space, makeFiles: short.make,
        didWrite: { _ in preconditionFailure("short budget wrote a face") })
      preconditionFailure("short budget")
    } catch PrintSpaceError.low {}
    precondition(short.clean)

    let peak = Probe()
    let plan = try PrintBudget(snapshot.plan)
    let panelPeak = try PrintBudget.sum(plan.first,
      AirPrintPacket.outputBudget(bytes: plan.first, count: n, copies: job.deviceCopies), PrintBudget.reserve)
    peak.set(panelPeak - 1)
    do { _ = try AirPrintPacket.panel(snapshot, space: peak.space, makeFiles: peak.make); preconditionFailure("panel peak") }
    catch PrintSpaceError.low {}
    precondition(peak.clean)

    let dropped = Probe()
    var reached = 0
    do {
      _ = try AirPrintPacket(source: files.front, request: job, space: dropped.space, makeFiles: dropped.make,
        didWrite: { reached = $0; if $0 == 2 { dropped.set(PrintBudget.reserve - 1) } })
      preconditionFailure("mid-stream low storage")
    } catch PrintSpaceError.low {}
    precondition(reached == 2 && dropped.clean)

    // A manual pass already contains all copies; reversal creates exactly one
    // file-size budget, not N copies. Cancel a real Swift task mid-reversal.
    let reversed = Submission(queue: job.queue, options: Options(duplex: 1), copies: 99,
      airPrintReverse: true)
    precondition(reversed.deviceCopies == 1)
    let stopped = Probe()
    let canceled = Task.detached {
      _ = try AirPrintPacket(source: files.front, request: reversed, owner: files,
        space: stopped.space, makeFiles: stopped.make, didWrite: {
          if $0 == 2 { withUnsafeCurrentTask { $0?.cancel() } }
        })
    }
    do { _ = try await canceled.value; preconditionFailure("cancellation ignored") }
    catch is CancellationError {}
    let original = CGPDFDocument(files.front as CFURL)
    precondition(stopped.clean && original?.numberOfPages == n)
    // Confirm the same input can be used after both failures.
    let retry = try AirPrintPacket(source: files.front, request: reversed, owner: files)
    precondition(retry.pages == n && CGPDFDocument(retry.url as CFURL)?.numberOfPages == n)
    let importRoot = DocumentImporter.importsDirectory
    func names() -> Set<String> { Set((try? FileManager.default.contentsOfDirectory(atPath: importRoot.path)) ?? []) }
    let before = names()
    do {
      _ = try DocumentImporter.importFile(files.front, named: "short.pdf", space: PrintSpace(available: { _ in 0 }))
      preconditionFailure("underfunded import")
    } catch PrintSpaceError.low {}
    precondition(before == names())
    print("PASS AirPrint copy/reversal budgets, panel peak, overflow, disk drop, cancellation, private import cleanup and retry")
  }

  private static let count = 4096
  #if targetEnvironment(simulator)
  private static let budgetMiB = 256
  #else
  // AppKit PDFPage(image:) uses different backing storage from UIKit.
  private static let budgetMiB = 320
  #endif
  private static let width = 6000, height = 4000
  private static func checkedRSS(_ label: String) throws {
    var usage = rusage()
    guard getrusage(RUSAGE_SELF, &usage) == 0 else { throw Problem("getrusage failed") }
    // Darwin reports ru_maxrss in bytes. The cap is for this fresh process,
    // not an assertion about jetsam or available RAM on a physical iPad.
    let mib = Double(usage.ru_maxrss) / 1_048_576
    guard mib > 0, mib <= Double(budgetMiB) else { throw Problem("\(label): peak RSS \(mib) MiB exceeds \(budgetMiB) MiB") }
    #if targetEnvironment(simulator)
      let platform = "iPad simulator"
    #else
      let platform = "macOS host"
    #endif
    print(String(format: "PASS %@ %@: %.1f MiB peak RSS (budget %d MiB)", platform, label, mib, budgetMiB))
  }
  static func fixtures(at directory: URL) throws {
    // Valid uncompressed per-page content, written
    // incrementally. Do not attribute fixture-generation RSS to the reader.
    let url = directory.appendingPathComponent("large.pdf")
    precondition(FileManager.default.createFile(atPath: url.path, contents: nil))
    let file = try FileHandle(forWritingTo: url)
    defer { try? file.close() }
    var offsets: [Int] = [0], off = 0
    func emit(_ bytes: Data) throws { try file.write(contentsOf: bytes); off += bytes.count }
    func line(_ s: String) throws { try emit(Data(s.utf8)) }
    func begin(_ id: Int) throws { precondition(offsets.count == id); offsets.append(off); try line("\(id) 0 obj\n") }
    try line("%PDF-1.4\n"); try begin(1); try line("<< /Type /Catalog /Pages 2 0 R >>\nendobj\n")
    try begin(2)
    let kids = (0..<count).map { "\(3 + 2 * $0) 0 R" }.joined(separator: " ")
    try line("<< /Type /Pages /Count \(count) /Kids [\(kids)] >>\nendobj\n")
    // Distinct left/middle/right ink marks make the first, middle and last
    // rendered preview visibly distinguishable, not merely correctly numbered.
    let bodies = [5, 26, 47].map { x in
      Data(("0 0 0 rg \(x) 5 16 20 re f\n%" + String(repeating: "x", count: 24 * 1024) + "\n").utf8)
    }
    for i in 0..<count {
      let body = bodies[i == 0 ? 0 : i == count - 1 ? 2 : 1]
      let id = 3 + 2 * i
      try begin(id)
      try line("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 72 72] /Resources << >> /Contents \(id+1) 0 R >>\nendobj\n")
      try begin(id + 1); try line("<< /Length \(body.count) >>\nstream\n")
      try emit(body); try line("endstream\nendobj\n")
    }
    let xref = off
    try line("xref\n0 \(offsets.count)\n0000000000 65535 f \n")
    for index in offsets.dropFirst() { try line(String(format: "%010d 00000 n \n", index)) }
    try line("trailer\n<< /Size \(offsets.count) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n")
    try file.synchronize()

    let rgb = CGColorSpaceCreateDeviceRGB()
    guard let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
      bytesPerRow: width * 4, space: rgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw Problem("image canvas") }
    for y in stride(from: 0, to: height, by: 64) {
      for x in stride(from: 0, to: width, by: 64) {
        canvas.setFillColor(red: CGFloat((x / 64) % 8) / 8, green: CGFloat((y / 64) % 9) / 9, blue: 0.3, alpha: 1)
        canvas.fill(CGRect(x: x, y: y, width: 64, height: 64))
      }
    }
    let photo = directory.appendingPathComponent("24MP.jpg")
    guard let pic = canvas.makeImage(),
      let encoder = CGImageDestinationCreateWithURL(photo as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
    else { throw Problem("image fixture") }
    CGImageDestinationAddImage(encoder, pic, nil)
    guard CGImageDestinationFinalize(encoder) else { throw Problem("JPEG output") }
    try orientations(at: directory)
  }

  private static func wrappedPDF(_ source: Source) throws -> URL {
    guard let folder = source.originalURL?.deletingLastPathComponent() else {
      throw Problem("private import")
    }
    let files = try FileManager.default.contentsOfDirectory(
      at: folder, includingPropertiesForKeys: nil)
    guard
      let pdf = files.first(where: {
        $0.lastPathComponent.hasPrefix(".image-") && $0.pathExtension == "pdf"
      })
    else { throw Problem("compatible JPEG was not file-backed") }
    return pdf
  }

  // Check corners, not just dimensions, for all eight EXIF transforms.
  // Synthetic distinct-colored quadrants let us detect both rotation and mirroring.
  private static func orientations(at directory: URL) throws {
    let rgb = CGColorSpace(name: CGColorSpace.displayP3)!
    let w = 120, h = 80
    guard
      let canvas = CGContext(
        data: nil, width: w, height: h, bitsPerComponent: 8,
        bytesPerRow: w * 4, space: rgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { throw Problem("orientation canvas") }
    for (i, color) in [[1.0, 0, 0], [0, 1.0, 0], [0, 0, 1.0], [1.0, 1.0, 0]].enumerated() {
      canvas.setFillColor(red: color[0], green: color[1], blue: color[2], alpha: 1)
      canvas.fill(CGRect(x: i % 2 * w / 2, y: i / 2 * h / 2, width: w / 2, height: h / 2))
    }
    let base = directory.appendingPathComponent("orientation-base.jpg")
    guard let pic = canvas.makeImage(),
      let encoder = CGImageDestinationCreateWithURL(
        base as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
    else { throw Problem("orientation JPEG") }
    CGImageDestinationAddImage(
      encoder, pic, [kCGImageDestinationLossyCompressionQuality: 1] as CFDictionary)
    guard CGImageDestinationFinalize(encoder) else { throw Problem("orientation encoder") }
    let bytes = try Data(contentsOf: base)
    let marker = Data("PrivateFixtureGPS-XMP-Photo-42".utf8)
    let expected = [
      [0, 1, 2, 3], [1, 0, 3, 2], [3, 2, 1, 0], [2, 3, 0, 1],
      [0, 2, 1, 3], [2, 0, 3, 1], [3, 1, 2, 0], [1, 3, 0, 2],
    ]
    var reference = [[UInt8]]()
    for (i, order) in expected.enumerated() {
      let orientation = i + 1
      // Insert a small, standard little-endian TIFF orientation IFD plus a
      // private comment without transcoding the JPEG's entropy data.
      let exif =
        Data("Exif\0\0".utf8)
        + Data([
          73, 73, 42, 0, 8, 0, 0, 0, 1, 0, 0x12, 1, 3, 0, 1, 0, 0, 0, UInt8(orientation), 0, 0, 0,
          0, 0, 0, 0,
        ])
      func segment(_ id: UInt8, _ payload: Data) -> Data {
        let size = payload.count + 2
        return Data([255, id, UInt8(size / 256), UInt8(size % 256)]) + payload
      }
      let input =
        Data(bytes.prefix(2)) + segment(0xe1, exif)
        + segment(0xe1, Data("http://ns.adobe.com/xap/1.0/\0".utf8) + marker)
        + segment(0xed, marker) + segment(0xfe, marker) + Data(bytes.dropFirst(2))
      let url = directory.appendingPathComponent("orientation-\(orientation).jpg")
      try input.write(to: url)
      let source = try DocumentImporter.importFile(url, named: url.lastPathComponent)
      defer { DocumentImporter.removeLocalCopy(for: source) }
      let wrapped = try wrappedPDF(source)
      let wrappedData = try Data(contentsOf: wrapped)
      guard let entropy = bytes.range(of: Data([0xff, 0xda]), options: .backwards),
        wrappedData.range(of: bytes[entropy.lowerBound...]) != nil,
        wrappedData.range(of: Data("/Filter /DCTDecode".utf8)) != nil,
        wrappedData.range(of: marker) == nil, wrappedData.range(of: Data("Exif\0\0".utf8)) == nil,
        wrappedData.range(of: Data("/ICCBased".utf8)) != nil
      else { throw Problem("compressed pixels, color profile or metadata regression") }
      guard let pdf = CGPDFDocument(wrapped as CFURL), let page = pdf.page(at: 1)
      else { throw Problem("orientation PDF") }
      let box = page.getBoxRect(.mediaBox)
      precondition(
        box.width == CGFloat(orientation < 5 ? w : h)
          && box.height == CGFloat(orientation < 5 ? h : w))
      var colors = [[UInt8]]()
      for (x, y) in [(10.0, 30.0), (30.0, 30.0), (10.0, 10.0), (30.0, 10.0)] {
        var pixel = [UInt8](repeating: 0, count: 4)
        let ok = pixel.withUnsafeMutableBytes { data -> Bool in
          guard
            let context = CGContext(
              data: data.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
              bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
          else { return false }
          context.translateBy(x: -x, y: -y)
          context.interpolationQuality = .none
          context.scaleBy(x: 40 / box.width, y: 40 / box.height)
          context.drawPDFPage(page)
          return true
        }
        precondition(ok)
        colors.append(Array(pixel.prefix(3)))
      }
      if orientation == 1 {
        reference = colors
        precondition(Set(reference).count == 4)
        // Independent color oracle: ImageIO's ordinary decoding of the source
        // must agree (rather than comparing every transform to a bad wrapper).
        guard let imageSource = CGImageSourceCreateWithData(bytes as CFData, nil),
          let original = CGImageSourceCreateImageAtIndex(imageSource, 0, nil)
        else { throw Problem("color oracle") }
        for ((x, y), observed) in zip([(10.0, 30.0), (30.0, 30.0), (10.0, 10.0), (30.0, 10.0)], colors) {
          var pixel = [UInt8](repeating: 0, count: 4)
          let ok = pixel.withUnsafeMutableBytes { data -> Bool in
            guard
              let context = CGContext(
                data: data.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { return false }
            context.translateBy(x: -x, y: -y)
            context.interpolationQuality = .none
              context.draw(original, in: CGRect(x: 0, y: 0, width: 40, height: 40))
            return true
          }
          precondition(ok)
          precondition(
            zip(pixel.prefix(3), observed).allSatisfy { abs(Int($0.0) - Int($0.1)) < 18 },
            "ICC color conversion differs from ImageIO: \(pixel) vs \(observed)")
        }
      }
      for (observed, index) in zip(colors, order) {
        let delta = zip(observed, reference[index]).map { abs(Int($0.0) - Int($0.1)) }.max()!
        precondition(
          delta < 10,
          "orientation \(orientation): \(colors) expected \(order.map { reference[$0] })")
      }
      let rendered = try PrintFiles()
      try Renderer.write([source], [Face(0, [0])], Options(color: 0), to: rendered.front)
      let printed = try Data(contentsOf: rendered.front)
      precondition(printed.range(of: marker) == nil)
      let unchanged = try Data(contentsOf: url)
      precondition(unchanged == input)
      try source.verifyOriginal()
    }
    // File Provider callbacks are not Swift tasks. A canceled drop must still
    // interrupt the sidecar writer, keep the imported original and discard any partial PDF.
    let scratch = try PrintFiles()
    defer { withExtendedLifetime(scratch) {} }
    let inputURL = scratch.folder.appendingPathComponent("photo.jpg")
    try bytes.write(to: inputURL)
    func sidecars() throws -> [String] {
      try FileManager.default.contentsOfDirectory(atPath: scratch.folder.path).filter { $0.hasPrefix(".image-") }
    }
    do {
      _ = try Platform.privateJPEGDocument(url: inputURL, data: bytes, checkCancellation: {
        if try !sidecars().isEmpty { throw CancellationError() }
      }, requireCapacity: { _, _ in })
      preconditionFailure("canceled JPEG was returned")
    } catch is CancellationError {}
    do {
      _ = try Platform.privateJPEGDocument(url: inputURL, data: bytes, checkCancellation: {},
        requireCapacity: { _, _ in throw PrintSpaceError.low })
      preconditionFailure("underfunded JPEG was returned")
    } catch PrintSpaceError.low {}
    let leftovers = try sidecars(), originalBytes = try Data(contentsOf: inputURL)
    precondition(leftovers.isEmpty && originalBytes == bytes)
    print("PASS JPEG sidecar: provider cancellation and disk rejection leave no partial file")
    print(
      "PASS JPEG: all 8 EXIF orientations (including mirrors), full DCT entropy and ICC retained, private metadata excluded"
    )
  }
  @MainActor static func previewLarge(at directory: URL) async throws {
    let url = directory.appendingPathComponent("large.pdf")
    let source = try await BackgroundRead.run(seconds: 90) { _ in
      try DocumentImporter.importFile(url, named: "large.pdf")
    }
    defer { DocumentImporter.removeLocalCopy(for: source) }
    let size = try PrintSpace.size(url)
    precondition(size > 96 * 1024 * 1024)
    precondition(source.pageCount == count)
    let cache = PreviewCache()
    let options = Options(color: 0)
    var centroid = [Double]()
    // Exercise first, arbitrary middle, last, then a repeat hit, without reading
    // a whole-document preview into memory or depending on the app's hardware.
    for index in [0, count / 2, count - 1, 0] {
      let request = PreviewRequest(source, [index], options)
      let bytes = try await cache.render(request)
      precondition(bytes.count <= 32 * 1024 * 1024)
      let x: Double = try autoreleasepool {
        guard let provider = CGDataProvider(data: bytes as CFData), let pdf = CGPDFDocument(provider),
          pdf.numberOfPages == 1, let page = pdf.page(at: 1),
          let canvas = CGContext(data: nil, width: 120, height: 160, bitsPerComponent: 8,
            bytesPerRow: 120, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0), let data = canvas.data
        else { throw Problem("No rendered preview") }
        canvas.setFillColor(gray: 1, alpha: 1)
        canvas.fill(CGRect(x: 0, y: 0, width: 120, height: 160))
        canvas.concatenate(page.getDrawingTransform(.mediaBox, rect: CGRect(x: 0, y: 0, width: 120, height: 160),
          rotate: 0, preserveAspectRatio: true))
        canvas.drawPDFPage(page)
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        var sum = 0, ink = 0
        for offset in 0..<(120 * 160) where pixels[offset] < 80 {
          ink += 1; sum += offset % 120
        }
        guard ink > 50 else { throw Problem("Preview page has no visible marker") }
        return Double(sum) / Double(ink)
      }
      centroid.append(x)
    }
    let renders = await cache.renders, cacheBytes = await cache.bytes
    precondition(renders == 3 && cacheBytes <= 32 * 1024 * 1024)
    precondition(centroid[0] + 12 < centroid[1] && centroid[1] + 12 < centroid[2]
      && abs(centroid[0] - centroid[3]) < 1)
    print("PASS M4 4,096-page preview: first/middle/last visible ink at x=\(centroid), 3 renders + repeat cache hit")
    try checkedRSS("96 MiB+ / 4,096-page direct-jump previews")
  }

  static func stress(_ which: String, at directory: URL) throws {
    let image = which == "photo"
    let filename = image ? "24MP.jpg" : "large.pdf"
    let url = directory.appendingPathComponent(filename)
    let source = try DocumentImporter.importFile(url, named: filename)
    defer { DocumentImporter.removeLocalCopy(for: source) }
    try source.verifyOriginal()
    if image {
      precondition(source.pageCount == 1)
      let wrapped = try wrappedPDF(source)
      // In the actual 24 MP case assert the wrapper retains source pixel
      // dimensions and uses DCT rather than a downsampled image.
      let header = try FileHandle(forReadingFrom: wrapped)
      let prefix = try header.read(upToCount: 2048) ?? Data()
      try header.close()
      precondition(
        prefix.range(of: Data("/Width 6000 /Height 4000".utf8)) != nil
          && prefix.range(of: Data("/Filter /DCTDecode".utf8)) != nil)
      let files = try PrintFiles()
      defer { withExtendedLifetime(files) {} }
      try Renderer.write([source], [Face(0, [0])], Options(color: 0), to: files.front)
      let packet = try AirPrintPacket(
        source: files.front,
        request: Submission(queue: "fixture", options: Options(), copies: 3), owner: files)
      guard packet.pages == 3, let pdf = CGPDFDocument(packet.url as CFURL),
        let first = pdf.page(at: 1)
      else { throw Problem("photo packet") }
      var pixels = [UInt8](repeating: 255, count: 64 * 64)
      let visible = pixels.withUnsafeMutableBytes { buffer -> Bool in
        guard
          let ctx = CGContext(
            data: buffer.baseAddress, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 64,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return false }
        ctx.concatenate(
          first.getDrawingTransform(
            .mediaBox, rect: CGRect(x: 0, y: 0, width: 64, height: 64), rotate: 0,
            preserveAspectRatio: true))
        ctx.drawPDFPage(first); return true
      }
      guard visible && pixels.filter({ $0 < 220 }).count > 200 else {
        throw Problem("photo ink missing")
      }
    } else {
      let size = try PrintSpace.size(url)
      precondition(size > 96 * 1024 * 1024 && source.pageCount == count)
      let packet = try AirPrintPacket(
        source: source.originalURL!,
        request: Submission(
          queue: "fixture", options: Options(duplex: 1), copies: 7, airPrintReverse: true))
      precondition(CGPDFDocument(packet.url as CFURL)?.numberOfPages == count)
    }
    try checkedRSS(image ? "24 MP photo import, render and three copies" : "96 MiB+ / 4,096-page PDF import, verify and reverse")
  }
}
