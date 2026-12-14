import PDFKit

@main struct WordCheck {
  static func main() throws {
    let fm = FileManager.default
    let testDir = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent(
      "build/word-test")
    let source = testDir.appendingPathComponent("中文排版.docx")
    let real = CommandLine.arguments.contains("--real")
    let useLibre = CommandLine.arguments.contains("--libre")
    if real || useLibre {
      let engine: DocumentEngine = useLibre ? .libre : .word
      let stem = useLibre ? "LibreOffice" : "Output"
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
      let faces = Plan(counts: [2], options: layout).faces
      let sheet = try Renderer.pdf([Source(doc)], faces, layout)
      precondition(PDFDocument(data: sheet)?.pageCount == 1)
      print("PASS", engine.rawValue, "真实导出、缓存及拼版")
      return
    }
    let work = testDir.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: work, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: work) }
    let original = work.appendingPathComponent("测试.docx")
    try fm.copyItem(at: source, to: original)
    let temp = work.appendingPathComponent("temp")
    var busy = false
    var calls = 0
    var libreCalls = 0
    let converter = WordConverter(
      folder: temp,
      libre: { _ in
        libreCalls += 1
        return try Data(contentsOf: URL(fileURLWithPath: "build/Sample-8.pdf"))
      }
    ) { args in
      if busy { return "busy" }
      if args.count == 1 { return "free" }
      calls += 1
      precondition(args[1] != original.path)
      try fm.copyItem(atPath: "build/Sample-16.pdf", toPath: args[2])
      return "converted"
    }
    let result = try converter.convert(original)
    let again = try converter.convert(original)
    precondition(calls == 1 && again.reused)
    let lo = try converter.convert(original, engine: .libre)
    let lo2 = try converter.convert(original, engine: .libre)
    precondition(
      libreCalls == 1 && !lo.reused && lo2.reused && lo.reference.engine == .libre
        && lo.pdf != result.pdf)
    let wordAgain = try converter.convert(original)
    precondition(wordAgain.reused && wordAgain.pdf == result.pdf)
    let failure = WordConverter(
      folder: temp,
      invoke: { args in
        if args.count == 1 { return "free" }
        throw Problem("Word unavailable")
      })
    do {
      _ = try failure.convert(original)
      fatalError()
    } catch is WordExportFailure {}
    let blocked = WordConverter(folder: temp, invoke: { _ in "busy" })
    do {
      _ = try blocked.convert(original)
      fatalError()
    } catch is WordExportFailure { fatalError() } catch {}
    busy = true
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
    busy = false
    var data = try Data(contentsOf: original)
    data.append(0)
    try data.write(to: original)
    do {
      try converter.verify(result.reference)
      fatalError()
    } catch { precondition(error.localizedDescription.contains("已更改")) }
    _ = try converter.convert(original)
    let files = try fm.contentsOfDirectory(atPath: temp.path)
    precondition(calls == 2 && files.isEmpty)
    print("PASS Word 缓存、占用、文件变更和副本清理")
  }
}
