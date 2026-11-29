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

/// Vault-level file operations. Everything is plain files so Obsidian can read and sync them.
public struct VaultStore: Sendable {
    public let root: URL
    public let writingFolder: String

    public init(root: URL, writingFolder: String = "Writing") {
        self.root = root.resolvingSymlinksInPath().standardizedFileURL
        self.writingFolder = writingFolder
    }

    public var writingURL: URL { root.appendingPathComponent(writingFolder, isDirectory: true) }
    public var personasURL: URL { writingURL.appendingPathComponent("_personas", isDirectory: true) }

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

    /// Creates `Writing/yyyy-MM-dd-slug/` with an empty post.md, meta.json and items.json.
    public func createPost(name: String, persona: String, date: Date = Date()) throws -> PostPaths {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        df.locale = Locale(identifier: "en_US_POSIX")
        let slug = Self.slugify(name)
        let base = df.string(from: date) + (slug.isEmpty ? "" : "-\(slug)")
        let fm = FileManager.default
        try fm.createDirectory(at: writingURL, withIntermediateDirectories: true)
        var folder = writingURL.appendingPathComponent(base, isDirectory: true)
        var n = 2
        while fm.fileExists(atPath: folder.path) {
            folder = writingURL.appendingPathComponent("\(base)-\(n)", isDirectory: true)
            n += 1
        }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let paths = PostPaths(folder: folder)
        try Self.write("", to: paths.url(.post))
        try Self.writeJSON(PostMeta(persona: persona, createdAt: date, updatedAt: date), to: paths.meta)
        try Self.writeJSON([Item](), to: paths.items)
        return paths
    }

    public func isPostFolder(_ url: URL) -> Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: url.appendingPathComponent("post.md").path)
            || fm.fileExists(atPath: url.appendingPathComponent("meta.json").path)
    }

    // MARK: Personas

    public static let defaultPersonaName = "general"
    static let defaultPersonaText = """
    # General readers

    Curious, smart non-specialists who read blogs and Nostr long-form in their spare time.
    They value a clear point, concrete examples, and an honest personal voice. They skim,
    so the opening has to earn their attention. Avoid jargon unless it's explained.
    """

    /// Persona names (file names without .md), seeding a default if none exist.
    public func listPersonas() -> [String] {
        let fm = FileManager.default
        if !fm.fileExists(atPath: personasURL.path) {
            try? fm.createDirectory(at: personasURL, withIntermediateDirectories: true)
        }
        var names = ((try? fm.contentsOfDirectory(atPath: personasURL.path)) ?? [])
            .filter { $0.hasSuffix(".md") }
            .map { String($0.dropLast(3)) }
            .sorted()
        if names.isEmpty {
            try? Self.write(Self.defaultPersonaText, to: personaURL(Self.defaultPersonaName))
            names = [Self.defaultPersonaName]
        }
        return names
    }

    public func personaURL(_ name: String) -> URL { personasURL.appendingPathComponent("\(name).md") }

    public func personaText(_ name: String) -> String { Self.read(personaURL(name)) }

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
