import Combine
import PDFKit

// Editing, page anchors, drafts and cache invalidation are window-local.
// The active queue is read only to resolve a saved feed calibration.
@MainActor final class DocumentSession: ObservableObject {
  private let settings: WorkspaceSettings
  private let selectedQueue: () -> String
  init(settings: WorkspaceSettings, selectedQueue: @escaping () -> String) {
    self.settings = settings
    self.selectedQueue = selectedQueue
  }
  var padding: BlankPolicy {
    settings.markedQueues.contains(selectedQueue()) ? .mark : .blank
  }
  var calibration: FeedProfile? { settings.calibrations[selectedQueue()] }
  @Published var thumbnails = false
  @Published var showLargePreview = false
  struct PageAnchor {
    let document: UUID
    let page: Int
  }
  private var anchor: PageAnchor?
  var selectionAnchor: Int? {
    get {
      guard let anchor else { return nil }
      var start = 0
      for doc in docs {
        if doc.id == anchor.document {
          return anchor.page < doc.document.pageCount ? start + anchor.page : nil
        }
        start += doc.document.pageCount
      }
      return nil
    }
    set {
      anchor = nil
      guard var page = newValue, page >= 0 else { return }
      for doc in docs {
        if page < doc.document.pageCount {
          anchor = PageAnchor(document: doc.id, page: page)
          return
        }
        page -= doc.document.pageCount
      }
    }
  }
  @Published var docs = [Source]()
  @Published var o = Options() {
    didSet {
      if only && o.booklet {
        let n = index
        pageMode = .ranges
        rangeText = String(n + 1)
      }
      guard !only, oldValue.up != o.up || oldValue.layout.mode != o.layout.mode else { return }
      let previous = DuplexPlanner(counts: counts, options: oldValue, selection: chosen).faces
      guard previous.indices.contains(index), let anchor = previous[index].pages.first else {
        index = 0
        return
      }
      index = faces.firstIndex { $0.doc == previous[index].doc && $0.pages.contains(anchor) } ?? 0
    }
  }
  @Published var index = 0
  @Published var copies = 1
  @Published var tab = 0
  @Published var quick = false
  @Published var advanced = false
  @Published var pageMode: PageMode = .all {
    didSet {
      index = 0
      selectionAnchor = nil
    }
  }
  @Published var rangeText = "" {
    didSet {
      index = 0
      selectionAnchor = nil
    }
  }
  var only: Bool { pageMode == .single }
  var total: Int { counts.reduce(0, +) }
  private struct RangeKey: Equatable {
    let text: String
    let total: Int
    let language: String
  }
  private var parsed: (RangeKey, IndexSet, String?)?
  private var parsedRange: (RangeKey, IndexSet, String?) {
    let key = RangeKey(text: rangeText, total: total, language: settings.language.code)
    if let parsed, parsed.0 == key { return parsed }
    let result: (RangeKey, IndexSet, String?)
    do { result = (key, try PageRanges.parse(rangeText, total: key.total), nil) } catch {
      result = (key, IndexSet(), error.localizedDescription)
    }
    parsed = result
    return result
  }
  var rangeError: String? { pageMode == .ranges && !docs.isEmpty ? parsedRange.2 : nil }
  var chosen: IndexSet? { pageMode == .ranges ? parsedRange.1 : nil }
  var canPrint: Bool { o.valid && o.fitsGrid && !docs.isEmpty && rangeError == nil && focus != nil }
  var isBack: Bool {
    let list = faces
    guard list.indices.contains(index) else { return false }
    var start = 0
    var end = index
    while start < end {
      let mid = (start + end) / 2
      if list[mid].doc < list[index].doc { start = mid + 1 } else { end = mid }
    }
    return (index - start) % 2 == 1
  }
  @Published var boundary = false
  @Published var zoom = 1.0
  let previewCache = PreviewCache()
  func previewRequests() -> [PreviewRequest] {
    let list = faces
    return [index, index - 1, index + 1].compactMap { i in
      guard list.indices.contains(i) else { return nil }
      let f = list[i]
      let cells =
        only && o.layout.mode == .repeatPage ? Array(repeating: f.cells[0], count: o.up) : f.cells
      return PreviewRequest(docs[f.doc], cells, o, rotate: f.rotate)
    }
  }
  var counts: [Int] { docs.map { $0.document.pageCount } }
  private struct PlanKey: Equatable {
    let documents: [UUID], counts: [Int]
    let options: Options
    let selected: IndexSet?
    let single, reverseFirst, rotateSecond: Bool
    let padding: BlankPolicy
    let copies: Int
  }
  // One full imposition per session. Single-page navigation still shows all
  // originals, while its small print plan contains only the chosen page.
  private var lastPlan: (PlanKey, DuplexPlanner)?
  private(set) var planBuilds = 0
  private var imposition: (PlanKey, DuplexPlanner) {
    var layout = o
    if only {
      layout.layout.mode = .grid
      layout.up = 1
    }
    let key = PlanKey(
      documents: docs.map(\.id), counts: counts, options: layout,
      selected: chosen, single: only, reverseFirst: o.manual && calibration?.reverseFirst == true,
      rotateSecond: o.manual && calibration?.rotateSecond == true,
      padding: o.duplex == 0 ? .blank : padding, copies: copies)
    if let lastPlan, lastPlan.0 == key { return lastPlan }
    let value = DuplexPlanner(
      counts: key.counts, options: layout, copies: copies,
      reverseFirst: key.reverseFirst, rotateSecond: key.rotateSecond, selection: key.selected,
      documents: key.documents, padding: key.padding)
    planBuilds += 1
    let result = (key, value)
    lastPlan = result
    return result
  }
  var faces: [Face] { imposition.1.faces }
  var focus: Face? {
    let f = faces
    return f.indices.contains(index) ? f[index] : nil
  }
  private var singlePlan: (PlanKey, Int, DuplexPlanner)?
  var plan: DuplexPlanner {
    if !only { return imposition.1 }
    let key = imposition.0
    if let cached = singlePlan, cached.0 == key, cached.1 == index, cached.2.options == o {
      return cached.2
    }
    let selected = focus.map { ($0.doc, $0.pages[0]) }
    let result = DuplexPlanner(
      counts: key.counts, options: o, copies: copies, current: selected,
      reverseFirst: key.reverseFirst, rotateSecond: key.rotateSecond,
      selection: selected == nil ? IndexSet() : nil, documents: key.documents, padding: key.padding)
    singlePlan = (key, index, result)
    return result
  }
  var summary: String {
    if let chosen {
      return tr(
        "Selected pages: %@ · Copies: %@ · Sheets: %@", chosen.count, copies, plan.sheets)
    }
    return tr(
      "Files: %@ · Copies: %@ · Sheets: %@", only ? 1 : docs.count, copies, plan.sheets)
  }

