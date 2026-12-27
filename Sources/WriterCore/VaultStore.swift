import Foundation

/// File layout of one post folder.
public struct PostPaths: Sendable, Hashable {
    public let folder: URL

    public init(folder: URL) { self.folder = folder.resolvingSymlinksInPath().standardizedFileURL }

    public func url(_ artifact: Artifact) -> URL { folder.appendingPathComponent(artifact.fileName) }
    public var notes: URL { folder.appendingPathComponent("notes.md") }
    public var meta: URL { folder.appendingPathComponent("meta.json") }
    public var items: URL { folder.appendingPathComponent("items.json") }
    public var threads: URL { folder.appendingPathComponent("threads", isDirectory: true) }
    public func thread(_ itemId: String) -> URL { threads.appendingPathComponent("\(itemId).md") }
    public var name: String { folder.lastPathComponent }
}

public struct PostSummary: Identifiable, Hashable, Sendable {
    public var folder: URL
    /// The post's name (see `PostName.resolve`); nil when untitled.
    public var title: String?
    public var created: Date
    public var modified: Date
    public var id: URL { folder }
    public var displayTitle: String { title ?? PostName.dateLabel(created) }
}

/// Vault-level file operations. Everything is plain files so Obsidian can read and sync them.
///
/// Layout: `<vault>/<writingFolder>/<persona>/` holds one persona's `_context/` (voice, audience) and
/// its posts. With an empty persona, posts and context sit directly in the writing folder (pre-persona).
public struct VaultStore: Sendable {
    public let root: URL
    public let writingFolder: String
    public let persona: String

    public init(root: URL, writingFolder: String = "Writing", persona: String = "") {
        self.root = root.resolvingSymlinksInPath().standardizedFileURL
        self.writingFolder = writingFolder
        self.persona = persona
    }

    public var writingURL: URL { root.appendingPathComponent(writingFolder, isDirectory: true) }
    /// The current persona's folder: its posts and `_context/`.
    public var postsURL: URL {
        persona.isEmpty ? writingURL : writingURL.appendingPathComponent(persona, isDirectory: true)
    }

    public func with(persona: String) -> VaultStore {
        VaultStore(root: root, writingFolder: writingFolder, persona: persona)
    }

    // MARK: Personas

