import PDFKit
import SwiftUI

// Compiled only in the test app. All queue callbacks are isolated from CUPS.
@MainActor enum WindowHarness {
  static let root = try! PrintFiles()
  static var started = false

  static func workspace() -> Workspace {
    let printer = Printer(
      id: "Simulated", name: "Test queue", isDefault: true, paused: false,
      accepting: true, reportedOffline: false, network: false)
    let caps = PrinterCapabilities(papers: [.a4], fromQueue: true)
    let transport = PrintTransport(
      list: { [printer] }, inspect: { _ in (.ready, caps) },
      spool: { _, _, _ in fatalError("Unexpected submission") })
    let context = WorkspaceContext()
    func session(_ folder: String) -> Studio {
      let store = RecoveryStore(
        folder: root.folder.appendingPathComponent(folder),
        owner: folder == "Quick" ? .quick : .main)
      return Studio(
        recovery: store, initialQueue: printer.id, context: context,
        readJobs: { _ in QueueSnapshot(states: [printer.id: [901: .completed]]) },
        send: { _, _ in fatalError("Print was not canceled") },
        transport: transport, control: { _, _ in fatalError("Unexpected job action") })
    }
    do {
      let source = try TestCharts.make(calibration: true)
      let options = caps.adjusted(Options(color: 0, duplex: 1))
      let plan = DuplexPlanner(counts: [4], options: options, documents: [source.id])
      let store = RecoveryStore(folder: root.folder.appendingPathComponent("Quick"), owner: .quick)
      let output = try root.render(plan, sources: [source], store: store)!
      var record = try store.stage(
        output, Submission(queue: printer.id, options: options, copies: 1, profile: caps))
      let attempt = UUID()
      try record.begin(.first, id: attempt)
      try store.save(&record)
      try record.finish(attempt, number: 901)
      try store.save(&record)
      let pair = Workspace(main: session("Main"), quick: session("Quick"))
      pair.main.docs = [source]
      pair.main.o = Options(color: 0, duplex: 1)
      return pair
    } catch { fatalError("Fixture: \(error)") }
  }

  static func start(_ pair: Workspace, open: @escaping (String) -> Void) {
    guard !started else { return }
    started = true
    Task {
      do {
        try await run(pair, open: open)
        print(
          "PASS AppKit windows: recovery, open PDF, focus, Command-P, cancel, stale review, mismatch, recovery guide, queue reservation, close and job manager"
        )
        fflush(stdout)
        exit(0)
      } catch {
        fputs("FAIL window test: \(error.localizedDescription)\n", stderr)
        exit(1)
      }
    }
  }

