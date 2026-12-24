import SwiftUI
import UniformTypeIdentifiers

// A shareable report can only be made from known fields. Never append raw
// errors, spooler output, filenames, printer/queue identifiers or option values.
struct DiagnosticCopy: Identifiable, Sendable {
  enum PlatformName: String { case macOS, iPadOS }
  let id = UUID()
  let text: String
  var data: Data { Data(text.utf8) }
  private init(_ lines: [String]) { text = lines.joined(separator: "\n") }

  private static func settings(_ options: Options, copies: Int) -> [String] {
    func known(_ labels: [String], _ index: Int) -> String {
      labels.indices.contains(index) ? labels[index] : tr("Unknown")
    }
    return [
      tr("Color: %@", known(Options.colors, options.color)),
      tr("Duplex: %@", known(Options.duplex, options.duplex)),
      tr(
        "Pages per side: %@", Options.per.contains(options.up) ? String(options.up) : tr("Unknown")),
      tr("Copies: %@", (1...99).contains(copies) ? String(copies) : tr("Unknown")),
    ]
  }

  static func summary(
    _ platform: PlatformName, selected: Bool, state: DeviceState, options: Options, copies: Int,
    events: [DiagnosticEvent: Int] = [:]
  ) -> Self {
    var lines =
      [
        "TankPrint " + (StableVersion(Updates.installed)?.description ?? tr("Unknown")) + " · "
          + platform.rawValue,
        tr("Redacted diagnostics"),
        tr("Printer selected: %@", selected ? tr("Yes") : tr("No")),
        tr("Printer state: %@", state.label),
      ] + settings(options, copies: copies)
    if !events.isEmpty {
      lines += ["", tr("Diagnostic event counts (no timestamps or messages)")]
      for event in DiagnosticEvent.allCases {
        if let count = events[event], count > 0 {
          lines.append("\(event.rawValue): \(min(count, 9999))")
        }
      }
    }
    return Self(lines)
  }

  static var unsupportedProbe: Self { Self([tr("IPP validation unavailable on this platform.")]) }

  // Raw IPP status codes are reduced to known meanings; no server-supplied string crosses this boundary.
  static func ink(printer: Printer, request: Submission, validate: (Int32, Bool) -> Int?) -> Self {
    func result(_ code: Int?) -> String {
      guard let code else { return tr("Unknown") }
      switch code {
      case 0: return "successful-ok"
      case 1: return "successful-ok-ignored-or-substituted-attributes"
      case 2: return "successful-ok-conflicting-attributes"
      case 0x040B: return "client-error-attributes-or-values-not-supported"
      case 0x0400...0x04FF: return tr("IPP client error")
      case 0x0500...0x05FF: return tr("IPP server error")
      default: return tr("Unknown")
      }
    }
    func advertised(_ values: [String]?, allowed: Set<String>) -> String {
      guard let values, !values.isEmpty else { return tr("Unknown") }
      return values.contains(where: allowed.contains) ? tr("Yes") : tr("No")
    }
    var lines =
      ["TankPrint · " + tr("Redacted diagnostics"), tr("Current application settings")]
      + settings(request.options, copies: request.copies)
    lines += [
      tr("Advertised modes"),
      "monochrome: " + advertised(request.profile?.colors, allowed: ["monochrome"]),
      "1200dpi: " + advertised(request.profile?.resolutions, allowed: ["1200dpi", "1200x1200dpi"]),
      tr("Independent IPP checks without document data"),
    ]
    for mode: Int32 in 1...3 {
      var fields = ["ipp-attribute-fidelity=true"]
      if mode & 1 != 0 { fields.append("print-color-mode=monochrome") }
      if mode & 2 != 0 { fields.append("printer-resolution=1200dpi") }
      let local = result(validate(mode, false))
      let remote = printer.network ? result(validate(mode, true)) : tr("Unknown")
      lines += [
        "", fields.joined(separator: " "), "CUPS Validate-Job · " + local,
        "IPP Validate-Job · " + remote,
      ]
    }
    lines += ["", tr("Validation does not confirm forwarding, ink use or physical resolution.")]
    for field in [
      tr("CUPS forwarding"), tr("Device receipt"), tr("Black ink only"), tr("Physical 1200 dpi"),
    ] {
      lines.append(field + " · " + tr("Unknown"))
    }
    return Self(lines)
  }
}

