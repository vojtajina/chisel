import SwiftUI
import WriterCore

/// The side panel: Review (Claude's actions and what's waiting on the author) or History (saved versions).
struct ItemsDrawer: View {
    @Environment(AppModel.self) private var model
    let doc: PostDocument
    let artifact: Artifact

    var body: some View {
        switch model.sidebarTab {
        case .review: review
        case .history: HistoryPanel(doc: doc, artifact: artifact)
        }
    }

    @ViewBuilder
    private var review: some View {
        // What the author flagged as must-fix comes first.
        let shown = doc.topLevelItems(artifact).filter(\.isActive)
            .sorted { ($0.isFlagged ? 0 : 1, $0.createdAt) < ($1.isFlagged ? 0 : 1, $1.createdAt) }
        let flagged = shown.filter(\.isFlagged).count
        let busy = doc.isBusy(artifact) || (artifact == .post && doc.isBusy(key: "ready"))
        let searching = AIAction.allCases.contains { $0.usesWeb && doc.isBusy(key: "\($0.rawValue).\(artifact.rawValue)") }
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ActionsBar(doc: doc, artifact: artifact)
                clear(shown: shown, flagged: flagged)
            }
            .padding(.horizontal, 8)
            .frame(height: 36)
            Divider()
            if busy || doc.isBusy(key: "sync") {
                status(busy: busy, searching: searching)
                Divider()
            }

            if shown.isEmpty {
                Spacer()
                if !busy {
                    Text("Nothing to review")
                        .font(Theme.font)
                        .foregroundStyle(.secondary)
                    Text("Pick an action above, or ask anything below.")
                        .font(Theme.small)
                        .foregroundStyle(.tertiary)
                        .padding(.top, 2)
                }
                Spacer()
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(shown) { item in
                                ItemRow(doc: doc, item: item).id(item.id)
                            }
                        }
                        .padding(6)
                    }
                    .onChange(of: model.selectedItemId) { _, id in
                        guard let id, let item = doc.item(id) else { return }
                        let target = item.parentId.flatMap(doc.item) ?? item
                        withAnimation { proxy.scrollTo(target.id, anchor: .top) }
                    }
                }
            }

            ChatInput(doc: doc, artifact: artifact)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .animation(.snappy(duration: 0.2), value: shown.map(\.id))
    }

    /// Shown only while Claude is working, so the list keeps the space otherwise.
    private func status(busy: Bool, searching: Bool) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(searching ? "Searching the web… this can take a minute"
                 : busy ? "Claude is reading…" : "Checking the parts still fit…")
                .lineLimit(1)
            Spacer()
        }
        .font(Theme.small)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .frame(height: 30)
    }

    /// Clears what's waiting on this tab; with flags among them, offers to keep the flagged ones.
    @ViewBuilder
    private func clear(shown: [Item], flagged: Int) -> some View {
        let count = "\(shown.count) to review" + (flagged > 0 ? ", \(flagged) flagged" : "")
        if flagged > 0 && flagged < shown.count {
            Menu {
                Button("Clear Unflagged") { doc.clearItems(artifact, keepFlagged: true) }
                Button("Clear All") { doc.clearItems(artifact) }
            } label: {
                Image(systemName: "trash").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .frame(width: 26, height: 22)
            .help("\(count). Clear…")
        } else if !shown.isEmpty {
            IconButton("trash") { doc.clearItems(artifact) }
                .help("\(count). Clear all")
        }
    }
}

/// Claude's actions for this tab as one row of icons: everything one click away, taking one line.
/// Hover for what each does; actions that support it work on the selected text.
struct ActionsBar: View {
    @Environment(AppModel.self) private var model
    let doc: PostDocument
    let artifact: Artifact

    var body: some View {
        HStack(spacing: 0) {
            ForEach(AIAction.allCases.filter { $0.applies(to: artifact) }, id: \.self) { action in
                let label = (model.editorSelection != nil ? action.selectionLabel : nil) ?? action.label(for: artifact)
                let needsSelection = action == .sources && model.editorSelection == nil
                button(action.icon, label: needsSelection ? "\(label): select a passage first" : label,
                       shortcut: action.shortcut, busy: doc.isBusy(key: "\(action.rawValue).\(artifact.rawValue)")) {
                    model.run(action)
                }
                .disabled(needsSelection)
            }
            button("flag.checkered", label: "Is It Ready? Claude's verdict as your editor", shortcut: "⇧⌘R",
                   busy: doc.isBusy(key: "ready")) { model.checkReadiness() }
            Spacer()
        }
    }

