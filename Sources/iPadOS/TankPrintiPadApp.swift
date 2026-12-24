import SwiftUI

@main
struct TankPrintiPadApp: App {
  @StateObject private var model: iPadModel

  init() {
    #if DEBUG && targetEnvironment(simulator)
    if NoPaperUIFixture.enabled {
      _model = StateObject(wrappedValue: NoPaperUIFixture.model())
      return
    }
    #endif
    _model = StateObject(wrappedValue: iPadModel(driver: LiveAirPrintDriver()))
  }

  private var content: some View {
    ContentView(model: model).onOpenURL { url in model.importFiles([url]) }
  }

  #if DEBUG && targetEnvironment(simulator)
  private var testContent: some View {
    content.overlay(alignment: .bottomTrailing) { NoPaperUIBadge() }
  }
  #endif

  var body: some Scene {
    WindowGroup {
      #if DEBUG && targetEnvironment(simulator)
      if NoPaperUIFixture.enabled, NoPaperUIFixture.compact {
        // Exercise the actual touch surface at a compact container width even
        // on runtimes without resizable windows. This is not an OS split view.
        testContent.frame(width: 375).environment(\.horizontalSizeClass, .compact)
      } else if NoPaperUIFixture.enabled {
        testContent
      } else {
        content
      }
      #else
      content
      #endif
    }
  }
}
