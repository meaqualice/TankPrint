import PDFKit
import SwiftUI
import UIKit

struct PrintReviewSheet: View {
  @ObservedObject var model: iPadModel
  let snapshot: ReviewSnapshot
  @Environment(\.dismiss) private var dismiss
  @State private var showOrder = false
  @State private var preflight: Preflight?

  var body: some View {
    let plan = snapshot.plan
    let o = plan.options
    NavigationStack {
      Form {
        Section(ui("目标打印机", "Target Printer")) {
          if let printer = snapshot.inputs.printer {
            LabeledContent(ui("名称", "Name"), value: printer.title)
          } else {
            Text(ui("未选择 AirPrint 打印机", "No AirPrint printer selected"))
              .foregroundStyle(.red)
          }
          LabeledContent(ui("连接状态", "Status"), value: snapshot.inputs.state.label)
          LabeledContent(
            ui("双面模式", "Duplex"),
            value: Options.duplex.indices.contains(o.duplex) ? Options.duplex[o.duplex] : ""
          )
          if let matched = model.airPrint.savedPrinter?.matchedPaperSummary {
            LabeledContent(ui("最近匹配纸张", "Last Matched Paper"), value: matched)
          }
        }

        Section(ui("打印计划", "Print Plan")) {
          LabeledContent(ui("文件数", "Files"), value: "\(snapshot.documentCount)")
          LabeledContent(ui("份数", "Copies"), value: "\(plan.copies)")
          LabeledContent(ui("总用纸张数", "Total Sheets"), value: "\(plan.sheets)")
          LabeledContent(
            ui("每趟张数", "Sheets per Pass"),
            value: snapshot.passSheets.map(String.init).joined(separator: " / ")
          )
          LabeledContent(ui("手动翻纸次数", "Manual Reloads"), value: "\(snapshot.reloads)")
          LabeledContent(ui("纸张", "Paper"), value: o.selectedPaper.label)
          LabeledContent(
            ui("方向", "Orientation"),
            value: o.landscape ? ui("横向", "Landscape") : ui("纵向", "Portrait")
          )
          LabeledContent(
            ui("颜色", "Color"),
            value: Options.colors.indices.contains(o.color) ? Options.colors[o.color] : ""
          )
          if plan.twoPass {
            Text(
              [
                plan.reverseFirst
                  ? ui("第一趟逆序打印", "First pass reversed")
                  : ui("第一趟默认顺序", "Default first-pass order"),
                plan.second.rotated
                  ? ui("第二趟旋转 180°", "Rotate second pass 180°")
                  : ui("第二趟不额外旋转", "No extra rotation"),
                plan.padding.label,
              ].joined(separator: " · ")
            )
            .font(.footnote)
            .foregroundStyle(.secondary)
          }
          if o.quality == 2 && [1, 2].contains(o.color) {
            Text(
              ui(
                "已选择 600 dpi 渲染，会显著增加准备时间与内存占用。",
                "600 dpi rasterization increases preparation time and peak memory."
              )
            )
            .font(.footnote)
            .foregroundStyle(.orange)
          }
          Label(
            ui(
              "提交前请确认进纸盒与出纸托盘容量；分批放纸时请保持取纸顺序一致。",
              "Check input and output tray capacity. Preserve pickup order when loading in batches."
            ),
            systemImage: "tray.full"
          )
          .font(.footnote)
          .foregroundStyle(.secondary)
        }

        if preflight == nil {
          ProgressView(ui("正在检查文件与设置…", "Checking files and settings…"))
        }
        if let preflight, !preflight.errors.isEmpty {
          Section(ui("无法提交的原因", "Blocking Issues")) {
            ForEach(preflight.errors, id: \.self) { message in
              Label(message, systemImage: "xmark.octagon.fill")
                .foregroundStyle(.red)
                .font(.footnote)
            }
          }
        }

        if let preflight, !preflight.warnings.isEmpty {
          Section(ui("提醒", "Warnings")) {
            ForEach(preflight.warnings, id: \.self) { message in
              Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.footnote)
            }
          }
        }

        if let preflight, !preflight.files.isEmpty {
          Section(ui("包含文件与页码", "Files & Pages")) {
            ForEach(preflight.files, id: \.self) { item in
              Text(item).font(.footnote)
            }
          }
        }

        if !plan.first.isEmpty {
          Section {
            DisclosureGroup(ui("查看实际出纸顺序", "View Actual Print Order"), isExpanded: $showOrder) {
              if showOrder {
                iPadExecutionPreview(snapshot: snapshot, cache: model.document.previewCache)
              }
            }
          }
        }

        Section {
          Button {
            model.queueSystemSheetAfterReviewDismiss(snapshot)
            dismiss()
          } label: {
            Label(
              ui("使用系统 AirPrint 面板打印…", "Print via System AirPrint Panel…"),
              systemImage: "printer.badge.fill"
            )
          }
          .disabled(plan.twoPass || preflight?.errors.isEmpty != true || snapshot.inputs != model.reviewInputs || model.busy)
          Text(plan.twoPass
            ? ui("两趟任务请使用右上角直连提交，以锁定打印机并保存恢复记录。",
              "Use direct submission for two passes to lock the printer and save recovery.")
            : ui("PDF 已包含全部份数。请在系统面板中保持 1 份、全部页面，并核对打印机与双面设置。",
              "All copies are included. Keep 1 copy and all pages. Verify printer and duplex settings."))
          .font(.caption)
          .foregroundStyle(.secondary)
        }
      }
      .navigationTitle(ui("打印前复核", "Review Before Printing"))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(ui("取消", "Cancel")) { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button {
            model.queuePrintAfterReviewDismiss(snapshot)
            dismiss()
          } label: {
            Text(ui("提交至 AirPrint", "Send to AirPrint"))
              .fontWeight(.semibold)
          }
          .disabled(preflight?.errors.isEmpty != true || snapshot.inputs != model.reviewInputs || model.busy)
        }
      }
    }
    .task(id: model.reviewInputs) {
      preflight = nil
      guard model.reviewInputs == snapshot.inputs else {
        preflight = Preflight(failure: SubmissionBlock.changed.localizedDescription)
        return
      }
      do {
        let result = try await snapshot.airPrintPreflight()
        try Task.checkCancellation()
        guard model.reviewInputs == snapshot.inputs else { return }
        preflight = result
      } catch is CancellationError {
      } catch { if !Task.isCancelled { preflight = Preflight(failure: error.localizedDescription) } }
    }
  }
}

