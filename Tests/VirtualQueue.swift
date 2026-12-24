import PDFKit

private final class VirtualSequence: @unchecked Sendable {
  private let lock = NSLock()
  private var index = 0
  var count: Int { lock.withLock { index } }
  func next() -> Int { lock.withLock { defer { index += 1 }; return index } }
}

// Never pass nil to cupsPrintFile2 here. The test process also pins CUPS_SERVER
// to the ephemeral loopback endpoint before libcups starts.
@MainActor func checkVirtualQueue() async throws {
  let env = ProcessInfo.processInfo.environment
  guard let value = env["TANKPRINT_TEST_PORT"], let port = Int32(value),
    (1024...65535).contains(port), env["CUPS_SERVER"] == "127.0.0.1:\(port)"
  else { throw Problem("Missing isolated IPP listener") }
  let printer = Printer(
    id: "TankPrintLoopback", name: "Paperless", isDefault: false,
    paused: false, accepting: true, reportedOffline: false, network: false, identity: Data([1]))
  let profile = PrinterCapabilities(
    papers: [.a4], media: ["stationery"], sources: ["tray-1"],
    resolutions: ["600dpi"], quality: [2], colors: ["color"],
    sides: ["one-sided", "two-sided-long-edge", "two-sided-short-edge"], scaling: ["none"],
    canDisableBlankSkipping: true,
    maxCopies: 4, fromQueue: true)
  let automatic: [Int?] = [1, 2, 3, nil, 1001, 1002]
  let simplex: [Int?] = [1, 2, 3, 1001, 1002]
  let fronts: [Int?] = [1001, 3, 1, 1001, 3, 1]
  let expected: [[Int?]] = [
    automatic, automatic, [1002, nil, 2, 1002, nil, 2], fronts, [2, nil, 1002, 2, nil, 1002],
    fronts,
    [1002, nil, 2, 1002, nil, 2], [nil], [3], [2, 1002, nil, 2], [1001, 1, 1001, 3, 1], simplex, simplex,
  ]
  let sent = VirtualSequence()
  @Sendable func spool(_ queue: String, _ file: URL, _ args: [String], _ attempt: UUID?) throws -> Int32 {
    guard queue == printer.id,
      let http = httpConnect2(
        "127.0.0.1", port, nil, AF_INET, HTTP_ENCRYPTION_NEVER, 1, 3000, nil)
    else { throw Problem("Loopback connection failed") }
    defer { httpClose(http) }
    httpSetTimeout(http, 5, nil, nil)
    guard let pdf = CGPDFDocument(file as CFURL) else { throw Problem("Malformed print PDF") }
    let index = sent.next()
    guard expected.indices.contains(index), pdf.numberOfPages == expected[index].count
    else { throw Problem("Unexpected job or page count") }
    let labels = try (1...pdf.numberOfPages).flatMap { i in
      try readTargets(pdf.page(at: i)!, Options(), turned: index == 5)
    }
    guard labels == expected[index] else { throw Problem("Wrong pass \(index): \(labels)") }
    let digest = try RecoveryStore.digest(file).base64EncodedString()
    print("payload", pdf.numberOfPages, digest)
    return try Submission.spool(queue, file, args, connection: http, attempt: attempt)
  }
  let transport = PrintTransport(
    list: { [printer] }, inspect: { _ in (.ready, profile) },
    spool: { try spool($0, $1, $2, nil) }, spoolAttempt: { try spool($0, $1, $2, $3) },
    checkPriorJobs: { try $1.checkPriorJobs($0) })
  let root = try PrintFiles()
  defer { withExtendedLifetime(root) {} }
  let suite = UUID().uuidString
  let defaults = UserDefaults(suiteName: suite)!
  defer { defaults.removePersistentDomain(forName: suite) }
  let studio = Studio(
    recovery: RecoveryStore(folder: root.folder.appendingPathComponent("Pending")),
    initialQueue: printer.id, context: WorkspaceContext(defaults: defaults),
    readJobs: { QueueSnapshot.read($0) }, transport: transport)
  studio.docs = [try codedOriginal(1, 3), try codedOriginal(2, 2)]
  studio.printers = [printer]
  studio.installCapabilities(profile)
  studio.copies = 2
  studio.deviceState = .ready
  func submit(_ edge: Int, _ number: Int32) async throws {
    studio.applySettings(
      Options(
        color: 0, quality: 2, duplex: edge, mediaType: "stationery", dpi: "600dpi", feed: "tray-1"))
    let review = studio.reviewSnapshot()
    guard review.check().errors.isEmpty else { throw Problem("Preflight rejected fixture") }
    studio.printReviewed(review)
    try await idle(studio)
    guard studio.history.first?.number == number else {
      throw Problem(
        "Pass \(edge) expected job \(number), received \(studio.history.first?.status ?? "none"): \(studio.error)"
      )
    }
  }
  studio.corrections = FeedProfile(reverseFirst: true, rotateSecond: true)
  try await submit(4, 101)
  try await submit(3, 102)
  let automaticJobs = studio.history
  let autoStatuses = QueueSnapshot.read(automaticJobs)
  precondition(automaticJobs.count == 2 && automaticJobs.allSatisfy {
    $0.pass == .automatic && $0.attemptID != nil && $0.deviceID == printer.identity
      && autoStatuses.verifiedState(for: $0) == .completed
  })
  precondition(studio.back == nil && !studio.recovery.exists)
  for number: Int32 in [103, 105] {
    let enabled = number == 105
    studio.corrections = FeedProfile(reverseFirst: enabled, rotateSecond: enabled)
    try await submit(1, number)
    guard let front = studio.frontJob else { throw Problem("Missing manual fronts") }
    let response = QueueSnapshot.read([front])
    guard response.conflicts.isEmpty, response.states[printer.id]?[number] == .completed,
      response.reportedSheets[front.id] == 6
    else {
      throw Problem("Did not match loopback attempt")
    }
    studio.applyJobStates(response.states, to: [front.id])
    studio.printJob(verified: true)
    try await idle(studio)
    guard let back = studio.backJob, back.number == number + 1 else {
      throw Problem("Missing manual backs: \(studio.error)")
    }
    studio.applyJobStates([printer.id: [number + 1: .completed]], to: [back.id])
    precondition(studio.back == nil && !studio.recovery.exists)
  }
  precondition(sent.count == 6)
  // The receiver reports 107 aborted. Keep one sheet, replace the next
  // (padding / page 3) on new stock, and exclude it in both main streams.
  studio.corrections = FeedProfile(reverseFirst: false, rotateSecond: false)
  try await submit(1, 107)
  for number: Int32 in 107...111 {
    guard let current = studio.history.first, current.number == number else {
      throw Problem("Missing continuation packet \(number): \(studio.error)")
    }
    let response = QueueSnapshot.read([current])
    precondition(response.states[printer.id]?[number] == (number == 107 ? .aborted : .completed))
    studio.applyJobStates(response.states, to: [current.id])
    let record = try studio.recovery.read()
    switch studio.jobs.continuationAction {
    case .inspect:
      let check = try record.checkpoint(
        prefix: number == 107 ? 1 : 6,
        damaged: number == 107 ? [1] : [], kept: [])
      studio.jobs.proceed(.confirm(check), from: record)
    case .accept(_, let id):
      studio.jobs.proceed(.review(id, good: true), from: record)
    case .send: break
    default: fatalError("Unexpected recovery decision")
    }
    let saved = try studio.recovery.read()
    if number == 111 {
      precondition(studio.jobs.continuationAction == .assemble)
      studio.jobs.proceed(.assembled, from: saved)
    } else {
      guard case .send(let work) = studio.jobs.continuationAction else { fatalError() }
      studio.jobs.proceed(.send(work), from: saved)
      try await idle(studio)
    }
  }
  precondition(sent.count == 11 && !studio.recovery.exists)
  try await submit(0, 112)
  let first = studio.history[0]
  precondition(first.pass == .single && first.attemptID != nil && first.deviceID == printer.identity)
  await studio.refreshJobs(manual: true)
  precondition(studio.history[0].state == .pending)
  for (action, state) in [(JobAction.hold, JobState.held), (.resume, .processing), (.cancel, .canceled)] {
    studio.control(action, first.id)
    try await idle(studio)
    precondition(studio.history[0].state == state, studio.error)
    if state == .held {
      precondition(studio.history[0].reportedSheets == nil && studio.history[0].detail == nil)
    }
  }
  studio.retry(first.id)
  try await idle(studio)
  let retry = studio.history[0]
  precondition(sent.count == 13 && retry.number == 113 && retry.attemptID != first.attemptID, studio.error)
  await studio.refreshJobs(manual: true)
  precondition(studio.history[0].state == .completed && studio.history[1].retry == nil)
}
