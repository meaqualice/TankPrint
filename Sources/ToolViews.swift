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
      Text(s.summary).font(.headline)
      Text(
        [
          s.o.selectedPaper.label, Options.colors[s.o.color], Options.duplex[s.o.duplex],
          s.o.booklet
            ? tr("Booklet") : (s.o.layout.mode == .repeatPage ? tr("Repeat page") : tr("Grid")),
          tr("%@ per side", s.o.up),
        ].joined(separator: " · "))
      Divider()
      if let report, let checked, checked.inputs == s.reviewInputs {
        ScrollView {
          VStack(alignment: .leading, spacing: 10) {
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
            if !checked.plan.second.isEmpty {
              if let profile = checked.inputs.job.feedProfile { FeedGuide(profile: profile) }
              Text(
                checked.plan.reverseFirst
                  ? tr("First pass in reverse order") : tr("Default first pass order"))
              if checked.plan.second.first?.rotate == true {
                Text(tr("Rotate the second pass by 180°"))
              }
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
    }.padding(22).frame(width: 560, height: 490)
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

struct FeedGuide: View {
  let profile: FeedProfile
  private func sheet(printed: Bool, topFirst: Bool) -> some View {
    ZStack {
      RoundedRectangle(cornerRadius: 3).stroke(.secondary).offset(x: 4, y: 3)
      RoundedRectangle(cornerRadius: 3).fill(.background)
        .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.accentColor))
      VStack(spacing: 3) {
        Image(systemName: "arrow.up").font(.caption.bold())
        if printed {
          Image(systemName: "text.alignleft").font(.caption2)
        } else {
          Color.clear.frame(height: 11)
        }
      }.rotationEffect(.degrees(topFirst ? 0 : 180))
    }.frame(width: 33, height: 44).padding(.bottom, 5)
  }
  var body: some View {
    HStack(spacing: 12) {
      VStack {
        sheet(printed: profile.outputFaceUp, topFirst: true)
        Text(profile.output)
      }
      VStack {
        Image(
          systemName: profile.outputFaceUp != profile.blankFaceUp
            ? "arrow.triangle.2.circlepath" : "arrow.right")
        Text(profile.outputFaceUp != profile.blankFaceUp ? tr("Flip stack") : tr("Keep face"))
      }.foregroundStyle(.secondary)
      VStack {
        sheet(printed: !profile.blankFaceUp, topFirst: profile.topFirst)
        Text(profile.reload)
      }
    }.font(.caption).multilineTextAlignment(.center).padding(8)
      .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
  }
}

struct CalibrationView: View {
  @ObservedObject var s: Studio
  let queue: String
  @State var profile: FeedProfile
  @State var recording: Bool
  @State private var confirmed = false
  @State private var failure = ""
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text(tr("Two-sheet calibration")).font(.title2.bold())
      Text(queue).foregroundStyle(.secondary)
      if recording {
        Text(
          tr(
            "Use the finished test sheets. If both passes printed on the same side, repeat with the stack flipped."
          ))
        Form {
          Section(tr("After the first pass")) {
            Toggle(tr("Printed side up"), isOn: $profile.outputFaceUp)
            Toggle(tr("Page 4 was on top"), isOn: $profile.firstOnTop)
          }
          Section(tr("How you reloaded the stack")) {
            Toggle(tr("Blank side up"), isOn: $profile.blankFaceUp)
            Toggle(tr("Top edge first"), isOn: $profile.topFirst)
          }
          Section(tr("Result with long-edge binding")) {
            Picker(tr("Behind page 1"), selection: $profile.reverseFirst) {
              Text("2").tag(false)
              Text("4").tag(true)
            }.pickerStyle(.segmented)
            Toggle(
              tr("Back arrows point down when turned like a book"), isOn: $profile.rotateSecond)
          }
        }.formStyle(.grouped)
        FeedGuide(profile: profile)
        Toggle(tr("I verified both test sheets."), isOn: $confirmed)
      } else {
        Text(
          tr(
            "Load two sheets of %@. The first pass prints pages 4 and 2, in that order. Keep the stack together.",
            s.o.selectedPaper.label))
        Text(
          tr(
            "Turn the stack over and reload it blank side up, top edge first. Print pages 3 and 1, then check the pairs."
          ))
        HStack {
          ForEach(["1 → 2", "3 → 4"], id: \.self) { pair in
            VStack {
              Image(systemName: "arrow.up")
              Text(pair).font(.title.bold())
            }
            .frame(width: 108, height: 124).background(
              .quaternary, in: RoundedRectangle(cornerRadius: 6))
          }
        }.frame(maxWidth: .infinity)
        Text(tr("The trial uses one copy and does not change your document queue."))
        Button(tr("Record an earlier test")) { recording = true }
        if !failure.isEmpty { Text(failure).foregroundStyle(.red) }
      }
      HStack {
        Button(tr("Cancel")) { s.showCalibration = false }.keyboardShortcut(.cancelAction)
        Spacer()
        if recording {
          Button(tr("Save")) {
            s.saveCalibration(profile, for: queue)
            s.showCalibration = false
          }.disabled(!confirmed).buttonStyle(.borderedProminent)
        } else {
          Button(tr("Export PDF…")) {
            do { try exportChart(true) } catch { failure = error.localizedDescription }
          }
          Button(tr("Print two test sheets")) {
            s.showCalibration = false
            s.startTrial()
          }.buttonStyle(.borderedProminent).disabled(
            s.printer?.available != true || s.queue != queue || s.readingCapabilities
              || s.deviceState == .refusing || s.damagedRecovery)
        }
      }
    }.padding(22).frame(width: 540, height: recording ? 630 : 440)
  }
}

@MainActor private func exportChart(_ calibration: Bool) throws {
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