    @ViewBuilder
    private func button(_ icon: String, label: String, shortcut: String?, busy: Bool,
                        action: @escaping () -> Void) -> some View {
        if busy {
            ProgressView().controlSize(.mini).frame(width: 26, height: 22)
                .help("\(label): Claude is working on it")
        } else {
            IconButton(icon, action: action)
                .help(shortcut.map { "\(label) (\($0))" } ?? label)
        }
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
                Text("“\(selection.trimmingCharacters(in: .whitespacesAndNewlines))”")
                    .font(Theme.small)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 4)
                    .help("Your question will be about this selected passage")
            }
            MessageField(placeholder: selection == nil ? "Ask about this \(artifact.longLabel)…" : "Ask about the selection…",
                         text: draft, focused: $focused, onSend: send)
        }
        .padding(10)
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
    @State private var hovering = false

    private var acceptHelp: String {
        switch item.kind {
        case .feedback: "Done: I've addressed this"
        case .idea: nested || item.artifact == .post ? "Pick this option" : "Use this"
        case .edit: "Apply this change"
        case .title: "Use this title"
        case .discussion: "Close this discussion"
        }
    }

    /// An open edit to the text in the editor right now.
    private var canPreview: Bool {
        item.kind == .edit && item.status == .open && item.artifact == model.artifact
    }

    /// Alternative edits Claude suggested to resolve this feedback.
    private var fixes: [Item] {
        nested ? [] : doc.children(of: item.id).filter { $0.source == .fix && $0.isActive }
    }

    private var tag: String? {
        switch item.tag {
        case .scope: "Out of scope"
        case .voice: "Voice"
        case .claim: "Claim"
        case nil: item.source == .sync ? "Keeps the parts in sync" : nil
        }
    }

    var body: some View {
        let selected = model.selectedItemId == item.id
        VStack(alignment: .leading, spacing: 6) {
            content
                .contentShape(Rectangle())
                .onTapGesture { model.reveal(item.id) }
                .help(item.typeLabel)
                .contextMenu {
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(item.kind == .edit ? (item.after ?? "") : item.text, forType: .string)
                    }
                }

            actions

            ForEach(fixes) { fix in
                ItemRow(doc: doc, item: fix, nested: true)
                    .background(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous)
                        .fill(Color.primary.opacity(0.04)))
            }

            if rejecting {
                HStack(spacing: 6) {
                    TextField("Why not? (optional, Claude will remember)", text: $reason)
                        .textFieldStyle(.roundedBorder)
                        .font(Theme.font)
                        .onSubmit(confirmReject)
                        .onExitCommand { rejecting = false }
                    Button("Reject", action: confirmReject)
                }
            }

            if expanded && !nested {
                ThreadView(doc: doc, item: item)
                    .padding(.top, 4)
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, nested ? 8 : 10)
        .padding(.bottom, nested ? 4 : 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous)
            .fill(selected ? Color.accentColor.opacity(0.1) : Color.primary.opacity(hovering && !nested ? 0.035 : 0)))
        .onHover { h in
            hovering = h
            // Hovering an edit shows it as a diff in the editor.
            if canPreview, h { model.previewItemId = item.id }
            else if model.previewItemId == item.id { model.previewItemId = nil }
        }
        .onDisappear { if model.previewItemId == item.id { model.previewItemId = nil } }
        .onChange(of: model.selectedItemId) { _, id in
            if id == item.id, item.threadId != nil { expanded = true }
        }
        .onAppear { if item.kind == .discussion && !nested { expanded = true } }
    }

    @ViewBuilder
    private var content: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let tag { Tag(text: tag) }
            if item.kind == .edit && canPreview {
                // The diff itself shows in the editor on hover; here just what it's for.
                if item.text.isEmpty {
                    Text("“\((item.after ?? "").trimmingCharacters(in: .whitespacesAndNewlines))”")
                        .font(Theme.font)
                        .lineLimit(3)
                } else {
                    Text(item.text).font(Theme.font)
                }
            } else if item.kind == .edit {
                // Can't be previewed here (another tab, or the text changed): show the diff in place.
                DiffText(before: item.before ?? "", after: item.after ?? "")
                    .font(Theme.font)
                if !item.text.isEmpty {
                    Text(item.text).font(Theme.small).foregroundStyle(.secondary)
                }
            } else {
                Text(item.text).font(Theme.font)
            }
            if let note = item.titleNote {
                TitleNoteView(note: note).padding(.top, 2)
            }
            ForEach(item.sources ?? [], id: \.url) { s in
                if let url = URL(string: s.url) {
                    Link(destination: url) {
                        Label(s.title ?? url.host() ?? s.url, systemImage: "link")
                            .lineLimit(1)
                    }
                    .font(Theme.small)
                    .help(s.url)
                }
            }
            if let anchor = item.anchor {
                Text("“\(anchor)”")
                    .font(Theme.small)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if item.status == .stale {
                Text("The text changed since this was suggested.")
                    .font(Theme.small)
                    .foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var actions: some View {
        HStack(spacing: 0) {
            switch item.status {
            case .open where item.kind == .discussion:
                IconButton("checkmark") { doc.accept(item.id) }.help(acceptHelp)
                discussButton
            case .open where item.kind == .feedback && !nested, .todo:
                IconButton("checkmark") { doc.markDone(item.id) }.help(acceptHelp)
                if item.status == .open { rejectButton }
                flagButton
                discussButton
                fixButton
                if item.tag == .scope, item.passage != nil {
                    IconButton("arrow.up.right.square") { model.extract(item.id) }
                        .help("Extract into a new post: moves this passage there word for word and cuts it from this one")
                }
            case .open:
                IconButton("checkmark", action: accept).help(acceptHelp)
                rejectButton
                if !nested { flagButton }
                discussButton
            case .stale:
                if doc.isBusy(key: "regen.\(item.id)") {
                    ProgressView().controlSize(.mini).frame(width: 26, height: 22)
                } else {
                    IconButton("arrow.clockwise") { Task { await doc.regenerate(item.id) } }
                        .help("Ask Claude again against the current text")
                }
                IconButton("xmark") { doc.reject(item.id, reason: "outdated") }.help("Dismiss")
            case .done, .rejected:
                EmptyView()
            }
        }
        .padding(.leading, -6)  // line the first icon up with the text
    }

    private var flagButton: some View {
        IconButton(item.isFlagged ? "flag.fill" : "flag", tint: item.isFlagged ? .red : nil) { doc.toggleFlag(item.id) }
            .help(item.isFlagged ? "Flagged as must-fix. Click to unflag (⇧⌘M)" : "Flag: must fix before it's done (⇧⌘M)")
    }

    @ViewBuilder
    private var fixButton: some View {
        if item.canSuggestFixes {
            if doc.isBusy(key: "fix.\(item.id)") {
                ProgressView().controlSize(.mini).frame(width: 26, height: 22)
            } else {
                IconButton("wand.and.stars") { Task { await doc.suggestFixes(item.id) } }
                    .help(fixes.isEmpty ? "Suggest \(PostDocument.fixCount) fixes you can apply"
                                        : "Suggest \(PostDocument.fixCount) different fixes")
            }
        }
    }

    private var rejectButton: some View {
        IconButton("xmark") { rejecting.toggle() }
            .help("Not useful: tell Claude why (optional)")
    }

    @ViewBuilder
    private var discussButton: some View {
        if !nested {
            IconButton(item.threadId == nil ? "bubble.left" : "bubble.left.fill") {
                withAnimation(.snappy) { expanded.toggle() }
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
            line("plus", note.good)
            line("minus", note.bad)
            line("eye", note.perceived)
        }
        .font(Theme.small)
        .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private func line(_ icon: String, _ text: String?) -> some View {
        if let text, !text.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: icon).frame(width: 10)
                Text(text).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
