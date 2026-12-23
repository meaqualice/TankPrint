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

  struct Outcome {
    var sources: [Source] = []
    var wordFiles: [String] = []
    var failures: [String] = []
  }

  // Each provider owns one slot. Combine once after all representations
  // have been copied, irrespective of delivery order or partial failures.
  final class DropBatch: @unchecked Sendable {
    private let lock = NSLock()
    private var slots: [Outcome]

    init(count: Int) { slots = Array(repeating: Outcome(), count: count) }

    func store(_ result: Outcome, at index: Int) {
      lock.withLock { slots[index] = result }
    }

    var outcome: Outcome {
      lock.withLock {
        Outcome(sources: slots.flatMap(\.sources), wordFiles: slots.flatMap(\.wordFiles),
          failures: slots.flatMap(\.failures))
      }
    }
  }

  static func loadDrop(_ providers: [NSItemProvider], completion: @escaping (Outcome) -> Void) {
    let batch = DropBatch(count: providers.count)
    let group = DispatchGroup()
    for (index, provider) in providers.enumerated() {
      let name = provider.suggestedName ?? "Dropped-\(index + 1)"
      let missing = CocoaError(.fileReadCorruptFile)
      group.enter()
      if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, error in
          defer { group.leave() }
          let url = (item as? URL) ?? (item as? Data).flatMap {
            URL(dataRepresentation: $0, relativeTo: nil)
          }
          if let url, url.isFileURL {
            batch.store(importURLs([url]), at: index)
          } else {
            batch.store(Outcome(failures: [name + ": " + (error ?? missing).localizedDescription]),
              at: index)
          }
        }
      } else {
        let type: UTType = provider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier)
          ? .pdf : provider.registeredContentTypes.first { $0.conforms(to: .image) } ?? .png
        provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, error in
          defer { group.leave() }
          do {
            guard let data else { throw error ?? missing }
            let source = try importData(data, suggestedName: name,
              ext: type.preferredFilenameExtension ?? "png")
            batch.store(Outcome(sources: [source]), at: index)
          } catch {
            batch.store(Outcome(failures: [name + ": " + error.localizedDescription]), at: index)
          }
        }
      }
    }
    group.notify(queue: .main) { completion(batch.outcome) }
  }

  static func importURLs(_ urls: [URL]) -> Outcome {
    var outcome = Outcome()
    let fm = FileManager.default
    try? fm.createDirectory(at: importsDirectory, withIntermediateDirectories: true)

    for url in urls {
      if Task.isCancelled { break }
      autoreleasepool {
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
          if scoped { url.stopAccessingSecurityScopedResource() }
        }

        if isWordDocument(url) {
          outcome.wordFiles.append(url.lastPathComponent)
          return
        }

        let itemDir = importsDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let localURL = itemDir.appendingPathComponent(url.lastPathComponent)
        do {
          try fm.createDirectory(at: itemDir, withIntermediateDirectories: true)
          if fm.fileExists(atPath: localURL.path) {
            try fm.removeItem(at: localURL)
          }
          try fm.copyItem(at: url, to: localURL)
          let source = try Source(url: localURL)
          outcome.sources.append(source)
        } catch {
          try? fm.removeItem(at: itemDir)
          outcome.failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
        }
      }
    }
    return outcome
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
      try data.write(to: localURL, options: .atomic)
      return try Source(url: localURL)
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
