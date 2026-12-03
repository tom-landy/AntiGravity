import SwiftUI

struct SessionListView: View {
    @Bindable var viewModel: AppViewModel
    @State private var searchText = ""

    private var filteredSessions: [SessionSummary] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return viewModel.sessions }
        return viewModel.sessions.filter { session in
            session.title.lowercased().contains(query)
                || session.workspaceName.lowercased().contains(query)
        }
    }

    var body: some View {
        List(selection: $viewModel.selectedSessionId) {
            connectionStatusSection

            if filteredSessions.isEmpty {
                ContentUnavailableView {
                    Label("No Conversations", systemImage: "bubble.left.and.bubble.right")
                } description: {
                    Text(
                        viewModel.health == nil
                            ? "Connect to your bridge server in Settings to start chatting."
                            : "Tap + to start a new Antigravity session in one of your workspaces."
                    )
                } actions: {
                    if viewModel.health == nil {
                        Button("Open Settings") {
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
                .listRowBackground(Color.clear)
            } else {
                Section("Conversations") {
                    ForEach(filteredSessions) { session in
                        NavigationLink(value: session.id) {
                            SessionRowView(
                                session: session,
                                isRunning: viewModel.isStreaming(sessionId: session.id)
                            )
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                Task { await viewModel.deleteSession(session.id) }
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .searchable(text: $searchText, prompt: "Search conversations")
        .refreshable {
            await viewModel.refreshAll()
        }
        .navigationTitle("Antigravity")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    viewModel.showSettings = true
                } label: {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel("Settings")
            }

            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    viewModel.showNewSessionSheet = true
                } label: {
                    Image(systemName: "square.and.pencil")
                }
                .disabled(viewModel.health == nil)
                .accessibilityLabel("New Chat")
            }
        }
    }

    private var connectionStatusSection: some View {
        Section {
            Button {
                viewModel.showSettings = true
            } label: {
                HStack(spacing: 10) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 9, height: 9)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(statusHeadline)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                        Text(statusSubtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer()

                    if viewModel.isLoading {
                        ProgressView()
                            .controlSize(.small)
                    } else if viewModel.health?.demoMode == true {
                        Text("DEMO")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.16))
                            .clipShape(Capsule())
                    }
                }
            }
            .buttonStyle(.plain)
        }
    }

    private var statusColor: Color {
        if let health = viewModel.health {
            return health.demoMode ? .orange : .green
        }
        return viewModel.config.isConfigured ? .red : .gray
    }

    private var statusHeadline: String {
        if let health = viewModel.health {
            return "Connected to \(health.hostname)"
        }
        if !viewModel.config.isConfigured {
            return "Bridge Not Configured"
        }
        return "Bridge Offline"
    }

    private var statusSubtitle: String {
        if let health = viewModel.health {
            if health.demoMode {
                return "Demo mode · \(health.workspacesCount) workspace(s)"
            }
            return health.agyVersion ?? "agy ready · \(health.workspacesCount) workspace(s)"
        }
        return viewModel.connectionError ?? "Tap to configure server URL & token"
    }
}

private struct SessionRowView: View {
    let session: SessionSummary
    let isRunning: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(session.title)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                Spacer()
                if isRunning {
                    ProgressView()
                        .controlSize(.mini)
                }
            }

            HStack(spacing: 6) {
                Label(session.workspaceName, systemImage: "folder")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                if session.messageCount > 0 {
                    Text("· \(session.messageCount) msg")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(.vertical, 2)
    }
}
