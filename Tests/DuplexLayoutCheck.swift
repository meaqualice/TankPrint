import PDFKit

func codedOriginal(_ document: Int, _ pages: Int) throws -> Source {
  let labels = (1...pages).map { PhysicalPrinterPDF.Label(document: document, page: $0) }
  return Source(PDFDocument(data: try PhysicalPrinterPDF.generate(labels))!)
}

// Read portrait targets from the expected physical slots, independent of the
// planner's face metadata. Blank slots must be completely white.
func readTargets(_ page: CGPDFPage, _ options: Options, turned: Bool = false) throws -> [Int?] {
  try options.slots.map { cell in
    precondition(cell.height > cell.width)
    let scale = max(240 / cell.width, 320 / cell.height)
    var t = CGAffineTransform(translationX: 120, y: 160)
      .scaledBy(x: scale, y: scale).translatedBy(x: -cell.midX, y: -cell.midY)
    if turned {
      t = t.translatedBy(x: 2 * options.area.midX, y: 2 * options.area.midY)
        .scaledBy(x: -1, y: -1)
    }
    return try PhysicalPrinterPDF.decode(page, transform: t).map {
      ($0.document - 1) * 1000 + $0.page
    }
  }
}

private func raster(_ page: CGPDFPage) -> Data {
  let size = page.getBoxRect(.mediaBox).size
  let w = Int(ceil(size.width))
  let h = Int(ceil(size.height))
  let ctx = CGContext(
    data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
  ctx.setFillColor(gray: 1, alpha: 1)
  ctx.fill(CGRect(origin: .zero, size: size))
  ctx.drawPDFPage(page)
  return Data(bytes: ctx.data!, count: w * h)
}

@MainActor func checkDuplexLayouts() async throws {
  let root = try PrintFiles()
  defer { withExtendedLifetime(root) {} }
  let suite = UUID().uuidString
  let defaults = UserDefaults(suiteName: suite)!
  defer { defaults.removePersistentDomain(forName: suite) }
  let studio = Studio(
    recovery: RecoveryStore(folder: root.folder.appendingPathComponent("pending")),
    initialQueue: "Layout", context: WorkspaceContext(defaults: defaults))
  studio.docs = [try codedOriginal(1, 8)]
  studio.installCapabilities(PrinterCapabilities(sides: ["one-sided", "two-sided-short-edge"]))
  studio.pageMode = .ranges
  func compare(_ request: PreviewRequest, _ page: CGPDFPage) async throws {
    let data = try await studio.previewCache.render(request)
    let pdf = CGPDFDocument(CGDataProvider(data: data as CFData)!)!
    precondition(pdf.numberOfPages == 1 && raster(pdf.page(at: 1)!) == raster(page))
  }
  for (booklet, counts) in [(true, [1, 2, 5, 8]), (false, [6, 7])] {
    for n in counts {
      for mode in [1, 4] {
        for compensate in [false, true] {
          var o = Options(color: 0, duplex: mode, up: 6, landscape: true)
          if booklet { o.setMode(.booklet, autoShort: true) }
          o.stock = Paper(
            id: "offset", width: 21000, height: 29700,
            margins: .init(left: 300, bottom: 500, right: 600, top: 1000))
          o.layout.gap = 4
          o.layout.margin = 3
          studio.o = o
          studio.corrections = FeedProfile(rotateSecond: compensate)
          studio.rangeText = n == 1 ? "1" : "1-\(n)"
          let review = studio.reviewSnapshot()
          let plan = studio.plan
          let dual = o.manual && n > (booklet ? 1 : 6)
          precondition(plan.twoPass == dual && review.reloads == (dual ? 1 : 0))
          precondition(o.reloadDirection == (booklet ? .bookletLeft : .left))
          try Renderer.write(studio.docs, plan.faces, o, to: root.front)
          let exported = CGPDFDocument(root.front as CFURL)!
          var reading = [[Int?]]()
          for i in plan.faces.indices {
            studio.index = i
            let page = exported.page(at: i + 1)!
            try await compare(studio.previewRequests()[0], page)
            reading.append(try readTargets(page, o))
          }
          if booklet {
            precondition(abs(o.slots[0].maxX + o.slots[1].minX - o.size.width) < 0.01)
            // Open the folded stack: first half outside-in, second inside-out.
            var folded = [Int?]()
            let sheets = stride(from: 0, to: reading.count, by: 2)
            for i in sheets { folded += [reading[i][1], reading[i + 1][0]] }
            for i in sheets.reversed() { folded += [reading[i + 1][1], reading[i][0]] }
            precondition(
              folded == (1...n).map { Optional($0) }
                + [Int?](repeating: nil, count: folded.count - n))
          } else {
            precondition(reading.flatMap { $0 }.compactMap { $0 } == Array(1...n))
          }
          for second in [false, true] {
            let pass = second ? plan.second : plan.first
            guard !pass.isEmpty else { continue }
            try Renderer.write(studio.docs, pass, o, to: root.back)
            let actual = CGPDFDocument(root.back as CFURL)!
            precondition(actual.numberOfPages == review.positions(second: second))
            for i in pass.indices {
              let page = actual.page(at: i + 1)!
              let request = review.position(i, second: second)!.preview
              try await compare(request, page)
              let labels = try readTargets(page, o, turned: second && compensate)
              let index = dual ? 2 * (pass.count - 1 - i) + (second ? 0 : 1) : i
              let expected =
                index < reading.count ? reading[index] : [Int?](repeating: nil, count: o.up)
              precondition(labels == expected)
            }
          }
        }
      }
    }
  }
  print(
    "PASS P6 booklet 1/2/5/8, landscape 6-up 6/7: folded labels, corners, arrows, reading/export and pass pixels"
  )
}
