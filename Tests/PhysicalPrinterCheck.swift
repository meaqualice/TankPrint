import CoreGraphics
import Foundation

typealias Path = PaperPath

// Literal expectations use reading order. They never derive a back from a front,
// sort a job, or call any production code. A nil back is an untouched sheet.
struct Pair: Codable, Equatable, CustomStringConvertible {
  let front: Path.Impression
  let back: Path.Impression?
  init(_ front: Path.Impression, _ back: Path.Impression? = nil) {
    self.front = front
    self.back = back
  }
  var description: String { "\(front) / \(back?.description ?? "untouched")" }
}

struct Difference: Codable, CustomStringConvertible {
  let position: Int
  let sheetID: Int?
  let expected: String
  let actual: String
  var description: String {
    "stack[\(position)] sheet=\(sheetID.map(String.init) ?? "-") expected \(expected), got \(actual)"
  }
}

private func readPair(_ sheet: Path.Sheet, _ readingFlip: Path.Flip) -> Pair? {
  // Read the two registered images directly, independently of turn() and visible.
  // The back is viewed through the opposite axis, with the head mirrored.
  precondition(readingFlip != .none)
  guard var front = sheet.up == .a ? sheet.a : sheet.b else {
    return nil
  }
  var back = sheet.up == .a ? sheet.b : sheet.a
  front.degrees = (front.degrees + sheet.head) % 360
  if let angle = back?.degrees {
    let axis = readingFlip == .leftRight ? 0 : 180
    back?.degrees = (angle + axis - sheet.head + 360) % 360
  }
  return Pair(front, back)
}

func inspect(_ result: Path.Result, expected: [Pair], readingFlip: Path.Flip) -> Difference? {
  var seen = Set<Int>()
  for i in 0..<max(result.output.count, expected.count) {
    func mismatch(_ id: Int?, _ actual: String) -> Difference {
      let wanted = expected.indices.contains(i) ? expected[i].description : "end of stack"
      return Difference(position: i + 1, sheetID: id, expected: wanted, actual: actual)
    }
    guard result.output.indices.contains(i) else {
      if let stop = result.stopped {
        return mismatch(
          stop.sheet?.id, "\(stop.action.rawValue) pass \(stop.pass) at \(stop.position)")
      }
      return mismatch(nil, "missing sheet")
    }
    let sheet = result.output[i]
    guard seen.insert(sheet.id).inserted else { return mismatch(sheet.id, "duplicate sheet") }
    guard let actual = readPair(sheet, readingFlip) else {
      return mismatch(sheet.id, "untouched front")
    }
    if !expected.indices.contains(i) || actual != expected[i] {
      return mismatch(sheet.id, actual.description)
    }
  }
  if let stop = result.stopped {
    return Difference(
      position: stop.position, sheetID: stop.sheet?.id, expected: "completed job",
      actual: "\(stop.action.rawValue) pass \(stop.pass)")
  }
  if let extra = result.remaining.first {
    return Difference(
      position: expected.count + 1, sheetID: extra.id, expected: "empty feeder",
      actual: "unprinted sheet")
  }
  return nil
}

struct Scenario: Codable {
  var input: Path.Input
  var expected: [Pair]
  var readingFlip: Path.Flip = .leftRight
  var shouldPass = true
}

private struct Trace: Codable {
  let scenario: Scenario
  let result: Path.Result
  let difference: Difference?
  let reading: [Pair?]
}

private func page(_ n: Int, _ document: String = "A", _ copy: Int = 1) -> Path.Impression {
  Path.Impression(document: document, copy: copy, cells: [n])
}
private func pad(_ copy: Int = 1, mark: Bool = false) -> Path.Impression {
  Path.Impression(document: "A", copy: copy, cells: [], mark: mark)
}
private func grid(_ pages: Int?...) -> Path.Impression {
  Path.Impression(document: "A", copy: 1, cells: pages)
}

private func sample(
  _ name: String, _ first: [Path.Impression], _ second: [Path.Impression]?, _ expected: [Pair],
  device: Path.Device = .a
) -> Scenario {
  let input = Path.Input(
    name: name, device: device, stock: expected.count,
    first: Path.Job(faces: first), second: second.map { Path.Job(faces: $0) })
  return Scenario(input: input, expected: expected)
}

