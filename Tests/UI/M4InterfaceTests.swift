import XCTest
import UIKit

@MainActor
final class M4InterfaceTests: XCTestCase {
  private var runningApp: XCUIApplication?

  override func tearDownWithError() throws {
    if let a = runningApp, a.state == .runningForeground {
      XCTAssertFalse(el(a,"m4.driver.forbidden").exists, "Unexpected print handoff, blocked by no-paper driver")
    }
    try super.tearDownWithError()
  }

  override func setUpWithError() throws {
    try super.setUpWithError()
    #if targetEnvironment(simulator)
    let name = ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? ""
    try XCTSkipUnless(name.hasPrefix("TankPrint-M4UI-"), "Run Tests/ipad-ui-check.sh on a new dedicated simulator only.")
    #else
    throw XCTSkip("These no-paper UI checks never run on physical devices.")
    #endif
    continueAfterFailure = false
  }

  private func app(compact: Bool = false, language: String = "en") -> XCUIApplication {
    let app = XCUIApplication(bundleIdentifier: "local.tankprint.ipad")
    app.launchEnvironment["TANKPRINT_M4_UI"] = "no-paper"
    if compact { app.launchEnvironment["TANKPRINT_M4_WIDTH"] = "375" }
    app.launchArguments = ["-interfaceLanguage", language, "-AppleLanguages", "(\(language))"]
    app.launch()
    runningApp = app
    // Never press a picker or another printing control unless the application
    // itself confirms this is the non-networking driver.
    XCTAssertTrue(el(app,"m4.driver.no-paper").waitForExistence(timeout:12), "No confirmed test driver; refuse to interact.")
    XCTAssertFalse(el(app,"m4.driver.forbidden").exists)
    return app
  }
  private func el(_ app: XCUIApplication, _ id: String) -> XCUIElement {
    app.descendants(matching: .any).matching(identifier: id).firstMatch
  }
  private func wait(_ description: String, _ seconds: TimeInterval = 12,
    file: StaticString = #filePath, line: UInt = #line, until: @escaping () -> Bool) {
    let deadline = Date().addingTimeInterval(seconds)
    repeat {
      if until() { return }
      RunLoop.current.run(until: Date().addingTimeInterval(0.15))
    } while Date() < deadline
    XCTFail(description, file: file, line: line)
  }
  private func tap(_ item: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
    wait("Control was not tappable: \(item)", file: file, line: line) { item.exists && item.isHittable && item.isEnabled }
    item.tap()
  }
  private func text(_ e: XCUIElement) -> String {
    guard e.exists else { return "" }
    return e.label + " " + (e.value as? String ?? "")
  }
  private func setupPane(_ app: XCUIApplication) {
    let compact = el(app, "studio.compact.setup")
    if compact.exists && compact.isHittable { compact.tap() }
    if !el(app, "printer.pick").isHittable {
      let show = app.buttons.matching(NSPredicate(format: "label IN %@", ["Show Sidebar","Show sidebar","显示边栏"])).firstMatch
      if show.exists && show.isHittable { show.tap() }
    }
  }
  private func previewPane(_ app: XCUIApplication) {
    let compact = el(app, "studio.compact.preview")
    if compact.exists && compact.isHittable { compact.tap() }
  }
  private func snap(_ item: XCUIElement, _ name: String) {
    let att = XCTAttachment(screenshot: item.screenshot()); att.name = name; att.lifetime = .keepAlways; add(att)
  }

  func testFirstPickerCancellationOfflineAndRecovery() {
    XCUIDevice.shared.orientation = .landscapeLeft
    let a = app()
    setupPane(a)
    let status = el(a,"printer.status"), pick = el(a,"printer.pick"), retry = el(a,"printer.retry"), issue = el(a,"printer.issue")
    wait("Fresh launch has no printer") { self.text(status).contains("No printer selected") }
    tap(pick) // Cancel the first selection, then try a different candidate that fails its probe.
    wait("Cancelling first selection must not save a printer") { self.text(status).contains("No printer selected") }
    tap(pick)
    wait("Failed first connection must offer help, without saving the candidate") {
      self.text(issue).contains("Could not reach") && self.text(status).contains("No printer selected")
    }
    snap(a,"First selection failed without locking a printer")
    tap(pick)
    wait("A verified candidate becomes ready") { self.text(status).contains("Online") }
    tap(pick) // Cancelling a switch must not mark the previously verified printer offline.
    wait("Existing selection remains ready on cancel") { self.text(status).contains("Online") }
    tap(retry)
    wait("Manual probe marks the same printer offline") { self.text(status).contains("Offline") }
    XCTAssertTrue(retry.isEnabled); snap(a,"Offline printer and recovery action")
    tap(retry)
    wait("Successful re-probe recovers the original selection") { self.text(status).contains("Online") }
    XCTAssertTrue(a.staticTexts["M4 Fixture Printer"].exists || self.text(status).contains("M4 Fixture Printer"))
  }

