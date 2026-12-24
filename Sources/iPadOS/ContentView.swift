import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
  @ObservedObject var model: iPadModel
  @Environment(\.scenePhase) private var scenePhase

  var body: some View {
    TabView(selection: $model.activeTab) {
      StudioView(model: model, document: model.document)
        .tabItem {
          Label(ui("文档与拼版", "Queue & Layout"), systemImage: "doc.on.doc")
        }
        .tag(iPadModel.Tab.studio)

      TasksAndRecoveryView(model: model)
        .tabItem {
          Label(ui("任务与恢复", "Tasks & Recovery"), systemImage: "printer.filled.and.paper")
        }
        .badge(model.hasActiveRecovery ? "!" : nil)
        .tag(iPadModel.Tab.jobs)

      PresetsView(model: model)
        .tabItem {
          Label(tr("Presets"), systemImage: "slider.horizontal.3")
        }
        .tag(iPadModel.Tab.presets)

      SettingsView(model: model)
        .tabItem {
          Label(ui("设置", "Settings"), systemImage: "gearshape")
        }
        .tag(iPadModel.Tab.settings)
    }
    .safeAreaInset(edge: .bottom) {
      if let id = model.jobs.preparationID {
        HStack {
          ProgressView()
          Text(ui("正在准备打印内容…", "Preparing print data…"))
          Spacer()
          Button(ui("取消准备", "Cancel preparation")) { model.jobs.cancelPreparation(id) }
        }.padding(10).background(.bar)
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: UIScene.didDisconnectNotification)) { event in
      // This app declares a single application scene. Ignore other scene roles
      // and normal background transitions (including the system print panel).
      if (event.object as? UIWindowScene)?.session.role == .windowApplication { model.windowDidClose() }
    }
    .onChange(of: scenePhase) { _, phase in
      if phase == .active {
        model.handleSceneActive()
      }
    }
    .fileImporter(
      isPresented: $model.showImporter,
      allowedContentTypes: DocumentImporter.supportedPickerTypes,
      allowsMultipleSelection: true
    ) { result in
      switch result {
      case .success(let urls):
        model.importFiles(urls)
      case .failure(let error):
        model.errorMessage = error.localizedDescription
      }
    }
    .fileExporter(
      isPresented: $model.showExporter,
      document: model.exportedPDF,
      contentType: .pdf,
      defaultFilename: model.exportFilename
    ) { result in
      model.finishPDFExport(result)
    }
    .fileExporter(
      isPresented: $model.showPresetExporter,
      document: model.presetExportDoc,
      contentType: .json,
      defaultFilename: "TankPrint-Presets.json"
    ) { result in
      if case .failure(let error) = result, (error as? CocoaError)?.code != .userCancelled {
        model.errorMessage = error.localizedDescription
      }
    }
    .fileImporter(
      isPresented: $model.showPresetImporter,
      allowedContentTypes: [.json],
      allowsMultipleSelection: false
    ) { result in
      if case .success(let urls) = result, let url = urls.first {
        model.importPresets(from: url)
      }
    }
    .alert(
      ui("请先导出为 PDF", "Export as PDF First"),
      isPresented: $model.showWordGuide
    ) {
      Button(ui("知道了", "OK"), role: .cancel) {}
    } message: {
      let names = model.wordGuideFiles.joined(separator: "\n")
      Text(
        ui(
          "iPadOS 版暂不支持直接转换 Word 文档：\n\(names)\n\n请在 Word、Pages 或 WPS 中将其导出为 PDF 后，再导入 TankPrint。",
          "Direct DOCX conversion is not supported on iPadOS:\n\(names)\n\nExport these files as PDF in Word, Pages, or WPS, then import the PDF into TankPrint."
        ))
    }
    .alert(
      ui("部分文件导入失败", "Some Files Could Not Be Imported"),
      isPresented: $model.showImportFailure
    ) {
      Button(ui("好", "OK"), role: .cancel) {}
    } message: {
      Text(model.importFailureMessage ?? "")
    }
    .alert(
      ui("操作失败", "Error"),
      isPresented: Binding(
        get: { model.errorMessage != nil },
        set: { if !$0 { model.errorMessage = nil } }
      )
    ) {
      Button(ui("好", "OK"), role: .cancel) {}
    } message: {
      Text(model.errorMessage ?? "")
    }
    .sheet(isPresented: $model.showLargePreview) {
      LargePreviewSheet(model: model, document: model.document)
    }
    .sheet(isPresented: $model.showPrintReview, onDismiss: {
      model.runPendingReviewAction()
    }) {
      if let snapshot = model.reviewSnapshot {
        PrintReviewSheet(model: model, snapshot: snapshot)
      }
    }
    .sheet(isPresented: $model.showReloadGuide) {
      if let task = model.jobs.back?.taskID {
        iPadReloadGuideSheet(model: model, task: task)
      }
    }
    .sheet(isPresented: $model.showContinuationGuide) {
      if let task = model.jobs.back?.taskID {
        iPadContinuationSheet(model: model, task: task)
      }
    }
  }
}

