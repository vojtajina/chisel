import Foundation

public struct GitError: Error, LocalizedError, Sendable {
    public var message: String
    public var errorDescription: String? { message }
}

/// Local git history of the whole vault. An actor so commits never interleave.
///
/// Obsidian Sync does not sync dot-folders, so `.git/` stays on this Mac.
public actor GitHistory {
    public nonisolated let root: URL
    public nonisolated let gitPath: String
    private var identityArgs: [String]?

    public init(root: URL, gitPath: String = "/usr/bin/git") {
        self.root = root.resolvingSymlinksInPath()
        self.gitPath = gitPath
    }

    public nonisolated var isRepo: Bool {
        FileManager.default.fileExists(atPath: root.appendingPathComponent(".git").path)
    }

    /// Obsidian's own git plugin would double-commit alongside us.
    public nonisolated var hasObsidianGitPlugin: Bool {
        FileManager.default.fileExists(atPath: root.appendingPathComponent(".obsidian/plugins/obsidian-git").path)
    }

    /// Auto-commits are local snapshots; signing each one would be slow and may prompt for a passphrase.
    static let noSign = ["-c", "commit.gpgsign=false"]

    static let gitignore = """
    .obsidian/workspace*.json
    .obsidian/cache
    .trash/
    .DS_Store

    """

    public func initRepo() throws {
        if !isRepo { try run(["init", "-q"]) }
        let ignore = root.appendingPathComponent(".gitignore")
        if !FileManager.default.fileExists(atPath: ignore.path) {
            try VaultStore.write(Self.gitignore, to: ignore)
        }
        _ = try commit(paths: nil, message: "init: vault history")
    }

    /// Stages and commits the given vault-relative paths (or everything when nil).
    /// Returns false when there was nothing to commit.
    @discardableResult
    public func commit(paths: [String]?, message: String) throws -> Bool {
        guard isRepo else { return false }
        // Skip paths that are neither on disk nor tracked (e.g. a deleted file git never saw).
        let existing = try paths.map { ps in
            try ps.filter { p in
                if FileManager.default.fileExists(atPath: root.appendingPathComponent(p).path) { return true }
                let (_, out, _) = try Self.exec(gitPath, ["ls-files", "--", p], cwd: root)
                return !out.isEmpty
            }
        }
        if let existing, existing.isEmpty { return false }
        let scope = existing.map { ["--"] + $0 } ?? []
        try run(["add", "-A"] + scope)
        let (status, _, _) = try Self.exec(gitPath, ["diff", "--cached", "--quiet"] + scope, cwd: root)
        guard status != 0 else { return false }
        try run(identity() + Self.noSign + ["commit", "-q", "-m", message] + scope)
        return true
    }

    /// Versions of one file, newest first.
    public func log(path: String, limit: Int = 200) throws -> [Revision] {
        guard isRepo else { return [] }
        let out = try run(["log", "-n", "\(limit)", "--format=%H%x1f%aI%x1f%s", "--", path])
        let iso = ISO8601DateFormatter()
        return out.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\u{1f}", omittingEmptySubsequences: false)
            guard parts.count == 3 else { return nil }
            return Revision(hash: String(parts[0]), date: iso.date(from: String(parts[1])) ?? .distantPast, message: String(parts[2]))
        }
    }

    /// The file's content at a revision ("" if it didn't exist there).
    public func content(at hash: String, path: String) throws -> String {
        let (status, out, _) = try Self.exec(gitPath, ["show", "\(hash):\(path)"], cwd: root)
        return status == 0 ? out : ""
    }

    // MARK: Process

    private func identity() throws -> [String] {
        if let identityArgs { return identityArgs }
        let (status, out, _) = try Self.exec(gitPath, ["config", "user.email"], cwd: root)
        let args = status == 0 && !out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? []
            : ["-c", "user.name=Writer Harness", "-c", "user.email=writer-harness@localhost"]
        identityArgs = args
        return args
    }

    @discardableResult
    private func run(_ args: [String]) throws -> String {
        let (status, out, err) = try Self.exec(gitPath, args, cwd: root)
        guard status == 0 else {
            throw GitError(message: "git \(args.first ?? ""): \(err.isEmpty ? out : err)")
        }
        return out
    }

    /// Synchronous commit-everything, for app termination where we can't await.
    public nonisolated func commitAllSync(message: String) {
        guard isRepo else { return }
        _ = try? Self.exec(gitPath, ["add", "-A"], cwd: root)
        if let (status, _, _) = try? Self.exec(gitPath, ["diff", "--cached", "--quiet"], cwd: root), status != 0 {
            let hasIdentity = (try? Self.exec(gitPath, ["config", "user.email"], cwd: root))
                .map { $0.0 == 0 && !$0.1.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false
            let id = hasIdentity ? [] : ["-c", "user.name=Writer Harness", "-c", "user.email=writer-harness@localhost"]
            _ = try? Self.exec(gitPath, id + Self.noSign + ["commit", "-q", "-m", message], cwd: root)
        }
    }

    static func exec(_ path: String, _ args: [String], cwd: URL) throws -> (Int32, String, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.currentDirectoryURL = cwd
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = FileHandle.nullDevice
        try p.run()
        // Read both pipes before waiting so a full pipe buffer can't deadlock.
        var errData = Data()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async {
            errData = err.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: outData, as: UTF8.self), String(decoding: errData, as: UTF8.self))
    }
}
