import PDFKit

@main struct SampleCheck {
  @MainActor static func main() async throws {
    if CommandLine.arguments.contains("--diagnostic-privacy") {
      try await checkDiagnosticPrivacy()
      return
    }
    if CommandLine.arguments.contains("--continuation") {
      try await checkDuplexContinuation()
      return
    }
    if CommandLine.arguments.contains("--virtual-queue") {
      try await checkVirtualQueue()
      return
    }
    if CommandLine.arguments.contains("--validate-ink") {
      let list = PrinterService.list()
      guard
        let printer = list.first(where: {
          $0.id == Printer.preferred(list, saved: "") && $0.available
        })
      else {
        throw Problem("No available queue")
      }
      let (_, caps) = PrinterService.inspect(printer)
      let report = InkExperiment.run(
        printer,
        Submission(queue: printer.id, options: caps.adjusted(Options()), copies: 1, profile: caps))
      print(report.text)
      return
    }
    if CommandLine.arguments.contains("--jobs") {
      let queue = Printer.preferred(PrinterService.list(), saved: "")
      guard !queue.isEmpty else {
        print("No queues")
        return
      }
      let states = JobState.read(queue)
      print("CUPS", cupsLastError().rawValue, "jobs", states.count)
      return
    }
    for id in ["First_Queue", "Second_Queue"] {
      let request = Submission(queue: id, options: Options(), copies: 99)
      precondition(
        request.queue == id && request.arguments.contains("copies=99")
          && request.arguments.contains("Collate=True"))
    }
    var job = TrackedJob(queue: "A", number: 42, pass: .first)
    for state in [JobState.pending, .held, .processing, .stopped] {
      job.update(state)
      precondition(job.polling && !job.state.allowsBack)
    }
    job.update(nil)
    precondition(!job.state.allowsBack)
    job.update(nil)
    job.update(nil)
    precondition(job.state == .unknown && job.state.allowsBack)
    for state in [JobState.canceled, .aborted, .completed] {
      var finished = job
      finished.update(state)
      finished.update(nil)
      precondition(
        !finished.polling && finished.state == state
          && finished.state.allowsBack == (state == .completed))
    }
    var files: PrintFiles? = try PrintFiles()
    let path = files!.folder.path
    try Data([42]).write(to: files!.back)
    files = nil
    precondition(!FileManager.default.fileExists(atPath: path))
    print("PASS 所选队列、逐份打印、CUPS 状态、背面保护和临时文件清理")
    // Same CUPS number on distinct queues. Populate history through the real
    // manager and a paperless sender so tests cannot mutate its state directly.
    let studio = Studio(
      recovery: RecoveryStore(
        folder: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
      readJobs: { _ in QueueSnapshot() }, send: { _, _ in 42 })
    let chart = try TestCharts.make(calibration: true)
    for (queue, duplex) in [("B", 0), ("A", 1)] {
      let options = Options(color: 0, duplex: duplex)
      studio.jobs.prepare(
        DuplexPlanner(counts: [4], options: options, copies: 2, documents: [chart.id]),
        Submission(queue: queue, options: options, copies: 2), [chart])
      try await idle(studio)
    }
    precondition(studio.history.count == 2 && studio.frontJob?.queue == "A")
    let ids = Set(studio.history.map { $0.id })
    studio.applyJobStates(["A": [42: .pending], "B": [42: .completed]], to: ids)
    precondition(studio.frontJob?.state == .pending && studio.history[1].state == .completed)
    studio.applyJobStates(["A": [42: .canceled]], to: ids)
    precondition(studio.back != nil && !studio.error.isEmpty && studio.recovery.exists)
    studio.discardBack()
    studio.error = ""
    studio.sample()
    precondition(studio.counts == [32])
    for n in [8, 16] {
      studio.o = Options(color: 1, quality: 0, up: n)
      let data = try Renderer.pdf(studio.docs, studio.faces, studio.o)
      precondition(PDFDocument(data: data)?.pageCount == 32 / n)
      try data.write(to: URL(fileURLWithPath: "build/Sample-\(n).pdf"))
      print("PASS 32 页样稿", n, "合一")
    }

    studio.pageMode = .single
    studio.index = 11
    studio.copies = 3
    studio.o = Options(paper: 2, quality: 2, up: 4)
    precondition(studio.plan.first.map { $0.pages } == [[11]] && studio.plan.sheets == 3)
    let original = studio.docs[0].id
    let url = URL(fileURLWithPath: "build/Sample-8.pdf")
    studio.load([url], external: true)
    try await idle(studio)
    precondition(studio.quick && studio.hasDraft && studio.counts == [4] && studio.copies == 1)
    studio.o = Options(up: 16)
    studio.load([url], external: true)
    try await idle(studio)
    studio.leaveQuick()
    precondition(studio.quick && studio.counts == [4])
    studio.leaveQuick()
    precondition(
      !studio.quick && !studio.hasDraft && studio.docs[0].id == original && studio.only
        && studio.index == 11 && studio.copies == 3 && studio.o.up == 4)
    studio.load([url])
    try await idle(studio)
    studio.editQueue { $0.reverse() }
    precondition(studio.focus?.doc == 1 && studio.focus?.pages == [11])
    studio.pageMode = .ranges
    studio.rangeText = "1,6-7"
    studio.editQueue { $0.reverse() }
    precondition(studio.chosen == IndexSet([1, 2, 32]))
    studio.pageMode = .single
    studio.index = 32
    studio.editQueue { $0.removeLast() }
    precondition(!studio.canPrint)
    studio.pageMode = .all
    studio.index = 3
    studio.o.up = 8
    precondition(studio.focus?.pages.contains(12) == true)
    studio.copies = 1
    print("PASS 单页锁定、嵌套快速打印恢复、重排与删除、拼版定位")
    studio.pageMode = .ranges
    studio.o = Options(color: 0, duplex: 1, up: 4)
    for invalid in ["", "0", "9-3", "33", "1,,2", "3-", "1-4, x", "1-4,"] {
      studio.rangeText = invalid
      precondition(!studio.canPrint && studio.plan.first.isEmpty && studio.faces.isEmpty)
    }
    studio.rangeText = " 2-5，8, 11–13, 3 "
    precondition(studio.canPrint && studio.chosen?.count == 8)
    precondition(studio.plan.second.map { $0.pages } == [[1, 2, 3, 4]])
    precondition(studio.plan.first.map { $0.pages } == [[7, 10, 11, 12]])
    studio.index = 1
    precondition(studio.isBack && PageRanges.label(studio.focus!.pages) == "8、11–13")
    let data = try Renderer.pdf(studio.docs, studio.faces, studio.o)
    precondition(PDFDocument(data: data)?.pageCount == 2)
    studio.docs.append(studio.docs[0])
    studio.rangeText = "31-34"
    precondition(studio.index == 0 && studio.faces.map { $0.pages } == [[30, 31], [0, 1]])
    precondition(studio.plan.first.count == 2 && studio.plan.second.isEmpty)
    studio.rangeText = "35-36"
    precondition(studio.focus?.doc == 1 && studio.focus?.pages == [2, 3])
    studio.pageMode = .single
    precondition(studio.plan.first.count == 1)
    studio.pageMode = .all
    precondition(studio.faces.count == 16)
    print("PASS 页码范围、越界拦截、跨文件、双面拼版及 PDF 输出")
    try await checkWorkflow()
    try await checkDuplexSafety()
    try await checkDuplexRecovery()
    try await checkDuplexContinuation()
    try await checkReliability()
    try await checkResponsiveness()
    try await checkSessionBoundaries()
    try await checkAutomaticDuplex()
    try await checkTools()
    try await checkPrintResources()
    try await checkWorkspace()
    try await checkDuplexLayouts()
  }
}