private struct iPadExecutionPreview: View {
  let snapshot: ReviewSnapshot
  let cache: PreviewCache
  @State private var second = false
  @State private var index = 0

  var body: some View {
    let count = snapshot.positions(second: second)
    VStack(alignment: .leading, spacing: 10) {
      if snapshot.plan.twoPass {
        Picker(ui("趟次", "Pass"), selection: $second) {
          Text(ui("第一趟", "First pass")).tag(false)
          Text(ui("第二趟", "Second pass")).tag(true)
        }
        .pickerStyle(.segmented)
        .onChange(of: second) { _, _ in index = 0 }
      }
      if count > 0, let item = snapshot.position(min(index, count - 1), second: second) {
        let face = item.step.face
        HStack(alignment: .top, spacing: 14) {
          ImposedThumbnail(request: item.preview, cache: cache)
            .id(item.preview.key)
            .frame(width: 96, height: 120)
          VStack(alignment: .leading, spacing: 6) {
            Stepper(
              ui("第 \(index + 1) / \(count) 位", "Position \(index + 1) of \(count)"),
              value: $index,
              in: 0...(count - 1)
            )
            Text(
              ui(
                "第 \(item.copy) 份 · 文件第 \(item.step.id.number) 张 · \(item.step.side == .front ? "正面" : "背面")",
                "Copy \(item.copy) · Sheet \(item.step.id.number) · \(item.step.side == .front ? "Front" : "Back")"
              )
            )
            .font(.footnote)
            Text(snapshot.docs[face.doc].name)
              .font(.caption)
              .foregroundStyle(.secondary)
              .lineLimit(2)
            if face.isPadding {
              Text(ui("补白面", "Blank padding") + " · " + snapshot.plan.padding.label)
                .font(.caption)
                .foregroundStyle(.secondary)
            } else {
              Text(
                ui("原稿页：", "Pages: ")
                  + face.cells.map { $0.map { String($0 + 1) } ?? "—" }.joined(separator: ", ")
              )
              .font(.caption)
              .foregroundStyle(.secondary)
            }
            Text(ui("旋转：\(face.rotate ? "180°" : "0°")", "Rotation: \(face.rotate ? "180°" : "0°")"))
              .font(.caption2)
              .foregroundStyle(.tertiary)
          }
        }
      }
    }
    .padding(.vertical, 6)
  }
}

struct AirPrintOutputConfirmationCard: View {
  @ObservedObject var model: iPadModel
  let pending: PendingBack
  let job: TrackedJob
  @State private var checkedUnknown = false

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Label(
        ui("请肉眼确认本趟全部纸张已完整出纸", "Visually confirm all sheets exited cleanly"),
        systemImage: "eye"
      )
      .font(.headline)

      Text(job.pass.label).font(.subheadline.bold())
      if let count = model.jobs.journal?.airPrintCounts(for: job.attemptID) {
        Text(ui(
          "本次预计 \(count.sheets) 张（补白 \(count.blanks) 面）· 整套 \(pending.sheets) 张",
          "This dispatch: \(count.sheets) sheets (\(count.blanks) padded sides) · Total: \(pending.sheets) sheets"
        )).font(.subheadline)
      }

