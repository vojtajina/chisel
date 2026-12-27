import SwiftUI
import WriterCore

/// One artifact, always editable. Click anywhere and type.
struct ArtifactView: View {
    @Environment(AppModel.self) private var model
    let doc: PostDocument
    let artifact: Artifact

    private var placeholder: String {
        switch artifact {
        case .core: "What's the one thing a reader should take away?"
        case .outline: "- Rough structure, if it helps"
        case .post: "Start writing. A first line like “# Title” becomes the title."
        case .title: "A title that promises what the body delivers"
        case .blurb: "A short hook to share the post on Nostr, X…"
        }
    }

    var body: some View {
        WriterTextView(
            doc: doc,
            artifact: artifact,
            decorations: doc.decorations(artifact),
            selectedId: model.selectedItemId,
            revealRequest: model.revealRequest,
            placeholder: placeholder,
            maxWidth: artifact == .blurb ? 520 : 660,
            onSelectItem: { model.select($0) },
            onSelectionChange: { sel in
                // Can fire during a view update (e.g. adopting disk changes); don't mutate state there.
                DispatchQueue.main.async { if model.editorSelection != sel { model.editorSelection = sel } }
            })
            .id("\(ObjectIdentifier(doc).hashValue)#\(artifact.rawValue)")  // stable across renames
            .background(Color(nsColor: .textBackgroundColor))
            .safeAreaInset(edge: .bottom, spacing: 0) {
                StatusBar(text: doc.text(artifact), selection: model.editorSelection)
            }
    }
}

/// A thin bar under the editor. Counts on the right; the leading side is free for future info.
struct StatusBar: View {
    let text: String
    let selection: String?

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 14) {
                Spacer()
                Text(Self.summary(text, selection: selection))
            }
            .font(.system(size: 11).monospacedDigit())
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .frame(height: 22)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    static func counts(_ s: String) -> (words: Int, chars: Int) {
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed.split(whereSeparator: \.isWhitespace).count, trimmed.count)
    }

    /// "120 words · 640 characters", or "12 of 120 words · 60 of 640 characters" with a selection.
    static func summary(_ text: String, selection: String?) -> String {
        let total = counts(text)
        func part(_ n: Int, _ of: Int?, _ unit: String) -> String {
            let num = n.formatted()
            let plural = (of ?? n) == 1 ? unit : unit + "s"
            return of.map { "\(num) of \($0.formatted()) \(plural)" } ?? "\(num) \(plural)"
        }
        guard let selection else {
            return part(total.words, nil, "word") + " · " + part(total.chars, nil, "character")
        }
        let sel = counts(selection)
        return part(sel.words, total.words, "word") + " · " + part(sel.chars, total.chars, "character")
    }
}

/// A word-level before/after diff, used for edit items in the side panel.
struct DiffText: View {
    let before: String
    let after: String

    var body: some View {
        var out = AttributedString()
        for op in DiffEngine.wordDiff(before, after) {
            var piece = AttributedString(op.text)
            switch op {
            case .same: piece.foregroundColor = .secondary
            case .removed:
                piece.strikethroughStyle = .single
                piece.foregroundColor = .red.opacity(0.8)
            case .added:
                piece.backgroundColor = .green.opacity(0.2)
            }
            out += piece
        }
        return Text(out).textSelection(.enabled)
    }
}
