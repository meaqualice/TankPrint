import SwiftUI

@main
struct TankPrintiPadApp: App {
  @StateObject private var model = iPadModel()

  var body: some Scene {
    WindowGroup {
      ContentView(model: model)
        .onOpenURL { url in
          model.importFiles([url])
        }
    }
  }
}
