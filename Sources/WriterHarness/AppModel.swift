import AppKit
import Observation
import SwiftUI
import WriterCore

@MainActor @Observable
final class AppModel {
    // Settings (persisted in UserDefaults)
    var vaultPath: String { didSet { defaults.set(vaultPath, forKey: "vaultPath"); restart() } }
    var writingFolder: String { didSet { defaults.set(writingFolder, forKey: "writingFolder") } }
    /// The current persona (a folder in the writing folder with its own voice, audience and posts).
    private(set) var persona: String { didSet { defaults.set(persona, forKey: "persona") } }
    private(set) var personas: [String] = []
    var claudePath: String { didSet { defaults.set(claudePath, forKey: "claudePath"); doc?.runner = runner } }
    var claudeModel: String { didSet { defaults.set(claudeModel, forKey: "claudeModel"); doc?.runner = runner } }

    // UI state
    var doc: PostDocument?
    var artifact: Artifact = .post {
        // Leaving a tab is a natural point to check the others still fit.
        didSet { if oldValue != artifact, let doc { Task { await doc.checkSync() } } }
    }
    var showItems = false
    var selectedItemId: String?
    /// Bumped to ask the editor to scroll to the selected item's text (again, even if already selected).
    var revealRequest = 0
    /// The edit hovered in the side panel, previewed as a diff in the editor.
    var previewItemId: String?
    /// Text currently selected in the main editor (nil when nothing is selected).
    var editorSelection: String?
    var askGitInit = false
    /// Unsent reply text per thread (item id).
    var drafts: [String: String] = [:]
    var notice: String?
    /// A post the notice offers to open (e.g. one just extracted).
    var noticePost: URL?

    private(set) var git: GitHistory?
    @ObservationIgnored private var watcher: FileWatcher?
    @ObservationIgnored private var externalCommit: Task<Void, Never>?
    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private var started = false

