import PDFKit

private typealias Pass = TrackedJob.Pass
private typealias Path = PaperPath

// Capture exactly what reached the synchronous transport, not what the UI
// predicted. Copy identity travels in the journal, never in the PDF artwork.
private final class ContinuationQueue {
  let store: RecoveryStore
  var states = [Int32: JobState]()
  var titles = [Int32: String]()
  var packets = [[Path.Impression]]()
  var loseReply = false
  var block = false

  init(_ store: RecoveryStore) { self.store = store }

  @MainActor func open() -> Studio {
    Studio(
      recovery: store, initialQueue: "Unrelated",
      readJobs: { jobs in
        var snapshot = QueueSnapshot(states: ["Sim": self.states])
        for job in jobs { snapshot.match(job, titles: self.titles) }
        return snapshot
      },
      send: { request, url in
        let record = try self.store.read()
        let attempt = record.attempts.last!
        precondition(
          attempt.result == .intent && request == record.request && request.queue == "Sim")
        precondition(request.deviceCopies == 1 && request.arguments.contains("copies=1"))
        if self.block { throw SubmissionBlock.refused }
        let pdf = CGPDFDocument(url as CFURL)!
        let positions = attempt.range.filter { !(attempt.excluded ?? []).contains($0) }
        precondition(pdf.numberOfPages == positions.count && !positions.isEmpty)
        let turn = attempt.pass == .second && request.feedProfile?.rotateSecond == true
        let packet = try positions.enumerated().map { i, index -> Path.Impression in
          let content = try readTargets(pdf.page(at: i + 1)!, request.options, turned: turn)
          let ascending = attempt.pass == .first && request.feedProfile?.reverseFirst == true
          let offset = ascending ? index : record.pages - 1 - index
          return Path.Impression(
            document: "fixture", copy: offset / record.sheets.count + 1,
            cells: content, degrees: turn ? 180 : 0)
        }
        let number = Int32(self.packets.count + 1)
        self.packets.append(packet)
        self.titles[number] = "TankPrint-" + attempt.id.uuidString
        self.states[number] = .processing
        if self.loseReply { throw Problem("Lost reply") }
        return number
      },
      transport: PrintTransport(
        list: { [] }, inspect: { _ in fatalError() },
        spool: { _, _, _ in fatalError() }))
  }
}

private struct ContinuationFixture {
  let counts: [Int]
  let copies: Int
  let bottom: Bool
  let turn: Bool
  let request: Submission
  let pair: RenderedPair
  var pages: Int { counts.reduce(0) { $0 + ($1 + 1) / 2 } * copies }

  init(_ counts: [Int], copies: Int, bottom: Bool, turn: Bool) throws {
    self.counts = counts
    self.copies = copies
    self.bottom = bottom
    self.turn = turn
    let sources = try counts.enumerated().map { try codedOriginal($0.offset + 1, $0.element) }
    let options = Options(color: 0, duplex: 1)
    let plan = DuplexPlanner(
      counts: counts, options: options, copies: copies,
      reverseFirst: bottom, rotateSecond: turn, documents: sources.map(\.id))
    request = Submission(
      queue: "Sim", options: options, copies: copies,
      feedProfile: FeedProfile(reverseFirst: bottom, rotateSecond: turn))
    let files = try PrintFiles()
    pair = try files.render(plan, sources: sources, store: RecoveryStore(folder: files.folder))!
  }

  // Original composed sheets are constructed independently, in reading order.
  func verify(
    _ first: [Path.Impression], _ second: [Path.Impression],
    _ replacements: [(Int, Path.Sheet)], _ name: String
  ) {
    var actual = printStack(first, second)
    for (index, sheet) in replacements.sorted(by: { $0.0 < $1.0 }) {
      actual.insert(sheet, at: index)
    }
    var expected = [(Path.Impression, Path.Impression)]()
    for copy in 1...copies {
      for (doc, count) in counts.enumerated() {
        for page in stride(from: 1, through: count, by: 2) {
          func face(_ n: Int) -> Path.Impression {
            Path.Impression(
              document: "fixture", copy: copy, cells: [n > count ? nil : doc * 1000 + n])
          }
          expected.append((face(page), face(page + 1)))
        }
      }
    }
    precondition(actual.count == expected.count, name)
    for (i, sheet) in actual.enumerated() {
      precondition(
        sheet.up == .b && sheet.head == 0 && sheet.b == expected[i].0 && sheet.a == expected[i].1,
        "\(name) sheet \(i + 1) actual \(sheet) expected \(expected[i])")
    }
  }

