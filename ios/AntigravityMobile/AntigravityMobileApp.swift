import SwiftUI

@main
struct AntigravityMobileApp: App {
    @State private var viewModel = AppViewModel()

    var body: some Scene {
        WindowGroup {
            RootView(viewModel: viewModel)
                .onOpenURL { url in
                    Task {
                        await viewModel.handlePairingURL(url)
                    }
                }
        }
    }
}
