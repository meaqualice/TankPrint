import Combine
import Foundation

// One settings store per workspace, one editing and job session per window.
// Non-owning registrations leave no dangling reservations when a session ends.
@MainActor final class WorkspaceContext {
  let settings: WorkspaceSettings
  let updates: UpdateChecker
  let reservations = QueueReservations()
  private let documents = NSHashTable<DocumentSession>.weakObjects()

  init(defaults: UserDefaults = .standard, updates: UpdateChecker? = nil) {
    settings = WorkspaceSettings(defaults: defaults)
    self.updates = updates ?? UpdateChecker()
  }
  func register(_ session: DocumentSession) { documents.add(session) }
  var protectedURLs: [URL] {
    documents.allObjects.flatMap(\.sourceURLs).sorted { $0.absoluteString < $1.absoluteString }
  }
}

@MainActor final class WorkspaceSettings: ObservableObject {
  let defaults: UserDefaults
  @Published var language: AppLanguage {
    didSet { defaults.set(language.rawValue, forKey: AppLanguage.key) }
  }
  @Published var documentEngineID: String {
    didSet { defaults.set(documentEngineID, forKey: "docxEngine") }
  }
  @Published var presets = Preset.standard {
    didSet { defaults.set(try? JSONEncoder().encode(presets), forKey: "presets") }
  }
  @Published var defaultName: String {
    didSet { defaults.set(defaultName, forKey: "defaultName") }
  }
  @Published private(set) var markedQueues: Set<String>
  func setPadding(_ policy: BlankPolicy, for queue: String) {
    guard !queue.isEmpty else { return }
    if policy == .mark { markedQueues.insert(queue) } else { markedQueues.remove(queue) }
    defaults.set(markedQueues.sorted(), forKey: "markedPaddingQueues")
  }
  @Published private(set) var calibrations = [String: FeedProfile]()

  init(defaults d: UserDefaults) {
    defaults = d
    markedQueues = Set(d.stringArray(forKey: "markedPaddingQueues") ?? [])
    language = AppLanguage(rawValue: d.string(forKey: AppLanguage.key) ?? "") ?? .system
    documentEngineID = d.string(forKey: "docxEngine") ?? "Microsoft Word"
    if let data = d.data(forKey: "presets"),
      let list = try? JSONDecoder().decode([Preset].self, from: data), !list.isEmpty,
      list.allSatisfy({ $0.settings.valid })
    {
      presets = list
    }
    defaultName = d.string(forKey: "defaultName") ?? "日常文档"
    // Preserve v1 calibration data. Its reverse switch referred to the other pass.
    if let data = d.data(forKey: "duplexProfiles.v2"),
      let saved = try? JSONDecoder().decode([String: FeedProfile].self, from: data)
    {
      calibrations = saved
    }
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
  func movePreset(_ name: String, to target: String) {
    guard let from = presets.firstIndex(where: { $0.name == name }),
      let dest = presets.firstIndex(where: { $0.name == target }), from != dest
    else { return }
    var list = presets
    list.insert(list.remove(at: from), at: dest)
    presets = list
  }
  // Unlike DiagnosticCopy, this format is intentionally lossless and importable.
  func presetBackup(formatting: JSONEncoder.OutputFormatting = []) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = formatting
    return try encoder.encode(presets)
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

  func saveCalibration(_ profile: FeedProfile, for id: String) {
    guard !id.isEmpty else { return }
    // Keep the original P1/P2 six-field records intact before rewriting the table.
    if defaults.data(forKey: "duplexProfiles.v2.backup") == nil,
      let original = defaults.data(forKey: "duplexProfiles.v2")
    {
      defaults.set(original, forKey: "duplexProfiles.v2.backup")
    }
    calibrations[id] = profile
    defaults.set(try? JSONEncoder().encode(calibrations), forKey: "duplexProfiles.v2")
  }
}

// Shared only by operations in the same window. A job must exclude imports
// and exports while leaving the other window free to edit documents.
@MainActor final class WindowActivity: ObservableObject {
  @Published var busy = false
  @Published var note = ""
  @Published var error = ""
  func attempt(_ block: () throws -> Void) {
    do { try block() } catch { self.error = error.localizedDescription }
  }
}
