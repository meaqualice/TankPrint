import SwiftUI

struct PresetsView: View {
  @ObservedObject var model: iPadModel
  @State private var showNewPreset = false
  @State private var editingPreset: Preset?
  @State private var showBackupWarning = false

  var body: some View {
    NavigationStack {
      List {
        Section {
          ForEach(model.presets) { preset in
            HStack(spacing: 12) {
              Image(systemName: preset.symbol)
                .foregroundStyle(Color.accentColor)
                .frame(width: 24)
              VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                  Text(preset.displayName).font(.body)
                  if preset.name == model.defaultName {
                    Text(ui("默认", "Default"))
                      .font(.caption2.weight(.medium))
                      .padding(.horizontal, 6)
                      .padding(.vertical, 1)
                      .background(Color.accentColor.opacity(0.15), in: Capsule())
                  }
                }
                Text(presetSummary(preset.settings))
                  .font(.caption)
                  .foregroundStyle(.secondary)
              }
              Spacer()
              Button(ui("应用", "Apply")) {
                model.usePreset(preset)
              }
              .buttonStyle(.bordered)
            }
            .swipeActions(edge: .trailing) {
              Button(role: .destructive) {
                if model.presets.count > 1 {
                  model.presets.removeAll { $0.name == preset.name }
                  if model.defaultName == preset.name, let first = model.presets.first {
                    model.defaultName = first.name
                  }
                }
              } label: {
                Label(ui("删除", "Delete"), systemImage: "trash")
              }
              .disabled(model.presets.count <= 1)

              Button {
                editingPreset = preset
              } label: {
                Label(ui("编辑", "Edit"), systemImage: "pencil")
              }
              .tint(.blue)
            }
            .swipeActions(edge: .leading) {
              Button {
                model.defaultName = preset.name
              } label: {
                Label(ui("设为默认", "Set Default"), systemImage: "star")
              }
              .tint(.orange)

              Button {
                model.duplicatePreset(preset)
              } label: {
                Label(ui("复制", "Duplicate"), systemImage: "doc.on.doc")
              }
              .tint(.teal)
            }
          }
          .onMove { from, to in
            model.presets.move(fromOffsets: from, toOffset: to)
          }
        }
      }
      .navigationTitle(tr("Presets"))
      .toolbar {
        ToolbarItemGroup(placement: .topBarLeading) {
          EditButton()
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
          Menu {
            Button {
              model.showPresetImporter = true
            } label: {
              Label(ui("导入 JSON 预设", "Import JSON Presets"), systemImage: "square.and.arrow.down")
            }
            Button {
              showBackupWarning = true
            } label: {
              Label(ui("导出 JSON 预设", "Export JSON Presets"), systemImage: "square.and.arrow.up")
            }
          } label: {
            Image(systemName: "ellipsis.circle")
          }
          Button {
            showNewPreset = true
          } label: {
            Label(ui("新建预设", "New Preset"), systemImage: "plus")
          }
        }
      }
      .presetBackupWarning(isPresented: $showBackupWarning) { model.preparePresetExport() }
      .sheet(isPresented: $showNewPreset) {
        PresetEditorSheet(
          model: model,
          initial: Preset(name: "", settings: model.document.o),
          originalName: nil
        )
      }
      .sheet(item: $editingPreset) { preset in
        PresetEditorSheet(model: model, initial: preset, originalName: preset.name)
      }
    }
  }

  private func presetSummary(_ o: Options) -> String {
    let color = Options.colors.indices.contains(o.color) ? Options.colors[o.color] : ""
    let mode =
      o.booklet ? ui("小册子", "Booklet") : "\(o.up)-up"
    let paper = o.selectedPaper.label
    return "\(paper) · \(mode) · \(color)"
  }
}

struct PresetEditorSheet: View {
  @ObservedObject var model: iPadModel
  @Environment(\.dismiss) private var dismiss
  @State private var item: Preset
  @State private var replaceWithCurrent = false
  @State private var validationError: String?
  let originalName: String?

  init(model: iPadModel, initial: Preset, originalName: String?) {
    self.model = model
    self._item = State(initialValue: initial)
    self.originalName = originalName
  }

