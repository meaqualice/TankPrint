import Foundation

@main struct UpdateCheck {
  static func main() async throws {
    if CommandLine.arguments.contains("--live") {
      let latest = try await Updates.latest()
      print("PASS GitHub latest", latest, latest.page.absoluteString)
      return
    }
    let version = StableVersion("0.6.1")!
    precondition(StableVersion("0.6.0")! < version && version == StableVersion("0.6.1")!)
    precondition(
      version < StableVersion("0.6.10")! && StableVersion("0.10.0")! > StableVersion("0.9.99")!)
    precondition(StableVersion("1.0.0")! > StableVersion("0.99.100")!)
    let payload = Data(
      #"{"tag_name":"v0.6.1","draft":false,"prerelease":false,"html_url":"https://example.org"}"#
        .utf8)
    let parsed = try Updates.parse(payload, status: 200)
    precondition(
      parsed == version
        && parsed.page.absoluteString
          == "https://github.com/meaqualice/TankPrint/releases/tag/v0.6.1"
    )
    for status in [301, 403, 404, 429, 500] {
      precondition((try? Updates.parse(payload, status: status)) == nil)
    }
    for bad in [
      "", "0.6", "0.6.01", "-1.1.1", "0.6.1-beta", "0.6.1/x", "1.2.3.4", "1..2",
      "0.0.99999999999999999999999",
    ] {
      precondition(StableVersion(bad) == nil)
    }
    for bad in [
      "{}", "null", "unavailable",
      #"{"tag_name":"v1.2.3","draft":true,"prerelease":false}"#,
      #"{"tag_name":"v1.2.3","draft":false,"prerelease":true}"#,
      #"{"tag_name":"1.2.3","draft":false,"prerelease":false}"#,
    ] {
      precondition((try? Updates.parse(Data(bad.utf8), status: 200)) == nil)
    }
    print("PASS 稳定版本数值比较、固定发布链接、预发布与草稿过滤、限流和异常响应")
  }
}
