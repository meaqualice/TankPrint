import PDFKit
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
      .disabled(s.busy || s.reloadWindow != nil || s.continuationWindow != nil)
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
      } else if let job = owner.jobs.continuing
        ? owner.history.first : (owner.backJob ?? owner.frontJob)
      {
        Text(job.queue + " · " + job.status)
      }
      Spacer()
      ContinuationButton(owner: owner, target: .center)
      Button(tr("Remove Local Copy"), role: .destructive) { removing = true }
        .buttonStyle(.borderless).disabled(owner.busy)
    }
    .modifier(ContinuationSheet(owner: owner, target: .center))
    .alert(tr("Discard local recovery? This does not cancel queued jobs."), isPresented: $removing)
    {
      Button(tr("Cancel"), role: .cancel) {}
      Button(tr("Remove Local Copy"), role: .destructive) { owner.discardBack() }
    }
  }
}

struct ContinuationButton: View {
  @ObservedObject var owner: Studio
  var target: Studio.ReloadWindow = .document

  var body: some View {
    if owner.back != nil, !owner.backConflict, !owner.damagedRecovery,
      owner.jobs.continuing || owner.jobs.continuationAction != .wait
    {
      Button(tr("Recover sheets…")) { owner.continuationWindow = target }
        .disabled(owner.busy || owner.continuationWindow != nil || owner.reloadWindow != nil)
    }
  }
}

struct ContinuationSheet: ViewModifier {
  @ObservedObject var owner: Studio
  let target: Studio.ReloadWindow

  func body(content: Content) -> some View {
    content.sheet(
      isPresented: Binding(
        get: { owner.continuationWindow == target },
        set: { if !$0 && owner.continuationWindow == target { owner.continuationWindow = nil } })
    ) {
      if let task = owner.back?.taskID { ContinuationGuide(owner: owner, task: task) }
    }.onDisappear {
      if owner.continuationWindow == target { owner.continuationWindow = nil }
    }
  }
}

private struct ContinuationGuide: View {
  @ObservedObject var owner: Studio
  let task: UUID
  @Environment(\.dismiss) private var dismiss
  @State private var verified = false

  var body: some View {
    let jobs = owner.jobs
    VStack(alignment: .leading, spacing: 12) {
      if let record = jobs.journal, record.taskID == task, let pending = owner.back {
        Text(record.request.queue + " · " + tr("Recover sheets…")).font(.headline)
        if let job = jobs.history.first(where: { $0.attemptID == record.activeAttempt?.id }) {
          Text(job.status)
        }
        Divider()
        ScrollView {
          VStack(alignment: .leading, spacing: 12) {
            switch jobs.continuationAction {
            case .wait:
              Text(
                tr("Check the original queue. All earlier jobs must have ended before recovery."))
            case .inspect(let pass, let attempt):
              CheckpointEntry(record: record, files: pending.files, pass: pass) { check in
                jobs.proceed(.confirm(check), from: record)
              }.id(attempt)
            case .send(let work):
              instructions(record, pending.files, work)
              Toggle(tr("I checked the paper, pickup order and orientation."), isOn: $verified)
              Button(
                work.repair == nil ? tr("Print remaining sheets") : tr("Print replacement side")
              ) {
                jobs.proceed(.send(work), from: record)
              }.disabled(!verified).buttonStyle(.borderedProminent)
            case .accept(let sheet, let attempt):
              FrozenSheet(record: record, files: pending.files, sheet: sheet)
              Text(tr("Check both sides. Keep the replacement separate until final assembly."))
              HStack {
                Button(tr("Both sides correct")) {
                  jobs.proceed(.review(attempt, good: true), from: record)
                }
                Button(tr("Isolated as waste · Start again")) {
                  jobs.proceed(.review(attempt, good: false), from: record)
                }
              }
            case .assemble:
              Text(
                tr(
                  "Place each later batch on top of the previous output. Keep the first page facing up."
                ))
              if !record.isolated.isEmpty {
                Text(
                  tr(
                    "Insert replacements in the order shown, counting from the top of the finished stack."
                  ))
                ForEach(
                  record.isolated.sorted {
                    (record.position($0, .second) ?? 0) > (record.position($1, .second) ?? 0)
                  }, id: \.self
                ) { sheet in
                  Text(record.sheetLabel(sheet))
                }
              }
              Text(tr("Verify all %@ sheets before clearing the recovery files.", record.pages))
              Button(tr("Stack verified")) {
                jobs.proceed(.assembled, from: record)
              }.buttonStyle(.borderedProminent)
            }
          }.frame(maxWidth: .infinity, alignment: .leading).padding(4)
        }
        if !owner.error.isEmpty { Text(owner.error).foregroundStyle(.red).lineLimit(3) }
        Divider()
        HStack {
          Button(tr("Refresh Queue")) { Task { await jobs.refreshJobs(manual: true) } }
          if jobs.checkingJobs || owner.busy { ProgressView().controlSize(.small) }
          Spacer()
          Button(tr("Close")) { dismiss() }.keyboardShortcut(.cancelAction)
        }
      }
    }.frame(width: 560, height: 510).padding(20).monospacedDigit()
      .disabled(owner.busy || jobs.checkingJobs)
      .onChange(of: jobs.continuationAction) { _, _ in verified = false }
      .onChange(of: owner.back?.taskID) { _, id in if id != task { dismiss() } }
  }

