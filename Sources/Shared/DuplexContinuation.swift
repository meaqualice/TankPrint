import CoreGraphics
import Foundation

extension RecoveryStore {
  typealias SheetID = DuplexPlanner.SheetID
  typealias Pass = TrackedJob.Pass

  // K refers to the original stream, never to the last retry. Disjoint good
  // sheets beyond a jam have their own explicit positions and are not K.
  struct Checkpoint: Codable, Equatable {
    let after: Int
    let attempt: UUID
    let pass: Pass
    let prefix: Int
    let isolated: [SheetID]
    let kept: [Int]
  }

  struct Work: Equatable {
    let pass: Pass
    let range: Range<Int>
    let excluded: [Int]
    let repair: SheetID?

    var count: Int { range.count - excluded.count }
    var first: Int { range.lowerBound }
    func attempt(_ id: UUID) -> Attempt {
      Attempt(
        id: id, pass: pass, range: range, excluded: excluded.isEmpty ? nil : excluded,
        repair: repair)
    }
  }

  enum Action: Equatable {
    case wait
    case inspect(Pass, UUID)
    case send(Work)
    case accept(SheetID, UUID)
    case assemble
  }
}

extension RecoveryStore.Record {
  typealias Pass = RecoveryStore.Pass
  typealias SheetID = RecoveryStore.SheetID
  typealias Work = RecoveryStore.Work
  typealias Checkpoint = RecoveryStore.Checkpoint

  var activeAttempt: RecoveryStore.Attempt? {
    attempts.last { $0.result == .acknowledged || $0.result == .intent }
  }

  var isolated: [SheetID] { (checks ?? []).flatMap(\.isolated) }

  // Index the saved one-copy mapping directly. No source documents, current
  // settings or expanded copies are needed to inspect or resume a job.
  func ordinal(_ position: Int, _ pass: Pass) -> Int {
    pass == .first && request.feedProfile?.reverseFirst == true ? position : pages - 1 - position
  }

  func sheetID(_ position: Int, _ pass: Pass) -> SheetID {
    let index = ordinal(position, pass)
    let sheet = sheets[index % sheets.count]
    let doc = sheet.front.doc
    return SheetID(
      task: taskID, copy: index / sheets.count + 1, document: doc,
      version: documents[doc], number: sheet.number)
  }

  func position(_ id: SheetID, _ pass: Pass) -> Int? {
    guard id.task == taskID, documents.indices.contains(id.document),
      documents[id.document] == id.version, id.copy > 0, id.copy <= request.copies,
      let local = sheets.firstIndex(where: { $0.front.doc == id.document && $0.number == id.number }
      )
    else { return nil }
    return ordinal((id.copy - 1) * sheets.count + local, pass)
  }

  func prefix(_ pass: Pass) -> Int {
    checks?.last { $0.pass == pass }?.prefix ?? 0
  }

  func remaining(_ pass: Pass) -> Work? {
    var omitted = Set(isolated.compactMap { position($0, pass) })
    for check in checks ?? [] where check.pass == pass { omitted.formUnion(check.kept) }
    var start = prefix(pass)
    while start < pages && omitted.contains(start) { start += 1 }
    guard start < pages else { return nil }
    return Work(
      pass: pass, range: start..<pages,
      excluded: omitted.filter { $0 >= start }.sorted(), repair: nil)
  }

  var action: RecoveryStore.Action {
    guard !conflict, !quantityMismatch, activeAttempt != nil,
      attempts.allSatisfy({
        $0.result == .blocked || $0.result == .ruledOut
          || ($0.result == .acknowledged && $0.state.terminal)
      })
    else { return .wait }

    let accepted = Set(repairs)
    for sheet in isolated {
      let last = attempts.last { $0.repair == sheet && $0.result == .acknowledged }
      if let last, accepted.contains(last.id) { continue }
      var pass = Pass.first
      if let last, last.state == .completed, last.rejected != true {
        if last.pass == .second { return .accept(sheet, last.id) }
        pass = .second
      }
      guard let index = position(sheet, pass) else { return .wait }
      return .send(Work(pass: pass, range: index..<(index + 1), excluded: [], repair: sheet))
    }

    for pass in [Pass.first, .second] {
      if let main = latest(pass), checks?.contains(where: { $0.attempt == main.id }) != true {
        // A successful first pass was already verified at normal reload.
        if pass == .first, latest(.second) != nil {
          guard main.state == .completed else { return .wait }
          continue
        }
        return .inspect(pass, main.id)
      }
      guard checks != nil else { return .wait }
      if let work = remaining(pass) { return .send(work) }
    }
    return .assemble
  }

  func checkpoint(prefix k: Int, damaged: [Int], kept: [Int]) throws -> Checkpoint {
    guard case .inspect(let pass, let attempt) = action,
      (prefix(pass)...pages).contains(k), let current = latest(pass),
      Set(damaged + kept).count == damaged.count + kept.count
    else { throw SubmissionBlock.changed }
    let omitted = Set(current.excluded ?? [])
    guard
      (damaged + kept).allSatisfy({
        $0 >= k && current.range.contains($0) && !omitted.contains($0)
      })
    else { throw SubmissionBlock.changed }
    // Never infer success past an unidentified hole. Every intervening
    // position must be explicitly isolated, previously saved, or verified.
    if let last = kept.max() {
      let known = Set(damaged + kept).union(omitted)
      guard let firstDamage = damaged.min(), firstDamage < (kept.min() ?? 0),
        (max(current.range.lowerBound, k)...last).allSatisfy(known.contains)
      else { throw SubmissionBlock.changed }
    }
    return Checkpoint(
      after: attempts.count, attempt: attempt, pass: pass, prefix: k,
      isolated: damaged.sorted().map { sheetID($0, pass) }, kept: kept.sorted())
  }