  var body: some View {
    NavigationStack {
      Form {
        Section(ui("名称", "Name")) {
          TextField(tr("Preset name"), text: $item.name)
        }
        Section(ui("图标", "Icon")) {
          LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 12) {
            ForEach(Preset.icons, id: \.self) { icon in
              Button {
                item.icon = icon
              } label: {
                Image(systemName: icon)
                  .font(.title3)
                  .frame(maxWidth: .infinity, minHeight: 40)
                  .background(
                    item.symbol == icon
                      ? Color.accentColor.opacity(0.2) : Color(uiColor: .secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 8)
                  )
              }
              .buttonStyle(.plain)
            }
          }
        }
        if originalName != nil {
          Section {
            Toggle(tr("Replace settings with current print settings"), isOn: $replaceWithCurrent)
          }
        }
        if let validationError {
          Section {
            Text(validationError).foregroundStyle(.red).font(.footnote)
          }
        }
      }
      .navigationTitle(originalName == nil ? tr("Save as New Preset") : tr("Edit preset"))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(ui("取消", "Cancel")) { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button(ui("保存", "Save")) {
            var updated = item
            if replaceWithCurrent {
              updated.settings = model.document.o
            }
            do {
              try model.context.settings.storePreset(updated, replacing: originalName)
              dismiss()
            } catch {
              validationError = error.localizedDescription
            }
          }
        }
      }
    }
  }
}

struct SettingsView: View {
  @ObservedObject var model: iPadModel

  var body: some View {
    NavigationStack {
      Form {
        Section(ui("语言", "Language")) {
          Picker(ui("界面语言", "Interface Language"), selection: $model.language) {
            Text(ui("跟随系统", "System")).tag(AppLanguage.system)
            Text("简体中文").tag(AppLanguage.chinese)
            Text("English").tag(AppLanguage.english)
          }
        }

        Section(ui("测试样稿", "Test Charts")) {
          Button {
            model.loadTestChart(calibration: true)
          } label: {
            Label(ui("生成四页方向测试 PDF", "Generate 4-Page Orientation Chart"), systemImage: "doc.text")
          }
          Button {
            model.loadTestChart(calibration: false)
          } label: {
            Label(ui("生成灰阶与细线测试 PDF", "Generate Grayscale & Detail Chart"), systemImage: "circle.lefthalf.filled")
          }
        }

        Section(ui("诊断日志", "Diagnostics")) {
          DiagnosticPreviewButton(label: tr("Preview diagnostic copy…"), filename: "TankPrint-Diagnostics.txt",
                                  snapshot: model.diagnosticCopy)
          Button(role: .destructive) {
            model.clearDiagnosticLog()
          } label: {
            Label(ui("清空日志", "Clear Log"), systemImage: "trash")
          }
          Text(
            ui(
              "选机或连接失败时，请确认打印机已开机、与 iPad 位于同一局域网，在系统设置 → 隐私与安全性 → 本地网络中检查 TankPrint 的权限，再返回应用重试连接。无需关闭系统隐私防护。",
              "If selection or connection fails, check that the printer is on and on the same local network. Check TankPrint's permission in Settings → Privacy & Security → Local Network, then reconnect in the app. Do not disable system privacy protection."
            )
          )
          .font(.caption)
          .foregroundStyle(.secondary)
        }

        Section(ui("隐私", "Privacy")) {
          Text(ui("导入与排版在本机完成。打印会把内容交给您选择的打印机或系统 AirPrint；分享时接收方可以获取所选内容。", "Import and layout happen on-device. Printing sends content to the selected printer or system AirPrint, and sharing gives the recipient the selected content."))
            .font(.footnote).foregroundStyle(.secondary)
          NavigationLink(ui("隐私说明", "Privacy Notice")) { PadPrivacyNoticeView() }
            .accessibilityIdentifier("settings.privacy")
        }

        Section(ui("iPadOS v1 说明", "About iPadOS v1")) {
          LabeledContent(ui("版本", "Version"), value: Updates.installed)
          LabeledContent(
            ui("当前阶段", "Milestone"),
            value: ui("M4 测试分发准备", "M4 Distribution Preparation")
          )
          Text(
            ui(
              "DOCX 文档请先在 Word、Pages 或 WPS 中导出为 PDF 后导入。AirPrint 不提供后台出纸计数、纸盒与分辨率强控，手动双面请肉眼确认本趟全部纸张完整出纸后再翻面。",
              "Export DOCX files as PDF in Word, Pages, or WPS before importing. AirPrint does not provide remote sheet counts, tray or DPI controls; visually confirm all sheets exited before reloading manual duplex passes."
            )
          )
          .font(.footnote)
          .foregroundStyle(.secondary)
        }
      }
      .navigationTitle(ui("设置", "Settings"))
    }
  }
}
