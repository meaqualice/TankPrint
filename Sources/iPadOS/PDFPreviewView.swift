import PDFKit
import SwiftUI
import UIKit

struct PDFPreviewView: UIViewRepresentable {
  let data: Data
  let showBoundary: Bool
  let area: CGRect
  let sheetSize: CGSize
  let zoom: Double

  func makeUIView(context: Context) -> PDFView {
    let view = PDFView()
    view.autoScales = true
    view.displayMode = .singlePage
    view.displayDirection = .vertical
    view.backgroundColor = .secondarySystemBackground
    view.pageBreakMargins = .init(top: 12, left: 12, bottom: 12, right: 12)
    return view
  }

  func updateUIView(_ view: PDFView, context: Context) {
    if context.coordinator.lastData != data {
      context.coordinator.lastData = data
      view.document = PDFDocument(data: data)
      view.goToFirstPage(nil)
      context.coordinator.baseScale = nil
    }
    if showBoundary, let document = view.document, let page = document.page(at: 0) {
      let existing = page.annotations.filter { $0.userName == "TankPrintBoundary" }
      for annotation in existing { page.removeAnnotation(annotation) }
      let rect = area.intersection(CGRect(origin: .zero, size: sheetSize))
      if !rect.isNull && !rect.isEmpty {
        let annotation = PDFAnnotation(bounds: rect, forType: .square, withProperties: nil)
        annotation.userName = "TankPrintBoundary"
        annotation.color = .systemBlue.withAlphaComponent(0.65)
        let border = PDFBorder()
        border.lineWidth = 1
        border.style = .dashed
        border.dashPattern = [4, 3]
        annotation.border = border
        page.addAnnotation(annotation)
      }
    } else if let page = view.document?.page(at: 0) {
      let existing = page.annotations.filter { $0.userName == "TankPrintBoundary" }
      for annotation in existing { page.removeAnnotation(annotation) }
    }

    if abs(zoom - 1.0) < 0.01 {
      view.autoScales = true
      context.coordinator.baseScale = nil
    } else {
      if context.coordinator.baseScale == nil {
        view.autoScales = true
        view.layoutDocumentView()
        context.coordinator.baseScale = max(view.scaleFactor, 0.1)
      }
      view.autoScales = false
      let target = (context.coordinator.baseScale ?? 1.0) * CGFloat(zoom)
      if abs(view.scaleFactor - target) > 0.01 {
        view.scaleFactor = target
      }
    }
  }

  func makeCoordinator() -> Coordinator { Coordinator() }

  final class Coordinator {
    var lastData: Data?
    var baseScale: CGFloat?
  }
}

struct OriginalThumbnail: View {
  let source: Source
  let page: Int
  @State private var image: UIImage?

  var body: some View {
    ZStack {
      Color(uiColor: .secondarySystemGroupedBackground)
      if let image {
        Image(uiImage: image)
          .resizable()
          .scaledToFit()
          .padding(3)
      } else {
        ProgressView().controlSize(.small)
      }
    }
    .frame(width: 76, height: 96)
    .clipShape(RoundedRectangle(cornerRadius: 6))
    .task(id: "\(source.id.uuidString)-\(page)") {
      image = nil
      let doc = source, index = page
      do {
        let data = try await BackgroundRead.run(seconds: 30) { _ in
          autoreleasepool { doc.thumbnailData(page: index, size: CGSize(width: 152, height: 192)) }
        }
        try Task.checkCancellation()
        image = data.flatMap { UIImage(data: $0) }
      } catch { /* A new page or a closed view doesn't need this thumbnail. */ }
    }
  }
}

struct ImposedThumbnail: View {
  let request: PreviewRequest
  let cache: PreviewCache
  @State private var image: UIImage?

  var body: some View {
    ZStack {
      Color(uiColor: .secondarySystemGroupedBackground)
      if let image {
        Image(uiImage: image)
          .resizable()
          .scaledToFit()
          .padding(3)
      } else {
        ProgressView().controlSize(.small)
      }
    }
    .frame(width: 76, height: 96)
    .clipShape(RoundedRectangle(cornerRadius: 6))
    .task(id: request.key) {
      image = nil
      guard let data = try? await cache.render(request) else { return }
      do {
        let bytes = try await BackgroundRead.run(seconds: 30) { _ in
          autoreleasepool {
            PDFDocument(data: data)?.page(at: 0)?.thumbnail(
              of: CGSize(width: 152, height: 192), for: .mediaBox).pngData()
          }
        }
        try Task.checkCancellation()
        image = bytes.flatMap { UIImage(data: $0) }
      } catch { /* The next page owns its own request. */ }
    }
  }
}
