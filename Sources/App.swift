import PDFKit
import SwiftUI
import UniformTypeIdentifiers

@main struct TankPrint: App {
  @StateObject private var s = Studio()
  var body: some Scene {
    Window("TankPrint", id: "studio") {
      StudioView(s: s)
        .environment(\.locale, Locale(identifier: s.language.code))
        .onOpenURL { url in s.load([url], external: true) }
        .frame(
          minWidth: s.language.code == "en" ? (s.quick ? 775 : 950) : (s.quick ? 705 : 900),
          minHeight: 620)
    }.defaultSize(width: 1060, height: 735)
      .commands {
        CommandGroup(replacing: .newItem) {
          Button(tr("Open Files…")) { s.open() }.keyboardShortcut("o").disabled(
            s.busy || s.back != nil)
        }
        CommandGroup(replacing: .printItem) {
          Button(tr("Print…")) { s.confirm = true }.keyboardShortcut("p").disabled(
            s.docs.isEmpty || s.busy || s.readingCapabilities || s.confirm || s.showCalibration
              || s.back != nil)
        }
      }
  }
}

final class FormState: ObservableObject {
  @Published var name = ""
  @Published var retry: TrackedJob?
  @Published var stopping = false
  @Published var verifyFronts = false
}
struct StudioView: View {
  @ObservedObject var s: Studio
  @StateObject private var form = FormState()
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
          preview
          Divider()
          settings.frame(
            width: s.language.code == "en" ? (s.quick ? 322 : 348) : (s.quick ? 282 : 310))
        } else {
          other.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      }.disabled(s.busy || s.back != nil)
      Divider()
      if let task = s.preparation {
        HStack {
          ProgressView(value: s.progress).frame(maxWidth: 240)
          Text(s.note).monospacedDigit()
          Spacer()
          Button(tr("Cancel")) { task.cancel() }
        }.padding(14)
      } else if s.damagedRecovery {
        HStack {
          Text(tr("Cannot read saved backs. Check the queue before discarding."))
          Button(tr("Discard")) { form.stopping = true }
        }.padding(14)
      } else {
        HStack {
          if s.busy { ProgressView().controlSize(.small) }
          if let front = s.frontJob {
            VStack(alignment: .leading) {
              Text(front.queue + " · " + front.status).font(.headline)
              jobFeedback(front)
              if s.uncertainBack {
                Text(tr("Back submission uncertain. Check the queue and output before resending."))
                  .foregroundStyle(.orange)
              }
              if let guide = s.back?.request.feedProfile { FeedGuide(profile: guide) }
              if s.back?.request.calibrationTrial == true {
                Text(
                  tr("Keep the stack together. Note the output order, blank side and leading edge.")
                ).font(.caption)
              }
              Label(
                tr(
                  "Wait for all fronts to print. Reload the stack in the calibrated direction, then print the backs."
                ), systemImage: "rectangle.portrait.rotate"
              ).font(.caption)
            }
            Spacer()
            controls(front)
            Button(tr("Skip Backs")) { form.stopping = true }
            Button(tr("Print Backs")) {
              form.verifyFronts = true
            }.buttonStyle(.borderedProminent).disabled(!front.state.allowsBack)
          } else {
            Text(s.note).foregroundStyle(.secondary).lineLimit(2)
            Spacer()
            if s.tab == 0 || s.quick {
              Text(s.summary).monospacedDigit()
              if s.quick {
                Button(s.hasDraft ? tr("Return to Queue") : tr("Cancel")) { s.leaveQuick() }
              }
              Button(tr("Export PDF…")) { s.exportPDF() }.disabled(!s.canPrint)
              Button(tr("Print…")) { s.confirm = true }.buttonStyle(.borderedProminent).disabled(
                s.docs.isEmpty || s.readingCapabilities)
            }
          }
        }.disabled(s.busy).padding(14)
      }
    }
    .task {
      while !Task.isCancelled {
        await s.refreshJobs()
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
          s.open()
        } label: {
          Label(tr("Open"), systemImage: "folder")
        }.disabled(s.busy || s.back != nil)
        if !s.quick {
          Button {
            s.showFiles = true
          } label: {
            Label(tr("Files (%@)", s.docs.count), systemImage: "list.number")
          }.disabled(s.busy || s.back != nil)
        }
        Button(
          s.quick ? (s.hasDraft ? tr("Return to Queue") : tr("Control Center")) : tr("Quick Print")
        ) {
          if s.quick {
            s.leaveQuick()
          } else {
            s.tab = 0
            s.quick = true
          }
        }.disabled(s.busy || s.back != nil)
      }
    }
    .sheet(isPresented: $s.showFiles) { fileList }
    .alert(
      "TankPrint", isPresented: Binding(get: { !s.error.isEmpty }, set: { if !$0 { s.error = "" } })
    ) {
      Button(tr("OK")) { s.error = "" }
    } message: {
      Text(s.error)
    }
    .alert(tr("Save as New Preset"), isPresented: $s.savePreset) {
      TextField(tr("Preset name"), text: $form.name)
      Button(tr("Cancel"), role: .cancel) {}
      Button(tr("Save")) {
        let n = form.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if n.isEmpty || s.presets.contains(where: { $0.name == n || $0.displayName == n }) {
          s.error = tr("Enter a unique preset name.")
          return
        }
        s.presets.append(Preset(name: n, settings: s.o))
      }
    }
    .alert(
      tr("Retry this pass?"),
      isPresented: Binding(
        get: { form.retry != nil },
        set: { if !$0 { form.retry = nil } }), presenting: form.retry
    ) { job in
      Button(tr("Cancel"), role: .cancel) {}
      Button(tr("Retry")) { s.retry(job.id) }
    } message: { job in
      Text(
        job.queue + " · " + job.status + "\n"
          + tr("Check the output first. This reprints the entire pass."))
    }
    .alert(tr("Did all front sides print?"), isPresented: $form.verifyFronts) {
      Button(tr("Cancel"), role: .cancel) {}
      Button(tr("Print Backs")) { s.printJob(verified: true) }
    } message: {
      Text(
        tr(
          "Queue: %@ · Copies: %@. Check every front, reload the stack and confirm no backs have been sent.",
          s.back?.request.queue ?? "", s.back?.request.copies ?? 0))
    }
    .alert(tr("Discard the unprinted backs?"), isPresented: $form.stopping) {
      Button(tr("Discard"), role: .destructive) {
        s.discardBack()
      }
      Button(tr("Go Back"), role: .cancel) {}
    }
    .sheet(isPresented: $s.confirm) { PrintReview(s: s) }
    .sheet(isPresented: $s.showCalibration, onDismiss: { s.trialQueue = nil }) {
      CalibrationView(
        s: s, queue: s.trialQueue ?? s.queue, profile: s.calibration ?? FeedProfile(),
        recording: s.trialQueue != nil)
    }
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
            s.zoom = max(0.5, s.zoom - 0.25)
          } label: {
            Image(systemName: "minus.magnifyingglass")
          }
          Button {
            s.zoom = 1
          } label: {
            Text("\(Int(s.zoom*100))%")
          }
          Button {
            s.zoom = min(3, s.zoom + 0.25)
          } label: {
            Image(systemName: "plus.magnifyingglass")
          }
          Button {
            s.o.landscape.toggle()
          } label: {
            Image(systemName: "rotate.right")
          }
        }.buttonStyle(.borderless)
        Text(
          tr("Source: %@ · %@ per side", PageRanges.label(f.pages), s.o.up)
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
        s.refreshPrinters()
      } label: {
        Image(systemName: "arrow.clockwise")
      }
      .buttonStyle(.borderless).disabled(s.refreshing).help(tr("Refresh printers and status"))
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
              if let p = s.presets.first(where: { $0.name == n }) {
                s.applySettings(p.settings)
              }
            })
        ) {
          if s.selection == "" { Text(tr("Custom")).tag("") }
          ForEach(s.presets) { p in Text(p.displayName).tag(p.name) }
        }
        Stepper(tr("Copies    %@", s.copies), value: $s.copies, in: 1...s.capabilities.maxCopies)
        Picker(tr("Pages"), selection: $s.pageMode) {
          Text(tr("All files")).tag(PageMode.all)
          Text(tr("Single page")).tag(PageMode.single)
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
        }
        pick(tr("Sides"), \.duplex, Options.duplex, choices: s.capabilities.duplexChoices)
          .disabled(s.readingCapabilities)
        if s.o.automatic {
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
          Picker(tr("Pages per side"), selection: $s.o.up) {
            ForEach(Options.per, id: \.self) { n in Text(tr("Pages per side count", n)).tag(n) }
          }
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
          form.name = ""
          s.savePreset = true
        }
        Spacer()
        Button(tr("Restore Defaults")) {
          s.applySettings(s.presets.first { $0.name == s.defaultName }?.settings ?? Options())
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
            Text(tr("Pages: %@", s.docs[i].document.pageCount))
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
      if job.canRetry {
        Button(tr("Retry")) { form.retry = job }
        Button(tr("Discard")) { s.forgetRetry(job.id) }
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
      List {
        ForEach(s.presets) { p in
          HStack {
            VStack(alignment: .leading) {
              Text(p.displayName).font(.headline)
              Text(
                tr(
                  "%@ · %@ · %@ per side", Options.colors[p.settings.color],
                  Options.quality[p.settings.quality], p.settings.up)
              ).foregroundStyle(.secondary)
            }
            Spacer()
            Button {
              s.defaultName = p.name
            } label: {
              Image(systemName: s.defaultName == p.name ? "star.fill" : "star")
            }.help(tr("Set as default"))
            if !Preset.standard.contains(where: { $0.name == p.name }) {
              Button {
                s.presets.removeAll { $0.name == p.name }
                if s.defaultName == p.name { s.defaultName = "日常文档" }
              } label: {
                Image(systemName: "trash")
              }
            }
            Button(tr("Apply")) {
              s.applySettings(p.settings)
              s.tab = 0
            }
          }.padding(6)
        }
      }
    case 2:
      List {
        Text(tr("Current queue · %@", s.printerTitle))
        Text(tr("Session jobs · CUPS status does not confirm paper output."))
          .foregroundStyle(.secondary)
        ForEach(s.history) { job in
          VStack(alignment: .leading) {
            Text(job.status)
            jobFeedback(job)
            controls(job)
            Text(job.date.formatted() + " · " + job.queue).font(.caption).foregroundStyle(
              .secondary)
          }.textSelection(.enabled)
        }
        Button(tr("Refresh Queue")) {
          Task { await s.refreshJobs(manual: true) }
          s.attempt {
            s.report = try Spool.run("lpstat", ["-o", s.queue])
            if s.report.isEmpty { s.report = tr("No pending jobs") }
          }
        }.disabled(s.printer == nil)
        Text(s.report).textSelection(.enabled)
      }
    case 3, 4:
      Form {
        Section(tr("Selected Printer")) {
          printerControls
          Text(s.queue)
          Button(tr("Read Queue and Print Options")) {
            s.attempt {
              s.report =
                try Spool.run("lpstat", ["-p", s.queue]) + "\n"
                + Spool.run("lpoptions", ["-p", s.queue, "-l"])
            }
          }.disabled(s.printer == nil)
          Text(s.report).textSelection(.enabled)
        }
        if s.tab == 4 {
          InkLab(s: s)
          Section(tr("Offline Checks")) {
            Button(tr("Add 32-Page Sample")) { s.sample() }
            Button(tr("Export Diagnostics…")) {
              let p = NSSavePanel()
              p.allowedContentTypes = [.plainText]
              p.nameFieldStringValue = "TankPrint-Diagnostics.txt"
              if p.runModal() == .OK, let u = p.url {
                s.attempt {
                  try
                    ([
                      "TankPrint 0.5.1", s.printerTitle, s.queue, s.deviceState.label,
                      "N-up: \(s.o.up)",
                    ] + s.submission.arguments)
                    .joined(separator: "\n").write(to: u, atomically: true, encoding: .utf8)
                }
              }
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
          if let profile = s.calibration {
            FeedGuide(profile: profile)
            Text(profile.reverse ? tr("Reverse the second pass") : tr("Normal order"))
            Text(
              profile.rotate
                ? tr("Rotate backs 180° for long-edge binding") : tr("No extra rotation"))
          }
          Button(tr("Two-sheet calibration")) { s.showCalibration = true }
            .disabled(s.printer == nil || s.readingCapabilities)
        }
        Section(tr("System Print Menu")) {
          Button(tr("Add TankPrint to the PDF Menu")) { s.service() }
          Text(
            tr(
              "Creates an alias in your PDF Services folder. Move the app to its permanent location first."
            ))
        }
        Section(tr("Presets")) {
          Button(tr("Export Presets…")) {
            let p = NSSavePanel()
            p.allowedContentTypes = [.json]
            p.nameFieldStringValue = "TankPrint.json"
            if p.runModal() == .OK, let u = p.url {
              s.attempt { try JSONEncoder().encode(s.presets).write(to: u, options: .atomic) }
            }
          }
          Button(tr("Import Presets (Skip Duplicates)…")) {
            let p = NSOpenPanel()
            p.allowedContentTypes = [.json]
            if p.runModal() == .OK, let u = p.url {
              s.attempt {
                let ps = try JSONDecoder().decode([Preset].self, from: Data(contentsOf: u))
                guard ps.allSatisfy({ $0.settings.valid && !$0.name.isEmpty }) else {
                  throw Problem(tr("Invalid preset settings."))
                }
                for v in ps where !s.presets.contains(where: { $0.name == v.name }) {
                  s.presets.append(v)
                }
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
        min((g.size.width - 20) / options.size.width, (g.size.height - 20) / options.size.height)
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
