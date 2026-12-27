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

                    Button { showHistory.toggle() } label: {
                        Image(systemName: "clock.arrow.circlepath")
                    }
                    .help("History of this \(model.artifact.longLabel)")
                    .popover(isPresented: $showHistory, arrowEdge: .bottom) {
                        HistoryPopover(doc: doc, artifact: model.artifact)
                    }

                    Menu {
                        ForEach(AIAction.allCases.filter { $0.applies(to: model.artifact) }, id: \.self) { action in
                            let label = action == .simplify && model.editorSelection != nil
                                ? "Simplify Selection" : action.label(for: model.artifact)
                            Button(label) { model.run(action) }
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
                                    Text("\(count)")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 4).padding(.vertical, 1)
                                        .background(Color.orange, in: Capsule())
                                        .offset(x: 9, y: -7)
                                }
                            }
                    }
                    .help("Feedback, ideas & edits")
                }
            }
    }
}

struct ArtifactTabs: View {
    @Environment(AppModel.self) private var model
    let doc: PostDocument

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Artifact.allCases) { a in
                TabButton(doc: doc, artifact: a)
            }
        }
    }
}

private struct TabButton: View {
    @Environment(AppModel.self) private var model
    let doc: PostDocument
    let artifact: Artifact
    @State private var hovering = false

    var body: some View {
        let selected = model.artifact == artifact
        let proposals = doc.proposalCount(artifact)
        let others = doc.activeCount(artifact)
        let flagged = doc.flaggedCount(artifact)
        Button { model.artifact = artifact } label: {
            Text(artifact.label)
                .font(.system(size: 13, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? .primary : (doc.isEmpty(artifact) ? .tertiary : .secondary))
                .overlay(alignment: .topTrailing) {
                    // Red: flagged must-fix. Blue: changes to apply or reject. Orange: other things to review.
                    if flagged > 0 {
                        Text("\(flagged)")
                            .font(.system(size: 8.5, weight: .bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 3.5).padding(.vertical, 0.5)
                            .background(Color.red, in: Capsule())
                            .offset(x: 11, y: -5)
                    } else if proposals > 0 {
                        Text("\(proposals)")
                            .font(.system(size: 8.5, weight: .bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 3.5).padding(.vertical, 0.5)
                            .background(Color.accentColor, in: Capsule())
                            .offset(x: 11, y: -5)
                    } else if others > 0 {
                        Circle().fill(Color.orange).frame(width: 5, height: 5).offset(x: 6, y: 0)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.primary.opacity(hovering ? 0.08 : 0)))
                .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help(flagged > 0 ? "\(flagged) flagged must-fix item\(flagged == 1 ? "" : "s")" + (others > flagged ? ", \(others - flagged) more to review" : "")
              : proposals > 0 ? "\(proposals) proposed change\(proposals == 1 ? "" : "s") to apply or reject"
              : others > 0 ? "\(others) item\(others == 1 ? "" : "s") to review" : "")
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
                    .font(.system(size: 13, weight: .semibold))
                    .focused($fieldFocused)
                    .frame(width: 320)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color(nsColor: .textBackgroundColor)))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.6)))
                    .onSubmit { commit() }
                    .onExitCommand { editing = false }
                    .onChange(of: fieldFocused) { _, focused in if !focused && editing { commit() } }
            } else {
                Text(doc.displayTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(doc.isUntitled ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 380, alignment: .leading)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.leading, 8)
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
                    .padding(.horizontal, 6)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Switch post")
        }
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.primary.opacity(!editing && (hovering || open) ? 0.08 : 0)))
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
                    .foregroundStyle(.tertiary)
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
            .font(.callout)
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
                        .font(.system(size: 13, weight: isCurrent ? .semibold : .regular))
                        .foregroundStyle(post.title == nil ? .secondary : .primary)
                        .lineLimit(1)
                    Text(post.modified.formatted(.relative(presentation: .named)))
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                Spacer(minLength: 8)
                if isCurrent {
                    Image(systemName: "checkmark").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(highlighted == post.folder ? 0.08 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { if $0 { highlighted = post.folder } else if highlighted == post.folder { highlighted = nil } }
    }
}
