import SwiftUI
import WriterCore

struct PostView: View {
    @Environment(AppModel.self) private var model
    let doc: PostDocument
    @State private var showHistory = false

    var body: some View {
        @Bindable var model = model
        // A plain side panel rather than .inspector: the inspector takes over the toolbar's trailing
        // area, which would move the action buttons above the panel.
        HStack(spacing: 0) {
            ArtifactView(doc: doc, artifact: model.artifact)
            if model.showItems {
                Divider()
                ItemsDrawer(doc: doc, artifact: model.artifact)
                    .frame(width: 360)
                    .background(Color(nsColor: .windowBackgroundColor))
                    .transition(.move(edge: .trailing))
            }
        }
        .animation(.snappy(duration: 0.25), value: model.showItems)
            .navigationTitle(doc.displayTitle)
            .toolbar(removing: .title)  // replaced by the clickable post switcher
            .toolbar {
                ToolbarItemGroup(placement: .navigation) {
                    Button { model.newPost() } label: {
                        Image(systemName: "square.and.pencil")
                    }
                    .help("New Post (⌘N)")
                    PostSwitcher(doc: doc)
                }
                ToolbarItem(placement: .principal) {
                    ArtifactTabs(doc: doc)
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button { model.openInObsidian() } label: {
                        Image(systemName: "arrow.up.forward.app")
                    }
                    .help("Open in Obsidian (⇧⌘E)")

                    Button { model.copyForSubstack() } label: {
                        Image(systemName: "doc.on.clipboard")
                    }
                    .help(model.artifact == .title ? "Copy the title for Substack's title field (⇧⌘C)"
                          : "Copy for Substack: the body as formatted text, without the title (⇧⌘C)")
                    .disabled(model.artifact == .title ? doc.isEmpty(.title) : doc.isEmpty(.post))

                    Button { showHistory.toggle() } label: {
                        Image(systemName: "clock.arrow.circlepath")
                    }
                    .help("History of this \(model.artifact.longLabel)")
                    .popover(isPresented: $showHistory, arrowEdge: .bottom) {
                        HistoryPopover(doc: doc, artifact: model.artifact)
                    }

                    Menu {
                        ForEach(AIAction.allCases.filter { $0.applies(to: model.artifact) }, id: \.self) { action in
                            let label = model.editorSelection != nil ? action.selectionLabel : nil
                            Button(label ?? action.label(for: model.artifact)) { model.run(action) }
                                .disabled(action == .sources && model.editorSelection == nil)
                        }
                        Divider()
                        Button("Is It Ready?") { model.checkReadiness() }
                    } label: {
                        if doc.isBusy(model.artifact) || doc.isBusy(key: "ready") {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "sparkles")
                        }
                    }
                    .help("Ask Claude")

                    Button { model.showItems.toggle() } label: {
                        let count = doc.activeCount(model.artifact)
                        Image(systemName: "sidebar.right")
                            .overlay(alignment: .topTrailing) {
                                if count > 0 && !model.showItems {
                                    Circle().fill(Theme.badge).frame(width: 6, height: 6).offset(x: 4, y: -3)
                                }
                            }
                    }
                    .help("Feedback, ideas & edits (⌘I)")
                }
            }
    }
}

struct ArtifactTabs: View {
    @Environment(AppModel.self) private var model
    let doc: PostDocument

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Artifact.allCases) { a in
                TabButton(doc: doc, artifact: a)
            }
        }
        .padding(.horizontal, 2)
    }
}

private struct TabButton: View {
    @Environment(AppModel.self) private var model
    let doc: PostDocument
    let artifact: Artifact
    @State private var hovering = false

