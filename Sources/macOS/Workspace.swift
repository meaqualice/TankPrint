import PDFKit
import SwiftUI

@MainActor final class Workspace: ObservableObject {
  let main: Studio
  let quick: Studio

  convenience init(recovery: RecoveryStore = .live) {
    let context = WorkspaceContext()
    let main = Studio(recovery: recovery, context: context)
    let quick = Studio(
      recovery: RecoveryStore(
        folder: recovery.folder.deletingLastPathComponent()
          .appendingPathComponent("PendingQuick"), owner: .quick), context: context)
    self.init(main: main, quick: quick)
  }
  init(main: Studio, quick: Studio) {
    precondition(main.context === quick.context)
    self.main = main
    self.quick = quick
    quick.independent = true
    quick.quick = true
  }

  func openQuick() {
    guard quick.docs.isEmpty, quick.idle else { return }
    quick.copyDraft(from: main)
  }
}

extension Studio {
  var canReviewPrint: Bool {
    idle && !docs.isEmpty && !readingCapabilities && !requiresDuplexChoice
  }

  var idle: Bool {
    !busy && importReview == nil && back == nil && !confirm && !showFiles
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
    applyPreset(item.settings)
    presets[i].lastUsed = Date()
    tab = 0
  }
  func storePreset(_ item: Preset, replacing old: String? = nil) throws {
    try context.settings.storePreset(item, replacing: old)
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
    context.settings.movePreset(name, to: target)
  }
  func importPresets(_ data: Data) throws { try context.settings.importPresets(data) }

  func changeMode(_ mode: Layout.Mode) {
    var next = o
    next.setMode(mode, autoShort: true)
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
}
