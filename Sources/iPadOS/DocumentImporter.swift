import Foundation
import UniformTypeIdentifiers

enum DocumentImporter {
  static let wordExtension = UTType(filenameExtension: "docx") ?? .data
  static let supportedPickerTypes: [UTType] = [
    .pdf, .jpeg, .png, .heic, .tiff, wordExtension,
  ]
  static let dropTypes: [UTType] = [
    .fileURL, .pdf, .heic, .png, .jpeg, .tiff, .image,
  ]

  static var importsDirectory: URL {
    FileManager.default.temporaryDirectory
      .appendingPathComponent("TankPrintImports", isDirectory: true)
  }

  static func isWordDocument(_ url: URL) -> Bool {
    let ext = url.pathExtension.lowercased()
    if ext == "docx" || ext == "doc" { return true }
    if let type = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType {
      return type.conforms(to: wordExtension)
    }
    return false
  }

  struct Outcome: Sendable {
    var sources: [Source] = []
    var wordFiles: [String] = []
    var failures: [String] = []
  }

  // Each provider owns an independent slot. Cancellation drains completed
  // slots immediately, even if another provider never calls us back.
  final class DropBatch: @unchecked Sendable {
    private let lock = NSLock()
    private var slots: [Outcome?]
    private var progress = [Int: Progress]()
    private var cancelled = false
    private var consumed = false
    private var completion: (@MainActor @Sendable (Outcome) -> Void)?

    init(count: Int, completion: (@MainActor @Sendable (Outcome) -> Void)? = nil) {
      slots = Array(repeating: nil, count: count)
      self.completion = completion
    }

    var finishedCount: Int { lock.withLock { slots.compactMap { $0 }.count } }

    func checkCancellation() throws {
      if lock.withLock({ cancelled }) { throw CancellationError() }
    }

    func register(_ token: Progress, at index: Int) {
      let stop = lock.withLock {
        if cancelled { return true }
        if !consumed && slots[index] == nil { progress[index] = token }
        return false
      }
      if stop { token.cancel() }
    }

    func store(_ result: Outcome, at index: Int) {
      let decision = lock.withLock { () -> (accepted: Bool, ready: Bool) in
        guard !cancelled, !consumed, slots[index] == nil else { return (false, false) }
        slots[index] = result
        progress[index] = nil
        return (true, completion != nil && slots.allSatisfy { $0 != nil })
      }
      if !decision.accepted {
        result.sources.forEach { removeLocalCopy(for: $0) }
      } else if decision.ready {
        Task { @MainActor in self.deliver() }
      }
    }

    private func takeLocked() -> Outcome? {
      guard !cancelled, !consumed, slots.allSatisfy({ $0 != nil }) else { return nil }
      consumed = true
      let finished = slots.compactMap { $0 }
      slots.removeAll()
      progress.removeAll()
      return Outcome(sources: finished.flatMap(\.sources), wordFiles: finished.flatMap(\.wordFiles),
        failures: finished.flatMap(\.failures))
    }

    func takeOutcome() -> Outcome? { lock.withLock { takeLocked() } }

    @MainActor private func deliver() {
      let ready = lock.withLock {
        let callback = completion
        completion = nil
        return (callback, takeLocked())
      }
      if let callback = ready.0, let outcome = ready.1 { callback(outcome) }
    }

    func cancel() {
      let (finished, running) = lock.withLock { () -> ([Outcome], [Progress]) in
        guard !cancelled, !consumed else { return ([], []) }
        cancelled = true
        let finished = slots.compactMap { $0 }
        let running = Array(progress.values)
        slots.removeAll()
        progress.removeAll()
        completion = nil
        return (finished, running)
      }
      // Provider cancellations can synchronously invoke callbacks. Never
      // hold the batch lock across cancel() or filesystem operations.
      for item in finished { item.sources.forEach { removeLocalCopy(for: $0) } }
      running.forEach { $0.cancel() }
    }
  }

