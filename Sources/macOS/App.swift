import PDFKit
import SwiftUI
import UniformTypeIdentifiers

@main struct TankPrint: App {
  #if TANKPRINT_WINDOW_TEST
    @StateObject private var workspace = WindowHarness.workspace()
  #elseif TANKPRINT_WORD_IMPORT_TEST
    @StateObject private var workspace = WordImportHarness.workspace()
  #else
    @StateObject private var workspace = Workspace()
  #endif
  @StateObject private var printMenu = DocumentPrintMenu()
  var body: some Scene {
    Window("TankPrint", id: "studio") {
      StudioView(s: workspace.main, workspace: workspace)
        .onAppear { printMenu.connect(to: workspace) }
        .frame(minWidth: 950, minHeight: 620)
    }.defaultSize(width: 1100, height: 735)
      .commands { StudioCommands(workspace: workspace) }
    Window(tr("Print Jobs"), id: "jobs") {
      JobCenter(workspace: workspace).frame(minWidth: 600, minHeight: 360)
    }.defaultSize(width: 700, height: 500)
    Window(tr("Quick Print"), id: "quick") {
      StudioView(s: workspace.quick, workspace: workspace)
        .onAppear { printMenu.connect(to: workspace) }
        .frame(minWidth: 800, minHeight: 620)
    }.defaultSize(width: 920, height: 735)
  }
}

