import Foundation
// iOS Simulator entry point: no UIApplication, printer picker or driver.
@main enum ResourceMain {
  static func main() async throws {
    guard CommandLine.arguments.count == 3 else { throw Problem("expected scenario and fixture root") }
    let dir = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
    switch CommandLine.arguments[1] {
    case "--fixtures": try AirPrintResources.fixtures(at: dir)
    case "--large": try AirPrintResources.stress("large", at: dir)
    case "--preview-large": try await AirPrintResources.previewLarge(at: dir)
    case "--photo": try AirPrintResources.stress("photo", at: dir)
    case "--png-fixtures": try PNGResources.fixtures(at: dir)
      case "--png-profile": try PNGResources.imageChecks(at: dir)
      case "--png-alpha": try PNGResources.stress("png-alpha", at: dir)
      case "--png": try PNGResources.stress("png", at: dir)
    case "--heic": try PNGResources.stress("heic", at: dir)
    default: throw Problem("unknown resource scenario")
    }
  }
}