  func printStack(_ first: [Path.Impression], _ second: [Path.Impression]) -> [Path.Sheet] {
    precondition(first.count == second.count)
    let device = Path.Device(pickup: bottom ? .bottom : .top, refeedOffset: turn ? 180 : 0)
    let input = Path.Input(
      name: "T12", device: device, stock: first.count,
      first: .init(faces: first), second: .init(faces: second))
    let result = Path.run(input, tracing: false)
    precondition(result.stopped == nil && result.remaining.isEmpty)
    return result.output
  }

  @MainActor func start(_ pass: Pass) async throws -> (ContinuationQueue, Studio) {
    let store = RecoveryStore(folder: pair.files.folder.appendingPathComponent(UUID().uuidString))
    _ = try store.stage(pair, request)
    let queue = ContinuationQueue(store)
    let s = queue.open()
    s.retry(s.frontJob!.id)
    try await idle(s)
    precondition(s.jobs.continuationAction == .wait)
    queue.states[1] = pass == .first ? .aborted : .completed
    await s.refreshJobs()
    if pass == .second {
      s.printJob(verified: true)
      try await idle(s)
      queue.states[2] = .canceled
      await s.refreshJobs()
    }
    return (queue, s)
  }

  @MainActor func run(
    _ pass: Pass, _ k: Int, damage: [Int] = [], kept: [Int] = [],
    repeatStop: Bool = false, restart: Bool = false, damageBoth: Bool = false
  ) async throws {
    let name = "\(counts)x\(copies) bottom=\(bottom) turn=\(turn) \(pass) K=\(k) damage=\(damage)"
    let (queue, original) = try await start(pass)
    var s = original
    var first = pass == .first ? Array(queue.packets[0].prefix(k)) : queue.packets[0]
    var second = pass == .first ? [] : Array(queue.packets[1].prefix(k))
    // Remove the spoiled stock from the first-pass stack before refeeding.
    if pass == .second {
      for index in damage.map({ bottom ? pages - 1 - $0 : $0 }).sorted(by: >) {
        first.remove(at: index)
      }
    }
    for index in kept {
      if pass == .first {
        first.append(queue.packets[0][index])
      } else {
        second.append(queue.packets[1][index])
      }
    }
    var replacements = [(Int, Path.Sheet)]()
    var back: Path.Impression?
    var didStop = false
    var repairFailures = Set<Pass>()
    var rejected = false
    var rejectedFirst = false
    var secondDamage = false
    var nextK = k
    var initial = true
    for _ in 0..<40 {
      if restart {
        s = queue.open()
        precondition(s.jobs.continuationAction == .wait && !s.damagedRecovery, name)
        await s.refreshJobs(manual: true)
      }
      let saved = try queue.store.read()
      let before = queue.packets.count
      precondition(s.back != nil && !s.damagedRecovery && !s.backConflict, name + s.error)
      switch s.jobs.continuationAction {
      case .wait: fatalError("Stalled: " + name + s.error)
      case .inspect(let current, _):
        let check = try saved.checkpoint(
          prefix: nextK, damaged: initial ? damage : (secondDamage && nextK == 2 ? [2] : []),
          kept: initial ? kept : [])
        s.jobs.proceed(.confirm(check), from: saved)
        s.jobs.proceed(.confirm(check), from: saved)
        precondition(!s.busy && queue.packets.count == before && s.jobs.continuing, name + s.error)
        if initial && k == pages && pass == .second {
          precondition(s.jobs.continuationAction == .assemble)
        }
        if current == .second && pages == 10 && nextK == 4 && damage.isEmpty {
          guard case .send(let work) = s.jobs.continuationAction else { fatalError(name) }
          precondition(work.first == 4 && work.count == 6)
        }
        initial = false
        nextK = pages
      case .send(let work):
        if repeatStop && !rejectedFirst && work.repair != nil && work.pass == .second {
          s.jobs.proceed(.review(saved.activeAttempt!.id, good: false), from: saved)
          rejectedFirst = true
          back = nil
          continue
        }
        s.jobs.proceed(.send(work), from: saved)
        s.jobs.proceed(.send(work), from: saved)
        try await idle(s)
        precondition(queue.packets.count == before + 1 && queue.store.exists, name + s.error)
        let packet = queue.packets.last!
        var state = JobState.completed
        if work.repair != nil {
          precondition(packet.count == 1)
          if repeatStop && repairFailures.insert(work.pass).inserted {
            state = .aborted
            back = nil
          } else if work.pass == .first {
            back = packet[0]
          } else {
            precondition(back != nil)
          }
        } else {
          if pass == .second && pages == 10 && k == 4 && !didStop {
            precondition(packet.map(\.cells) == [[11], [9], [7], [5], [3], [1]], name)
          }
          var good = packet
          if repeatStop && !didStop && packet.count > 1 {
            didStop = true
            state = .canceled
            good = [packet[0]]
            nextK = work.first + 1
          }
          if damageBoth && !secondDamage && work.pass == .second {
            // Bottom pickup. Original first-pass position 9 has already been
            // rebuilt, so it is absent at the far end of the second stream.
            precondition(bottom && damage == [8] && work.first == 0)
            secondDamage = true
            state = .aborted
            nextK = 2
            good = Array(packet.prefix(2))
            first.remove(at: first.count - 3)
          }
          if work.pass == .first { first += good } else { second += good }
        }
        queue.states[Int32(queue.packets.count)] = state
        await s.refreshJobs()
      case .accept(let sheet, let id):
        let good = !repeatStop || rejected
        if good {
          let slot = pages - 1 - saved.position(sheet, .second)!
          replacements.append((slot, printStack([back!], queue.packets.last!)[0]))
        } else {
          rejected = true
        }
        s.jobs.proceed(.review(id, good: good), from: saved)
        back = nil
      case .assemble:
        let expectedCount = damage.count + (damageBoth ? 1 : 0)
        precondition(replacements.count == expectedCount && saved.repairs.count == expectedCount)
        verify(first, second, replacements, name)
        s.jobs.proceed(.assembled, from: saved)
        precondition(!queue.store.exists && s.back == nil && queue.packets.count == before, name)
        return
      }
    }
    fatalError(name)
  }
}

