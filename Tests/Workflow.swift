import PDFKit

// Submission and control run off the main actor. Each test waits for Studio to
// become idle before inspecting the queue or injecting the next response.
private final class FakeQueue {
  var sent: [String] = []
  var actions = [JobAction]()
  var states = [Int32: JobState]()
  var fail = false
  func send(_ request: Submission, _ url: URL) throws -> Int32 {
    precondition(request.queue == "Fake" && request.copies == 3)
    precondition(CGPDFDocument(url as CFURL)?.numberOfPages == 2)
    if fail { throw Problem("no acknowledgment") }
    sent.append(url.lastPathComponent)
    return Int32(sent.count)
  }
  func control(_ action: JobAction, _ job: TrackedJob) {
    actions.append(action)
    switch action {
    case .hold: states[job.number] = .held
    case .resume: states[job.number] = .processing
    case .cancel: states[job.number] = .canceled
    }
  }
  @MainActor func session(_ store: RecoveryStore) -> Studio {
    let studio = Studio(
      recovery: store, initialQueue: "Fake",
      readJobs: { _ in QueueSnapshot(states: ["Fake": self.states]) }, send: send, control: control)
    studio.printers = [
      Printer(
        id: "Fake", name: "Fake", isDefault: false, paused: false,
        accepting: true, reportedOffline: false, network: false)
    ]
    return studio
  }
}

@MainActor private func idle(_ studio: Studio) async throws {
  for _ in 0..<1000 {
    if !studio.busy { return }
    try await Task.sleep(for: .milliseconds(10))
  }
  fatalError("Studio did not finish")
}

@MainActor func checkWorkflow() async throws {
  let root = try PrintFiles()
  defer { withExtendedLifetime(root) {} }
  let store = RecoveryStore(folder: root.folder.appendingPathComponent("Pending"))
  let fake = FakeQueue()
  let s = fake.session(store)
  s.sample()
  let doc = s.docs[0].document
  while doc.pageCount > 10 { doc.removePage(at: 10) }
  s.docs.append(Source(doc))
  s.pageMode = .ranges
  s.rangeText = "8-12"
  s.editQueue { $0.reverse() }
  precondition(s.chosen == IndexSet([0, 1, 17, 18, 19]))
  s.editQueue { $0.removeFirst() }
  precondition(s.chosen == IndexSet([7, 8, 9]))
  s.rangeText = "1-4"
  s.copies = 3
  s.o = Options(color: 0, duplex: 1)
  s.printJob()
  s.preparation!.cancel()
  try await idle(s)
  precondition(fake.sent.isEmpty && !store.exists && s.rangeText == "1-4" && !s.busy)
  print("PASS 10+10 页文件换序与删除、准备取消")
  s.printJob()
  s.printJob()
  try await idle(s)
  let saved = try store.read()
  precondition(fake.sent == ["front.pdf"] && saved.front == 1 && !saved.sendingBack)
  let id = s.frontJob!.id
  fake.states[1] = .processing
  await s.refreshJobs()
  for action in [JobAction.hold, .resume] {
    s.control(action, id)
    s.control(action, id)
    try await idle(s)
  }
  precondition(fake.actions == [.hold, .resume] && s.frontJob?.state == .processing)
  s.printers[0].reasons = "media-empty-error"
  precondition(s.printer?.issue == tr("Out of paper"))
  s.printers[0] = Printer(
    id: "Fake", name: "Fake", isDefault: false, paused: false,
    accepting: true, reportedOffline: true, network: false)
  precondition(s.printer?.issue == tr("Queue reports offline"))
  s.printJob(verified: true)
  precondition(!s.busy && fake.sent.count == 1)
  let restored = fake.session(store)
  fake.states[1] = .completed
  await restored.refreshJobs()
  restored.printJob()
  precondition(fake.sent.count == 1 && !restored.busy)
  fake.fail = true
  restored.printJob(verified: true)
  try await idle(restored)
  precondition(restored.uncertainBack && store.exists)
  let uncertain = fake.session(store)
  precondition(uncertain.uncertainBack && fake.sent.count == 1)
  fake.fail = false
  await uncertain.refreshJobs()
  uncertain.printJob(verified: true)
  uncertain.printJob(verified: true)
  try await idle(uncertain)
  precondition(fake.sent == ["front.pdf", "back.pdf"] && !store.exists)
  fake.states[2] = .aborted
  await uncertain.refreshJobs()
  let failed = uncertain.history[0].id
  uncertain.retry(failed)
  uncertain.retry(failed)
  try await idle(uncertain)
  precondition(
    fake.sent == ["front.pdf", "back.pdf", "back.pdf"] && !uncertain.history[1].canRetry)
  fake.states[3] = .completed
  await uncertain.refreshJobs()
  precondition(uncertain.history[0].retry == nil)
  print("PASS 暂停、恢复、缺纸、离线、退出恢复、背面提交不明、单独重试及防重复")
  let canceled = fake.session(store)
  canceled.docs = s.docs
  canceled.pageMode = .ranges
  canceled.rangeText = "1-4"
  canceled.o = s.o
  canceled.copies = 3
  canceled.printJob()
  try await idle(canceled)
  canceled.control(.cancel, canceled.frontJob!.id)
  try await idle(canceled)
  precondition(canceled.back == nil && !store.exists && canceled.history[0].canRetry)
  canceled.retry(canceled.history[0].id)
  try await idle(canceled)
  precondition(fake.sent.suffix(2) == ["front.pdf", "front.pdf"] && store.exists)
  fake.session(store).discardBack()
  precondition(!store.exists)
  let stale = fake.session(store)
  stale.docs = s.docs
  stale.printJob(verified: true)
  precondition(!stale.busy)
  try FileManager.default.createDirectory(at: store.folder, withIntermediateDirectories: false)
  let broken = fake.session(store)
  precondition(broken.damagedRecovery && broken.back == nil && !broken.canSubmit)
  broken.discardBack()
  precondition(!broken.damagedRecovery && !store.exists)
  print("PASS 失效的背面确认、损坏恢复记录清理")
  print("PASS 取消正面、重试正面和放弃背面清理")
}