    /// Persona folders in the writing folder, by name.
    public func listPersonas() -> [String] {
        let fm = FileManager.default
        let folders = (try? fm.contentsOfDirectory(at: writingURL, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        return folders
            .filter { url in
                let name = url.lastPathComponent
                return !name.hasPrefix("_") && !name.hasPrefix(".") && !isPostFolder(url)
                    && (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            }
            .map(\.lastPathComponent)
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Cleans a persona name into a folder name (nil if nothing usable is left).
    public static func personaFolderName(_ raw: String) -> String? {
        let name = raw.components(separatedBy: CharacterSet(charactersIn: "/\\:\n\r\t")).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
            .trimmingCharacters(in: CharacterSet(charactersIn: "._"))
        return name.isEmpty ? nil : name
    }

    /// Creates `<writingFolder>/<name>/` with default voice and audience files.
    public func createPersona(_ raw: String) throws -> String {
        guard let name = Self.personaFolderName(raw) else { throw PersonaError.invalidName }
        let store = with(persona: name)
        guard !FileManager.default.fileExists(atPath: store.postsURL.path) else { throw PersonaError.exists(name) }
        try FileManager.default.createDirectory(at: store.postsURL, withIntermediateDirectories: true)
        store.ensureContextFiles()
        return name
    }

    /// Moves posts and context that sit directly in the writing folder (the pre-persona layout) into
    /// `<writingFolder>/<name>/`. Returns the vault-relative paths it moved, old and new, for committing.
    public func migrateToPersona(named name: String) throws -> [String] {
        let fm = FileManager.default
        let entries = (try? fm.contentsOfDirectory(at: writingURL, includingPropertiesForKeys: nil)) ?? []
        let movable = entries.filter { url in
            url.lastPathComponent == "_context" || isPostFolder(url)
        }
        guard !movable.isEmpty else { return [] }
        let target = with(persona: name).postsURL
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        var moved: [String] = []
        for url in movable {
            let dest = target.appendingPathComponent(url.lastPathComponent)
            guard !fm.fileExists(atPath: dest.path) else { continue }
            try fm.moveItem(at: url, to: dest)
            moved += [relativePath(url), relativePath(dest)]
        }
        return moved
    }

    // MARK: Posts

    public static func slugify(_ s: String) -> String {
        let lowered = s.lowercased().folding(options: .diacriticInsensitive, locale: .current)
        var out = ""
        var lastDash = false
        for ch in lowered {
            if ch.isLetter || ch.isNumber {
                out.append(ch)
                lastDash = false
            } else if !lastDash, !out.isEmpty {
                out.append("-")
                lastDash = true
            }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return String(out.prefix(60))
    }

    /// Creates `Writing/yyyy-MM-dd-slug/` (or `yyyy-MM-dd-HHmm/` when there's no name yet)
    /// with an empty post.md, meta.json and items.json.
    public func createPost(name: String = "", date: Date = Date()) throws -> PostPaths {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        let slug = Self.slugify(name)
        df.dateFormat = slug.isEmpty ? "yyyy-MM-dd-HHmm" : "yyyy-MM-dd"
        let base = df.string(from: date) + (slug.isEmpty ? "" : "-\(slug)")
        let fm = FileManager.default
        try fm.createDirectory(at: postsURL, withIntermediateDirectories: true)
        var folder = postsURL.appendingPathComponent(base, isDirectory: true)
        var n = 2
        while fm.fileExists(atPath: folder.path) {
            folder = postsURL.appendingPathComponent("\(base)-\(n)", isDirectory: true)
            n += 1
        }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let paths = PostPaths(folder: folder)
        try Self.write("", to: paths.url(.post))
        try Self.writeJSON(PostMeta(createdAt: date, updatedAt: date), to: paths.meta)
        try Self.writeJSON([Item](), to: paths.items)
        return paths
    }

    /// All posts of the current persona, most recently edited first.
    public func listPosts() -> [PostSummary] {
        let fm = FileManager.default
        let folders = (try? fm.contentsOfDirectory(at: postsURL, includingPropertiesForKeys: nil)) ?? []
        return folders
            .filter { !$0.lastPathComponent.hasPrefix("_") && !$0.lastPathComponent.hasPrefix(".") && isPostFolder($0) }
            .map { folder in
                let paths = PostPaths(folder: folder)
                // Latest change across the artifacts (any of them may be the one being worked on).
                let modified = Artifact.allCases.compactMap {
                    (try? paths.url($0).resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                }.max() ?? .distantPast
                let meta = Self.readJSON(PostMeta.self, from: paths.meta)
                let title = PostName.resolve(meta: meta, post: Self.read(paths.url(.post)), folder: paths.name)
                return PostSummary(folder: paths.folder, title: title, created: meta?.createdAt ?? modified, modified: modified)
            }
            .sorted { $0.modified > $1.modified }
    }

    public func isPostFolder(_ url: URL) -> Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: url.appendingPathComponent("post.md").path)
            || fm.fileExists(atPath: url.appendingPathComponent("meta.json").path)
    }

    // MARK: Author context

    /// The persona's context Claude gets on every call. Edited in Obsidian.
    public var contextURL: URL { postsURL.appendingPathComponent("_context", isDirectory: true) }
    public var voiceURL: URL { contextURL.appendingPathComponent("voice.md") }
    public var audienceURL: URL { contextURL.appendingPathComponent("audience.md") }

    static let voiceTemplate = """
    # My voice

    <!-- Chisel sends this file to Claude with every request (feedback, ideas, titles, polish…).
    Fill in whatever helps; delete these hints. Text inside HTML comments like this is ignored. -->

    ## Who I am
    <!-- Background, what you do, what you know well, why you write. -->

    ## Voice & tone
    <!-- e.g. plain, direct, a bit dry; short sentences; first person; no hype. -->

    ## What I care about
    <!-- Values and recurring themes. What a piece of mine should leave the reader with. -->

    ## Do / don't
    <!-- e.g. Do use concrete examples. Don't moralize, don't use corporate jargon, never "delve". -->

    ## Writing I like
    <!-- Authors, posts, or a paragraph of your own that sounds like you. -->

    """

    static let audienceTemplate = """
    # My audience

    <!-- Who you write for. Chisel sends this to Claude with every request.
    Text inside HTML comments like this is ignored. -->

    Curious, smart non-specialists who read blogs and Nostr long-form in their spare time.
    They value a clear point, concrete examples, and an honest personal voice. They skim,
    so the opening has to earn their attention. Avoid jargon unless it's explained.

    <!-- Optional: a line like "Length: 800–1500 words" turns on Chisel's length check. -->

    """

    /// Creates voice.md and audience.md from templates if missing.
    public func ensureContextFiles() {
        let fm = FileManager.default
        if !fm.fileExists(atPath: voiceURL.path) { try? Self.write(Self.voiceTemplate, to: voiceURL) }
        if !fm.fileExists(atPath: audienceURL.path) { try? Self.write(Self.audienceTemplate, to: audienceURL) }
    }

    /// The author's voice/values, with template hints (HTML comments) stripped.
    public func voiceText() -> String { Self.stripComments(Self.read(voiceURL)) }
    public func audienceText() -> String { Self.stripComments(Self.read(audienceURL)) }

    /// Removes `<!-- … -->` hints. An untouched template (only headings left) counts as empty.
    static func stripComments(_ s: String) -> String {
        let text = s.replacingOccurrences(of: "<!--[\\s\\S]*?-->", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let onlyHeadings = text.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .allSatisfy { $0.isEmpty || $0.hasPrefix("#") }
        return onlyHeadings ? "" : text
    }

    public enum PersonaError: LocalizedError {
        case invalidName, exists(String)
        public var errorDescription: String? {
            switch self {
            case .invalidName: "Please enter a name for the persona."
            case .exists(let n): "A persona or folder named “\(n)” already exists."
            }
        }
    }

    // MARK: IO helpers

    public static func read(_ url: URL) -> String {
        (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    public static func write(_ string: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(string.utf8).write(to: url, options: .atomic)
    }

    public static func writeJSON<T: Encodable>(_ value: T, to url: URL) throws {
        let data = try JSONCoding.encoder.encode(value)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    public static func readJSON<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONCoding.decoder.decode(type, from: data)
    }

    /// Path relative to the vault root (for git).
    public func relativePath(_ url: URL) -> String {
        let full = url.resolvingSymlinksInPath().standardizedFileURL.path
        let base = root.path.hasSuffix("/") ? root.path : root.path + "/"
        return full.hasPrefix(base) ? String(full.dropFirst(base.count)) : full
    }
}