    var body: some View {
        let selected = model.artifact == artifact
        let waiting = doc.activeCount(artifact)
        let proposals = doc.proposalCount(artifact)
        let flagged = doc.flaggedCount(artifact)
        Button { model.artifact = artifact } label: {
            Text(artifact.label)
                .font(Theme.font)
                .foregroundStyle(selected ? .primary : .secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Capsule().fill(Color.primary.opacity(selected ? 0.1 : (hovering ? 0.06 : 0))))
                // Something waiting on this tab: a blue dot, like an unread message.
                .overlay(alignment: .topTrailing) {
                    if waiting > 0 {
                        Circle().fill(Theme.badge).frame(width: 6, height: 6).offset(x: -3, y: 2)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help(Self.help(waiting: waiting, proposals: proposals, flagged: flagged))
    }

    static func help(waiting: Int, proposals: Int, flagged: Int) -> String {
        guard waiting > 0 else { return "" }
        var parts = ["\(waiting) to review"]
        if proposals > 0 { parts.append("\(proposals) proposed change\(proposals == 1 ? "" : "s")") }
        if flagged > 0 { parts.append("\(flagged) flagged") }
        return parts.joined(separator: " · ")
    }
}

/// The post name in the toolbar. Click it (or the chevron) to switch posts; double-click it to rename.
struct PostSwitcher: View {
    @Environment(AppModel.self) private var model
    let doc: PostDocument
    @State private var open = false
    @State private var hovering = false
    @State private var editing = false
    @State private var draft = ""
    @FocusState private var fieldFocused: Bool

    var body: some View {
        HStack(spacing: 2) {
            if editing {
                TextField("Post name", text: $draft)
                    .textFieldStyle(.plain)
                    .font(Theme.font.weight(.semibold))
                    .focused($fieldFocused)
                    .frame(width: 320)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color(nsColor: .textBackgroundColor)))
                    .overlay(Capsule().strokeBorder(Color.accentColor.opacity(0.6)))
                    .onSubmit { commit() }
                    .onExitCommand { editing = false }
                    .onChange(of: fieldFocused) { _, focused in if !focused && editing { commit() } }
            } else {
                Text(doc.displayTitle)
                    .font(Theme.font.weight(.semibold))
                    .foregroundStyle(doc.isUntitled ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 380, alignment: .leading)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.leading, 12)
                    .padding(.vertical, 5)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { startEditing() }
                    .onTapGesture { open.toggle() }
                    .help("Click to switch post, double-click to rename")
            }
            Button { open.toggle() } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 5)
                    .padding(.trailing, 10)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Switch post")
        }
        .background(Capsule().fill(Color.primary.opacity(!editing && (hovering || open) ? 0.06 : 0)))
        .onHover { hovering = $0 }
        .onChange(of: doc.paths) { _, _ in model.postMoved() }
        .popover(isPresented: $open, arrowEdge: .bottom) {
            PostPicker(
                current: doc.paths.folder,
                onPick: { folder in open = false; model.open(folder) },
                onOpenFolder: {
                    open = false
                    DispatchQueue.main.async { model.showOpenPanel() }
                })
        }
    }

    private func startEditing() {
        open = false
        draft = doc.isUntitled ? "" : doc.displayTitle
        editing = true
        DispatchQueue.main.async { fieldFocused = true }
    }

    private func commit() {
        editing = false
        model.renamePost(draft)
    }
}

struct PostPicker: View {
    @Environment(AppModel.self) private var model
    let current: URL
    let onPick: (URL) -> Void
    let onOpenFolder: () -> Void
    @State private var query = ""
    @State private var posts: [PostSummary] = []
    @State private var highlighted: URL?
    @FocusState private var searchFocused: Bool

    private var filtered: [PostSummary] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return posts }
        return posts.filter {
            $0.displayTitle.localizedCaseInsensitiveContains(q) || $0.folder.lastPathComponent.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            TextField("Search posts", text: $query)
                .textFieldStyle(.roundedBorder)
                .focused($searchFocused)
                .padding(10)
                .onSubmit { if let first = filtered.first { onPick(first.folder) } }
            Divider()
            if filtered.isEmpty {
                Text(posts.isEmpty ? "No posts yet" : "No matches")
                    .font(Theme.font)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(filtered) { post in
                            row(post)
                        }
                    }
                    .padding(6)
                }
                .frame(maxHeight: 420)
            }
            Divider()
            HStack {
                Text(model.persona)
                    .foregroundStyle(.tertiary)
                    .help("Posts of this persona. Switch personas in the Chisel menu.")
                Spacer()
                Button("Open Folder…", action: onOpenFolder)
            }
            .buttonStyle(.borderless)
            .font(Theme.small)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .frame(width: 380)
        .onAppear {
            posts = model.store?.listPosts() ?? []
            searchFocused = true
        }
    }

    private func row(_ post: PostSummary) -> some View {
        let isCurrent = post.folder == current
        return Button { onPick(post.folder) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(post.displayTitle)
                        .font(Theme.font.weight(isCurrent ? .semibold : .regular))
                        .foregroundStyle(post.title == nil ? .secondary : .primary)
                        .lineLimit(1)
                    Text(post.modified.formatted(.relative(presentation: .named)))
                        .font(Theme.small)
                        .foregroundStyle(.tertiary)
                }
                Spacer(minLength: 8)
                if isCurrent {
                    Image(systemName: "checkmark").font(Theme.small).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(highlighted == post.folder ? 0.06 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { if $0 { highlighted = post.folder } else if highlighted == post.folder { highlighted = nil } }
    }
}
