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

    public private(set) var texts: [Artifact: String] = [:] { didSet { followTitle() } }
    public private(set) var notes = ""
    public private(set) var meta: PostMeta
    public private(set) var items: [Item] = []
    /// Loaded thread transcripts, keyed by item id.
    public private(set) var threads: [String: [ThreadMessage]] = [:]
    /// Keys of running Claude calls: "feedback.post", "thread.<id>", "regen.<id>".
    public private(set) var busy: Set<String> = [] {
        didSet {
            for k in busy.subtracting(oldValue) { Log.write("start \(k)") }
            for k in oldValue.subtracting(busy) { Log.write("end \(k)") }
        }
    }
    public var lastError: String? {
        didSet { if let lastError, lastError != oldValue { Log.write("error shown: \(lastError)") } }
    }
    /// Called when a run produced new items for an artifact.
    @ObservationIgnored public var onNewItems: ((Artifact) -> Void)?
    /// Name the post automatically once it has enough content (the app turns this on).
    @ObservationIgnored public var autoNames = false
    @ObservationIgnored private var autoNameTried = false
    /// The title the name last followed (nil until loaded). A new title renames the post after a pause.
    @ObservationIgnored private var followedTitle: String?
    @ObservationIgnored private var titleRename: Task<Void, Never>?
    @ObservationIgnored public var titleRenameDelay: Duration = .seconds(2)
    /// Check consistency automatically after idle typing and applied changes (the app turns this on).
    @ObservationIgnored public var autoSync = false
    @ObservationIgnored public var syncIdleDelay: Duration = .seconds(10)
    /// Effort for narrow, mechanical calls (sync, seam, polish, simplify, fixes, worth, regenerate): they
    /// don't need deep thinking and were the slowest. Judgment calls (feedback, ideas, titles, readiness,
    /// discussions) keep the default.
    @ObservationIgnored public var routineEffort: String? = "low"
    @ObservationIgnored private var syncTimer: Task<Void, Never>?
    @ObservationIgnored private var syncAgain = false
    /// voice.md has real content (the voice check needs it).
    public private(set) var voiceDescribed = false
    /// The persona's target length, if its context files set one.
    public private(set) var lengthRange: LengthRange?

    public init(paths: PostPaths, store: VaultStore, git: GitHistory?, runner: ClaudeRunner) {
        self.paths = paths
        self.store = store
        self.git = git
        self.runner = runner
        self.meta = VaultStore.readJSON(PostMeta.self, from: paths.meta) ?? PostMeta()
        reload()
        followedTitle = currentTitleName
        if meta.syncBaseline == nil {
            // Start tracking from what's there now; written with the next save.
            meta.syncBaseline = Readiness.basis(Sync.artifacts, texts)
            try? VaultStore.writeJSON(meta, to: paths.meta)
        }
    }

    // MARK: Loading

    /// Re-reads everything from disk (cheap; called on any file change in the folder).
    public func reload() {
        for a in Artifact.allCases where a != .title {
            let t = VaultStore.read(paths.url(a))
            if texts[a] != t {
                Log.write("reload \(a.rawValue) from disk (\(texts[a]?.count ?? 0) → \(t.count) chars)")
                texts[a] = t
            }
        }
        // Keep what's being typed in the Title tab (e.g. a trailing space) unless the H1 really changed.
        let h1 = PostTitle.extract(texts[.post, default: ""]) ?? ""
        if h1 != texts[.title, default: ""].trimmingCharacters(in: .whitespaces) { texts[.title] = h1 }
        let n = VaultStore.read(paths.notes)
        if n != notes { notes = n }
        if let m = VaultStore.readJSON(PostMeta.self, from: paths.meta), m != meta { meta = m }
        if let loaded = VaultStore.readJSON([Item].self, from: paths.items), loaded != items { items = loaded }
        refreshContext()
        for id in threads.keys {
            let parsed = ThreadTranscript.parse(VaultStore.read(paths.thread(id)))
            if parsed.count >= threads[id, default: []].count, parsed != threads[id] { threads[id] = parsed }
        }
        revalidateEdits()
        autoNameIfReady()
    }

    /// Re-reads what readiness needs from the persona's voice and audience files.
    public func refreshContext() {
        let voice = store.voiceText()
        let described = !voice.isEmpty
        if described != voiceDescribed { voiceDescribed = described }
        let range = LengthRange.parse(voice) ?? LengthRange.parse(store.audienceText())
        if range != lengthRange { lengthRange = range }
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

    public func flaggedCount(_ a: Artifact) -> Int { topLevelItems(a).filter { $0.isActive && $0.isFlagged }.count }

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
                // Other options for the same passage, or other fixes for the same feedback, are now moot.
                if let pid = item.parentId {
                    for i in items.indices where items[i].id != item.id && items[i].parentId == pid
                        && items[i].kind == .edit && items[i].isActive
                        && (item.source == .fix ? items[i].source == .fix
                            : items[i].artifact == item.artifact && items[i].before == item.before) {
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
        if item.source == .sync {
            // The author took the proposal: that part is in sync again, no new check for it.
            for a in touched { setBaseline(a) }
        }
        save(message: message, artifacts: touched)
        if !touched.isEmpty && item.source != .sync { Task { await checkSync() } }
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

    /// Removes every unresolved item on an artifact, with its thread and the options proposed in it.
    /// Resolved items stay, so Claude still knows what was rejected or done. History keeps the rest.
    /// `keepFlagged`: leave the items the author marked must-fix.
    public func clearItems(_ a: Artifact, keepFlagged: Bool = false) {
        let cleared = Set(topLevelItems(a).filter { $0.isActive && !(keepFlagged && $0.isFlagged) }.map(\.id))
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

    /// Marks or unmarks an item as must-fix before the post is done. Only the author ranks items.
    public func toggleFlag(_ id: String) {
        update(id, message: "items: flag") { $0.flagged = $0.isFlagged ? nil : true }
    }

    private func update(_ id: String, message: String, _ change: (inout Item) -> Void) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[idx])
        save(message: message)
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

    /// When the title changes (Title tab, the Body's H1, an accepted title, Obsidian), the post's name
    /// and folder follow, once the author pauses.
    private func followTitle() {
        let title = currentTitleName
        guard let followed = followedTitle else { followedTitle = title; return }
        guard autoNames, title != followed else { return }
        followedTitle = title
        titleRename?.cancel()
        guard !title.isEmpty else { return }
        let delay = titleRenameDelay
        titleRename = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            Log.write("title changed: renaming post")
            self.rename(to: title)
        }
    }

    private var currentTitleName: String { PostName.clean(PostTitle.extract(texts[.post, default: ""]) ?? "") }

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
                schema: Prompts.itemsSchema,
                webSearch: action.usesWeb,
                effort: action.isRoutine ? routineEffort : nil)
            let proposed = response.items.filter(action.allows)
            let new = makeItems(proposed, defaultArtifact: artifact, parentId: nil, source: ItemSource(action))
            items.append(contentsOf: new)
            save(message: "items: \(action.rawValue) on \(artifact.rawValue) (\(new.count))")
            if new.isEmpty { lastError = "Claude had nothing to add." } else { onNewItems?(artifact) }
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Turns Claude's proposals into items, dropping malformed edits and flagging ones that don't apply.
    func makeItems(_ proposed: [ProposedItem], defaultArtifact: Artifact, parentId: String?, source: ItemSource) -> [Item] {
        // In a thread, whatever the author can accept is an explicit diff.
        let proposed = parentId == nil ? proposed : proposed.compactMap { asEdit($0, defaultArtifact: defaultArtifact) }
        return proposed.compactMap { p in
            let artifact = p.kind == .title ? .title : (p.artifact ?? defaultArtifact)
            var item = Item(artifact: artifact, kind: p.kind, text: p.text.trimmingCharacters(in: .whitespacesAndNewlines),
                            anchor: p.anchor?.isEmpty == true ? nil : p.anchor, parentId: parentId)
            item.source = source
            if p.kind == .title {
                item.text = PostTitle.clean(item.text)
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
            if p.kind == .feedback, let tag = p.tag {
                item.tag = tag
                if tag == .scope {
                    // The passage must be cut cleanly from the body; it's also what gets highlighted.
                    let passage = p.passage?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    if !passage.isEmpty, DiffEngine.canApply(before: passage, to: text(.post)) {
                        item.passage = passage
                        item.anchor = passage
                    }
                }
            }
            if let a = item.anchor, !text(artifact).contains(a) { item.anchor = nil }
            let sources = (p.sources ?? []).filter { $0.url.hasPrefix("http") }
            item.sources = sources.isEmpty ? nil : sources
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
            ? PostTitle.clean(p.text.trimmingCharacters(in: .whitespacesAndNewlines))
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
                system: Prompts.system(ctx), schema: Prompts.itemsSchema, effort: routineEffort)
            // Edits only on the parts that didn't change (never filling empty ones); feedback anywhere synced.
            let proposed = response.items.filter { p in
                let a = p.artifact ?? .post
                switch p.kind {
                case .edit: return targets.contains(a) && !(p.before ?? "").isEmpty
                case .feedback: return Sync.artifacts.contains(a)
                default: return false
                }
            }
            let new = makeItems(proposed, defaultArtifact: .post, parentId: nil, source: .sync)
            items.append(contentsOf: new)
            save(message: "sync: \(changed.map(\.rawValue).joined(separator: ", ")) changed (\(new.count) proposals)")
            for a in Set(new.map(\.artifact)) { onNewItems?(a) }
        } catch {
            // Try again next time.
            for c in changes { meta.syncBaseline?[c.artifact.rawValue] = c.before }
            lastError = error.localizedDescription
        }
    }

    // MARK: Readiness

    /// The checks, and whether the editor's verdict is current. Judging a verdict current diffs the body
    /// (~10 ms on a long post), and views ask on every autosave, so it's cached until the inputs change.
    @ObservationIgnored private var readinessCache: (key: Int, results: [CheckResult], editorCurrent: Bool)?

    private func cachedReadiness() -> (results: [CheckResult], editorCurrent: Bool) {
        var h = Hasher()
        h.combine(texts[.core]); h.combine(texts[.post]); h.combine(meta.pinnedCore); h.combine(meta.verdicts)
        h.combine(items); h.combine(voiceDescribed); h.combine(lengthRange)
        let key = h.finalize()
        if let c = readinessCache, c.key == key { return (c.results, c.editorCurrent) }
        let results = Readiness.evaluate(ReadinessInput(texts: texts, meta: meta, items: items,
                                                        voiceDescribed: voiceDescribed, length: lengthRange))
        let editorCurrent = meta.verdicts?[Self.editorKey].map { Readiness.isCurrent($0, texts) } ?? false
        readinessCache = (key, results, editorCurrent)
        return (results, editorCurrent)
    }

    public var readiness: [CheckResult] { cachedReadiness().results }

    public var isCorePinned: Bool { Readiness.isCorePinned(meta, core: text(.core)) }

    /// Claude's last overall verdict ("ship" passes), if the post hasn't changed much since.
    public var editorVerdict: Verdict? {
        cachedReadiness().editorCurrent ? meta.verdicts?[Self.editorKey] : nil
    }
    static let editorKey = "editor"

    /// The author says the core says what they mean. Checks whether it's worth sharing, unless the
    /// current text was already judged.
    public func pinCore() {
        guard !isEmpty(.core) else { return }
        meta.pinnedCore = Sync.comparable(.core, text(.core))
        save(message: "core: pin")
        if !worthJudged { Task { await checkWorth() } }
    }

    /// Claude has judged the current core message.
    private var worthJudged: Bool {
        meta.verdicts?[ReadinessCheck.worthSharing.rawValue].map { Readiness.isCurrent($0, texts) } == true
    }

    public func unpinCore() {
        meta.pinnedCore = nil
        save(message: "core: unpin")
    }

    /// The author disagrees with a failing verdict.
    public func override(_ check: ReadinessCheck) {
        guard meta.verdicts?[check.rawValue] != nil else { return }
        meta.verdicts?[check.rawValue]?.overridden = true
        save(message: "readiness: override \(check.rawValue)")
    }

    private func setVerdict(_ key: String, _ v: Verdict) {
        meta.verdicts = meta.verdicts ?? [:]
        meta.verdicts?[key] = v
    }

    /// Asks Claude whether the pinned core message is worth a post.
    public func checkWorth() async {
        guard isCorePinned, !busy.contains("worth") else { return }
        busy.insert("worth")
        defer { busy.remove("worth") }
        let ctx = context()
        do {
            let (_, r) = try await runner.run(WorthResponse.self, prompt: Prompts.worthPrompt(ctx),
                                              system: Prompts.system(ctx), schema: Prompts.worthSchema,
                                              effort: routineEffort)
            let questions = (r.questions ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            setVerdict(ReadinessCheck.worthSharing.rawValue,
                       Verdict(pass: r.pass, reason: r.reason, questions: r.pass ? nil : Array(questions.prefix(3)),
                               basis: Readiness.basis([.core], texts)))
            save(message: "readiness: worth sharing \(r.pass ? "yes" : "not yet")")
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// "Is it ready?": Claude's editor verdict, plus the delivers and voice checks, and at most a few
    /// blockers as ordinary feedback (the author decides whether to flag them).
    public func checkReadiness() async {
        guard !busy.contains("ready") else { return }
        busy.insert("ready")
        defer { busy.remove("ready") }
        lastError = nil
        if isCorePinned && !worthJudged { await checkWorth() }
        let ctx = context()
        do {
            let (_, r) = try await runner.run(ReadyResponse.self,
                                              prompt: Prompts.readyPrompt(ctx, checkVoice: voiceDescribed),
                                              system: Prompts.system(ctx), schema: Prompts.readySchema)
            let basis = Readiness.basis([.core, .post], texts)
            setVerdict(ReadinessCheck.delivers.rawValue, Verdict(pass: r.delivers.pass, reason: r.delivers.reason, basis: basis))
            if voiceDescribed {
                setVerdict(ReadinessCheck.voice.rawValue,
                           Verdict(pass: r.voice.pass, reason: r.voice.reason, basis: Readiness.basis([.post], texts)))
            }
            setVerdict(Self.editorKey, Verdict(pass: r.verdict == "ship", reason: r.summary, basis: basis))
            let proposed = r.items.filter { $0.kind == .feedback && ($0.tag != .voice || voiceDescribed) }
            let new = makeItems(proposed, defaultArtifact: .post, parentId: nil, source: .ready)
            items.append(contentsOf: new)
            save(message: "readiness: \(r.verdict) (\(new.count) items)")
            for a in Set(new.map(\.artifact)) { onNewItems?(a) }
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: Extract

    /// Moves an out-of-scope passage into a new post of the same persona (word for word) and cuts it
    /// from this body. Returns the new post. Claude may then propose a small edit to smooth the seam.
    @discardableResult
    public func extract(_ id: String) -> PostPaths? {
        guard let idx = items.firstIndex(where: { $0.id == id }), let passage = items[idx].passage else { return nil }
        let body = text(.post)
        guard DiffEngine.canApply(before: passage, to: body), let updated = Self.cut(passage, from: body) else {
            lastError = "The passage changed since this was suggested, so it can't be cut cleanly."
            return nil
        }
        let created: PostPaths
        do {
            created = try store.createPost()
            try VaultStore.write(passage + "\n", to: created.url(.post))
            var m = VaultStore.readJSON(PostMeta.self, from: created.meta) ?? PostMeta()
            m.extractedFrom = paths.name
            try VaultStore.writeJSON(m, to: created.meta)
            let link = String(store.relativePath(paths.url(.post)).dropLast(3))  // Obsidian links drop ".md"
            try VaultStore.write("Extracted from [[\(link)|\(displayTitle)]]\n", to: created.notes)
            try writeText(updated, to: .post)
        } catch {
            lastError = "Couldn't extract: \(error.localizedDescription)"
            return nil
        }
        items[idx].status = .done
        items[idx].resolvedAt = Date()
        revalidateEdits()
        let newFiles = [created.url(.post), created.meta, created.items, created.notes]
        save(message: "post: extract \(Self.short(passage)) into \(created.name)", artifacts: [.post], extra: newFiles)
        Task { await smoothSeam(after: passage) }
        return created
    }

    /// Removes `passage` (which occurs once) and tidies the whitespace where it was.
    nonisolated static func cut(_ passage: String, from body: String) -> String? {
        guard let r = body.range(of: passage) else { return nil }
        var left = String(body[..<r.lowerBound])
        var right = String(body[r.upperBound...])
        while let c = left.last, c == " " || c == "\t" { left.removeLast() }
        while let c = right.first, c == " " || c == "\t" { right.removeFirst() }
        var newlines = 0
        while left.last == "\n" { left.removeLast(); newlines += 1 }
        while right.first == "\n" { right.removeFirst(); newlines += 1 }
        if left.isEmpty { return right }
        if right.isEmpty { return left + "\n" }
        let joint = newlines == 0 ? " " : (newlines == 1 ? "\n" : "\n\n")
        return left + joint + right
    }

    private func smoothSeam(after removed: String) async {
        busy.insert("seam")
        defer { busy.remove("seam") }
        let ctx = context()
        guard let (_, r) = try? await runner.run(ItemsResponse.self,
                                                 prompt: Prompts.seamPrompt(post: text(.post), removed: removed, ctx),
                                                 system: Prompts.system(ctx), schema: Prompts.itemsSchema,
                                                 effort: routineEffort) else { return }
        let edits = r.items.filter { $0.kind == .edit && ($0.artifact ?? .post) == .post && !($0.before ?? "").isEmpty }
        let new = makeItems(Array(edits.prefix(1)), defaultArtifact: .post, parentId: nil, source: .seam).filter { $0.status == .open }
        guard !new.isEmpty else { return }
        items.append(contentsOf: new)
        save(message: "post: smooth the seam after extracting")
        onNewItems?(.post)
    }

    // MARK: Fixes

    nonisolated public static let fixCount = 3

    /// Asks Claude for alternative edits that resolve a feedback item. They're listed under it; applying
    /// one dismisses the others and resolves the feedback. Asking again replaces the ones still open.
    public func suggestFixes(_ id: String) async {
        guard let item = item(id), item.canSuggestFixes else { return }
        let key = "fix.\(id)"
        guard !busy.contains(key) else { return }
        busy.insert(key)
        defer { busy.remove(key) }
        lastError = nil
        // Earlier fixes still open count as rejected, so Claude offers different ones.
        for i in items.indices where items[i].parentId == id && items[i].source == .fix && items[i].isActive {
            items[i].status = .rejected
            items[i].rejectReason = "asked for other options"
            items[i].resolvedAt = Date()
        }
        let ctx = context()
        do {
            let (_, r) = try await runner.run(ItemsResponse.self, prompt: Prompts.fixesPrompt(item, ctx),
                                              system: Prompts.system(ctx), schema: Prompts.itemsSchema,
                                              effort: routineEffort)
            let edits = r.items.filter { $0.kind == .edit }
            let new = makeItems(edits, defaultArtifact: item.artifact, parentId: id, source: .fix)
                .filter { $0.status == .open }.prefix(Self.fixCount)
            items.append(contentsOf: new)
            save(message: "\(item.artifact.rawValue): fixes for \(Self.short(item.text)) (\(new.count))")
            if new.isEmpty { lastError = "Claude couldn't turn that into a concrete edit. Try discussing it." }
        } catch {
            lastError = error.localizedDescription
            save(message: "items: fixes failed")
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
            let new = makeItems(result.value.items, defaultArtifact: item.artifact, parentId: itemId, source: .thread)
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
                system: Prompts.system(ctx), schema: Prompts.itemsSchema, effort: routineEffort)
            let new = makeItems(response.items.filter { $0.kind == .edit }, defaultArtifact: item.artifact,
                                parentId: item.parentId, source: item.source ?? .thread)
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
        Log.write("typed in \(a.rawValue) (\(text.count) chars)")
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
        Log.write("doc: \(message)")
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
