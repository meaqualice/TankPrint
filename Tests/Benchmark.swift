import PDFKit

@main struct Benchmark {
  @MainActor static func main() throws {
    let args = CommandLine.arguments
    let studio = Studio(
      recovery: RecoveryStore(
        folder: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)))
    studio.sample()
    let options = Options(color: 1, quality: args[1] == "600" ? 2 : 1, duplex: Int(args[2])!)
    let plan = Plan(counts: studio.counts, options: options, copies: Int(args[3])!)
    precondition(plan.fronts.count + plan.backs.count == 32)
    let files = try PrintFiles()
    let start = ProcessInfo.processInfo.systemUptime
    var bytes = 0
    for (faces, url) in [(plan.fronts, files.front), (plan.backs, files.back)] where !faces.isEmpty
    {
      try Renderer.write(studio.docs, faces, options, to: url)
      bytes += try url.resourceValues(forKeys: [.fileSizeKey]).fileSize!
    }
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    print(
      args[1], args[2], args[3], plan.sheets, usage.ru_maxrss, bytes,
      String(format: "%.2f", ProcessInfo.processInfo.systemUptime - start))
  }
}
