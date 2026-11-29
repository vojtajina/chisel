import SwiftUI
import WriterCore

/// The reading view. The text is the hero; AI items appear only as quiet underlines and inline diffs.
struct ArtifactView: View {
    @Environment(AppModel.self) private var model
    let doc: PostDocument
    let artifact: Artifact

    var body: some View {
        Group {
            if doc.isEmpty(artifact) {
                emptyState
            } else {
                ScrollView {
                    content
                        .frame(maxWidth: artifact == .nostr ? 520 : 660, alignment: .leading)
                        .padding(.horizontal, 40)
                        .padding(.top, artifact == .title ? 120 : 48)
                        .padding(.bottom, 80)
                        .frame(maxWidth: .infinity)
                }
                .contextMenu {
                    Button("Edit in Obsidian") { model.openInObsidian(artifact) }
                }
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .environment(\.openURL, OpenURLAction { url in
            guard url.scheme == "wh-item" else { return .systemAction }
            model.select(url.host())
            return .handled
        })
    }

    private var content: some View {
        let blocks = MarkdownBlock.parse(doc.text(artifact))
        let decorations = doc.decorations(artifact)
        return VStack(alignment: .leading, spacing: 18) {
            ForEach(blocks) { block in
                BlockView(doc: doc, block: block, artifact: artifact, decorations: decorations,
                          selectedId: model.selectedItemId)
            }
            if artifact == .nostr {
                let count = doc.text(.nostr).trimmingCharacters(in: .whitespacesAndNewlines).count
                Text("\(count) characters")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Text("No \(artifact.longLabel) yet")
                .font(.system(size: 20, design: .serif))
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Button("Write in Obsidian") { model.openInObsidian(artifact) }
                if artifact != .post || !doc.notes.isEmpty {
                    Button(AIAction.ideas.label(for: artifact)) { model.run(.ideas) }
                        .disabled(doc.isBusy(artifact))
                }
            }
            if doc.isBusy(artifact) {
                ProgressView().controlSize(.small).padding(.top, 6)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct BlockView: View {
    @Environment(AppModel.self) private var model
    let doc: PostDocument
    let block: MarkdownBlock
    let artifact: Artifact
    let decorations: [Item]
    let selectedId: String?

    var body: some View {
        let (text, edits) = render()
        VStack(alignment: .leading, spacing: 8) {
            styled(Text(text))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, block.kind == .quote ? 14 : 0)
                .overlay(alignment: .leading) {
                    if block.kind == .quote {
                        Rectangle().fill(.quaternary).frame(width: 3)
                    }
                }
                .padding(block.kind == .code ? 12 : 0)
                .background {
                    if block.kind == .code {
                        RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.5))
                    }
                }
            ForEach(edits) { edit in
                InlineEditBar(doc: doc, item: edit)
            }
        }
    }

    @ViewBuilder
    private func styled(_ text: Text) -> some View {
        switch (artifact, block.kind) {
        case (.title, _):
            text.font(.system(size: 34, weight: .semibold, design: .serif)).lineSpacing(4)
        case (.core, _):
            text.font(.system(size: 22, design: .serif)).italic().lineSpacing(6)
        case (_, .heading(let level)):
            text.font(.system(size: level == 1 ? 28 : level == 2 ? 23 : 19, weight: .semibold, design: .serif))
                .padding(.top, 10)
        case (_, .code):
            text.font(.system(size: 13, design: .monospaced))
        default:
            text.font(.system(size: 17.5, design: .serif)).lineSpacing(6)
        }
    }

    /// The display text with anchors underlined and edits shown as inline word diffs.
    private func render() -> (AttributedString, [Item]) {
        let source = displaySource
        // Locate decorations in this block; keep them non-overlapping, in order.
        var found: [(Range<String.Index>, Item)] = []
        for item in decorations {
            let needle = item.kind == .edit ? (item.before ?? "") : (item.anchor ?? "")
            guard !needle.isEmpty, let r = source.range(of: needle) else { continue }
            if found.contains(where: { $0.0.overlaps(r) }) { continue }
            found.append((r, item))
        }
        found.sort { $0.0.lowerBound < $1.0.lowerBound }

        var out = AttributedString()
        var cursor = source.startIndex
        for (range, item) in found {
            out += Self.markdown(String(source[cursor..<range.lowerBound]))
            let selected = item.id == selectedId
            if item.kind == .edit {
                for op in DiffEngine.wordDiff(String(source[range]), item.after ?? "") {
                    var piece = AttributedString(op.text)
                    switch op {
                    case .same: break
                    case .removed:
                        piece.strikethroughStyle = .single
                        piece.foregroundColor = .red.opacity(0.75)
                        piece.backgroundColor = .red.opacity(selected ? 0.2 : 0.1)
                    case .added:
                        piece.backgroundColor = .green.opacity(selected ? 0.3 : 0.18)
                    }
                    piece.link = URL(string: "wh-item://\(item.id)")
                    out += piece
                }
            } else {
                var piece = Self.markdown(String(source[range]))
                piece.underlineStyle = .init(pattern: .dot, color: .orange)
                piece.backgroundColor = .orange.opacity(selected ? 0.25 : 0.08)
                piece.link = URL(string: "wh-item://\(item.id)")
                out += piece
            }
            cursor = range.upperBound
        }
        out += Self.markdown(String(source[cursor...]))
        // Links would otherwise be tinted; keep the text color calm.
        for run in out.runs where run.link != nil && run.strikethroughStyle == nil {
            out[run.range].foregroundColor = .primary
        }
        return (out, found.map(\.1).filter { $0.kind == .edit })
    }

    private var displaySource: String {
        switch block.kind {
        case .quote:
            return block.raw.split(separator: "\n", omittingEmptySubsequences: false)
                .map { line in
                    var l = Substring(line)
                    if l.hasPrefix(">") { l = l.dropFirst() }
                    if l.hasPrefix(" ") { l = l.dropFirst() }
                    return String(l)
                }
                .joined(separator: "\n")
        default:
            return block.display
        }
    }

    static func markdown(_ s: String) -> AttributedString {
        guard !s.isEmpty else { return AttributedString() }
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false,
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible)
        return (try? AttributedString(markdown: s, options: options)) ?? AttributedString(s)
    }
}

/// A one-line control under a paragraph that has a pending edit.
struct InlineEditBar: View {
    @Environment(AppModel.self) private var model
    let doc: PostDocument
    let item: Item
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "pencil")
                .font(.caption2)
            Text(item.text)
                .font(.caption)
                .lineLimit(1)
                .onTapGesture { model.select(item.id) }
            Spacer(minLength: 8)
            Group {
                Button("Apply") { doc.accept(item.id) }
                Button("Reject") { doc.reject(item.id, reason: nil) }
            }
            .buttonStyle(.borderless)
            .font(.caption)
            .opacity(hovering ? 1 : 0.55)
        }
        .foregroundStyle(.secondary)
        .onHover { hovering = $0 }
    }
}