  static func run(_ pair: Workspace, open: (String) -> Void) async throws {
    let m = pair.main
    let q = pair.quick
    func window(_ name: String) -> NSWindow? {
      NSApp.windows.first { $0.isVisible && $0.title.contains(name) && $0.sheetParent == nil }
    }
    func wait(_ name: String, until predicate: () -> Bool) async throws {
      for _ in 0..<250 {
        if predicate() { return }
        try await Task.sleep(for: .milliseconds(40))
      }
      let windows = NSApp.windows.filter(\.isVisible).map {
        "\($0.title) key=\($0.isKeyWindow) sheet=\($0.attachedSheet != nil)"
      }
      let commands = printItems().map {
        "\($0.title) enabled=\($0.isEnabled) action=\(String(describing: $0.action))"
      }
      func state(_ s: Studio) -> String {
        "window=\(s.sceneWindow?.title ?? "-") idle=\(s.idle) reading=\(s.readingCapabilities) duplexChoice=\(s.requiresDuplexChoice)"
      }
      throw Problem(
        "\(name) timed out. commands=\(commands), main=\(state(m)), quick=\(state(q)), active=\(NSApp.isActive), key=\(NSApp.keyWindow?.title ?? "-"), windows=\(windows), confirmations=\(m.confirm)/\(q.confirm), documents=\(m.total)/\(q.total), errors=\(m.error) / \(q.error)"
      )
    }
    func key(_ text: String, _ code: UInt16, _ command: Bool, _ w: NSWindow) throws -> NSEvent {
      guard
        let event = NSEvent.keyEvent(
          with: .keyDown,
          location: .zero, modifierFlags: command ? .command : [],
          timestamp: ProcessInfo.processInfo.systemUptime,
          windowNumber: w.windowNumber, context: nil, characters: text,
          charactersIgnoringModifiers: text,
          isARepeat: false, keyCode: code)
      else { throw Problem("No key window for key \(code)") }
      return event
    }
    func printItems() -> [NSMenuItem] {
      let menus = NSApp.mainMenu?.items.compactMap(\.submenu) ?? []
      var result = [NSMenuItem]()
      for menu in menus where menu.items.contains(where: { $0.keyEquivalent == "p" }) {
        menu.update()
        result += menu.items.filter {
          $0.keyEquivalent == "p" && $0.keyEquivalentModifierMask == .command && !$0.isHidden
        }
      }
      return result
    }
    func focus(_ target: NSWindow, _ owner: Studio) async throws {
      target.makeKeyAndOrderFront(nil)
      target.makeKey()
      target.makeMain()
      // No system key window exists in an inactive desktop session. In that
      // case exercise the front-window route with the real menu and sheets.
      if !NSApp.isActive {
        target.orderFrontRegardless()
        target.makeFirstResponder(target.contentView)
      }
      try await wait("focus \(target.title)") {
        (target.isKeyWindow || (!NSApp.isActive && NSApp.orderedWindows.first === target))
          && owner.idle && !owner.readingCapabilities
      }
    }
    func checkPrint(_ target: NSWindow, _ owner: Studio, _ other: Studio) async throws {
      try await focus(target, owner)
      // A key window can be visible before the File menu has been validated.
      // Dispatch a single real shortcut only once the target owns that menu.
      try await wait("enable Command-P \(target.title)") {
        owner.sceneWindow === target && owner.idle && !owner.readingCapabilities
          && (target.isKeyWindow || (!NSApp.isActive && NSApp.orderedWindows.first === target))
          && printItems().contains(where: { $0.isEnabled })
      }
      guard NSApp.mainMenu?.performKeyEquivalent(with: try key("p", 35, true, target)) == true
      else {
        throw Problem("Command-P missing for \(target.title)")
      }
      try await wait("Command-P \(target.title)") {
        owner.confirm && !other.confirm && target.attachedSheet != nil
      }
      try await Task.sleep(for: .milliseconds(250))
      if owner === m {
        let stale = owner.reviewSnapshot()
        other.corrections.reverseFirst.toggle()
        owner.printReviewed(stale)
        guard !owner.error.isEmpty, owner.history.isEmpty, !owner.busy else {
          throw Problem("Stale confirmation passed")
        }
        owner.error = ""
        other.resetDuplex()
        try await Task.sleep(for: .milliseconds(250))
      }
      let escape = try key("\u{1b}", 53, false, target.attachedSheet!)
      if !target.attachedSheet!.performKeyEquivalent(with: escape) { NSApp.sendEvent(escape) }
      try await wait("Cancel \(target.title)") { !owner.confirm && target.attachedSheet == nil }
    }

    NSApp.setActivationPolicy(.regular)
    NSApp.activate(ignoringOtherApps: true)
    try await wait("recover quick window") {
      window("Quick Print") != nil && q.frontJob?.state == .completed && !m.readingCapabilities
    }
    guard let quick = window("Quick Print"),
      let main = window("Print Documents") ?? window("TankPrint")
    else { throw Problem("Missing windows") }
    guard q.back != nil && q.recovery.exists && m.back == nil else {
      throw Problem("Recovery owner")
    }
    let task = q.back!.taskID
    quick.performClose(nil)
    try await wait("close pending document") { !quick.isVisible }
    open("jobs")
    try await wait("job center with pending first pass") { window("Print Jobs") != nil }
    let center = window("Print Jobs")!
    // An actual foreground utility window must not print the last document.
    center.makeKeyAndOrderFront(nil)
    if !NSApp.isActive { center.orderFrontRegardless() }
    try await wait("no document Print command in the job center") {
      let items = printItems()
      return (center.isKeyWindow || (!NSApp.isActive && NSApp.orderedWindows.first === center))
        && items.count == 1 && !items[0].isEnabled
    }
    q.reloadWindow = .center
    try await wait("reload guide in job center") { center.attachedSheet != nil }
    q.jobs.setQuantityMismatch(true, task: task)
    await q.refreshJobs(manual: true)
    q.continueSecondPass(task: task, manuallyVerified: true)
    guard !q.busy, !quick.isVisible, q.back?.paused == true, q.recovery.exists else {
      throw Problem("Sheet mismatch did not pause")
    }
    q.jobs.setQuantityMismatch(false, task: task)
    q.reloadWindow = nil
    try await wait("return without submission") { center.attachedSheet == nil }
    q.continuationWindow = .center
    try await wait("recovery guide in job center") {
      center.attachedSheet != nil && !q.jobs.checkingJobs
    }
    let frozen = try q.recovery.read()
    let checkpoint = try frozen.checkpoint(prefix: 0, damaged: [0], kept: [1])
    q.jobs.proceed(.confirm(checkpoint), from: frozen)
    try await wait("isolated sheet saved without sending") {
      q.jobs.continuing && center.attachedSheet != nil && !q.busy
    }
    q.continueSecondPass(task: task, manuallyVerified: true)
    guard !q.busy, q.history.count == 1, q.recovery.exists,
      !m.context.reservations.allows("Simulated", for: m.jobs)
    else { throw Problem("Pending repair lost its queue reservation") }
    q.continuationWindow = nil
    try await wait("close recovery guide") { center.attachedSheet == nil }
    q.discardBack()
    center.performClose(nil)
    // Deliver the same URL callback as Launch Services on the main thread.
    // This test app never registers itself as a PDF handler.
    NSApp.delegate?.application?(NSApp, open: [root.front])
    try await wait("open document") { q.total == 2 && m.total == 4 && q.idle }
    // Finish the external open before switching back to the main window.
    try await wait("reopen quick") {
      guard let visible = window("Quick Print") else { return false }
      return q.sceneWindow === visible && q.idle && !q.readingCapabilities
    }
    let reopened = window("Quick Print")!
    // Leave the front document ineligible while switching to a ready one.
    // The menu must follow focus even when neither session changes again.
    try await focus(reopened, q)
    q.busy = true
    try await wait("disable Command-P for busy Quick Print") {
      let items = printItems()
      return !items.isEmpty && items.allSatisfy { !$0.isEnabled }
    }
    try await checkPrint(main, m, q)
    q.busy = false
    try await checkPrint(reopened, q, m)
    reopened.performClose(nil)
    try await wait("close quick") { !reopened.isVisible }
    open("jobs")
    try await wait("job manager") { window("Print Jobs") != nil }
    guard q.history.first?.number == 901, m.history.isEmpty, !q.recovery.exists else {
      throw Problem("Lost history or unexpected submission")
    }
  }
}