  @ViewBuilder private func instructions(
    _ record: RecoveryStore.Record, _ files: PrintFiles, _ work: RecoveryStore.Work
  ) -> some View {
    Text(work.pass.label).font(.headline)
    if let sheet = work.repair {
      Text(tr("Replacement sheet")).bold()
      FrozenSheet(record: record, files: files, sheet: sheet)
      if work.pass == .first {
        Text(
          tr(
            "Set the main stack aside. Discard any failed replacement. Load one new sheet, even for a blank side."
          ))
      } else {
        if let attempt = record.activeAttempt {
          Button(tr("First side unusable · Isolate and start again")) {
            owner.jobs.proceed(.review(attempt.id, good: false), from: record)
          }
        }
        Text(tr("Reload only the replacement sheet."))
        ReloadDiagram(direction: record.request.options.reloadDirection)
      }
    } else {
      Text(record.nextLabel(work))
      if work.pass == .first {
        Text(
          tr(
            "Load fresh sheets. Stack later output on top of earlier output before turning the stack over."
          ))
      } else if record.latest(.second) == nil {
        Text(
          tr(
            "Combine the first pass in output order, later batches on top. Leave replacements out.")
        )
        ReloadDiagram(direction: record.request.options.reloadDirection)
      } else {
        Text(
          tr(
            "Reload only the corresponding first-pass sheets in pickup order. Never substitute blank paper. Place new output on top."
          ))
      }
      if !record.isolated.isEmpty {
        Text(
          tr(
            "Keep rebuilt sheets separate. Skip original positions %@.",
            record.isolated.compactMap { record.position($0, work.pass) }.sorted()
              .map { String($0 + 1) }.joined(separator: ", ")))
      }
    }
  }
}

private struct CheckpointEntry: View {
  let record: RecoveryStore.Record
  let files: PrintFiles
  let pass: TrackedJob.Pass
  let submit: (RecoveryStore.Checkpoint) -> Void
  @State private var count = ""
  @State private var damage = ""
  @State private var kept = ""
  @State private var verified = false

  private func positions(_ text: String) -> [Int]? {
    if text.isEmpty { return [] }
    var result = [Int]()
    for part in text.replacingOccurrences(of: "，", with: ",").split(
      separator: ",", omittingEmptySubsequences: false)
    {
      guard let n = Int(part.trimmingCharacters(in: .whitespaces)), (1...record.pages).contains(n)
      else { return nil }
      result.append(n - 1)
    }
    return result
  }

  private var proposed: RecoveryStore.Checkpoint? {
    guard let k = Int(count), let damaged = positions(damage), let good = positions(kept)
    else { return nil }
    return try? record.checkpoint(prefix: k, damaged: damaged, kept: good)
  }

