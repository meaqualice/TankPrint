import AppKit
import Combine

// A snapshot of SwiftUI's focused scene can outlive a file-open callback or
// window switch. Validate and dispatch the same native File > Print item
// against the actual document window; do not target the last active session.
@MainActor final class DocumentPrintMenu: NSObject, ObservableObject, NSMenuItemValidation {
  private weak var workspace: Workspace?
  private var changes: AnyCancellable?
  private var pendingRefresh = false
  private lazy var printItem: NSMenuItem = {
    let item = NSMenuItem(title: tr("Print…"), action: #selector(review(_:)), keyEquivalent: "p")
    item.keyEquivalentModifierMask = .command
    item.target = self
    return item
  }()

  func connect(to workspace: Workspace) {
    guard self.workspace !== workspace else { return }
    self.workspace = workspace
    changes = workspace.main.objectWillChange.merge(with: workspace.quick.objectWillChange)
      .sink { [weak self] _ in self?.scheduleRefresh() }
    let center = NotificationCenter.default
    center.removeObserver(self)
    center.addObserver(
      self, selector: #selector(menuStateChanged(_:)), name: NSApplication.didUpdateNotification,
      object: NSApp)
    center.addObserver(
      self, selector: #selector(menuStateChanged(_:)), name: NSMenu.didBeginTrackingNotification,
      object: nil)
    refresh()
  }

  private var owner: Studio? {
    let window = NSApp.keyWindow ?? (NSApp.isActive ? nil : NSApp.orderedWindows.first(where: \.isVisible))
    guard let workspace, let window, window.sheetParent == nil, window.attachedSheet == nil
    else { return nil }
    if workspace.main.sceneWindow === window { return workspace.main }
    if workspace.quick.sceneWindow === window { return workspace.quick }
    return nil
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    menuItem === printItem && owner?.canReviewPrint == true
  }

  @objc private func review(_ sender: Any?) {
    guard let owner, owner.canReviewPrint else { return }
    owner.confirm = true
  }

  private func scheduleRefresh() {
    guard !pendingRefresh else { return }
    pendingRefresh = true
    DispatchQueue.main.async { [weak self] in
      self?.pendingRefresh = false
      self?.refresh()
    }
  }

  @objc private func menuStateChanged(_ note: Notification) { refresh() }

  private func refresh() {
    guard let root = NSApp.mainMenu else { return }
    if printItem.menu == nil || printItem.menu?.supermenu !== root {
      // Anchor to our own localized Open Files action, not the OS File
      // title or a shortcut that the user may have customized.
      guard let file = root.items.compactMap(\.submenu).first(where: { menu in
        menu.items.contains { $0.title == tr("Open Files…") }
      }) else { return }
      printItem.menu?.removeItem(printItem)
      file.addItem(printItem)
    }
    let title = tr("Print…")
    if printItem.title != title { printItem.title = title }
    let enabled = validateMenuItem(printItem)
    if printItem.isEnabled != enabled { printItem.isEnabled = enabled }
  }
}
