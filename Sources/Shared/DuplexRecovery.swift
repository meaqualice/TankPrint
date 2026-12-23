import CoreGraphics
import CryptoKit
import Foundation

// One slot per window. A complete UUID directory is published in a single rename.
// No paths, original document names or device URIs enter the manifest.
struct RecoveryStore {
  enum Owner: String, Codable { case main, quick }
  enum Stage: String, Codable {
    case ready, sendingFirst, trackingFirst, waitingReload, sendingSecond, trackingSecond
    case interrupted, paused, conflict, completed, abandoned, recovering, assembling
  }

  struct Attempt: Codable, Equatable {
    enum Result: String, Codable { case intent, acknowledged, blocked, ruledOut }
    let id: UUID
    let pass: TrackedJob.Pass
    let range: Range<Int>
    // Sparse exceptions are absolute zero-based positions in the frozen PDF.
    var excluded: [Int]?
    var repair: DuplexPlanner.SheetID?
    var rejected: Bool?
    var result = Result.intent
    var number: Int32?
    var state = JobState.unknown
  }

  struct Record: Codable {
    let version: Int
    let owner: Owner
    let taskID: UUID
    var request: Submission
    let deviceCopies: Int
    let arguments: [String]
    let documents: [UUID]
    let counts: [Int]
    let selection: [Int]
    // One reading-order set plus the versioned stream rules reconstruct both
    // pass indices, including each copy, without expanding a 99-copy manifest.
    let sheets: [SheetPlan.Sheet]
    let pages, blanks: Int
    let firstDigest, secondDigest: Data
    var attempts = [Attempt]()
    var stage = Stage.ready
    var conflict = false
    var quantityMismatch = false
    var verifiedUnknownFirst = false
    var confirmedFirst = 0
    var confirmedSecond = 0
    var repairs = [UUID]()  // final attempt IDs of physically accepted replacements
    // Absent on the original v2 records, preserving their canonical checksums.
    var checks: [Checkpoint]?
    fileprivate var checksum: Data?

    func sameRevision(as other: Record) -> Bool {
      taskID == other.taskID && checksum == other.checksum
    }

    func latest(_ pass: TrackedJob.Pass) -> Attempt? {
      attempts.last {
        $0.repair == nil && $0.pass == pass && ($0.result == .intent || $0.result == .acknowledged)
      }
    }
    var front: Int32 { latest(.first)?.number ?? 0 }
    var backNumber: Int32? { latest(.second)?.number }
    var sendingBack: Bool { latest(.second)?.result == .intent }
    var terminal: Bool { stage == .completed || stage == .abandoned }

    var currentStage: Stage {
      if stage == .abandoned { return .abandoned }
      if conflict { return .conflict }
      if quantityMismatch { return .paused }
      if checks != nil {
        if stage == .completed && action == .assemble { return .completed }
        if let last = activeAttempt, last.result == .intent {
          return last.pass == .first ? .sendingFirst : .sendingSecond
        }
        return action == .assemble ? .assembling : .recovering
      }
      guard let first = latest(.first) else { return .ready }
      if let second = latest(.second) {
        if second.result == .intent { return .sendingSecond }
        switch second.state {
        case .completed:
          return confirmedFirst == pages && (first.state == .completed || verifiedUnknownFirst)
            && repairs.isEmpty ? .completed : .interrupted
        case .aborted, .canceled, .unknown: return .interrupted
        default: return .trackingSecond
        }
      }
      if first.result == .intent { return .sendingFirst }
      switch first.state {
      case .completed: return .waitingReload
      case .aborted, .canceled, .unknown: return .interrupted
      default: return .trackingFirst
      }
    }

