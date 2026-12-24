import CoreText
import CryptoKit
import PDFKit
import os

@main struct WordCheck {
  static func main() {
    do { try run() } catch {
      FileHandle.standardError.write(Data(("WordCheck: " + error.localizedDescription + "\n").utf8))
      exit(1)
    }
  }

  private static func run() throws {
    let fm = FileManager.default
    let testDir = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent(
      "build/word-test")
    let source = testDir.appendingPathComponent("中文排版.docx")
    let real = CommandLine.arguments.contains("--real")
    let useLibre = CommandLine.arguments.contains("--libre")
    if let index = CommandLine.arguments.firstIndex(of: "--review-pdf") {
      guard CommandLine.arguments.indices.contains(index + 1) else {
        throw Problem("missing review PDF path")
      }
      let url = URL(fileURLWithPath: CommandLine.arguments[index + 1])
      let pdf = try LayoutMeasurements(Data(contentsOf: url))
      let review = try measureReview(pdf)
      print(
        "PASS 合成审阅稿 PDF 可见区域；页数 \(pdf.document.pageCount)，必查标记 6 个，"
          + "OLD33: \(review.optional["OLD33"]!)，NOTE77: \(review.optional["NOTE77"]!)")
      return
    }
    if CommandLine.arguments.contains("--compare") {
      try compareLayouts(in: testDir)
      return
    }
    if real || useLibre {
      let engine: DocumentEngine = useLibre ? .libre : .word
      let stem = useLibre ? "LibreOffice" : "Output"
      // An interrupted rerun must not leave a previous success usable as fresh evidence.
      for name in [(useLibre ? "LibreOffice" : "Word") + "-layout.json", "engine-comparison.txt"] {
        let stale = testDir.appendingPathComponent(name)
        if fm.fileExists(atPath: stale.path) { try fm.removeItem(at: stale) }
      }
      let converter = WordConverter()
      let result = try converter.convert(source, engine: engine)
      let hit = try converter.convert(source, engine: engine)
      precondition(!result.reused && hit.reused)
      try converter.verify(hit.reference)
      let doc = PDFDocument(data: result.pdf)!
      precondition(doc.pageCount == 2)
      for i in 0...1 {
        let page = doc.page(at: i)!
        let text = page.string ?? ""
        print("PAGE", i + 1, text.prefix(120))
        guard text.contains(i == 0 ? "Table 42" : "02") else { throw Problem("未找到样稿标记") }
        let image = page.thumbnail(of: CGSize(width: 600, height: 848), for: .mediaBox)
        let bitmap = NSBitmapImageRep(data: image.tiffRepresentation!)!
        try bitmap.representation(using: .png, properties: [:])!.write(
          to: testDir.appendingPathComponent("\(stem)-page-\(i).png"))
      }
      try result.pdf.write(to: testDir.appendingPathComponent(stem + ".pdf"))
      let layout = Options(color: 0, up: 2)
      let faces = DuplexPlanner(counts: [2], options: layout).faces
      let sheet = try Renderer.pdf([Source(doc)], faces, layout)
      precondition(PDFDocument(data: sheet)?.pageCount == 1)
      let review = try converter.convert(
        testDir.appendingPathComponent("review.docx"), engine: engine)
      let rendered = PDFDocument(data: review.pdf)!
      let pages = (0..<rendered.pageCount).map { rendered.page(at: $0)?.string ?? "" }
      let full = pages.joined(separator: "\n")
      let font =
        rendered.page(at: 0)?.attributedString?.attribute(.font, at: 0, effectiveRange: nil)
        as? NSFont
      let facts =
        [
          "engine=\(engine.rawValue)", "pages=\(pages.count)",
          "font=\(font?.fontName ?? "unknown")",
        ]
        + ["FONT42", "LEFT11", "RIGHT22", "OLD33", "NEW44", "ANCHOR55", "NOTE77", "PAGE66"].map {
          "\($0)=\(full.contains($0))"
        }
      print(facts.joined(separator: " "))
      try review.pdf.write(to: testDir.appendingPathComponent(stem + "-review.pdf"))
      try facts.joined(separator: "\n").write(
        to: testDir.appendingPathComponent(stem + "-review.txt"), atomically: true, encoding: .utf8)
      guard pages.count == 2,
        ["FONT42", "LEFT11", "RIGHT22", "NEW44", "ANCHOR55"].allSatisfy(pages[0].contains),
        pages[1].contains("PAGE66"), !pages[0].contains("PAGE66")
      else {
        throw Problem("Unexpected DOCX review layout: " + facts.joined(separator: " "))
      }
      let layoutResult = try converter.convert(
        testDir.appendingPathComponent("layout.docx"), engine: engine)
      try measureLayout(layoutResult.pdf, review: review.pdf, engine: engine, dir: testDir)
      print("PASS", engine.rawValue, "真实导出、字体替换、可见批注和修订探针、跨页表格、公式墨迹、缓存及拼版")
      return
    }
    let work = testDir.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: work, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: work) }
    let original = work.appendingPathComponent("测试.docx")
    try fm.copyItem(at: source, to: original)
    let temp = work.appendingPathComponent("temp")
    struct Counts: Sendable {
      var busy = false
      var word = 0
      var libre = 0
    }
    let counts = OSAllocatedUnfairLock(initialState: Counts())
    let sample8 = try samplePDF(8)
    let sample16 = try samplePDF(16)
    let converter = WordConverter(
      folder: temp,
      libre: { _, _ in
        counts.withLock { $0.libre += 1 }
        return sample8
      }
    ) { args, _ in
      if counts.withLock({ $0.busy }) { return "busy" }
      if args.count == 1 { return "free" }
      counts.withLock { $0.word += 1 }
      precondition(args[1] != original.path)
      try sample16.write(to: URL(fileURLWithPath: args[2]))
      return "converted"
    }
    var stages = [String]()
    let result = try converter.convert(original, stage: { stages.append($0) })
    precondition(
      stages == [
        tr("Checking original"), tr("Checking cache"), tr("Converting to PDF"),
        tr("Checking converted pages"),
      ])
    let again = try converter.convert(original)
    precondition(counts.withLock { $0.word } == 1 && again.reused)
    let lo = try converter.convert(original, engine: .libre)
    let lo2 = try converter.convert(original, engine: .libre)
    precondition(
      counts.withLock { $0.libre } == 1 && !lo.reused && lo2.reused && lo.reference.engine == .libre
        && lo.pdf != result.pdf)
    let wordAgain = try converter.convert(original)
    precondition(wordAgain.reused && wordAgain.pdf == result.pdf)
    let failure = WordConverter(
      folder: temp,
      libre: { _, _ in result.pdf },
      invoke: { args, _ in
        if args.count == 1 { return "free" }
        throw Problem("Word unavailable")
      })
    do {
      _ = try failure.convert(original)
      fatalError()
    } catch is WordExportFailure {
      let fallback = try failure.convert(original, engine: .libre)
      precondition(fallback.reference.engine == .libre && !fallback.reused)
    }
    let blocked = WordConverter(folder: temp, invoke: { _, _ in "busy" })
    do {
      _ = try blocked.convert(original)
      fatalError()
    } catch is WordExportFailure { fatalError() } catch {}
    counts.withLock { $0.busy = true }
    do {
      _ = try converter.convert(original, engine: .libre)
      fatalError()
    } catch { precondition(error.localizedDescription.contains("不可打印")) }
    print("PASS 双引擎缓存隔离、备用触发和占用时禁止切换")
    do {
      _ = try converter.convert(original)
      fatalError()
    } catch { precondition(error.localizedDescription.contains("不可打印")) }
    do {
      try converter.verify(result.reference)
      fatalError()
    } catch { precondition(error.localizedDescription.contains("不可打印")) }
    counts.withLock { $0.busy = false }
    var data = try Data(contentsOf: original)
    data.append(0)
    try data.write(to: original)
    do {
      try converter.verify(result.reference)
      fatalError()
    } catch { precondition(error.localizedDescription.contains("已更改")) }
    _ = try converter.convert(original)
    let files = try fm.contentsOfDirectory(atPath: temp.path)
    precondition(counts.withLock { $0.word } == 2 && files.isEmpty)
    print("PASS Word 缓存、占用、文件变更和副本清理")
    try faultChecks(in: work, source: original, pdf: sample16)
    try negativeVisualControl()
  }
}

