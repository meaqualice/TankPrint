import Foundation

extension WorkspaceSettings {
  var engine: DocumentEngine {
    get { DocumentEngine(rawValue: documentEngineID) ?? .word }
    set { documentEngineID = newValue.rawValue }
  }
}

extension QueueService {
  init(
    readJobs: @escaping @Sendable ([TrackedJob]) -> QueueSnapshot = { QueueSnapshot.read($0) },
    send: ((Submission, URL) throws -> Int32)? = nil,
    transport: PrintTransport = .live,
    control: @escaping (JobAction, TrackedJob) throws -> Void = { try $0.run($1) }
  ) {
    self.init(
      diagnostics: .live, readJobs: readJobs, send: send, transport: transport, control: control)
  }
}

extension QueueDiagnostics {
  static let live = QueueDiagnostics(
    options: { queue, operation in
      try Spool.run("lpstat", ["-p", queue], operation: operation) + "\n"
        + Spool.run("lpoptions", ["-p", queue, "-l"], operation: operation)
    },
    pending: { queue, operation in
      let result = try Spool.run("lpstat", ["-o", queue], operation: operation)
      return result.isEmpty ? tr("No pending jobs") : result
    },
    ink: { InkExperiment.run($0, $1) })
}

enum InkExperiment {
  static func run(_ printer: Printer, _ request: Submission) -> DiagnosticCopy {
    let dest = cupsGetNamedDest(nil, printer.id, nil)
    defer { if let dest { cupsFreeDests(1, dest) } }
    var offline = false
    return DiagnosticCopy.ink(printer: printer, request: request) { mode, device in
      guard let dest, !(device && offline),
        let response = tp_query(dest, device ? 1 : 0, mode)
      else {
        if device { offline = true }
        return nil
      }
      defer { ippDelete(response) }
      return Int(ippGetStatusCode(response).rawValue)
    }
  }
}

enum Spool {
  static func run(_ executable: String, _ args: [String], operation: BlockOperation? = nil) throws
    -> String
  {
    if operation?.isCancelled == true { throw CancellationError() }
    let p = Process()
    let pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/" + executable)
    p.arguments = args
    p.standardOutput = pipe
    p.standardError = pipe
    p.environment = ["LC_ALL": "C", "PATH": "/usr/bin:/bin"]
    try p.run()
    let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
    timer.schedule(deadline: .now() + .milliseconds(100), repeating: .milliseconds(100))
    timer.setEventHandler {
      if operation?.isCancelled == true && p.isRunning { p.terminate() }
    }
    timer.resume()
    defer { timer.cancel() }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    if operation?.isCancelled == true { throw CancellationError() }
    let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    guard p.terminationStatus == 0 else {
      throw Problem(text.isEmpty ? tr("Printing service unavailable") : text)
    }
    return text
  }
}
