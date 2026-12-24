import PDFKit
import SwiftUI

struct StudioCommands: Commands {
  let workspace: Workspace
  // Command validation can happen before SwiftUI publishes the newly
  // focused scene. Observe both sessions, including imports in Quick Print.
  @ObservedObject private var main: Studio
  @ObservedObject private var quick: Studio

  init(workspace: Workspace) {
    self.workspace = workspace
    main = workspace.main
    quick = workspace.quick
  }

  @FocusedObject private var active: Studio?
  @Environment(\.openWindow) private var openWindow
  // Re-resolve at invocation. During activation and menu tracking SwiftUI can
  // briefly lack a focused scene, or still reference the previous document.
  private var owner: Studio? {
    if let window = NSApp?.keyWindow ?? NSApp?.orderedWindows.first {
      if window === quick.sceneWindow { return quick }
      if window === main.sceneWindow { return main }
      if window.attachedSheet != nil || window.sheetParent != nil { return nil }
    }
    return active
  }
  var body: some Commands {
    let s = owner ?? main
    CommandGroup(replacing: .newItem) {
      Button(tr("Open Files…")) { (owner ?? workspace.main).open() }.keyboardShortcut("o").disabled(
        !s.idle)
      Button(tr("Quick Print")) {
        workspace.openQuick()
        openWindow(id: "quick")
      }
      .disabled(s.busy)
    }
    CommandGroup(replacing: .saveItem) {
      Button(tr("Export PDF…")) { owner?.exportPDF() }.keyboardShortcut("s")
        .disabled(!s.idle || !s.canPrint)
    }
    CommandGroup(after: .appInfo) {
      Button(tr("Check for Updates…")) {
        if workspace.main.quick { workspace.main.leaveQuick() }
        workspace.main.tab = 5
        openWindow(id: "studio")
        workspace.main.checkUpdates()
      }.disabled(!workspace.main.idle || workspace.main.checkingUpdate)
    }
    CommandGroup(replacing: .appSettings) {
      Button(tr("Settings")) {
        if workspace.main.quick { workspace.main.leaveQuick() }
        workspace.main.tab = 5
        openWindow(id: "studio")
      }.keyboardShortcut(",").disabled(!workspace.main.idle)
    }
    // The Print item uses AppKit target/action validation at dispatch time.
    CommandGroup(replacing: .printItem) { EmptyView() }
    CommandMenu(tr("Preview")) {
      Button(tr("Zoom in")) { owner?.magnify(0.25) }.keyboardShortcut("+")
      Button(tr("Zoom out")) { owner?.magnify(-0.25) }.keyboardShortcut("-")
      Button(tr("Fit to window")) { owner?.magnify(0) }.keyboardShortcut("0")
      Divider()
      Button(tr("Refresh printers and status")) {
        guard let s = owner else { return }
        s.refreshPrinters()
        Task { await s.refreshJobs(manual: true) }
      }.keyboardShortcut("r").disabled(!s.idle || s.refreshing)
    }
  }
}

// Use the key window's responder chain. A field editor owns arrows and spaces while typing.
struct PageKeys: NSViewRepresentable {
  let s: Studio
  class MonitorView: NSView {
    var token: Any?
    weak var session: Studio?
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if let window { session?.sceneWindow = window }
    }
  }
  func makeNSView(context: Context) -> MonitorView {
    let v = MonitorView()
    v.session = s
    v.token = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak v, weak s] e in
      guard let window = v?.window, window.isKeyWindow, e.window === window,
        window.attachedSheet == nil,
        let s, s.idle, s.tab == 0, !s.docs.isEmpty,
        s.handlePreviewKey(
          e.keyCode, modifiers: e.modifierFlags,
          editing: window.firstResponder is NSText || window.firstResponder is NSControl)
      else { return e }
      return nil
    }
    return v
  }
  func updateNSView(_ view: MonitorView, context: Context) {}
  static func dismantleNSView(_ view: MonitorView, coordinator: ()) {
    if let token = view.token { NSEvent.removeMonitor(token) }
  }
}

