import SwiftUI
import WriterCore

/// What's waiting on the author for this artifact. Resolved items leave the list (history keeps them).
struct ItemsDrawer: View {
    @Environment(AppModel.self) private var model
    let doc: PostDocument
    let artifact: Artifact

    var body: some View {
        // What the author flagged as must-fix comes first.
        let shown = doc.topLevelItems(artifact).filter(\.isActive)
            .sorted { ($0.isFlagged ? 0 : 1, $0.createdAt) < ($1.isFlagged ? 0 : 1, $1.createdAt) }
        let flagged = shown.filter(\.isFlagged).count
        let busy = doc.isBusy(artifact) || (artifact == .post && doc.isBusy(key: "ready"))
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if busy {
                    ProgressView().controlSize(.small)
                    Text("Claude is reading…")
                } else if doc.isBusy(key: "sync") {
                    ProgressView().controlSize(.small)
                    Text("Checking the parts still fit…")
                } else {
                    Text(shown.isEmpty ? "" : "\(shown.count) to review" + (flagged > 0 ? " · \(flagged) flagged" : ""))
                }
                Spacer()
                if flagged > 0 && flagged < shown.count {
                    Menu("Clear") {
                        Button("Clear Unflagged") { doc.clearItems(artifact, keepFlagged: true) }
                        Button("Clear All") { doc.clearItems(artifact) }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Remove feedback, ideas and edits on this \(artifact.longLabel)")
                } else if !shown.isEmpty {
                    Button("Clear All") { doc.clearItems(artifact) }
                        .buttonStyle(.borderless)
                        .help("Remove all feedback, ideas and edits on this \(artifact.longLabel)")
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .frame(height: 36)
            Divider()

            if shown.isEmpty {
                Spacer()
                if !busy {
                    Text("Nothing to review.\n✦ asks Claude for feedback or ideas,\nor ask anything below.")
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                        .padding(24)
                }
                Spacer()
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(shown) { item in
                                ItemRow(doc: doc, item: item)
                                    .id(item.id)
                                Divider().padding(.leading, 12)
                            }
                        }
                    }
                    .onChange(of: model.selectedItemId) { _, id in
                        guard let id, let item = doc.item(id) else { return }
                        let target = item.parentId.flatMap(doc.item) ?? item
                        withAnimation { proxy.scrollTo(target.id, anchor: .top) }
                    }
                }
            }

            Divider()
            ChatInput(doc: doc, artifact: artifact)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .animation(.snappy(duration: 0.2), value: shown.map(\.id))
    }
}

/// Starts a new discussion with Claude about the artifact, or about the text selected in the editor.
struct ChatInput: View {
    @Environment(AppModel.self) private var model
    let doc: PostDocument
    let artifact: Artifact
    @FocusState private var focused: Bool

    private var key: String { "new.\(artifact.rawValue)" }
    private var draft: Binding<String> {
        Binding(get: { model.drafts[key] ?? "" }, set: { model.drafts[key] = $0 })
    }

