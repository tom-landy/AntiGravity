import SwiftUI
import UIKit

struct MessageBubbleView: View {
    let message: MessageRecord

    @State private var copiedReply = false

    var body: some View {
        if message.isUser {
            userBubble
        } else {
            assistantBlock
        }
    }

    private var userBubble: some View {
        HStack {
            Spacer(minLength: 48)
            Text(message.content)
                .font(.body)
                .foregroundStyle(.white)
                .textSelection(.enabled)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color.accentColor)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }

    private var assistantBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !message.toolCalls.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(message.toolCalls) { tool in
                        ToolCallCardView(tool: tool)
                    }
                }
            }

            if !message.content.isEmpty {
                MarkdownRenderer(text: message.content)
            } else if message.isStreaming {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(message.toolCalls.isEmpty ? "Thinking…" : "Working…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }

            if let errorMessage = message.errorMessage, !errorMessage.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.octagon.fill")
                        .foregroundStyle(.red)
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.1))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            if message.status == "canceled" {
                Label("Stopped", systemImage: "stop.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if !message.isStreaming, !message.content.isEmpty {
                HStack(spacing: 12) {
                    Button {
                        UIPasteboard.general.string = message.content
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        copiedReply = true
                        Task {
                            try? await Task.sleep(for: .seconds(1.5))
                            copiedReply = false
                        }
                    } label: {
                        Label(copiedReply ? "Copied" : "Copy", systemImage: copiedReply ? "checkmark" : "doc.on.doc")
                            .font(.caption)
                            .foregroundStyle(copiedReply ? .green : .secondary)
                    }
                    .buttonStyle(.plain)

                    if let duration = message.durationSeconds {
                        Text(String(format: "%.1fs", duration))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }

                    if let usage = message.usage, usage.totalTokens > 0 {
                        Text("\(formattedTokens(usage.totalTokens)) tok")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }

                    Spacer()
                }
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func formattedTokens(_ count: Int) -> String {
        if count >= 1_000_000 {
            return String(format: "%.1fM", Double(count) / 1_000_000)
        }
        if count >= 1_000 {
            return String(format: "%.1fk", Double(count) / 1_000)
        }
        return "\(count)"
    }
}
