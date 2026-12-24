import Foundation
import PDFKit
import SwiftUI

// Only linked into the explicit real-Word smoke bundle. The visible application
// and its actual Studio import code are used; only queue services are replaced.
@MainActor enum WordImportHarness {
  static let root = try! PrintFiles()
  static let defaultsName = "local.tankprint.wordimporttests." + UUID().uuidString
  static let defaults = UserDefaults(suiteName: defaultsName)!
  static var started = false

  static func workspace() -> Workspace {
    let printer = Printer(
      id: "WordSmoke", name: "Test-only queue", isDefault: true, paused: false,
      accepting: true, reportedOffline: false, network: false)
    let caps = PrinterCapabilities(papers: [.a4], fromQueue: true)
    let transport = PrintTransport(
      list: { [printer] }, inspect: { _ in (.ready, caps) },
      spool: { _, _, _ in fatalError("Unexpected physical submission in Word smoke") })
    let context = WorkspaceContext(defaults: defaults)
    func session(_ folder: String) -> Studio {
      Studio(
        recovery: RecoveryStore(folder: root.folder.appendingPathComponent(folder),
          owner: folder == "Quick" ? .quick : .main), initialQueue: printer.id,
        context: context, readJobs: { _ in QueueSnapshot(states: [:]) },
        send: { _, _ in fatalError("Unexpected physical print in Word smoke") },
        transport: transport, control: { _, _ in fatalError("Unexpected queue control in Word smoke") })
    }
    return Workspace(main: session("Main"), quick: session("Quick"))
  }

  static func start(_ pair: Workspace) {
    guard !started else { return }
    started = true
    Task {
      let result: Int32
      do {
        try await run(pair.main)
        print("PASS real Word AppKit/SwiftUI import: actual Studio entry, Word engine, 3 files / 5 visible pages, 0 submissions")
        result = 0
      } catch {
        fputs("FAIL real Word app import: \(error.localizedDescription)\n", stderr)
        result = 1
      }
      pair.main.docs = []
      defaults.removePersistentDomain(forName: defaultsName)
      try? FileManager.default.removeItem(at: root.folder)
      fflush(stdout)
      fflush(stderr)
      exit(result)
    }
  }

  static func wait(_ description: String, until predicate: () -> Bool) async throws {
    for _ in 0..<1500 {
      if predicate() { return }
      try await Task.sleep(for: .milliseconds(40))
    }
    throw Problem("Timed out: \(description)")
  }

  static func run(_ studio: Studio) async throws {
    guard let path = ProcessInfo.processInfo.environment["TANKPRINT_WORD_SMOKE_FIXTURES"] else {
      throw Problem("Fixture directory missing")
    }
    let folder = URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath()
    let cohort = try String(contentsOf: folder.appendingPathComponent("fixture-id.txt"), encoding: .ascii)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard cohort.count == 16, cohort.allSatisfy({ "0123456789ABCDEF".contains($0) }) else {
      throw Problem("Fixture cohort invalid")
    }
    let expected: [(String, [String])] = [
      ("modern-plain.docx", ["PLAIN" + cohort]),
      ("layout.docx", ["LAY" + cohort, "LROW36"]),
      ("review.docx", ["NEW44", "REV" + cohort]),
    ]
    let urls = expected.map { folder.appendingPathComponent($0.0) }
    let inputs = try urls.map { try Data(contentsOf: $0) }
    try await wait("native document window") { studio.sceneWindow?.isVisible == true && studio.idle }
    guard studio.engine == .word, studio.docs.isEmpty else { throw Problem("Test workspace not Word-only") }
    // The Open panel and drag/drop feed these same exact Studio.load semantics.
    // Do not automate a real printer dialog or use a fake WordConverter.
    studio.load(urls)
    try await wait("Word import completed") {
      !studio.importing && !studio.busy
    }
    guard studio.error.isEmpty, studio.importReview == nil, studio.docs.count == 3,
      studio.total == 5, studio.history.isEmpty, studio.engine == .word else {
      throw Problem("Word app import not accepted: \(studio.error) / \(studio.note)")
    }
    var pages = 0
    for (index, item) in expected.enumerated() {
      let source = studio.docs[index]
      guard source.name == item.0, source.word?.engine == .word,
        source.originalURL?.standardizedFileURL == urls[index].standardizedFileURL,
        source.pageCount == item.1.count,
        let data = source.pdfData(), data.starts(with: "%PDF-".utf8),
        let pdf = PDFDocument(data: data), pdf.pageCount == item.1.count else {
        throw Problem("Source \(item.0) not an accepted Word PDF")
      }
      try source.verifyOriginal()
      guard try Data(contentsOf: urls[index]) == inputs[index] else {
        throw Problem("Synthetic original changed: \(item.0)")
      }
      for (pageIndex, marker) in item.1.enumerated() {
        guard let page = pdf.page(at: pageIndex),
          let selection = pdf.findString(marker, withOptions: []).first(where: { $0.pages.contains(page) }),
          let thumb = source.thumbnailData(page: pageIndex, size: CGSize(width: 220, height: 300)),
          !thumb.isEmpty else { throw Problem("Missing Word preview marker \(marker)") }
        let ink = inkPixels(page: page, bounds: selection.bounds(for: page))
        guard ink >= 5 else { throw Problem("No Word ink at marker \(marker)") }
        print("APP WORD \(item.0) page \(pageIndex + 1): \(marker) ink=\(ink)")
        pages += 1
      }
    }
    guard pages == 5, studio.note == tr("DOCX conversion complete") else {
      throw Problem("Expected Word completion status, got \(studio.note)")
    }
  }

  private static func inkPixels(page: PDFPage, bounds: CGRect) -> Int {
    let area = bounds.intersection(page.bounds(for: .mediaBox))
    guard !area.isNull, area.width >= 1, area.height >= 1,
      area.width < 500, area.height < 100 else { return 0 }
    let scale: CGFloat = 3
    let width = Int(ceil(area.width * scale)), height = Int(ceil(area.height * scale))
    var bytes = [UInt8](repeating: 255, count: width * height * 4)
    return bytes.withUnsafeMutableBytes { raw -> Int in
      guard let context = CGContext(data: raw.baseAddress, width: width, height: height,
        bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return 0 }
      context.setFillColor(CGColor(gray: 1, alpha: 1))
      context.fill(CGRect(x: 0, y: 0, width: width, height: height))
      context.scaleBy(x: scale, y: scale)
      context.translateBy(x: -area.minX, y: -area.minY)
      page.draw(with: .mediaBox, to: context)
      let samples = raw.bindMemory(to: UInt8.self)
      return stride(from: 0, to: samples.count, by: 4).filter {
        Int(samples[$0]) + Int(samples[$0 + 1]) + Int(samples[$0 + 2]) < 3 * 180
      }.count
    }
  }
}