      Text(
        ui(
          "AirPrint 不提供后台出纸计数。请亲自清点纸叠完整、顺序正确且无卡纸后再继续。",
          "AirPrint does not report physical sheet counts. Verify the stack is complete, in order, and jam-free before continuing."
        )
      )
      .font(.footnote)
      .foregroundStyle(.secondary)

      if job.number == 0 {
        Toggle(ui("已确认打印机停止出纸、没有待处理作业，并已核对本次纸叠。",
          "I verified output stopped, no job remains pending, and checked this stack."),
          isOn: $checkedUnknown)
        Label(
          ui(
            "上次提交未收到完整确认（可能中途切后台或重启）。请先确认设备是否已实际出纸，切勿盲目重发。",
            "The previous send did not receive final confirmation. Check physical output before taking action to avoid duplicates."
          ),
          systemImage: "exclamationmark.triangle.fill"
        )
        .font(.footnote)
        .foregroundStyle(.orange)
      }

      HStack(spacing: 12) {
        Button {
          model.confirmAirPrintPassExited(job)
        } label: {
          Label(ui("已全部完整出纸", "All Sheets Exited"), systemImage: "checkmark.circle.fill")
        }
        .buttonStyle(.borderedProminent)
        .disabled(model.busy || model.jobs.checkingJobs || (job.number == 0 && !checkedUnknown))

        Button(role: .destructive) {
          model.reportAirPrintPassInterrupted(job)
        } label: {
          Label(ui("卡纸 / 需断点续打", "Interrupted / Recover"), systemImage: "exclamationmark.circle")
        }
        .buttonStyle(.bordered)
        .disabled(model.busy || model.jobs.checkingJobs || (job.number == 0 && !checkedUnknown))
      }
    }
    .padding(.vertical, 4)
  }
}

struct iPadReloadDiagram: View {
  let direction: ReloadDirection

