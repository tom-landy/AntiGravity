import SwiftUI
import UIKit

struct ToolCallCardView: View {
    let tool: ToolCallRecord

    @State private var isExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    statusIcon

                    Text(tool.name)
                        .font(.caption.monospaced().weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    if let preview = compactParameterPreview {
                        Text(preview)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    Spacer(minLength: 6)

                    if let duration = tool.durationSeconds {
                        Text(String(format: "%.1fs", duration))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    if !tool.parametersJson.isEmpty, tool.parametersJson != "{}" {
                        sectionHeader("Input", copyText: tool.parametersJson)
                        ScrollView(.horizontal, showsIndicators: false) {
                            Text(tool.parametersJson)
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }

                    if let output = tool.output, !output.isEmpty {
                        sectionHeader("Output", copyText: output)
                        ScrollView([.horizontal, .vertical], showsIndicators: true) {
                            Text(output)
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(.primary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 220)
                    }

                    if let err = tool.errorMessage, !err.isEmpty {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .textSelection(.enabled)
                    }
                }
                .padding(10)
            }
        }
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(borderColor, lineWidth: 0.75)
        )
    }

    @ViewBuilder
    private var statusIcon: some View {
        if tool.isActive {
            ProgressView()
                .controlSize(.mini)
                .frame(width: 14, height: 14)
        } else if tool.isError {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.red)
        } else {
            Image(systemName: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.green)
        }
    }

    private var borderColor: Color {
        if tool.isError { return .red.opacity(0.45) }
        if tool.isActive { return .accentColor.opacity(0.5) }
        return Color(.separator).opacity(0.4)
    }

    private var compactParameterPreview: String? {
        guard let data = tool.parametersJson.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }

        let preferredKeys = ["CommandLine", "command", "AbsolutePath", "TargetFile", "path", "query", "url"]
        for key in preferredKeys {
            if let value = dict[key] as? String, !value.isEmpty {
                return value
            }
        }
        if let firstString = dict.values.compactMap({ $0 as? String }).first(where: { !$0.isEmpty }) {
            return firstString
        }
        return nil
    }

    private func sectionHeader(_ title: String, copyText: String) -> some View {
        HStack {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
            Spacer()
            Button {
                UIPasteboard.general.string = copyText
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
    }
}
