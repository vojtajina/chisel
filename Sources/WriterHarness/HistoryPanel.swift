import SwiftUI
import WriterCore

/// The side panel's History tab: saved versions of the current tab, what changed since one, and restore.
struct HistoryPanel: View {
    let doc: PostDocument
    let artifact: Artifact
    @State private var revisions: [Revision] = []
    @State private var selection: String?
    @State private var diff: [DiffOp] = []
    @State private var loaded = false

    var body: some View {
        Group {
            if doc.git == nil {
                placeholder("History is off. Enable it in Settings.")
            } else if loaded && revisions.isEmpty {
                placeholder("No saved versions of the \(artifact.longLabel) yet.")
            } else {
                VStack(spacing: 0) {
                    List(revisions, selection: $selection) { rev in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(rev.date.formatted(date: .abbreviated, time: .shortened))
                                .font(Theme.font)
                            Text(rev.message)
                                .font(Theme.small)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .tag(rev.hash)
                    }
                    .scrollContentBackground(.hidden)
                    .frame(maxHeight: selection == nil ? .infinity : 220)

                    if let rev = revisions.first(where: { $0.hash == selection }) {
                        Divider()
                        Text("Changes since this version")
                            .font(Theme.small)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding([.horizontal, .top], 14)
                        ScrollView {
                            diffText
                                .font(Theme.font)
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
                                    selection = nil
                                }
                            }
                        }
                        .padding(10)
                    }
                }
            }
        }
        // Reload when switching tabs and after every saved change.
        .task(id: "\(artifact.rawValue)|\(doc.meta.updatedAt.timeIntervalSince1970)") {
            revisions = await doc.revisions(artifact)
            loaded = true
        }
        .onChange(of: artifact) { _, _ in selection = nil }
        .onChange(of: selection) { _, hash in
            guard let rev = revisions.first(where: { $0.hash == hash }) else { return }
            Task {
                let old = await doc.content(at: rev, artifact)
                diff = DiffEngine.wordDiff(old, doc.text(artifact))
            }
        }
    }

    private func placeholder(_ text: String) -> some View {
        Text(text)
            .font(Theme.font)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding(30)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var diffText: some View {
        if diff.allSatisfy({ if case .same = $0 { true } else { false } }) {
            Text("Identical to the current text.\n\n") + Text(diff.first?.text ?? "").foregroundStyle(.secondary)
        } else {
            DiffText(diff)
        }
    }
}
