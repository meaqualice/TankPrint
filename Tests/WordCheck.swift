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
    let args = CommandLine.arguments
    let testDir: URL
    if let i = args.firstIndex(of: "--fixture-dir") {
      guard args.indices.contains(i + 1) else { throw Problem("missing fixture directory") }
      testDir = URL(fileURLWithPath: args[i + 1], isDirectory: true)
    } else {
      testDir = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent(
        "build/word-test")
    }
    if args.contains("--prepare-marked-reference") {
      _ = try cohortID(testDir)
      let expected = try fixtureDigest(in: testDir)
      let layout = try LibreOffice.render(
        Data(contentsOf: testDir.appendingPathComponent("layout.docx")), operation: nil)
      let review = try LibreOffice.render(
        Data(contentsOf: testDir.appendingPathComponent("review.docx")), operation: nil)
      guard expected == (try fixtureDigest(in: testDir)) else { throw Problem("fixtures changed") }
      try measureLayout(layout, review: review, engine: .libre, dir: testDir, mode: .reference)
      print(
        "Prepared marked true LibreOffice PDF reference only; no Word automation or print jobs.")
      return
    }
    if args.contains("--prepare-unmarked-reference") {
      guard let i = args.firstIndex(of: "--not-before"), args.indices.contains(i + 1),
        let start = ISO8601DateFormatter().date(from: args[i + 1])
      else {
        throw Problem("supply --not-before with the original session start time in ISO 8601 UTC")
      }
      try prepareUnmarkedReference(in: testDir, start: start)
      return
    }
    let unmarked = args.contains("--unmarked-word-diagnostic")
    if let i = args.firstIndex(of: unmarked ? "--unmarked-word-diagnostic" : "--manual-word-pdf") {
      guard args.indices.contains(i + 2) else {
        throw Problem("supply the fresh Word layout and review PDFs, in that order")
      }
      try checkManualWord(
        layoutURL: URL(fileURLWithPath: args[i + 1]), reviewURL: URL(fileURLWithPath: args[i + 2]),
        dir: testDir, unmarked: unmarked)
      return
    }
    if args.contains("--check-libre-reference") {
      let record = try readEvidence(manualLibreMode(testDir), dir: testDir)
      guard record.engine == DocumentEngine.libre.rawValue,
        record.cohort == (try cohortID(testDir)),
        record.fixtureDigest == (try fixtureDigest(in: testDir))
      else { throw Problem("LibreOffice reference does not match these marked fixtures") }
      print("Verified current LibreOffice reference and both PDF fingerprints: " + record.cohort)
      return
    }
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
    try cohortNegativeControl()
    try wordPDFGuards(in: work, source: original, validPDF: sample16)
  }
}

