import Foundation
import PDFKit

// The only adapter between production and the mechanical oracle. Do not sort,
// rotate, pair or otherwise repair planner output here.
private func stream(_ input: DuplexPlanner.Stream) -> Path.Job {
  var faces = [Path.Impression]()
  faces.reserveCapacity(input.count)
  for i in input.indices {
    let step = input.step(at: i)
    guard input.positions(of: step.id)?.contains(i) == true,
      step.id.document == step.face.doc,
      step.id.version == input.plan.layout.documents[step.face.doc]
    else { fatalError("Bad inverse mapping \(step.id) \(input.pass) \(i)") }
    let face = step.face
    faces.append(
      .init(
        document: ["A", "B", "C", "D"][face.doc], copy: step.id.copy,
        cells: face.cells.map { $0.map { $0 + 1 } }, degrees: face.rotate ? 180 : 0))
  }
  return Path.Job(faces: faces)
}

private func verify(
  _ plan: DuplexPlanner, _ device: Path.Device, _ name: String,
  _ expected: [Pair], valid: Bool = true, fixture: Scenario? = nil
) {
  let first = stream(plan.first)
  let second = plan.twoPass ? stream(plan.second) : nil
  var input = Path.Input(
    name: name, device: device, stock: expected.count, first: first, second: second)
  // Compare the indicated reload edge against the original media orientation.
  input.mediaEdge = plan.options.landscape ? .left : .head
  input.reload.edge = plan.options.reloadDirection == .top ? .head : .left
  let result = Path.run(input, tracing: false)
  let difference = inspect(result, expected: expected, readingFlip: .leftRight)
  guard plan.sheets == expected.count, plan.first.count == expected.count,
    plan.second.count == (expected.first?.back == nil ? 0 : expected.count),
    valid == (difference == nil)
  else { fatalError("\(name) sheets=\(plan.sheets) \(String(describing: difference))") }
  if let fixture {
    guard first.faces == fixture.input.first.faces, second?.faces == fixture.input.second?.faces
    else { fatalError("Unexpected pass order \(name)") }
  }
}

// Reference sheets come straight from one-based originals, never from the
// planner's cells, IDs, sheet counts, reverse flag or rotation.
private func originals(_ counts: [Int], copies: Int) -> [Pair] {
  var wanted = [Pair]()
  for copy in 1...copies {
    for (d, n) in counts.enumerated() {
      func page(_ cells: [Int?]) -> Path.Impression {
        .init(document: ["A", "B", "C", "D"][d], copy: copy, cells: cells)
      }
      for number in stride(from: 1, through: n, by: 2) {
        let back = number < n ? page([number + 1]) : page([])
        wanted.append(Pair(page([number]), counts.allSatisfy { $0 <= 1 } ? nil : back))
      }
    }
  }
  return wanted
}

// Decode the actual two-pass files independently of the logical face adapter.
private func checkPDFs() throws {
  let labels = (1...8).map { PhysicalPrinterPDF.Label(document: 1, page: $0) }
  let source = Source(PDFDocument(data: try PhysicalPrinterPDF.generate(labels))!)
  var options = Options(color: 0, duplex: 1)
  options.stock = Paper(
    id: "fixture", width: 8467, height: 11289,
    margins: .init(left: 0, bottom: 0, right: 0, top: 0))
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(
    UUID().uuidString + ".pdf")
  defer { try? FileManager.default.removeItem(at: url) }
  for bottom in [false, true] {
    let plan = DuplexPlanner(
      counts: [8], options: options, copies: 2, reverseFirst: bottom,
      documents: [source.id])
    func read(_ pass: DuplexPlanner.Stream) throws -> Path.Job {
      var written = 0
      try Renderer.write([source], pass, options, to: url) { written = $0 }
      let decoded = try PhysicalPrinterPDF.read(Data(contentsOf: url))
      precondition(decoded.count == 8 && written == 8 && decoded.allSatisfy { $0.document == 1 })
      return Path.Job(
        faces: decoded.enumerated().map { i, label in
          Path.Impression(document: "A", copy: pass.step(at: i).id.copy, cells: [label.page])
        })
    }
    let input = try Path.Input(
      name: "output PDF", device: bottom ? .b : .a, stock: 8,
      first: read(plan.first), second: read(plan.second))
    if let diff = inspect(
      Path.run(input), expected: originals([8], copies: 2), readingFlip: .leftRight)
    {
      fatalError("Actual PDF bottom=\(bottom): \(diff)")
    }
  }
  print("PASS P1 raster-decoded two-copy production PDFs through A and B")
}