    var body: some View {
        let selection = model.editorSelection
        VStack(alignment: .leading, spacing: 6) {
            if let selection {
                Label {
                    Text(selection.trimmingCharacters(in: .whitespacesAndNewlines)).lineLimit(1)
                } icon: {
                    Image(systemName: "text.quote")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .help("Your question will be about this selected passage")
            }
            HStack(alignment: .bottom, spacing: 6) {
                TextField(selection == nil ? "Ask about this \(artifact.longLabel)…" : "Ask about the selection…",
                          text: draft, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...6)
                    .focused($focused)
                    .onSubmit(send)
                Button(action: send) {
                    Image(systemName: "arrow.up.circle.fill").font(.title3)
                }
                .buttonStyle(.borderless)
                .disabled(draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(12)
    }

    private func send() {
        let text = draft.wrappedValue
        guard let id = doc.startDiscussion(text, on: artifact, about: model.editorSelection) else { return }
        model.drafts[key] = nil
        model.select(id)
        Task { await doc.send(text, in: id) }
    }
}

struct ItemRow: View {
    @Environment(AppModel.self) private var model
    let doc: PostDocument
    let item: Item
    var nested = false

    @State private var rejecting = false
    @State private var reason = ""
    @State private var expanded = false

    private var icon: String {
        if item.fromSync == true { return "arrow.triangle.2.circlepath" }
        return switch item.kind {
        case .feedback: "text.bubble"
        case .idea: "lightbulb"
        case .edit: "pencil"
        case .title: "textformat"
        case .discussion: "bubble.left.and.bubble.right"
        }
    }

    private var acceptLabel: String {
        switch item.kind {
        case .feedback: "Done"
        case .idea: nested || item.artifact == .post ? "Pick" : "Use"
        case .edit: "Apply"
        case .title: "Use"
        case .discussion: "Close"
        }
    }

    var body: some View {
        let selected = model.selectedItemId == item.id
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: item.isFlagged ? "flag.fill" : icon)
                    .font(.caption)
                    .foregroundStyle(item.isFlagged ? AnyShapeStyle(Color.red) : AnyShapeStyle(.tertiary))
                    .frame(width: 14)
                VStack(alignment: .leading, spacing: 6) {
                    if item.kind == .edit {
                        DiffText(before: item.before ?? "", after: item.after ?? "")
                            .font(.system(size: 13.5, design: .serif))
                        if !item.text.isEmpty {
                            Text(item.text).font(.caption).foregroundStyle(.secondary)
                        }
                    } else {
                        Text(item.text)
                            .font(.system(size: 13.5))
                            .textSelection(.enabled)
                            .strikethrough(item.status == .rejected, color: .secondary)
                    }
                    if let note = item.titleNote {
                        TitleNoteView(note: note)
                    }
                    if let tag = item.tag {
                        Text(tag == .scope ? "out of scope" : "voice")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Color.secondary.opacity(0.12), in: Capsule())
                    }
                    if let anchor = item.anchor {
                        Text("“\(anchor)”")
                            .font(.caption).italic()
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if item.status == .rejected, let r = item.rejectReason {
                        Text("Rejected: \(r)").font(.caption).foregroundStyle(.secondary)
                    }
                    if item.status == .stale {
                        Text("The text changed since this was suggested.")
                            .font(.caption).foregroundStyle(.orange)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .contentShape(Rectangle())
            // Simultaneous, so it also fires over selectable text.
            .simultaneousGesture(TapGesture().onEnded { model.reveal(item.id) })

            actions.padding(.leading, 22)

            if rejecting {
                HStack {
                    TextField("Why not? (optional, Claude will remember)", text: $reason)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(confirmReject)
                        .onExitCommand { rejecting = false }
                    Button("Reject", action: confirmReject)
                }
                .padding(.leading, 22)
            }

            if expanded && !nested {
                ThreadView(doc: doc, item: item)
                    .padding(.leading, 22)
            }
        }
        .padding(nested ? 10 : 12)
        .background(selected ? Color.accentColor.opacity(0.08) : .clear)
        .opacity(item.isActive || nested ? 1 : 0.65)
        .onChange(of: model.selectedItemId) { _, id in
            if id == item.id, item.threadId != nil { expanded = true }
        }
        .onAppear { if item.kind == .discussion && !nested { expanded = true } }
    }

    @ViewBuilder
    private var actions: some View {
        HStack(spacing: 14) {
            switch item.status {
            case .open where item.kind == .discussion:
                Button("Close", systemImage: "checkmark") { doc.accept(item.id) }
                    .help("End this discussion — remove it from the list")
                discussButton
            case .open where item.kind == .feedback && !nested, .todo:
                Button("Done", systemImage: "checkmark") { doc.markDone(item.id) }
                    .help("Addressed — remove from the list")
                if item.status == .open { rejectButton }
                flagButton
                discussButton
                if item.tag == .scope, item.passage != nil {
                    Button("Extract into new post", systemImage: "arrow.up.right.square") { model.extract(item.id) }
                        .help("Move this passage, word for word, into a new post and cut it from this one")
                }
            case .open:
                Button(acceptLabel, systemImage: "checkmark", action: accept)
                rejectButton
                if !nested { flagButton }
                discussButton
            case .stale:
                if doc.isBusy(key: "regen.\(item.id)") {
                    ProgressView().controlSize(.mini)
                } else {
                    Button("Regenerate", systemImage: "arrow.triangle.2.circlepath") {
                        Task { await doc.regenerate(item.id) }
                    }
                }
                Button("Dismiss", systemImage: "xmark") { doc.reject(item.id, reason: "outdated") }
            case .done, .rejected:
                EmptyView()  // only shown for options inside a thread
            }
        }
        .buttonStyle(.borderless)
        .labelStyle(.titleAndIcon)
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private var flagButton: some View {
        Button { doc.toggleFlag(item.id) } label: {
            Image(systemName: item.isFlagged ? "flag.fill" : "flag")
        }
        .foregroundStyle(item.isFlagged ? Color.red : .secondary)
        .help(item.isFlagged ? "Flagged as must-fix. Click to unflag (⇧⌘M)" : "Must fix before it's done (⇧⌘M)")
    }

    private var rejectButton: some View {
        Button { rejecting.toggle() } label: { Image(systemName: "xmark") }
            .help("Not useful — tell Claude why (optional)")
    }

    @ViewBuilder
    private var discussButton: some View {
        if !nested {
            Button {
                withAnimation(.snappy) { expanded.toggle() }
            } label: {
                Image(systemName: item.threadId == nil ? "bubble.left" : "bubble.left.fill")
            }
            .help(expanded ? "Hide discussion" : (item.threadId == nil ? "Discuss with Claude" : "Show discussion"))
        }
    }

    private func accept() {
        doc.accept(item.id)
        // Picking an option inside a thread continues the conversation.
        if nested, item.kind == .idea, let pid = item.parentId {
            model.drafts[pid] = "Let's go with: “\(item.text)”. "
        }
    }

    private func confirmReject() {
        doc.reject(item.id, reason: reason)
        rejecting = false
        reason = ""
    }
}

/// Why a title candidate works, what's risky about it, and how it reads.
struct TitleNoteView: View {
    let note: TitleNote

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            line("plus.circle", .green, note.good)
            line("minus.circle", .red, note.bad)
            line("eye", .secondary, note.perceived)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private func line(_ icon: String, _ tint: Color, _ text: String?) -> some View {
        if let text, !text.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Image(systemName: icon).foregroundStyle(tint.opacity(0.8))
                Text(text).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