  func copyDraft(from source: DocumentSession) {
    docs = source.docs
    o = source.o
    pageMode = source.pageMode
    rangeText = source.rangeText
    index = source.index
    anchor = source.anchor
    copies = source.copies
    zoom = source.zoom
    advanced = source.advanced
    boundary = source.boundary
    quick = true
  }
  private struct Draft {
    let docs: [Source], options: Options, mode: PageMode, range: String
    let index: Int, copies: Int, zoom: Double, quick: Bool, tab: Int, queue: String
    let boundary: Bool, advanced: Bool, thumbnails: Bool
    let anchor: PageAnchor?
  }
  private var drafts = [Draft]()
  var hasDraft: Bool { !drafts.isEmpty }

  func restoreDraft() -> String? {
    if let draft = drafts.popLast() {
      docs = draft.docs
      pageMode = .all
      o = draft.options
      pageMode = draft.mode
      rangeText = draft.range
      index = draft.index
      anchor = draft.anchor
      copies = draft.copies
      zoom = draft.zoom
      boundary = draft.boundary
      advanced = draft.advanced
      thumbnails = draft.thumbnails
      tab = draft.tab
      quick = draft.quick
      return draft.queue
    }
    quick = false
    tab = 0
    return nil
  }

  struct ImportBatch: Identifiable {
    let id = UUID()
    let sources: [Source]
    let failures: [String]
    let external: Bool
  }
  @Published var importReview: ImportBatch?
  func accept(_ added: [Source], external: Bool, independent: Bool, queue: String) {
    guard !added.isEmpty else { return }
    // A print-dialog job must never include earlier documents.
    if external || (quick && !independent) {
      if !docs.isEmpty {
        drafts.append(
          Draft(
            docs: docs, options: o, mode: pageMode, range: rangeText, index: index, copies: copies,
            zoom: zoom, quick: quick, tab: tab, queue: queue, boundary: boundary,
            advanced: advanced, thumbnails: thumbnails, anchor: anchor))
      }
      docs = added
      quick = true
    } else if !docs.isEmpty {
      editQueue { $0 += added }
      tab = 0
      return
    } else {
      docs = added
    }
    tab = 0
    index = 0
    pageMode = .all
    rangeText = ""
    copies = 1
  }
  // Preserve the same source pages when the user reorders files in the queue.
  func editQueue(_ change: (inout [Source]) -> Void) {
    let oldAnchor = self.anchor
    let oldDocs = docs
    let selected = chosen
    let anchor = focus
    var updated = docs
    change(&updated)
    docs = updated
    index = 0
    if let selected {
      var starts = [UUID: Int]()
      var start = 0
      for doc in oldDocs {
        starts[doc.id] = start
        start += doc.document.pageCount
      }
      var kept = [Int]()
      var base = 0
      for doc in updated {
        let length = doc.document.pageCount
        if let old = starts[doc.id] {
          for i in 0..<length where selected.contains(old + i) { kept.append(base + i) }
        }
        base += length
      }
      rangeText = PageRanges.label(kept)
    }
    if let oldAnchor, updated.contains(where: { $0.id == oldAnchor.document }) {
      self.anchor = oldAnchor
    } else {
      self.anchor = nil
    }
    if let anchor, let first = anchor.pages.first,
      let source = updated.firstIndex(where: { $0.id == oldDocs[anchor.doc].id })
    {
      index = faces.firstIndex { $0.doc == source && $0.pages.contains(first) } ?? 0
    } else if only && !updated.isEmpty {
      pageMode = .ranges
      rangeText = ""
    }
  }
  var sourceURLs: [URL] {
    var urls = docs.compactMap(\.originalURL)
    urls += drafts.flatMap { $0.docs.compactMap(\.originalURL) }
    urls += importReview?.sources.compactMap(\.originalURL) ?? []
    return urls
  }
  var focusedPages: IndexSet {
    guard let f = focus else { return [] }
    let offset = counts.prefix(f.doc).reduce(0, +)
    return IndexSet(f.pages.map { offset + $0 })
  }
  var includedPages: IndexSet {
    only ? focusedPages : chosen ?? IndexSet(integersIn: 0..<total)
  }
  func jump(to global: Int) {
    guard (0..<total).contains(global) else { return }
    var offset = 0
    for (doc, count) in counts.enumerated() {
      defer { offset += count }
      guard global < offset + count else { continue }
      if let i = faces.firstIndex(where: { $0.doc == doc && $0.pages.contains(global - offset) }) {
        index = i
      }
      return
    }
  }
  func selectPage(_ n: Int, command: Bool = false, shift: Bool = false, exclude: Bool = false) {
    guard (0..<total).contains(n) else { return }
    var set = includedPages
    let anchor = selectionAnchor ?? focusedPages.first ?? n
    if exclude {
      set.remove(n)
    } else if shift {
      if !command { set = [] }
      set.insert(integersIn: min(n, anchor)..<(max(n, anchor) + 1))
    } else if command {
      if pageMode == .all { set = selectionAnchor.map { IndexSet(integer: $0) } ?? [] }
      if set.contains(n) { set.remove(n) } else { set.insert(n) }
    } else if only || pageMode == .all {
      jump(to: n)
      selectionAnchor = n
      return
    } else {
      set = IndexSet(integer: n)
    }
    pageMode = .ranges
    rangeText = PageRanges.label(Array(set))
    selectionAnchor = shift ? anchor : n
    if let target = set.integerGreaterThanOrEqualTo(n) ?? set.last { jump(to: target) }
  }
  func turn(_ delta: Int) {
    index = max(0, min(index + delta, faces.count - 1))
  }
  func magnify(_ delta: Double) {
    zoom = delta == 0 ? 1 : min(3, max(0.5, zoom + delta))
  }
}