  var body: some View {
    HStack(spacing: 16) {
      let portrait = direction == .top
      ZStack {
        RoundedRectangle(cornerRadius: 4)
          .fill(Color(uiColor: .systemBackground))
          .shadow(radius: 2)
        RoundedRectangle(cornerRadius: 4)
          .stroke(Color.secondary, lineWidth: 1)
        if direction == .bookletLeft {
          Rectangle()
            .stroke(Color.secondary, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            .frame(width: 1)
        }
        Image(systemName: portrait ? "arrow.up" : "arrow.left")
          .font(.title2.bold())
          .foregroundStyle(Color.accentColor)
          .offset(x: portrait ? 0 : -30, y: portrait ? -30 : 0)
      }
      .frame(width: portrait ? 68 : 98, height: portrait ? 98 : 68)
      .frame(width: 106, height: 106)
      .accessibilityHidden(true)

      VStack(alignment: .leading, spacing: 6) {
        Text(ui("等待全部纸张出完并核对总张数（含补白）", "Wait for all sheets and check the count including padding."))
          .font(.subheadline.weight(.semibold))
        switch direction {
        case .top:
          Text(ui("将整叠纸翻面，空白面朝上，文字顶部先进入进纸口。", "Turn the entire stack over, blank side up. Feed the top edge first."))
            .font(.footnote)
        case .left:
          Text(ui("将整叠纸翻面，空白面朝上，左侧短边先进入进纸口。", "Turn the entire stack over, blank side up. Feed the left short edge first."))
            .font(.footnote)
        case .bookletLeft:
          Text(ui("保持对折前平铺，整叠翻面空白朝上，左侧短边先进入进纸口。", "Keep unfolded, turn over blank side up. Feed the left short edge first."))
            .font(.footnote)
        }
        Text(ui("保持整叠顺序，切勿逐张单独翻面。", "Keep the stack in order. Never flip individual sheets."))
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    }
  }
}

struct iPadReloadGuideSheet: View {
  @ObservedObject var model: iPadModel
  let task: UUID
  @State private var count = ""
  @State private var verified = false
  @State private var showDiscard = false
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      Form {
        if let pending = model.jobs.back, pending.taskID == task, let job = model.jobs.frontJob {
          let needsCheck = model.jobs.uncertainBack || job.state == .unknown

          Section(ui("本趟状态", "Pass Status")) {
            Text(job.pass.label + " · " + job.state.label).font(.headline)
            LabeledContent(ui("预计张数", "Expected Sheets"), value: "\(pending.sheets)")
            LabeledContent(
              ui("补白背面", "Padding Sides"),
              value: pending.blanks.map(String.init) ?? ui("未知", "Unknown")
            )
            if pending.paused {
              Text(ui("已暂停 · 纸张数量不符", "Paused · Sheet count mismatch"))
                .foregroundStyle(.orange)
            }
          }

          if pending.paused {
            Section(ui("排查数量异常", "Investigate Mismatch")) {
              Text(
                ui(
                  "请检查是否卡纸、缺纸或漏印补白页。在确认第一趟纸叠完整前，不要送入第二趟。",
                  "Check for jams, empty trays, or skipped blank pages. Do not reload until the stack is complete."
                )
              )
              .font(.footnote)
              TextField(ui("实际清点张数（选填）", "Sheets collected (optional)"), text: $count)
                .keyboardType(.numberPad)
              if pending.possibleBlankSkip(count) {
                Text(
                  ui(
                    "少出的张数恰好等于补白页数，请确认打印机是否跳过了空白页（可启用“补白微标记”）。",
                    "The shortfall matches the padding count. Check if the printer skipped blank pages (consider anti-skip marks)."
                  )
                )
                .font(.footnote)
                .foregroundStyle(.orange)
              }
              Button(ui("返回翻纸引导", "Return to Reload Guide")) {
                count = ""
                model.jobs.setQuantityMismatch(false, task: task)
              }
            }
          } else {
            Section(ui("翻纸与重新放纸方向", "Reload Orientation")) {
              iPadReloadDiagram(direction: pending.request.options.reloadDirection)
              Label(
                ui(
                  "确认进纸盒与出纸托盘容量；分批放纸时保持取纸顺序。",
                  "Check tray capacity and preserve pickup order."
                ),
                systemImage: "tray.full"
              )
              .font(.footnote)
              .foregroundStyle(.secondary)
            }

            Section {
              if needsCheck {
                Toggle(
                  ui(
                    "我已肉眼核对全部纸叠完整，且第二趟尚未发出。",
                    "I visually verified the complete stack and confirmed the second pass was not sent."
                  ),
                  isOn: $verified
                )
              }
              Button {
                model.continueSecondPass(task: task, manuallyVerified: verified)
                if model.busy { dismiss() }
              } label: {
                HStack {
                  Spacer()
                  Label(ui("继续打印第二趟", "Print Second Pass"), systemImage: "printer.fill")
                    .fontWeight(.semibold)
                  Spacer()
                }
              }
              .buttonStyle(.borderedProminent)
              .disabled(
                !job.state.allowsBack || model.jobs.checkingJobs || model.jobs.damagedRecovery
                  || model.jobs.backConflict || (needsCheck && !verified) || model.busy
              )
            }
          }

          if !model.errorText.isEmpty {
            Section {
              Text(model.errorText).foregroundStyle(.red).font(.footnote)
            }
          }

          Section {
            if !pending.paused {
              Button(ui("纸张数量不符 / 暂停", "Sheet Count Mismatch")) {
                verified = false
                model.jobs.setQuantityMismatch(true, task: task)
              }
            }
            Button(ui("刷新状态", "Refresh Status")) {
              verified = false
              Task { await model.jobs.refreshJobs(manual: true) }
            }
            Button(ui("放弃本地恢复任务", "Abandon Recovery Task"), role: .destructive) {
              showDiscard = true
            }
          }
        }
      }
      .navigationTitle(ui("翻纸引导", "Reload Guide"))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(ui("关闭", "Close")) { dismiss() }
        }
      }
      .onChange(of: model.jobs.frontJob?.state) { _, _ in verified = false }
      .alert(
        ui("确认放弃本地恢复记录？不会撤回已发送给打印机的任务。", "Discard local recovery? Already sent AirPrint jobs are unaffected."),
        isPresented: $showDiscard
      ) {
        Button(ui("放弃任务", "Abandon"), role: .destructive) {
          if model.jobs.back?.taskID == task {
            model.discardRecovery()
          }
          dismiss()
        }
        Button(ui("取消", "Cancel"), role: .cancel) {}
      }
    }
  }
}

struct iPadContinuationSheet: View {
  @ObservedObject var model: iPadModel
  let task: UUID
  @Environment(\.dismiss) private var dismiss
  @State private var verified = false

