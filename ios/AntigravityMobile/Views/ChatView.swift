import SwiftUI

struct ChatView: View {
    @Bindable var viewModel: AppViewModel
    let session: SessionSummary

    @State private var draftText = ""
    @State private var isAutoScrollEnabled = true

    private var messages: [MessageRecord] {
        viewModel.messages(for: session.id)
    }

    private var isStreaming: Bool {
        viewModel.isStreaming(sessionId: session.id)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    if let error = viewModel.bannerError {
                        errorBanner(error)
                    }

                    if messages.isEmpty {
                        emptyConversationPrompt
                    } else {
                        ForEach(messages) { message in
                            MessageBubbleView(message: message)
                                .id(message.id)
                        }
                    }

                    Color.clear
                        .frame(height: 1)
                        .id("bottom-anchor")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 14)
            }
            .scrollDismissesKeyboard(.interactively)
            .refreshable {
                await viewModel.loadSessionDetail(session.id)
            }
            .onChange(of: messages.count) { _, _ in
                scrollToBottom(proxy: proxy, animated: true)
            }
            .onChange(of: messages.last?.content.count ?? 0) { _, _ in
                if isAutoScrollEnabled {
                    scrollToBottom(proxy: proxy, animated: false)
                }
            }
            .onChange(of: messages.last?.toolCalls.count ?? 0) { _, _ in
                if isAutoScrollEnabled {
                    scrollToBottom(proxy: proxy, animated: true)
                }
            }
            .onAppear {
                draftText = DraftStore.load(for: session.id)
                scrollToBottom(proxy: proxy, animated: false)
            }
            .onChange(of: session.id) { _, newId in
                draftText = DraftStore.load(for: newId)
                scrollToBottom(proxy: proxy, animated: false)
            }
            .onChange(of: draftText) { _, updated in
                DraftStore.save(updated, for: session.id)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            ComposerView(
                text: $draftText,
                isStreaming: isStreaming,
                isDisabled: viewModel.health == nil,
                onSend: sendCurrentDraft,
                onStop: {
                    Task {
                        await viewModel.cancelTurn(in: session.id)
                    }
                }
            )
        }
        .navigationTitle(session.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 1) {
                    Text(session.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    HStack(spacing: 4) {
                        Image(systemName: "folder")
                            .font(.system(size: 10))
                        Text(session.workspaceName)
                            .font(.caption2)
                            .lineLimit(1)
                        if let model = session.model, !model.isEmpty {
                            Text("·")
                                .font(.caption2)
                            Text(shortModelName(model))
                                .font(.caption2)
                                .lineLimit(1)
                        }
                    }
                    .foregroundStyle(.secondary)
                }
            }

            ToolbarItem(placement: .topBarTrailing) {
                sessionOptionsMenu
            }
        }
    }

    private var sessionOptionsMenu: some View {
        Menu {
            if !viewModel.models.isEmpty {
                Menu("Model") {
                    Button {
                        Task { await viewModel.updateSession(session.id, model: "") }
                    } label: {
                        if (session.model ?? "").isEmpty {
                            Label("Default", systemImage: "checkmark")
                        } else {
                            Text("Default")
                        }
                    }
                    ForEach(viewModel.models) { model in
                        Button {
                            Task { await viewModel.updateSession(session.id, model: model.slug) }
                        } label: {
                            if session.model == model.slug {
                                Label(model.label, systemImage: "checkmark")
                            } else {
                                Text(model.label)
                            }
                        }
                    }
                }
            }

            Menu("Mode") {
                ForEach(["auto", "plan", "default"], id: \.self) { mode in
                    Button {
                        Task { await viewModel.updateSession(session.id, mode: mode) }
                    } label: {
                        if session.mode == mode {
                            Label(mode.capitalized, systemImage: "checkmark")
                        } else {
                            Text(mode.capitalized)
                        }
                    }
                }
            }

            Divider()

            Button {
                Task { await viewModel.loadSessionDetail(session.id) }
            } label: {
                Label("Refresh Conversation", systemImage: "arrow.clockwise")
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
    }

    private var emptyConversationPrompt: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "sparkles")
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Ready in \(session.workspaceName)")
                        .font(.headline)
                    Text(session.workspace)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                suggestionButton("Summarize the repository structure and recent git status")
                suggestionButton("/plan Outline the next feature we should build")
                suggestionButton("Run the test suite and report any failures")
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.top, 20)
    }

    private func suggestionButton(_ prompt: String) -> some View {
        Button {
            draftText = prompt
        } label: {
            HStack {
                Text(prompt)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                Spacer()
                Image(systemName: "arrow.up.left")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color(.systemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func errorBanner(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(text)
                .font(.footnote)
                .foregroundStyle(.primary)
            Spacer()
            Button {
                viewModel.bannerError = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(10)
        .background(Color.orange.opacity(0.14))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func sendCurrentDraft() {
        let prompt = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        draftText = ""
        isAutoScrollEnabled = true
        viewModel.sendMessage(in: session.id, content: prompt)
    }

    private func scrollToBottom(proxy: ScrollViewProxy, animated: Bool) {
        if animated {
            withAnimation(.easeOut(duration: 0.2)) {
                proxy.scrollTo("bottom-anchor", anchor: .bottom)
            }
        } else {
            proxy.scrollTo("bottom-anchor", anchor: .bottom)
        }
    }

    private func shortModelName(_ slug: String) -> String {
        if let match = viewModel.models.first(where: { $0.slug == slug }) {
            return match.label
        }
        return slug
    }
}
