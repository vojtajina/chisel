import SwiftUI
import WriterCore

struct HistoryPopover: View {
    let doc: PostDocument
    let artifact: Artifact
    @Environment(\.dismiss) private var dismiss
    @State private var revisions: [Revision] = []
    @State private var selection: String?
    @State private var diff: [DiffOp] = []
    @State private var loaded = false

    var body: some View {
        Group {
            if doc.git == nil {
                Text("History is off. Enable it in Settings.")
                    .foregroundStyle(.secondary)
                    .padding(30)
            } else if loaded && revisions.isEmpty {
                Text("No saved versions of the \(artifact.longLabel) yet.")
                    .foregroundStyle(.secondary)
                    .padding(30)
            } else {
                HStack(spacing: 0) {
                    List(revisions, selection: $selection) { rev in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(rev.date.formatted(date: .abbreviated, time: .shortened))
                            Text(rev.message)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .tag(rev.hash)
                    }
                    .frame(width: 230)

                    Divider()

                    VStack(alignment: .leading, spacing: 0) {
                        if let rev = revisions.first(where: { $0.hash == selection }) {
                            Text("Changes since this version")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding([.horizontal, .top], 14)
                            ScrollView {
                                diffText
                                    .font(.system(size: 13, design: .serif))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(14)
                            }
                            Divider()
                            HStack {
                                Spacer()
                                Button("Restore This Version") {
                                    Task {
                                        await doc.restore(rev, artifact)
                                        dismiss()
                                    }
                                }
                            }
                            .padding(10)
                        } else {
                            Text("Select a version")
                                .foregroundStyle(.tertiary)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                    .frame(width: 420)
                }
                .frame(height: 440)
            }
        }
        .task {
            revisions = await doc.revisions(artifact)
            loaded = true
        }
        .onChange(of: selection) { _, hash in
            guard let rev = revisions.first(where: { $0.hash == hash }) else { return }
            Task {
                let old = await doc.content(at: rev, artifact)
                diff = DiffEngine.wordDiff(old, doc.text(artifact))
            }
        }
    }

    private var diffText: Text {
        var out = AttributedString()
        if diff.allSatisfy({ if case .same = $0 { true } else { false } }) {
            var s = AttributedString(diff.first?.text ?? "")
            s.foregroundColor = .secondary
            return Text("Identical to the current text.\n\n") + Text(s)
        }
        for op in diff {
            var piece = AttributedString(op.text)
            switch op {
            case .same: piece.foregroundColor = .secondary
            case .removed:
                piece.strikethroughStyle = .single
                piece.foregroundColor = .red.opacity(0.8)
                piece.backgroundColor = .red.opacity(0.08)
            case .added:
                piece.backgroundColor = .green.opacity(0.2)
            }
            out += piece
        }
        return Text(out)
    }
}
