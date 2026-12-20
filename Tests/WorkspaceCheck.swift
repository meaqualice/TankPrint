import PDFKit

// Distinct shades make it possible to identify every original page after imposition.
private func mixedOriginals() throws -> Source {
  var box = CGRect(x: 0, y: 0, width: 180, height: 260)
  let data = NSMutableData()
  let out = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
  for page in 0..<27 {
    out.beginPDFPage(nil)
    out.setFillColor(gray: CGFloat(page + 1) / 32, alpha: 1)
    out.fill(box)
    out.endPDFPage()
  }
  out.closePDF()
  let pdf = PDFDocument(data: data as Data)!
  for i in stride(from: 1, to: 27, by: 2) { pdf.page(at: i)!.rotation = 90 }
  return Source(pdf)
}

private func checkCells(_ data: Data, _ faces: [Face], _ o: Options) {
  let pdf = CGPDFDocument(CGDataProvider(data: data as CFData)!)!
  precondition(pdf.numberOfPages == faces.count)
  for (i, face) in faces.enumerated() {
    let bitmap = CGContext(
      data: nil, width: 900, height: 900, bitsPerComponent: 8, bytesPerRow: 900,
      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
    bitmap.drawPDFPage(pdf.page(at: i + 1)!)
    for (n, r) in o.slots.enumerated() {
      let sample = bitmap.data!.assumingMemoryBound(to: UInt8.self)[
        (899 - Int(r.midY)) * 900 + Int(r.midX)]
      let p = n < face.cells.count ? face.cells[n] : nil
      let expected = p.map { ($0 + 1) * 255 / 32 } ?? 255
      precondition(abs(Int(sample) - expected) < 4, "Wrong cell \(n) on side \(i)")
    }
  }
}

@MainActor func checkWorkspace() async throws {
  let temp = try PrintFiles()
  defer { withExtendedLifetime(temp) {} }
  let src = try mixedOriginals()
  for n in Options.per {
    for landscape in [false, true] {
      for column in [false, true] {
        var o = Options(color: 0, up: n, landscape: landscape)
        o.layout = Layout(columnFirst: column, border: true, gap: 3, margin: 5)
        let plan = DuplexPlanner(counts: [26], options: o)
        let slots = o.slots
        let gap = 3.0 * 72 / 25.4
        precondition(slots.count == n && o.fitsGrid && plan.faces.last!.pages.count == 25 % n + 1)
        precondition(abs(slots[0].minX - o.area.minX - 5 * 72 / 25.4) < 0.01)
        if n == 1 {
          precondition(o.grid.columns == 1 && o.grid.rows == 1)
        } else if column && o.grid.rows > 1 || o.grid.columns == 1 {
          precondition(abs(slots[0].minY - slots[1].maxY - gap) < 0.01)
        } else {
          precondition(abs(slots[1].minX - slots[0].maxX - gap) < 0.01)
        }
        for i in slots.indices {
          precondition(o.area.contains(slots[i]))
          for j in 0..<i { precondition(!slots[i].intersects(slots[j])) }
        }
        checkCells(try Renderer.pdf([src], plan.faces, o, preview: true), plan.faces, o)
        try Renderer.write([src], plan.faces, o, to: temp.front)
        checkCells(try Data(contentsOf: temp.front), plan.faces, o)
        try Renderer.write([src], plan.first, o, to: temp.back)
        checkCells(try Data(contentsOf: temp.back), plan.faces, o)
        var changed = o
        changed.layout.border = false
        precondition(PreviewRequest(src, [0], changed) != PreviewRequest(src, [0], o))
      }
    }
  }
  print("PASS 1/2/4/6/8/9/12/16/25 合一、混合方向、末面、行列优先、间距与边距，预览/导出/打印逐格一致")
  var repeatOptions = Options(color: 0, up: 6)
  repeatOptions.setMode(.repeatPage, autoShort: false)
  let repeatPlan = DuplexPlanner(counts: [27], options: repeatOptions, selection: IndexSet([0, 9]))
  precondition(
    repeatPlan.faces.map(\.pages) == [[Int](repeating: 0, count: 6), [Int](repeating: 9, count: 6)])
  checkCells(
    try Renderer.pdf([src], repeatPlan.faces, repeatOptions), repeatPlan.faces, repeatOptions)
  repeatOptions.stock = Paper.legacy[3]
  repeatOptions.layout.margin = 50
  precondition(!repeatOptions.fitsGrid)
  do {
    _ = try Renderer.pdf([src], repeatPlan.faces, repeatOptions)
    fatalError()
  } catch is Problem {}
  var book = Options(color: 0, duplex: 3)
  book.setMode(.booklet, autoShort: true)
  precondition(book.valid && book.landscape && book.duplex == 4 && book.up == 2)
  var asymmetric = book
  asymmetric.stock = Paper(
    id: "offset", width: 21000, height: 29700,
    margins: .init(left: 300, bottom: 500, right: 600, top: 1000))
  precondition(
    abs(asymmetric.slots[0].maxX + asymmetric.slots[1].minX - asymmetric.size.width) < 0.01)
  let auto = DuplexPlanner(counts: [5, 3], options: book, copies: 2)
  let expected: [[Int?]] = [[nil, 0], [1, nil], [nil, 2], [3, 4], [nil, 0], [1, 2]]
  precondition(auto.sheets == 6 && auto.first.map(\.cells) == expected && auto.second.isEmpty)
  let pages = DuplexPlanner(counts: [9], options: book, selection: IndexSet([1, 3, 5, 7]))
  precondition(pages.faces.map(\.pages) == [[7, 1], [3, 5]])
  checkCells(try Renderer.pdf([src], Array(pages.first), book), Array(pages.first), book)
  let file = DuplexPlanner(counts: [5], options: book)
  checkCells(try Renderer.pdf([src], file.faces, book), file.faces, book)
  let manual = PrinterCapabilities().adjusted(book)
  precondition(manual.duplex == 1 && manual.valid)
  let sheets = DuplexPlanner(counts: [8], options: manual)
  precondition(
    sheets.first.map(\.pages) == [[3, 4], [1, 6]]
      && sheets.second.map(\.pages) == [[5, 2], [7, 0]])
  precondition(!sheets.second.contains(where: \.rotate))
  for n in 1...27 {
    let plan = DuplexPlanner(counts: [n], options: book)
    precondition(
      plan.sheets == (n + 3) / 4 && plan.first.flatMap(\.pages).sorted() == Array(0..<n))
  }
  print("PASS 同页重复、边距越界保护、小册子逐文件补白及选页、手动与自动短边装订")
  let defaults = UserDefaults.standard
  let old = defaults.data(forKey: "presets")
  let oldName = defaults.string(forKey: "defaultName")
  defer {
    defaults.set(old, forKey: "presets")
    defaults.set(oldName, forKey: "defaultName")
  }
  let pair = Workspace(recovery: RecoveryStore(folder: temp.folder.appendingPathComponent("Main")))
  let s = pair.main
  s.docs = [src, try TestCharts.make(calibration: true)]
  s.o = Options(color: 0, up: 6)
  s.selectPage(8)
  precondition(s.index == 1)
  s.selectPage(26, command: true)
  precondition(s.chosen == IndexSet([8, 26]))
  s.selectPage(29, shift: true)
  precondition(s.chosen == IndexSet(integersIn: 26...29))
  s.selectPage(27, exclude: true)
  precondition(s.chosen == IndexSet([26, 28, 29]) && s.focus?.doc == 1)
  s.rangeText = "4-7,30"
  precondition(s.includedPages == IndexSet([3, 4, 5, 6, 29]))
  s.jump(to: 29)
  precondition(s.focusedPages == IndexSet(integer: 29))
  s.pageMode = .single
  s.index = 10
  s.changeMode(.repeatPage)
  precondition(s.previewRequests().first?.key.pages == s.plan.faces.first?.pages)
  s.changeMode(.booklet)
  precondition(s.chosen == IndexSet(integer: 10) && s.plan.faces[0].cells == [nil, 10])
  s.index = 1
  s.editQueue { $0.reverse() }
  precondition(s.chosen == IndexSet(integer: 14))
  s.o = Options(color: 0)
  s.pageMode = .all
  precondition(!s.handlePreviewKey(124, modifiers: [], editing: true))
  precondition(!s.handlePreviewKey(49, modifiers: [], editing: true))
  precondition(s.handlePreviewKey(124, modifiers: [], editing: false) && s.index == 1)
  precondition(s.handlePreviewKey(49, modifiers: [], editing: false) && s.showLargePreview)
  s.showLargePreview = false
  s.magnify(99)
  precondition(s.zoom == 3)
  s.magnify(0)
  precondition(s.zoom == 1)
  print("PASS 跨文件跳转、⌘ 多选、Shift 连选、排除、范围同步、翻页与输入焦点保护")
  let oldJSON =
    #"[{"name":"Legacy Grid","settings":{"paper":0,"medium":0,"color":1,"quality":1,"duplex":0,"up":8,"landscape":false,"fit":0,"resolution":0,"optimize":0,"intent":0}}]"#
  s.presets = Preset.standard
  try s.importPresets(Data(oldJSON.utf8))
  try s.importPresets(Data(oldJSON.utf8))
  precondition(
    s.presets.count == Preset.standard.count + 1 && s.presets.last!.settings.layout == Layout())
  s.defaultName = "Legacy Grid"
  var item = Preset(name: "Book", settings: manual, icon: "book", queue: s.queue)
  try s.storePreset(item, replacing: "Legacy Grid")
  precondition(
    s.defaultName == "Book" && item.symbol == "book" && !item.available(on: "other-queue"))
  s.duplicatePreset(item)
  s.movePreset(item.name, to: s.presets.first!.name)
  precondition(s.presets.first?.name == item.name && s.presets.count == Preset.standard.count + 2)
  s.usePreset(item)
  precondition(s.recentPresets.first?.name == item.name && s.o.booklet)
  item = try JSONDecoder().decode(Preset.self, from: JSONEncoder().encode(item))
  precondition(item.settings.booklet && item.queue == s.queue && pair.quick.presets == s.presets)
  print("PASS 旧 JSON、重复导入、改名和更新参数、复制、图标、排序、按队列过滤及最近使用")
  s.copies = 4
  pair.openQuick()
  let q = pair.quick
  precondition(q.docs.count == 2 && q.copies == 4 && q.recovery.folder != s.recovery.folder)
  q.copies = 7
  q.o = Options(up: 9)
  q.editQueue { $0.removeFirst() }
  precondition(s.o.booklet && s.copies == 4 && s.docs.count == 2 && q.docs.count == 1)
  q.thumbnails = true
  q.boundary = true
  q.busy = true
  q.enqueueExternal([temp.front])
  q.enqueueExternal([temp.back])
  precondition(q.pendingImports.count == 2 && q.docs.first?.id == src.id)
  q.busy = false
  q.processImports()
  try await idle(q)
  precondition(q.docs.first?.name == "back.pdf" && q.hasDraft)
  q.thumbnails = false
  q.boundary = false
  q.leaveQuick()
  precondition(q.docs.first?.name == "front.pdf")
  q.leaveQuick()
  precondition(
    q.docs.first?.id == src.id && q.copies == 7 && q.o.up == 9 && s.o.booklet && q.thumbnails
      && q.boundary)
  print("PASS 主窗口和快速打印独立编辑、独立恢复路径、繁忙期间连续外部打开与逐层返回")
}
