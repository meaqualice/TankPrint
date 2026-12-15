import Foundation

final class PrintFiles {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  var front: URL { folder.appendingPathComponent("front.pdf") }
  var back: URL { folder.appendingPathComponent("back.pdf") }
  init() throws {
    try FileManager.default.createDirectory(
      at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
  }
  deinit { try? FileManager.default.removeItem(at: folder) }
}

struct PendingBack {
  let files: PrintFiles
  let frontID: UUID
  let request: Submission
}

struct Submission {
  let queue: String
  let options: Options
  let copies: Int
  var arguments: [String] { options.arguments + ["copies=\(copies)", "Collate=True"] }

  func send(_ file: URL) throws -> Int32 {
    guard PrinterService.list().contains(where: { $0.id == queue && $0.available }) else {
      throw Problem(
        tr(
          "This queue is missing, paused or not accepting jobs. Check Printers & Scanners in System Settings."
        ))
    }
    var opts: UnsafeMutablePointer<cups_option_t>?
    var count: Int32 = 0
    defer { cupsFreeOptions(count, opts) }
    for arg in arguments {
      let pair = arg.split(separator: "=", maxSplits: 1)
      count = cupsAddOption(String(pair[0]), String(pair[1]), count, &opts)
    }
    let number = cupsPrintFile2(nil, queue, file.path, "TankPrint", count, opts)
    guard number > 0 else { throw Problem(String(cString: cupsLastErrorString())) }
    return number
  }
}

enum JobState: Int {
  case unknown = 0
  case submitted = 1
  case pending = 3
  case held, processing, stopped, canceled, aborted, completed
  var terminal: Bool { self == .completed || self == .canceled || self == .aborted }
  var allowsBack: Bool { self == .completed || self == .unknown }
  var label: String {
    switch self {
    case .submitted: return tr("Submitted")
    case .pending: return tr("Queued")
    case .held: return tr("Held")
    case .processing: return tr("Processing")
    case .stopped: return tr("Stopped")
    case .canceled: return tr("Canceled")
    case .aborted: return tr("Aborted")
    case .completed: return tr("Completed by CUPS")
    case .unknown: return tr("Status unavailable")
    }
  }
  static func read(_ queue: String) -> [Int32: JobState] {
    var jobs: UnsafeMutablePointer<cups_job_t>?
    let count = cupsGetJobs2(nil, &jobs, queue, 1, CUPS_WHICHJOBS_ALL)
    guard count > 0, let jobs else { return [:] }
    defer { cupsFreeJobs(count, jobs) }
    var states = [Int32: JobState]()
    for i in 0..<Int(count) {
      let job = jobs[i]
      states[job.id] = JobState(rawValue: Int(job.state.rawValue)) ?? .unknown
    }
    return states
  }
}

struct TrackedJob: Identifiable {
  enum Pass {
    case single, fronts, backs
    var label: String {
      switch self {
      case .single: return tr("Single-sided")
      case .fronts: return tr("Front sides")
      case .backs: return tr("Back sides")
      }
    }
  }
  let id = UUID()
  let date = Date()
  let queue: String
  let number: Int32
  let pass: Pass
  var state = JobState.submitted
  private(set) var misses = 0
  var polling: Bool { !state.terminal && misses < 10 }
  mutating func update(_ result: JobState?) {
    guard !state.terminal else { return }
    if let result, result != .unknown {
      state = result
      misses = 0
    } else {
      misses += 1
      if misses >= 3 { state = .unknown }
    }
  }
  var status: String { "#\(number) · \(pass.label) · \(state.label)" }
}
