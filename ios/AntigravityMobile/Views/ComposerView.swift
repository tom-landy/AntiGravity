import SwiftUI

struct ComposerView: View {
    @Binding var text: String
    let isStreaming: Bool
    let isDisabled: Bool
    let onSend: () -> Void
    let onStop: () -> Void

    @FocusState private var isFocused: Bool

    private let quickChips: [(label: String, insertion: String)] = [
        ("/plan", "/plan "),
        ("/diff", "/diff"),
        ("/usage", "/usage"),
        ("/compact", "/compact"),
        ("/goal", "/goal "),
        ("```", "\n```\n\n```\n"),
    ]

    var body: some View {
        VStack(spacing: 0) {
            Divider()

            if isFocused || !text.isEmpty {
                quickActionBar
            }

            HStack(alignment: .bottom, spacing: 10) {
                TextField(
                    "Message Antigravity…",
                    text: $text,
                    axis: .vertical
                )
                .focused($isFocused)
                .lineLimit(1 ... 8)
                .font(.body)
                .textInputAutocapitalization(.sentences)
                .autocorrectionDisabled(false)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color(.secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(
                            isFocused ? Color.accentColor.opacity(0.6) : Color(.separator).opacity(0.45),
                            lineWidth: isFocused ? 1.25 : 0.75
                        )
                )
                .disabled(isDisabled)

                actionButton
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 10)
        }
        .background(.bar)
    }

    private var quickActionBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(quickChips, id: \.label) { chip in
                    Button {
                        insertChip(chip.insertion)
                    } label: {
                        Text(chip.label)
                            .font(.caption.monospaced().weight(.medium))
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color(.tertiarySystemFill))
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }

                if isFocused {
                    Button {
                        isFocused = false
                    } label: {
                        Image(systemName: "keyboard.chevron.compact.down")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color(.tertiarySystemFill))
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss Keyboard")
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 2)
        }
    }

    @ViewBuilder
    private var actionButton: some View {
        if isStreaming {
            Button(action: onStop) {
                Image(systemName: "stop.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(Color.red)
                    .clipShape(Circle())
            }
            .accessibilityLabel("Stop Generating")
        } else {
            let canSend = !isDisabled && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            Button {
                onSend()
            } label: {
                Image(systemName: "arrow.up")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(canSend ? Color.accentColor : Color(.systemGray4))
                    .clipShape(Circle())
            }
            .disabled(!canSend)
            .keyboardShortcut(.return, modifiers: .command)
            .accessibilityLabel("Send Message")
        }
    }

    private func insertChip(_ insertion: String) {
        if insertion.hasPrefix("/") && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            text = insertion
        } else if text.isEmpty || text.hasSuffix(" ") || text.hasSuffix("\n") {
            text += insertion
        } else {
            text += " " + insertion
        }
        isFocused = true
    }
}