private func wordPDFGuards(in dir: URL, source: URL, validPDF: Data) throws {
  let fm = FileManager.default
  let scratch = dir.appendingPathComponent("strict-output", isDirectory: true)
  // Same auto driver says "converted" for all four runs. It must fail closed and never
  // cache a missing, empty or renamed OOXML file; a subsequent real PDF may succeed.
  let outputs: [Data?] = [nil, Data(), try Data(contentsOf: source), validPDF]
  let attempts = OSAllocatedUnfairLock(initialState: 0)
  let converter = WordConverter(
    folder: scratch,
    invoke: { args, _ in
      if args.count == 1 { return "free" }
      let bytes = attempts.withLock { i -> Data? in
        defer { i += 1 }
        return outputs[i]
      }
      if let bytes { try bytes.write(to: URL(fileURLWithPath: args[2])) }
      return "converted"
    })
  for _ in 0..<3 {
    do {
      _ = try converter.convert(source)
      throw Problem("invalid Word output accepted")
    } catch is WordExportFailure {}
  }
  let result = try converter.convert(source)
  let cache = try converter.convert(source)
  guard !result.reused, result.pdf == validPDF, cache.reused, attempts.withLock({ $0 }) == 4,
    try fm.contentsOfDirectory(atPath: scratch.path).isEmpty
  else { throw Problem("invalid output was cached or left scratch files") }
  let specific = WordConverter.automationError(
    "synthetic: TANKPRINT_WORD_PDF_EXPORT_UNHANDLED (-1708)")
  let other = WordConverter.automationError("synthetic non-export failure (-1708)")
  guard specific.message != other.message, specific.message.contains("1708"),
    !specific.message.contains("synthetic"), specific.restartRecommended, !other.restartRecommended,
    !WordConverter.automationError("synthetic (-1743)").restartRecommended,
    !WordConverter.automationError("synthetic (-1712)").restartRecommended,
    isWordMetadata(creator: "Microsoft® Word for Mac", producer: "Quartz PDFContext"),
    isWordMetadata(creator: "Word", producer: "Quartz PDFContext"),
    !isWordMetadata(creator: "Writer", producer: "LibreOffice"),
    !isWordMetadata(creator: "Microsoft Word", producer: "LibreOffice"),
    !isWordMetadata(creator: "Unknown", producer: "Quartz PDFContext")
  else { throw Problem("export stage or PDF origin was misidentified") }
  print(
    "PASS Word rejects missing/empty/renamed DOCX outputs; -1708 is specific to the verified PDF-export stage"
  )
  // The engine never quits Word or automatically replays a failed export. The user chooses
  // the second import explicitly after they have safely saved and quit their own documents.
  let calls = OSAllocatedUnfairLock(initialState: 0)
  let cleaned = OSAllocatedUnfairLock(initialState: 0)
  let retryable = WordConverter(folder: scratch, invoke: { args, _ in
    if args.count == 1 { return "free" }
    if args.first == "--close-owned-copy" {
      cleaned.withLock { $0 += 1 }
      return "closed"
    }
    let n = calls.withLock { value -> Int in value += 1; return value }
    if n == 1 { throw specific }
    try validPDF.write(to: URL(fileURLWithPath: args[2]))
    return "converted"
  })
  do {
    _ = try retryable.convert(source)
    throw Problem("Word refusal should not auto-retry")
  } catch let error as WordExportFailure {
    guard error.restartRecommended, calls.withLock({ $0 }) == 1,
      cleaned.withLock({ $0 }) == 1,
      try fm.contentsOfDirectory(atPath: scratch.path).isEmpty
    else { throw Problem("Word recovery was misclassified or automatically replayed") }
  }
  let explicitRetry = try retryable.convert(source)
  guard !explicitRetry.reused, explicitRetry.reference.engine == .word,
    explicitRetry.pdf == validPDF, calls.withLock({ $0 }) == 2
  else { throw Problem("explicit Word retry cached a failure or changed engine") }
  print("PASS exact Word PDF -1708 supports explicit retry; never auto-replay or switch engine")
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
  let mode: EvidenceMode, cohort: String, layoutSHA256: String, reviewSHA256: String
  let probes: [String: VisibleProbe], optionalReview: [String: String]
  let tableBreaks: [Int], fractionInk: Int, reviewAnnotations: Int
}
private enum EvidenceMode: String, Codable {
  case reference = "marked-libreoffice-direct-reference"
  case word = "word-automation"
  case libre = "libreoffice-headless"
  case manual = "word-manual-export"
  case unmarkedWord = "diagnostic-unmarked-manual-word"
  case unmarkedLibre = "diagnostic-unmarked-libreoffice"
  var unmarked: Bool { self == .unmarkedWord || self == .unmarkedLibre }
  var stem: String {
    switch self {
    case .word: return "Word"
    case .libre: return "LibreOffice"
    case .reference: return "LibreOffice-reference"
    case .manual: return "Word-manual"
    case .unmarkedWord: return "Word-unmarked"
    case .unmarkedLibre: return "LibreOffice-unmarked"
    }
  }
  var reviewName: String { self == .word ? "Output-review.pdf" : stem + "-review.pdf" }
  func folder(_ dir: URL) -> URL {
    if unmarked { return dir.appendingPathComponent("unmarked-diagnostic", isDirectory: true) }
    return self == .manual
      ? dir.appendingPathComponent("manual-word-report", isDirectory: true) : dir
  }
}
private func digest(_ data: Data) -> String {
  SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}