  mutating func confirm(_ check: Checkpoint) throws {
    let indices = check.isolated.compactMap { position($0, check.pass) }
    guard !terminal,
      try checkpoint(prefix: check.prefix, damaged: indices, kept: check.kept) == check
    else { throw SubmissionBlock.changed }
    checks = (checks ?? []) + [check]
    if check.pass == .first {
      confirmedFirst = check.prefix
    } else {
      confirmedSecond = check.prefix
    }
  }

  mutating func begin(_ work: Work, id: UUID) throws {
    guard !terminal, checks != nil, action == .send(work) else { throw SubmissionBlock.changed }
    attempts.append(work.attempt(id))
  }

  mutating func reviewRepair(_ id: UUID, good: Bool) throws {
    guard !terminal, let index = attempts.lastIndex(where: { $0.id == id })
    else { throw SubmissionBlock.changed }
    switch action {
    case .accept(_, let pending) where pending == id: break
    case .send(let work)
    where !good && work.pass == .second && work.repair != nil
      && activeAttempt?.id == id && activeAttempt?.repair == work.repair:
      // A completed first side can still be physically spoiled or skipped.
      break
    default: throw SubmissionBlock.changed
    }
    if good { repairs.append(id) } else { attempts[index].rejected = true }
  }

  // Replay decisions against the exact journal prefix on which they were
  // made. This also validates frozen sheet identity, skipped positions,
  // restart order and the pairing of each single-sheet replacement.
  func validateContinuation() throws {
    let invalid = CocoaError(.fileReadCorruptFile)
    guard let checks, let first = checks.first, first.after > 0, first.after <= attempts.count,
      !quantityMismatch, (1...99).contains(request.copies), !sheets.isEmpty,
      sheets.count <= Int.max / request.copies, sheets.count * request.copies == pages,
      sheets.allSatisfy({ documents.indices.contains($0.front.doc) })
    else { throw invalid }
    var replay = self
    replay.attempts = Array(attempts.prefix(first.after))
    replay.checks = nil
    replay.repairs = []
    replay.conflict = false
    replay.confirmedFirst = replay.latest(.second) == nil ? 0 : pages
    replay.confirmedSecond = 0
    replay.stage = .ready  // Reconstruct the state before completion or explicit discard.
    replay.stage = replay.currentStage
    try replay.validateLog()
    let accepted = Set(repairs)
    var cursor = 0
    for i in first.after...attempts.count {
      if cursor < checks.count, checks[cursor].after == i {
        try replay.confirm(checks[cursor])
        cursor += 1
      }
      if i == attempts.count { break }
      let item = attempts[i]
      guard case .send(let work) = replay.action, item.result != .ruledOut else { throw invalid }
      try replay.begin(work, id: item.id)
      guard let expected = replay.attempts.last, expected.pass == item.pass,
        expected.range == item.range, expected.excluded == item.excluded,
        expected.repair == item.repair
      else { throw invalid }
      replay.attempts[i].state = item.state
      replay.attempts[i].result = item.result
      replay.attempts[i].number = item.number
      if accepted.contains(item.id) || item.rejected != nil {
        try replay.reviewRepair(item.id, good: accepted.contains(item.id))
        guard replay.attempts[i] == item else { throw invalid }
      }
    }
    guard cursor == checks.count, replay.repairs == repairs,
      confirmedFirst == replay.confirmedFirst,
      confirmedSecond == replay.confirmedSecond
    else { throw invalid }
  }
}

extension RecoveryStore.Work {
  // Extract vector pages from the verified spool copy. The temporary owner
  // lives through synchronous submission and cleans up even on a blocked send.
  func extract(from files: PrintFiles, size: CGSize, space: PrintSpace,
    checkWaiting: () throws -> Void = {}) throws -> PrintFiles {
    try checkWaiting()
    let source = pass == .first ? files.front : files.back
    let output = try PrintFiles()
    try space.require(
      output.folder,
      PrintBudget.sum(
        PrintSpace.size(source),
        PrintBudget.product(count, PrintBudget.pageRecord)))
    var box = CGRect(origin: .zero, size: size)
    guard let pdf = CGPDFDocument(source as CFURL), count > 0, range.lowerBound >= 0,
      range.upperBound <= pdf.numberOfPages, let sink = CGDataConsumer(url: output.front as CFURL),
      let context = CGContext(consumer: sink, mediaBox: &box, nil)
    else { throw Problem(tr("Could not create the print PDF.")) }
    let skips = Set(excluded)
    do {
      defer { context.closePDF() }
      for index in range where !skips.contains(index) {
        try checkWaiting()
        try Task.checkCancellation()
        try autoreleasepool {
          guard let page = pdf.page(at: index + 1) else { throw CocoaError(.fileReadCorruptFile) }
          context.beginPDFPage(nil)
          context.drawPDFPage(page)
          context.endPDFPage()
        }
        try space.require(output.folder)
      }
    }
    try space.require(output.folder)
    guard CGPDFDocument(output.front as CFURL)?.numberOfPages == count else {
      throw Problem(tr("Could not create the print PDF."))
    }
    return output
  }
}
