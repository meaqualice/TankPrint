import PDFKit
import SwiftUI

@MainActor final class Workspace: ObservableObject {
  let main: Studio
  let quick: Studio

  convenience init(recovery: RecoveryStore = .live) {
    let main = Studio(recovery: recovery)
    let quick = Studio(
      recovery: RecoveryStore(
        folder: recovery.folder.deletingLastPathComponent()
          .appendingPathComponent("PendingQuick")))
    self.init(main: main, quick: quick)
  }
  init(main: Studio, quick: Studio) {
    self.main = main
    self.quick = quick
    quick.independent = true
    quick.quick = true
    main.peer = quick
    quick.peer = main
  }

  func openQuick() {
    guard quick.docs.isEmpty, quick.idle else { return }
    quick.copyDraft(from: main)
  }
}

extension Studio {
  var idle: Bool {
    !busy && importReview == nil && back == nil && !confirm && !showCalibration && !showFiles
      && !savePreset
      && !showLargePreview && error.isEmpty && !damagedRecovery
  }

  func enqueueExternal(_ urls: [URL]) {
    guard !urls.isEmpty else { return }
    pendingImports.append(urls)
    processImports()
  }

  func processImports() {
    while idle, !pendingImports.isEmpty {
      load(pendingImports.removeFirst(), external: true)
    }
  }

  var visiblePresets: [Preset] { presets.filter { $0.available(on: queue) } }
  var recentPresets: [Preset] {
    Array(
      visiblePresets.filter { $0.lastUsed != nil }.sorted {
        ($0.lastUsed ?? .distantPast) > ($1.lastUsed ?? .distantPast)
      }.prefix(5))
  }
  func usePreset(_ item: Preset) {
    guard item.available(on: queue), let i = presets.firstIndex(where: { $0.name == item.name })
    else { return }
    applySettings(item.settings)
    presets[i].lastUsed = Date()
    tab = 0
  }
  func storePreset(_ item: Preset, replacing old: String? = nil) throws {
    var value = item
    value.name = value.name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !value.name.isEmpty, value.settings.valid,
      !presets.contains(where: {
        $0.name != old && ($0.name == value.name || $0.displayName == value.displayName)
      })
    else { throw Problem(tr("Enter a unique preset name.")) }
    if let old, let i = presets.firstIndex(where: { $0.name == old }) {
      presets[i] = value
      if defaultName == old { defaultName = value.name }
    } else {
      presets.append(value)
    }
  }
  func duplicatePreset(_ item: Preset) {
    var copy = item
    var i = 1
    repeat {
      copy.name = tr("%@ copy %@", item.displayName, i)
      i += 1
    } while presets.contains { $0.name == copy.name || $0.displayName == copy.name }
    copy.lastUsed = nil
    attempt { try storePreset(copy) }
  }
  func movePreset(_ name: String, to target: String) {
    guard let from = presets.firstIndex(where: { $0.name == name }),
      let dest = presets.firstIndex(where: { $0.name == target }), from != dest
    else { return }
    var list = presets
    list.insert(list.remove(at: from), at: dest)
    presets = list
  }
  func importPresets(_ data: Data) throws {
    let items = try JSONDecoder().decode([Preset].self, from: data)
    guard
      items.allSatisfy({
        $0.settings.valid && !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      })
    else { throw Problem(tr("Invalid preset settings.")) }
    for var item in items {
      item.name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
      if !presets.contains(where: { $0.name == item.name || $0.displayName == item.displayName }) {
        item.lastUsed = nil
        presets.append(item)
      }
    }
  }

  var focusedPages: IndexSet {
    guard let f = focus else { return [] }
    let offset = counts.prefix(f.doc).reduce(0, +)
    return IndexSet(f.pages.map { offset + $0 })
  }
  var includedPages: IndexSet {
    only ? focusedPages : chosen ?? IndexSet(integersIn: 0..<total)
  }
  func jump(to global: Int) {
    guard (0..<total).contains(global) else { return }
    var offset = 0
    for (doc, count) in counts.enumerated() {
      defer { offset += count }
      guard global < offset + count else { continue }
      if let i = faces.firstIndex(where: { $0.doc == doc && $0.pages.contains(global - offset) }) {
        index = i
      }
      return
    }
  }
  func selectPage(_ n: Int, command: Bool = false, shift: Bool = false, exclude: Bool = false) {
    guard (0..<total).contains(n) else { return }
    var set = includedPages
    let anchor = selectionAnchor ?? focusedPages.first ?? n
    if exclude {
      set.remove(n)
    } else if shift {
      if !command { set = [] }
      set.insert(integersIn: min(n, anchor)..<(max(n, anchor) + 1))
    } else if command {
      if pageMode == .all { set = selectionAnchor.map { IndexSet(integer: $0) } ?? [] }
      if set.contains(n) { set.remove(n) } else { set.insert(n) }
    } else if only || pageMode == .all {
      jump(to: n)
      selectionAnchor = n
      return
    } else {
      set = IndexSet(integer: n)
    }
    pageMode = .ranges
    rangeText = PageRanges.label(Array(set))
    selectionAnchor = shift ? anchor : n
    if let target = set.integerGreaterThanOrEqualTo(n) ?? set.last { jump(to: target) }
  }
  func changeMode(_ mode: Layout.Mode) {
    var next = o
    next.setMode(mode, autoShort: capabilities.duplexChoices.contains(4))
    o = next
  }
  func handlePreviewKey(_ code: UInt16, modifiers: NSEvent.ModifierFlags, editing: Bool) -> Bool {
    guard !editing, idle, tab == 0, !docs.isEmpty else { return false }
    let flags = modifiers.intersection([.command, .control, .option, .shift])
    if code == 24 && flags == .command {
      magnify(0.25)
      return true
    }
    guard flags.isEmpty else { return false }
    switch code {
    case 123, 126: turn(-1)
    case 124, 125: turn(1)
    case 49 where canPrint: showLargePreview = true
    default: return false
    }
    return true
  }
  func turn(_ delta: Int) {
    index = max(0, min(index + delta, faces.count - 1))
  }
  func magnify(_ delta: Double) {
    zoom = delta == 0 ? 1 : min(3, max(0.5, zoom + delta))
  }
}