func fixtures() -> [Scenario] {
  let a = page(1)
  let b = page(2)
  let c = page(3)
  let d = page(4)
  let e = page(5)
  let f = page(6)
  let g = page(7)
  var book8 = sample(
    "booklet8", [grid(4, 5), grid(2, 7)], [grid(6, 3), grid(8, 1)],
    [Pair(grid(8, 1), grid(2, 7)), Pair(grid(6, 3), grid(4, 5))])
  var book5 = sample(
    "booklet5", [grid(4, 5), grid(2, nil)], [grid(nil, 3), grid(nil, 1)],
    [Pair(grid(nil, 1), grid(2, nil)), Pair(grid(nil, 3), grid(4, 5))])
  book8.input.mediaEdge = .left
  book8.input.reload.edge = .left
  book5.input.mediaEdge = .left
  book5.input.reload.edge = .left
  return [
    sample(
      "odd7", [pad(), f, d, b], [g, e, c, a], [Pair(a, b), Pair(c, d), Pair(e, f), Pair(g, pad())]),
    sample(
      "files3plus4", [page(4, "B"), page(2, "B"), pad(), b], [page(3, "B"), page(1, "B"), c, a],
      [
        Pair(a, b), Pair(c, pad()), Pair(page(1, "B"), page(2, "B")),
        Pair(page(3, "B"), page(4, "B")),
      ]),
    sample(
      "selected", [page(18), page(9), d], [page(13), g, b],
      [Pair(b, d), Pair(g, page(9)), Pair(page(13), page(18))]),
    sample(
      "fourUp", [pad(), grid(5, 6, 7, 8)], [grid(9, 10, nil, nil), grid(1, 2, 3, 4)],
      [Pair(grid(1, 2, 3, 4), grid(5, 6, 7, 8)), Pair(grid(9, 10, nil, nil), pad())]),
    sample(
      "repeat", [pad(), grid(2, 2, 2, 2)], [grid(3, 3, 3, 3), grid(1, 1, 1, 1)],
      [Pair(grid(1, 1, 1, 1), grid(2, 2, 2, 2)), Pair(grid(3, 3, 3, 3), pad())]),
    book8, book5,
    sample("singlePass", [page(1, "B"), a], nil, [Pair(a), Pair(page(1, "B"))]),
    sample(
      "threeCopies",
      [
        pad(3), page(4, "A", 3), page(2, "A", 3),
        pad(2), page(4, "A", 2), page(2, "A", 2), pad(), d, b,
      ],
      [
        page(5, "A", 3), page(3, "A", 3), page(1, "A", 3),
        page(5, "A", 2), page(3, "A", 2), page(1, "A", 2), e, c, a,
      ],
      (1...3).flatMap { n in
        [
          Pair(page(1, "A", n), page(2, "A", n)), Pair(page(3, "A", n), page(4, "A", n)),
          Pair(page(5, "A", n), pad(n)),
        ]
      }, device: .f),
  ]
}

