import SwiftUI
import WriterCore

struct ItemsDrawer: View {
    enum Filter: String, CaseIterable { case open = "Open", todo = "TODO", done = "Done" }

    @Environment(AppModel.self) private var model
    let doc: PostDocument
    let artifact: Artifact
    @State private var filter: Filter = .open

    private func matches(_ item: Item, _ f: Filter) -> Bool {
        switch f {
        case .open: item.status == .open || item.status == .stale
        case .todo: item.status == .todo
        case .done: item.status == .done || item.status == .rejected
        }
    }

    var body: some View {
        let all = doc.topLevelItems(artifact)
        let shown = all.filter { matches($0, filter) }.sorted { a, b in
            filter == .done ? (a.resolvedAt ?? a.createdAt) > (b.resolvedAt ?? b.createdAt) : a.createdAt < b.createdAt
        }
        VStack(spacing: 0) {
            Picker("", selection: $filter) {
                ForEach(Filter.allCases, id: \.self) { f in
                    let n = all.filter { matches($0, f) }.count
                    Text(n > 0 && f != .done ? "\(f.rawValue) \(n)" : f.rawValue).tag(f)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(12)

            if doc.isBusy(artifact) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Claude is reading…")
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.bottom, 10)
            }

            if shown.isEmpty {
                Spacer()
                Text(emptyMessage)
                    .font(.callout)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .padding(24)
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
                        if let f = Filter.allCases.first(where: { matches(target, $0) }) { filter = f }
                        withAnimation { proxy.scrollTo(target.id, anchor: .top) }
                    }
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var emptyMessage: String {
        switch filter {
        case .open: "Nothing to review.\n✦ asks Claude for feedback or ideas."
        case .todo: "No open TODOs."
        case .done: "Nothing resolved yet."
        }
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
        switch item.kind {
        case .feedback: "text.bubble"
        case .idea: "lightbulb"
        case .edit: "pencil"
        }
    }

    private var acceptLabel: String {
        switch item.kind {
        case .feedback: "Accept"
        case .idea: nested || item.artifact == .post ? "Pick" : "Use"
        case .edit: "Apply"
        }
    }

    var body: some View {
        let selected = model.selectedItemId == item.id
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: icon)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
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
                    if let anchor = item.anchor {
                        Text("“\(anchor)”")
                            .font(.caption).italic()
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .onTapGesture { model.select(item.id) }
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
    }

    @ViewBuilder
    private var actions: some View {
        HStack(spacing: 14) {
            switch item.status {
            case .open:
                Button(acceptLabel, systemImage: "checkmark", action: accept)
                Button("Reject", systemImage: "xmark") { rejecting.toggle() }
                discussButton
            case .todo:
                Button("Done", systemImage: "checkmark.circle") { doc.markDone(item.id) }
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
                if !nested {
                    Button("Reopen", systemImage: "arrow.uturn.backward") { doc.reopen(item.id) }
                    if item.threadId != nil { discussButton }
                }
            }
        }
        .buttonStyle(.borderless)
        .labelStyle(.titleAndIcon)
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private var discussButton: some View {
        if !nested {
            let count = doc.children(of: item.id).count
            Button(expanded ? "Hide" : (item.threadId == nil ? "Discuss" : "Thread\(count > 0 ? " · \(count)" : "")"),
                   systemImage: "bubble.left.and.bubble.right") {
                withAnimation(.snappy) { expanded.toggle() }
            }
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
