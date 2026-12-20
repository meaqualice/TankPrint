import SwiftUI

struct DuplexControls: View {
  @ObservedObject var s: Studio
  var showCorrections = true
  var body: some View {
    Group {
      if showCorrections {
        Toggle(tr("Reverse the first pass"), isOn: $s.corrections.reverseFirst)
        Toggle(tr("Rotate the second pass by 180°"), isOn: $s.corrections.rotateSecond)
      }
      Picker(tr("Blank padding"), selection: $s.padding) {
        Text(BlankPolicy.blank.label).tag(BlankPolicy.blank)
        Text(BlankPolicy.mark.label).tag(BlankPolicy.mark)
      }
      if showCorrections {
        Button(tr("Reset duplex settings for this queue")) { s.resetDuplex() }
      }
    }.disabled(s.queue.isEmpty || s.readingCapabilities)
    if showCorrections {
      Button(tr("Export four-page direction test PDF…")) { s.attempt { try exportChart(true) } }
    }
  }
}

private struct TrayReminder: View {
  var body: some View {
    Label(
      tr("Check input and output tray capacity. When loading in batches, preserve pickup order."),
      systemImage: "tray.full"
    ).font(.callout).foregroundStyle(.secondary)
  }
}

struct ReviewDetails: View {
  let snapshot: ReviewSnapshot
  let cache: PreviewCache
  @State private var expanded = false

  var body: some View {
    let plan = snapshot.plan
    let o = plan.options
    VStack(alignment: .leading, spacing: 8) {
      Text(
        tr("Files: %@ · Copies: %@ · Sheets: %@", snapshot.documentCount, plan.copies, plan.sheets)
      )
      .font(.headline)
      Text(
        [
          Options.duplex[o.duplex], o.selectedPaper.label, Options.colors[o.color],
          o.landscape ? tr("Landscape") : tr("Portrait"),
          tr("Paper source") + " · "
            + (o.feed.map(PrinterCapabilities.mediaLabel) ?? tr("Printer default")),
        ].joined(separator: " · "))
      Text(
        [
          tr("%@ original pages · %@ selected", snapshot.originalPages, snapshot.selectedPages),
          o.booklet
            ? tr("Booklet") : (o.layout.mode == .repeatPage ? tr("Repeat page") : tr("Grid")),
          tr("%@ per side", o.up),
        ].joined(separator: " · "))
      Text(
        tr(
          "Sheets per pass · %@   Manual reloads · %@",
          snapshot.passSheets.map(String.init).joined(separator: " / "), snapshot.reloads))
      if plan.twoPass {
        Text(
          [
            plan.reverseFirst ? tr("First pass in reverse order") : tr("Default first pass order"),
            plan.second.rotated ? tr("Rotate the second pass by 180°") : tr("No extra rotation"),
          ]
          .joined(separator: " · ")
        ).font(.callout)
      }
      TrayReminder()
      if !plan.first.isEmpty {
        DisclosureGroup(tr("View actual print order"), isExpanded: $expanded) {
          if expanded { ExecutionPreview(snapshot: snapshot, cache: cache) }
        }
      }
    }.monospacedDigit()
  }
}

private struct ExecutionPreview: View {
  let snapshot: ReviewSnapshot
  let cache: PreviewCache
  @State private var second = false
  @State private var index = 0

