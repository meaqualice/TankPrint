import CoreGraphics
import Foundation
import PDFKit

#if canImport(AppKit)
  import AppKit
#elseif canImport(UIKit)
  import CoreText
  import UIKit
#endif

enum Platform {
  static func imagePDFPage(from data: Data) -> PDFPage? {
    #if canImport(AppKit)
      guard let image = NSImage(data: data) else { return nil }
      return PDFPage(image: image)
    #elseif canImport(UIKit)
      guard let image = UIImage(data: data) else { return nil }
      return PDFPage(image: image)
    #else
      return nil
    #endif
  }

  static func availableDiskCapacity(at directory: URL) throws -> Int? {
    #if os(macOS)
      return try directory.resourceValues(forKeys: [.volumeAvailableCapacityKey])
        .volumeAvailableCapacity
    #else
      guard
        let bytes = try directory.resourceValues(forKeys: [
          .volumeAvailableCapacityForImportantUsageKey
        ]).volumeAvailableCapacityForImportantUsage
      else { return nil }
      return Int(clamping: bytes)
    #endif
  }

  static func withMonospacedText(
    in context: CGContext,
    _ draw: (_ drawText: (String, CGFloat, CGFloat, CGFloat) -> Void) -> Void
  ) {
    #if canImport(AppKit)
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
      defer { NSGraphicsContext.restoreGraphicsState() }
      draw { string, x, y, size in
        (string as NSString).draw(
          at: NSPoint(x: x, y: y),
          withAttributes: [
            .font: NSFont.monospacedSystemFont(ofSize: size, weight: .medium),
            .foregroundColor: NSColor.black,
          ])
      }
    #elseif canImport(UIKit)
      draw { string, x, y, size in
        let font = UIFont.monospacedSystemFont(ofSize: size, weight: .medium)
        let attributed = NSAttributedString(
          string: string,
          attributes: [
            .font: font,
            .foregroundColor: UIColor.black,
          ])
        let line = CTLineCreateWithAttributedString(attributed)
        context.saveGState()
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: x, y: y - font.descender)
        CTLineDraw(line, context)
        context.restoreGState()
      }
    #endif
  }
}
