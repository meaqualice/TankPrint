import SwiftUI

/// Offline and explicitly localized: changing TankPrint's language must not
/// open a website or require changing the system language.
struct PadPrivacyNoticeView: View {
  private let sections = ["documents", "saved", "sharing", "controls"]

  private func copy(_ key: String) -> String {
    AppLanguage.table.localizedString(forKey: key, value: nil, table: "PrivacyNotice")
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 22) {
        ForEach(sections, id: \.self) { key in
          VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: copy(key + ".title"))
              .font(.headline)
              .accessibilityAddTraits(.isHeader)
              .accessibilityIdentifier("privacy." + key + ".title")
            Text(verbatim: copy(key + ".body")).textSelection(.enabled)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
      .frame(maxWidth: 680, alignment: .leading)
      .padding()
      .frame(maxWidth: .infinity)
    }
    .accessibilityIdentifier("privacy.notice")
    .navigationTitle(copy("title"))
    .navigationBarTitleDisplayMode(.inline)
  }
}