  var body: some View {
    let count = snapshot.positions(second: second)
    VStack(alignment: .leading) {
      if snapshot.plan.twoPass {
        Picker(tr("Pass"), selection: $second) {
          Text(tr("First pass")).tag(false)
          Text(tr("Second pass")).tag(true)
        }.pickerStyle(.segmented)
      }
      if let item = snapshot.position(index, second: second) {
        let face = item.step.face
        HStack(spacing: 16) {
          SheetPreview(
            cache: cache, requests: [item.preview], options: snapshot.plan.options,
            zoom: 1, edge: false
          )
          .id(item.preview.key).frame(width: 172, height: 188)
          VStack(alignment: .leading, spacing: 8) {
            Stepper(tr("Position %@ of %@", index + 1, count), value: $index, in: 0...(count - 1))
            Text(
              tr(
                "Copy %@ · Sheet %@ in file · %@", item.copy, item.step.id.number,
                item.step.side == .front ? tr("Front") : tr("Back")))
            Text(snapshot.docs[face.doc].name).lineLimit(2).truncationMode(.middle)
            if face.isPadding {
              Text(tr("Blank padding") + " · " + snapshot.plan.padding.label)
            } else {
              Text(
                tr("Original pages in slot order") + " · "
                  + face.cells.map { $0.map { String($0 + 1) } ?? "—" }.joined(separator: ", "))
            }
            Text(tr("Rotation · %@", face.rotate ? "180°" : "0°"))
            if snapshot.inputs.job.deviceCopies > 1 {
              Text(tr("The printer repeats this set.")).font(.caption)
            }
          }.frame(maxWidth: .infinity, alignment: .leading)
        }
      }
    }.padding(8)
  }
}

struct PassSummary: View {
  let pending: PendingBack
  let job: TrackedJob
  var body: some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(
        tr(
          "Expected sheets · %@   Padding sides · %@", pending.sheets,
          pending.blanks.map(String.init) ?? tr("Unknown")))
      Text(
        tr(
          "CUPS sheet count · %@   Verify physical output separately.",
          job.reportedSheets.map(String.init) ?? tr("Not reported"))
      ).foregroundStyle(.secondary)
      if pending.paused {
        Text(tr("Paused · Sheet count mismatch")).foregroundStyle(.orange)
      } else if job.pass == .first && job.state == .completed {
        Text(tr("Waiting for reload")).foregroundStyle(Color.accentColor)
      }
    }.font(.callout).monospacedDigit()
  }
}

struct ReloadButton: View {
  @ObservedObject var s: Studio
  var center = false

  var body: some View {
    let target: Studio.ReloadWindow = center ? .center : .document
    Button(tr("Reload guide…")) { s.reloadWindow = target }
      .buttonStyle(.borderedProminent)
      .disabled(s.busy || s.reloadWindow != nil)
      .sheet(
        isPresented: Binding(
          get: { s.reloadWindow == target },
          set: { if !$0 && s.reloadWindow == target { s.reloadWindow = nil } })
      ) {
        if let pending = s.back {
          ReloadGuide(s: s, task: pending.taskID)
        }
      }
      .onDisappear { if s.reloadWindow == target { s.reloadWindow = nil } }
  }
}

private struct ReloadDiagram: View {
  let direction: ReloadDirection
  var body: some View {
    HStack(spacing: 18) {
      let portrait = direction == .top
      ZStack {
        RoundedRectangle(cornerRadius: 3).fill(.background).shadow(radius: 2)
        RoundedRectangle(cornerRadius: 3).stroke(.secondary)
        if direction == .bookletLeft {
          Rectangle().stroke(.secondary, style: StrokeStyle(dash: [3, 3])).frame(width: 1)
        }
        Image(systemName: portrait ? "arrow.up" : "arrow.left")
          .font(.title2.bold()).foregroundStyle(Color.accentColor)
          .offset(x: portrait ? 0 : -33, y: portrait ? -33 : 0)
      }.frame(width: portrait ? 72 : 104, height: portrait ? 104 : 72)
        .frame(width: 112, height: 112).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 8) {
        Text(tr("Wait for all sheets. Check the stack, including padding.")).bold()
        switch direction {
        case .top:
          Text(tr("Turn the entire stack over, blank side up. Feed the top of the text first."))
        case .left:
          Text(tr("Turn the entire stack over, blank side up. Feed the left short edge first."))
        case .bookletLeft:
          Text(
            tr(
              "Keep booklets unfolded. Turn the stack over, blank side up. Feed the left short edge first."
            ))
        }
        Text(tr("Keep the stack in order. Never flip individual sheets."))
      }
    }
  }
}