private func samplePDF(_ pages: Int) throws -> Data {
  let output = NSMutableData()
  var box = CGRect(x: 0, y: 0, width: 120, height: 160)
  let c = CGContext(consumer: CGDataConsumer(data: output)!, mediaBox: &box, nil)!
  for _ in 0..<pages {
    c.beginPDFPage(nil)
    c.setFillColor(gray: 0, alpha: 1)
    c.fill(CGRect(x: 12, y: 22, width: 16, height: 18))
    c.endPDFPage()
  }
  c.closePDF()
  return output as Data
}

// All failures below run against our own temporary DOCX and a test-owned child process;
// a real Word window/dialog and a real device are never needed by the offline suite.
private func faultChecks(in work: URL, source: URL, pdf: Data) throws {
  let fm = FileManager.default
  let folder = work.appendingPathComponent("faults")
  try fm.createDirectory(at: folder, withIntermediateDirectories: true)
  let rootLO = work.appendingPathComponent("lo-jobs")
  try fm.createDirectory(at: rootLO, withIntermediateDirectories: true)
  let sleeper = work.appendingPathComponent("fake-engine")
  try "#!/bin/sh\nexec /bin/sleep 15\n".write(to: sleeper, atomically: true, encoding: .utf8)
  try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: sleeper.path)
  // No fallback to an arbitrary directory returned by the automation channel.
  let untrustedFolder = work.appendingPathComponent("not-word-temp")
  let unavailable = WordConverter(invoke: { args, _ in
    if args == ["--temporary-items"] { return untrustedFolder.path }
    if args.count == 1 { return "free" }
    preconditionFailure("must not invoke export or cleanup outside a valid folder")
  })
  do {
    _ = try unavailable.convert(source)
    throw Problem("unknown Word temp accepted")
  } catch let error as WordExportFailure {
    precondition(error.reason.contains(tr("Word could not provide a standard temporary folder.")))
  }
  precondition(!FileManager.default.fileExists(atPath: untrustedFolder.path))
  print("PASS Word 标准临时目录校验与权限错误保护")
  let original = try Data(contentsOf: source)
  let checks = OSAllocatedUnfairLock(initialState: [String]())

  for cancel in [true, false] {
    let op = BlockOperation()
    let prompt = WordConverter(
      folder: folder,
      invoke: { args, operation in
        if args.count == 1 { return "free" }
        if args.first == "--close-owned-copy" {
          guard args.count == 2, args[1].hasPrefix(folder.path + "/TP-"),
            args[1] != source.path, FileManager.default.fileExists(atPath: args[1])
          else {
            throw Problem("cleanup attempted outside owned copy")
          }
          checks.withLock { $0.append(args[1]) }
          return "closed"
        }
        if cancel { DispatchQueue.global().asyncAfter(deadline: .now() + 0.15) { op.cancel() } }
        // Simulate a modal automation call that does not return its stdout/stderr.
        _ = try ConversionProcess.run(
          executable: sleeper, arguments: [], operation: operation,
          seconds: cancel ? 8 : 0.15,
          timeoutMessage: tr("Word timed out. Check for an open dialog in Word."),
          captureOutput: true)
        return "converted"
      })
    let before = DispatchTime.now().uptimeNanoseconds
    do {
      _ = try prompt.convert(source, operation: op)
      throw Problem("blocked engine accepted")
    } catch is CancellationError { precondition(cancel) } catch let error as WordExportFailure {
      precondition(
        !cancel && error.reason == tr("Word timed out. Check for an open dialog in Word."))
    }
    precondition(DispatchTime.now().uptimeNanoseconds - before < 5_000_000_000)
    let remains = try fm.contentsOfDirectory(atPath: folder.path)
    precondition(remains.isEmpty)
  }
  precondition(checks.withLock { Set($0).count } == 2)
  print("PASS Word 弹窗超时及运行中取消：回收私有子进程、只关闭本次临时文档、不发布缓存")

  for cancel in [true, false] {
    let op = BlockOperation()
    if cancel { DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { op.cancel() } }
    let before = DispatchTime.now().uptimeNanoseconds
    do {
      _ = try LibreOffice.render(
        original, operation: op, binary: sleeper, root: rootLO,
        seconds: cancel ? 8 : 0.15)
      throw Problem("slow LibreOffice unexpectedly returned success")
    } catch is CancellationError { precondition(cancel) } catch let e as Problem {
      precondition(!cancel && e.message == tr("LibreOffice conversion stopped after two minutes."))
    }
    precondition(DispatchTime.now().uptimeNanoseconds - before < 5_000_000_000)
    let leftovers = try fm.contentsOfDirectory(atPath: rootLO.path)
    precondition(leftovers.isEmpty)
  }
  print("PASS LibreOffice 转换取消与超时：私有 profile、输入副本和半成品均清理")

  let entered = DispatchSemaphore(value: 0)
  let release = DispatchSemaphore(value: 0)
  let ended = DispatchSemaphore(value: 0)
  let slow = WordConverter(
    folder: folder,
    invoke: { args, _ in
      if args.count == 1 { return "free" }
      entered.signal()
      guard release.wait(timeout: .now() + 5) == .success else {
        throw Problem("test did not release")
      }
      try pdf.write(to: URL(fileURLWithPath: args[2]))
      return "converted"
    })
  let waitOp = BlockOperation()
  let holderOK = OSAllocatedUnfairLock(initialState: false)
  DispatchQueue.global().async {
    let ok = (try? slow.convert(source)) != nil
    holderOK.withLock { $0 = ok }
    ended.signal()
  }
  guard entered.wait(timeout: .now() + 5) == .success else { throw Problem("holder did not enter") }
  DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { waitOp.cancel() }
  do {
    _ = try slow.convert(source, operation: waitOp)
    throw Problem("canceled waiter acquired engine")
  } catch is CancellationError {}
  release.signal()
  precondition(ended.wait(timeout: .now() + 5) == .success && holderOK.withLock { $0 })
  print("PASS 等待转换队列时取消不会中断其他窗口的任务")

  for engine in DocumentEngine.allCases {
    let conversions = OSAllocatedUnfairLock(initialState: 0)
    let mutate: @Sendable () throws -> Void = {
      let first = conversions.withLock {
        $0 += 1
        return $0 == 1
      }
      if first {
        var changed = original
        changed.append(47)
        try changed.write(to: source, options: .atomic)
      }
    }
    let converter = WordConverter(
      folder: folder,
      libre: { _, _ in
        try mutate()
        return pdf
      }
    ) { args, _ in
      if args.count == 1 { return "free" }
      try mutate()
      try pdf.write(to: URL(fileURLWithPath: args[2]))
      return "converted"
    }
    do {
      _ = try converter.convert(source, engine: engine)
      throw Problem("changed original accepted")
    } catch let e as Problem {
      precondition(
        e.message
          == tr(
            "“%@” has changed. Remove the old copy and import the file again before printing.",
            source.lastPathComponent))
    }
    try original.write(to: source, options: .atomic)
    let retried = try converter.convert(source, engine: engine)
    let hit = try converter.convert(source, engine: engine)
    precondition(!retried.reused && hit.reused && conversions.withLock { $0 } == 2)
  }
  let leftovers = try fm.contentsOfDirectory(atPath: folder.path)
  precondition(leftovers.isEmpty)
  print("PASS 两个引擎在转换中遇原稿替换均拒绝旧 PDF、回收副本且下次重新导出")
}