    // An unknown second submission can only be superseded after the user has
    // explicitly checked the original queue and ruled out delivery.
    mutating func begin(_ pass: TrackedJob.Pass, id: UUID, verified: Bool = false) throws {
      guard !terminal, !conflict, !quantityMismatch, checks == nil, repairs.isEmpty else {
        throw SubmissionBlock.changed
      }
      let previous = latest(pass)
      if pass == .second {
        guard let first = latest(.first),
          first.state == .completed || (verified && first.state == .unknown)
        else { throw SubmissionBlock.changed }
        if previous?.result == .intent, verified,
          let i = attempts.lastIndex(where: { $0.id == previous?.id })
        {
          attempts[i].result = .ruledOut
        } else if let previous, previous.state != .canceled && previous.state != .aborted {
          throw SubmissionBlock.changed
        }
        verifiedUnknownFirst = first.state == .unknown
        confirmedFirst = pages
      } else {
        guard pass == .first, latest(.second) == nil,
          previous == nil || previous?.state == .canceled || previous?.state == .aborted
        else { throw SubmissionBlock.changed }
        confirmedFirst = 0
      }
      attempts.append(Attempt(id: id, pass: pass, range: 0..<pages))
    }

    mutating func finish(_ id: UUID, number: Int32?) throws {
      guard let i = attempts.indices.last, attempts[i].id == id, attempts[i].result == .intent
      else {
        throw SubmissionBlock.changed
      }
      if let number {
        guard number > 0 else { throw CocoaError(.fileReadCorruptFile) }
        if attempts.contains(where: { $0.number == number }) { conflict = true }
        attempts[i].number = number
        attempts[i].state = .submitted
        attempts[i].result = .acknowledged
      } else {
        attempts[i].result = .blocked
      }
    }

    func rebuild() throws -> DuplexPlanner {
      guard version == 2, version == DuplexPlanner.format, request.options.valid,
        request.options.duplex == 1, (1...99).contains(request.copies), deviceCopies == 1,
        request.deviceCopies == deviceCopies, !request.queue.isEmpty,
        arguments == request.arguments,
        counts.count == documents.count, !selection.isEmpty, pages > 0, (0..<pages).contains(blanks)
      else { throw CocoaError(.fileReadCorruptFile) }
      let total = try counts.reduce(0) { try PrintBudget.sum($0, $1) }
      var selected = IndexSet()
      for n in selection {
        guard (0..<total).contains(n), n > (selected.last ?? -1) else {
          throw CocoaError(.fileReadCorruptFile)
        }
        selected.insert(n)
      }
      let plan = DuplexPlanner(
        counts: counts, options: request.options, copies: request.copies,
        reverseFirst: request.feedProfile?.reverseFirst ?? false,
        rotateSecond: request.feedProfile?.rotateSecond ?? false, selection: selected,
        documents: documents, padding: request.padding ?? .blank, task: taskID)
      guard plan.twoPass, sheets == plan.layout.set, pages == plan.first.count,
        pages == plan.second.count, blanks == plan.blanks
      else { throw CocoaError(.fileReadCorruptFile) }
      return plan
    }

    func validateLog() throws {
      guard stage == currentStage, (0...pages).contains(confirmedFirst),
        (0...pages).contains(confirmedSecond), pages > 0,
        Set(attempts.map(\.id)).count == attempts.count,
        firstDigest.count == 32, secondDigest.count == 32
      else { throw CocoaError(.fileReadCorruptFile) }
      var numbers = Set<Int32>()
      for attempt in attempts {
        guard (attempt.result == .acknowledged) == (attempt.number != nil),
          attempt.result == .acknowledged || attempt.state == .unknown,
          attempt.state != .prepared
        else { throw CocoaError(.fileReadCorruptFile) }
        if let number = attempt.number {
          guard number > 0, numbers.insert(number).inserted || conflict else {
            throw CocoaError(.fileReadCorruptFile)
          }
        }
      }
      if checks != nil {
        try validateContinuation()
        return
      }
      guard repairs.isEmpty, confirmedSecond == 0 else { throw CocoaError(.fileReadCorruptFile) }
      var liveFirst: Attempt?
      var liveSecond: Attempt?
      var hasSecond = false
      for attempt in attempts {
        guard attempt.range == 0..<pages, attempt.pass == .first || attempt.pass == .second,
          attempt.pass == .first ? !hasSecond : liveFirst != nil,
          attempt.excluded == nil, attempt.repair == nil, attempt.rejected == nil
        else { throw CocoaError(.fileReadCorruptFile) }
        if attempt.pass == .second { hasSecond = true }
        if attempt.result == .blocked || attempt.result == .ruledOut { continue }
        let prior = attempt.pass == .first ? liveFirst : liveSecond
        if let prior, prior.state != .aborted && prior.state != .canceled {
          throw CocoaError(.fileReadCorruptFile)
        }
        if attempt.pass == .first { liveFirst = attempt } else { liveSecond = attempt }
      }
      if latest(.second) != nil && (latest(.first) == nil || confirmedFirst != pages) {
        throw CocoaError(.fileReadCorruptFile)
      }
    }