  var body: some View {
    let jobs = model.jobs
    NavigationStack {
      Form {
        if let record = jobs.journal, record.taskID == task, let pending = jobs.back {
          Section(ui("恢复任务", "Recovery Task")) {
            if let job = jobs.history.first(where: { $0.attemptID == record.activeAttempt?.id }) {
              Text(job.pass.label + " · " + job.state.label).font(.headline)
            }
            Text(
              ui(
                "共 \(record.pages) 张（冻结 PDF 已安全保留）",
                "\(record.pages) sheet(s) total (frozen PDFs preserved)"
              )
            )
            .font(.footnote)
            .foregroundStyle(.secondary)
          }

          switch jobs.continuationAction {
          case .wait:
            Section {
              Text(
                ui(
                  "请先在「任务与恢复」页确认上一趟是否已完整出纸或已中断。",
                  "First confirm in Tasks & Recovery whether the previous pass exited completely or was interrupted."
                )
              )
              .font(.footnote)
            }

          case .inspect(let pass, let attempt):
            iPadCheckpointEntry(record: record, files: pending.files, pass: pass) { check in
              jobs.proceed(.confirm(check), from: record)
            }
            .id(attempt)

          case .send(let work):
            Section(work.pass.label) {
              instructions(record, pending.files, work)
              Toggle(
                ui("我已核对纸张、取纸顺序和放纸方向。", "I verified the paper, pickup order, and orientation."),
                isOn: $verified
              )
              Button {
                model.proceedContinuation(.send(work), from: record)
                if model.busy { dismiss() }
              } label: {
                HStack {
                  Spacer()
                  Text(
                    work.repair == nil
                      ? ui("打印剩余纸张", "Print Remaining Sheets")
                      : ui("打印补打面", "Print Replacement Side")
                  )
                  .fontWeight(.semibold)
                  Spacer()
                }
              }
              .buttonStyle(.borderedProminent)
              .disabled(!verified || model.busy)
            }

          case .accept(let sheet, let attempt):
            Section(ui("核对补打纸张", "Inspect Replacement Sheet")) {
              iPadFrozenSheet(record: record, files: pending.files, sheet: sheet)
              Text(
                ui(
                  "请肉眼核对两面内容与方向均正确，暂勿插回主纸叠，等待最终装配。",
                  "Visually inspect both sides. Keep the replacement separate until final assembly."
                )
              )
              .font(.footnote)
              Button(ui("两面均正确", "Both Sides Correct")) {
                jobs.proceed(.review(attempt, good: true), from: record)
              }
              .buttonStyle(.borderedProminent)
              Button(ui("作废并重新补打", "Spoiled · Redo Replacement"), role: .destructive) {
                jobs.proceed(.review(attempt, good: false), from: record)
              }
            }

          case .assemble:
            Section(ui("最终装叠核对", "Final Assembly")) {
              Text(
                ui(
                  "将后续批次叠放在先前输出上方，保持首页朝上。",
                  "Place each later batch on top of earlier output, keeping the first page facing up."
                )
              )
              .font(.footnote)
              if !record.isolated.isEmpty {
                Text(
                  ui(
                    "按以下顺序从成品顶部计数插回补打页：",
                    "Insert replacements in this order counting from the top of the stack:"
                  )
                )
                .font(.footnote)
                ForEach(
                  record.isolated.sorted {
                    (record.position($0, .second) ?? 0) > (record.position($1, .second) ?? 0)
                  },
                  id: \.self
                ) { sheet in
                  Text(record.iPadSheetLabel(sheet)).font(.footnote.monospacedDigit())
                }
              }
              Text(
                ui(
                  "清理恢复文件前请核对全部 \(record.pages) 张。",
                  "Verify all \(record.pages) sheet(s) before clearing recovery files."
                )
              )
              .font(.footnote)
              Button(ui("纸叠核对完成", "Stack Verified")) {
                jobs.proceed(.assembled, from: record)
              }
              .buttonStyle(.borderedProminent)
            }
          }

          if !model.errorText.isEmpty {
            Section {
              Text(model.errorText).foregroundStyle(.red).font(.footnote)
            }
          }
        }
      }
      .navigationTitle(ui("断点续打与补打", "Recovery & Repair"))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(ui("关闭", "Close")) { dismiss() }
        }
        ToolbarItem(placement: .topBarTrailing) {
          Button {
            Task { await jobs.refreshJobs(manual: true) }
          } label: {
            Image(systemName: "arrow.clockwise")
          }
          .disabled(jobs.checkingJobs || model.busy)
        }
      }
      .onChange(of: jobs.continuationAction) { _, _ in verified = false }
      .onChange(of: jobs.back?.taskID) { _, id in
        if id != task { dismiss() }
      }
    }
  }

  @ViewBuilder
  private func instructions(
    _ record: RecoveryStore.Record, _ files: PrintFiles, _ work: RecoveryStore.Work
  ) -> some View {
    if let sheet = work.repair {
      Text(ui("补打单张", "Replacement Sheet")).font(.subheadline.weight(.semibold))
      iPadFrozenSheet(record: record, files: files, sheet: sheet)
      if work.pass == .first {
        Text(
          ui(
            "将主纸叠移开并丢弃损坏的补打纸，放入 1 张新纸（即使该面为空白页）。",
            "Set the main stack aside, discard spoiled paper, and load one new sheet (even for a blank side)."
          )
        )
        .font(.footnote)
      } else {
        if let attempt = record.activeAttempt {
          Button(ui("第一面损坏 · 作废并重打", "First Side Spoiled · Start Again"), role: .destructive) {
            model.jobs.proceed(.review(attempt.id, good: false), from: record)
          }
        }
        Text(ui("仅重新放入该张补打纸：", "Reload only the replacement sheet:"))
          .font(.footnote)
        iPadReloadDiagram(direction: record.request.options.reloadDirection)
      }
    } else {
      Text(record.iPadNextLabel(work)).font(.footnote.monospacedDigit())
      if work.pass == .first {
        Text(
          ui(
            "装入新纸，将新输出的批次叠放在先前输出上方后再翻面。",
            "Load fresh sheets. Stack later output on top of earlier output before turning over."
          )
        )
        .font(.footnote)
      } else if record.latest(.second) == nil {
        Text(
          ui(
            "按出纸顺序合拢第一趟纸叠（后续批次在上），暂时不要混入补打单张。",
            "Combine first-pass batches in output order (later on top). Leave replacements separate."
          )
        )
        .font(.footnote)
        iPadReloadDiagram(direction: record.request.options.reloadDirection)
      } else {
        Text(
          ui(
            "仅重新放入对应的第一趟纸张，切勿用白纸替代；新输出叠放在上方。",
            "Reload only the corresponding first-pass sheets. Never substitute blank paper. Place new output on top."
          )
        )
        .font(.footnote)
      }
      if !record.isolated.isEmpty {
        let skipped = record.isolated.compactMap { record.position($0, work.pass) }
          .sorted().map { String($0 + 1) }.joined(separator: ", ")
        Text(
          ui(
            "补打纸保持分离，跳过原执行位置：\(skipped)",
            "Keep rebuilt sheets separate. Skip original positions: \(skipped)"
          )
        )
        .font(.footnote)
        .foregroundStyle(.secondary)
      }
    }
  }
}