final class FormState: ObservableObject {
  @Published var retry: TrackedJob?
  @Published var stopping = false
}
struct StudioView: View {
  @ObservedObject var s: Studio
  let workspace: Workspace
  @Environment(\.openWindow) private var openWindow
  @State private var resolveDuplex = false
  @StateObject private var form = FormState()
  @StateObject private var optionsReport = QueueReport()
  @State private var showBackupWarning = false
  var nav: [String] {
    [
      tr("Print Documents"), tr("Presets"), tr("Print Jobs"), tr("Printers"), tr("Diagnostics"),
      tr("Settings"),
    ]
  }
  let icons = [
    "doc.on.doc", "slider.horizontal.3", "list.bullet.rectangle", "printer", "waveform.path.ecg",
    "gearshape",
  ]
  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 0) {
        if !s.quick {
          List(selection: $s.tab) {
            Section(tr("Workspace")) {
              ForEach(0..<3) { i in Label(nav[i], systemImage: icons[i]).tag(i) }
            }
            Section(tr("Devices")) {
              ForEach(3..<6) { i in Label(nav[i], systemImage: icons[i]).tag(i) }
            }
          }.listStyle(.sidebar).frame(width: 156)
          Divider()
        }
        if s.tab == 0 || s.quick {
          if s.thumbnails && !s.docs.isEmpty {
            PageNavigator(s: s).frame(width: 124)
            Divider()
          }
          preview
          Divider()
          settings.frame(
            width: s.language.code == "en" ? (s.quick ? 322 : 348) : (s.quick ? 282 : 310))
        } else {
          other.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      }.disabled(s.busy || s.back != nil)
      Divider()
      if s.importing || s.exportTask != nil {
        HStack {
          ProgressView().controlSize(.small)
          Text(s.note).lineLimit(2)
          Spacer()
          Button(tr("Cancel")) {
            if let export = s.exportTask { export.cancel() } else { s.cancelImport() }
          }
        }.padding(14)
      } else if let id = s.jobs.preparationID {
        HStack {
          ProgressView(value: s.progress).frame(maxWidth: 240)
          Text(s.note).monospacedDigit()
          Spacer()
          Button(tr("Cancel")) { s.jobs.cancelPreparation(id) }
        }.padding(14)
      } else if s.damagedRecovery {
        HStack {
          Text(s.jobs.recoveryWarning)
          Button(tr("Discard")) { form.stopping = true }
        }.padding(14)
      } else {
        HStack {
          if s.busy { ProgressView().controlSize(.small) }
          if s.jobs.continuing && !s.backConflict {
            if let job = s.history.first {
              Text(job.queue + " · " + job.status)
              Spacer()
              controls(job)
            }
            ContinuationButton(owner: s)
            Button(tr("Discard")) { form.stopping = true }
          } else if s.backConflict || s.backJob != nil {
            VStack(alignment: .leading) {
              if let job = s.backJob {
                Text(job.queue + " · " + job.status).font(.headline)
                jobFeedback(job)
                if let pending = s.back { PassSummary(pending: pending, job: job) }
              }
              if s.backConflict {
                Text(
                  tr(
                    "First pass status changed after the second pass began. Check both jobs and the output."
                  )
                )
                .foregroundStyle(.orange)
              }
              Text(tr("Discarding local recovery does not cancel a queued job.")).font(.caption)
            }
            Spacer()
            if let job = s.backJob { controls(job) }
            ContinuationButton(owner: s)
            Button(tr("Refresh Queue")) { Task { await s.refreshJobs(manual: true) } }
            Button(tr("Discard")) { form.stopping = true }
          } else if let front = s.frontJob {
            VStack(alignment: .leading) {
              Text(front.queue + " · " + front.status).font(.headline)
              jobFeedback(front)
              if s.uncertainBack {
                Text(
                  tr(
                    "Second pass submission uncertain. Check the queue and output before resending."
                  )
                )
                .foregroundStyle(.orange)
              }
              if let pending = s.back { PassSummary(pending: pending, job: front) }
            }
            Spacer()
            controls(front)
            ContinuationButton(owner: s)
            if front.canRetry && s.back?.paused != true {
              Button(tr("Abandon job")) { form.stopping = true }
            } else {
              ReloadButton(s: s)
            }
          } else {
            Text(s.note).foregroundStyle(.secondary).lineLimit(2)
            Spacer()
            if s.tab == 0 || s.quick {
              Text(s.summary).monospacedDigit()
              if s.quick && (!s.independent || s.hasDraft) {
                Button(s.hasDraft ? tr("Return to Queue") : tr("Cancel")) { s.leaveQuick() }
              }
              Button(tr("Export PDF…")) { s.exportPDF() }.disabled(!s.canPrint)
              Button(tr("Print…")) { s.confirm = true }.buttonStyle(.borderedProminent)
                .disabled(!s.canReviewPrint)
            }
          }
        }.disabled(s.busy).padding(14)
      }
    }
    .environment(\.locale, Locale(identifier: s.language.code))
    .focusedSceneObject(s)
    .modifier(ContinuationSheet(owner: s, target: .document))
    .onChange(of: s.printer?.identity) { _, _ in optionsReport.cancel() }
    .onChange(of: s.queue) { _, _ in optionsReport.cancel() }
    .onChange(of: s.language) { _, _ in optionsReport.cancel() }
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { event in
      if let window = event.object as? NSWindow, window === s.sceneWindow { s.windowDidClose() }
    }
    .onDisappear { optionsReport.cancel() }
    #if TANKPRINT_WINDOW_TEST
      .onAppear {
        if !s.independent {
          WindowHarness.start(workspace, open: { openWindow(id: $0) })
        }
      }
    #elseif TANKPRINT_WORD_IMPORT_TEST
      .onAppear { if !s.independent { WordImportHarness.start(workspace) } }
    #endif
    .background(PageKeys(s: s))
    .onOpenURL { url in
      workspace.quick.enqueueExternal([url])
      openWindow(id: "quick")
    }
    .onChange(of: s.idle, initial: true) { _, ready in
      if ready { s.processImports() }
    }
    .onAppear {
      if !s.independent && (workspace.quick.back != nil || workspace.quick.damagedRecovery) {
        openWindow(id: "quick")
      }
    }
    .sheet(isPresented: $s.showLargePreview) { LargePreview(s: s) }
    .task {
      while !Task.isCancelled {
        await s.pollJobs()
        let other = s === workspace.main ? workspace.quick : workspace.main
        if other.backJobID != nil || other.jobs.continuing { await other.pollJobs() }
        do { try await Task.sleep(for: .seconds(3)) } catch { return }
      }
    }
    .task {
      s.refreshPrinters()
      while !Task.isCancelled {
        do { try await Task.sleep(for: .seconds(30)) } catch { return }
        s.refreshPrinters(automatic: true)
      }
    }
    .navigationTitle(s.quick ? tr("Quick Print") : nav[s.tab])
    .toolbar {
      ToolbarItemGroup {
        Button {
          openWindow(id: "jobs")
        } label: {
          Label(tr("Print Jobs"), systemImage: "list.bullet.rectangle")
        }
        Button {
          s.open()
        } label: {
          Label(tr("Open"), systemImage: "folder")
        }.disabled(s.busy || s.back != nil)
        Button {
          s.showFiles = true
        } label: {
          Label(tr("Files (%@)", s.docs.count), systemImage: "list.number")
        }.disabled(!s.idle)
        if s.tab == 0 || s.quick {
          Toggle(isOn: $s.thumbnails) {
            Label(tr("Thumbnails"), systemImage: "sidebar.left")
          }.disabled(s.docs.isEmpty)
          Button {
            s.showLargePreview = true
          } label: {
            Label(tr("Preview"), systemImage: "eye")
          }.disabled(!s.canPrint || !s.idle)
        }
        Button(s.quick ? tr("Control Center") : tr("Quick Print")) {
          if s.independent {
            openWindow(id: "studio")
          } else if s.quick {
            s.leaveQuick()
          } else {
            workspace.openQuick()
            openWindow(id: "quick")
          }
        }.disabled(s.busy || (s.quick && !s.independent && s.back != nil))
      }
    }
    .sheet(isPresented: $s.showFiles) { fileList }
    .sheet(item: $s.importReview) { batch in
      VStack(alignment: .leading, spacing: 12) {
        Text(tr("Import incomplete")).font(.title2.bold())
        Text(tr("These files could not be added:"))
        ScrollView {
          Text(batch.failures.joined(separator: "\n")).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        Text(tr("Ready to import: %@", batch.sources.count)).font(.headline)
        ScrollView {
          Text(batch.sources.map(\.name).joined(separator: "\n")).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        HStack {
          Spacer()
          Button(tr("Cancel Import")) { s.resolveImport(batch, includeSuccessful: false) }
            .keyboardShortcut(.cancelAction)
          Button(tr("Import Successful Files Only")) {
            s.resolveImport(batch, includeSuccessful: true)
          }
        }
      }.padding(20).frame(width: 520, height: 380).interactiveDismissDisabled()
    }
    .alert(
      "TankPrint", isPresented: Binding(get: { !s.error.isEmpty }, set: { if !$0 { s.error = "" } })
    ) {
      Button(tr("OK")) { s.error = "" }
    } message: {
      Text(s.error)
    }
    .onChange(of: s.requiresDuplexChoice, initial: true) { _, required in
      if required { s.confirm = false }
      resolveDuplex = required
    }
    .alert(tr("Automatic duplex unavailable"), isPresented: $resolveDuplex) {
      Button(tr("Manual Duplex")) { s.o.duplex = 1 }
      if !s.o.booklet { Button(tr("One-sided")) { s.o.duplex = 0 } }
      Button(tr("Cancel"), role: .cancel) {}
    } message: {
      Text(
        tr(
          "This printer does not support %@. Choose another mode before printing.",
          Options.duplex[s.o.duplex]))
    }
    .sheet(isPresented: $s.savePreset) {
      PresetEditor(s: s, item: Preset(name: "", settings: s.o), original: nil)
    }
    .alert(
      tr("Retry this pass?"),
      isPresented: Binding(
        get: { form.retry != nil },
        set: { if !$0 { form.retry = nil } }), presenting: form.retry
    ) { job in
      Button(tr("Cancel"), role: .cancel) {}
      Button(job.retryLabel) { s.retry(job.id) }
    } message: { job in
      Text(
        job.queue + " · " + job.status + "\n"
          + tr("Check the output first. This reprints the entire pass."))
    }
    .alert(
      tr("Discard local recovery? This does not cancel queued jobs."), isPresented: $form.stopping
    ) {
      Button(tr("Discard"), role: .destructive) {
        s.discardBack()
      }
      Button(tr("Go Back"), role: .cancel) {}
    }
    .sheet(isPresented: $s.confirm) { PrintReview(s: s) }
  }
  var preview: some View {
    VStack(spacing: 12) {
      if let f = s.focus {
        HStack {
          Text(s.docs[f.doc].name).lineLimit(1).truncationMode(.middle)
          if let ref = s.docs[f.doc].word {
            Text(ref.engine.rawValue).font(.caption).foregroundStyle(.secondary)
          }
        }
        let requests = s.previewRequests()
        SheetPreview(
          cache: s.previewCache, requests: requests, options: s.o, zoom: s.zoom, edge: s.boundary
        )
        .id(requests.first?.key)
        HStack {
          Button {
            s.index -= 1
          } label: {
            Image(systemName: "chevron.left")
          }.disabled(s.index <= 0)
          Text("\(s.index+1) / \(s.faces.count)").monospacedDigit()
          Button {
            s.index += 1
          } label: {
            Image(systemName: "chevron.right")
          }.disabled(s.index + 1 >= s.faces.count)
          Divider().frame(height: 16)
          Button {
            s.magnify(-0.25)
          } label: {
            Image(systemName: "minus.magnifyingglass")
          }
          Button {
            s.magnify(0)
          } label: {
            Text("\(Int(s.zoom*100))%")
          }
          Button {
            s.magnify(0.25)
          } label: {
            Image(systemName: "plus.magnifyingglass")
          }
          Button {
            s.o.landscape.toggle()
          } label: {
            Image(systemName: "rotate.right")
          }.disabled(s.o.booklet)
        }.buttonStyle(.borderless)
        Text(
          tr(
            "Source: %@ · %@ per side", f.pages.isEmpty ? tr("Blank") : PageRanges.label(f.pages),
            s.o.up)
            + (s.o.duplex == 0 || s.only
              ? "" : (!s.isBack ? tr(" · Front") : tr(" · Back")))
        ).foregroundStyle(.secondary)
      } else if let issue = s.rangeError {
        Spacer()
        Label(issue, systemImage: "doc.text.magnifyingglass").foregroundStyle(.secondary)
        Spacer()
      } else {
        Spacer()
        Image(systemName: "doc.badge.plus").font(.system(size: 48, weight: .light)).foregroundStyle(
          .tint)
        Text(tr("Drop a Word document, PDF or image")).font(.title2)
        Text(tr("DOCX (Word or LibreOffice), PDF, JPEG, PNG, HEIC, TIFF")).foregroundStyle(
          .secondary)
        HStack {
          Button(tr("Open Files…")) { s.open() }.buttonStyle(.borderedProminent)
          Button(tr("Try 32-Page Sample")) { s.sample() }
        }
        Spacer()
      }
    }.padding(18).frame(maxWidth: .infinity, maxHeight: .infinity).background(
      Color(nsColor: .underPageBackgroundColor)
    )
    .dropDestination(for: URL.self) { urls, _ in
      s.load(urls)
      return !urls.isEmpty
    }
  }
  func pick(
    _ text: String, _ key: WritableKeyPath<Options, Int>, _ labels: [String],
    choices: [Int]? = nil
  ) -> some View {
    Picker(text, selection: $s.o[dynamicMember: key]) {
      ForEach(choices ?? Array(labels.indices), id: \.self) { i in Text(labels[i]).tag(i) }
    }
  }
  @ViewBuilder func keywordPicker(
    _ title: String, _ key: WritableKeyPath<Options, String?>, _ choices: [String]
  ) -> some View {
    if !choices.isEmpty {
      Picker(
        title,
        selection: Binding(
          get: { s.o[keyPath: key] ?? "" },
          set: { value in
            s.o[keyPath: key] = value.isEmpty && key != \.mediaType ? nil : value
          })
      ) {
        Text(tr("Printer default")).tag("")
        ForEach(choices, id: \.self) { keyword in
          Text(PrinterCapabilities.mediaLabel(keyword)).tag(keyword)
        }
      }
    }
  }

  @ViewBuilder var paperControls: some View {
    let caps = s.capabilities
    Picker(
      tr("Paper size"),
      selection: Binding(
        get: { s.o.selectedPaper.id },
        set: { id in
          if let selected = caps.paperChoices.first(where: { $0.id == id }) { s.o.stock = selected }
        })
    ) {
      ForEach(caps.paperChoices) { paper in Text(paper.label).tag(paper.id) }
    }
    keywordPicker(tr("Media"), \.mediaType, caps.media)
    keywordPicker(tr("Paper source"), \.feed, caps.sources)
    pick(
      caps.quality.isEmpty ? tr("Rendering quality") : tr("Quality"), \.quality, Options.quality,
      choices: caps.qualityChoices)
    pick(tr("Color"), \.color, Options.colors, choices: caps.colorChoices)
    if [1, 2, 3, 4].contains(s.o.color) {
      Text(tr("Grayscale output does not guarantee black ink alone.")).font(.caption)
        .foregroundStyle(.secondary)
    }
  }

  var capabilitySummary: String {
    let c = s.capabilities
    if s.readingCapabilities { return tr("Reading printer capabilities…") }
    if !c.fromQueue && !c.fromDevice {
      return tr("Capabilities unavailable. Using basic settings.")
    }
    let origin = c.fromQueue ? (c.fromDevice ? "CUPS + IPP" : "CUPS") : "IPP"
    return tr("%@ · Paper sizes: %@ · Media types: %@", origin, c.papers.count, c.media.count)
  }

  var statusColor: Color {
    switch s.deviceState {
    case .ready, .printing: return .green
    case .stopped, .refusing: return .orange
    case .unreachable: return .red
    default: return .secondary
    }
  }
  @ViewBuilder var printerControls: some View {
    Picker(selection: Binding(get: { s.queue }, set: { s.selectPrinter($0) })) {
      if s.printer == nil {
        Text(
          s.queue.isEmpty
            ? (s.refreshing ? tr("Finding printers…") : tr("No printers found"))
            : tr("Queue unavailable")
        ).tag(s.queue)
      }
      ForEach(s.printers) { p in
        Text(
          p.title + (p.available ? "" : " · " + p.queueStatus)
            + (p.isDefault ? tr(" (default)") : "")
        )
        .tag(p.id)
      }
    } label: {
      Label(tr("Printers"), systemImage: "printer.fill")
    }
    .disabled(s.printers.isEmpty)
    .help(s.queue)
    if s.printer != nil {
      Text(capabilitySummary).font(.caption).foregroundStyle(.secondary)
      if !s.adjustment.isEmpty { Text(s.adjustment).font(.caption).foregroundStyle(.orange) }
    }
    HStack(spacing: 6) {
      Circle().fill(statusColor).frame(width: 8, height: 8)
      if let p = s.printer {
        Text(s.deviceState.label).font(.callout)
        if !p.available { Text(p.queueStatus).font(.caption).foregroundStyle(.orange) }
      } else {
        Text(
          s.refreshing
            ? tr("Loading print queues…") : tr("Check Printers & Scanners in System Settings.")
        ).font(.caption)
      }
      Spacer()
      Button {
        if s.refreshing { s.cancelRefresh() } else { s.refreshPrinters() }
      } label: {
        Image(systemName: s.refreshing ? "xmark.circle" : "arrow.clockwise")
      }
      .buttonStyle(.borderless).help(
        s.refreshing ? tr("Cancel") : tr("Refresh printers and status"))
    }
  }
  var settings: some View {
    Form {
      Section {
        printerControls
        Picker(
          tr("Preset"),
          selection: Binding(
            get: { s.selection },
            set: { n in
              if let p = s.visiblePresets.first(where: { $0.name == n }) {
                s.usePreset(p)
              }
            })
        ) {
          if s.selection == "" { Text(tr("Custom")).tag("") }
          ForEach(s.visiblePresets) { p in Label(p.displayName, systemImage: p.symbol).tag(p.name) }
        }
        Stepper(tr("Copies    %@", s.copies), value: $s.copies, in: 1...s.copyLimit)
        Picker(tr("Pages"), selection: $s.pageMode) {
          Text(tr("All files")).tag(PageMode.all)
          if !s.o.booklet { Text(tr("Single page")).tag(PageMode.single) }
          Text(tr("Page range")).tag(PageMode.ranges)
        }
        if s.pageMode == .ranges {
          TextField(tr("Range"), text: $s.rangeText, prompt: Text("2-5, 8, 11-13")).textFieldStyle(
            .roundedBorder)
          Text(
            s.docs.count > 1
              ? tr("Pages 1–%@ span all files in order. Each page prints once.", s.total)
              : tr("Pages 1–%@. Separate ranges with commas.", s.total)
          )
          .font(.caption).foregroundStyle(.secondary)
          if let issue = s.rangeError { Text(issue).font(.caption).foregroundStyle(.red) }
        }
      }
      Section {
        paperControls
      }.disabled(s.readingCapabilities)
      Section {
        Picker(tr("Orientation"), selection: $s.o.landscape) {
          Text(tr("Portrait")).tag(false)
          Text(tr("Landscape")).tag(true)
        }.disabled(s.o.booklet)
        Picker(tr("Sides"), selection: $s.o.duplex) {
          if !s.duplexChoices.contains(s.o.duplex) {
            Text(Options.duplex[s.o.duplex]).tag(s.o.duplex).disabled(true)
          }
          ForEach(s.duplexChoices, id: \.self) { i in Text(Options.duplex[i]).tag(i) }
        }.disabled(s.readingCapabilities)
        if s.requiresDuplexChoice {
          Button(tr("Automatic duplex unavailable")) { resolveDuplex = true }
            .foregroundStyle(.orange)
        } else if s.o.automatic {
          Text(
            tr(
              "The printer flips sheets. Odd-length documents are padded to start the next file on a new sheet."
            )
          )
          .font(.caption).foregroundStyle(.secondary)
        }
      }
      Section {
        DisclosureGroup(tr("Advanced"), isExpanded: $s.advanced) {
          LayoutControls(s: s)
          if s.o.duplex != 0 { DuplexControls(s: s, showCorrections: s.o.manual) }
          if s.o.up == 1 {
            pick(tr("Scaling"), \.fit, [tr("Fit to page"), tr("Actual size"), tr("Fill page")])
          } else {
            Picker(
              tr("Scaling"),
              selection: Binding(get: { s.o.fit == 2 ? 2 : 0 }, set: { s.o.fit = $0 })
            ) {
              Text(tr("Fit to cell")).tag(0)
              Text(tr("Fill cell")).tag(2)
            }
          }
          keywordPicker(tr("Resolution"), \.dpi, s.capabilities.resolutions)
          if s.capabilities.optimizeChoices.count > 1 {
            pick(
              tr("Optimize for"), \.optimize,
              [tr("Auto"), tr("Text"), tr("Graphics"), tr("Text and graphics"), tr("Photo")],
              choices: s.capabilities.optimizeChoices)
          }
          if s.capabilities.intentChoices.count > 1 {
            pick(
              tr("Rendering intent"), \.intent, [tr("Auto"), tr("Perceptual")],
              choices: s.capabilities.intentChoices)
          }
          Toggle(tr("Show layout guides"), isOn: $s.boundary)
        }
      }
      HStack {
        Button(tr("Save Preset…")) {
          s.savePreset = true
        }
        Spacer()
        Button(tr("Restore Defaults")) {
          s.applyPreset(
            s.visiblePresets.first { $0.name == s.defaultName }?.settings ?? Options())
        }
      }
    }.formStyle(.grouped)
  }
  var fileList: some View {
    VStack {
      Text(tr("Print Order")).font(.title2)
      List {
        ForEach(s.docs.indices, id: \.self) { i in
          HStack {
            VStack(alignment: .leading) {
              Text(s.docs[i].name).lineLimit(1)
              if let ref = s.docs[i].word {
                Text(ref.engine.rawValue).font(.caption).foregroundStyle(.secondary)
              }
            }
            Spacer()
            Text(tr("Pages: %@", s.docs[i].pageCount))
            Button {
              s.editQueue { $0.swapAt(i, i - 1) }
            } label: {
              Image(systemName: "arrow.up")
            }.disabled(i == 0)
            Button {
              s.editQueue { $0.swapAt(i, i + 1) }
            } label: {
              Image(systemName: "arrow.down")
            }.disabled(i + 1 == s.docs.count)
            Button {
              s.editQueue { $0.remove(at: i) }
            } label: {
              Image(systemName: "trash")
            }
          }
        }
      }
      HStack {
        Button(tr("Add…")) { s.open() }
        Spacer()
        Button(tr("Done")) { s.showFiles = false }.keyboardShortcut(.defaultAction)
      }
    }.padding().frame(width: 480, height: 360)
  }
  @ViewBuilder func controls(_ job: TrackedJob) -> some View {
    HStack {
      ForEach(job.state.actions, id: \.self) { action in
        Button(action.label) { s.control(action, job.id) }
      }
      if s.jobs.canRetry(job) {
        Button(job.retryLabel) { form.retry = job }
        if job.taskID == nil {
          Button(tr("Discard")) { s.forgetRetry(job.id) }
        }
      }
    }.controlSize(.small)
  }

  @ViewBuilder func jobFeedback(_ job: TrackedJob) -> some View {
    if !job.state.terminal, let printer = s.printers.first(where: { $0.id == job.queue }) {
      if let issue = printer.issue {
        Text(issue).foregroundStyle(.orange)
      } else if job.queue == s.queue && s.deviceState == .unreachable {
        Text(s.deviceState.label).foregroundStyle(.orange)
      }
    }
    if let detail = job.detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
  }

  @ViewBuilder var other: some View {
    switch s.tab {
    case 1:
      PresetManager(s: s)
    case 2:
      JobCenter(workspace: workspace)
    case 3, 4:
      Form {
        Section(tr("Selected Printer")) {
          printerControls
          Text(s.queue)
          Button(optionsReport.running ? tr("Cancel") : tr("Read Queue and Print Options")) {
            if optionsReport.running {
              optionsReport.cancel()
              return
            }
            let queue = s.queue
            let options = s.device.diagnostics.options
            optionsReport.read { try options(queue, $0) }
          }.disabled(s.printer == nil && !optionsReport.running)
          Text(optionsReport.text).textSelection(.enabled)
          if !optionsReport.text.isEmpty {
            Text(tr("Raw queue details are for local use only, not part of the diagnostic copy."))
              .font(.caption).foregroundStyle(.secondary)
          }
        }
        if s.tab == 4 {
          InkLab(s: s)
          Section(tr("Offline Checks")) {
            Button(tr("Add 32-Page Sample")) { s.sample() }
            DiagnosticPreviewButton(label: tr("Preview diagnostic copy…"), filename: "TankPrint-Diagnostics.txt") {
              s.diagnosticCopy()
            }
          }
          Section(tr("Requested CUPS options · Device behavior unverified")) {
            Text(s.submission.arguments.joined(separator: "\n")).font(
              .system(.body, design: .monospaced)
            )
            .textSelection(.enabled)
          }
        }
      }.formStyle(.grouped)
    default:
      Form {
        UpdateSection(s: s)
        Section("Language / 语言") {
          Picker(tr("Interface language"), selection: $s.language) {
            Text(tr("System default")).tag(AppLanguage.system)
            Text("简体中文").tag(AppLanguage.chinese)
            Text("English").tag(AppLanguage.english)
          }
        }
        Section(tr("DOCX Rendering")) {
          Picker(tr("Preferred engine"), selection: $s.engine) {
            ForEach(DocumentEngine.allCases, id: \.self) { v in Text(v.rawValue).tag(v) }
          }
          LabeledContent(
            "Microsoft Word",
            value: NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.microsoft.Word")
              == nil ? tr("Not found") : tr("Installed"))
          LabeledContent(
            "LibreOffice", value: LibreOffice.executable == nil ? tr("Not found") : tr("Installed"))
          Text(
            tr(
              "Applies to future imports. If Word fails, you can switch to LibreOffice. Check page breaks before printing."
            )
          ).font(.callout)
            .foregroundStyle(.secondary)
        }
        Section(tr("Manual Duplex")) {
          Text(s.printerTitle)
          DuplexControls(s: s)
        }
        Section(tr("System Print Menu")) {
          Button(tr("Add TankPrint to the PDF Menu")) { s.service() }
          Text(
            tr(
              "Creates an alias in your PDF Services folder. Move the app to its permanent location first."
            ))
        }
        Section(tr("Presets")) {
          Button(tr("Export Presets…")) { showBackupWarning = true }
            .presetBackupWarning(isPresented: $showBackupWarning) {
              let p = NSSavePanel()
              p.allowedContentTypes = [.json]
              p.nameFieldStringValue = "TankPrint.json"
              if p.runModal() == .OK, let u = p.url {
                s.attempt { try s.context.settings.presetBackup().write(to: u, options: .atomic) }
              }
            }
          Button(tr("Import Presets (Skip Duplicates)…")) {
            let p = NSOpenPanel()
            p.allowedContentTypes = [.json]
            if p.runModal() == .OK, let u = p.url {
              s.attempt {
                try s.importPresets(Data(contentsOf: u))
              }
            }
          }
        }
      }.formStyle(.grouped)
    }
  }
}

