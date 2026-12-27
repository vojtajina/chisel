import SwiftUI
import WriterCore

/// A discussion about one item, inline under it. Options and edits Claude proposes appear as nested items.
struct ThreadView: View {
    @Environment(AppModel.self) private var model
    let doc: PostDocument
    let item: Item
    @FocusState private var focused: Bool

    private enum Entry: Identifiable {
        case message(ThreadMessage)
        case child(Item)
        var id: String {
            switch self {
            case .message(let m): "m-\(m.id)"
            case .child(let i): "i-\(i.id)"
            }
        }
        var date: Date {
            switch self {
            case .message(let m): m.date
            case .child(let i): i.createdAt
            }
        }
    }

    var body: some View {
        let busy = doc.isBusy(key: "thread.\(item.id)")
        // A discussion's opening message is already shown as the item itself.
        let messages = doc.messages(for: item.id)
        let shownMessages = item.kind == .discussion && messages.first?.role == .author
            && messages.first?.text == item.text ? Array(messages.dropFirst()) : messages
        let entries = (shownMessages.map(Entry.message) + doc.children(of: item.id).filter(\.isActive).map(Entry.child))
            .enumerated()
            .sorted { a, b in
                // Messages are stored with second precision; keep insertion order on ties.
                let da = a.element.date.timeIntervalSince1970.rounded(.down)
                let db = b.element.date.timeIntervalSince1970.rounded(.down)
                return da == db ? a.offset < b.offset : da < db
            }
            .map(\.element)

        VStack(alignment: .leading, spacing: 10) {
            ForEach(entries) { entry in
                switch entry {
                case .message(let m):
                    VStack(alignment: .leading, spacing: 2) {
                        Text(m.role.rawValue)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.tertiary)
                        Text(m.text)
                            .font(.system(size: 13))
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                case .child(let child):
                    ItemRow(doc: doc, item: child, nested: true)
                        .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.35)))
                }
            }

            if busy {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("Claude is thinking…").font(.caption).foregroundStyle(.secondary)
                }
            }

            HStack(alignment: .bottom, spacing: 6) {
                TextField(item.threadId == nil ? "What do you want to ask?" : "Reply…",
                          text: draft, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...6)
                    .focused($focused)
                    .onSubmit(send)
                Button(action: send) {
                    Image(systemName: "arrow.up.circle.fill").font(.title3)
                }
                .buttonStyle(.borderless)
                .disabled(busy || draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .onAppear {
            doc.loadThread(item.id)
            focused = item.threadId == nil && item.kind != .discussion
        }
        .onChange(of: model.drafts[item.id]) { _, _ in focused = true }
    }

    private var draft: Binding<String> {
        Binding(get: { model.drafts[item.id] ?? "" }, set: { model.drafts[item.id] = $0 })
    }

    private func send() {
        let text = draft.wrappedValue
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !doc.isBusy(key: "thread.\(item.id)") else { return }
        model.drafts[item.id] = nil
        Task { await doc.send(text, in: item.id) }
    }
}
