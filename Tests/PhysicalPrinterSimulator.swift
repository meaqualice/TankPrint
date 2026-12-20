import Foundation

// A mechanical model, not a print planner. Callers provide both ordered job streams.
// All arrays at the public boundary are top first. Angles are clockwise, viewed from above.
enum PaperPath {
  enum End: String, Codable { case top, bottom }
  enum Side: String, Codable { case a, b }
  enum Flip: String, Codable { case leftRight, endOverEnd, none }
  enum Edge: Int, Codable {
    case head = 0
    case left = 90
    case foot = 180
    case right = 270
  }

  struct Device: Codable {
    var pickup: End = .top
    var deposit: End = .top
    var faceDown = false
    var refeedOffset = 0
    var skipWhite = false
    var filterMark = false
    var ignoresCollation = false

    static let a = Device()
    static let b = Device(pickup: .bottom)
    static let c = Device(refeedOffset: 180)
    static let d = Device(pickup: .bottom, refeedOffset: 180)
    static let e = Device(skipWhite: true)
    static let f = Device(ignoresCollation: true)
  }

  // Document and copy are test metadata, never marks on an otherwise white sheet.
  // nil cell = padding. A white source page keeps its page number.
  struct Impression: Codable, Equatable, CustomStringConvertible {
    var document: String
    var copy: Int
    var cells: [Int?]
    var degrees: Int = 0
    var mark = false
    var whiteSource = false

    var description: String {
      let pages = cells.map { $0.map(String.init) ?? "_" }.joined(separator: ",")
      return "\(document)#\(copy)[\(pages)]@\(degrees)°" + (mark ? "+mark" : "")
        + (whiteSource ? "+white" : "")
    }
  }

  struct Sheet: Codable {
    let id: Int
    var up: Side = .a
    var head = 0
    // Both images are registered relative to the same physical head edge,
    // each seen from its own side. nil means untouched, including on a single pass.
    var a: Impression?
    var b: Impression?

    mutating func turn(_ flip: Flip) {
      guard flip != .none else { return }
      up = up == .a ? .b : .a
      head = ((flip == .leftRight ? 360 : 540) - head) % 360
    }

    mutating func printFace(_ face: Impression, offset: Int) -> Bool {
      guard (up == .a ? a : b) == nil else { return false }
      var ink = face
      ink.degrees = (face.degrees + offset + 360 - head) % 360
      if up == .a { a = ink } else { b = ink }
      return true
    }

    var visible: Impression? {
      guard var ink = up == .a ? a : b else { return nil }
      ink.degrees = (ink.degrees + head) % 360
      return ink
    }
  }

  struct Job: Codable {
    var faces: [Impression]
    var hardwareCopies = 1
    var collate = true
  }

  struct Reload: Codable {
    var flip: Flip = .leftRight
    // Which edge of the turned stack goes into the feeder first.
    var edge: Edge = .head
  }

  // Position is one-based in the emitted stream, after device copy expansion.
  struct Fault: Codable {
    enum Kind: String, Codable { case loseSheet, duplicateSheet, stopBefore }
    var pass: Int
    var position: Int
    var kind: Kind
  }

  struct Input: Codable {
    var name: String
    var device: Device
    var stock: Int
    var first: Job
    var second: Job?
    var reload = Reload()
    var fault: Fault? = nil
    var mediaEdge: Edge = .head
    var resumeAfterPause = false
  }

  struct Event: Codable {
    enum Action: String, Codable {
      case pick, printFace, deposit, flipStack, reload, skip, lose, duplicate
      case stopped, resumed, emptyFeeder, overprint
    }
    let action: Action
    let pass: Int
    let position: Int
    let sheet: Sheet?
    let remaining: Int
    let stacked: Int
    let feeder, tray: [Sheet]?
  }

  struct Result: Codable {
    var events = [Event]()
    var output = [Sheet]()
    var remaining = [Sheet]()
    var stopped: Event?
  }

  // Only the test harness owns the expected stack. Trace recording can be
  // disabled for exhaustive checks; no per-step copies of the whole stack.
  static func run(_ input: Input, tracing: Bool = true) -> Result {
    var result = Result()
    var feeder = (0..<input.stock).map { Sheet(id: $0 + 1) }[...]
    var tray = [Sheet]()  // in arrival order
    var pass = 1
    var position = 0
    let device = input.device

    func record(_ action: Event.Action, _ sheet: Sheet? = nil, stop: Bool = false) {
      guard tracing || stop else { return }
      let event = Event(
        action: action, pass: pass, position: position, sheet: sheet,
        remaining: feeder.count, stacked: tray.count,
        feeder: tracing ? Array(feeder) : nil, tray: tracing ? stack() : nil)
      if tracing { result.events.append(event) }
      if stop { result.stopped = event }
    }
    func stack() -> [Sheet] {
      device.deposit == .top ? Array(tray.reversed()) : tray
    }
    func feed(_ job: Job) {
      let collated = job.collate && !device.ignoresCollation
      for i in 0..<(job.faces.count * job.hardwareCopies) {
        position = i + 1
        let fault = input.fault
        let action = fault?.pass == pass && fault?.position == position ? fault?.kind : nil
        if action == .stopBefore {
          let next = device.pickup == .top ? feeder.first : feeder.last
          record(.stopped, next, stop: !input.resumeAfterPause)
          guard input.resumeAfterPause else { return }
          record(.resumed, next)
        }
        var face = job.faces[collated ? i % job.faces.count : i / job.hardwareCopies]
        if job.hardwareCopies > 1 {
          face.copy = 1 + (collated ? i / job.faces.count : i % job.hardwareCopies)
        }
        if device.filterMark { face.mark = false }
        if device.skipWhite && !face.mark
          && (face.whiteSource || face.cells.allSatisfy({ $0 == nil }))
        {
          record(.skip)
          continue
        }
        guard var sheet = device.pickup == .top ? feeder.popFirst() : feeder.popLast() else {
          record(.emptyFeeder, stop: true)
          return
        }
        record(.pick, sheet)
        guard sheet.printFace(face, offset: pass == 2 ? device.refeedOffset : 0) else {
          record(.overprint, sheet, stop: true)
          return
        }
        record(.printFace, sheet)
        if action == .loseSheet {
          record(.lose, sheet)
          continue
        }
        if device.faceDown { sheet.turn(.leftRight) }
        tray.append(sheet)
        record(.deposit, sheet)
        if action == .duplicateSheet {
          tray.append(sheet)
          record(.duplicate, sheet)
        }
      }
    }

    feed(input.first)
    if let second = input.second, result.stopped == nil {
      pass = 2
      position = 0
      var batch = stack()
      tray.removeAll(keepingCapacity: true)
      // The operator takes just the first output stack; unused fresh stock
      // is set aside. Turning a stack changes order, side AND edge coordinates.
      if input.reload.flip != .none { batch.reverse() }
      for i in batch.indices {
        batch[i].turn(input.reload.flip)
        batch[i].head =
          (batch[i].head + input.reload.edge.rawValue - input.mediaEdge.rawValue + 360) % 360
      }
      feeder = batch[...]
      record(.flipStack)
      for sheet in feeder { record(.reload, sheet) }
      feed(second)
    }
    result.output = stack()
    result.remaining = Array(feeder)
    return result
  }
}
