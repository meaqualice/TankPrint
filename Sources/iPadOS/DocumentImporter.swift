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
    let cleanName = suggestedName.hasSuffix("." + ext) ? suggestedName : "\(suggestedName).\(ext)"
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
