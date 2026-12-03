import SwiftUI
import UIKit

enum MarkdownSegment: Identifiable {
    case prose(id: Int, text: String)
    case code(id: Int, language: String?, code: String)

    var id: Int {
        switch self {
        case let .prose(id, _), let .code(id, _, _):
            return id
        }
    }
}

struct MarkdownRenderer: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(parseSegments(text)) { segment in
                switch segment {
                case let .prose(_, content):
                    ProseBlockView(markdown: content)
                case let .code(_, language, code):
                    CodeBlockCard(language: language, code: code)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func parseSegments(_ raw: String) -> [MarkdownSegment] {
        var segments: [MarkdownSegment] = []
        let lines = raw.components(separatedBy: "\n")
        var inCodeBlock = false
        var codeLanguage: String?
        var buffer: [String] = []
        var nextId = 0

        func flushProse() {
            let joined = buffer.joined(separator: "\n").trimmingCharacters(in: .newlines)
            if !joined.isEmpty {
                segments.append(.prose(id: nextId, text: joined))
                nextId += 1
            }
            buffer.removeAll(keepingCapacity: true)
        }

        func flushCode() {
            let joined = buffer.joined(separator: "\n")
            segments.append(.code(id: nextId, language: codeLanguage, code: joined))
            nextId += 1
            buffer.removeAll(keepingCapacity: true)
            codeLanguage = nil
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if inCodeBlock {
                    flushCode()
                    inCodeBlock = false
                } else {
                    flushProse()
                    let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                    codeLanguage = lang.isEmpty ? nil : lang
                    inCodeBlock = true
                }
            } else {
                buffer.append(line)
            }
        }

        if inCodeBlock {
            // Gracefully render an in-progress fenced code block while streaming
            flushCode()
        } else {
            flushProse()
        }

        return segments
    }
}

private struct ProseBlockView: View {
    let markdown: String

    var body: some View {
        let paragraphs = markdown.components(separatedBy: "\n\n")
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, paragraph in
                let trimmed = paragraph.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    if let attributed = try? AttributedString(
                        markdown: trimmed,
                        options: AttributedString.MarkdownParsingOptions(
                            interpretedSyntax: .inlineOnlyPreservingWhitespace
                        )
                    ) {
                        Text(attributed)
                            .font(.body)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(trimmed)
                            .font(.body)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}

private struct CodeBlockCard: View {
    let language: String?
    let code: String

    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language?.isEmpty == false ? language! : "code")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.lowercase)

                Spacer()

                Button {
                    UIPasteboard.general.string = code
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(copied ? .green : .secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(.tertiarySystemFill))

            ScrollView(.horizontal, showsIndicators: true) {
                Text(code)
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color(.separator).opacity(0.45), lineWidth: 0.75)
        )
    }
}
