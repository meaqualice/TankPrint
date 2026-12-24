import Foundation

// CI supplies a read-only, short-lived token to avoid the unauthenticated
// shared-runner IP quota. Never forward that header to a redirect target.
private final class NoReleaseRedirect: NSObject, URLSessionTaskDelegate {
  func urlSession(_ session: URLSession, task: URLSessionTask,
                  willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                  completionHandler: @escaping (URLRequest?) -> Void) {
    completionHandler(nil)
  }
}

@main struct UpdateCheck {
  static func live() async throws -> StableVersion {
    let config = URLSessionConfiguration.ephemeral
    if let token = ProcessInfo.processInfo.environment["TANKPRINT_CI_RELEASE_TOKEN"], !token.isEmpty {
      config.httpAdditionalHeaders = ["Authorization": "Bearer " + token]
    }
    let session = URLSession(configuration: config, delegate: NoReleaseRedirect(), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    for attempt in 1...3 {
      do { return try await Updates.latest(using: session) }
      catch {
        let retryable: Bool
        if let http = error as? Updates.HTTPFailure {
          retryable = [408, 500, 502, 503, 504].contains(http.status)
        } else if let e = error as? URLError {
          retryable = [.timedOut, .networkConnectionLost, .cannotConnectToHost, .dnsLookupFailed]
            .contains(e.code)
        } else { retryable = false }
        guard retryable && attempt < 3 else { throw error }
        fputs("GitHub latest: \(error.localizedDescription); retrying.\n", stderr)
        try await Task.sleep(for: .seconds(attempt * 2))
      }
    }
    throw URLError(.unknown)
  }

  static func main() async throws {
    if CommandLine.arguments.contains("--live") {
      do {
        let latest = try await live()
        print("PASS GitHub latest", latest, latest.page.absoluteString)
      } catch {
        fputs("FAIL GitHub latest: \(error.localizedDescription)\n", stderr)
        exit(1)
      }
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
      do {
        _ = try Updates.parse(payload, status: status)
        preconditionFailure("Unexpected success for HTTP \(status)")
      } catch let e as Updates.HTTPFailure {
        precondition(e.status == status)
      }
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
