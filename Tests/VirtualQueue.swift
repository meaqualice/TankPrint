import PDFKit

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
    sides: ["one-sided", "two-sided-short-edge"], scaling: ["none"], canDisableBlankSkipping: true,
    maxCopies: 4, fromQueue: true)
  func spool(_ queue: String, _ file: URL, _ args: [String], _ attempt: UUID?) throws -> Int32 {
    guard queue == printer.id,
      let http = httpConnect2(
        "127.0.0.1", port, nil, AF_INET, HTTP_ENCRYPTION_NEVER, 1, 3000, nil)
    else { throw Problem("Loopback connection failed") }
    defer { httpClose(http) }
    httpSetTimeout(http, 5, nil, nil)
    guard let pdf = CGPDFDocument(file as CFURL) else { throw Problem("Malformed print PDF") }
    let digest = try RecoveryStore.digest(file).base64EncodedString()
    print("payload", pdf.numberOfPages, digest)
    return try Submission.spool(queue, file, args, connection: http, attempt: attempt)
  }
  let transport = PrintTransport(
    list: { [printer] }, inspect: { _ in (.ready, profile) },
    spool: { try spool($0, $1, $2, nil) }, spoolAttempt: { try spool($0, $1, $2, $3) })
  let root = try PrintFiles()
  defer { withExtendedLifetime(root) {} }
  let studio = Studio(
    recovery: RecoveryStore(folder: root.folder.appendingPathComponent("Pending")),
    initialQueue: printer.id, readJobs: { _ in QueueSnapshot() }, transport: transport)
  studio.docs = [try TestCharts.make(calibration: true)]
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
  try await submit(4, 101)
  try await submit(1, 102)
  guard let front = studio.frontJob else { throw Problem("Missing manual fronts") }
  let response = QueueSnapshot.read([front])
  guard response.conflicts.isEmpty, response.states[printer.id]?[102] == .completed,
    response.reportedSheets[front.id] == 4
  else {
    throw Problem("Did not match loopback attempt")
  }
  studio.applyJobStates(response.states, to: [front.id])
  studio.printJob(verified: true)
  try await idle(studio)
  guard studio.backJob?.number == 103 else {
    throw Problem("Missing manual backs: \(studio.error)")
  }
}