// Stable, bounded event vocabulary. No API exists for logging arbitrary text.
enum DiagnosticEvent: String, CaseIterable, Sendable {
  case launchWithPrinter, launchWithoutPrinter, refreshStarted, refreshFinished
  case preflightBlocked, printPrepared, pickerBusy, pickerNoWindow, probeReached, probeUnreachable
  case contactOnMainThread, contactDuringPicker, printStarted, printNotStarted, paperChosen
  case optionsPresented, optionsDismissed, jobStarted, jobFinished, identityMismatch, printerOffline
}

// Write-only: the exporter may only receive a frozen, allowlisted copy.
struct DiagnosticTextFile: FileDocument {
  static var readableContentTypes: [UTType] { [.plainText] }
  let copy: DiagnosticCopy
  init(_ copy: DiagnosticCopy) { self.copy = copy }
  init(configuration: ReadConfiguration) throws { throw CocoaError(.fileReadUnsupportedScheme) }
  var contents: FileWrapper { FileWrapper(regularFileWithContents: copy.data) }
  func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { contents }
}

struct DiagnosticPreviewButton: View {
  let label: String
  let filename: String
  let snapshot: () -> DiagnosticCopy
  @State private var preview: DiagnosticCopy?

  var body: some View {
    Button(label) { preview = snapshot() }
      .sheet(item: $preview) { copy in DiagnosticPreview(copy: copy, filename: filename) }
  }
}

private struct DiagnosticPreview: View {
  let copy: DiagnosticCopy
  let filename: String
  @Environment(\.dismiss) private var dismiss
  @State private var saving = false
  @State private var error: String?
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(tr("Redacted diagnostics")).font(.title2.bold())
      Text(
        tr(
          "Review before sharing. Only the text below will be exported; it cannot restore settings. Names, addresses, paths and raw logs are excluded."
        )
      )
      .font(.callout).foregroundStyle(.secondary)
      Divider()
      ScrollView {
        Text(verbatim: copy.text).font(.system(.body, design: .monospaced))
          .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
      }
      if let error { Text(error).font(.caption).foregroundStyle(.red) }
      Divider()
      HStack {
        Button(tr("Close")) { dismiss() }.keyboardShortcut(.cancelAction)
        Spacer()
        ShareLink(item: copy.text) { Label(tr("Share copy"), systemImage: "square.and.arrow.up") }
        Button(tr("Save copy…")) { saving = true }
      }
    }
    .padding(20)
    #if os(macOS)
      .frame(minWidth: 500, minHeight: 380)
    #endif
    .fileExporter(
      isPresented: $saving, document: DiagnosticTextFile(copy), contentType: .plainText,
      defaultFilename: filename
    ) { result in
      if case .failure(let failure) = result, (failure as? CocoaError)?.code != .userCancelled {
        error = failure.localizedDescription
      }
    }
  }
}

extension View {
  func presetBackupWarning(isPresented: Binding<Bool>, export: @escaping () -> Void) -> some View {
    confirmationDialog(
      tr("Export a restorable preset backup?"), isPresented: isPresented, titleVisibility: .visible
    ) {
      Button(tr("Export backup…"), action: export)
      Button(tr("Cancel"), role: .cancel) {}
    } message: {
      Text(
        tr(
          "Unlike a redacted diagnostic copy, this backup keeps preset names, printer or queue identifiers and exact settings for import. Share only with people you trust."
        ))
    }
  }
}