    func verify(first: URL, second: URL) throws {
      for (file, digest) in [(first, firstDigest), (second, secondDigest)] {
        try Task.checkCancellation()
        guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true,
          try RecoveryStore.digest(file) == digest, let pdf = CGPDFDocument(file as CFURL),
          pdf.numberOfPages == pages
        else { throw CocoaError(.fileReadCorruptFile) }
        let size = request.options.size
        for i in 1...pages {
          try Task.checkCancellation()
          guard let page = pdf.page(at: i) else { throw CocoaError(.fileReadCorruptFile) }
          let box = page.getBoxRect(.mediaBox)
          guard abs(box.width - size.width) < 0.1, abs(box.height - size.height) < 0.1,
            box.origin == .zero, page.rotationAngle == 0
          else { throw CocoaError(.fileReadCorruptFile) }
        }
      }
    }
  }

  #if os(macOS)
    static let live = RecoveryStore(
      folder: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("local.tankprint.desktop/Pending"))
  #else
    static let live = RecoveryStore(
      folder: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Pending"))
  #endif
  let folder: URL
  var space = PrintSpace()
  var owner: Owner = .main
  var exists: Bool { FileManager.default.fileExists(atPath: folder.path) }
  var legacy: Bool {
    FileManager.default.fileExists(atPath: folder.appendingPathComponent("job.json").path)
  }
  func directory(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString) }
  func manifest(_ id: UUID) -> URL { directory(id).appendingPathComponent("manifest.json") }

  static func digest(_ file: URL) throws -> Data {
    let input = try FileHandle(forReadingFrom: file)
    defer { try? input.close() }
    var hash = SHA256()
    while let block = try input.read(upToCount: 1024 * 1024), !block.isEmpty {
      try Task.checkCancellation()
      hash.update(data: block)
    }
    return Data(hash.finalize())
  }