private func cohortID(_ dir: URL) throws -> String {
  let id = try String(contentsOf: dir.appendingPathComponent("fixture-id.txt"), encoding: .utf8)
    .trimmingCharacters(in: .whitespacesAndNewlines)
  let alphabet = Set("0123456789ABCDEF".utf8)
  guard id.utf8.count == 16, id.utf8.allSatisfy(alphabet.contains) else {
    throw Problem("invalid fixture cohort; regenerate and export both DOCX files together")
  }
  return id
}
private func isWordMetadata(creator: String, producer: String) -> Bool {
  let combined = (creator + " " + producer).lowercased()
  guard !combined.contains("libreoffice"), !combined.contains("openoffice") else { return false }
  return [creator, producer].contains { value in
    let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if normalized == "word" || normalized == "word for mac" { return true }
    return normalized.contains("microsoft")
      && normalized.range(of: #"\bword\b"#, options: .regularExpression) != nil
  }
}
private func identifiesWord(_ pdf: PDFDocument) -> Bool {
  let props = pdf.documentAttributes
  return isWordMetadata(
    creator: props?[PDFDocumentAttribute.creatorAttribute] as? String ?? "",
    producer: props?[PDFDocumentAttribute.producerAttribute] as? String ?? "")
}
// A pair already handed to a user before visible cohorts existed is still diagnostically
// useful. Its source bytes and session start are pinned; it can never satisfy either batch gate.
private struct UnmarkedSession: Codable { let sourceDigest: String, notBefore: Date }
private func prepareUnmarkedReference(in dir: URL, start: Date) throws {
  let fm = FileManager.default
  guard !fm.fileExists(atPath: dir.appendingPathComponent("fixture-id.txt").path) else {
    throw Problem("do not downgrade a marked fixture to an unmarked diagnostic")
  }
  let output = EvidenceMode.unmarkedLibre.folder(dir)
  try fm.createDirectory(
    at: output, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
  let manifest = output.appendingPathComponent("session.json")
  guard !fm.fileExists(atPath: manifest.path) else {
    throw Problem("reference is already sealed; do not overwrite it")
  }
  let session = UnmarkedSession(sourceDigest: try fixtureDigest(in: dir), notBefore: start)
  let layout = try LibreOffice.render(
    Data(contentsOf: dir.appendingPathComponent("layout.docx")), operation: nil)
  let review = try LibreOffice.render(
    Data(contentsOf: dir.appendingPathComponent("review.docx")), operation: nil)
  guard session.sourceDigest == (try fixtureDigest(in: dir)) else {
    throw Problem("fixtures changed")
  }
  try measureLayout(layout, review: review, engine: .libre, dir: dir, mode: .unmarkedLibre)
  try JSONEncoder().encode(session).write(to: manifest, options: .withoutOverwriting)
  print("Prepared isolated LibreOffice reference for unmarked diagnostics only; no Word call.")
}
private func checkManualWord(layoutURL: URL, reviewURL: URL, dir: URL, unmarked: Bool) throws {
  let fm = FileManager.default
  let mode: EvidenceMode = unmarked ? .unmarkedWord : .manual
  let output = mode.folder(dir)
  try fm.createDirectory(
    at: output, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
  // None of these names are read by automatic --real or --compare.
  let resultName = unmarked ? "unmarked-layout-diagnostic.txt" : "engine-comparison-manual.txt"
  for name in [mode.stem + "-layout.json", resultName] {
    let stale = output.appendingPathComponent(name)
    if fm.fileExists(atPath: stale.path) { try fm.removeItem(at: stale) }
  }
  let layout = try Data(contentsOf: layoutURL)
  let review = try Data(contentsOf: reviewURL)
  let session: UnmarkedSession?
  if unmarked {
    let sealed = try JSONDecoder().decode(
      UnmarkedSession.self,
      from: Data(
        contentsOf: output.appendingPathComponent("session.json")))
    guard sealed.sourceDigest == (try fixtureDigest(in: dir)) else {
      throw Problem("unmarked source DOCX no longer matches the sealed reference")
    }
    session = sealed
  } else {
    session = nil
  }
  for bytes in [layout, review] {
    guard bytes.starts(with: "%PDF-".utf8), let pdf = PDFDocument(data: bytes),
      pdf.pageCount > 0, identifiesWord(pdf)
    else {
      throw Problem(
        "cannot verify a Microsoft Word PDF creator/producer in both files; export the two new DOCX files from Word, not LibreOffice or a PDF editor"
      )
    }
    if let session {
      guard
        let created = pdf.documentAttributes?[PDFDocumentAttribute.creationDateAttribute] as? Date,
        created >= session.notBefore, created <= Date().addingTimeInterval(300)
      else {
        throw Problem(
          "unmarked PDF creation date does not establish that it is from this session; not accepted even as current-run diagnostic evidence"
        )
      }
    }
  }
  try measureLayout(layout, review: review, engine: .word, dir: dir, mode: mode)
  try compareLayouts(in: dir, wordMode: mode)
}
// Identify precisely the generated DOCX bytes (including the review fixture), so that
// stale engine reports cannot be compared after the synthetic cases have changed.
private func fixtureDigest(in dir: URL) throws -> String {
  try ["layout.docx", "review.docx"].map { name in
    digest(try Data(contentsOf: dir.appendingPathComponent(name)))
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

private func verifyVisibleCohort(layout: LayoutMeasurements, review: LayoutMeasurements, id: String)
  throws
{
  _ = try layout.required("LAY" + id)
  _ = try review.required("REV" + id)
}

private func cohortNegativeControl() throws {
  func labeled(_ label: String) throws -> LayoutMeasurements {
    let bytes = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 300, height: 100)
    let ctx = CGContext(consumer: CGDataConsumer(data: bytes)!, mediaBox: &box, nil)!
    ctx.beginPDFPage(nil)
    ctx.textPosition = CGPoint(x: 10, y: 45)
    CTLineDraw(
      CTLineCreateWithAttributedString(
        NSAttributedString(
          string: label, attributes: [.font: NSFont.systemFont(ofSize: 13)])), ctx)
    ctx.endPDFPage()
    ctx.closePDF()
    return try LayoutMeasurements(bytes as Data)
  }
  let id = "0123456789ABCDEF"
  let layout = try labeled("LAY" + id)
  let review = try labeled("REV" + id)
  try verifyVisibleCohort(layout: layout, review: review, id: id)
  for (l, r, batch) in [(layout, review, "0123456789ABCDE0"), (review, layout, id)] {
    do {
      try verifyVisibleCohort(layout: l, review: r, id: batch)
      throw Problem("accepted a different or swapped fixture cohort")
    } catch let error as Problem where error.message.hasPrefix("missing visible probe:") {}
  }
  print("PASS stale PDFs and swapped layout/review roles cannot satisfy a fresh visible cohort")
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

private func measureLayout(
  _ bytes: Data, review: Data, engine: DocumentEngine, dir: URL,
  mode explicitMode: EvidenceMode? = nil
) throws {
  let layout = try LayoutMeasurements(bytes)
  let markup = try LayoutMeasurements(review)
  let mode: EvidenceMode = explicitMode ?? (engine == .word ? .word : .libre)
  let output = mode.folder(dir)
  let cohort = mode.unmarked ? "UNMARKED-DIAGNOSTIC-ONLY" : try cohortID(dir)
  // Neither unmarked mode is readable by automatic or marked-manual comparison.
  if !mode.unmarked {
    try verifyVisibleCohort(layout: layout, review: markup, id: cohort)
  }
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
  let version: String
  if mode == .manual || mode == .unmarkedWord {
    // Installed software isn't proof of which version generated a manually supplied PDF.
    version = "manual PDF; exporter build not attested"
  } else {
    let bundle: URL?
    switch engine {
    case .word:
      bundle = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.microsoft.Word")
    case .libre:
      bundle = LibreOffice.executable?.deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    }
    guard let bundle,
      let installed = Bundle(url: bundle)?.object(
        forInfoDictionaryKey: "CFBundleShortVersionString")
        as? String, !installed.isEmpty
    else { throw Problem("could not identify conversion engine version") }
    version = installed
  }
  let entries = (0..<markup.document.pageCount).reduce(0) {
    $0 + markup.document.page(at: $1)!.annotations.count
  }
  let facts = LayoutEvidence(
    engine: engine.rawValue, version: version, fixtureDigest: try fixtureDigest(in: dir),
    pages: layout.document.pageCount,
    reviewPages: markup.document.pageCount, mode: mode, cohort: cohort, layoutSHA256: digest(bytes),
    reviewSHA256: digest(review), probes: probes, optionalReview: optional,
    tableBreaks: breaks, fractionInk: ink, reviewAnnotations: entries)
  let encode = JSONEncoder()
  encode.outputFormatting = [.prettyPrinted, .sortedKeys]
  let stem = mode.stem
  try bytes.write(to: output.appendingPathComponent(stem + "-layout.pdf"), options: .atomic)
  if mode == .manual || mode == .reference || mode.unmarked {
    try review.write(to: output.appendingPathComponent(mode.reviewName), options: .atomic)
  }
  // Publish the success record last, after its inspectable rendering is safely on disk.
  try encode.encode(facts).write(
    to: output.appendingPathComponent(stem + "-layout.json"), options: .atomic)
  print(
    "LAYOUT engine=\(engine.rawValue) version=\(version) pages=\(facts.pages) tableBreaks=\(breaks) fractionInk=\(ink) knownFont=\(known.font) fallback=\(missing.font) markers=\(optional)"
  )
}

private func manualLibreMode(_ dir: URL) -> EvidenceMode {
  FileManager.default.fileExists(
    atPath: dir.appendingPathComponent("LibreOffice-reference-layout.json").path)
    ? .reference : .libre
}
private func readEvidence(_ mode: EvidenceMode, dir: URL) throws -> LayoutEvidence {
  let root = mode.folder(dir)
  let record = try JSONDecoder().decode(
    LayoutEvidence.self,
    from: Data(
      contentsOf: root.appendingPathComponent(mode.stem + "-layout.json")))
  let layout = try Data(contentsOf: root.appendingPathComponent(mode.stem + "-layout.pdf"))
  let review = try Data(contentsOf: root.appendingPathComponent(mode.reviewName))
  guard record.mode == mode, record.layoutSHA256 == digest(layout),
    record.reviewSHA256 == digest(review)
  else {
    throw Problem("engine evidence is mislabeled or its PDF files have changed")
  }
  return record
}
private func compareLayouts(in dir: URL, wordMode: EvidenceMode = .word) throws {
  let unmarked = wordMode == .unmarkedWord
  let manual = wordMode == .manual
  let w = try readEvidence(wordMode, dir: dir)
  let l = try readEvidence(
    unmarked ? .unmarkedLibre : (manual ? manualLibreMode(dir) : .libre), dir: dir)
  let expected = unmarked ? "UNMARKED-DIAGNOSTIC-ONLY" : try cohortID(dir)
  guard w.engine == DocumentEngine.word.rawValue, l.engine == DocumentEngine.libre.rawValue,
    w.layoutSHA256 != l.layoutSHA256, w.reviewSHA256 != l.reviewSHA256,
    w.cohort == l.cohort, w.cohort == expected,
    w.fixtureDigest == l.fixtureDigest, w.fixtureDigest == (try fixtureDigest(in: dir))
  else {
    throw Problem("engine evidence does not match the current pair of DOCX fixtures")
  }
  let required = [
    "KNOWNFONT41", "MISSINGFONT42", "MATHLEFT17", "MATHRIGHT19", "LROW01",
    "RROW01", "LROW18", "RROW18", "LROW36", "RROW36", "FONT42", "NEW44", "ANCHOR55", "PAGE66",
  ]
  var report = [
    unmarked
      ? "UNMARKED DIAGNOSTIC ONLY. The PDF has no unique visible cohort; not proof of this batch or an automatic Word conversion."
      : (manual
        ? "MANUAL WORD EXPORT ONLY; this is not a successful automatic Word conversion."
        : "AUTOMATIC WORD AND LIBREOFFICE EXPORTS"),
    "Visible fixture cohort: \(w.cohort)",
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
    to: wordMode.folder(dir).appendingPathComponent(
      unmarked
        ? "unmarked-layout-diagnostic.txt"
        : (manual ? "engine-comparison-manual.txt" : "engine-comparison.txt")),
    atomically: true, encoding: .utf8)
  if unmarked {
    print("已核对未标记样稿的可见版面；无法从 PDF 证明本次批次，不作自动或手工正式验收")
  } else if manual {
    print("PASS 手工 Word PDF / LibreOffice 可见区域对照；仅验证版面，不代表 Word 自动导出通过")
  } else {
    print("PASS Word \(w.version) / LibreOffice \(l.version) 可见区域对照；差异保留，不宣称像素完全一致")
  }
}