@main struct DuplexPlannerCheck {
  static func main() throws {
    try checkPDFs()
    let manual = Options(duplex: 1)
    for fixture in fixtures() {
      var options = manual
      var selected: IndexSet?
      var copies = 1
      let counts: [Int]
      let name = fixture.input.name
      switch name {
      case "odd7": counts = [7]
      case "files3plus4": counts = [3, 4]
      case "selected":
        counts = [18]
        selected = IndexSet([1, 3, 6, 8, 12, 17])
      case "fourUp":
        counts = [10]
        options.up = 4
      case "repeat":
        counts = [3]
        options.up = 4
        options.layout.mode = .repeatPage
      case "booklet5", "booklet8":
        counts = [name == "booklet5" ? 5 : 8]
        options.setMode(.booklet, autoShort: false)
      case "singlePass": counts = [1, 1]
      case "threeCopies":
        counts = [5]
        copies = 3
      default: fatalError("Missing production fixture \(name)")
      }
      let plan = DuplexPlanner(
        counts: counts, options: options, copies: copies, selection: selected)
      verify(plan, fixture.input.device, name, fixture.expected, fixture: fixture)
      let ids = Set(plan.first.indices.map { plan.first.step(at: $0).id })
      precondition(ids.count == fixture.expected.count)
      if plan.twoPass {
        precondition(ids == Set(plan.second.indices.map { plan.second.step(at: $0).id }))
      }
    }
    for (index, device) in [Path.Device.a, .b, .c, .d].enumerated() {
      for config in 0...3 {
        let plan = DuplexPlanner(
          counts: [8], options: manual, reverseFirst: config & 1 == 1,
          rotateSecond: config & 2 == 2)
        verify(
          plan, device, "device \(index) settings \(config)", originals([8], copies: 1),
          valid: index == config)
      }
    }
    for orientation in [ReloadDirection.top, .left, .bookletLeft] {
      var options = manual
      options.landscape = orientation != .top
      if orientation == .bookletLeft { options.setMode(.booklet, autoShort: false) }
      precondition(options.reloadDirection == orientation)
      let reference = fixtures().first { $0.input.name == "booklet8" }!
      let expected = orientation == .bookletLeft ? reference.expected : originals([8], copies: 1)
      for (index, device) in [Path.Device.a, .b, .c, .d].enumerated() {
        let plan = DuplexPlanner(
          counts: [8], options: options, reverseFirst: index & 1 == 1,
          rotateSecond: index & 2 == 2)
        verify(plan, device, "feed \(orientation) device \(index)", expected)
      }
    }
    print("PASS P3 portrait top, landscape left and booklet left across paper paths A–D")
    let expanded = DuplexPlanner(counts: [32], options: manual, copies: 99)
    verify(expanded, .f, "99 sets without driver collation", originals([32], copies: 99))
    precondition(expanded.first.count == 1584 && expanded.second.count == 1584)
    print("PASS P2 model F ignores hardware collation, 99 ordered sets")
    let seven = DuplexPlanner(counts: [7], options: manual)
    verify(seven, .e, "skip white", originals([7], copies: 1), valid: false)
    let onePass = DuplexPlanner(
      counts: [1, 1], options: manual, copies: 2,
      reverseFirst: true, rotateSecond: true)
    verify(onePass, .b, "all backs padding", originals([1, 1], copies: 2))
    precondition(onePass.second.isEmpty && onePass.blanks == 0)
    let sameFile = UUID()
    let duplicate = DuplexPlanner(
      counts: [2, 2], options: manual, documents: [sameFile, sameFile])
    precondition(duplicate.first.step(at: 0).id != duplicate.first.step(at: 1).id)
    verify(duplicate, .a, "same file twice", originals([2, 2], copies: 1))
    let empty = DuplexPlanner(counts: [1, 3], options: manual, selection: [])
    precondition(empty.sheets == 0 && empty.first.isEmpty && empty.second.isEmpty)
    for bad in [IndexSet([1, 4]), IndexSet([6])] {
      precondition(DuplexPlanner(counts: [4], options: manual, selection: bad).faces.isEmpty)
    }
    let selected = DuplexPlanner(
      counts: [3, 4, 1], options: manual,
      selection: IndexSet([1, 2, 7]))
    precondition(selected.layout.pages.map(\.document) == [0, 0, 2])
    precondition(selected.first.map(\.doc) == [2, 0] && selected.first[0].isPadding)
    precondition(selected.second.map(\.pages) == [[0], [1]])
    precondition(selected.first.positions(of: seven.first.step(at: 0).id) == nil)
    let sample = DuplexPlanner(counts: [8, 9], options: manual, copies: 3)
    precondition(sample.sheets == 27 && sample.blanks == 3)
    let auto = DuplexPlanner(
      counts: [3, 1], options: Options(duplex: 3), copies: 4,
      reverseFirst: true, rotateSecond: true)
    precondition(auto.first.map(\.pages) == [[0], [1], [2], [], [0], []] && auto.second.isEmpty)
    precondition(auto.first.positions(of: auto.first.step(at: 3).id) == 2..<4)
    precondition(!auto.first.contains(where: \.rotate))
    print("PASS P1 fixed streams, selections, document boundaries, inverse IDs and A–F controls")

    var seed: UInt64 = 0x070001
    func next(_ limit: UInt64) -> Int {
      seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return Int((seed >> 32) % limit)
    }
    var batches = [[1, 1], [1, 2], [3, 4], [5, 7], [2, 3, 6], [1, 5, 8, 13]]
    for _ in 0..<128 { batches.append((0..<(next(4) + 1)).map { _ in next(23) + 1 }) }
    for counts in batches {
      let copies = next(9) + 1
      let expected = originals(counts, copies: copies)
      for bottom in [false, true] {
        let plan = DuplexPlanner(
          counts: counts, options: manual, copies: copies, reverseFirst: bottom)
        verify(plan, bottom ? .b : .a, "0x070001 \(counts) × \(copies) bottom=\(bottom)", expected)
      }
    }
    print("PASS P1 multi-document batches: \(batches.count * 2) cases, seed 0x070001")
    for bottom in [false, true] {
      let model = bottom ? "B" : "A"
      var passed = 0
      var sheets = 0
      for pages in 1...100 {
        for copies in 1...99 {
          let plan = DuplexPlanner(
            counts: [pages], options: manual, copies: copies,
            reverseFirst: bottom)
          verify(
            plan, bottom ? .b : .a, "\(model) \(pages) × \(copies)",
            originals([pages], copies: copies))
          passed += 1
          sheets += plan.sheets
        }
      }
      precondition(passed == 9900 && sheets == 12_622_500)
      print("PASS P1 \(model): \(passed) cases, \(sheets) physical sheets")
    }
  }
}