  private func encode(_ record: Record) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(record)
  }
  private func checksum(_ record: Record) throws -> Data {
    var body = record
    body.checksum = nil
    return try Data(SHA256.hash(data: encode(body)))
  }

  func stage(_ pair: RenderedPair, _ request: Submission) throws -> Record {
    let files = pair.files
    let plan = pair.plan
    guard !exists, plan.options == request.options, plan.copies == request.copies,
      plan.reverseFirst == (request.feedProfile?.reverseFirst ?? false),
      plan.rotateSecond == (request.feedProfile?.rotateSecond ?? false),
      plan.padding == (request.padding ?? .blank)
    else { throw SubmissionBlock.changed }
    var offset = 0
    let starts = plan.layout.counts.map { n in
      defer { offset += n }
      return offset
    }
    var record = Record(
      version: DuplexPlanner.format, owner: owner, taskID: plan.task, request: request,
      deviceCopies: request.deviceCopies, arguments: request.arguments,
      documents: plan.layout.documents, counts: plan.layout.counts,
      selection: plan.layout.pages.map { starts[$0.document] + $0.index }, sheets: plan.layout.set,
      pages: plan.sheets, blanks: plan.blanks, firstDigest: pair.first, secondDigest: pair.second)
    _ = try record.rebuild()
    let fm = FileManager.default
    let parent = folder.deletingLastPathComponent()
    try space.require(
      parent,
      PrintBudget.sum(
        PrintSpace.size(files.front), PrintSpace.size(files.back),
        PrintBudget.manifest * 2))
    try fm.createDirectory(at: parent, withIntermediateDirectories: true)
    let staging = try fm.url(
      for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: parent, create: true)
    defer { try? fm.removeItem(at: staging) }
    let staged = RecoveryStore(
      folder: staging.appendingPathComponent("slot"), space: space, owner: owner)
    let dir = staged.directory(plan.task)
    try fm.createDirectory(
      at: staged.folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    try fm.createDirectory(
      at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    for (source, name) in [(files.front, "first-pass.pdf"), (files.back, "second-pass.pdf")] {
      try Task.checkCancellation()
      try space.require(dir, PrintBudget.sum(PrintSpace.size(source), PrintBudget.manifest * 2))
      try fm.copyItem(at: source, to: dir.appendingPathComponent(name))
    }
    try staged.write(&record)
    let checked = try staged.read()
    try staged.verify(checked)
    try space.require(dir, PrintBudget.manifest)
    try Task.checkCancellation()
    try fm.moveItem(at: staged.folder, to: folder)
    return checked
  }

  private func write(_ record: inout Record) throws {
    record.stage = record.currentStage
    try record.validateLog()
    record.checksum = try checksum(record)
    let data = try encode(record)
    if record.stage == .ready || record.stage == .sendingFirst || record.stage == .sendingSecond {
      try space.require(folder, PrintBudget.sum(data.count, PrintBudget.manifest))
    }
    try data.write(to: manifest(record.taskID), options: .atomic)
  }

  // Compare the full previous revision, including the attempt journal. Never
  // overwrite a conflicting or corrupt record with stale in-memory state.
  func save(_ record: inout Record) throws {
    let previous = try read()
    guard previous.taskID == record.taskID, previous.checksum == record.checksum,
      !previous.terminal
    else { throw CocoaError(.fileReadCorruptFile) }
    try write(&record)
  }

  func read() throws -> Record {
    let fm = FileManager.default
    let entries = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
    guard entries.count == 1, let dir = entries.first,
      let task = UUID(uuidString: dir.lastPathComponent),
      try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true,
      try dir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true,
      try manifest(task).resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
    else { throw CocoaError(.fileReadCorruptFile) }
    let data = try Data(contentsOf: manifest(task))
    let record = try JSONDecoder().decode(Record.self, from: data)
    guard record.owner == owner, record.taskID == task,
      try record.checksum == checksum(record)
    else { throw CocoaError(.fileReadCorruptFile) }
    try record.validateLog()
    return record
  }

  func verify(_ record: Record) throws {
    _ = try record.rebuild()
    let dir = directory(record.taskID)
    try record.verify(
      first: dir.appendingPathComponent("first-pass.pdf"),
      second: dir.appendingPathComponent("second-pass.pdf"))
  }

  func restore() throws -> (Record, PrintFiles) {
    let record = try read()
    try verify(record)
    let files = try PrintFiles()
    let dir = directory(record.taskID)
    let first = dir.appendingPathComponent("first-pass.pdf")
    let second = dir.appendingPathComponent("second-pass.pdf")
    try space.require(
      files.folder, PrintBudget.sum(PrintSpace.size(first), PrintSpace.size(second)))
    try FileManager.default.copyItem(at: first, to: files.front)
    try FileManager.default.copyItem(at: second, to: files.back)
    try space.require(files.folder)
    try record.verify(first: files.front, second: files.back)
    return (record, files)
  }

  func clear() throws {
    if exists { try FileManager.default.removeItem(at: folder) }
  }
}
