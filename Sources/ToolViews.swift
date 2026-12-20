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
          result = try await BackgroundRead.run(seconds: 90) { _ in snapshot.check() }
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
  if panel.runModal() == .OK, let url = panel.url, let data = chart.document.dataRepresentation() {
    try data.write(to: url, options: .atomic)
  }
}

struct InkLab: View {
  @ObservedObject var s: Studio
  @StateObject private var experiment = QueueReport()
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
      if !experiment.text.isEmpty {
        Text(experiment.text).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
        Button(tr("Export experiment…")) {
          let panel = NSSavePanel()
          panel.nameFieldStringValue = "TankPrint-IPP.txt"
          if panel.runModal() == .OK, let url = panel.url {
            s.attempt { try experiment.text.write(to: url, atomically: true, encoding: .utf8) }
          }
        }
      }
    }.onChange(of: s.submission) { _, _ in experiment.cancel() }
      .onDisappear { experiment.cancel() }
  }
}

struct UpdateSection: View {
  @ObservedObject var s: Studio
  var body: some View {
    Section(tr("Software updates")) {
      LabeledContent(tr("Installed version"), value: Updates.installed)
      HStack {
        Button(tr("Check for Updates…")) { s.checkUpdates() }.disabled(s.checkingUpdate)
        if s.checkingUpdate { ProgressView().controlSize(.small) }
      }
      if let latest = s.latestRelease, let current = StableVersion(Updates.installed) {
        if current < latest {
          Link(tr("View TankPrint %@ on GitHub", latest), destination: latest.page)
        } else {
          Text(tr("Up to date. Latest stable version: %@", latest))
        }
      } else if s.updateFailed {
        Text(tr("Could not check for updates. Try again later.")).foregroundStyle(.orange)
        Link(tr("Open GitHub Releases"), destination: Updates.releases)
      }
      Text(tr("Checks GitHub only when requested. Download and install updates manually."))
        .font(.caption).foregroundStyle(.secondary)
    }
  }
}