  @discardableResult
  static func loadDrop(_ providers: [NSItemProvider],
    completion: @escaping @MainActor @Sendable (Outcome) -> Void) -> DropBatch {
    let batch = DropBatch(count: providers.count, completion: completion)
    for (index, provider) in providers.enumerated() {
      let name = provider.suggestedName ?? "Dropped-\(index + 1)"
      let missing = CocoaError(.fileReadCorruptFile)
      if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
        // This legacy API does not return Progress. The batch token still
        // prevents a late callback from copying a file or publishing results.
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, error in
          guard (try? batch.checkCancellation()) != nil else { return }
          let url = (item as? URL) ?? (item as? Data).flatMap {
            URL(dataRepresentation: $0, relativeTo: nil)
          }
          if let url, url.isFileURL {
            batch.store(importURLs([url], checkCancellation: batch.checkCancellation), at: index)
          } else {
            batch.store(Outcome(failures: [name + ": " + (error ?? missing).localizedDescription]),
              at: index)
          }
        }
      } else {
        let type: UTType = provider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier)
          ? .pdf : provider.registeredContentTypes.first { $0.conforms(to: .image) } ?? .png
        // Provider URLs are ephemeral: copy inside its callback, not after it.
        let token = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, error in
          do {
            try batch.checkCancellation()
            guard let url else { throw error ?? missing }
            let ext = type.preferredFilenameExtension ?? "png"
            let clean = (name as NSString).lastPathComponent
            let source = try importFile(url,
              named: clean.lowercased().hasSuffix("." + ext) ? clean : clean + "." + ext,
              checkCancellation: batch.checkCancellation)
            batch.store(Outcome(sources: [source]), at: index)
          } catch {
            // A provider can itself cancel a request. If the batch is still
            // active, report that item as a failure rather than hanging it.
            // A canceled batch drops this result without delivering anything.
            batch.store(Outcome(failures: [name + ": " + error.localizedDescription]), at: index)
          }
        }
        batch.register(token, at: index)
      }
    }
    return batch
  }

  static func importURLs(_ urls: [URL],
    checkCancellation: () throws -> Void = { try Task.checkCancellation() }) -> Outcome {
    var outcome = Outcome()
    let fm = FileManager.default
    try? fm.createDirectory(at: importsDirectory, withIntermediateDirectories: true)

    for url in urls {
      guard (try? checkCancellation()) != nil else { break }
      autoreleasepool {
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
          if scoped { url.stopAccessingSecurityScopedResource() }
        }

        if isWordDocument(url) {
          outcome.wordFiles.append(url.lastPathComponent)
          return
        }

        do {
          outcome.sources.append(try importFile(url, named: url.lastPathComponent, checkCancellation: checkCancellation))
        } catch is CancellationError {
          return
        } catch {
          outcome.failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
        }
      }
    }
    return outcome
  }

  // Bound both the memory used by a File Provider transfer and changes in
  // available storage during that transfer. A partial import is never visible.
  static func importFile(_ url: URL, named name: String, space: PrintSpace = PrintSpace(),
    checkCancellation: () throws -> Void = { try Task.checkCancellation() }) throws -> Source {
    try checkCancellation()
    let fm = FileManager.default
    let itemDir = importsDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: itemDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let clean = (name as NSString).lastPathComponent
    guard !clean.isEmpty, clean != ".", clean != ".." else {
      try? fm.removeItem(at: itemDir)
      throw CocoaError(.fileWriteInvalidFileName)
    }
    let localURL = itemDir.appendingPathComponent(clean)
    do {
      let expected = try PrintSpace.size(url)
      try checkCancellation()
      try space.require(itemDir, expected)
      let input = try FileHandle(forReadingFrom: url)
      defer { try? input.close() }
      guard fm.createFile(atPath: localURL.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
      do {
        let output = try FileHandle(forWritingTo: localURL)
        defer { try? output.close() }
        var written = 0
        while true {
          try checkCancellation()
          let n = try autoreleasepool {
            let chunk = try input.read(upToCount: 512 * 1024) ?? Data()
            guard !chunk.isEmpty else { return 0 }
            try space.require(itemDir, max(expected - written, chunk.count))
            try checkCancellation()
            try output.write(contentsOf: chunk)
            return chunk.count
          }
          if n == 0 { break }
          written = try PrintBudget.sum(written, n)
        }
        try output.synchronize()
      }
      try checkCancellation()
      try space.require(itemDir)
      let source = try Source(url: localURL, privateCopy: true,
        checkCancellation: checkCancellation, requireImageCapacity: { try space.require($0, $1) })
      try checkCancellation()
      return source
    } catch {
      try? fm.removeItem(at: itemDir)
      throw error
    }
  }

  static func importData(_ data: Data, suggestedName: String, ext: String) throws -> Source {
    let fm = FileManager.default
    try fm.createDirectory(at: importsDirectory, withIntermediateDirectories: true)
    let itemDir = importsDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: itemDir, withIntermediateDirectories: true)
    let name = (suggestedName as NSString).lastPathComponent
    let cleanName = name.hasSuffix("." + ext) ? name : "\(name).\(ext)"
    let localURL = itemDir.appendingPathComponent(cleanName)
    do {
      try Task.checkCancellation()
      try PrintSpace().require(itemDir, data.count)
      try data.write(to: localURL, options: .atomic)
      return try Source(url: localURL, privateCopy: true)
    } catch {
      try? fm.removeItem(at: itemDir)
      throw error
    }
  }

  static func removeLocalCopy(for source: Source) {
    guard let url = source.originalURL else { return }
    let root = importsDirectory.standardizedFileURL.path
    let folder = url.deletingLastPathComponent().standardizedFileURL
    if folder.path.hasPrefix(root + "/") {
      try? FileManager.default.removeItem(at: folder)
    }
  }
}
