import Foundation

enum PrintSpaceError: LocalizedError {
  case overflow, unavailable, low
  var errorDescription: String? {
    switch self {
    case .overflow: return tr("Print data is too large to estimate safely.")
    case .unavailable: return tr("Cannot determine free space for printing.")
    case .low: return tr("Low disk space. Free space and try again.")
    }
  }
}

// Byte estimates for this pipeline, excluding the spooler's own storage.
// Count the source resources once per PDF and a page record per output face.
// Real file lengths replace estimates at the cache and recovery boundaries.
struct PrintBudget {
  static let reserve = 16 * 1024 * 1024
  static let manifest = 1024 * 1024
  static let pageRecord = 16 * 1024
  let cache, first, second, recovery, resume, atomic, peak: Int

  static func product(_ a: Int, _ b: Int) throws -> Int {
    let (value, overflow) = a.multipliedReportingOverflow(by: b)
    guard a >= 0, b >= 0, !overflow else { throw PrintSpaceError.overflow }
    return value
  }
  static func sum(_ terms: Int...) throws -> Int {
    try terms.reduce(0) { total, term in
      let (value, overflow) = total.addingReportingOverflow(term)
      guard term >= 0, !overflow else { throw PrintSpaceError.overflow }
      return value
    }
  }

  init(_ plan: DuplexPlanner) throws {
    let o = plan.options
    guard o.valid, (1...99).contains(plan.copies) else { throw PrintSpaceError.overflow }
    let scale = (o.quality == 2 ? 600.0 : 300.0) / 72
    let pixels = try Self.product(Int(ceil(o.size.width * scale)), Int(ceil(o.size.height * scale)))
    let perFace = max(256 * 1024, pixels / 16)
    let sets = plan.manualCopies
    let count = try Self.product(plan.layout.set.count, plan.automatic ? 2 : 1)
    let resources = try Self.product(count, perFace)
    let records = try Self.product(Self.product(count, sets), Self.pageRecord)
    first = try Self.sum(resources, records)
    second = plan.twoPass ? first : 0
    cache = sets > 1 ? try Self.sum(resources, Self.product(count, Self.pageRecord)) : 0
    recovery = plan.twoPass ? try Self.sum(first, second, Self.manifest) : 0
    resume = plan.twoPass ? try Self.sum(first, second) : 0
    atomic = plan.twoPass ? Self.manifest : 0
    peak = try Self.sum(first, second, cache, recovery, resume, atomic)
  }
}

struct PrintSpace: Sendable {
  var available: @Sendable (URL) throws -> Int = { directory in
    var path = directory
    while !FileManager.default.fileExists(atPath: path.path) {
      let parent = path.deletingLastPathComponent()
      guard parent.path != path.path else { throw PrintSpaceError.unavailable }
      path = parent
    }
    guard
      let bytes = try path.resourceValues(forKeys: [.volumeAvailableCapacityKey])
        .volumeAvailableCapacity
    else { throw PrintSpaceError.unavailable }
    return bytes
  }

  func require(_ directory: URL, _ bytes: Int = 0) throws {
    let needed = try PrintBudget.sum(bytes, PrintBudget.reserve)
    guard try available(directory) >= needed else { throw PrintSpaceError.low }
  }

  static func size(_ url: URL) throws -> Int {
    guard let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes >= 0
    else { throw PrintSpaceError.unavailable }
    return bytes
  }

  func checkStart(_ plan: DuplexPlanner, work: URL, recovery: URL) throws {
    let budget = try PrintBudget(plan)
    // Budget simultaneous use on the working volume and independently check
    // Application Support, which can reside on another volume.
    try require(work, budget.peak)
    if plan.twoPass {
      try require(
        recovery.deletingLastPathComponent(),
        PrintBudget.sum(budget.recovery, budget.atomic))
    }
  }
}

// Worker-local counters. The optional observer samples complete files while
// the reusable set still exists, before its deferred cleanup.
final class RenderStatistics {
  private(set) var sourceFaces = 0
  private(set) var writtenFaces = 0
  var observeFiles: (() throws -> Void)?
  var firstRender: (() -> Void)?
  func rendered(_ face: Face) {
    guard !face.isPadding else { return }
    sourceFaces += 1
    if sourceFaces == 1 { firstRender?() }
  }
  func wrote() { writtenFaces += 1 }
}