struct LargePreview: View {
  @ObservedObject var s: Studio
  var body: some View {
    VStack {
      let items = s.previewRequests()
      SheetPreview(
        cache: s.previewCache, requests: items, options: s.o, zoom: s.zoom, edge: s.boundary
      )
      .id(items.first?.key)
      HStack {
        Button {
          s.turn(-1)
        } label: {
          Image(systemName: "chevron.left")
        }
        .keyboardShortcut(.leftArrow, modifiers: []).disabled(s.index == 0)
        Text("\(s.index + 1) / \(s.faces.count)").monospacedDigit()
        Button {
          s.turn(1)
        } label: {
          Image(systemName: "chevron.right")
        }
        .keyboardShortcut(.rightArrow, modifiers: []).disabled(s.index + 1 >= s.faces.count)
        Spacer()
        Button(tr("Done")) { s.showLargePreview = false }.keyboardShortcut(.space, modifiers: [])
      }
    }.padding().frame(minWidth: 560, idealWidth: 780, minHeight: 480, idealHeight: 650)
  }
}

struct LayoutControls: View {
  @ObservedObject var s: Studio
  var body: some View {
    Picker(tr("Layout"), selection: Binding(get: { s.o.layout.mode }, set: { s.changeMode($0) })) {
      Text(tr("Grid")).tag(Layout.Mode.grid)
      Text(tr("Repeat page")).tag(Layout.Mode.repeatPage)
      Text(tr("Booklet")).tag(Layout.Mode.booklet)
    }
    if s.o.booklet {
      Text(
        tr("Fold in half. Landscape, short edge. Each file is padded to a multiple of four pages.")
      )
      .font(.caption).foregroundStyle(.secondary)
    } else {
      Picker(tr("Pages per side"), selection: $s.o.up) {
        ForEach(Options.per.filter { $0 > 1 || s.o.layout.mode == .grid }, id: \.self) { n in
          Text(tr("Pages per side count", n)).tag(n)
        }
      }
      if s.o.up > 1 && s.o.layout.mode == .grid {
        Picker(tr("Page order"), selection: $s.o.layout.columnFirst) {
          Text(tr("By row")).tag(false)
          Text(tr("By column")).tag(true)
        }
      }
    }
    Toggle(tr("Print cell borders"), isOn: $s.o.layout.border)
    if s.o.up > 1 {
      Toggle(
        tr("Custom spacing"),
        isOn: Binding(get: { s.o.layout.gap != nil }, set: { s.o.layout.gap = $0 ? 2 : nil }))
      if let gap = s.o.layout.gap {
        Stepper(
          tr("Spacing · %@ mm", gap),
          value: Binding(get: { s.o.layout.gap ?? 0 }, set: { s.o.layout.gap = $0 }), in: 0...30)
      }
    }
    Stepper(tr("Extra margin · %@ mm", s.o.layout.margin), value: $s.o.layout.margin, in: 0...50)
    if !s.o.fitsGrid {
      Text(tr("Reduce spacing or margins to fit this paper.")).foregroundStyle(.red)
    }
  }
}

private struct PageThumbnail: View {
  let source: Source
  let page: Int
  @State private var image: NSImage?
  var body: some View {
    ZStack {
      if let image {
        Image(nsImage: image).resizable().scaledToFit().shadow(radius: 1)
      } else {
        ProgressView().controlSize(.small)
      }
    }.frame(width: 80, height: 96).task(id: "\(source.id)-\(page)") {
      image = nil
      let doc = source, index = page
      do {
        let data = try await BackgroundRead.run(seconds: 30) { _ in
          autoreleasepool { doc.thumbnailData(page: index, size: CGSize(width: 160, height: 192)) }
        }
        try Task.checkCancellation()
        image = data.flatMap { NSImage(data: $0) }
      } catch { /* A new page or a closed view doesn't need this thumbnail. */ }
    }
  }
}

private struct SideThumbnail: View {
  let request: PreviewRequest
  let cache: PreviewCache
  @State private var image: NSImage?
  @State private var failed = false
  var body: some View {
    ZStack {
      if let image {
        Image(nsImage: image).resizable().scaledToFit().shadow(radius: 1)
      } else if failed {
        Image(systemName: "exclamationmark.triangle")
      } else {
        ProgressView().controlSize(.small)
      }
    }.frame(width: 80, height: 96).task(id: request.key) {
      image = nil
      failed = false
      do {
        let data = try await cache.render(request)
        try Task.checkCancellation()
        let bytes = try await BackgroundRead.run(seconds: 30) { _ in
          autoreleasepool { Platform.pdfThumbnailData(data, size: CGSize(width: 160, height: 192)) }
        }
        try Task.checkCancellation()
        image = bytes.flatMap { NSImage(data: $0) }
        failed = image == nil
      } catch { if !Task.isCancelled { failed = true } }
    }
  }
}