final class PreviewState: ObservableObject {
  @Published var page: PDFDocument?
  @Published var problem = ""
}
struct SheetPreview: View {
  let cache: PreviewCache, requests: [PreviewRequest], options: Options, zoom: Double, edge: Bool
  @StateObject var state = PreviewState()
  var body: some View {
    GeometryReader { g in
      let scale =
        max(
          0.01,
          min((g.size.width - 20) / options.size.width, (g.size.height - 20) / options.size.height))
        * zoom
      let size = CGSize(width: options.size.width * scale, height: options.size.height * scale)
      ScrollView([.horizontal, .vertical]) {
        ZStack {
          if let page = state.page {
            PDFSheet(doc: page)
              .frame(width: size.width, height: size.height)
              .overlay {
                if edge {
                  ForEach(options.slots.indices, id: \.self) { i in
                    let r = options.slots[i]
                    Rectangle().stroke(.orange, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                      .frame(width: r.width * scale, height: r.height * scale)
                      .position(x: r.midX * scale, y: size.height - r.midY * scale)
                  }
                }
              }.shadow(color: .black.opacity(0.18), radius: 4, y: 2)
          } else if state.problem.isEmpty {
            ProgressView()
          } else {
            Text(state.problem)
          }
        }.frame(minWidth: g.size.width, minHeight: g.size.height)
      }
    }.task(id: requests) {
      guard let current = requests.first else { return }
      do {
        let data = try await cache.render(current)
        try Task.checkCancellation()
        guard let pdf = PDFDocument(data: data) else {
          throw Problem(tr("Could not generate a preview."))
        }
        state.page = pdf
        state.problem = ""
        try await Task.sleep(for: .milliseconds(100))
        for neighbor in requests.dropFirst() {
          try Task.checkCancellation()
          _ = try? await cache.render(neighbor)
        }
      } catch is CancellationError { return } catch {
        if !Task.isCancelled { state.problem = error.localizedDescription }
      }
    }
  }
}
struct PDFSheet: NSViewRepresentable {
  let doc: PDFDocument
  func makeNSView(context: Context) -> PDFView {
    let v = PDFView()
    v.displayMode = .singlePage
    v.displaysPageBreaks = false
    v.pageShadowsEnabled = false
    v.backgroundColor = .white
    v.document = doc
    v.autoScales = true
    return v
  }
  func updateNSView(_ v: PDFView, context: Context) {
    if v.document !== doc { v.document = doc }
    v.autoScales = true
  }
}

// Observe both session owners directly, even if their document windows are closed.
// Actions stay on the owner so two queues with the same CUPS number cannot collide.
private struct JobCenter: View {
  let workspace: Workspace