  func testCompactContainerAndChineseFailure() {
    XCUIDevice.shared.orientation = .portrait
    let a = app(compact: true, language: "zh-Hans")
    let setup = el(a,"studio.compact.setup"), preview = el(a,"studio.compact.preview")
    tap(setup)
    let pick = el(a,"printer.pick")
    let pw = pick.frame.width
    XCTAssertGreaterThan(pw, 25); XCTAssertLessThanOrEqual(pw, 375)
    tap(pick); tap(pick)
    let issue = el(a,"printer.issue")
    wait("Chinese recovery guidance not shown") {
      self.text(issue).contains("未能连接")
    }
    tap(preview); tap(setup); XCTAssertTrue(pick.isHittable)
    snap(a,"Compact 375pt real control tree and Chinese selection guidance")
  }

  private func ready(_ item: XCUIElement, page: Int) -> Bool {
    guard item.exists, let value = item.value as? String else { return false }
    let parts = value.split(separator: "/").map { Int(String($0.filter(\.isNumber))) }
    return parts.count == 2 && parts[0] == page && parts[1] == VisualPDFFixture.pages
  }

  // Monochrome is the real first-launch default. Use the production control
  // to turn colour on rather than injecting settings or accepting a gray page.
  private func chooseColour(_ a: XCUIApplication) {
    setupPane(a)
    let marked = el(a,"studio.color")
    let labelled = a.buttons.matching(NSPredicate(format:"label BEGINSWITH[c] %@ AND value CONTAINS[c] %@", "Color","Monochrome")).firstMatch
    let list = a.collectionViews.firstMatch
    for _ in 0..<8 {
      if (marked.exists && marked.isHittable) || (labelled.exists && labelled.isHittable) { break }
      list.swipeUp()
    }
    let picker = marked.exists && marked.isHittable ? marked : labelled
    tap(picker)
    let choice = a.buttons.matching(NSPredicate(format:"label == %@ AND (value == nil OR value == '')","Color")).firstMatch
    tap(choice)
    previewPane(a)
  }

