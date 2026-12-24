import Combine
import Foundation

struct StableVersion: Comparable, CustomStringConvertible, Sendable {
  let parts: [Int]

  init?(_ value: String) {
    let segments = value.split(separator: ".", omittingEmptySubsequences: false)
    guard segments.count == 3 else { return nil }
    var numbers = [Int]()
    for piece in segments {
      guard piece.utf8.allSatisfy({ (48...57).contains($0) }),
        let number = Int(piece), String(number) == piece
      else { return nil }
      numbers.append(number)
    }
    parts = numbers
  }
  static func < (lhs: Self, rhs: Self) -> Bool { lhs.parts.lexicographicallyPrecedes(rhs.parts) }
  var description: String { parts.map(String.init).joined(separator: ".") }
  var page: URL {
    URL(string: "https://github.com/meaqualice/TankPrint/releases/tag/v\(description)")!
  }
}

enum Updates {
  static var installed: String {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–"
  }
  static let endpoint = URL(
    string: "https://api.github.com/repos/meaqualice/TankPrint/releases/latest")!
  static let releases = URL(string: "https://github.com/meaqualice/TankPrint/releases/latest")!
  struct HTTPFailure: LocalizedError {
    let status: Int
    var errorDescription: String? { "GitHub releases returned HTTP \(status)" }
  }
  private struct Release: Decodable {
    let tag_name: String
    let draft, prerelease: Bool
  }
  static func parse(_ data: Data, status: Int) throws -> StableVersion {
    guard status == 200 else { throw HTTPFailure(status: status) }
    guard let release = try? JSONDecoder().decode(Release.self, from: data),
      !release.draft, !release.prerelease, release.tag_name.hasPrefix("v"),
      let latest = StableVersion(String(release.tag_name.dropFirst()))
    else {
      throw URLError(.badServerResponse)
    }
    return latest
  }
  static func latest() async throws -> StableVersion {
    let session = URLSession(configuration: .ephemeral)
    defer { session.finishTasksAndInvalidate() }
    return try await latest(using: session)
  }
  static func latest(using session: URLSession) async throws -> StableVersion {
    var request = URLRequest(
      url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
    request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    request.setValue("TankPrint", forHTTPHeaderField: "User-Agent")
    let (data, response) = try await session.data(for: request)
    guard let http = response as? HTTPURLResponse, http.url == endpoint else {
      throw URLError(.badServerResponse)
    }
    return try parse(data, status: http.statusCode)
  }
}

/// Store meaning, not translated text, so a language change never triggers a request.
enum UpdateCheckState: Equatable, Sendable {
  enum Failure: Sendable {
    case offline, timeout, other
    init(_ error: Error) {
      switch (error as? URLError)?.code {
      case .notConnectedToInternet: self = .offline
      case .timedOut: self = .timeout
      default: self = .other
      }
    }
  }
  case idle, checking, upToDate(StableVersion), available(StableVersion), failed(Failure)

  var isFailure: Bool {
    if case .failed = self { return true }
    return false
  }
  var buttonTitle: String { isFailure ? tr("Retry") : tr("Check for Updates…") }
  var message: String? {
    switch self {
    case .idle, .available: return nil
    case .checking: return tr("Checking for updates…")
    case .upToDate(let v): return tr("Up to date. Latest stable version: %@", v)
    case .failed(.offline): return tr("You’re offline. Reconnect and try again.")
    case .failed(.timeout): return tr("The update check timed out. Try again.")
    case .failed(.other): return tr("Could not check for updates. Try again later.")
    }
  }
  var link: (title: String, url: URL)? {
    switch self {
    case .available(let v): return (tr("View TankPrint %@ on GitHub", v), v.page)
    case .failed: return (tr("Open GitHub Releases"), Updates.releases)
    default: return nil
    }
  }
}

/// One gate for the app menu and both windows. Change state *before* suspending.
@MainActor final class UpdateChecker: ObservableObject {
  @Published private(set) var state: UpdateCheckState = .idle
  private let current: StableVersion?
  private let fetch: @Sendable () async throws -> StableVersion

  init(installed: String = Updates.installed,
       fetch: @escaping @Sendable () async throws -> StableVersion = { try await Updates.latest() }) {
    current = StableVersion(installed)
    self.fetch = fetch
  }

  @discardableResult
  func check() -> Task<Void, Never>? {
    guard state != .checking else { return nil }
    state = .checking
    return Task {
      do {
        let latest = try await fetch()
        state = current.map { latest <= $0 } == true ? .upToDate(latest) : .available(latest)
      } catch {
        state = .failed(.init(error))
      }
    }
  }
}
