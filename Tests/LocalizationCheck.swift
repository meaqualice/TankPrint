import Foundation

@main struct LocalizationCheck {
  static func main() throws {
    // This test runs as a standalone tool and never writes the app's preferences.
    let defaults = UserDefaults.standard
    let previous = defaults.object(forKey: AppLanguage.key)
    defer { defaults.set(previous, forKey: AppLanguage.key) }
    let presetData = try JSONEncoder().encode(Preset.standard)
    let custom = Preset(name: "我的打印 100%", settings: Options(duplex: 1, up: 8))
    let arguments = PrinterCapabilities().arguments(for: custom.settings)
    var keys = Set<String>()
    for language in [AppLanguage.chinese, .english, .chinese] {
      defaults.set(language.rawValue, forKey: AppLanguage.key)
      let english = language == .english
      let path = AppLanguage.table.bundleURL.appendingPathComponent("Localizable.strings")
      let table =
        try PropertyListSerialization.propertyList(from: Data(contentsOf: path), format: nil)
        as! [String: String]
      precondition(table.count >= 200)
      if !keys.isEmpty { precondition(keys == Set(table.keys)) }
      keys = Set(table.keys)
      precondition(tr("Print…") == (english ? "Print…" : "打印…"))
      precondition(tr("Pages per side count", 16) == (english ? "16" : "16 页"))
      precondition(
        tr("Print to %@?", "Office 100%")
          == (english ? "Print to Office 100%?" : "发送至 Office 100%？"))
      precondition(Options.media.first == (english ? "Plain paper" : "普通纸"))
      precondition(Options.colors[0] == (english ? "Color" : "彩色"))
      precondition(DeviceState.ready.label == (english ? "Online · Ready" : "在线 · 就绪"))
      let presets = try JSONDecoder().decode([Preset].self, from: presetData)
      precondition(presets == Preset.standard)
      precondition(presets[0].displayName == (english ? "Everyday Documents" : "日常文档"))
      precondition(
        custom.displayName == custom.name
          && PrinterCapabilities().arguments(for: custom.settings) == arguments)
      do {
        _ = try PageRanges.parse("7-1", total: 10)
        fatalError()
      } catch { precondition(error.localizedDescription.contains(english ? "first page" : "起始页")) }
      print("PASS", language.rawValue, table.count, "strings, presets, errors and print options")
    }
  }
}