struct StudioView: View {
  @ObservedObject var model: iPadModel
  @ObservedObject var document: DocumentSession

  @State private var showingCompactPreview = false
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @StateObject private var previewLoad = LargePreviewLoad()
  @State private var previewAttempt = 0
  @State private var previewPaused = false
  @State private var zoomReset = 0
  @State private var showJump = false
  @State private var showImposedThumbnails = false
  @State private var showClearConfirm = false

  var body: some View {
    GeometryReader { geometry in
      // An iPad can be landscape while its window is narrower than a phone.
      // Fit the actual window, not its device orientation or screen size.
      if geometry.size.width >= 760 && !dynamicTypeSize.isAccessibilitySize {
        HStack(spacing: 0) {
          NavigationStack { setupPane }
            .frame(width: min(405, max(320, geometry.size.width * 0.38)))
          Divider()
          NavigationStack { previewPane }
        }
      } else {
        VStack(spacing: 0) {
          if showingCompactPreview {
            NavigationStack { previewPane }
          } else {
            NavigationStack { setupPane }
          }
          // Compact navigation takes its own layout space at the bottom of the
          // window, inside the TabView's safe content area. It cannot overlap
          // the floating window's native leading controls or the preview.
          Divider()
          HStack {
            compactButton(ui("设置与文档", "Setup & Documents"), preview: false)
            compactButton(ui("预览", "Preview"), preview: true)
          }
          .padding(8)
          .background(.bar)
        }
      }
    }
    .sheet(isPresented: $showJump) { PreviewJumpSheet(document: document) }
  }

  private func compactButton(_ title: String, preview: Bool) -> some View {
    Button {
      showingCompactPreview = preview
    } label: {
      Text(title).frame(maxWidth: .infinity).multilineTextAlignment(.center)
    }
    .buttonStyle(.bordered)
    .tint(showingCompactPreview == preview ? Color.accentColor : Color.secondary)
    .accessibilityAddTraits(showingCompactPreview == preview ? .isSelected : [])
    .accessibilityIdentifier(preview ? "studio.compact.preview" : "studio.compact.setup")
  }

  private var setupPane: some View {
      List {
        printerSection
        queueSection
        pageSelectionSection
        layoutSection
        outputSection
        summarySection
      }
      .listStyle(.insetGrouped)
      .navigationTitle("TankPrint")
      .toolbar {
        ToolbarItemGroup(placement: .topBarLeading) {
          Button {
            model.showImporter = true
          } label: {
            Label(ui("导入", "Import"), systemImage: "plus")
          }
          if !document.docs.isEmpty {
            EditButton()
          }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
          Menu {
            Button {
              model.loadTestChart(calibration: true)
            } label: {
              Label(ui("四页方向样稿", "4-Page Orientation Chart"), systemImage: "arrow.up.and.down.and.arrow.left.and.right")
            }
            Button {
              model.loadTestChart(calibration: false)
            } label: {
              Label(ui("灰阶测试样稿", "Grayscale Test Chart"), systemImage: "circle.lefthalf.filled")
            }
            if !document.docs.isEmpty {
              Divider()
              Button(role: .destructive) {
                showClearConfirm = true
              } label: {
                Label(ui("清空队列", "Clear Queue"), systemImage: "trash")
              }
            }
          } label: {
            Image(systemName: "ellipsis.circle")
          }
        }
      }
      .confirmationDialog(
        ui("清空全部已导入文档？", "Clear all imported documents?"),
        isPresented: $showClearConfirm,
        titleVisibility: .visible
      ) {
        Button(ui("清空队列", "Clear Queue"), role: .destructive) {
          model.clearDocuments()
        }
        Button(ui("取消", "Cancel"), role: .cancel) {}
      }
  }

