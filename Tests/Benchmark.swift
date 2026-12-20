import PDFKit

@main struct Benchmark {
  @MainActor static func main() async throws {
    let args = CommandLine.arguments
    if args[1] == "preview" {
      try await preview(args[2])
      return
    }
    let studio = Studio(
      recovery: RecoveryStore(
        folder: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)))
    studio.sample()
    let options = Options(color: 1, quality: args[1] == "600" ? 2 : 1, duplex: Int(args[2])!)
    let plan = DuplexPlanner(
      counts: studio.counts, options: options, copies: Int(args[3])!,
      documents: studio.docs.map(\.id))
    precondition(plan.first.count + plan.second.count == 32 * (options.manual ? plan.copies : 1))
    let sources = studio.docs
    let budget = try PrintBudget(plan)
    func now() -> Double { ProcessInfo.processInfo.systemUptime }
    let start = now()
    var previous = start
    var longest = 0.0
    func tick() {
      let t = now()
      longest = max(longest, t - previous)
      previous = t
    }
    let monitor = Task { @MainActor in
      while !Task.isCancelled {
        try? await Task.sleep(for: .milliseconds(5))
        tick()
      }
    }
    defer { monitor.cancel() }
    let values = try await Task.detached(priority: .userInitiated) {
      let files = try PrintFiles()
      defer { withExtendedLifetime(files) {} }
      let store = RecoveryStore(folder: files.folder.appendingPathComponent("pending"))
      let stats = RenderStatistics()
      var peak = 0
      func sample() throws {
        let fm = FileManager.default
        var bytes = 0
        for folder in [files.folder, store.directory(plan.task)]
        where fm.fileExists(atPath: folder.path) {
          for url in try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
          where url != store.folder && !url.hasDirectoryPath {
            bytes += try PrintSpace.size(url)
          }
        }
        peak = max(peak, bytes)
      }
      stats.observeFiles = { try sample() }
      let pair = try files.render(plan, sources: sources, store: store, statistics: stats)
      let bytes =
        try PrintSpace.size(files.front) + (plan.twoPass ? PrintSpace.size(files.back) : 0)
      if plan.twoPass {
        let record = try store.stage(
          pair!,
          Submission(
            queue: "Benchmark", options: options,
            copies: plan.copies))
        precondition(record.pages == plan.sheets)
        try sample()
      }
      return (bytes, peak, stats.sourceFaces, stats.writtenFaces)
    }.value
    tick()
    monitor.cancel()
    let elapsed = now() - start
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    precondition(values.2 == 32 && values.3 == plan.first.count + plan.second.count)
    precondition(values.1 >= values.0 && values.1 <= budget.peak)
    if options.manual && plan.copies == 99 {
      precondition(plan.first.count == 1584 && plan.second.count == 1584)
    }