  var body: some View {
    Text(pass.label + " · " + tr("Original execution positions 1–%@", record.pages)).font(.headline)
    Text(
      tr(
        "Count from the start of this pass, including earlier batches. Stop before a jam, partial sheet or gap. If unsure, stop here."
      ))
    if !record.isolated.isEmpty {
      Text(
        tr(
          "Keep rebuilt sheets separate. Skip original positions %@.",
          record.isolated.compactMap { record.position($0, pass) }.sorted()
            .map { String($0 + 1) }.joined(separator: ", ")))
    }
    Text(tr("Verified through position %@–%@", record.prefix(pass), record.pages))
    TextField(tr("Last verified position (0 if none)"), text: $count)
    TextField(tr("Damaged positions, separated by commas (optional)"), text: $damage)
    TextField(
      tr("Verified good positions after damage, separated by commas (optional)"), text: $kept)
    if let check = proposed {
      preview(check)
      Toggle(
        tr(
          "I verified the continuous output and orientation, isolated all waste and checked every listed position."
        ), isOn: $verified)
      Button(tr("Save checkpoint")) { submit(check) }
        .buttonStyle(.borderedProminent).disabled(!verified)
        .onChange(of: check) { _, _ in verified = false }
        .onDisappear { verified = false }
    } else {
      Text(
        tr(
          "Enter valid original positions. No duplicates, overlap, unknown gaps or backward progress."
        )
      )
      .foregroundStyle(.secondary)
    }
  }

  @ViewBuilder private func preview(_ check: RecoveryStore.Checkpoint) -> some View {
    let preview = previewRecord(check)
    if let work = preview.remaining(pass) {
      Text(preview.nextLabel(work)).bold()
    } else {
      Text(tr("No remaining sheets in this pass.")).bold()
    }
    LazyVStack(alignment: .leading) {
      ForEach(check.isolated, id: \.self) { sheet in
        FrozenSheet(record: record, files: files, sheet: sheet)
      }
    }
  }

  private func previewRecord(_ check: RecoveryStore.Checkpoint) -> RecoveryStore.Record {
    var result = record
    try? result.confirm(check)
    return result
  }
}

extension RecoveryStore.Record {
  fileprivate func sheetLabel(_ id: DuplexPlanner.SheetID) -> String {
    let index = position(id, .second) ?? 0
    return tr(
      "Copy %@ · File %@ · Sheet %@ · Final position %@", id.copy, id.document + 1,
      id.number, pages - index)
  }
  fileprivate func nextLabel(_ work: RecoveryStore.Work) -> String {
    let sheet = sheetID(work.first, work.pass)
    let item = sheets[ordinal(work.first, work.pass) % sheets.count]
    let face = work.pass == .first ? item.back : item.front
    let content =
      face.isPadding
      ? tr("Blank padding")
      : tr("Original pages in slot order") + " "
        + face.cells.map { $0.map { String($0 + 1) } ?? "—" }.joined(separator: ", ")
    var ranges = [String]()
    var start = work.first
    for end in work.excluded + [work.range.upperBound] {
      if end > start { ranges.append(end == start + 1 ? String(end) : "\(start + 1)–\(end)") }
      start = end + 1
    }
    return tr("Next position %@ · %@ sheets remaining", work.first + 1, work.count)
      + "\n" + tr("Print positions · %@", ranges.joined(separator: ", "))
      + "\n" + sheetLabel(sheet) + "\n" + content
  }
}

private struct FrozenSheet: View {
  let record: RecoveryStore.Record
  let files: PrintFiles
  let sheet: DuplexPlanner.SheetID

  var body: some View {
    HStack {
      ForEach([TrackedJob.Pass.second, .first], id: \.self) { pass in
        if let index = record.position(sheet, pass) {
          VStack {
            FrozenThumbnail(file: pass == .first ? files.front : files.back, index: index)
            Text(pass == .first ? tr("Back") : tr("Front"))
          }
        }
      }
      Text(record.sheetLabel(sheet))
    }
  }
}

private struct FrozenThumbnail: View {
  let file: URL
  let index: Int
  @State private var image: NSImage?
  var body: some View {
    ZStack {
      Color.white
      if let image {
        Image(nsImage: image).resizable().scaledToFit()
      } else {
        ProgressView().controlSize(.small)
      }
    }.frame(width: 100, height: 120).shadow(radius: 1).task(id: index) {
      image = nil
      let result = await Task.detached(priority: .utility) { [file, index] in
        let document = PDFDocument(url: file)
        return withExtendedLifetime(document) {
          document?.page(at: index)?.thumbnail(of: CGSize(width: 200, height: 240), for: .mediaBox)
        }
      }.value
      if !Task.isCancelled { image = result }
    }
  }
}