  var body: some View {
    List {
      Text(tr("Session jobs · CUPS status does not confirm paper output."))
      JobSection(owner: workspace.main)
      JobSection(owner: workspace.quick)
    }
    .task {
      while !Task.isCancelled {
        await workspace.main.pollJobs()
        await workspace.quick.pollJobs()
        do { try await Task.sleep(for: .seconds(3)) } catch { return }
      }
    }
  }
}

private struct JobSection: View {
  @ObservedObject var owner: Studio
  @StateObject private var queueReport = QueueReport()
  @State private var refreshTask: Task<Void, Never>?
  @Environment(\.openWindow) private var openWindow
  var body: some View {
    Section {
      HStack {
        Button(owner.independent ? tr("Quick Print") : tr("Control Center")) {
          openWindow(id: owner.independent ? "quick" : "studio")
        }
        Button(refreshTask != nil || queueReport.running ? tr("Cancel") : tr("Refresh Queue")) {
          if refreshTask != nil || queueReport.running {
            refreshTask?.cancel()
            queueReport.cancel()
            return
          }
          let queue = owner.back?.request.queue ?? owner.queue
          refreshTask = Task {
            defer { refreshTask = nil }
            await owner.refreshJobs(manual: true)
            guard !Task.isCancelled, queue == owner.queue, owner.printer != nil else { return }
            let pending = owner.device.diagnostics.pending
            queueReport.read { try pending(queue, $0) }
          }
        }
      }.buttonStyle(.borderless)
        .onChange(of: owner.queue) { _, _ in
          refreshTask?.cancel()
          queueReport.cancel()
        }
        .onChange(of: owner.printer?.identity) { _, _ in
          refreshTask?.cancel()
          queueReport.cancel()
        }
        .onDisappear {
          refreshTask?.cancel()
          queueReport.cancel()
        }
      if !queueReport.text.isEmpty {
        Text(tr("Current queue · %@", owner.queue) + "\n" + queueReport.text).font(.caption)
          .textSelection(.enabled)
      }
      if !owner.error.isEmpty {
        Text(owner.error).foregroundStyle(.red).textSelection(.enabled)
      }
      if owner.damagedRecovery || owner.back != nil {
        RecoveryActions(owner: owner).id(owner.back?.taskID)
      }
      if !owner.jobs.continuing, let pending = owner.back, let front = owner.frontJob, owner.backJobID == nil,
        !owner.backConflict, !front.canRetry || pending.paused, !owner.damagedRecovery
      {
        HStack {
          PassSummary(pending: pending, job: front)
          Spacer()
          ReloadButton(s: owner, center: true)
        }
      }
      ForEach(owner.history) { job in
        JobRow(owner: owner, job: job)
      }
    } header: {
      Text(owner.independent ? tr("Quick Print") : tr("Control Center"))
    }
  }
}

private struct JobRow: View {
  @ObservedObject var owner: Studio
  let job: TrackedJob
  @State private var retry = false
  @State private var remove = false
  @Environment(\.openWindow) private var openWindow

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      Text(job.status).textSelection(.enabled)
      if !owner.jobs.continuing, job.id == owner.backJobID, let pending = owner.back {
        PassSummary(pending: pending, job: job)
      }
      Text(job.date.formatted() + " · " + job.queue).font(.caption).foregroundStyle(.secondary)
      if let detail = job.detail { Text(detail).font(.caption).textSelection(.enabled) }
      if !job.state.terminal, let issue = owner.printers.first(where: { $0.id == job.queue })?.issue
      {
        Text(issue).foregroundStyle(.orange)
      } else if !job.state.terminal, job.queue == owner.queue && owner.deviceState == .unreachable {
        Text(owner.deviceState.label).foregroundStyle(.orange)
      }
      HStack {
        ForEach(job.state.actions, id: \.self) { action in
          Button(action.label) { owner.control(action, job.id) }
            .disabled(
              job.taskID != nil
                && (job.taskID != owner.back?.taskID || owner.damagedRecovery || owner.backConflict)
            )
        }
        if owner.jobs.canRetry(job) {
          Button(job.retryLabel) { retry = true }
        }
        if owner.canReleaseLocal(job.id) {
          Button(tr("Remove Local Copy")) { remove = true }
        }
      }.buttonStyle(.borderless).disabled(owner.busy)
    }
    .alert(tr("Retry this pass?"), isPresented: $retry) {
      Button(tr("Cancel"), role: .cancel) {}
      Button(job.retryLabel) {
        if job.pass == .first { openWindow(id: owner.independent ? "quick" : "studio") }
        owner.retry(job.id)
      }
    } message: {
      Text(
        job.queue + " · " + job.status + "\n"
          + tr("Check the output first. This reprints the entire pass."))
    }
    .alert(tr("Remove Local Copy"), isPresented: $remove) {
      Button(tr("Cancel"), role: .cancel) {}
      Button(tr("Remove Local Copy"), role: .destructive) { owner.forgetRetry(job.id) }
    } message: {
      Text(
        job.queue + " · " + job.status + "\n"
          + tr(
            "This removes local retry and recovery files only. It does not cancel the system job."))
    }
  }
}