    init() {
        Self.migrateDefaults(from: "local.writer-harness", to: UserDefaults.standard)
        vaultPath = defaults.string(forKey: "vaultPath") ?? ""
        writingFolder = defaults.string(forKey: "writingFolder") ?? "Writing"
        persona = defaults.string(forKey: "persona") ?? ""
        claudePath = defaults.string(forKey: "claudePath") ?? ClaudeRunner.locateClaude()
        claudeModel = defaults.string(forKey: "claudeModel") ?? ""
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.git?.commitAllSync(message: "edits") }
        }
    }

    /// The app used to be called Writer (bundle id local.writer-harness); carry its settings over once.
    private static func migrateDefaults(from oldDomain: String, to defaults: UserDefaults) {
        guard defaults.string(forKey: "vaultPath") == nil,
              let old = UserDefaults.standard.persistentDomain(forName: oldDomain) else { return }
        for (key, value) in old where key == "vaultPath" || key == "writingFolder" || key == "claudePath"
            || key == "claudeModel" || key == "lastPost" || key.hasPrefix("gitDeclined.") {
            defaults.set(value, forKey: key)
        }
    }

    /// The vault's writing folder, before a persona is picked.
    private var baseStore: VaultStore? {
        vaultPath.isEmpty ? nil : VaultStore(root: URL(fileURLWithPath: vaultPath), writingFolder: writingFolder)
    }

    /// The current persona's store: its posts and context. nil until a persona is set up.
    var store: VaultStore? { persona.isEmpty ? nil : baseStore?.with(persona: persona) }

    var hasVault: Bool { !vaultPath.isEmpty }

    private var lastPostKey: String { "lastPost.\(persona)" }

    var runner: ClaudeRunner { ClaudeRunner(claudePath: claudePath, model: claudeModel.isEmpty ? nil : claudeModel) }


    // MARK: Lifecycle

    func start() {
        guard !started, let base = baseStore else { return }
        started = true
        setUpHistory(base)
        watcher = FileWatcher(path: base.root.path) { [weak self] paths in
            MainActor.assumeIsolated { self?.filesChanged(paths) }
        }
        // Snapshot outside edits first, so opening (which may migrate files) gets its own commits.
        Task {
            if let git { _ = try? await git.commit(paths: nil, message: "edits") }
            await preparePersonas(base)
            guard let store else { return }
            store.ensureContextFiles()
            openInitialPost(store)
        }
    }

    /// Moves a pre-persona layout into a persona once, makes sure one exists, and picks the current one.
    private func preparePersonas(_ base: VaultStore) async {
        let name = "Personal"
        if let moved = try? base.migrateToPersona(named: name), !moved.isEmpty {
            if let last = defaults.string(forKey: "lastPost") {
                let url = URL(fileURLWithPath: last)
                defaults.set(base.with(persona: name).postsURL.appendingPathComponent(url.lastPathComponent).path,
                             forKey: "lastPost.\(name)")
            }
            if let git { _ = try? await git.commit(paths: moved, message: "migrate: posts into persona \(name)") }
            notice = "Your posts and voice/audience files moved to \(writingFolder)/\(name)/. Personas are in the Chisel menu."
        }
        var list = base.listPersonas()
        if list.isEmpty, let created = try? base.createPersona(name) { list = [created] }
        personas = list
        if !list.contains(persona) { persona = list.first ?? "" }
    }

    /// Switches to another persona: its posts, voice and audience.
    func switchPersona(_ name: String) {
        guard name != persona, personas.contains(name) else { return }
        discardIfPristine()
        persona = name
        restart()
    }

    func promptNewPersona() {
        guard let base = baseStore else { return }
        let alert = NSAlert()
        alert.messageText = "New Persona"
        alert.informativeText = "A persona has its own voice, audience and posts. It gets a folder in \(writingFolder)/ with default voice.md and audience.md for you to fill in."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = "e.g. Work blog"
        alert.accessoryView = field
        alert.addButton(withTitle: "Create")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            let name = try base.createPersona(field.stringValue)
            personas = base.listPersonas()
            if let git {
                let ctx = base.with(persona: name)
                Task { _ = try? await git.commit(paths: [ctx.voiceURL, ctx.audienceURL].map(ctx.relativePath),
                                                 message: "persona: create \(name)") }
            }
            switchPersona(name)
        } catch {
            notice = error.localizedDescription
        }
    }

    private func openInitialPost(_ store: VaultStore) {
        if let last = defaults.string(forKey: lastPostKey),
           last.hasPrefix(store.postsURL.path + "/"),
           store.isPostFolder(URL(fileURLWithPath: last)) {
            open(URL(fileURLWithPath: last))
        } else if let recent = mostRecentPost(store) {
            open(recent)
        }
    }

    private func restart() {
        watcher?.stop()
        watcher = nil
        doc = nil
        git = nil
        started = false
        start()
    }

    private func mostRecentPost(_ store: VaultStore) -> URL? {
        let fm = FileManager.default
        let urls = (try? fm.contentsOfDirectory(at: store.postsURL, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return urls.filter { store.isPostFolder($0) }
            .max { a, b in
                let da = (try? a.appendingPathComponent("post.md").resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                let db = (try? b.appendingPathComponent("post.md").resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                return da < db
            }
    }

    // MARK: History

    private func setUpHistory(_ store: VaultStore) {
        let g = GitHistory(root: store.root)
        if g.isRepo {
            git = g
            if g.hasObsidianGitPlugin {
                notice = "The obsidian-git plugin is installed. It will double-commit alongside Chisel; consider disabling its auto-commit."
            }
        } else if !defaults.bool(forKey: "gitDeclined.\(store.root.path)") {
            askGitInit = true
        }
    }

    func enableHistory() {
        guard let store else { return }
        let g = GitHistory(root: store.root)
        Task {
            do {
                try await g.initRepo()
                git = g
                doc?.git = g
            } catch {
                notice = "Couldn't create history: \(error.localizedDescription)"
            }
        }
    }

    func declineHistory() {
        guard let store else { return }
        defaults.set(true, forKey: "gitDeclined.\(store.root.path)")
    }

    private func filesChanged(_ paths: [String]) {
        let relevant = paths.filter { !$0.contains("/.git/") && !$0.hasSuffix("/.git") }
        guard !relevant.isEmpty else { return }
        if let doc, relevant.contains(where: { $0.hasPrefix(doc.paths.folder.path) }) {
            doc.reload()
        }
        if let doc, let store, relevant.contains(where: { $0.hasPrefix(store.contextURL.path) }) {
            doc.refreshContext()
        }
        scheduleExternalCommit()
    }

    /// Edits made in Obsidian (or arriving via sync) are committed after a quiet minute.
    private func scheduleExternalCommit() {
        guard let git else { return }
        externalCommit?.cancel()
        externalCommit = Task {
            try? await Task.sleep(for: .seconds(60))
            guard !Task.isCancelled else { return }
            _ = try? await git.commit(paths: nil, message: "edits")
        }
    }

    // MARK: Posts

    func open(_ folder: URL) {
        guard let store else { return }
        guard store.isPostFolder(folder) else {
            notice = "That folder doesn't look like a post (no post.md)."
            return
        }
        if let doc, doc.paths.folder == PostPaths(folder: folder).folder { return }
        noticePost = nil
        discardIfPristine()
        let d = PostDocument(paths: PostPaths(folder: folder), store: store, git: git, runner: runner)
        d.onNewItems = { [weak self] a in
            guard let self else { return }
            if self.artifact == a { self.showItems = true }
        }
        d.autoNames = true
        d.autoSync = true
        doc = d
        d.autoNameIfReady()
        artifact = .post
        selectedItemId = nil
        drafts = [:]
        defaults.set(folder.path, forKey: lastPostKey)
    }

    /// Creates an empty post and opens its Post tab ready for typing. Uses the current post's audience.
    /// Not committed until something is written, so abandoned posts leave no trace.
    func newPost() {
        guard let store else { return }
        if let doc, doc.isPristine { artifact = .post; return }  // already on a blank one
        do {
            let paths = try store.createPost()
            open(paths.folder)
        } catch {
            notice = "Couldn't create post: \(error.localizedDescription)"
        }
    }

    /// Renames the open post (and its folder).
    func renamePost(_ name: String) {
        doc?.rename(to: name)
        postMoved()
    }

    /// The open post's folder was renamed (by the author or automatically).
    func postMoved() {
        if let doc { defaults.set(doc.paths.folder.path, forKey: lastPostKey) }
    }

    /// Deletes the open post if nothing was ever written or asked in it.
    private func discardIfPristine() {
        guard let doc, doc.isPristine else { return }
        try? FileManager.default.removeItem(at: doc.paths.folder)
        self.doc = nil
    }


    func showOpenPanel() {
        guard let store else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = store.postsURL
        panel.prompt = "Open Post"
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }

    func chooseVault() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Use as Vault"
        panel.message = "Choose your Obsidian vault folder"
        if panel.runModal() == .OK, let url = panel.url { vaultPath = url.path }
    }

    // MARK: Actions

    func run(_ action: AIAction) {
        guard let doc, action.applies(to: artifact) else { return }
        let a = artifact
        let selection = action == .simplify ? editorSelection : nil
        showItems = true  // results land in the side panel; open it right away
        Task { await doc.run(action, on: a, selection: selection) }
    }

    /// "Is it ready?": Claude's editor verdict on the whole post.
    func checkReadiness() {
        guard let doc else { return }
        Task { await doc.checkReadiness() }
    }

    /// Moves an out-of-scope passage into a new post and offers to open it.
    func extract(_ itemId: String) {
        guard let doc, let created = doc.extract(itemId) else { return }
        notice = "Moved the passage into a new post."
        noticePost = created.folder
    }

    func flagSelected() {
        guard let id = selectedItemId, let item = doc?.item(id), item.isActive else { return }
        doc?.toggleFlag(id)
    }

    func select(_ itemId: String?) {
        selectedItemId = itemId
        if itemId != nil { showItems = true }
    }

    /// Selects an item from the side panel and brings its text into view, switching tabs if needed.
    func reveal(_ itemId: String) {
        if let item = doc?.item(itemId), item.artifact != artifact { artifact = item.artifact }
        select(itemId)
        revealRequest += 1
    }

    func openInObsidian(_ a: Artifact? = nil) {
        guard let doc else { return }
        let url = doc.paths.url(a ?? artifact)
        if !FileManager.default.fileExists(atPath: url.path) { try? VaultStore.write("", to: url) }
        openInObsidian(url)
    }

    func openInObsidian(_ url: URL) {
        var c = URLComponents()
        c.scheme = "obsidian"
        c.host = "open"
        c.queryItems = [URLQueryItem(name: "path", value: url.path)]
        if let u = c.url { NSWorkspace.shared.open(u) }
    }
}
