import PDFKit

private func whiteSource(_ pages: Int = 5) -> Source {
  var box = CGRect(x: 0, y: 0, width: 120, height: 160)
  let data = NSMutableData()
  let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
  for _ in 1...pages {
    context.beginPDFPage(nil)
    context.setFillColor(gray: 1, alpha: 1)
    context.fill(box)
    context.endPDFPage()
  }
  context.closePDF()
  return Source(PDFDocument(data: data as Data)!)
}

// A white original still occupies its cell. Rasterize the actual output,
// checking every dark pixel, including pixels outside the printable area.
private func checkInk(_ url: URL, _ o: Options, marks: Set<Int>, count: Int) {
  let pdf = CGPDFDocument(url as CFURL)!
  precondition(pdf.numberOfPages == count)
  for scale: CGFloat in [1, 3] {
    let w = Int(ceil(o.size.width * scale))
    let h = Int(ceil(o.size.height * scale))
    let bitmap = CGContext(
      data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
    bitmap.scaleBy(x: scale, y: scale)
    for index in 1...count {
      bitmap.setFillColor(gray: 1, alpha: 1)
      bitmap.fill(CGRect(x: 0, y: 0, width: w, height: h))
      bitmap.drawPDFPage(pdf.page(at: index)!)
      let pixels = bitmap.data!.assumingMemoryBound(to: UInt8.self)
      var dark = 0
      for i in 0..<(w * h) where pixels[i] < 220 {
        let point = CGPoint(
          x: (CGFloat(i % w) + 0.5) / scale,
          y: (CGFloat(h - 1 - i / w) + 0.5) / scale)
        precondition(
          o.area.contains(point) && point.x - o.area.minX < 6 && point.y - o.area.minY < 6,
          "ink point \(point) area \(o.area) page \(index) scale \(scale) color \(o.color) marks \(marks) value \(pixels[i])"
        )
        if pixels[i] < 128 { dark += 1 }
      }
      precondition(marks.contains(index) ? (1...Int(9 * scale * scale)).contains(dark) : dark == 0)
    }
  }
}

private func checkPadding(_ source: Source) throws {
  let files = try PrintFiles()
  defer { withExtendedLifetime(files) {} }
  for (color, fit, landscape) in [(0, 0, false), (1, 1, true), (2, 2, false)] {
    var o = Options(color: color, duplex: 1, up: 2, landscape: landscape, fit: fit)
    o.stock = Paper(
      id: "asymmetric", width: 6000, height: 8000,
      margins: .init(left: 350, bottom: 620, right: 130, top: 240))
    for policy in [BlankPolicy.blank, .mark] {
      let plan = DuplexPlanner(
        counts: [5], options: o, copies: 2, rotateSecond: true, padding: policy)
      precondition(plan.blanks == 2 && plan.first[0].isPadding && !plan.second[0].isPadding)
      let stats = RenderStatistics()
      try Renderer.write([source], plan.first, o, to: files.front, statistics: stats)
      try Renderer.write([source], plan.second, o, to: files.back, statistics: stats)
      checkInk(files.front, o, marks: policy == .mark ? [1, 3] : [], count: 4)
      checkInk(files.back, o, marks: [], count: 4)
      precondition(stats.sourceFaces == 3 && stats.writtenFaces == 8)
    }
    o.setMode(.booklet, autoShort: true)
    o.duplex = 4
    let book = DuplexPlanner(counts: [1], options: o, padding: .mark)
    precondition(book.first[1].isPadding && book.blanks == 1)
    try Renderer.write([source], book.first, o, to: files.front)
    checkInk(files.front, o, marks: [2], count: 2)
    try Renderer.write([source], book.faces, o, to: files.back)
    checkInk(files.back, o, marks: [], count: 2)
  }
  print("PASS P2 完整补白微标记、源白页、局部空格、导出、灰度及二值与非对称边距像素")
}

private final class Capacity: @unchecked Sendable {
  private let lock = NSLock()
  private var left = Int.max
  private var last: URL?
  func allow(_ n: Int) { lock.withLock { left = n } }
  var directory: URL? { lock.withLock { last } }
  var space: PrintSpace {
    PrintSpace { [self] directory in
      lock.withLock {
        last = directory
        if left == 0 { return 0 }
        left -= 1
        return Int.max
      }
    }
  }
}

@MainActor func checkPrintResources() async throws {
  let source = whiteSource()
  try checkPadding(source)
  let suite = "TankPrint.resources." + UUID().uuidString
  let defaults = UserDefaults(suiteName: suite)!
  let context = WorkspaceContext(defaults: defaults)
  let root = try PrintFiles()
  defer {
    defaults.removePersistentDomain(forName: suite)
    withExtendedLifetime(root) {}
  }
  let capacity = Capacity()
  let store = RecoveryStore(
    folder: root.folder.appendingPathComponent("pending"), space: capacity.space)
  var submissions = [Int]()
  func studio(_ queue: String) -> Studio {
    let value = Studio(
      recovery: store, initialQueue: queue, context: context, readJobs: { _ in QueueSnapshot() },
      send: { request, file in
        precondition(request.deviceCopies == 1 && request.padding == .mark)
        submissions.append(CGPDFDocument(file as CFURL)!.numberOfPages)
        return Int32(submissions.count)
      })
    value.printers = [
      Printer(
        id: queue, name: queue, isDefault: true, paused: false,
        accepting: true, reportedOffline: false, network: false)
    ]
    value.docs = [source]
    value.o = Options(color: 0, duplex: 1)
    value.copies = 3
    value.installCapabilities(PrinterCapabilities(maxCopies: 1))
    return value
  }
  let s = studio("A")
  let peer = studio("A")
  let other = studio("B")
  let old = s.reviewSnapshot()
  precondition(s.padding == .blank && old.plan.padding == .blank)
  peer.padding = .mark
  precondition(s.padding == .mark && other.padding == .blank && old.inputs != s.reviewInputs)
  precondition(WorkspaceSettings(defaults: defaults).markedQueues == ["A"])
  s.printReviewed(old)
  precondition(!s.busy && !s.error.isEmpty && submissions.isEmpty)
  let plan = s.plan
  precondition(plan.blanks == 3 && plan.first.count == 9 && plan.second.count == 9)
  var supported = s.capabilities
  supported.fromQueue = true
  supported.canDisableBlankSkipping = true
  var request = s.submission
  request.profile = supported
  let allowed = try request.checkedArguments(supported)
  precondition(allowed.contains("skip-blank-pages=false"))
  supported.canDisableBlankSkipping = nil
  do {
    _ = try request.checkedArguments(supported)
    fatalError("Accepted a disappeared skip-white option")
  } catch SubmissionBlock.changed {}
  print("PASS P2 按队列保存补白、跨窗口失效、参数消失时拒发")

  let budget = try PrintBudget(plan)
  precondition(
    budget.cache > 0 && budget.second == budget.first && budget.resume > 0
      && budget.recovery > budget.second && budget.atomic > 0)
  do {
    _ = try PrintBudget.sum(Int.max, 1)
    fatalError()
  } catch PrintSpaceError.overflow {}
  do {
    _ = try PrintBudget.product(Int.max, 2)
    fatalError()
  } catch PrintSpaceError.overflow {}
  let short = PrintSpace { _ in budget.peak + PrintBudget.reserve - 1 }
  do {
    try short.checkStart(plan, work: root.folder, recovery: store.folder)
    fatalError("Insufficient capacity accepted")
  } catch PrintSpaceError.low {}

  // Inject ENOSPC before preparation and during first-set rendering.
  for n in [0, 3] {
    capacity.allow(n)
    s.error = ""
    s.printJob()
    try await idle(s)
    precondition(
      s.error == PrintSpaceError.low.localizedDescription && submissions.isEmpty && !store.exists)
    precondition(!FileManager.default.fileExists(atPath: capacity.directory!.path))
  }
  let scratch = try PrintFiles()
  defer { withExtendedLifetime(scratch) {} }
  for cancel in [false, true] {
    capacity.allow(Int.max)
    let worker = Task.detached {
      try Renderer.write(
        [source], plan.first, plan.options, to: scratch.front, space: capacity.space
      ) { count in
        if count == 2 {
          if cancel { withUnsafeCurrentTask { $0?.cancel() } } else { capacity.allow(0) }
        }
      }
    }
    do {
      try await worker.value
      fatalError("Expected interrupted expansion")
    } catch is CancellationError { precondition(cancel) } catch PrintSpaceError.low {
      precondition(!cancel)
    }
    let remaining = try FileManager.default.contentsOfDirectory(atPath: scratch.folder.path)
    precondition(remaining.isEmpty)
  }
  capacity.allow(Int.max)
  let pair = try scratch.render(plan, sources: [source], store: store)!
  capacity.allow(1)
  do {
    _ = try store.stage(pair, s.submission)
    fatalError()
  } catch PrintSpaceError.low {}
  let leftovers = try FileManager.default.contentsOfDirectory(atPath: root.folder.path)
  precondition(leftovers.isEmpty && submissions.isEmpty)

  capacity.allow(Int.max)
  s.error = ""
  s.printJob()
  try await idle(s)
  precondition(submissions == [9] && store.exists)
  let record = try store.read()
  precondition(record.pages == 9 && record.request.padding == .mark)
  s.applyJobStates(["A": [1: .completed]], to: [s.frontJob!.id])
  peer.padding = .blank
  capacity.allow(0)
  do {
    _ = try store.restore()
    fatalError()
  } catch PrintSpaceError.low {}
  s.printJob(verified: true)
  try await idle(s)
  let retained = try store.read()
  precondition(submissions == [9] && !retained.sendingBack && retained.taskID == record.taskID)
  capacity.allow(Int.max)
  _ = try store.restore()
  s.printJob(verified: true)
  try await idle(s)
  precondition(submissions == [9, 9])
  s.applyJobStates(["A": [2: .completed]], to: [s.backJob!.id])
  precondition(!store.exists)
  s.padding = .mark
  s.docs = [whiteSource(32)]
  s.copies = 99
  s.printJob()
  try await idle(s)
  precondition(submissions == [9, 9, 1584] && store.exists)
  s.applyJobStates(["A": [3: .completed]], to: [s.frontJob!.id])
  s.printJob(verified: true)
  try await idle(s)
  precondition(submissions == [9, 9, 1584, 1584])
  s.applyJobStates(["A": [4: .completed]], to: [s.backJob!.id])
  precondition(!store.exists)
  print("PASS P2 32 页 × 99 份，设备只支持 1 份，两趟各 1584 面")
  print("PASS P2 空间估算与溢出、低空间拒发、展开取消清理、恢复保留及 1 次翻纸 2 次提交")
}