    // Cancel a separate, live preparation after the first expensive face.
    // Include unwinding the PDF writer and removing the task directory.
    let (events, signal) = AsyncStream<URL>.makeStream()
    let cancel = Task.detached {
      defer { signal.finish() }
      let files = try PrintFiles()
      let stats = RenderStatistics()
      stats.firstRender = { signal.yield(files.folder) }
      let store = RecoveryStore(folder: files.folder.appendingPathComponent("pending"))
      try files.render(plan, sources: sources, store: store, statistics: stats)
    }
    var iterator = events.makeAsyncIterator()
    guard let directory = await iterator.next() else { throw Problem("No cancellation sample") }
    let requested = now()
    cancel.cancel()
    do {
      try await cancel.value
      fatalError("Cancellation missed the active render")
    } catch is CancellationError {}
    let latency = now() - requested
    precondition(!FileManager.default.fileExists(atPath: directory.path))
    print(
      args[1], args[2], args[3], plan.sheets, usage.ru_maxrss, values.0,
      String(format: "%.3f", elapsed), values.1, budget.peak, values.2, values.3,
      String(format: "%.2f %.2f", longest * 1000, latency * 1000))
  }

  // Measure through the first rendered preview, not just the import worker.
  // Each scenario runs in a new process to isolate the RSS high-water mark.
  @MainActor static func preview(_ mode: String) async throws {
    let temp = try PrintFiles()
    defer { withExtendedLifetime(temp) {} }
    let printer = Printer(
      id: "Slow", name: "Slow", isDefault: true, paused: false,
      accepting: true, reportedOffline: false, network: false)
    let transport = PrintTransport(
      list: { [printer] },
      inspect: { _ in
        Thread.sleep(forTimeInterval: 0.8)
        return (.ready, PrinterCapabilities(fromQueue: true))
      }, spool: { _, _, _ in fatalError("Benchmark must not submit jobs") })
    let s = Studio(
      recovery: RecoveryStore(folder: temp.folder.appendingPathComponent("Bench")),
      initialQueue: printer.id, transport: transport)
    s.o = Options(color: 0)
    var urls: [URL] = []
    if mode == "pdf" {
      var box = CGRect(x: 0, y: 0, width: 595, height: 842)
      let pdf = CGContext(temp.front as CFURL, mediaBox: &box, nil)!
      for n in 0..<10000 {
        pdf.beginPDFPage(nil)
        pdf.fill(CGRect(x: n % 500, y: 40, width: 60, height: 300))
        pdf.endPDFPage()
      }
      pdf.closePDF()
      urls = [temp.front]
    } else if mode == "photos" {
      let bitmap = CGContext(
        data: nil, width: 2400, height: 1600,
        bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
      for index in 0..<12 {
        try autoreleasepool {
          for x in 0..<2400 {
            bitmap.setFillColor(
              red: CGFloat(x % 100) / 100, green: CGFloat(index) / 12,
              blue: 0.5, alpha: 1)
            bitmap.fill(CGRect(x: x, y: 0, width: 1, height: 1600))
          }
          let rep = NSBitmapImageRep(cgImage: bitmap.makeImage()!)
          let url = temp.folder.appendingPathComponent("\(index).jpg")
          try rep.representation(using: .jpeg, properties: [:])!.write(to: url)
          urls.append(url)
        }
      }
    } else {
      s.docs = [try TestCharts.make(calibration: true)]
    }
    func now() -> Double { ProcessInfo.processInfo.systemUptime }
    let start = now()
    var previous = start
    var longest = 0.0
    var ticks = 0
    func record() {
      let t = now()
      longest = max(longest, t - previous)
      previous = t
      ticks += 1
    }
    let monitor = Task { @MainActor in
      while !Task.isCancelled {
        do { try await Task.sleep(for: .milliseconds(5)) } catch { return }
        record()
      }
    }
    defer { monitor.cancel() }
    if mode == "queue" { s.refreshPrinters() } else { s.load(urls) }
    while s.busy {
      guard now() - start < 60 else { throw Problem("Import timeout \(mode)") }
      try await Task.sleep(for: .milliseconds(2))
    }
    guard let request = s.previewRequests().first, s.error.isEmpty, s.importReview == nil
    else { throw Problem("Preview failed \(mode): \(s.error)") }
    let page = try await s.previewCache.render(request)
    precondition(PDFDocument(data: page)?.pageCount == 1)
    let ready = now()
    let count = s.planBuilds
    for _ in 0..<50 {
      _ = s.summary
      _ = s.previewRequests()
      _ = s.plan
    }
    precondition(s.planBuilds == count)
    while s.refreshing {
      guard now() - start < 10 else { throw Problem("Printer timeout") }
      try await Task.sleep(for: .milliseconds(5))
    }
    if mode == "queue" { precondition(s.deviceState == .ready && ticks > 5) }
    record()
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    print(
      mode, s.total,
      String(
        format: "%.1f %.1f %.1f", (ready - start) * 1000, longest * 1000,
        (now() - start) * 1000), usage.ru_maxrss, count)
  }
}