private func cases() -> [Scenario] {
  var samples = fixtures()
  let expected = [
    Pair(page(1), page(2)), Pair(page(3), page(4)),
    Pair(page(5), page(6)), Pair(page(7), page(8)),
  ]
  let down = [8, 6, 4, 2].map { page($0) }
  let up = [2, 4, 6, 8].map { page($0) }
  let second = [7, 5, 3, 1].map { page($0) }
  let standard = sample("top8", down, second, expected)
  for (name, device) in [("A", Path.Device.a), ("B", .b), ("C", .c), ("D", .d)] {
    for reverse in [false, true] {
      for rotate in [false, true] {
        let faces = second.map { value -> Path.Impression in
          var ink = value
          ink.degrees = rotate ? 180 : 0
          return ink
        }
        var scenario = sample(
          "\(name)-order\(reverse ? 1 : 0)-turn\(rotate ? 1 : 0)",
          reverse ? up : down, faces, expected, device: device)
        scenario.shouldPass =
          reverse == ["B", "D"].contains(name)
          && rotate == ["C", "D"].contains(name)
        samples.append(scenario)
      }
    }
  }
  func add(_ name: String, _ base: Scenario, valid: Bool = false, _ edit: (inout Scenario) -> Void)
  {
    var scenario = base
    scenario.input.name = name
    scenario.shouldPass = valid
    edit(&scenario)
    samples.append(scenario)
  }
  add("bottomWrongPass", standard) {
    $0.input.device = .b
    $0.input.second!.faces = [1, 3, 5, 7].map { page($0) }
  }
  add("sameSide", standard) { $0.input.reload.flip = .none }
  add("wrongEdge", standard) { $0.input.reload.edge = .foot }
  add("wrongAxis", standard) { $0.input.reload.flip = .endOverEnd }
  add("shortEdgeReading", standard, valid: true) {
    $0.input.reload.flip = .endOverEnd
    $0.readingFlip = .endOverEnd
  }
  add("landscapeLeft", standard, valid: true) {
    $0.input.mediaEdge = .left
    $0.input.reload.edge = .left
  }
  add("landscapeRight", standard) {
    $0.input.mediaEdge = .left
    $0.input.reload.edge = .right
  }
  add("leftEdge", standard) { $0.input.reload.edge = .left }
  add("rightEdge", standard) { $0.input.reload.edge = .right }
  add("faceDown", standard) { $0.input.device.faceDown = true }
  add("depositUnder", standard) { $0.input.device.deposit = .bottom }
  add("repeatedPage", standard) { $0.input.second!.faces[1] = page(7) }
  add("wrongCopy", standard) { $0.input.second!.faces[0].copy = 2 }
  add("wrongDocument", standard) { $0.input.first.faces[0].document = "B" }
  add("lost", standard) { $0.input.fault = .init(pass: 1, position: 2, kind: .loseSheet) }
  add("duplicate", standard) { $0.input.fault = .init(pass: 2, position: 2, kind: .duplicateSheet) }
  add("jamRecovery", standard, valid: true) {
    $0.input.fault = .init(pass: 2, position: 3, kind: .stopBefore)
    $0.input.resumeAfterPause = true
  }
  add("jam", standard) { $0.input.fault = .init(pass: 2, position: 3, kind: .stopBefore) }
  let odd = samples.first { $0.input.name == "odd7" }!
  add("skipWhite", odd) { $0.input.device = .e }
  add("mark", odd, valid: true) {
    $0.input.device = .e
    $0.input.first.faces[0].mark = true
    $0.expected[3] = Pair(page(7), pad(mark: true))
  }
  add("filteredMark", odd) {
    $0.input.device = .e
    $0.input.device.filterMark = true
    $0.input.first.faces[0].mark = true
    $0.expected[3] = Pair(page(7), pad(mark: true))
  }
  var white = page(4)
  white.whiteSource = true
  let original = sample(
    "whiteSource", [white, page(2)], [page(3), page(1)],
    [Pair(page(1), page(2)), Pair(page(3), white)])
  samples.append(original)
  add("skipSource", original) { $0.input.device = .e }
  add("sourceReplacedByPad", original) { $0.input.first.faces[0] = pad() }
  add("ignoredCollation", standard) {
    $0.input.device = .f
    $0.input.stock = 8
    $0.input.first.hardwareCopies = 2
    $0.input.second!.hardwareCopies = 2
    // A collating driver emits copy 1 first, leaving copy 2 on top.
    $0.expected = [2, 1].flatMap { n in
      [
        Pair(page(1, "A", n), page(2, "A", n)), Pair(page(3, "A", n), page(4, "A", n)),
        Pair(page(5, "A", n), page(6, "A", n)), Pair(page(7, "A", n), page(8, "A", n)),
      ]
    }
  }
  add("honoredCollation", samples.last!, valid: true) { $0.input.device = .a }
  return samples
}

private func validateMechanics(_ trace: Trace) {
  let result = trace.result
  let events = result.events
  let output = result.output
  let name = trace.scenario.input.name
  func numbers(_ sheets: [Path.Sheet]) -> [Int] {
    sheets.compactMap { $0.visible?.cells.first ?? nil }
  }
  func require(_ condition: @autoclosure () -> Bool) {
    precondition(
      condition(), "Unexpected paper path in \(name): \(String(describing: trace.difference))")
  }
  switch name {
  case "A-order0-turn0", "B-order1-turn0":
    let pick = events.filter { $0.pass == 2 && $0.action == .pick }.compactMap(\.sheet)
    require(pick.compactMap { $0.a?.cells.first ?? nil } == [8, 6, 4, 2])
    require(pick.allSatisfy { $0.up == .b && $0.b == nil })
    require(output.map(\.id) == [4, 3, 2, 1])
    require(events.filter { $0.action == .flipStack }.count == 1)
    require(events.filter { $0.action == .deposit }.count == 8)
  case "pdfSwapped": require(trace.difference?.position == 2 && trace.difference?.sheetID == 3)
  case "bottomWrongPass":
    require(numbers(output) == [7, 5, 3, 1])
    require(output.compactMap { $0.a?.cells.first ?? nil } == [8, 6, 4, 2])
    require(trace.difference?.position == 1 && trace.difference?.sheetID == 4)
  case "sameSide": require(result.stopped?.action == .overprint && trace.difference?.sheetID == 4)
  case "threeCopies":
    require(events.filter { $0.action == .flipStack }.count == 1)
    require(output.count == 9 && Set(output.map(\.id)).count == 9)
  case "skipSource":
    require(events.first?.action == .skip && result.stopped?.action == .emptyFeeder)
  case "honoredCollation": require(numbers(output) == [1, 3, 5, 7, 1, 3, 5, 7])
  case "wrongAxis", "wrongEdge": require(output.first?.a?.degrees == 0 && output.first?.head == 180)
  case "leftEdge": require(output.first?.head == 90)
  case "rightEdge": require(output.first?.head == 270)
  case "lost":
    require(events.contains { $0.action == .lose } && result.stopped?.action == .emptyFeeder)
  case "duplicate": require(output.count == 5 && Set(output.map(\.id)).count == 4)
  case "jamRecovery":
    let i = events.firstIndex { $0.action == .stopped }!
    require(events[i + 1].action == .resumed && events[i + 2].action == .pick)
    require(events[i].sheet?.id == events[i + 2].sheet?.id && events[i + 2].position == 3)
    require(numbers(output) == [1, 3, 5, 7])
  case "jam":
    require(
      result.stopped?.position == 3 && numbers(output) == [5, 7] && result.remaining.count == 2)
  case "skipWhite", "filteredMark":
    require(events.filter { $0.action == .skip }.count == 1)
    require(result.stopped?.action == .emptyFeeder && output.count == 3)
  case "ignoredCollation": require(numbers(output) == [1, 1, 3, 3, 5, 5, 7, 7])
  case "singlePass": require(!events.contains { $0.action == .flipStack })
  default: break
  }
}