private struct ReloadGuide: View {
  @ObservedObject var s: Studio
  let task: UUID
  @State private var count = ""
  @State private var verified = false
  @State private var discard = false
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      if let pending = s.back, pending.taskID == task, let job = s.frontJob {
        let needsCheck = s.uncertainBack || job.state == .unknown
        Text(job.queue + " · " + job.status).font(.headline)
        PassSummary(pending: pending, job: job)
        if let detail = job.detail { Text(detail).foregroundStyle(.orange) }
        Divider()
        if pending.paused {
          Text(
            tr(
              "Check for a jam, an empty tray or a job still printing. Do not reload until the stack is complete."
            ))
          TextField(tr("Sheets collected (optional)"), text: $count)
          if pending.possibleBlankSkip(count) {
            Text(tr("The shortfall matches the padding count. Check for skipped blanks as well."))
              .foregroundStyle(.orange)
          }
        } else {
          ReloadDiagram(direction: pending.request.options.reloadDirection)
          TrayReminder()
          if needsCheck {
            Toggle(
              tr("I verified the complete stack, no active job and no second pass sent."),
              isOn: $verified)
          }
        }
        if !s.error.isEmpty { Text(s.error).foregroundStyle(.red).lineLimit(3) }
        HStack {
          Button(tr("Refresh Queue")) {
            verified = false
            Task { await s.refreshJobs(manual: true) }
          }.disabled(s.jobs.checkingJobs)
          if s.jobs.checkingJobs { ProgressView().controlSize(.small) }
          if !pending.paused {
            Button(tr("Sheet count mismatch")) {
              verified = false
              s.jobs.setQuantityMismatch(true, task: task)
            }
          }
          Spacer()
          Button(tr("Abandon job"), role: .destructive) { discard = true }
        }
        Divider()
        HStack {
          Button(tr("Close")) { dismiss() }.keyboardShortcut(.cancelAction)
          Spacer()
          if pending.paused {
            Button(tr("Return to reload guide")) {
              count = ""
              s.jobs.setQuantityMismatch(false, task: task)
            }
          } else {
            Button(tr("Continue second pass")) {
              s.continueSecondPass(task: task, manuallyVerified: verified)
              if s.busy { dismiss() }
            }.buttonStyle(.borderedProminent)
              .disabled(
                !job.state.allowsBack || s.jobs.checkingJobs || s.damagedRecovery
                  || s.backConflict || (needsCheck && !verified))
          }
        }
      }
    }.padding(22).frame(width: 560).fixedSize(horizontal: false, vertical: true)
      .disabled(s.busy)
      .onChange(of: s.frontJob?.state) { _, _ in verified = false }
      .alert(tr("Discard local recovery? This does not cancel queued jobs."), isPresented: $discard)
    {
      Button(tr("Abandon job"), role: .destructive) {
        if s.back?.taskID == task { s.discardBack() }
      }
      Button(tr("Go Back"), role: .cancel) {}
    }
  }
}

struct RecoveryActions: View {
  @ObservedObject var owner: Studio
  @State private var removing = false
  var body: some View {
    HStack {
      if owner.damagedRecovery {
        Text(owner.jobs.recoveryWarning).foregroundStyle(.orange)
      } else if owner.backConflict {
        Text(
          tr(
            "The saved queue or job identity conflicts with current status. Check both passes and the paper."
          )
        )
        .foregroundStyle(.orange)
      } else if let job = owner.backJob ?? owner.frontJob {
        Text(job.queue + " · " + job.status)
      }
      Spacer()
      Button(tr("Remove Local Copy"), role: .destructive) { removing = true }
        .buttonStyle(.borderless).disabled(owner.busy)
    }
    .alert(tr("Discard local recovery? This does not cancel queued jobs."), isPresented: $removing)
    {
      Button(tr("Cancel"), role: .cancel) {}
      Button(tr("Remove Local Copy"), role: .destructive) { owner.discardBack() }
    }
  }
}
