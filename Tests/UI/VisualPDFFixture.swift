import Foundation

// Generate a legal 4,096-page, >96 MiB PDF in the UI test runner, not in the
// application process. Page streams have visible alternating magenta/green
// rectangles and valid PDF comments. No downloaded or personal file is used.
enum VisualPDFFixture {
  static let pages = 4096
  static func make(in directory: URL) throws -> URL {
    let url = directory.appendingPathComponent("M4-Visible-\(UUID().uuidString).pdf")
    guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
      throw CocoaError(.fileWriteUnknown)
    }
    let fh = try FileHandle(forWritingTo: url)
    defer { try? fh.close() }
    var offsets = [0], offset = 0
    func bytes(_ data: Data) throws { try fh.write(contentsOf: data); offset += data.count }
    func text(_ string: String) throws { try bytes(Data(string.utf8)) }
    func obj(_ n: Int) throws { precondition(offsets.count == n); offsets.append(offset); try text("\(n) 0 obj\n") }
    try text("%PDF-1.4\n"); try obj(1); try text("<< /Type /Catalog /Pages 2 0 R >>\nendobj\n")
    try obj(2)
    let kids = (0..<pages).map { "\(3 + 2*$0) 0 R" }.joined(separator: " ")
    try text("<< /Type /Pages /Count \(pages) /Kids [\(kids)] >>\nendobj\n")
    let padding = "%" + String(repeating: "x", count: 24 * 1024) + "\n"
    let streams = ["0.88 0.04 0.72", "0.1 0.86 0.08"].map {
      Data(("\($0) rg 16 18 268 382 re f\n" + padding).utf8)
    }
    for i in 0..<pages {
      let id = 3 + i * 2, stream = streams[i % 2]
      try obj(id)
      try text("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 420] /Resources << >> /Contents \(id+1) 0 R >>\nendobj\n")
      try obj(id+1); try text("<< /Length \(stream.count) >>\nstream\n"); try bytes(stream)
      try text("endstream\nendobj\n")
    }
    let xref = offset
    try text("xref\n0 \(offsets.count)\n0000000000 65535 f \n")
    for value in offsets.dropFirst() { try text(String(format: "%010d 00000 n \n", value)) }
    try text("trailer\n<< /Size \(offsets.count) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n")
    try fh.synchronize()
    guard offset > 96 * 1024 * 1024 else { throw CocoaError(.fileWriteUnknown) }
    return url
  }
}