private struct ImposedNavigator: View {
  @ObservedObject var s: Studio
  var body: some View {
    let faces = s.faces
    ScrollViewReader { scroll in
      ScrollView {
        LazyVStack(spacing: 6) {
          ForEach(faces.indices, id: \.self) { i in
            let f = faces[i]
            Button {
              s.index = i
            } label: {
              VStack(spacing: 3) {
                SideThumbnail(
                  request: PreviewRequest(s.docs[f.doc], f.cells, s.o, rotate: f.rotate),
                  cache: s.previewCache)
                Text("\(i+1) / \(faces.count)").monospacedDigit()
                Text(f.pages.isEmpty ? tr("Blank") : PageRanges.label(f.pages)).font(.caption)
                  .lineLimit(2)
              }.padding(5).frame(width: 98)
                .overlay(
                  RoundedRectangle(cornerRadius: 6).stroke(
                    i == s.index ? Color.accentColor : .clear, lineWidth: 2))
            }.buttonStyle(.plain).id(i)
          }
        }.padding(3)
      }.onChange(of: s.index, initial: true) { _, value in scroll.scrollTo(value, anchor: .center) }
    }
  }
}

struct PageNavigator: View {
  @ObservedObject var s: Studio
  @State private var jump = ""
  @State private var imposed = false
  var body: some View {
    let included = s.includedPages
    let focused = s.focusedPages
    let counts = s.counts
    VStack {
      if !s.only {
        Picker(tr("Thumbnails"), selection: $imposed) {
          Text(tr("Originals")).tag(false)
          Text(tr("Sheets")).tag(true)
        }.labelsHidden().pickerStyle(.segmented)
      }
      if imposed && !s.only && !s.faces.isEmpty {
        ImposedNavigator(s: s)
      } else {
        TextField(tr("Go to page"), text: $jump).textFieldStyle(.roundedBorder)
          .onSubmit {
            guard let page = Int(jump), (1...s.total).contains(page) else {
              NSSound.beep()
              return
            }
            if !included.contains(page - 1) && !s.only {
              s.selectPage(page - 1, command: true)
            } else {
              s.jump(to: page - 1)
            }
            jump = ""
          }
        Button(tr("All files")) { s.pageMode = .all }
        ScrollViewReader { scroll in
          ScrollView {
            LazyVStack(spacing: 6) {
              ForEach(Array(s.docs.enumerated()), id: \.element.id) { doc, source in
                let offset = counts.prefix(doc).reduce(0, +)
                Text(source.name).lineLimit(1).truncationMode(.middle).font(.caption)
                ForEach(0..<counts[doc], id: \.self) { page in
                  let number = offset + page
                  Button {
                    let flags = NSEvent.modifierFlags
                    s.selectPage(
                      number, command: flags.contains(.command), shift: flags.contains(.shift))
                  } label: {
                    VStack(spacing: 3) {
                      PageThumbnail(source: source, page: page)
                      Text(String(number + 1)).monospacedDigit()
                    }.padding(5).frame(width: 98)
                      .background(
                        included.contains(number) ? Color.accentColor.opacity(0.13) : .clear,
                        in: RoundedRectangle(cornerRadius: 6)
                      )
                      .overlay(
                        RoundedRectangle(cornerRadius: 6).stroke(
                          focused.contains(number) ? Color.accentColor : .clear, lineWidth: 2)
                      )
                      .opacity(included.contains(number) ? 1 : 0.55)
                      .contentShape(Rectangle())
                  }.buttonStyle(.plain).id(number)
                    .contextMenu {
                      Button(tr("Exclude page")) { s.selectPage(number, exclude: true) }.disabled(
                        !included.contains(number))
                    }
                }
              }
            }.padding(3)
          }.onChange(of: focused, initial: true) { _, pages in
            if let first = pages.first { scroll.scrollTo(first, anchor: .center) }
          }
        }
        Text(tr("⌘ select · ⇧ range")).font(.caption2).foregroundStyle(.secondary)
      }
    }.padding(8)
  }
}

