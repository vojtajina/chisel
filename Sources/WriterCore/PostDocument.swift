import Foundation
import Observation

/// One open post: its artifacts, items and threads, plus every action you can take on them.
@MainActor @Observable
public final class PostDocument {
    /// Changes when the post is renamed (its folder moves).
    public private(set) var paths: PostPaths
    public let store: VaultStore
    public var git: GitHistory?
    public var runner: ClaudeRunner

    public private(set) var texts: [Artifact: String] = [:]
    public private(set) var notes = ""
    public private(set) var meta: PostMeta
    public private(set) var items: [Item] = []
    /// Loaded thread transcripts, keyed by item id.
    public private(set) var threads: [String: [ThreadMessage]] = [:]
    /// Keys of running Claude calls: "feedback.post", "thread.<id>", "regen.<id>".
    public private(set) var busy: Set<String> = []
    public var lastError: String?
    /// Called when a run produced new items for an artifact.
    @ObservationIgnored public var onNewItems: ((Artifact) -> Void)?
    /// Name the post automatically once it has enough content (the app turns this on).
    @ObservationIgnored public var autoNames = false
    @ObservationIgnored private var autoNameTried = false
    /// Check consistency automatically after idle typing and applied changes (the app turns this on).
    @ObservationIgnored public var autoSync = false
    @ObservationIgnored public var syncIdleDelay: Duration = .seconds(10)
    @ObservationIgnored private var syncTimer: Task<Void, Never>?
    @ObservationIgnored private var syncAgain = false

    public init(paths: PostPaths, store: VaultStore, git: GitHistory?, runner: ClaudeRunner) {
        self.paths = paths
        self.store = store
        self.git = git
        self.runner = runner
        self.meta = VaultStore.readJSON(PostMeta.self, from: paths.meta)
            ?? PostMeta()
        let migrated = Self.migrateLegacyFiles(paths)
        reload()
        if meta.syncBaseline == nil {
            // Start tracking from what's there now; written with the next save.
            meta.syncBaseline = Dictionary(uniqueKeysWithValues: Sync.artifacts.map { ($0.rawValue, Sync.comparable($0, text($0))) })
            try? VaultStore.writeJSON(meta, to: paths.meta)
        }
        if !migrated.isEmpty {
            // Re-save items so legacy artifact names ("title", "nostr") are rewritten.
            save(message: "migrate: title into post.md, nostr.md → blurb.md",
                 extra: migrated + [paths.folder.appendingPathComponent("title.md"), paths.folder.appendingPathComponent("nostr.md")])
        }
    }

