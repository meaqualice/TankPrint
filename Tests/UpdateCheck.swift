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

// An ephemeral URLSession sends every request through one of these protocols.
// No stream reaches DNS, GitHub, or any live network. The actual app request,
// response validation and error classification still run.
private class LocalRelease: URLProtocol, @unchecked Sendable {
  class var failure: URLError.Code? { nil }
  class var status: Int { 200 }
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    precondition(request.url == Updates.endpoint && request.timeoutInterval == 15)
    if let code = type(of: self).failure {
      client?.urlProtocol(self, didFailWithError: URLError(code))
      return
    }
    let response = HTTPURLResponse(url: Updates.endpoint, statusCode: type(of: self).status,
                                   httpVersion: "HTTP/1.1", headerFields: nil)!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data(#"{"tag_name":"v0.8.1","draft":false,"prerelease":false}"#.utf8))
    client?.urlProtocolDidFinishLoading(self)
  }
  override func stopLoading() {}
}
private final class OfflineRelease: LocalRelease, @unchecked Sendable {
  override class var failure: URLError.Code? { .notConnectedToInternet }
}
private final class TimeoutRelease: LocalRelease, @unchecked Sendable {
  override class var failure: URLError.Code? { .timedOut }
}
private final class RateLimitedRelease: LocalRelease, @unchecked Sendable {
  override class var status: Int { 429 }
}
private actor ScriptedReleases {
  private(set) var count = 0
  func fetch() async throws -> StableVersion {
    let sequence: [LocalRelease.Type] =
      [OfflineRelease.self, TimeoutRelease.self, RateLimitedRelease.self, LocalRelease.self, LocalRelease.self]
    precondition(count < sequence.count, "A duplicate action started a network check")
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [sequence[count]]
    count += 1
    let session = URLSession(configuration: config)
    defer { session.finishTasksAndInvalidate() }
    return try await Updates.latest(using: session)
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

  @MainActor static func stateTests() async {
    let zh = AppLanguage.current == .chinese
    precondition(zh || AppLanguage.current == .english, "Pass an explicit interface language")
    let feed = ScriptedReleases()
    let updates = UpdateChecker(installed: "0.8.0") { try await feed.fetch() }
    let checkTitle = zh ? "检查更新…" : "Check for Updates…"
    let fallbackTitle = zh ? "打开 GitHub 发布页" : "Open GitHub Releases"
    precondition(updates.state == .idle && updates.state.buttonTitle == checkTitle
      && updates.state.message == nil && updates.state.link == nil)

    func start(_ checker: UpdateChecker) -> Task<Void, Never> {
      guard let task = checker.check() else { preconditionFailure("First click was ignored") }
      precondition(checker.state == .checking && checker.state.link == nil
        && checker.state.message == (zh ? "正在检查更新…" : "Checking for updates…"))
      precondition(checker.check() == nil && checker.check() == nil, "Duplicate click was not coalesced")
      return task
    }

    // Each retry passes through the same user-facing control and URL request.
    let failures: [(UpdateCheckState.Failure, String)] = [
      (.offline, zh ? "当前未连接网络。请联网后重试。" : "You’re offline. Reconnect and try again."),
      (.timeout, zh ? "检查更新超时，请重试。" : "The update check timed out. Try again."),
      (.other, zh ? "无法检查更新，请稍后重试。" : "Could not check for updates. Try again later."),
    ]
    for (kind, text) in failures {
      let t = start(updates)
      await t.value
      precondition(updates.state == .failed(kind) && updates.state.message == text
        && updates.state.buttonTitle == (zh ? "重试" : "Retry")
        && updates.state.link?.title == fallbackTitle && updates.state.link?.url == Updates.releases)
    }
    let success = start(updates)
    await success.value
    let version = StableVersion("0.8.1")!
    precondition(updates.state == .available(version) && updates.state.message == nil
      && updates.state.buttonTitle == checkTitle && updates.state.link?.url == version.page
      && updates.state.link?.title == (zh ? "在 GitHub 查看 TankPrint 0.8.1" : "View TankPrint 0.8.1 on GitHub"))

    let installed = UpdateChecker(installed: "0.8.1") { try await feed.fetch() }
    let current = start(installed)
    await current.value
    precondition(installed.state == .upToDate(version) && installed.state.link == nil
      && installed.state.message == (zh ? "已是最新版本。当前稳定版为 0.8.1" : "Up to date. Latest stable version: 0.8.1"))
    let count = await feed.count
    precondition(count == 5, "Expected one fetch per completed check")
    print("PASS", AppLanguage.current.code, "update UI: offline, timeout, HTTP error, duplicate clicks, retry, available/current")
  }

  static func main() async throws {
    if CommandLine.arguments.contains("--state") {
      await stateTests()
      return
    }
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