// PDF selection locates the probe; a rendered grayscale bitmap independently verifies that
// ink exists there. A searchable, invisible text layer alone is not a visual pass.
private struct GrayPage {
  let box: CGRect, width: Int, height: Int, pixels: [UInt8]
  init(_ page: PDFPage) throws {
    guard let pg = page.pageRef, page.rotation == 0 else {
      throw Problem("unexpected fixture page")
    }
    box = page.bounds(for: .mediaBox)
    width = Int(ceil(box.width * 2))
    height = Int(ceil(box.height * 2))
    guard (1...2200).contains(width), (1...2600).contains(height),
      let c = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8,
        bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
        bitmapInfo: CGImageAlphaInfo.none.rawValue)
    else { throw Problem("invalid raster") }
    c.setFillColor(gray: 1, alpha: 1)
    c.fill(CGRect(x: 0, y: 0, width: width, height: height))
    c.scaleBy(x: CGFloat(width) / box.width, y: CGFloat(height) / box.height)
    c.translateBy(x: -box.minX, y: -box.minY)
    c.drawPDFPage(pg)
    pixels = Array(
      UnsafeBufferPointer(start: c.data!.assumingMemoryBound(to: UInt8.self), count: width * height)
    )
  }
  func rows(_ region: CGRect) -> [(ink: Int, stroke: Int)] {
    let clip = region.intersection(box)
    guard !clip.isEmpty, !clip.isNull else { return [] }
    let l = max(0, Int(floor((clip.minX - box.minX) / box.width * CGFloat(width))))
    let r = min(width, Int(ceil((clip.maxX - box.minX) / box.width * CGFloat(width))))
    let t = max(0, Int(floor((box.maxY - clip.maxY) / box.height * CGFloat(height))))
    let b = min(height, Int(ceil((box.maxY - clip.minY) / box.height * CGFloat(height))))
    return (t..<b).map { y in
      var ink = 0
      var streak = 0
      var longest = 0
      for x in l..<r {
        if pixels[y * width + x] < 192 {
          ink += 1
          streak += 1
          longest = max(longest, streak)
        } else {
          streak = 0
        }
      }
      return (ink, longest)
    }
  }
}