    /// Older posts had title.md and nostr.md. Folds the title into post.md's H1 and renames nostr.md.
    /// Returns the files it changed.
    static func migrateLegacyFiles(_ paths: PostPaths) -> [URL] {
        let fm = FileManager.default
        var changed: [URL] = []
        let titleURL = paths.folder.appendingPathComponent("title.md")
        if fm.fileExists(atPath: titleURL.path) {
            let title = VaultStore.read(titleURL).trimmingCharacters(in: .whitespacesAndNewlines)
            let post = VaultStore.read(paths.url(.post))
            if !title.isEmpty, PostTitle.extract(post) == nil {
                try? VaultStore.write(PostTitle.set(title, in: post), to: paths.url(.post))
                changed.append(paths.url(.post))
            }
            try? fm.removeItem(at: titleURL)
            changed.append(titleURL)
        }
        let nostrURL = paths.folder.appendingPathComponent("nostr.md")
        if fm.fileExists(atPath: nostrURL.path) {
            if fm.fileExists(atPath: paths.url(.blurb).path) {
                if VaultStore.read(paths.url(.blurb)).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    try? fm.removeItem(at: paths.url(.blurb))
                    try? fm.moveItem(at: nostrURL, to: paths.url(.blurb))
                }
            } else {
                try? fm.moveItem(at: nostrURL, to: paths.url(.blurb))
            }
            changed.append(paths.url(.blurb))
        }
        return changed
    }

    // MARK: Loading

    /// Re-reads everything from disk (cheap; called on any file change in the folder).
    public func reload() {
        for a in Artifact.allCases where a != .title {
            let t = VaultStore.read(paths.url(a))
            if texts[a] != t { texts[a] = t }
        }
        // Keep what's being typed in the Title tab (e.g. a trailing space) unless the H1 really changed.
        let h1 = PostTitle.extract(texts[.post, default: ""]) ?? ""
        if h1 != texts[.title, default: ""].trimmingCharacters(in: .whitespaces) { texts[.title] = h1 }
        let n = VaultStore.read(paths.notes)
        if n != notes { notes = n }
        if let m = VaultStore.readJSON(PostMeta.self, from: paths.meta), m != meta { meta = m }
        if let loaded = VaultStore.readJSON([Item].self, from: paths.items), loaded != items { items = loaded }
        for id in threads.keys {
            let parsed = ThreadTranscript.parse(VaultStore.read(paths.thread(id)))
            if parsed.count >= threads[id, default: []].count, parsed != threads[id] { threads[id] = parsed }
        }
        revalidateEdits()
        autoNameIfReady()
    }

    /// Marks edits stale when the author changed the text under them (and un-stales them if it's back).
    private func revalidateEdits() {
        var changed = false
        for i in items.indices where items[i].kind == .edit && (items[i].status == .open || items[i].status == .stale) {
            let ok = DiffEngine.canApply(before: items[i].before ?? "", to: texts[items[i].artifact, default: ""])
            let status: ItemStatus = ok ? .open : .stale
            if items[i].status != status { items[i].status = status; changed = true }
        }
        if changed { try? VaultStore.writeJSON(items, to: paths.items) }
    }

    // MARK: Queries

    /// The name, else the H1, else the day the post was started.
    public var displayTitle: String {
        PostName.resolve(meta: meta, post: text(.post), folder: paths.name) ?? PostName.dateLabel(meta.createdAt)
    }

    public var isUntitled: Bool { PostName.resolve(meta: meta, post: text(.post), folder: paths.name) == nil }

    public func text(_ a: Artifact) -> String { texts[a, default: ""] }

    public func isEmpty(_ a: Artifact) -> Bool {
        texts[a, default: ""].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Nothing written and nothing asked yet: safe to discard.
    public var isPristine: Bool {
        Artifact.allCases.allSatisfy(isEmpty) && notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && items.isEmpty && meta.name == nil
    }

    public func item(_ id: String) -> Item? { items.first { $0.id == id } }

    public func topLevelItems(_ a: Artifact) -> [Item] {
        items.filter { $0.artifact == a && $0.parentId == nil }
    }

    public func children(of id: String) -> [Item] { items.filter { $0.parentId == id } }

    public func activeCount(_ a: Artifact) -> Int { topLevelItems(a).filter(\.isActive).count }

    /// Open edits and anchored open/todo feedback for an artifact — what the text view decorates.
    /// Options left in the thread of an already resolved item aren't shown.
    public func decorations(_ a: Artifact) -> [Item] {
        items.filter { $0.artifact == a && ($0.status == .open || $0.status == .todo) &&
            ($0.kind == .edit || $0.anchor?.isEmpty == false) &&
            ($0.parentId.map { item($0)?.isActive == true } ?? true) }
    }

    /// Proposed changes (diffs) on an artifact waiting to be applied or rejected.
    public func proposalCount(_ a: Artifact) -> Int { decorations(a).filter { $0.kind == .edit }.count }

    public func isBusy(_ a: Artifact) -> Bool {
        AIAction.allCases.contains { busy.contains("\($0.rawValue).\(a.rawValue)") }
    }

    public func isBusy(key: String) -> Bool { busy.contains(key) }

    // MARK: Review actions

    public func accept(_ id: String) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        var item = items[idx]
        var touched: [Artifact] = []
        var message = ""

        switch item.kind {
        case .discussion:
            item.status = .done
            message = "\(item.artifact.rawValue): close discussion \(Self.short(item.text))"
        case .feedback:
            item.status = .todo
            message = "\(item.artifact.rawValue): todo \(Self.short(item.text))"
        case .title:
            do {
                try writeText(item.text, to: .title)
            } catch { lastError = error.localizedDescription; return }
            item.status = .done
            touched.append(.title)
            message = "post: title \(Self.short(item.text))"
            resolveParent(of: item)
        case .idea:
            if item.parentId != nil || item.artifact == .post {
                // Inside a thread, picking an option continues the conversation; a post angle is a todo.
                item.status = item.parentId != nil ? .done : .todo
                message = "\(item.artifact.rawValue): pick idea \(Self.short(item.text))"
            } else {
                do {
                    try writeText(item.text.trimmingCharacters(in: .whitespacesAndNewlines) + "\n", to: item.artifact)
                } catch { lastError = error.localizedDescription; return }
                item.status = .done
                touched.append(item.artifact)
                message = "\(item.artifact.rawValue): accept \(Self.short(item.text))"
            }
        case .edit:
            let current = text(item.artifact)
            do {
                let updated = try DiffEngine.apply(before: item.before ?? "", after: item.after ?? "", to: current)
                try writeText(updated, to: item.artifact)
                item.status = .done
                touched.append(item.artifact)
                message = "\(item.artifact.rawValue): apply edit \(Self.short(item.text))"
                // Other options for the same passage are now moot.
                if let pid = item.parentId {
                    for i in items.indices where items[i].id != item.id && items[i].parentId == pid
                        && items[i].kind == .edit && items[i].isActive
                        && items[i].artifact == item.artifact && items[i].before == item.before {
                        items[i].status = .rejected
                        items[i].rejectReason = "picked another option"
                        items[i].resolvedAt = Date()
                    }
                }
            } catch {
                item.status = .stale
                items[idx] = item
                lastError = "That edit no longer matches the text. Regenerate it?"
                save(message: "items: stale edit")
                return
            }
            resolveParent(of: item)
        }
        item.resolvedAt = item.status == .done ? Date() : nil
        items[idx] = item
        if item.fromSync == true {
            // The author took the proposal: that part is in sync again, no new check for it.
            for a in touched { setBaseline(a) }
        }
        save(message: message, artifacts: touched)
        if !touched.isEmpty && item.fromSync != true { Task { await checkSync() } }
    }

    /// An accepted change resolves the feedback it was discussed under, once no other option
    /// proposed in that thread is still waiting.
    private func resolveParent(of item: Item) {
        if let pid = item.parentId, let pidx = items.firstIndex(where: { $0.id == pid }),
           items[pidx].status == .todo || items[pidx].status == .open,
           items[pidx].kind != .discussion,  // a chat stays until the author closes it
           !items.contains(where: { $0.parentId == pid && $0.id != item.id && $0.isActive }) {
            items[pidx].status = .done
            items[pidx].resolvedAt = Date()
        }
    }

    public func reject(_ id: String, reason: String?) {
        update(id, message: "items: reject") {
            $0.status = .rejected
            let r = reason?.trimmingCharacters(in: .whitespacesAndNewlines)
            $0.rejectReason = r?.isEmpty == false ? r : nil
            $0.resolvedAt = Date()
        }
    }

    public func markDone(_ id: String) {
        update(id, message: "items: done") { $0.status = .done; $0.resolvedAt = Date() }
    }

    public func reopen(_ id: String) {
        update(id, message: "items: reopen") {
            $0.status = $0.kind == .feedback && $0.status == .done ? .todo : .open
            $0.rejectReason = nil
            $0.resolvedAt = nil
        }
        revalidateEdits()
    }

    /// Removes every unresolved item on an artifact, with its thread and the options proposed in it.
    /// Resolved items stay, so Claude still knows what was rejected or done. History keeps the rest.
    public func clearItems(_ a: Artifact) {
        let cleared = Set(topLevelItems(a).filter(\.isActive).map(\.id))
        // Also leftovers proposed in the thread of an item that's already resolved.
        let leftovers = Set(items.filter { i in
            i.artifact == a && i.isActive && i.parentId.map { item($0)?.isActive != true } == true
        }.map(\.id))
        guard !cleared.isEmpty || !leftovers.isEmpty else { return }
        var removedThreads: [URL] = []
        for id in cleared {
            threads[id] = nil
            let url = paths.thread(id)
            if FileManager.default.fileExists(atPath: url.path) {
                try? FileManager.default.removeItem(at: url)
                removedThreads.append(url)
            }
        }
        items.removeAll { cleared.contains($0.id) || leftovers.contains($0.id) || $0.parentId.map(cleared.contains) == true }
        save(message: "items: clear \(a.rawValue) (\(cleared.count))", extra: removedThreads)
    }

    private func update(_ id: String, message: String, _ change: (inout Item) -> Void) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[idx])
        save(message: message)
    }

    // MARK: Meta

    public func setStage(_ stage: Stage) {
        meta.stage = stage
        save(message: "meta: stage \(stage.rawValue)")
    }

    // MARK: Name

    /// Renames the post and moves its folder to `yyyy-MM-dd-<slug>` so the vault stays readable.
    public func rename(to raw: String) {
        let name = PostName.clean(raw)
        guard !name.isEmpty, name != meta.name else { return }
        meta.name = name
        var moved: [URL] = []
        let slug = VaultStore.slugify(name)
        if !slug.isEmpty {
            let fm = FileManager.default
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.dateFormat = "yyyy-MM-dd"
            let base = "\(PostName.datePrefix(paths.name) ?? df.string(from: meta.createdAt))-\(slug)"
            let parent = paths.folder.deletingLastPathComponent()
            var candidate = base, n = 2
            while candidate != paths.name, fm.fileExists(atPath: parent.appendingPathComponent(candidate).path) {
                candidate = "\(base)-\(n)"
                n += 1
            }
            if candidate != paths.name {
                let target = parent.appendingPathComponent(candidate, isDirectory: true)
                do {
                    try fm.moveItem(at: paths.folder, to: target)
                    moved = [paths.folder, target]
                    paths = PostPaths(folder: target)
                } catch {
                    lastError = "Couldn't rename the folder: \(error.localizedDescription)"
                }
            }
        }
        save(message: "rename: \(Self.short(name))", extra: moved)
    }

    /// Once there's enough to go on, names an untitled post: from its H1 if it has one, else by asking Claude.
    public func autoNameIfReady() {
        guard autoNames, !autoNameTried, meta.name == nil, PostName.fromFolder(paths.name) == nil else { return }
        let words = [Artifact.core, .outline, .post].map { PostName.wordCount(text($0)) }.reduce(0, +)
        guard words >= PostName.autoNameWords else { return }
        autoNameTried = true
        if let h1 = PostTitle.extract(text(.post)) {
            rename(to: h1)
            return
        }
        var quick = runner
        quick.model = "haiku"  // a name doesn't need a big model
        let prompt = Prompts.namePrompt(context())
        busy.insert("name")
        Task { [weak self] in
            let result = try? await quick.run(NameResponse.self, prompt: prompt, system: Prompts.nameSystem,
                                              schema: Prompts.nameSchema)
            guard let self else { return }
            self.busy.remove("name")
            // The author may have named it meanwhile.
            if let name = result?.value.name, self.meta.name == nil { self.rename(to: name) }
        }
    }

    // MARK: Claude

    public func context() -> PostContext {
        PostContext(texts: texts, notes: notes, voice: store.voiceText(),
                    audience: store.audienceText(), items: items)
    }

    /// `selection`: an exact passage of the artifact to limit the action to (used by simplify).
    public func run(_ action: AIAction, on artifact: Artifact, selection: String? = nil) async {
        let key = "\(action.rawValue).\(artifact.rawValue)"
        guard !busy.contains(key) else { return }
        busy.insert(key)
        defer { busy.remove(key) }
        lastError = nil
        let ctx = context()
        do {
            let (_, response) = try await runner.run(
                ItemsResponse.self,
                prompt: Prompts.actionPrompt(action, artifact, ctx, selection: selection),
                system: Prompts.system(ctx),
                schema: Prompts.itemsSchema)
            let new = makeItems(response.items, defaultArtifact: artifact, parentId: nil)
            items.append(contentsOf: new)
            save(message: "items: \(action.rawValue) on \(artifact.rawValue) (\(new.count))")
            if new.isEmpty { lastError = "Claude had nothing to add." } else { onNewItems?(artifact) }
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Turns Claude's proposals into items, dropping malformed edits and flagging ones that don't apply.
    func makeItems(_ proposed: [ProposedItem], defaultArtifact: Artifact, parentId: String?) -> [Item] {
        // In a thread, whatever the author can accept is an explicit diff.
        let proposed = parentId == nil ? proposed : proposed.compactMap { asEdit($0, defaultArtifact: defaultArtifact) }
        return proposed.compactMap { p in
            let artifact = p.kind == .title ? .title : (p.artifact ?? defaultArtifact)
            var item = Item(artifact: artifact, kind: p.kind, text: p.text.trimmingCharacters(in: .whitespacesAndNewlines),
                            anchor: p.anchor?.isEmpty == true ? nil : p.anchor, parentId: parentId)
            if p.kind == .title {
                item.text = item.text.trimmingCharacters(in: CharacterSet(charactersIn: "#\"“”").union(.whitespaces))
                item.anchor = nil
                item.titleNote = p.note?.isEmpty == false ? p.note : nil
            }
            if p.kind == .edit {
                guard let after = p.after else { return nil }
                let before = p.before ?? ""
                if before == after { return nil }
                item.before = before
                item.after = after
                item.anchor = nil
                if !DiffEngine.canApply(before: before, to: text(artifact)) { item.status = .stale }
            }
            if let a = item.anchor, !text(artifact).contains(a) { item.anchor = nil }
            return item
        }
    }

    /// Turns a thread's title or idea into an edit of the text it would replace (nil if it can't be one).
    private func asEdit(_ p: ProposedItem, defaultArtifact: Artifact) -> ProposedItem? {
        let target: Artifact
        switch p.kind {
        case .edit, .feedback, .discussion: return p
        case .title: target = .title
        case .idea:
            target = p.artifact ?? defaultArtifact
            if target == .post { return p }  // an angle for the whole body isn't a diff
        }
        let current = text(target)
        let after = p.kind == .title
            ? p.text.trimmingCharacters(in: CharacterSet(charactersIn: "#\"“”").union(.whitespacesAndNewlines))
            : p.text.trimmingCharacters(in: .whitespacesAndNewlines) + (target == .title ? "" : "\n")
        let empty = current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        var e = ProposedItem(kind: .edit, artifact: target, text: "", before: empty ? "" : current, after: after)
        if empty && !current.isEmpty { e.before = nil }  // whitespace-only: can't diff, drop
        return e.before == nil ? nil : e
    }

    // MARK: Consistency

    private func setBaseline(_ a: Artifact) {
        guard Sync.artifacts.contains(a) else { return }
        meta.syncBaseline = meta.syncBaseline ?? [:]
        meta.syncBaseline?[a.rawValue] = Sync.comparable(a, text(a))
        if a == .post { meta.syncBaseline?[Artifact.title.rawValue] = Sync.comparable(.title, text(.title)) }
    }

    /// Checks consistency once typing has been idle for a while.
    public func scheduleSync() {
        guard autoSync else { return }
        syncTimer?.cancel()
        let delay = syncIdleDelay
        syncTimer = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.checkSync()
        }
    }

    /// Artifacts that changed significantly since the piece was last in sync.
    public func unsyncedArtifacts() -> [Artifact] {
        let base = meta.syncBaseline ?? [:]
        return Sync.artifacts.filter { Sync.isSignificant($0, old: base[$0.rawValue] ?? "", new: text($0)) }
    }

    /// If a part changed significantly, asks Claude what in the other parts no longer fits and adds
    /// its proposals as edits. Changes are compared with the last synced text, so small edits add up.
    public func checkSync() async {
        guard autoSync else { return }
        syncTimer?.cancel()
        guard !busy.contains("sync") else { syncAgain = true; return }
        let changed = unsyncedArtifacts()
        guard !changed.isEmpty else { return }
        let base = meta.syncBaseline ?? [:]
        let changes = changed.map { (artifact: $0, before: base[$0.rawValue] ?? "", after: text($0)) }
        let targets = Sync.artifacts.filter { !changed.contains($0) && !isEmpty($0) }
        // These changes are handled from here on; later edits are compared with this version.
        for a in changed { setBaseline(a) }
        guard !targets.isEmpty else {
            try? VaultStore.writeJSON(meta, to: paths.meta)
            return
        }

        busy.insert("sync")
        defer {
            busy.remove("sync")
            if syncAgain { syncAgain = false; Task { await checkSync() } }
        }
        let ctx = context()
        do {
            let (_, response) = try await runner.run(
                ItemsResponse.self,
                prompt: Prompts.syncPrompt(changes: changes, targets: targets, ctx),
                system: Prompts.system(ctx), schema: Prompts.itemsSchema)
            // Edits only on the parts that didn't change (never filling empty ones); feedback anywhere synced.
            let proposed = response.items.filter { p in
                let a = p.artifact ?? .post
                switch p.kind {
                case .edit: return targets.contains(a) && !(p.before ?? "").isEmpty
                case .feedback: return Sync.artifacts.contains(a)
                default: return false
                }
            }
            var new = makeItems(proposed, defaultArtifact: .post, parentId: nil)
            for i in new.indices { new[i].fromSync = true }
            items.append(contentsOf: new)
            save(message: "sync: \(changed.map(\.rawValue).joined(separator: ", ")) changed (\(new.count) proposals)")
            for a in Set(new.map(\.artifact)) { onNewItems?(a) }
        } catch {
            // Try again next time.
            for c in changes { meta.syncBaseline?[c.artifact.rawValue] = c.before }
            lastError = error.localizedDescription
        }
    }

    // MARK: Threads

    public func messages(for itemId: String) -> [ThreadMessage] { threads[itemId] ?? [] }

    /// Loads a transcript from disk (call from onAppear, not during view evaluation).
    public func loadThread(_ itemId: String) {
        guard threads[itemId] == nil else { return }
        threads[itemId] = ThreadTranscript.parse(VaultStore.read(paths.thread(itemId)))
    }

    /// Starts a conversation about an artifact, or about `passage` in it. Returns the new item's id;
    /// the first message is sent by `send(_:in:)`.
    public func startDiscussion(_ message: String, on artifact: Artifact, about passage: String?) -> String? {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let anchor = passage.flatMap { p in
            p.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !self.text(artifact).contains(p) ? nil : p
        }
        let item = Item(artifact: artifact, kind: .discussion, text: text, anchor: anchor)
        items.append(item)
        save(message: "\(artifact.rawValue): discuss \(Self.short(text))")
        return item.id
    }

    public func send(_ message: String, in itemId: String) async {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let item = item(itemId) else { return }
        let key = "thread.\(itemId)"
        guard !busy.contains(key) else { return }
        busy.insert(key)
        defer { busy.remove(key) }
        lastError = nil

        loadThread(itemId)
        var msgs = messages(for: itemId)
        let previous = msgs
        msgs.append(ThreadMessage(role: .author, text: text))
        threads[itemId] = msgs
        writeTranscript(item, msgs)

        let ctx = context()
        let system = Prompts.system(ctx)
        do {
            var result: (sessionId: String, value: ThreadResponse)
            if let session = item.threadId {
                do {
                    result = try await runner.run(
                        ThreadResponse.self,
                        prompt: Prompts.threadFollowUp(item: item, message: text, ctx: ctx, children: children(of: itemId)),
                        system: system, schema: Prompts.threadSchema, resume: session)
                } catch {
                    // Session gone (e.g. another Mac or cleared): restart with the transcript inlined.
                    let transcript = previous.map { "\($0.role.rawValue): \($0.text)" }.joined(separator: "\n\n")
                    result = try await runner.run(
                        ThreadResponse.self,
                        prompt: Prompts.threadOpening(item: item, message: "(Earlier conversation:\n\(transcript))\n\n\(text)", ctx: ctx),
                        system: system, schema: Prompts.threadSchema)
                }
            } else {
                result = try await runner.run(
                    ThreadResponse.self,
                    prompt: Prompts.threadOpening(item: item, message: text, ctx: ctx),
                    system: system, schema: Prompts.threadSchema)
            }
            msgs.append(ThreadMessage(role: .claude, text: result.value.reply))
            threads[itemId] = msgs
            writeTranscript(item, msgs)
            if let idx = items.firstIndex(where: { $0.id == itemId }) { items[idx].threadId = result.sessionId }
            let new = makeItems(result.value.items, defaultArtifact: item.artifact, parentId: itemId)
            items.append(contentsOf: new)
            save(message: "thread: \(Self.short(item.text))", extra: [paths.thread(itemId)])
        } catch {
            lastError = error.localizedDescription
            save(message: "thread: \(Self.short(item.text))", extra: [paths.thread(itemId)])
        }
    }

    private func writeTranscript(_ item: Item, _ msgs: [ThreadMessage]) {
        try? VaultStore.write(ThreadTranscript.render(topic: item.text, messages: msgs), to: paths.thread(item.id))
    }

    /// Re-asks Claude for a stale edit against the current text, replacing it.
    public func regenerate(_ id: String) async {
        guard let item = item(id) else { return }
        let key = "regen.\(id)"
        guard !busy.contains(key) else { return }
        busy.insert(key)
        defer { busy.remove(key) }
        let ctx = context()
        do {
            let (_, response) = try await runner.run(
                ItemsResponse.self,
                prompt: Prompts.regenerate(stale: item, ctx: ctx),
                system: Prompts.system(ctx), schema: Prompts.itemsSchema)
            let new = makeItems(response.items.filter { $0.kind == .edit }, defaultArtifact: item.artifact, parentId: item.parentId)
            guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
            items.replaceSubrange(idx...idx, with: new)
            save(message: "items: regenerate edit")
            if new.isEmpty { lastError = "Claude thinks that edit is no longer needed." }
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: History

    public func revisions(_ a: Artifact) async -> [Revision] {
        guard let git else { return [] }
        return (try? await git.log(path: store.relativePath(paths.url(a)))) ?? []
    }

    public func content(at rev: Revision, _ a: Artifact) async -> String {
        guard let git else { return "" }
        let file = (try? await git.content(at: rev.hash, path: store.relativePath(paths.url(a)))) ?? ""
        return a == .title ? PostTitle.extract(file) ?? "" : file
    }

    public func restore(_ rev: Revision, _ a: Artifact) async {
        let old = await content(at: rev, a)
        do {
            try writeText(old, to: a)
            revalidateEdits()
            save(message: "\(a.rawValue): restore \(rev.hash.prefix(7))", artifacts: [a])
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: Writing

    /// Saves text typed in the app's editor. Not committed here: typing is batched into the
    /// debounced "edits" commit like changes made in Obsidian.
    public func setText(_ text: String, for a: Artifact) {
        guard text != texts[a, default: ""] else { return }
        do {
            try writeText(text, to: a)
            revalidateEdits()
            autoNameIfReady()
            scheduleSync()
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func writeText(_ text: String, to a: Artifact) throws {
        guard a == .title else {
            try VaultStore.write(text, to: paths.url(a))
            texts[a] = text
            if a == .post { texts[.title] = PostTitle.extract(text) ?? "" }
            return
        }
        // The title is post.md's H1.
        let line = text.split(separator: "\n").first.map(String.init) ?? ""
        let post = self.text(.post)
        let updated = line.trimmingCharacters(in: .whitespaces).isEmpty
            ? PostTitle.remove(from: post) : PostTitle.set(line, in: post)
        if updated != post { try VaultStore.write(updated, to: paths.url(.post)) }
        texts[.post] = updated
        texts[.title] = line
    }

    /// Persists items + meta and commits them together with any touched files.
    private func save(message: String, artifacts: [Artifact] = [], extra: [URL] = []) {
        meta.updatedAt = Date()
        do {
            try VaultStore.writeJSON(items, to: paths.items)
            try VaultStore.writeJSON(meta, to: paths.meta)
        } catch {
            lastError = error.localizedDescription
            return
        }
        guard let git else { return }
        let urls = [paths.items, paths.meta] + artifacts.map(paths.url) + extra
        let rel = urls.map(store.relativePath)
        Task { [weak self] in
            do { try await git.commit(paths: rel, message: message) } catch {
                self?.lastError = "History: \(error.localizedDescription)"
            }
        }
    }

    static func short(_ s: String) -> String {
        let line = s.split(separator: "\n").first.map(String.init) ?? s
        return "\"" + (line.count > 50 ? line.prefix(50) + "…" : line) + "\""
    }
}