@MainActor func checkDuplexContinuation() async throws {
  for bottom in [false, true] {
    for turn in [false, true] {
      let small = try ContinuationFixture([3, 4], copies: 1, bottom: bottom, turn: turn)
      for pass in [Pass.first, .second] {
        for k in 0...small.pages { try await small.run(pass, k) }
        for k in 0..<small.pages { try await small.run(pass, k, damage: [k]) }
      }
    }
  }
  print("PASS T12 A–D 两趟逐一遍历 0…4 断点和每张损坏位置，实际提交 PDF 像素与独立纸叠逐张比对")
  let ten = try ContinuationFixture([20], copies: 1, bottom: false, turn: false)
  try await ten.run(.second, 4, repeatStop: true, restart: true)
  let large = try ContinuationFixture([5, 7], copies: 5, bottom: true, turn: true)
  for pass in [Pass.first, .second] {
    for k in [0, 3, 4, 7, 34, 35] { try await large.run(pass, k, restart: true) }
    try await large.run(pass, 1, damage: [1, 3], kept: [2, 4], repeatStop: true, restart: true)
  }
  let expanded = try ContinuationFixture([15, 15], copies: 99, bottom: true, turn: true)
  try await expanded.run(.first, 8, damage: [8], restart: true, damageBoth: true)
  try await expanded.run(.second, 16, restart: true)
  let one = try ContinuationFixture([2], copies: 1, bottom: true, turn: false)
  try await one.run(.first, 0, damage: [0], restart: true)
  print("PASS T12 10 张完成 4 张后续印 11…1、1,584 张跨文件与份、反复中断、隔离多张与保留好纸、补打两面再中断及逐步重启")
  try await checkContinuationSafety(ten)
}

