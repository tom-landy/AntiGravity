import SwiftUI

struct RootView: View {
    @Bindable var viewModel: AppViewModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationSplitView {
            SessionListView(viewModel: viewModel)
        } detail: {
            if let session = viewModel.selectedSession {
                ChatView(viewModel: viewModel, session: session)
            } else {
                ContentUnavailableView {
                    Label("Select or Start a Chat", systemImage: "sparkles")
                } description: {
                    Text(
                        viewModel.health == nil
                            ? "Connect to your Antigravity bridge server to begin."
                            : "Choose a conversation from the sidebar or start a new one."
                    )
                } actions: {
                    if viewModel.health == nil {
                        Button("Bridge Settings") {
                            viewModel.showSettings = true
                        }
                        .buttonStyle(.borderedProminent)
                    } else {
                        Button("New Chat") {
                            viewModel.showNewSessionSheet = true
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }
        }
        .onChange(of: viewModel.selectedSessionId) { _, newId in
            guard let newId else { return }
            Task {
                await viewModel.loadSessionDetail(newId)
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                Task {
                    await viewModel.handleForegroundReturn()
                }
            }
        }
        .task {
            await viewModel.refreshAll()
        }
        .sheet(isPresented: $viewModel.showSettings) {
            SettingsView(viewModel: viewModel)
        }
        .sheet(isPresented: $viewModel.showNewSessionSheet) {
            NewSessionSheet(viewModel: viewModel)
        }
    }
}
