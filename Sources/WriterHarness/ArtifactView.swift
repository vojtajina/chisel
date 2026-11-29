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
        case .blurb: "A short hook to share the post on Nostr, X…"
        }
    }

    var body: some View {
        WriterTextView(
            doc: doc,
            artifact: artifact,
            decorations: doc.decorations(artifact),
            selectedId: model.selectedItemId,
            placeholder: placeholder,
            maxWidth: artifact == .blurb ? 520 : 660,
            onSelectItem: { model.select($0) })
            .id("\(doc.paths.folder.path)#\(artifact.rawValue)")
            .background(Color(nsColor: .textBackgroundColor))
            .overlay(alignment: .bottomTrailing) {
                if artifact == .blurb, !doc.isEmpty(.blurb) {
                    Text("\(doc.text(.blurb).trimmingCharacters(in: .whitespacesAndNewlines).count) characters")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .padding(16)
                }
            }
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