  private var previewPane: some View {
      previewDetail
        .navigationTitle(ui("预览", "Preview"))
        .navigationBarTitleDisplayMode(.inline)
        .onDrop(of: DocumentImporter.dropTypes, isTargeted: $model.isDropTargeted) { providers in
          model.handleDrop(providers: providers)
        }
        .overlay {
          if model.isDropTargeted {
            RoundedRectangle(cornerRadius: 16)
              .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8, 6]))
              .background(Color.accentColor.opacity(0.08).clipShape(RoundedRectangle(cornerRadius: 16)))
              .padding(12)
              .allowsHitTesting(false)
          }
        }
  }

  private var printerSection: some View {
    Section(ui("AirPrint 打印机", "AirPrint Printer")) {
      if let printer = model.device.printer {
        Label(printer.title, systemImage: "printer.fill")
          .foregroundStyle(model.device.deviceState == .ready ? Color.accentColor : .secondary)
      }
      Text(model.printerStatus)
        .font(.subheadline)
        .accessibilityIdentifier("printer.status")
      if model.device.printer != nil {
        Text(model.airPrint.savedPrinter?.supportsDuplex == true
          ? ui("支持自动双面", "Auto duplex supported") : ui("仅手动双面", "Manual duplex only"))
          .font(.caption).foregroundStyle(.secondary)
      }
      if let guidance = model.printerGuidance {
        Text(guidance).font(.footnote).foregroundStyle(.secondary)
          .accessibilityIdentifier("printer.issue")
      }
      if model.pickingPrinter || model.device.refreshing {
        HStack(spacing: 8) {
          ProgressView().controlSize(.small)
          Text(ui("正在连接打印机…", "Connecting to printer…")).font(.caption)
        }
      }
      Button {
        model.pickPrinter()
      } label: {
        Label(model.device.printer == nil ? ui("选择打印机", "Select Printer") : ui("更换打印机", "Change Printer"), systemImage: "wifi")
      }
      .buttonStyle(.bordered)
      .disabled(model.busy || model.pickingPrinter)
      .accessibilityIdentifier("printer.pick")
      if model.device.printer != nil {
        Button {
          model.refreshPrinter()
        } label: {
          Label(ui("重试连接", "Reconnect"), systemImage: "arrow.clockwise")
        }
        .buttonStyle(.bordered)
        .disabled(model.device.refreshing || model.pickingPrinter || model.busy)
        .accessibilityIdentifier("printer.retry")
      }
    }
  }

  private var queueSection: some View {
    Section(ui("文档队列 (\(document.docs.count))", "Documents (\(document.docs.count))")) {
      if document.docs.isEmpty {
        Button {
          model.showImporter = true
        } label: {
          Label(ui("从“文件”导入 PDF 或图片", "Import PDF or Images from Files"), systemImage: "doc.badge.plus")
        }
      } else {
        ForEach(Array(document.docs.enumerated()), id: \.element.id) { idx, doc in
          HStack {
            Image(systemName: "doc.fill")
              .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 2) {
              Text(doc.name).lineLimit(1)
              Text(ui("\(doc.pageCount) 页", "\(doc.pageCount) page(s)"))
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            Text("#\(idx + 1)")
              .font(.caption.monospacedDigit())
              .foregroundStyle(.tertiary)
          }
        }
        .onMove(perform: model.moveSources)
        .onDelete(perform: model.removeSources)
      }
    }
  }

  private var pageSelectionSection: some View {
    Section(ui("页码选择", "Pages")) {
      Picker(ui("范围", "Range"), selection: $document.pageMode) {
        Text(ui("全部", "All")).tag(PageMode.all)
        if !document.o.booklet { Text(ui("单页", "Single")).tag(PageMode.single) }
        Text(ui("页码范围", "Ranges")).tag(PageMode.ranges)
      }
      .pickerStyle(.segmented)

      if document.pageMode == .ranges {
        TextField(ui("例如：1-3, 5, 8-10", "e.g. 1-3, 5, 8-10"), text: $document.rangeText)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .keyboardType(.numbersAndPunctuation)
        if let err = document.rangeError {
          Text(err)
            .font(.caption)
            .foregroundStyle(.red)
        }
      }
    }
  }

  private var layoutSection: some View {
    Section(ui("纸张与拼版", "Paper & Layout")) {
      Picker(ui("纸张", "Paper"), selection: paperBinding) {
        ForEach(model.paperChoices) { paper in
          Text(paper.label).tag(paper)
        }
      }

      Picker(ui("方向", "Orientation"), selection: $document.o.landscape) {
        Text(ui("纵向", "Portrait")).tag(false)
        Text(ui("横向", "Landscape")).tag(true)
      }
      .pickerStyle(.segmented)
      .disabled(document.o.booklet)

      Picker(
        ui("排布模式", "Mode"),
        selection: Binding(
          get: { document.o.layout.mode },
          set: { model.changeMode($0) }
        )
      ) {
        Text(ui("拼版", "Grid")).tag(Layout.Mode.grid)
        Text(ui("同页重复", "Repeat")).tag(Layout.Mode.repeatPage)
        Text(ui("小册子", "Booklet")).tag(Layout.Mode.booklet)
      }
      .pickerStyle(.segmented)

      if !document.o.booklet {
        Picker(ui("每面页数", "Pages per Side"), selection: $document.o.up) {
          ForEach(Options.per.filter { document.o.layout.mode != .repeatPage || $0 > 1 }, id: \.self) { count in
            Text("\(count)").tag(count)
          }
        }
      }

      if !document.o.booklet && document.o.layout.mode == .grid && document.o.up > 1 {
        Toggle(ui("列优先排列", "Column-first Order"), isOn: $document.o.layout.columnFirst)
      }

      Picker(ui("缩放", "Scaling"), selection: $document.o.fit) {
        Text(ui("适应格子", "Fit")).tag(0)
        Text(ui("实际大小", "Actual Size")).tag(1)
        Text(ui("填充裁切", "Fill & Crop")).tag(2)
      }
      .disabled(document.o.booklet)

      Stepper(
        ui("额外边距：\(document.o.layout.margin) mm", "Extra Margin: \(document.o.layout.margin) mm"),
        value: $document.o.layout.margin,
        in: 0...50
      )

      Stepper(
        ui("格间距：\(document.o.layout.gap ?? 0) mm", "Grid Gap: \(document.o.layout.gap ?? 0) mm"),
        value: Binding(
          get: { document.o.layout.gap ?? 0 },
          set: { document.o.layout.gap = $0 == 0 ? nil : $0 }
        ),
        in: 0...30
      )

      Toggle(ui("矢量边框", "Draw Cell Borders"), isOn: $document.o.layout.border)
      Toggle(ui("预览打印边界线", "Show Printable Area"), isOn: $document.boundary)

      if !document.o.fitsGrid {
        Text(tr("Reduce spacing or margins to fit this paper."))
          .font(.caption)
          .foregroundStyle(.red)
      }
    }
  }

  private var outputSection: some View {
    Section(ui("颜色与导出选项", "Color & Export")) {
      Picker(ui("颜色模式", "Color"), selection: $document.o.color) {
        Text(tr("Color output")).tag(0)
        Text(tr("Monochrome")).tag(1)
        Text(tr("Black and white (binary)")).tag(2)
      }
      .accessibilityIdentifier("studio.color")

      if [1, 2].contains(document.o.color) {
        Picker(ui("渲染分辨率", "Raster DPI"), selection: $document.o.quality) {
          Text(ui("300 dpi（推荐）", "300 dpi (Recommended)")).tag(1)
          Text(ui("600 dpi（高内存）", "600 dpi (High Memory)")).tag(2)
        }
        if document.o.quality == 2 {
          Text(
            ui(
              "600 dpi 会显著增加渲染时间与内存占用，大批量或高像素 HEIC 请优先使用 300 dpi。",
              "600 dpi increases render time and peak memory. Prefer 300 dpi for large batches or high-resolution HEIC photos."
            )
          )
          .font(.caption)
          .foregroundStyle(.orange)
        }
      }

      Picker(ui("双面模式", "Duplex"), selection: $document.o.duplex) {
        ForEach(model.device.capabilities.duplexChoices.filter { !document.o.booklet || [1, 4].contains($0) }, id: \.self) { choice in
          Text(Options.duplex[choice]).tag(choice)
        }
      }
      .disabled(document.o.booklet && !model.device.capabilities.duplexChoices.contains(4))

      if document.o.manual && !model.device.queue.isEmpty {
        Toggle(ui("反转第一趟", "Reverse first pass"), isOn: $model.corrections.reverseFirst)
        Toggle(ui("第二趟旋转 180°", "Rotate second pass 180°"), isOn: $model.corrections.rotateSecond)
        Toggle(
          ui("抵消 AirPrint 自动倒序（面朝上出纸）", "Compensate AirPrint face-up reverse"),
          isOn: $model.compensateAirPrintReverse
        )
        Text(
          ui(
            "面朝上出纸的喷墨机（如 HP/Canon/Epson）请保持开启；若面朝下出纸导致正反顺序倒置，请关闭此项。",
            "Keep ON for face-up inkjets (HP/Canon/Epson). Turn OFF for face-down laser printers if sheet order is reversed."
          )
        )
        .font(.caption2)
        .foregroundStyle(.secondary)
        Picker(ui("补白策略", "Blank padding"), selection: $model.padding) {
          Text(BlankPolicy.blank.label).tag(BlankPolicy.blank)
          Text(BlankPolicy.mark.label).tag(BlankPolicy.mark)
        }
        Button(ui("重置此打印机双面偏好", "Reset duplex preferences for this printer")) {
          model.resetDuplexPreferences()
        }
        .font(.caption)
      }

      Stepper(
        ui("份数：\(document.copies)", "Copies: \(document.copies)"),
        value: $document.copies,
        in: 1...99
      )
    }
  }

  private var summarySection: some View {
    Section {
      Text(document.summary)
        .font(.footnote)
        .foregroundStyle(.secondary)
      if document.plan.blanks > 0 {
        Text(ui("含补白背面：\(document.plan.blanks) 面", "Includes \(document.plan.blanks) blank back side(s)"))
          .font(.caption)
          .foregroundStyle(.secondary)
      }

      if model.hasActiveRecovery {
        Button {
          model.activeTab = .jobs
        } label: {
          Label(
            ui("存在进行中的双面恢复任务，点此查看", "Active duplex recovery — tap to manage"),
            systemImage: "exclamationmark.triangle.fill"
          )
          .font(.footnote)
          .foregroundStyle(.orange)
        }
      }

      Button {
        model.openPrintReview()
      } label: {
        HStack {
          Spacer()
          if model.busy {
            ProgressView().padding(.trailing, 6)
          }
          Label(ui("打印…", "Print…"), systemImage: "printer.fill")
            .fontWeight(.semibold)
          Spacer()
        }
      }
      .disabled(!model.canReviewPrint)
      .accessibilityIdentifier("studio.print")
      .buttonStyle(.borderedProminent)
      .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 4, trailing: 12))

      Button {
        model.preparePDFExport()
      } label: {
        HStack {
          Spacer()
          Label(ui("导出 PDF", "Export PDF"), systemImage: "square.and.arrow.up")
          Spacer()
        }
      }
      .disabled(!document.canPrint || model.busy)
      .accessibilityIdentifier("studio.export")
      .buttonStyle(.bordered)
      .listRowInsets(EdgeInsets(top: 4, leading: 12, bottom: 8, trailing: 12))

      if !model.displayNote.isEmpty {
        Text(model.displayNote)
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      if !model.errorText.isEmpty {
        Text(model.errorText)
          .font(.caption)
          .foregroundStyle(.red)
      }
    }
  }

  private var paperBinding: Binding<Paper> {
    Binding(
      get: { document.o.selectedPaper },
      set: { newPaper in
        document.o.stock = newPaper
        document.o.paper = 0
      }
    )
  }

  private var previewDetail: some View {
    Group {
      if document.docs.isEmpty {
        ContentUnavailableView {
          Label(ui("拖入 PDF 或图片开始拼版", "Drop PDF or Images to Begin"), systemImage: "doc.richtext")
        } description: {
          Text(
            ui(
              "支持 PDF、JPEG、PNG、HEIC、TIFF。\n如需打印 DOCX，请先在 Word、Pages 或 WPS 中导出 PDF。",
              "Supports PDF, JPEG, PNG, HEIC, TIFF.\nFor DOCX files, export as PDF from Word, Pages, or WPS first."
            ))
        } actions: {
          Button {
            model.showImporter = true
          } label: {
            Label(ui("从“文件”导入", "Import from Files"), systemImage: "plus")
          }
          .buttonStyle(.borderedProminent)

          Button {
            model.loadTestChart(calibration: true)
          } label: {
            Label(ui("加载四页方向样稿", "Load 4-Page Test Chart"), systemImage: "doc.text.magnifyingglass")
          }
          .buttonStyle(.bordered)
        }
      } else {
        VStack(spacing: 0) {
          previewToolbar
          Divider()
          let request = document.previewRequests().first
          VStack(spacing: 0) {
            if let data = previewLoad.data(for: request?.key) {
              previewReadyStatus(document: document, identifier: "preview.status")
              PDFPreviewView(data: data, showBoundary: document.boundary, area: document.o.area,
                sheetSize: document.o.size, zoom: document.zoom, identifier: "preview.canvas", reset: zoomReset)
            } else {
              previewPlaceholder(request: request, error: previewLoad.error(for: request?.key),
                paused: previewPaused, prefix: "preview", retry: { previewPaused = false; previewAttempt += 1 },
                cancel: { previewPaused = true; previewLoad.clear() })
            }
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .onKeyPress(.leftArrow) {
            document.turn(-1)
            return .handled
          }
          .onKeyPress(.rightArrow) {
            document.turn(1)
            return .handled
          }
          .onKeyPress(.space) {
            model.showLargePreview = true
            return .handled
          }

          if document.thumbnails {
            Divider()
            thumbnailStrip
          }
        }
        .task(id: PreviewRenderToken(key: document.previewRequests().first?.key, attempt: previewAttempt, paused: previewPaused)) {
          guard !previewPaused else { return }
          await previewLoad.load(document.previewRequests().first, current: { document.previewRequests().first?.key },
            render: { try await document.previewCache.render($0) })
        }
        .onDisappear { previewLoad.clear() }
      }
    }
  }

  private var previewToolbar: some View {
    ViewThatFits(in: .horizontal) {
      HStack { pagingButtons; Spacer(minLength: 8); zoomButtons; previewActions }.fixedSize(horizontal: true, vertical: false)
      VStack(spacing: 3) {
        pagingButtons
        HStack { zoomButtons; previewActions }.fixedSize(horizontal: true, vertical: false)
      }.fixedSize(horizontal: true, vertical: false)
      VStack(spacing: 2) {
        pagingButtons
        zoomButtons
        previewActions
      }
    }
    .buttonStyle(.borderless)
    .frame(maxWidth: .infinity)
    .padding(.horizontal, 8)
    .padding(.vertical, 4)
    .background(Color(uiColor: .systemBackground))
  }

  private var pagingButtons: some View {
    HStack(spacing: 4) {
      Button { document.turn(-1) } label: {
        Image(systemName: "chevron.left").frame(minWidth: 44, minHeight: 44)
      }
      .accessibilityLabel(ui("上一面", "Previous Side")).accessibilityIdentifier("preview.previous")
      .disabled(document.index <= 0)
      Button { showJump = true } label: {
        Text("\(document.index + 1) / \(document.faces.count)")
          .font(.subheadline.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.75)
      }
      .accessibilityLabel(ui("跳至指定面", "Go to Side")).accessibilityIdentifier("preview.jump")
      .disabled(document.faces.isEmpty)
      if document.o.duplex != 0 && !document.faces.isEmpty {
        Text(document.isBack ? ui("背面", "Back") : ui("正面", "Front"))
          .font(.caption.weight(.medium)).padding(.horizontal, 5)
      }
      Button { document.turn(1) } label: {
        Image(systemName: "chevron.right").frame(minWidth: 44, minHeight: 44)
      }
      .accessibilityLabel(ui("下一面", "Next Side")).accessibilityIdentifier("preview.next")
      .disabled(document.index + 1 >= document.faces.count)
    }
  }

  private var zoomButtons: some View {
    HStack(spacing: 3) {
      Button { document.magnify(-0.25) } label: {
        Image(systemName: "minus.magnifyingglass").frame(minWidth: 40, minHeight: 44)
      }
      .accessibilityLabel(ui("缩小", "Zoom Out")).disabled(document.zoom <= 0.5)
      Button("\(Int(round(document.zoom * 100)))%") { document.magnify(0); zoomReset &+= 1 }
        .font(.caption.monospacedDigit()).accessibilityLabel(ui("恢复适应窗口大小", "Fit to Window"))
      Button { document.magnify(0.25) } label: {
        Image(systemName: "plus.magnifyingglass").frame(minWidth: 40, minHeight: 44)
      }
      .accessibilityLabel(ui("放大", "Zoom In")).disabled(document.zoom >= 3.0)
    }
  }

  private var previewActions: some View {
    HStack(spacing: 4) {
      Button { document.thumbnails.toggle() } label: {
        Image(systemName: "sidebar.squares.leading").frame(minWidth: 44, minHeight: 44)
      }
      .accessibilityLabel(ui("缩略图", "Thumbnails"))
      .accessibilityAddTraits(document.thumbnails ? .isSelected : [])
      Button { model.showLargePreview = true } label: {
        Image(systemName: "arrow.up.left.and.arrow.down.right").frame(minWidth: 44, minHeight: 44)
      }
      .accessibilityLabel(ui("大图预览", "Enlarge Preview")).accessibilityIdentifier("preview.expand")
      .disabled(document.faces.isEmpty)
    }
  }

  private var thumbnailStrip: some View {
    VStack(spacing: 6) {
      HStack {
        Picker("", selection: $showImposedThumbnails) {
          Text(tr("Originals")).tag(false)
          Text(tr("Sheets")).tag(true)
        }
        .pickerStyle(.segmented)
        .frame(maxWidth: 240)
        Spacer()
      }
      .padding(.horizontal, 12)
      .padding(.top, 6)

      ScrollView(.horizontal, showsIndicators: true) {
        LazyHStack(spacing: 10) {
          if showImposedThumbnails {
            let faces = document.faces
            ForEach(faces.indices, id: \.self) { i in
              let face = faces[i]
              let cells =
                document.only && document.o.layout.mode == .repeatPage
                ? Array(repeating: face.cells[0], count: document.o.up) : face.cells
              let request = PreviewRequest(
                document.docs[face.doc], cells, document.o, rotate: face.rotate)
              Button {
                document.index = i
              } label: {
                VStack(spacing: 3) {
                  ImposedThumbnail(request: request, cache: document.previewCache)
                    .overlay(
                      RoundedRectangle(cornerRadius: 6)
                        .stroke(
                          document.index == i ? Color.accentColor : Color.clear, lineWidth: 2.5)
                    )
                  Text("\(i + 1)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(document.index == i ? Color.accentColor : .secondary)
                }
              }
              .buttonStyle(.plain)
            }
          } else {
            ForEach(Array(document.docs.enumerated()), id: \.element.id) { docIndex, doc in
              let offset = document.counts.prefix(docIndex).reduce(0, +)
              ForEach(0..<doc.pageCount, id: \.self) { pageIndex in
                let global = offset + pageIndex
                let selected = document.includedPages.contains(global)
                Button {
                  document.selectPage(global)
                } label: {
                  VStack(spacing: 3) {
                    OriginalThumbnail(source: doc, page: pageIndex)
                      .opacity(selected ? 1.0 : 0.45)
                      .overlay(
                        RoundedRectangle(cornerRadius: 6)
                          .stroke(
                            document.focusedPages.contains(global)
                              ? Color.accentColor : Color.clear, lineWidth: 2.5)
                      )
                    Text("\(global + 1)")
                      .font(.caption2.monospacedDigit())
                      .foregroundStyle(selected ? .primary : .secondary)
                  }
                }
                .buttonStyle(.plain)
              }
            }
          }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
      }
      .frame(height: 120)
    }
    .background(Color(uiColor: .secondarySystemBackground))
  }

}

private struct PreviewRenderToken: Hashable {
  let key: PreviewRequest.Key?
  let attempt: Int
  let paused: Bool
}

@MainActor private func previewReadyStatus(document: DocumentSession, identifier: String) -> some View {
  Text(ui("预览已就绪", "Preview ready"))
    .font(.caption2).foregroundStyle(.secondary)
    .accessibilityIdentifier(identifier)
    .accessibilityValue("\(document.index + 1) / \(document.faces.count)")
}

@MainActor private func previewPlaceholder(request: PreviewRequest?, error: String?, paused: Bool,
  prefix: String, retry: @escaping () -> Void, cancel: @escaping () -> Void) -> some View {
  Group {
    if request == nil {
      ContentUnavailableView(ui("没有可预览的页面", "No Printable Pages"), systemImage: "doc", description: Text(ui("请检查页码范围、文档或排版设置。", "Check the page range, documents or layout settings.")))
        .accessibilityIdentifier(prefix + ".empty")
    } else if let error {
      ContentUnavailableView {
        Label(ui("无法生成预览", "Preview Unavailable"), systemImage: "exclamationmark.triangle")
      } description: {
        Text(error + "\n" + ui("请尝试重试，或检查文档与排版选项。", "Retry, or check the document and layout settings."))
      } actions: {
        Button(ui("重试", "Retry"), action: retry).buttonStyle(.bordered)
          .accessibilityIdentifier(prefix + ".retry")
      }
      .accessibilityIdentifier(prefix + ".error")
    } else if paused {
      VStack {
        Text(ui("已暂停预览", "Preview Paused"))
        Button(ui("继续渲染", "Resume Preview"), action: retry).buttonStyle(.bordered)
          .accessibilityIdentifier(prefix + ".retry")
      }
    } else {
      VStack(spacing: 12) {
        ProgressView(ui("渲染当前面…", "Rendering current side…"))
          .accessibilityIdentifier(prefix + ".loading")
        Button(ui("暂停预览", "Pause Preview"), action: cancel).buttonStyle(.bordered)
          .accessibilityIdentifier(prefix + ".cancel")
      }
    }
  }
  .frame(maxWidth: .infinity, maxHeight: .infinity)
}

struct PreviewJumpSheet: View {
  @ObservedObject var document: DocumentSession
  @Environment(\.dismiss) private var dismiss
  @State private var text = ""
  var body: some View {
    NavigationStack {
      Form {
        Section {
          TextField(ui("面数", "Side Number"), text: $text)
            .keyboardType(.numberPad).accessibilityIdentifier("preview.jump.input")
        } footer: {
          Text(ui("输入 1–\(document.faces.count) 中的打印面编号（不是原稿页码）。", "Enter a print side number from 1–\(document.faces.count), not an original page number."))
        }
      }
      .navigationTitle(ui("跳至指定面", "Go to Side"))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button(ui("取消", "Cancel")) { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          Button(ui("前往", "Go")) {
            if let index = LargePreviewLoad.destination(text, count: document.faces.count) {
              document.index = index
              dismiss()
            }
          }
          .disabled(LargePreviewLoad.destination(text, count: document.faces.count) == nil)
          .accessibilityIdentifier("preview.jump.confirm")
        }
      }
      .onAppear { text = String(document.index + 1) }
    }
  }
}

struct LargePreviewSheet: View {
  @ObservedObject var model: iPadModel
  @ObservedObject var document: DocumentSession
  @Environment(\.dismiss) private var dismiss
  @StateObject private var load = LargePreviewLoad()
  @State private var attempt = 0
  @State private var paused = false
  @State private var showJump = false

  var body: some View {
    let request = document.previewRequests().first
    NavigationStack {
      VStack(spacing: 0) {
        if let data = load.data(for: request?.key) {
          previewReadyStatus(document: document, identifier: "preview.large.status")
          PDFPreviewView(data: data, showBoundary: document.boundary, area: document.o.area,
            sheetSize: document.o.size, zoom: 1, identifier: "preview.large.canvas")
        } else {
          previewPlaceholder(request: request, error: load.error(for: request?.key), paused: paused,
            prefix: "preview.large", retry: { paused = false; attempt += 1 },
            cancel: { paused = true; load.clear() })
        }
      }
      .navigationTitle("\(document.index + 1) / \(document.faces.count)")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          Button(ui("关闭", "Done")) { dismiss() }.accessibilityIdentifier("preview.large.done")
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
          Button { document.turn(-1) } label: { Image(systemName: "chevron.left") }
            .accessibilityLabel(ui("上一面", "Previous Side")).accessibilityIdentifier("preview.large.previous")
            .disabled(document.index <= 0)
          Button { showJump = true } label: { Image(systemName: "number") }
            .accessibilityLabel(ui("跳至指定面", "Go to Side")).accessibilityIdentifier("preview.large.jump")
            .disabled(document.faces.isEmpty)
          Button { document.turn(1) } label: { Image(systemName: "chevron.right") }
            .accessibilityLabel(ui("下一面", "Next Side")).accessibilityIdentifier("preview.large.next")
            .disabled(document.index + 1 >= document.faces.count)
        }
      }
      .sheet(isPresented: $showJump) { PreviewJumpSheet(document: document) }
      .task(id: PreviewRenderToken(key: request?.key, attempt: attempt, paused: paused)) {
        guard !paused else { return }
        await load.load(request, current: { document.previewRequests().first?.key },
          render: { try await document.previewCache.render($0) })
      }
      .onDisappear { load.clear() }
    }
  }
}
