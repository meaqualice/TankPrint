import Foundation

extension BackDispatch {
  // Production-only last look after device inspection. A reused number or
  // newly visible unacknowledged job must never authorize another send.
  func checkPriorJobs(_ queue: String) throws {
    guard retryOf != nil || !prior.isEmpty else { return }
    var titles = [Int32: String]()
    let states = JobState.scan(queue) { titles[$0] = $1 }
    guard cupsLastError().rawValue < 0x400 else { throw SubmissionBlock.unavailable }
    try validatePriorJobs(titles: titles, states: states)
  }
}

extension PrintTransport {
  static let live = PrintTransport(
    list: { PrinterService.list() }, inspect: { PrinterService.inspect($0) },
    spool: { try Submission.spool($0, $1, $2, connection: nil) },
    spoolAttempt: { try Submission.spool($0, $1, $2, connection: nil, attempt: $3) },
    checkPriorJobs: { try $1.checkPriorJobs($0) })
}

extension Submission {
  static func spool(
    _ queue: String, _ file: URL, _ arguments: [String], connection: OpaquePointer?,
    attempt: UUID? = nil
  )
    throws -> Int32
  {
    var opts: UnsafeMutablePointer<cups_option_t>?
    var count: Int32 = 0
    defer { cupsFreeOptions(count, opts) }
    for arg in arguments {
      let pair = arg.split(separator: "=", maxSplits: 1)
      count = cupsAddOption(String(pair[0]), String(pair[1]), count, &opts)
    }
    let title = attempt.map { "TankPrint-" + $0.uuidString } ?? "TankPrint"
    let number = cupsPrintFile2(connection, queue, file.path, title, count, opts)
    guard number > 0 else { throw Problem(String(cString: cupsLastErrorString())) }
    return number
  }
}

extension JobState {
  static func read(_ queue: String) -> [Int32: JobState] {
    scan(queue) { _, _ in }
  }
  static func scan(_ queue: String, report: (Int32, String) -> Void) -> [Int32: JobState] {
    var jobs: UnsafeMutablePointer<cups_job_t>?
    let count = cupsGetJobs2(nil, &jobs, queue, 1, CUPS_WHICHJOBS_ALL)
    guard count > 0, let jobs else { return [:] }
    defer { cupsFreeJobs(count, jobs) }
    var states = [Int32: JobState]()
    for i in 0..<Int(count) {
      let job = jobs[i]
      guard let dest = job.dest, String(cString: dest) == queue else { continue }
      let name = job.title.map { String(cString: $0) } ?? ""
      report(job.id, name)
      guard name == "TankPrint" || name.hasPrefix("TankPrint-") else { continue }
      states[job.id] = JobState(rawValue: Int(job.state.rawValue)) ?? .unknown
    }
    return states
  }
}

extension JobAction {
  func run(_ job: TrackedJob) throws {
    guard job.number > 0, job.attemptID != nil, job.deviceID != nil,
      QueueSnapshot.read([job]).verifiedState(for: job)?.actions.contains(self) == true
    else { throw Problem(tr("Refresh the queue and check the job status.")) }
    let op: ipp_op_t
    switch self {
    case .hold: op = IPP_OP_HOLD_JOB
    case .resume: op = IPP_OP_RELEASE_JOB
    case .cancel: op = IPP_OP_CANCEL_JOB
    }
    // Mutate the same configured libcups scheduler/queue we just read, not
    // a subprocess with a different CUPS_SERVER environment.
    guard tp_control_job(job.queue, job.number, op) != 0 else {
      throw Problem(String(cString: cupsLastErrorString()))
    }
  }
}

extension QueueSnapshot {
  static func read(_ jobs: [TrackedJob]) -> QueueSnapshot {
    var snapshot = QueueSnapshot()
    for queue in Set(jobs.map { $0.queue }) {
      var titles = [Int32: String]()
      snapshot.states[queue] = JobState.scan(queue) { titles[$0] = $1 }
      for job in jobs where job.queue == queue { snapshot.match(job, titles: titles) }
    }
    for job in jobs {
      guard let attempt = job.attemptID, let state = snapshot.verifiedState(for: job),
        job.pass == .first || job.pass == .second
          || [.aborted, .stopped, .held, .canceled].contains(state)
      else { continue }
      var buffer = [CChar](repeating: 0, count: 1024)
      var sheets: Int32 = -1
      let number = snapshot.recovered[job.id] ?? job.number
      tp_job_detail(number, "TankPrint-" + attempt.uuidString, &buffer, buffer.count, &sheets)
      if sheets >= 0 { snapshot.reportedSheets[job.id] = Int(sheets) }
      if buffer[0] != 0 { snapshot.details[job.id] = String(cString: buffer) }
    }
    return snapshot
  }
}
