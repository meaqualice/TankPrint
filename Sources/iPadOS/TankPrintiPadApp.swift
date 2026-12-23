import SwiftUI

@main
struct TankPrintiPadApp: App {
  @StateObject private var model = iPadModel(driver: LiveAirPrintDriver())

  var body: some Scene {
    WindowGroup {
      ContentView(model: model)
        .onOpenURL { url in
          model.importFiles([url])
        }
    }
  }
}