struct PresetEditor: View {
  @ObservedObject var s: Studio
  @State var item: Preset
  let original: String?
  @Environment(\.dismiss) private var dismiss
  @State private var updateSettings = false
  @State private var failure = ""
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text(original == nil ? tr("Save as New Preset") : tr("Edit preset")).font(.title2.bold())
      TextField(tr("Preset name"), text: $item.name).textFieldStyle(.roundedBorder)
      HStack {
        ForEach(Preset.icons, id: \.self) { icon in
          Button {
            item.icon = icon
          } label: {
            Image(systemName: icon).frame(width: 22, height: 22)
          }
          .buttonStyle(.bordered).tint(item.symbol == icon ? .accentColor : .secondary)
        }
      }
      Toggle(
        tr("Only for this printer"),
        isOn: Binding(get: { item.queue != nil }, set: { item.queue = $0 ? s.queue : nil })
      )
      .disabled(s.queue.isEmpty && item.queue == nil)
      if let id = item.queue { Text(id).font(.caption).foregroundStyle(.secondary) }
      if original != nil {
        Toggle(tr("Replace settings with current print settings"), isOn: $updateSettings)
      }
      let options = updateSettings ? s.o : item.settings
      Text(
        [
          options.selectedPaper.label, Options.colors[options.color],
          Options.duplex[options.duplex], tr("%@ per side", options.up),
        ].joined(separator: " · ")
      ).font(.callout)
      if !failure.isEmpty { Text(failure).foregroundStyle(.red) }
      HStack {
        Spacer()
        Button(tr("Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
        Button(tr("Save")) {
          do {
            var result = item
            if updateSettings { result.settings = s.o }
            try s.storePreset(result, replacing: original)
            dismiss()
          } catch { failure = error.localizedDescription }
        }.keyboardShortcut(.defaultAction).disabled(!options.fitsGrid)
      }
    }.padding(22).frame(width: 460)
  }
}

struct PresetManager: View {
  @ObservedObject var s: Studio
  @State private var editing: Preset?
  var body: some View {
    List {
      if !s.recentPresets.isEmpty {
        Section(tr("Recently used")) {
          ForEach(s.recentPresets) { p in
            Button {
              s.usePreset(p)
            } label: {
              Label(p.displayName, systemImage: p.symbol)
            }
            .buttonStyle(.borderless)
          }
        }
      }
      Section(tr("Presets")) {
        ForEach(s.presets) { p in
          HStack {
            Image(systemName: "line.3.horizontal").foregroundStyle(.secondary).help(
              tr("Drag to reorder")
            )
            .draggable(p.name)
            Image(systemName: p.symbol).foregroundStyle(.tint).frame(width: 24)
            VStack(alignment: .leading) {
              Text(p.displayName).font(.headline)
              Text(
                tr(
                  "%@ · %@ · %@ per side", Options.colors[p.settings.color],
                  Options.quality[p.settings.quality], p.settings.up))
              if let queue = p.queue { Text(queue).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            Button {
              s.defaultName = p.name
            } label: {
              Image(systemName: s.defaultName == p.name ? "star.fill" : "star")
            }.help(tr("Set as default")).disabled(!p.available(on: s.queue))
            Button {
              editing = p
            } label: {
              Image(systemName: "pencil")
            }.help(tr("Edit preset"))
            Button {
              s.duplicatePreset(p)
            } label: {
              Image(systemName: "plus.square.on.square")
            }.help(tr("Duplicate"))
            Button {
              s.presets.removeAll { $0.name == p.name }
              if s.defaultName == p.name { s.defaultName = s.visiblePresets.first?.name ?? "" }
            } label: {
              Image(systemName: "trash")
            }.disabled(s.presets.count == 1)
            Button(tr("Apply")) { s.usePreset(p) }.disabled(!p.available(on: s.queue))
          }.padding(6).contentShape(Rectangle())
            .dropDestination(for: String.self) { names, _ in
              guard let name = names.first, s.presets.contains(where: { $0.name == name }) else {
                return false
              }
              s.movePreset(name, to: p.name)
              return true
            }
        }.onMove { source, destination in s.presets.move(fromOffsets: source, toOffset: destination)
        }
      }
    }.sheet(item: $editing) { item in PresetEditor(s: s, item: item, original: item.name) }
  }
}
