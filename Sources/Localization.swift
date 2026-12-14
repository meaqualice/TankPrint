import Foundation

enum AppLanguage: String, CaseIterable {
  case system
  case chinese = "zh-Hans"
  case english = "en"
  static let key = "interfaceLanguage"
  static var current: AppLanguage {
    AppLanguage(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .system
  }
  var code: String {
    if self != .system { return rawValue }
    let preferred =
      Bundle.main.preferredLocalizations.first ?? Locale.preferredLanguages.first ?? "en"
    return preferred.hasPrefix("zh") ? "zh-Hans" : "en"
  }
  static var isEnglish: Bool { current.code == "en" }
  private static let tables: [String: Bundle] = {
    var result = [String: Bundle]()
    for code in ["en", "zh-Hans"] {
      if let path = Bundle.main.path(forResource: code, ofType: "lproj") {
        result[code] = Bundle(path: path)
      }
    }
    return result
  }()
  static var table: Bundle { tables[current.code] ?? .main }
}

// Use an explicit language bundle so changing languages does not require relaunching.
func tr(_ key: String, _ args: Any...) -> String {
  let template = AppLanguage.table.localizedString(forKey: key, value: key, table: nil)
  if args.isEmpty { return template }
  return String(format: template, arguments: args.map { String(describing: $0) as NSString })
}
