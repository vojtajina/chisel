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

/// Pins the core message ("this is it"), or shows that it's pinned.
struct PinButton: View {
    let doc: PostDocument

    var body: some View {
        let pinned = doc.isCorePinned
        Button {
            pinned ? doc.unpinCore() : doc.pinCore()
        } label: {
            Label(pinned ? "Pinned" : "Pin core", systemImage: pinned ? "pin.fill" : "pin")
        }
        .buttonStyle(.borderless)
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
                HStack(spacing: 2) {
                    ForEach(results) { r in Segment(state: r.state) }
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

    struct Segment: View {
        let state: CheckState
        var body: some View {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(fill)
                .overlay(RoundedRectangle(cornerRadius: 1.5).strokeBorder(stroke, lineWidth: 1))
                .frame(width: 12, height: 6)
        }
        private var fill: Color {
            switch state {
            case .pass: .green.opacity(0.75)
            case .fail, .pending, .off: .clear
            }
        }
        private var stroke: Color {
            switch state {
            case .pass: .clear
            case .fail: .secondary
            case .pending: .secondary.opacity(0.5)
            case .off: .secondary.opacity(0.2)
            }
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
                    .font(.headline)
                Spacer()
                if doc.isBusy(key: "ready") {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Is it ready?") { model.checkReadiness() }
                        .help("Ask Claude, as your editor, whether this can ship (⇧⌘R)")
                }
            }
            .padding(12)
            if let v = doc.editorVerdict {
                Label(v.reason, systemImage: v.pass ? "checkmark.seal" : "text.bubble")
                    .font(.callout)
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
            Image(systemName: icon(r.state))
                .foregroundStyle(r.state == .pass ? .green : .secondary)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 4) {
                Text(r.check.title)
                    .foregroundStyle(r.state == .off ? .secondary : .primary)
                Text(r.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(r.questions, id: \.self) { q in
                    Label(q, systemImage: "questionmark.circle")
                        .font(.caption)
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
        .font(.caption)
    }

    private func showFlagged() { showFirst(\.isFlagged) }

    private func showFirst(_ match: (Item) -> Bool) {
        guard let item = doc.items.first(where: { $0.isActive && $0.parentId == nil && match($0) }) else { return }
        model.reveal(item.id)
    }

    private func icon(_ s: CheckState) -> String {
        switch s {
        case .pass: "checkmark.circle.fill"
        case .fail: "circle"
        case .pending: "circle.dotted"
        case .off: "minus.circle"
        }
    }
}
