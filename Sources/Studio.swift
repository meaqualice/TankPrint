import PDFKit
import SwiftUI
import UniformTypeIdentifiers

enum Spool {
  static func run(_ executable: String, _ args: [String]) throws -> String {
    let p = Process()
    let pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/" + executable)
    p.arguments = args
    p.standardOutput = pipe
    p.standardError = pipe
    p.environment = ["LC_ALL": "C", "PATH": "/usr/bin:/bin"]
    try p.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    guard p.terminationStatus == 0 else { throw Problem(text.isEmpty ? "打印服务不可用" : text) }
    return text
  }
  static func arguments(queue: String, file: URL, options: Options) -> [String] {
    ["-d", queue, "-t", "TankPrint", "-n", "1"] + options.arguments.flatMap { ["-o", $0] } + [
      file.path
    ]
  }
  static func send(_ data: Data, _ o: Options, queue: String) throws -> String {
    guard PrinterService.list().contains(where: { $0.id == queue && $0.available }) else {
      throw Problem("所选打印队列已移除、停用或不接收任务，请检查系统打印设置。")
    }
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(
      at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appendingPathComponent("TankPrint.pdf")
    try data.write(to: file)
    return try run("lp", arguments(queue: queue, file: file, options: o))
  }
}

@MainActor final class Studio: ObservableObject {
  @Published var printers: [Printer] = []
  @Published private(set) var queue = UserDefaults.standard.string(forKey: "printQueue") ?? ""
  @Published var deviceState: DeviceState = .checking
  @Published var refreshing = false
  private var generation = 0
  private var backQueue = ""
  var printer: Printer? { printers.first { $0.id == queue } }
  var printerTitle: String { printer?.title ?? "未选择打印机" }
  var canSubmit: Bool { canPrint && printer?.available == true && deviceState != .refusing }
  func selectPrinter(_ id: String) {
    guard !busy, back == nil, !confirm, printers.contains(where: { $0.id == id }) else { return }
    queue = id
    UserDefaults.standard.set(id, forKey: "printQueue")
    report = ""
    note = ""
    refreshPrinters()
  }
  func refreshPrinters(automatic: Bool = false) {
    if automatic && refreshing { return }
    generation += 1
    let request = generation
    refreshing = true
    if !automatic { deviceState = .checking }
    Task {
      let list = await Task.detached(priority: .utility) { PrinterService.list() }.value
      guard request == generation else { return }
      if queue.isEmpty { queue = Printer.preferred(list, saved: "") }
      printers = list
      guard let selected = printer else {
        deviceState = .unknown
        refreshing = false
        report = ""
        return
      }
      let state = await Task.detached(priority: .utility) { PrinterService.probe(selected) }.value
      guard request == generation, selected.id == queue else { return }
      deviceState = state
      refreshing = false
    }
  }
  @Published var engine =
    DocumentEngine(rawValue: UserDefaults.standard.string(forKey: "docxEngine") ?? "") ?? .word
  {
    didSet { UserDefaults.standard.set(engine.rawValue, forKey: "docxEngine") }
  }
  @Published var docs = [Source]()
  @Published var o = Options() { didSet { index = 0 } }
  @Published var index = 0
  @Published var copies = 1
  @Published var tab = 0
  @Published var quick = false
  @Published var advanced = false
  @Published var pageMode: PageMode = .all { didSet { index = 0 } }
  @Published var rangeText = "" { didSet { index = 0 } }
  var only: Bool { pageMode == .single }
  var total: Int { counts.reduce(0, +) }
  var rangeError: String? {
    guard pageMode == .ranges, !docs.isEmpty else { return nil }
    do {
      _ = try PageRanges.parse(rangeText, total: total)
      return nil
    } catch { return error.localizedDescription }
  }
  var chosen: IndexSet? {
    guard pageMode == .ranges else { return nil }
    return (try? PageRanges.parse(rangeText, total: total)) ?? IndexSet()
  }
  var canPrint: Bool { !docs.isEmpty && rangeError == nil && focus != nil }
  var isBack: Bool {
    let list = faces
    guard list.indices.contains(index) else { return false }
    return list.prefix(index).filter { $0.doc == list[index].doc }.count % 2 == 1
  }
  @Published var boundary = false
  @Published var zoom = 1.0
  @Published var note = ""
  @Published var error = ""
  @Published var report = ""
  @Published var history = [String]()
  @Published var showFiles = false
  @Published var savePreset = false
  @Published var confirm = false
  @Published var busy = false
  @Published var back: Data?
  var lockedOptions = Options()
  @Published var presets = Preset.standard {
    didSet { UserDefaults.standard.set(try? JSONEncoder().encode(presets), forKey: "presets") }
  }
  @Published var defaultName = "日常文档" {
    didSet { UserDefaults.standard.set(defaultName, forKey: "defaultName") }
  }
  @Published var reverse = true { didSet { UserDefaults.standard.set(reverse, forKey: "reverse") } }
  init() {
    let d = UserDefaults.standard
    if let data = d.data(forKey: "presets"),
      let list = try? JSONDecoder().decode([Preset].self, from: data), !list.isEmpty,
      list.allSatisfy({ $0.settings.valid })
    {
      presets = list
    }
    defaultName = d.string(forKey: "defaultName") ?? "日常文档"
    reverse = d.object(forKey: "reverse") as? Bool ?? true
    o = presets.first { $0.name == defaultName }?.settings ?? Options()
  }
  var counts: [Int] { docs.map { $0.document.pageCount } }
  var faces: [Face] {
    var layout = o
    if only { layout.up = 1 }
    return Plan(counts: counts, options: layout, selection: chosen).faces
  }
  var focus: Face? {
    let f = faces
    return f.indices.contains(index) ? f[index] : nil
  }
  var plan: Plan {
    let selected = only ? focus.map { ($0.doc, $0.pages[0]) } : nil
    return Plan(
      counts: counts, options: o, copies: copies, current: selected, reverse: reverse,
      selection: chosen)
  }
  var selection: String { presets.first { $0.settings == o }?.name ?? "" }
  var summary: String {
    if let chosen { return "已选 \(chosen.count) 页 · \(copies) 份 · \(plan.fronts.count) 张纸" }
    return "\(only ? 1:docs.count) 个文件 · \(copies) 份 · \(plan.fronts.count) 张纸"
  }
  func attempt(_ block: () throws -> Void) {
    do { try block() } catch { self.error = error.localizedDescription }
  }
  func load(_ urls: [URL], external: Bool = false) {
    guard !busy && back == nil else {
      error = "请先完成当前打印任务。"
      return
    }
    let word = urls.contains { $0.pathExtension.lowercased() == "docx" }
    if word {
      busy = true
      showFiles = false
      note = "正在检查 DOCX 文档…"
      let preferred = engine
      Task {
        defer { busy = false }
        var added = [Source]()
        var hits = 0
        do {
          for (i, url) in urls.enumerated() {
            if url.pathExtension.lowercased() == "docx" {
              note = "\(preferred.rawValue) 转换中（\(i+1)/\(urls.count)）"
              let result: WordResult
              do {
                result = try await Task.detached {
                  try WordConverter.shared.convert(url, engine: preferred)
                }.value
              } catch let error as WordExportFailure {
                guard LibreOffice.executable != nil else { throw error }
                let alert = NSAlert()
                alert.messageText = "改用 LibreOffice 打开《\(url.lastPathComponent)》？"
                alert.informativeText = error.reason + "\n\n仅本文件切换引擎，分页和排版可能变化。请在打印前检查预览。"
                alert.addButton(withTitle: "使用 LibreOffice")
                alert.addButton(withTitle: "取消导入").keyEquivalent = "\u{1b}"
                guard alert.runModal() == .alertFirstButtonReturn else {
                  note = "已取消本批导入"
                  return
                }
                note = "正在使用 LibreOffice 转换…"
                result = try await Task.detached {
                  try WordConverter.shared.convert(url, engine: .libre)
                }.value
              }
              guard let pdf = PDFDocument(data: result.pdf) else { throw Problem("无法读取转换结果。") }
              var source = Source(pdf, name: url.lastPathComponent)
              source.word = result.reference
              added.append(source)
              if result.reused { hits += 1 }
            } else {
              added.append(try Source(url: url))
            }
          }
          accept(added, external: external)
          note = hits > 0 ? "已复用 \(hits) 份 DOCX 缓存" : "DOCX 转换完成"
          if added.contains(where: { $0.word?.engine == .libre }) { note = "LibreOffice · 请核对分页" }
        } catch {
          self.error = error.localizedDescription
          note = "导入未完成"
        }
      }
      return
    }
    var added = [Source]()
    for url in urls { attempt { added.append(try Source(url: url)) } }
    accept(added, external: external)
  }
  private func accept(_ added: [Source], external: Bool) {
    guard !added.isEmpty else { return }
    // A print-dialog job must never include earlier documents.
    if external || quick {
      docs = added
      quick = true
    } else {
      docs += added
    }
    tab = 0
    index = 0
    pageMode = .all
    rangeText = ""
    copies = 1
    note = ""
  }
  func open() {
    let p = NSOpenPanel()
    p.allowedContentTypes = [
      .pdf, .jpeg, .png, .heic, .tiff,
      UTType(filenameExtension: "docx")
        ?? UTType(importedAs: "org.openxmlformats.wordprocessingml.document"),
    ]
    p.allowsMultipleSelection = true
    if p.runModal() == .OK { load(p.urls) }
  }
  func sample() {
    attempt {
      var box = CGRect(x: 0, y: 0, width: 595, height: 842)
      let data = NSMutableData()
      guard let ctx = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil) else {
        throw Problem("无法创建样稿")
      }
      for i in 1...32 {
        ctx.beginPDFPage(nil)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        let blue = NSColor(srgbRed: 0.06, green: 0.22, blue: 0.32, alpha: 1)
        func text(_ s: String, _ y: CGFloat, _ n: CGFloat) {
          (s as NSString).draw(
            at: NSPoint(x: 42, y: y),
            withAttributes: [
              .font: NSFont.systemFont(ofSize: n, weight: .medium), .foregroundColor: blue,
            ])
        }
        text("COASTAL     /     FIELD NOTES                                     VOL.  01", 772, 14)
        text("海岸观察手记", 675, 46)
        text(String(format: "岛屿与潮汐    /    第 %02d 页", i), 627, 18)
        ctx.saveGState()
        ctx.clip(to: CGRect(x: 42, y: 195, width: 511, height: 396))
        let grad = CGGradient(
          colorsSpace: CGColorSpaceCreateDeviceRGB(),
          colors: [NSColor.systemTeal.cgColor, NSColor.systemOrange.cgColor] as CFArray,
          locations: nil)!
        ctx.drawLinearGradient(
          grad, start: CGPoint(x: 0, y: 591), end: CGPoint(x: 0, y: 260),
          options: .drawsAfterEndLocation)
        ctx.setFillColor(NSColor(srgbRed: 1, green: 0.94, blue: 0.73, alpha: 1).cgColor)
        ctx.fillEllipse(in: CGRect(x: 390 - i * 8, y: 409, width: 82, height: 82))
        for k in 0...3 {
          ctx.beginPath()
          ctx.move(to: CGPoint(x: 0, y: 170))
          for x in stride(from: 0, through: 600, by: 3) {
            let y =
              365 - Double(k) * 46 + sin(Double(x) / 88 + Double(i + k)) * 43 + cos(Double(x) / 43)
              * 10
            ctx.addLine(to: CGPoint(x: Double(x), y: y))
          }
          ctx.addLine(to: CGPoint(x: 600, y: 170))
          ctx.setFillColor(blue.withAlphaComponent(0.35 + Double(k) * 0.2).cgColor)
          ctx.fillPath()
        }
        ctx.restoreGState()
        text("沿着岸线，观察海面、山脊与天空之间变化的光影。", 123, 17)
        text(
          String(
            format:
              "FIELD JOURNAL                                                        %02d / 32", i),
          53, 14)
        NSGraphicsContext.restoreGraphicsState()
        ctx.endPDFPage()
      }
      ctx.closePDF()
      guard let pdf = PDFDocument(data: data as Data) else { throw Problem("样稿生成失败") }
      pageMode = .all
      rangeText = ""
      index = faces.count
      docs.append(Source(pdf, name: "海岸观察手记.pdf"))
      tab = 0

    }
  }
  func exportPDF() {
    guard canPrint else { return }
    let panel = NSSavePanel()
    panel.allowedContentTypes = [.pdf]
    panel.nameFieldStringValue = "TankPrint.pdf"
    guard panel.runModal() == .OK, let url = panel.url else { return }
    attempt {
      let output = only ? plan.fronts.prefix(1).map { $0 } : faces
      try Renderer.pdf(docs, output, o).write(to: url, options: .atomic)
      note = "已导出一份按阅读顺序拼版的 PDF"
    }
  }
  func printJob() {
    guard !busy, back != nil || canSubmit else {
      error = "请先选择可用的打印队列。"
      return
    }
    let target = back == nil ? queue : backQueue
    busy = true
    let pending = back
    let opts = pending == nil ? o : lockedOptions
    let job = plan
    let sources = docs
    note = "正在准备打印…"
    Task {
      do {
        let result = try await Task.detached(priority: .userInitiated) {
          () throws -> (String, Data?) in
          for id in Set(job.faces.map { $0.doc }) {
            if let ref = sources[id].word { try WordConverter.shared.verify(ref) }
          }
          if let pending { return (try Spool.send(pending, opts, queue: target), nil) }
          let front = try Renderer.pdf(sources, job.fronts, opts)
          let back = job.backs.isEmpty ? nil : try Renderer.pdf(sources, job.backs, opts)
          return (try Spool.send(front, opts, queue: target), back)
        }.value
        lockedOptions = opts
        backQueue = target
        back = result.1
        note = "已提交至系统队列"
        history.insert(Date().formatted() + "  " + target + "  " + result.0, at: 0)
      } catch {
        self.error = error.localizedDescription
        note = "提交失败，请检查系统队列后再试"
      }
      busy = false
    }
  }
  func service() {
    attempt {
      let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
        "Library/PDF Services")
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let target = folder.appendingPathComponent("TankPrint")
      guard !FileManager.default.fileExists(atPath: target.path) else {
        throw Problem("已有同名入口，未覆盖。")
      }
      let data = try Bundle.main.bundleURL.bookmarkData(
        options: .suitableForBookmarkFile, includingResourceValuesForKeys: nil, relativeTo: nil)
      try URL.writeBookmarkData(data, to: target)
      note = "已添加 PDF 菜单入口"
    }
  }
}