@MainActor private func checkContinuationSafety(_ fixture: ContinuationFixture) async throws {
  let (q, s) = try await fixture.start(.second)
  let old = try q.store.read()
  for (k, bad, good) in [
    (-1, [], []), (11, [], []), (1, [0], []), (1, [1, 1], []),
    (0, [10], []), (1, [1], [1]), (1, [1], [3]), (1, [], [2]),
  ] {
    do {
      _ = try old.checkpoint(prefix: k, damaged: bad, kept: good)
      fatalError("Invalid breakpoint")
    } catch SubmissionBlock.changed {}
  }
  let check = try old.checkpoint(prefix: 1, damaged: [1], kept: [])
  s.jobs.proceed(.confirm(check), from: old)
  let checkpoint = try q.store.read()
  guard case .send(let repair) = s.jobs.continuationAction else { fatalError() }
  s.retry(s.backJob!.id)
  s.printJob(verified: true)
  s.jobs.proceed(.send(repair), from: old)
  precondition(!s.busy && q.packets.count == 2)
  q.block = true
  s.jobs.proceed(.send(repair), from: checkpoint)
  try await idle(s)
  precondition(q.packets.count == 2 && s.jobs.continuationAction == .send(repair))
  q.block = false
  q.loseReply = true
  s.jobs.proceed(.send(repair), from: try q.store.read())
  try await idle(s)
  precondition(q.packets.count == 3 && s.jobs.continuationAction == .wait)
  let restarted = q.open()
  await restarted.refreshJobs()
  precondition(restarted.history.first?.number == 3 && restarted.jobs.continuationAction == .wait)
  q.states[3] = .completed
  await restarted.refreshJobs()
  guard case .send(let next) = restarted.jobs.continuationAction else { fatalError() }
  precondition(next.pass == .second && next.repair == repair.repair)
  let before = try q.store.read()
  var invalid = before
  invalid.attempts[3].excluded = [0]
  do {
    try q.store.save(&invalid)
    fatalError("Tampered exclusion")
  } catch {}
  q.states[2] = nil
  await restarted.refreshJobs(manual: true)
  restarted.jobs.proceed(.send(next), from: before)
  precondition(!restarted.busy && restarted.jobs.continuationAction == .wait)
  q.states[2] = .processing
  await restarted.refreshJobs(manual: true)
  precondition(restarted.backConflict && q.open().backConflict && q.packets.count == 3)
  restarted.discardBack()
  precondition(!q.store.exists && !restarted.damagedRecovery)
  let (low, owner) = try await fixture.start(.first)
  let first = try low.store.read()
  owner.jobs.proceed(.confirm(try first.checkpoint(prefix: 2, damaged: [], kept: [])), from: first)
  let verified = try low.store.read()
  guard case .send(let rest) = verified.action else { fatalError() }
  let space = PrintSpace(available: { _ in 0 })
  do {
    _ = try rest.extract(from: owner.back!.files, size: first.request.options.size, space: space)
    fatalError("Extracted without storage")
  } catch PrintSpaceError.low {}
  let retained = try low.store.read()
  precondition(retained.sameRevision(as: verified) && low.packets.count == 1)
  let gate = BackDispatch(prior: retained.attempts, requireAll: true)
  do {
    try gate.validatePriorJobs(titles: [:], states: [:])
    fatalError("Missing prior job allowed continuation")
  } catch SubmissionBlock.changed {}
  owner.discardBack()
  precondition(!low.store.exists && !owner.damagedRecovery)
  print("PASS T12 越界、重复、缺口、旧确认、补打拒收与丢应答、损坏范围、未知和迟到状态均受保护")
}
