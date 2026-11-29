import Foundation
import Observation

/// One open post: its artifacts, items and threads, plus every action you can take on them.
@MainActor @Observable
public final class PostDocument {
    public let paths: PostPaths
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

    public init(paths: PostPaths, store: VaultStore, git: GitHistory?, runner: ClaudeRunner) {
        self.paths = paths
        self.store = store
        self.git = git
        self.runner = runner
        self.meta = VaultStore.readJSON(PostMeta.self, from: paths.meta)
            ?? PostMeta(persona: store.listPersonas().first ?? VaultStore.defaultPersonaName)
        reload()
    }

    // MARK: Loading

    /// Re-reads everything from disk (cheap; called on any file change in the folder).
    public func reload() {
        for a in Artifact.allCases {
            let t = VaultStore.read(paths.url(a))
            if texts[a] != t { texts[a] = t }
        }
        let n = VaultStore.read(paths.notes)
        if n != notes { notes = n }
        if let m = VaultStore.readJSON(PostMeta.self, from: paths.meta), m != meta { meta = m }
        if let loaded = VaultStore.readJSON([Item].self, from: paths.items), loaded != items { items = loaded }
        for id in threads.keys {
            let parsed = ThreadTranscript.parse(VaultStore.read(paths.thread(id)))
            if parsed.count >= threads[id, default: []].count, parsed != threads[id] { threads[id] = parsed }
        }
        revalidateEdits()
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

    public var displayTitle: String {
        let t = texts[.title, default: ""].trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? paths.name : String(t.split(separator: "\n").first ?? "")
    }

    public func text(_ a: Artifact) -> String { texts[a, default: ""] }

    public func isEmpty(_ a: Artifact) -> Bool {
        texts[a, default: ""].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public func item(_ id: String) -> Item? { items.first { $0.id == id } }

    public func topLevelItems(_ a: Artifact) -> [Item] {
        items.filter { $0.artifact == a && $0.parentId == nil }
    }

    public func children(of id: String) -> [Item] { items.filter { $0.parentId == id } }

    public func activeCount(_ a: Artifact) -> Int { topLevelItems(a).filter(\.isActive).count }

    /// Open edits and anchored open/todo feedback for an artifact — what the text view decorates.
    public func decorations(_ a: Artifact) -> [Item] {
        items.filter { $0.artifact == a && ($0.status == .open || $0.status == .todo) &&
            ($0.kind == .edit || $0.anchor?.isEmpty == false) }
    }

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
        case .feedback:
            item.status = .todo
            message = "\(item.artifact.rawValue): todo \(Self.short(item.text))"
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
            } catch {
                item.status = .stale
                items[idx] = item
                lastError = "That edit no longer matches the text. Regenerate it?"
                save(message: "items: stale edit")
                return
            }
            // An accepted change resolves the feedback it was discussed under.
            if let pid = item.parentId, let pidx = items.firstIndex(where: { $0.id == pid }),
               items[pidx].status == .todo || items[pidx].status == .open {
                items[pidx].status = .done
                items[pidx].resolvedAt = Date()
            }
        }
        item.resolvedAt = item.status == .done ? Date() : nil
        items[idx] = item
        save(message: message, artifacts: touched)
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

    private func update(_ id: String, message: String, _ change: (inout Item) -> Void) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[idx])
        save(message: message)
    }

    // MARK: Meta

    public func setPersona(_ name: String) {
        meta.persona = name
        save(message: "meta: persona \(name)")
    }

    public func setStage(_ stage: Stage) {
        meta.stage = stage
        save(message: "meta: stage \(stage.rawValue)")
    }

    // MARK: Claude

    public func context() -> PostContext {
        PostContext(texts: texts, notes: notes, personaName: meta.persona,
                    personaText: store.personaText(meta.persona), items: items)
    }

    public func run(_ action: AIAction, on artifact: Artifact) async {
        let key = "\(action.rawValue).\(artifact.rawValue)"
        guard !busy.contains(key) else { return }
        busy.insert(key)
        defer { busy.remove(key) }
        lastError = nil
        let ctx = context()
        do {
            let (_, response) = try await runner.run(
                ItemsResponse.self,
                prompt: Prompts.actionPrompt(action, artifact, ctx),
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
        proposed.compactMap { p in
            let artifact = p.artifact ?? defaultArtifact
            var item = Item(artifact: artifact, kind: p.kind, text: p.text.trimmingCharacters(in: .whitespacesAndNewlines),
                            anchor: p.anchor?.isEmpty == true ? nil : p.anchor, parentId: parentId)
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

    // MARK: Threads

    public func messages(for itemId: String) -> [ThreadMessage] { threads[itemId] ?? [] }

    /// Loads a transcript from disk (call from onAppear, not during view evaluation).
    public func loadThread(_ itemId: String) {
        guard threads[itemId] == nil else { return }
        threads[itemId] = ThreadTranscript.parse(VaultStore.read(paths.thread(itemId)))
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
        return (try? await git.content(at: rev.hash, path: store.relativePath(paths.url(a)))) ?? ""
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

    private func writeText(_ text: String, to a: Artifact) throws {
        try VaultStore.write(text, to: paths.url(a))
        texts[a] = text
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
