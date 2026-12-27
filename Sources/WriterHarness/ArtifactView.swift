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

    /// The edit hovered in the side panel, if it can be shown in this editor.
    private var previewItem: Item? {
        guard let id = model.previewItemId, let item = doc.item(id), item.kind == .edit, item.status == .open,
              item.artifact == artifact else { return nil }
        return item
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
            },
            preview: previewItem)
            .id("\(ObjectIdentifier(doc).hashValue)#\(artifact.rawValue)")  // stable across renames
            .background(Color(nsColor: .textBackgroundColor))
            .safeAreaInset(edge: .bottom, spacing: 0) {
                StatusBar(doc: doc, artifact: artifact, text: doc.text(artifact), selection: model.editorSelection)
            }
    }
}

/// A thin bar under the editor: how close the post is to done on the left, counts on the right.
struct StatusBar: View {
    let doc: PostDocument
    let artifact: Artifact
    let text: String
    let selection: String?

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 14) {
                ReadinessBar(doc: doc)
                if artifact == .core { PinButton(doc: doc) }
                Spacer()
                Text(Self.summary(text, selection: selection))
            }
            .font(Theme.small.monospacedDigit())
            .foregroundStyle(.secondary)
            // Clear of the window's rounded corners.
            .padding(.leading, 18)
            .padding(.trailing, 18)
            .frame(height: 26)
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

/// A word-level diff: removed words struck through in red, added words on green.
struct DiffText: View {
    let ops: [DiffOp]

    init(before: String, after: String) { ops = DiffEngine.wordDiff(before, after) }
    init(_ ops: [DiffOp]) { self.ops = ops }

    var body: some View {
        var out = AttributedString()
        for op in ops {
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

/// Pins the core message ("this is it"), or shows that it's pinned.
struct PinButton: View {
    let doc: PostDocument

    var body: some View {
        let pinned = doc.isCorePinned
        Button {
            pinned ? doc.unpinCore() : doc.pinCore()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: pinned ? "pin.fill" : "pin")
                Text(pinned ? "Pinned" : "Pin core")
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(pinned ? Color.accentColor : .secondary)
        .disabled(!pinned && doc.isEmpty(.core))
        .help(pinned ? "This is the core message. Click to unpin." : "Pin when this says what you mean")
    }
}

/// One segment per readiness check; click for the list.
struct ReadinessBar: View {
    let doc: PostDocument
    @State private var open = false

    var body: some View {
        let results = doc.readiness
        let ready = Readiness.isReady(results)
        Button { open.toggle() } label: {
            HStack(spacing: 6) {
                // Checks that don't apply to this post aren't shown.
                HStack(spacing: 3) {
                    ForEach(results.filter { $0.state != .off }) { r in Segment(done: r.state == .pass) }
                }
                if ready {
                    Text("Ready to ship").foregroundStyle(.green)
                } else if doc.isBusy(key: "ready") || doc.isBusy(key: "worth") {
                    Text("Checking…")
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(ready ? "Every check passes. More editing is optional." : Self.summary(results))
        .popover(isPresented: $open, arrowEdge: .top) {
            ReadinessPopover(doc: doc)
        }
    }

    static func summary(_ results: [CheckResult]) -> String {
        let applicable = results.filter { $0.state != .off }
        return "\(applicable.filter { $0.state == .pass }.count) of \(applicable.count) checks pass. Click for details."
    }

    /// Done (green) or not (grey); nothing in between.
    struct Segment: View {
        let done: Bool
        var body: some View {
            Capsule()
                .fill(done ? Color.green : Color.primary.opacity(0.15))
                .frame(width: 14, height: 5)
        }
    }
}

/// The readiness checklist: what passes, what's left, and what to do about it.
struct ReadinessPopover: View {
    @Environment(AppModel.self) private var model
    let doc: PostDocument

    var body: some View {
        let results = doc.readiness
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(Readiness.isReady(results) ? "Ready to ship" : "Before it's done")
                    .font(Theme.font.weight(.semibold))
                Spacer()
                if doc.isBusy(key: "ready") {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Is It Ready?") { model.checkReadiness() }
                        .controlSize(.small)
                        .help("Ask Claude, as your editor, whether this can ship (⇧⌘R)")
                }
            }
            .padding(12)
            if let v = doc.editorVerdict {
                Text(v.reason)
                    .font(Theme.small)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
            }
            Divider()
            VStack(alignment: .leading, spacing: 12) {
                ForEach(results) { r in row(r) }
            }
            .padding(12)
        }
        .frame(width: 380)
    }

    @ViewBuilder
    private func row(_ r: CheckResult) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: r.state == .pass ? "checkmark.circle.fill" : "circle")
                .font(Theme.font)
                .foregroundStyle(r.state == .pass ? Color.green : Color.primary.opacity(0.25))
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 3) {
                Text(r.check.title)
                    .font(Theme.font)
                Text(r.detail)
                    .font(Theme.small)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(r.questions, id: \.self) { q in
                    Text("· " + q)
                        .font(Theme.small)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                actions(r)
            }
        }
    }

    @ViewBuilder
    private func actions(_ r: CheckResult) -> some View {
        HStack(spacing: 12) {
            switch r.check {
            case .corePinned where r.state != .pass:
                if doc.isEmpty(.core) {
                    Button("Write the core") { model.artifact = .core }
                } else {
                    Button("Pin the core") { doc.pinCore() }
                    Button("Show it") { model.artifact = .core }
                }
            case .worthSharing where r.state == .pending && doc.isCorePinned:
                if doc.isBusy(key: "worth") { ProgressView().controlSize(.mini) } else {
                    Button("Check now") { Task { await doc.checkWorth() } }
                }
            case .flagged where r.state == .fail:
                Button("Show flagged") { showFlagged() }
            case .voice where r.state == .fail:
                Button("Show passages") { model.artifact = .post; model.showItems = true }
            case .voice where r.state == .off:
                Button("Edit voice.md") {
                    if let s = model.store { s.ensureContextFiles(); model.openInObsidian(s.voiceURL) }
                }
            case .delivers where r.state == .fail && !r.canOverride:
                Button("Show proposals") { showFirst { $0.fromSync == true } }
            default:
                EmptyView()
            }
            if r.canOverride {
                Button("I disagree, it passes") { doc.override(r.check) }
                    .help("Your call. Chisel won't ask again until the text changes significantly.")
            }
        }
        .buttonStyle(.borderless)
        .font(Theme.small)
    }

    private func showFlagged() { showFirst(\.isFlagged) }

    private func showFirst(_ match: (Item) -> Bool) {
        guard let item = doc.items.first(where: { $0.isActive && $0.parentId == nil && match($0) }) else { return }
        model.reveal(item.id)
    }
}
