import PDFKit
import SwiftUI

struct PrintReview: View {
  @ObservedObject var s: Studio
  @State private var checked: ReviewSnapshot?
  @State private var original: ReviewInputs?
  @State private var report: Preflight?
  @State private var acknowledged = false
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text(tr("Print to %@?", s.printerTitle)).font(.title2.bold())
      Text(s.queue + " · " + s.deviceState.label).foregroundStyle(.secondary)
      Divider()
      if let report, let checked, checked.inputs == s.reviewInputs {
        ScrollView {
          VStack(alignment: .leading, spacing: 10) {
            ReviewDetails(snapshot: checked, cache: s.previewCache).id(checked.plan.task)
            ForEach(report.errors.indices, id: \.self) { i in
              Label(report.errors[i], systemImage: "xmark.octagon.fill").foregroundStyle(.red)
            }
            ForEach(report.warnings.indices, id: \.self) { i in
              Label(report.warnings[i], systemImage: "exclamationmark.triangle").foregroundStyle(
                .orange)
            }
            if checked.plan.blanks > 0 {
              Text(tr("Padding sides: %@ · %@", checked.plan.blanks, checked.plan.padding.label))
              Text(tr("Blank sheets may still be skipped. Check the stack before continuing."))
                .font(.caption).foregroundStyle(.secondary)
            }
            Text(tr("Original pages by file")).font(.headline)
            ForEach(report.files.indices, id: \.self) { i in
              Text(report.files[i]).textSelection(.enabled)
            }
          }.frame(maxWidth: .infinity, alignment: .leading)
        }
        if report.errors.isEmpty && !report.warnings.isEmpty {
          Toggle(tr("I checked the warnings and want to continue."), isOn: $acknowledged)
        }
      } else {
        ProgressView(tr("Checking documents…")).frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      Divider()
      HStack {
        Spacer()
        Button(tr("Cancel")) { s.confirm = false }.keyboardShortcut(.cancelAction)
        Button(tr("Print")) {
          guard let checked else { return }
          s.confirm = false
          s.printReviewed(checked)
        }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
          .disabled(
            checked?.inputs != s.reviewInputs || !s.canSubmit || report?.errors.isEmpty != true
              || (report?.warnings.isEmpty != true && !acknowledged))
      }
    }.padding(22).frame(width: 620, height: 560)
      .task(id: s.reviewInputs) {
        acknowledged = false
        report = nil
        checked = nil
        let snapshot = s.reviewSnapshot()
        if original == nil { original = snapshot.inputs }
        var result: Preflight
        do {
          result = try await BackgroundRead.run(seconds: 90) { op in snapshot.check(cancelled: { op.isCancelled }) }
        } catch is CancellationError { return } catch {
          result = Preflight(failure: error.localizedDescription)
        }
        guard !Task.isCancelled, snapshot.inputs == s.reviewInputs else { return }
        if let original { result.warnings += snapshot.inputs.changes(from: original) }
        checked = snapshot
        report = result
      }
  }
}

@MainActor func exportChart(_ calibration: Bool) throws {
  let chart = try TestCharts.make(calibration: calibration)
  let panel = NSSavePanel()
  panel.allowedContentTypes = [.pdf]
  panel.nameFieldStringValue = chart.name
  if panel.runModal() == .OK, let url = panel.url, let data = chart.pdfData() {
    try data.write(to: url, options: .atomic)
  }
}

struct InkLab: View {
  @ObservedObject var s: Studio
  @ObservedObject private var experiment: ReadReport<DiagnosticCopy>
  init(s: Studio) {
    self.s = s
    experiment = s.device.inkReport
  }
  var body: some View {
    Section(tr("Ink and resolution")) {
      Text(tr("Independent IPP checks without document data")).foregroundStyle(.secondary)
      HStack {
        Button(tr("Export grayscale chart…")) { s.attempt { try exportChart(false) } }
        Button(tr("Preview test chart")) { s.loadChart() }
      }
      Button(experiment.running ? tr("Cancel") : tr("Check monochrome and 1200 dpi")) {
        if experiment.running {
          experiment.cancel()
          return
        }
        guard let printer = s.printer else { return }
        let request = s.submission
        let check = s.device.diagnostics.ink
        experiment.read(seconds: 35) { _ in check(printer, request) }
      }.disabled(!experiment.running && (s.printer == nil || s.readingCapabilities))
      if experiment.running { ProgressView().controlSize(.small) }
      if !experiment.error.isEmpty { Text(experiment.error).foregroundStyle(.secondary) }
      if let copy = experiment.result {
        Text(verbatim: copy.text).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
        DiagnosticPreviewButton(label: tr("Preview experiment copy…"), filename: "TankPrint-IPP.txt") { copy }
          .id(copy.id)
      }
    }.onChange(of: s.submission) { _, _ in experiment.cancel() }
      .onChange(of: s.language) { _, _ in experiment.cancel() }
      .onDisappear { experiment.cancel() }
  }
}

struct UpdateSection: View {
  @ObservedObject var s: Studio
  var body: some View {
    Section(tr("Software updates")) {
      LabeledContent(tr("Installed version"), value: Updates.installed)
      let state = s.updateState
      HStack {
        Button(state.buttonTitle) { s.checkUpdates() }.disabled(state == .checking)
        if state == .checking { ProgressView().controlSize(.small) }
      }
      if let message = state.message {
        Text(message).foregroundStyle(state.isFailure ? Color.orange : Color.primary)
      }
      if let link = state.link {
        Link(link.title, destination: link.url)
      }
      Text(tr("Checks GitHub only when requested. Download and install updates manually."))
        .font(.caption).foregroundStyle(.secondary)
    }
  }
}
