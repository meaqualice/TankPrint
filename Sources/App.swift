import PDFKit
import SwiftUI
import UniformTypeIdentifiers

@main struct TankPrint: App {
  @StateObject private var s = Studio()
  var body: some Scene {
    Window("TankPrint", id: "studio") {
      StudioView(s: s)
        .onOpenURL { url in s.load([url], external: true) }
        .frame(minWidth: s.quick ? 705 : 900, minHeight: 620)
    }.defaultSize(width: 1060, height: 735)
      .commands {
        CommandGroup(replacing: .newItem) {
          Button("打开文件…") { s.open() }.keyboardShortcut("o").disabled(s.busy || s.back != nil)
        }
        CommandGroup(replacing: .printItem) {
          Button("打印…") { s.confirm = true }.keyboardShortcut("p").disabled(
            !s.canSubmit || s.busy || s.back != nil)
        }
      }
  }
}

final class FormState: ObservableObject {
  @Published var name = ""
  @Published var stopping = false
}
struct StudioView: View {
  @ObservedObject var s: Studio
  @StateObject private var form = FormState()
  let nav = ["文档打印", "打印预设", "打印任务", "打印机", "诊断工具", "设置"]
  let icons = [
    "doc.on.doc", "slider.horizontal.3", "list.bullet.rectangle", "printer", "waveform.path.ecg",
    "gearshape",
  ]
  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 0) {
        if !s.quick {
          List(selection: $s.tab) {
            Section("工作区") { ForEach(0..<3) { i in Label(nav[i], systemImage: icons[i]).tag(i) } }
            Section("设备") { ForEach(3..<6) { i in Label(nav[i], systemImage: icons[i]).tag(i) } }
          }.listStyle(.sidebar).frame(width: 156)
          Divider()
        }
        if s.tab == 0 || s.quick {
          preview
          Divider()
          settings.frame(width: s.quick ? 282 : 310)
        } else {
          other.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      }.disabled(s.busy || s.back != nil)
      Divider()
      HStack {
        if s.busy { ProgressView().controlSize(.small) }
        if s.back != nil {
          Label("等正面全部出纸，按校准方向放回整叠纸。确认后发送背面。", systemImage: "rectangle.portrait.rotate")
          Spacer()
          Button("放弃背面") { form.stopping = true }
          Button("已翻纸，打印背面") { s.printJob() }.buttonStyle(.borderedProminent)
        } else {
          Text(s.note).foregroundStyle(.secondary).lineLimit(2)
          Spacer()
          if s.tab == 0 || s.quick {
            Text(s.summary).monospacedDigit()
            if s.quick {
              Button("取消") {
                s.docs = []
                s.quick = false
                s.note = ""
              }
            }
            Button("导出 PDF…") { s.exportPDF() }.disabled(!s.canPrint)
            Button("打印…") { s.confirm = true }.buttonStyle(.borderedProminent).disabled(
              !s.canSubmit)
          }
        }
      }.disabled(s.busy).padding(14)
    }
    .task {
      s.refreshPrinters()
      while !Task.isCancelled {
        do { try await Task.sleep(for: .seconds(30)) } catch { return }
        s.refreshPrinters(automatic: true)
      }
    }
    .navigationTitle(s.quick ? "快速打印" : nav[s.tab])
    .toolbar {
      ToolbarItemGroup {
        Button {
          s.open()
        } label: {
          Label("打开", systemImage: "folder")
        }.disabled(s.busy || s.back != nil)
        if !s.quick {
          Button {
            s.showFiles = true
          } label: {
            Label("文件队列 (\(s.docs.count))", systemImage: "list.number")
          }.disabled(s.busy || s.back != nil)
        }
        Button(s.quick ? "控制中心" : "快速打印") {
          s.tab = 0
          s.quick.toggle()
        }
      }
    }
    .sheet(isPresented: $s.showFiles) { fileList }
    .alert(
      "TankPrint", isPresented: Binding(get: { !s.error.isEmpty }, set: { if !$0 { s.error = "" } })
    ) {
      Button("好") { s.error = "" }
    } message: {
      Text(s.error)
    }
    .alert("保存为新预设", isPresented: $s.savePreset) {
      TextField("预设名称", text: $form.name)
      Button("取消", role: .cancel) {}
      Button("保存") {
        let n = form.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if n.isEmpty || s.presets.contains(where: { $0.name == n }) {
          s.error = "请输入不重复的预设名称。"
          return
        }
        s.presets.append(Preset(name: n, settings: s.o))
      }
    }
    .alert("放弃尚未发送的背面？", isPresented: $form.stopping) {
      Button("放弃", role: .destructive) {
        s.back = nil
        s.note = "背面未发送"
      }
      Button("返回", role: .cancel) {}
    }
    .alert("发送至 \(s.printerTitle)？", isPresented: $s.confirm) {
      Button("取消", role: .cancel) {}
      Button("确认打印") { s.printJob() }
    } message: {
      Text(
        (s.pageMode == .ranges ? "页码范围：\(s.rangeText)\n" : "")
          + "\(s.summary) · 每面 \(s.o.up) 页\n\(Options.papers[s.o.paper]) · \(Options.colors[s.o.color]) · \(Options.duplex[s.o.duplex])\n\(s.queue) · \(s.deviceState.label)\n"
          + (s.deviceState == .unreachable ? "当前无法连接，任务可能留在系统队列。\n" : "")
          + (s.plan.backs.isEmpty ? "将提交真实打印任务。" : "将先发送正面。建议先用两张纸确认进纸方向与背面顺序。"))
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
        SheetPreview(
          doc: s.docs[f.doc], pages: s.only ? [f.pages[0]] : f.pages, options: s.o, zoom: s.zoom,
          edge: s.boundary
        )
        .id(PreviewID(id: s.docs[f.doc].id, pages: f.pages, options: s.o, only: s.only))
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
          "原稿第 \(PageRanges.label(f.pages)) 页 · 每面 \(s.o.up) 页"
            + (s.o.duplex == 0 || s.only
              ? "" : (!s.isBack ? " · 正面" : " · 背面"))
        ).foregroundStyle(.secondary)
      } else if let issue = s.rangeError {
        Spacer()
        Label(issue, systemImage: "doc.text.magnifyingglass").foregroundStyle(.secondary)
        Spacer()
      } else {
        Spacer()
        Image(systemName: "doc.badge.plus").font(.system(size: 48, weight: .light)).foregroundStyle(
          .tint)
        Text("拖入 Word、PDF 或图片").font(.title2)
        Text("DOCX（Word 或 LibreOffice）、PDF、JPEG、PNG、HEIC、TIFF").foregroundStyle(.secondary)
        HStack {
          Button("打开文件…") { s.open() }.buttonStyle(.borderedProminent)
          Button("查看 32 页样稿") { s.sample() }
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
  func pick(_ text: String, _ key: WritableKeyPath<Options, Int>, _ labels: [String]) -> some View {
    Picker(text, selection: $s.o[dynamicMember: key]) {
      ForEach(labels.indices, id: \.self) { i in Text(labels[i]).tag(i) }
    }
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
        Text(s.queue.isEmpty ? (s.refreshing ? "查找打印机…" : "未发现打印机") : "所选队列不可用").tag(s.queue)
      }
      ForEach(s.printers) { p in
        Text(p.title + (p.available ? "" : " · " + p.queueStatus) + (p.isDefault ? "（默认）" : ""))
          .tag(p.id)
      }
    } label: {
      Label("打印机", systemImage: "printer.fill")
    }
    .disabled(s.printers.isEmpty)
    .help(s.queue)
    HStack(spacing: 6) {
      Circle().fill(statusColor).frame(width: 8, height: 8)
      if let p = s.printer {
        Text(s.deviceState.label).font(.callout)
        if !p.available { Text(p.queueStatus).font(.caption).foregroundStyle(.orange) }
      } else {
        Text(s.refreshing ? "正在读取系统队列…" : "请在系统设置中检查打印机").font(.caption)
      }
      Spacer()
      Button {
        s.refreshPrinters()
      } label: {
        Image(systemName: "arrow.clockwise")
      }
      .buttonStyle(.borderless).disabled(s.refreshing).help("刷新打印机和在线状态")
    }
  }
  var settings: some View {
    Form {
      Section {
        printerControls
        Picker(
          "预设",
          selection: Binding(
            get: { s.selection },
            set: { n in if let p = s.presets.first(where: { $0.name == n }) { s.o = p.settings } })
        ) {
          if s.selection == "" { Text("自定义").tag("") }
          ForEach(s.presets) { p in Text(p.name).tag(p.name) }
        }
        Stepper("份数    \(s.copies)", value: $s.copies, in: 1...99)
        Picker("页码", selection: $s.pageMode) {
          Text("全部文件").tag(PageMode.all)
          Text("指定一页").tag(PageMode.single)
          Text("指定页码范围").tag(PageMode.ranges)
        }
        if s.pageMode == .ranges {
          TextField("范围", text: $s.rangeText, prompt: Text("2-5, 8, 11-13")).textFieldStyle(
            .roundedBorder)
          Text(s.docs.count > 1 ? "按队列连续编号，共 \(s.total) 页。重复页只打印一次。" : "共 \(s.total) 页，可用逗号分隔多个范围。")
            .font(.caption).foregroundStyle(.secondary)
          if let issue = s.rangeError { Text(issue).font(.caption).foregroundStyle(.red) }
        }
      }
      Section {
        pick("纸张", \.paper, Options.papers)
        pick("介质", \.medium, Options.media)
        pick("质量", \.quality, Options.quality)
        pick("颜色", \.color, Options.colors)
        if [1, 2].contains(s.o.color) {
          Text("请求单色输出，实际用墨待验证。").font(.caption).foregroundStyle(.secondary)
        }
      }
      Section {
        Picker("方向", selection: $s.o.landscape) {
          Text("纵向").tag(false)
          Text("横向").tag(true)
        }
        pick("单双面", \.duplex, Options.duplex)
      }
      Section {
        DisclosureGroup("高级设置", isExpanded: $s.advanced) {
          Picker("每面页数", selection: $s.o.up) {
            ForEach(Options.per, id: \.self) { n in Text("\(n) 页").tag(n) }
          }
          if s.o.up == 1 {
            pick("缩放", \.fit, ["适合页面", "原始尺寸", "填满页面"])
          } else {
            Picker("缩放", selection: Binding(get: { s.o.fit == 2 ? 2 : 0 }, set: { s.o.fit = $0 })) {
              Text("适合单格").tag(0)
              Text("填满单格").tag(2)
            }
          }
          pick("分辨率请求", \.resolution, ["自动", "300 dpi", "600 dpi", "1200 dpi"])
          pick("内容优化", \.optimize, ["自动", "文字", "图形", "图文混排", "照片"])
          pick("渲染意图", \.intent, ["自动", "感知"])
          Toggle("显示排版边界", isOn: $s.boundary)
          if s.o.resolution == 3 { Text("1200 dpi 仅为请求，URF 首选输入为 600 dpi。").font(.caption) }
        }
      }
      HStack {
        Button("存为预设…") {
          form.name = ""
          s.savePreset = true
        }
        Spacer()
        Button("恢复默认") { s.o = s.presets.first { $0.name == s.defaultName }?.settings ?? Options() }
      }
    }.formStyle(.grouped)
  }
  var fileList: some View {
    VStack {
      Text("打印顺序").font(.title2)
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
            Text("\(s.docs[i].document.pageCount) 页")
            Button {
              s.docs.swapAt(i, i - 1)
              s.index = 0
            } label: {
              Image(systemName: "arrow.up")
            }.disabled(i == 0)
            Button {
              s.docs.swapAt(i, i + 1)
              s.index = 0
            } label: {
              Image(systemName: "arrow.down")
            }.disabled(i + 1 == s.docs.count)
            Button {
              s.docs.remove(at: i)
              s.index = 0
            } label: {
              Image(systemName: "trash")
            }
          }
        }
      }
      HStack {
        Button("添加…") { s.open() }
        Spacer()
        Button("完成") { s.showFiles = false }.keyboardShortcut(.defaultAction)
      }
    }.padding().frame(width: 480, height: 360)
  }
  @ViewBuilder var other: some View {
    switch s.tab {
    case 1:
      List {
        ForEach(s.presets) { p in
          HStack {
            VStack(alignment: .leading) {
              Text(p.name).font(.headline)
              Text(
                "\(Options.colors[p.settings.color]) · \(Options.quality[p.settings.quality]) · 每面 \(p.settings.up) 页"
              ).foregroundStyle(.secondary)
            }
            Spacer()
            Button {
              s.defaultName = p.name
            } label: {
              Image(systemName: s.defaultName == p.name ? "star.fill" : "star")
            }.help("设为默认")
            if !Preset.standard.contains(where: { $0.name == p.name }) {
              Button {
                s.presets.removeAll { $0.name == p.name }
                if s.defaultName == p.name { s.defaultName = "日常文档" }
              } label: {
                Image(systemName: "trash")
              }
            }
            Button("应用") {
              s.o = p.settings
              s.tab = 0
            }
          }.padding(6)
        }
      }
    case 2:
      List {
        Text("当前队列 · \(s.printerTitle)")
        Text("本次会话的提交记录 · 出纸状态请查看系统打印队列").foregroundStyle(.secondary)
        ForEach(s.history.indices, id: \.self) { i in Text(s.history[i]).textSelection(.enabled) }
        Button("刷新系统队列") {
          s.attempt {
            s.report = try Spool.run("lpstat", ["-o", s.queue])
            if s.report.isEmpty { s.report = "没有待处理任务" }
          }
        }.disabled(s.printer == nil)
        Text(s.report).textSelection(.enabled)
      }
    case 3, 4:
      Form {
        Section("当前打印机") {
          printerControls
          Text(s.queue)
          Button("读取系统队列与打印选项") {
            s.attempt {
              s.report =
                try Spool.run("lpstat", ["-p", s.queue]) + "\n"
                + Spool.run("lpoptions", ["-p", s.queue, "-l"])
            }
          }.disabled(s.printer == nil)
          Text(s.report).textSelection(.enabled)
        }
        if s.tab == 4 {
          Section("离线检查") {
            Button("添加 32 页拼版测试样稿") { s.sample() }
            Button("导出诊断记录…") {
              let p = NSSavePanel()
              p.allowedContentTypes = [.plainText]
              p.nameFieldStringValue = "TankPrint-Diagnostics.txt"
              if p.runModal() == .OK, let u = p.url {
                s.attempt {
                  try
                    ([
                      "TankPrint 0.4", s.printerTitle, s.queue, s.deviceState.label,
                      "N-up: \(s.o.up)",
                    ] + s.o.arguments)
                    .joined(separator: "\n").write(to: u, atomically: true, encoding: .utf8)
                }
              }
            }
          }
          Section("拟提交的 CUPS 参数 · 未验证设备是否执行") {
            Text(s.o.arguments.joined(separator: "\n")).font(.system(.body, design: .monospaced))
              .textSelection(.enabled)
          }
        }
      }.formStyle(.grouped)
    default:
      Form {
        Section("DOCX 文档渲染") {
          Picker("首选引擎", selection: $s.engine) {
            ForEach(DocumentEngine.allCases, id: \.self) { v in Text(v.rawValue).tag(v) }
          }
          LabeledContent(
            "Microsoft Word",
            value: NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.microsoft.Word")
              == nil ? "未找到" : "已安装")
          LabeledContent("LibreOffice", value: LibreOffice.executable == nil ? "未找到" : "已安装")
          Text("设置仅影响下次导入。Word 转换失败时会询问是否使用 LibreOffice。不同引擎的排版可能有差异，打印前请核对分页。").font(.callout)
            .foregroundStyle(.secondary)
        }
        Section("手动双面") {
          Toggle("第二趟逆序打印", isOn: $s.reverse)
          Text("先用四页样稿试印。若第 1 页背面为第 4 页，请切换此项。短边装订会将背面旋转 180°。")
        }
        Section("系统打印入口") {
          Button("添加到 macOS 打印对话框的 PDF 菜单") { s.service() }
          Text("会在当前用户的 PDF Services 文件夹中创建应用别名。请先确定应用的存放位置。")
        }
        Section("打印预设") {
          Button("导出预设…") {
            let p = NSSavePanel()
            p.allowedContentTypes = [.json]
            p.nameFieldStringValue = "TankPrint.json"
            if p.runModal() == .OK, let u = p.url {
              s.attempt { try JSONEncoder().encode(s.presets).write(to: u, options: .atomic) }
            }
          }
          Button("导入预设（跳过重名）…") {
            let p = NSOpenPanel()
            p.allowedContentTypes = [.json]
            if p.runModal() == .OK, let u = p.url {
              s.attempt {
                let ps = try JSONDecoder().decode([Preset].self, from: Data(contentsOf: u))
                guard ps.allSatisfy({ $0.settings.valid && !$0.name.isEmpty }) else {
                  throw Problem("预设参数无效")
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

struct PreviewID: Hashable {
  let id: UUID, pages: [Int], options: Options, only: Bool
}
final class PreviewState: ObservableObject {
  @Published var page: PDFDocument?
  @Published var problem = ""
}
struct SheetPreview: View {
  let doc: Source, pages: [Int], options: Options, zoom: Double, edge: Bool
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
    }.task {
      do {
        let data = try Renderer.pdf([doc], [Face(0, pages)], options, preview: true)
        guard let pdf = PDFDocument(data: data) else { throw Problem("预览生成失败") }
        state.page = pdf
      } catch { state.problem = error.localizedDescription }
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