private struct iPadCheckpointEntry: View {
  let record: RecoveryStore.Record
  let files: PrintFiles
  let pass: TrackedJob.Pass
  let submit: (RecoveryStore.Checkpoint) -> Void

  @State private var count = ""
  @State private var damage = ""
  @State private var kept = ""
  @State private var verified = false

  private func positions(_ text: String) -> [Int]? {
    if text.trimmingCharacters(in: .whitespaces).isEmpty { return [] }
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
    guard let k = Int(count.trimmingCharacters(in: .whitespaces)),
      let damaged = positions(damage), let good = positions(kept)
    else { return nil }
    return try? record.checkpoint(prefix: k, damaged: damaged, kept: good)
  }

  var body: some View {
    Section(pass.label + " · " + ui("原执行位置 1–\(record.pages)", "Positions 1–\(record.pages)")) {
      Text(
        ui(
          "从本趟开头累计计数（含此前批次），停在卡纸、半张或缺口之前。若不确定，宁可少报。",
          "Count from the start of this pass (including earlier batches). Stop before any jam, partial sheet, or gap."
        )
      )
      .font(.footnote)
      if !record.isolated.isEmpty {
        let skipped = record.isolated.compactMap { record.position($0, pass) }
          .sorted().map { String($0 + 1) }.joined(separator: ", ")
        Text(
          ui("补打纸保持分离，跳过原位置：\(skipped)", "Skip isolated original positions: \(skipped)")
        )
        .font(.footnote)
        .foregroundStyle(.secondary)
      }
      Text(
        ui(
          "已确认至第 \(record.prefix(pass)) / \(record.pages) 张",
          "Verified through \(record.prefix(pass)) of \(record.pages)"
        )
      )
      .font(.caption)
      .foregroundStyle(.secondary)

      TextField(ui("最后确认完好的位置（无则填 0）", "Last verified position (0 if none)"), text: $count)
        .keyboardType(.numberPad)
      TextField(ui("损坏位置，逗号分隔（选填）", "Damaged positions, comma-separated (optional)"), text: $damage)
        .keyboardType(.numbersAndPunctuation)
      TextField(ui("损坏后仍完好的位置，逗号分隔（选填）", "Good positions after damage (optional)"), text: $kept)
        .keyboardType(.numbersAndPunctuation)

      if let check = proposed {
        preview(check)
        Toggle(
          ui(
            "我已核对连续出纸与方向，已隔离所有废纸并检查每个标注位置。",
            "I verified continuous output and orientation, isolated all waste, and checked every listed position."
          ),
          isOn: $verified
        )
        Button(ui("保存检查点", "Save Checkpoint")) { submit(check) }
          .buttonStyle(.borderedProminent)
          .disabled(!verified)
          .onChange(of: check) { _, _ in verified = false }
      } else {
        Text(
          ui(
            "请输入有效的原执行位置，不得重复、重叠、留有未知缺口或回退。",
            "Enter valid original positions with no duplicates, overlap, unknown gaps, or backward progress."
          )
        )
        .font(.caption)
        .foregroundStyle(.secondary)
      }
    }
  }

  @ViewBuilder
  private func preview(_ check: RecoveryStore.Checkpoint) -> some View {
    var result = record
    let _ = try? result.confirm(check)
    if let work = result.remaining(pass) {
      Text(result.iPadNextLabel(work)).font(.footnote.weight(.semibold).monospacedDigit())
    } else {
      Text(ui("本趟已无剩余纸张。", "No remaining sheets in this pass."))
        .font(.footnote.weight(.semibold))
    }
    ForEach(check.isolated, id: \.self) { sheet in
      iPadFrozenSheet(record: record, files: files, sheet: sheet)
    }
  }
}