private func execute(_ scenario: Scenario) -> Trace {
  let result = Path.run(scenario.input)
  return Trace(
    scenario: scenario, result: result,
    difference: inspect(result, expected: scenario.expected, readingFlip: scenario.readingFlip),
    reading: result.output.map { readPair($0, scenario.readingFlip) })
}

#if !PLANNER_CHECK
  @main struct PhysicalPrinterCheck {
    static func main() throws {
      let directory = URL(fileURLWithPath: "build/duplex-p0/traces", isDirectory: true)
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.sortedKeys]
      let decoder = JSONDecoder()
      var scenarios = cases()
      // Read actual raster payloads in job order. The oracle still uses the literal eight-page stack.
      func stream(_ name: String, _ order: [Int]) throws -> [Path.Impression] {
        let pdf = try PhysicalPrinterPDF.generate(order.map { .init(document: 1, page: $0) })
        try pdf.write(to: directory.appendingPathComponent(name + ".pdf"), options: .atomic)
        return try PhysicalPrinterPDF.read(pdf).map {
          page($0.page, $0.document == 1 ? "A" : "unknown")
        }
      }
      var raster = scenarios.first { $0.input.name == "A-order0-turn0" }!
      raster.input.name = "pdf8"
      raster.input.first.faces = try stream("backs", [8, 6, 4, 2])
      raster.input.second!.faces = try stream("fronts", [7, 5, 3, 1])
      scenarios.append(raster)
      raster.input.name = "pdfSwapped"
      raster.input.second!.faces = try stream("swapped", [7, 3, 5, 1])
      raster.shouldPass = false
      scenarios.append(raster)
      precondition(Set(scenarios.map { $0.input.name }).count == scenarios.count)
      var rejected = 0
      for scenario in scenarios {
        let trace = execute(scenario)
        let name = scenario.input.name
        let url = directory.appendingPathComponent(name + ".json")
        let data = try encoder.encode(trace)
        try data.write(to: url, options: .atomic)
        let restored = try decoder.decode(Trace.self, from: Data(contentsOf: url))
        let replay = try encoder.encode(execute(restored.scenario))
        precondition(replay == data, "Nondeterministic trace \(url.path)")
        if let difference = trace.difference {
          guard !scenario.shouldPass else { fatalError("\(url.path): \(difference)") }
          rejected += 1
        } else {
          precondition(scenario.shouldPass, "Missed invalid stack: \(url.path)")
        }
        validateMechanics(trace)
      }
      try encoder.encode(scenarios.map { $0.input.name }).write(
        to: directory.deletingLastPathComponent().appendingPathComponent("index.json"),
        options: .atomic)
      print(
        "PASS P0 physical printer A–F: \(scenarios.count-rejected) correct stacks, \(rejected) negative controls rejected"
      )
      print("PASS P0 deterministic JSON replay: \(scenarios.count) scenarios in \(directory.path)")

      let labels =
        (1...8).map { PhysicalPrinterPDF.Label(document: 1, page: $0) }
        + [.init(document: 2, page: 7), .init(document: 255, page: 65535)]
      let data = try PhysicalPrinterPDF.generate(labels)
      try data.write(to: directory.appendingPathComponent("source.pdf"), options: .atomic)
      let decoded = try PhysicalPrinterPDF.read(data)
      precondition(decoded == labels)
      for transform in [
        CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 240, ty: 320),
        CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 240, ty: 0),
      ] {
        do {
          _ = try PhysicalPrinterPDF.read(data, transform: transform)
          fatalError("Missed rotated or mirrored sheet")
        } catch PhysicalPrinterPDF.Failure.badCorners {}
      }
      print(
        "PASS P0 PDF raster: document/page codes, arrow, asymmetric corners, rotation and mirror controls"
      )
    }
  }
#endif
