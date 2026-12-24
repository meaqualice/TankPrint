import PDFKit
import SwiftUI
import UIKit

struct PDFPreviewView: UIViewRepresentable {
  let data: Data
  let showBoundary: Bool
  let area: CGRect
  let sheetSize: CGSize
  let zoom: Double
  var identifier = "preview.canvas"
  var reset = 0

  func makeUIView(context: Context) -> PDFView {
    let view = FitPDFView()
    view.accessibilityIdentifier = identifier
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
      context.coordinator.documentChanged = true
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

    if let fitView = view as? FitPDFView {
      fitView.setZoom(zoom, documentChanged: context.coordinator.documentChanged || context.coordinator.lastReset != reset)
      context.coordinator.lastReset = reset
      context.coordinator.documentChanged = false
    }
  }

  func makeCoordinator() -> Coordinator { Coordinator() }

  final class Coordinator {
    var lastData: Data?
    var documentChanged = false
    var lastReset = 0
  }
}

// Keep magnification relative to the current fitted page when the actual iPad
// window is resized or rotated. PDFKit remains responsible for pinch/pan.
private final class FitPDFView: PDFView {
  private var desiredZoom = 1.0
  private var fittedSize = CGSize.zero
  private var needsFit = true

  func setZoom(_ zoom: Double, documentChanged: Bool) {
    guard desiredZoom != zoom || documentChanged || fittedSize != bounds.size else { return }
    desiredZoom = zoom
    needsFit = true
    setNeedsLayout()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    guard document != nil, bounds.width > 0, bounds.height > 0,
      needsFit || fittedSize != bounds.size else { return }
    needsFit = false
    fittedSize = bounds.size
    if abs(desiredZoom - 1) < 0.01 {
      autoScales = false
      autoScales = true
    } else {
      let fit = scaleFactorForSizeToFit
      guard fit.isFinite, fit > 0 else { return }
      autoScales = false
      let target = fit * CGFloat(desiredZoom)
      if abs(scaleFactor - target) > 0.01 { scaleFactor = target }
    }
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
          autoreleasepool { Platform.pdfThumbnailData(data, size: CGSize(width: 152, height: 192)) }
        }
        try Task.checkCancellation()
        image = bytes.flatMap { UIImage(data: $0) }
      } catch { /* The next page owns its own request. */ }
    }
  }
}