extension RecoveryStore.Record {
  fileprivate func iPadSheetLabel(_ id: DuplexPlanner.SheetID) -> String {
    let index = position(id, .second) ?? 0
    return ui(
      "第 \(id.copy) 份 · 文件 \(id.document + 1) · 第 \(id.number) 张 · 成品第 \(pages - index) 位",
      "Copy \(id.copy) · File \(id.document + 1) · Sheet \(id.number) · Final #\(pages - index)"
    )
  }

  fileprivate func iPadNextLabel(_ work: RecoveryStore.Work) -> String {
    let sheet = sheetID(work.first, work.pass)
    let item = sheets[ordinal(work.first, work.pass) % sheets.count]
    let face = work.pass == .first ? item.back : item.front
    let content =
      face.isPadding
      ? ui("补白面", "Blank padding")
      : ui("原稿页 ", "Original pages ")
        + face.cells.map { $0.map { String($0 + 1) } ?? "—" }.joined(separator: ", ")
    var ranges = [String]()
    var start = work.first
    for end in work.excluded + [work.range.upperBound] {
      if end > start { ranges.append(end == start + 1 ? String(end) : "\(start + 1)–\(end)") }
      start = end + 1
    }
    return ui(
      "下一位置 \(work.first + 1) · 剩余 \(work.count) 张\n打印位置：\(ranges.joined(separator: ", "))\n\(iPadSheetLabel(sheet))\n\(content)",
      "Next position \(work.first + 1) · \(work.count) remaining\nPrint positions: \(ranges.joined(separator: ", "))\n\(iPadSheetLabel(sheet))\n\(content)"
    )
  }
}

private struct iPadFrozenSheet: View {
  let record: RecoveryStore.Record
  let files: PrintFiles
  let sheet: DuplexPlanner.SheetID

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 12) {
        ForEach([TrackedJob.Pass.second, .first], id: \.self) { pass in
          if let index = record.position(sheet, pass) {
            VStack(spacing: 3) {
              iPadFrozenThumbnail(file: pass == .first ? files.front : files.back, index: index)
              Text(pass == .first ? ui("背面", "Back") : ui("正面", "Front"))
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
          }
        }
      }
      Text(record.iPadSheetLabel(sheet))
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)
    }
  }
}

private struct iPadFrozenThumbnail: View {
  let file: URL
  let index: Int
  @State private var image: UIImage?

  var body: some View {
    ZStack {
      Color.white
      if let image {
        Image(uiImage: image).resizable().scaledToFit().padding(2)
      } else {
        ProgressView().controlSize(.small)
      }
    }
    .frame(width: 84, height: 102)
    .clipShape(RoundedRectangle(cornerRadius: 5))
    .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.secondary.opacity(0.25)))
    .task(id: "\(file.path)-\(index)") {
      image = nil
      let result = await Task.detached(priority: .utility) { [file, index] in
        autoreleasepool {
          let document = PDFDocument(url: file)
          return withExtendedLifetime(document) {
            document?.page(at: index)?.thumbnail(
              of: CGSize(width: 168, height: 204), for: .mediaBox)
          }
        }
      }.value
      if !Task.isCancelled { image = result }
    }
  }
}

struct TasksAndRecoveryView: View {
  @ObservedObject var model: iPadModel
  @State private var showDiscardAlert = false

