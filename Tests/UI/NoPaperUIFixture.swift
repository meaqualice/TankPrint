#if DEBUG && targetEnvironment(simulator)
import Foundation
import SwiftUI

// Built only into the Debug simulator product. No network, system picker,
// printer/queue enumeration or job submission is available through this driver.
enum NoPaperUIFixture {
  static let enabled = ProcessInfo.processInfo.environment["TANKPRINT_M4_UI"] == "no-paper"
  static let compact = ProcessInfo.processInfo.environment["TANKPRINT_M4_WIDTH"] == "375"

  static var guardDefaults: UserDefaults { UserDefaults(suiteName: "TankPrint.M4NoPaperGuard")! }
  static func refuse() -> Error {
    // Sticky for the lifetime of this dedicated test simulator. A later app
    // launch cannot erase an unexpected handoff attempt and turn a failure green.
    guardDefaults.set(true, forKey: "attemptedHandoff")
    return CocoaError(.userCancelled)
  }

  @MainActor static func model() -> iPadModel {
    // A private launch-specific defaults suite prevents a previous simulated
    // selection (or a Studio setting) from leaking into a later test launch.
    let defaults = UserDefaults(suiteName: "TankPrint.UIFixture.\(UUID().uuidString)")!
    return iPadModel(driver: NoPaperUIPrinter(), context: WorkspaceContext(defaults: defaults))
  }
}

struct NoPaperUIBadge: View {
  @AppStorage("attemptedHandoff", store: NoPaperUIFixture.guardDefaults) private var forbidden = false
  var body: some View {
    Text(forbidden ? "Forbidden handoff" : "No-paper UI")
      .font(.system(size: 9, weight: .medium))
      .padding(2).background(.regularMaterial).allowsHitTesting(false)
      .accessibilityIdentifier(forbidden ? "m4.driver.forbidden" : "m4.driver.no-paper")
  }
}

private final class NoPaperUIPrinter: AirPrintDriver, @unchecked Sendable {
  private let lock = NSLock()
  @MainActor private var picks = 0
  private var contacts = 0
  private static let uri = URL(string: "ipps://tankprint-fixture.invalid/queue")!
  private static let printer = SavedAirPrintPrinter(urlString: uri.absoluteString,
    name: "M4 Fixture Printer", makeAndModel: "Synthetic", supportsDuplex: true)

  @MainActor func pickPrinter(current: URL?) async -> AirPrintPickerResult {
    picks += 1
    switch picks {
    case 1, 4: return .cancelled
    case 2: return .unreachable(Self.uri)
    default: return .selected(Self.printer)
    }
  }

  func contact(url: URL, timeout: Double) -> AirPrintContactResult {
    precondition(url == Self.uri, "Unexpected real-printer URL in no-paper UI check")
    let reachable = lock.withLock { contacts += 1; return contacts > 1 }
    return AirPrintContactResult(reachable: reachable, name: reachable ? Self.printer.name : nil,
      makeAndModel: nil, supportsDuplex: reachable)
  }

  @MainActor func presentSystemPrintSheet(packet: AirPrintPacket, request: Submission,
    attempt: UUID?) async throws -> Bool {
    throw NoPaperUIFixture.refuse()
  }
  func printPDF(to url: URL, packet: AirPrintPacket, request: Submission, attempt: UUID?,
    authorizeHandoff: AirPrintHandoff) throws -> AirPrintPaperMatch? {
    throw NoPaperUIFixture.refuse()
  }
}
#endif