private struct VisibleProbe: Codable {
  let page: Int, x: Double, top: Double, w: Double, h: Double, ink: Int, font: String
}
private struct LayoutEvidence: Codable {
  let engine: String, version: String, fixtureDigest: String, pages: Int, reviewPages: Int
  let probes: [String: VisibleProbe], optionalReview: [String: String]
  let tableBreaks: [Int], fractionInk: Int, reviewAnnotations: Int
}
// Identify precisely the generated DOCX bytes (including the review fixture), so that
// stale engine reports cannot be compared after the synthetic cases have changed.
private func fixtureDigest(in dir: URL) throws -> String {
  try ["layout.docx", "review.docx"].map { name in
    SHA256.hash(data: try Data(contentsOf: dir.appendingPathComponent(name)))
      .map { String(format: "%02x", $0) }.joined()
  }.joined(separator: ":")
}
private final class LayoutMeasurements {
  let document: PDFDocument
  private var images = [Int: GrayPage]()
  init(_ bytes: Data) throws {
    guard let pdf = PDFDocument(data: bytes), pdf.pageCount > 0 else {
      throw Problem("no layout pages")
    }
    document = pdf
  }
  func bitmap(_ page: Int) throws -> GrayPage {
    if let i = images[page] { return i }
    let i = try GrayPage(document.page(at: page)!)
    images[page] = i
    return i
  }
  func selection(_ marker: String) throws -> (Int, CGRect, String)? {
    let matches = document.findString(marker, withOptions: .literal)
    guard let s = matches.first, let page = s.pages.first else { return nil }
    let index = document.index(for: page)
    let rect = s.bounds(for: page)
    var f: String?
    if ["KNOWNFONT41", "MISSINGFONT42", "FONT42"].contains(marker),
      let attributes = s.attributedString, attributes.length > 0
    {
      f = (attributes.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.fontName
    }
    guard page.bounds(for: .mediaBox).insetBy(dx: -0.5, dy: -0.5).contains(rect),
      rect.width > 1, rect.height > 1
    else { throw Problem("clipped/off-page probe: " + marker) }
    return (index, rect, f ?? "unreported")
  }
  func probe(_ marker: String) throws -> VisibleProbe? {
    guard let (i, rect, font) = try selection(marker) else { return nil }
    let raster = try bitmap(i)
    let ink = raster.rows(rect).reduce(0) { $0 + $1.ink }
    let box = raster.box
    guard ink > 5 else { throw Problem("searchable but no visible ink: " + marker) }
    return VisibleProbe(
      page: i + 1, x: (rect.minX - box.minX) / box.width,
      top: (box.maxY - rect.maxY) / box.height,
      w: rect.width / box.width, h: rect.height / box.height, ink: ink, font: font)
  }
  func required(_ marker: String) throws -> VisibleProbe {
    guard let p = try probe(marker) else { throw Problem("missing visible probe: " + marker) }
    return p
  }
}

// Negative control: a searchable string with white glyphs on a white page must fail the
// visible-region gate, while an adjacent black label on the same page must pass.
private func negativeVisualControl() throws {
  let output = NSMutableData()
  var box = CGRect(x: 0, y: 0, width: 220, height: 144)
  let c = CGContext(consumer: CGDataConsumer(data: output)!, mediaBox: &box, nil)!
  c.beginPDFPage(nil)
  c.setFillColor(gray: 1, alpha: 1)
  c.fill(box)
  for (label, y, gray) in [("GHOST74", 90, 1.0), ("INK74", 45, 0.0)] {
    let attributes: [NSAttributedString.Key: Any] = [
      .font: NSFont.systemFont(ofSize: 18),
      .foregroundColor: NSColor(deviceWhite: gray, alpha: 1),
    ]
    let line = CTLineCreateWithAttributedString(
      NSAttributedString(string: label, attributes: attributes))
    c.textPosition = CGPoint(x: 20, y: y)
    CTLineDraw(line, c)
  }
  c.endPDFPage()
  c.closePDF()
  let layout = try LayoutMeasurements(output as Data)
  guard try layout.selection("GHOST74") != nil, try layout.required("INK74").ink > 5 else {
    throw Problem("synthetic negative control lacked a searchable layer or visible comparison")
  }
  do {
    _ = try layout.probe("GHOST74")
    throw Problem("invisible text was incorrectly accepted")
  } catch let error as Problem where error.message == "searchable but no visible ink: GHOST74" {
    print("PASS 可见区域反例：拒绝可提取但白底白字的文本，保留正常黑字")
  }
}

private func measureReview(_ markup: LayoutMeasurements) throws
  -> (probes: [String: VisibleProbe], optional: [String: String])
{
  var probes = [String: VisibleProbe]()
  var optional = [String: String]()
  guard markup.document.pageCount == 2 else { throw Problem("review fixture must have two pages") }
  for key in ["FONT42", "LEFT11", "RIGHT22", "NEW44", "ANCHOR55", "PAGE66"] {
    probes[key] = try markup.required(key)
  }
  guard probes["PAGE66"]!.page == 2, probes["NEW44"]!.page == 1,
    probes["ANCHOR55"]!.page == 1, probes["RIGHT22"]!.x > probes["LEFT11"]!.x
  else {
    throw Problem("review fixture revision/anchor/table/pagination failed")
  }
  for key in ["OLD33", "NOTE77"] {
    if let p = try markup.probe(key) {
      probes[key] = p
      optional[key] = "visible in page content"
    } else {
      // An absent text selection is not proof that a PDF contains no annotation.
      let annotation = (0..<markup.document.pageCount).contains { i in
        markup.document.page(at: i)!.annotations.contains { $0.contents?.contains(key) == true }
      }
      optional[key] = annotation ? "annotation only" : "not located as page text or annotation"
    }
  }
  return (probes, optional)
}

private func measureLayout(_ bytes: Data, review: Data, engine: DocumentEngine, dir: URL) throws {
  let layout = try LayoutMeasurements(bytes)
  let markup = try LayoutMeasurements(review)
  var probes = [String: VisibleProbe]()
  var breaks = [Int]()
  for key in ["KNOWNFONT41", "MISSINGFONT42", "MATHLEFT17", "MATHRIGHT19"] {
    probes[key] = try layout.required(key)
  }
  guard let missing = probes["MISSINGFONT42"], let known = probes["KNOWNFONT41"],
    missing.page == 1, known.page == 1, known.top < missing.top,
    known.font != "unreported", missing.font != "unreported",
    NSFont(name: "Georgia", size: 11) == nil
      || known.font.localizedCaseInsensitiveContains("Georgia"),
    !missing.font.localizedCaseInsensitiveContains("TankPrintMissingFont")
  else {
    throw Problem("missing-font substitution or reading order failed")
  }
  let mLeft = try layout.selection("MATHLEFT17")!
  let mRight = try layout.selection("MATHRIGHT19")!
  guard mLeft.0 == mRight.0, mRight.1.minX > mLeft.1.maxX + 2 else {
    throw Problem("fraction no longer lies between its anchors")
  }
  let fractionRect = CGRect(
    x: mLeft.1.maxX + 0.5, y: min(mLeft.1.minY, mRight.1.minY) - 12,
    width: mRight.1.minX - mLeft.1.maxX - 1,
    height: mLeft.1.union(mRight.1).height + 24)
  let bands = try layout.bitmap(mLeft.0).rows(fractionRect)
  let ink = bands.reduce(0) { $0 + $1.ink }
  // Require a fraction bar with separate ink above and below it. A blank gap, a lone rule,
  // or searchable markers on either side of an omitted OMML object do not satisfy this.
  guard
    bands.indices.contains(where: { r in
      r >= 3 && r + 3 < bands.count && bands[r].stroke >= 5
        && bands[..<(r - 2)].reduce(0, { $0 + $1.ink }) >= 6
        && bands[(r + 3)...].reduce(0, { $0 + $1.ink }) >= 6
    })
  else { throw Problem("fraction numerator, rule or denominator lacks ink") }

  var previous: VisibleProbe?
  for row in 1...36 {
    let left = String(format: "LROW%02d", row)
    let right = String(format: "RROW%02d", row)
    let l = try layout.required(left)
    let r = try layout.required(right)
    guard l.page == r.page, abs(l.top - r.top) < 0.025,
      r.x - l.x > 0.15, r.x + r.w < 0.98,
      previous == nil || l.page > previous!.page
        || (l.page == previous!.page && l.top > previous!.top)
    else {
      throw Problem("table row order, alignment or visible columns failed at \(row)")
    }
    if let p = previous, p.page != l.page { breaks.append(row) }
    previous = l
    if [1, 18, 36].contains(row) {
      probes[left] = l
      probes[right] = r
    }
  }
  guard !breaks.isEmpty else { throw Problem("table did not flow across a page boundary") }

  let reviewMeasurements = try measureReview(markup)
  probes.merge(reviewMeasurements.probes) { _, b in b }
  let optional = reviewMeasurements.optional
  let bundle: URL?
  switch engine {
  case .word:
    bundle = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.microsoft.Word")
  case .libre:
    bundle = LibreOffice.executable?.deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
  }
  guard let bundle,
    let version = Bundle(url: bundle)?.object(forInfoDictionaryKey: "CFBundleShortVersionString")
      as? String,
    !version.isEmpty
  else { throw Problem("could not identify conversion engine version") }
  let entries = (0..<markup.document.pageCount).reduce(0) {
    $0 + markup.document.page(at: $1)!.annotations.count
  }
  let facts = LayoutEvidence(
    engine: engine.rawValue, version: version, fixtureDigest: try fixtureDigest(in: dir),
    pages: layout.document.pageCount,
    reviewPages: markup.document.pageCount, probes: probes, optionalReview: optional,
    tableBreaks: breaks, fractionInk: ink, reviewAnnotations: entries)
  let encode = JSONEncoder()
  encode.outputFormatting = [.prettyPrinted, .sortedKeys]
  let stem = engine == .word ? "Word" : "LibreOffice"
  try bytes.write(to: dir.appendingPathComponent(stem + "-layout.pdf"), options: .atomic)
  // Publish the success record last, after its inspectable rendering is safely on disk.
  try encode.encode(facts).write(
    to: dir.appendingPathComponent(stem + "-layout.json"), options: .atomic)
  print(
    "LAYOUT engine=\(engine.rawValue) version=\(version) pages=\(facts.pages) tableBreaks=\(breaks) fractionInk=\(ink) knownFont=\(known.font) fallback=\(missing.font) markers=\(optional)"
  )
}

private func compareLayouts(in dir: URL) throws {
  func read(_ name: String) throws -> LayoutEvidence {
    try JSONDecoder().decode(
      LayoutEvidence.self, from: Data(contentsOf: dir.appendingPathComponent(name + "-layout.json"))
    )
  }
  let w = try read("Word")
  let l = try read("LibreOffice")
  guard w.engine == DocumentEngine.word.rawValue, l.engine == DocumentEngine.libre.rawValue,
    w.fixtureDigest == l.fixtureDigest, w.fixtureDigest == (try fixtureDigest(in: dir))
  else {
    throw Problem("engine evidence does not match the current pair of DOCX fixtures")
  }
  let required = [
    "KNOWNFONT41", "MISSINGFONT42", "MATHLEFT17", "MATHRIGHT19", "LROW01",
    "RROW01", "LROW18", "RROW18", "LROW36", "RROW36", "FONT42", "NEW44", "ANCHOR55", "PAGE66",
  ]
  var report = [
    "Word \(w.version) vs LibreOffice \(l.version) (synthetic fixture, normalized page coordinates)",
    "table break rows: \(w.tableBreaks) / \(l.tableBreaks); fraction ink pixels: \(w.fractionInk) / \(l.fractionInk)",
    "review markers: \(w.optionalReview) / \(l.optionalReview)",
  ]
  for key in required {
    guard let a = w.probes[key], let b = l.probes[key], a.ink > 5, b.ink > 5,
      abs(a.x - b.x) < 0.22, a.w > 0, b.w > 0, a.h > 0, b.h > 0,
      max(a.w, b.w) / min(a.w, b.w) < 3, max(a.h, b.h) / min(a.h, b.h) < 3
    else { throw Problem("missing, misplaced or radically resized visible probe: " + key) }
    let flows = key.hasPrefix("LROW") || key.hasPrefix("RROW")
    // A different natural page break is valid; stable first-page and review anchors cannot
    // silently move a whole page. Every row within each engine was checked independently.
    guard
      flows
        ? (abs(a.page - b.page) <= 1 && (a.page != b.page || abs(a.top - b.top) < 0.35))
        : (a.page == b.page && abs(a.top - b.top) < 0.20)
    else { throw Problem("large vertical displacement or unexpected page: " + key) }
    report.append(
      String(
        format: "%@: p%d / p%d, Δx %.3f, Δtop %.3f, ink %d / %d",
        key, a.page, b.page, a.x - b.x, a.top - b.top, a.ink, b.ink))
  }
  try report.joined(separator: "\n").write(
    to: dir.appendingPathComponent("engine-comparison.txt"),
    atomically: true, encoding: .utf8)
  print("PASS Word \(w.version) / LibreOffice \(l.version) 可见区域对照；差异保留，不宣称像素完全一致")
}