  var body: some View {
    NavigationStack {
      List {
        Section(ui("锁定的 AirPrint 打印机", "Locked AirPrint Printer")) {
          if let printer = model.device.printer {
            LabeledContent(ui("名称", "Name"), value: printer.title)
            LabeledContent(ui("状态", "Status"), value: model.device.deviceState.label)
            LabeledContent(
              ui("自动双面", "Auto Duplex"),
              value: model.airPrint.savedPrinter?.supportsDuplex == true
                ? ui("支持", "Supported") : ui("不支持（使用手动双面）", "Not supported (manual duplex)")
            )
            if let matched = model.airPrint.savedPrinter?.matchedPaperSummary {
              LabeledContent(ui("匹配纸张", "Matched Paper"), value: matched)
            }
          } else {
            Text(ui("尚未选择 AirPrint 打印机。", "No AirPrint printer selected."))
              .foregroundStyle(.secondary)
          }

          HStack {
            Button {
              model.pickPrinter()
            } label: {
              Label(
                model.device.printer == nil
                  ? ui("选择 AirPrint 打印机", "Select AirPrint Printer")
                  : ui("更换打印机", "Change Printer"),
                systemImage: "printer"
              )
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.busy)

            if model.device.printer != nil {
              Button {
                model.refreshPrinter()
              } label: {
                Label(ui("刷新", "Refresh"), systemImage: "arrow.clockwise")
              }
              .buttonStyle(.bordered)
              .disabled(model.device.refreshing)
            }
          }
        }

        if model.jobs.back != nil || model.jobs.damagedRecovery {
          Section(ui("当前双面任务与恢复", "Active Duplex Task & Recovery")) {
            if !model.errorText.isEmpty { Text(model.errorText).foregroundStyle(.red) }
            if model.jobs.damagedRecovery {
              Label(model.jobs.recoveryWarning, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            } else if model.jobs.backConflict {
              Label(
                ui(
                  "已保存的打印机身份或任务状态冲突（可能因 DHCP/地址变更）。请先核对已出纸张后再决定是否放弃。",
                  "The saved printer identity or task state conflicts (e.g. URL/DHCP change). Check physical sheets before abandoning."
                ),
                systemImage: "exclamationmark.octagon.fill"
              )
              .foregroundStyle(.red)
            } else if let pending = model.jobs.back {
              if pending.request.airPrintReverse == nil {
                Text(ui("旧任务未记录倒序补偿。请按原任务的设置选择一次，确认后不会自动发送。",
                  "Legacy job. Choose the original reversal setting. No pages will be sent."))
                Button(ui("原任务开启补偿", "Compensation was on")) {
                  model.jobs.pinAirPrintOrder(true, task: pending.taskID)
                }.buttonStyle(.bordered).disabled(model.busy || model.jobs.checkingJobs)
                Button(ui("原任务关闭补偿", "Compensation was off")) {
                  model.jobs.pinAirPrintOrder(false, task: pending.taskID)
                }.buttonStyle(.bordered).disabled(model.busy || model.jobs.checkingJobs)
              } else if let active = model.activeConfirmationJob {
                AirPrintOutputConfirmationCard(model: model, pending: pending, job: active)
                  .id(active.id)
              } else if let front = model.jobs.frontJob {
                Text(front.pass.label + " · " + front.state.label).font(.headline)
                if let back = model.jobs.backJob {
                  Text(back.pass.label + " · " + back.state.label)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                }
              }

              if pending.request.airPrintReverse != nil, model.activeConfirmationJob == nil,
                !model.jobs.continuing, !model.jobs.backConflict,
                let front = model.jobs.frontJob,
                front.state.allowsBack, model.jobs.backJobID == nil
              {
                Button {
                  model.showReloadGuide = true
                } label: {
                  Label(ui("打开翻纸引导…", "Open Reload Guide…"), systemImage: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.busy)
              }

              if pending.request.airPrintReverse != nil, model.activeConfirmationJob == nil,
                !model.jobs.backConflict, model.jobs.continuing || model.jobs.continuationAction != .wait
              {
                Button {
                  model.showContinuationGuide = true
                } label: {
                  Label(ui("断点续打 / 单张补打…", "Recover / Repair Sheets…"), systemImage: "wrench.and.screwdriver")
                }
                .buttonStyle(.bordered)
                .disabled(model.busy)
              }

              if pending.request.airPrintReverse != nil, let retryable = model.jobs.history.first(where: { model.jobs.canRetry($0) }) {
                Button {
                  model.retryJob(retryable.id)
                } label: {
                  Label(retryable.retryLabel, systemImage: "arrow.clockwise.circle")
                }
                .buttonStyle(.bordered)
                .disabled(model.busy)
              }
            }

            Button(ui("放弃并清理本地恢复记录", "Abandon & Clear Local Recovery"), role: .destructive) {
              showDiscardAlert = true
            }
            .disabled(model.busy)
          }
        }

        Section(ui("最近本地发送记录", "Recent Dispatches")) {
          if model.jobs.history.isEmpty {
            Text(ui("暂无记录。", "No recent dispatches."))
              .foregroundStyle(.secondary)
          } else {
            ForEach(model.jobs.history) { job in
              VStack(alignment: .leading, spacing: 3) {
                HStack {
                  Text(
                    (job.replacement ? ui("补打 · ", "Repair · ") : "") + job.pass.label
                  )
                  .font(.subheadline.weight(.medium))
                  Spacer()
                  Text(job.state.label)
                    .font(.caption)
                    .foregroundStyle(job.state == .completed ? .green : .secondary)
                }
                Text(job.date.formatted(date: .omitted, time: .standard))
                  .font(.caption2)
                  .foregroundStyle(.tertiary)
                if job.taskID == nil, job.state == .processing || job.state == .submitted {
                  HStack(spacing: 10) {
                    Button(ui("已确认出纸", "Confirm Output")) {
                      model.confirmAirPrintPassExited(job)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(model.busy)
                  }
                  .padding(.top, 2)
                }
              }
            }
          }
        }
      }
      .navigationTitle(ui("任务与恢复", "Tasks & Recovery"))
      .alert(
        ui("确认放弃本地恢复记录？不会撤回已发送给打印机的任务。", "Discard local recovery? Already sent AirPrint jobs are unaffected."),
        isPresented: $showDiscardAlert
      ) {
        Button(ui("放弃任务", "Abandon"), role: .destructive) {
          model.discardRecovery()
        }
        Button(ui("取消", "Cancel"), role: .cancel) {}
      }
    }
  }
}