  // Page colour is checked in the rendered screen image; a model page index or
  // an accessibility value by itself cannot make a stale/empty PDF pass.
  private func assertInk(_ magenta: Bool, in app: XCUIApplication, canvasID: String,
    file: StaticString = #filePath, line: UInt = #line) {
    var observed=(0,0)
    wait("PDF did not draw \(magenta ? "magenta" : "green") ink",15,file:file,line:line) {
      let item = self.el(app,canvasID)
      let shot = item.exists && !item.frame.isEmpty ? item.screenshot() : app.screenshot()
      guard let img=shot.image.cgImage else { return false }
      let n=90
      var buf=[UInt8](repeating: 0, count:n*n*4)
      let ok = buf.withUnsafeMutableBytes { raw -> Bool in
        guard let ctx=CGContext(data:raw.baseAddress,width:n,height:n,bitsPerComponent:8,bytesPerRow:n*4,
          space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
        ctx.draw(img,in:CGRect(x:0,y:0,width:n,height:n)); return true
      }
      guard ok else { return false }
      var m=0, g=0
      for i in stride(from:0,to:buf.count,by:4) {
        let r=Int(buf[i]), green=Int(buf[i+1]), b=Int(buf[i+2])
        if r>110 && b>85 && r-green>70 && b-green>50 { m+=1 }
        if green>120 && green-r>65 && green-b>65 { g+=1 }
      }
      observed=(m,g)
      return magenta ? m > 120 && m > 3*g : g > 120 && g > 3*m
    }
    print("Verified PDF screen raster (magenta / green samples): \(observed.0) / \(observed.1)")
  }

  func testRealOpenInLargePDFPageInkRotationAndJump() throws {
    // A previous test or an interrupted run can leave this throwaway
    // simulator's scene in a portrait-shaped floating window.
    _ = setWindowMode("Full Screen Apps")
    XCUIDevice.shared.orientation = .landscapeLeft
    let a = app(), w = a.windows.firstMatch
    wait("The real window did not reach landscape") { w.frame.width > w.frame.height }
    let url = try VisualPDFFixture.make(in: FileManager.default.temporaryDirectory)
    defer { try? FileManager.default.removeItem(at: url) }
    a.open(url)
    XCTAssertTrue(el(a,"m4.driver.no-paper").waitForExistence(timeout:12))
    previewPane(a)
    let status = el(a,"preview.status")
    wait("The new 4,096-page PDF was not imported and rendered",65) { self.ready(status,page:1) }
    chooseColour(a)
    assertInk(true,in:a,canvasID:"preview.canvas")
    tap(el(a,"preview.next"))
    wait("Second page not rendered") { self.ready(status,page:2) }
    assertInk(false,in:a,canvasID:"preview.canvas")
    XCUIDevice.shared.orientation = .portrait
    wait("The actual simulator window did not rotate to portrait") { w.frame.height > w.frame.width }
    previewPane(a)
    wait("Rotation lost the current page") { self.ready(status,page:2) }
    assertInk(false,in:a,canvasID:"preview.canvas")
    tap(el(a,"preview.jump"))
    let input = el(a,"preview.jump.input"); tap(input)
    if let old=input.value as? String, Int(old) != nil {
      input.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue,count:old.count))
    }
    input.typeText("4095"); tap(el(a,"preview.jump.confirm"))
    wait("Direct jump to page 4095 failed") { self.ready(status,page:4095) }
    assertInk(true,in:a,canvasID:"preview.canvas")
    tap(el(a,"preview.expand"))
    let big=el(a,"preview.large.status")
    wait("Enlarged PDF not rendered at the selected page") { self.ready(big,page:4095) }
    tap(el(a,"preview.large.next"))
    wait("Last page failed to render in enlarged preview") { self.ready(big,page:4096) }
    assertInk(false,in:a,canvasID:"preview.large.canvas")
    snap(a,"Last page 4096 with distinctive visible PDF ink")
    tap(el(a,"preview.large.done"))
    wait("Enlarged preview did not close") { !big.exists }
  }

  func testPrivacyNoticeThroughSettingsInBothLanguages() {
    for (lang, title) in [("en","Documents and printing"),("zh-Hans","文档与打印")] {
      XCUIDevice.shared.orientation = .landscapeLeft
      let a=app(language:lang)
      let settings = a.buttons.matching(NSPredicate(format:"label IN %@",["Settings","设置"])).firstMatch
      tap(settings)
      let row=el(a,"settings.privacy")
      if !row.isHittable { a.swipeUp() }
      tap(row)
      let first = el(a,"privacy.documents.title")
      wait("Missing readable local privacy notice in \(lang)") { first.exists && self.text(first).contains(title) }
      XCTAssertFalse(el(a,"m4.driver.forbidden").exists)
      a.terminate()
    }
  }

  @discardableResult
  private func setWindowMode(_ name: String) -> Bool {
    let settings = XCUIApplication(bundleIdentifier:"com.apple.Preferences")
    settings.launch()
    let mode = settings.descendants(matching:.any).matching(NSPredicate(format:"label BEGINSWITH[c] %@",name)).firstMatch
    if !(mode.exists && mode.isHittable) {
      let predicate = NSPredicate(format:"label IN %@",["Multitasking & Gestures","Multitasking and Gestures"])
      let row = settings.descendants(matching:.any).matching(predicate).firstMatch
      for _ in 0..<4 where !row.isHittable { settings.swipeUp() }
      guard row.exists && row.isHittable else { return false }
      row.tap()
    }
    guard mode.exists && mode.isHittable else { return false }
    mode.tap()
    return true
  }

  // Exercise system windowing only on a simulator created just for this run.
  // Neither a forced compact trait nor an app-side width is used here.
  func testSystemWindowResizeAndCompactNavigation() throws {
    XCUIDevice.shared.orientation = .landscapeLeft
    try XCTSkipUnless(setWindowMode("Windowed Apps"),"This Simulator runtime does not expose iPad Windowed Apps.")
    let a=app(), window=a.windows.firstMatch
    let startWidth=window.frame.width
    if startWidth >= 760 {
      // Apple's user-facing lower-right handle. Probe close to the outer edge,
      // then just inside it for runtimes with a larger handle inset.
      for delta in [5,15,28] where window.frame.width >= 760 {
        let end=window.coordinate(withNormalizedOffset:CGVector(dx:1,dy:1))
        let handle=end.withOffset(CGVector(dx:-delta,dy:-delta))
        handle.press(forDuration:0.35,thenDragTo:handle.withOffset(CGVector(dx:-window.frame.width*0.58,dy:-120)))
      }
    }
    let width=window.frame.width
    XCTAssertLessThan(width, 760, "The enabled system resize handle did not produce a genuinely narrow window.")
    XCTAssertGreaterThan(width,300)
    let setup = el(a,"studio.compact.setup")
    tap(setup)
    // The old custom switcher sat *above* the navigation bar, underneath the
    // system window buttons. A center tap alone did not catch that overlap.
    let bar = a.navigationBars.firstMatch
    XCTAssertTrue(bar.waitForExistence(timeout:8))
    let nav = bar.frame, switcher = setup.frame
    let leadingChrome = CGRect(x: nav.minX, y: nav.minY, width: min(60,nav.width), height:min(36,nav.height))
    XCTAssertGreaterThanOrEqual(switcher.minY + 1, leadingChrome.maxY, "Switcher must be below native leading window controls")
    XCTAssertFalse(switcher.intersects(leadingChrome), "Native window controls overlap the setup button")
    print("Measured native chrome y \(leadingChrome.minY)...\(leadingChrome.maxY), switcher starts y \(switcher.minY)")
    tap(el(a,"studio.compact.preview")); tap(setup); XCTAssertTrue(el(a,"printer.pick").isHittable)
    print("Measured actual compact window width: \(width)pt (original \(startWidth)pt)")
    snap(a,"Real iPadOS resizable window with compact navigation")
    let screen = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    screen.name = "Whole simulated display after system window resize"; screen.lifetime = .keepAlways; add(screen)
  }
}
