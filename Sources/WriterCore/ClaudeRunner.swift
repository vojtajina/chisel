import Foundation

public struct ClaudeError: Error, LocalizedError, Sendable {
    public var message: String
    public var errorDescription: String? { message }
}

/// One item as Claude returns it (before we give it an id/status).
public struct ProposedItem: Codable, Hashable, Sendable {
    public var kind: ItemKind
    public var artifact: Artifact?
    public var text: String
    public var anchor: String?
    public var before: String?
    public var after: String?

    public init(kind: ItemKind, artifact: Artifact? = nil, text: String, anchor: String? = nil, before: String? = nil, after: String? = nil) {
        self.kind = kind
        self.artifact = artifact
        self.text = text
        self.anchor = anchor
        self.before = before
        self.after = after
    }
}

public struct ItemsResponse: Codable, Sendable {
    public var items: [ProposedItem]
}

public struct ThreadResponse: Codable, Sendable {
    public var reply: String
    public var items: [ProposedItem]
}

/// Talks to Claude through the locally installed `claude` CLI, so it runs on the user's subscription.
public struct ClaudeRunner: Sendable {
    public var claudePath: String
    public var model: String?
    /// Fixed working directory: CLI sessions are stored per-cwd, so `--resume` needs a stable one.
    public var workDir: URL

    public init(claudePath: String, model: String? = nil, workDir: URL = ClaudeRunner.defaultWorkDir) {
        self.claudePath = claudePath
        self.model = model
        self.workDir = workDir
    }

    public static var defaultWorkDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("WriterHarness/claude", isDirectory: true)
    }

    /// Best guess at where `claude` lives; GUI apps don't inherit the shell PATH.
    public static func locateClaude() -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = ["\(home)/.local/bin/claude", "\(home)/.claude/local/claude",
                          "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) } ?? candidates[0]
    }

    /// Runs one turn and decodes the structured output. Returns the session id for follow-ups.
    public func run<T: Decodable>(
        _ type: T.Type,
        prompt: String,
        system: String,
        schema: String,
        resume: String? = nil
    ) async throws -> (sessionId: String, value: T) {
        var args = ["-p", "--output-format", "json", "--json-schema", schema,
                    "--system-prompt", system, "--tools", "", "--strict-mcp-config"]
        if let model, !model.isEmpty { args += ["--model", model] }
        if let resume { args += ["--resume", resume] }

        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        let data = try await Self.exec(claudePath, args, stdin: prompt, cwd: workDir)
        return try Self.decode(type, from: data)
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> (sessionId: String, value: T) {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            let text = String(decoding: data, as: UTF8.self)
            throw ClaudeError(message: "Unexpected output from claude: \(text.prefix(400))")
        }
        let session = obj["session_id"] as? String ?? ""
        if obj["is_error"] as? Bool == true {
            throw ClaudeError(message: (obj["result"] as? String) ?? "claude reported an error")
        }
        var payload: Data?
        if let structured = obj["structured_output"], !(structured is NSNull) {
            payload = try JSONSerialization.data(withJSONObject: structured)
        } else if let result = obj["result"] as? String {
            payload = Data(stripFences(result).utf8)
        }
        guard let payload else { throw ClaudeError(message: "claude returned no structured output") }
        do {
            return (session, try JSONCoding.decoder.decode(type, from: payload))
        } catch {
            throw ClaudeError(message: "Couldn't parse Claude's answer: \(error)")
        }
    }

    static func stripFences(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("```") {
            if let nl = t.firstIndex(of: "\n") { t = String(t[t.index(after: nl)...]) }
            if t.hasSuffix("```") { t = String(t.dropLast(3)) }
        }
        return t
    }

    static func exec(_ path: String, _ args: [String], stdin: String, cwd: URL) async throws -> Data {
        guard FileManager.default.isExecutableFile(atPath: path) else {
            throw ClaudeError(message: "claude CLI not found at \(path). Set its path in Settings.")
        }
        return try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: path)
                p.arguments = args
                p.currentDirectoryURL = cwd
                var env = ProcessInfo.processInfo.environment
                let home = FileManager.default.homeDirectoryForCurrentUser.path
                env["PATH"] = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin",
                               env["PATH"] ?? ""].joined(separator: ":")
                p.environment = env
                let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
                p.standardInput = inPipe
                p.standardOutput = outPipe
                p.standardError = errPipe
                do {
                    try p.run()
                } catch {
                    cont.resume(throwing: ClaudeError(message: "Couldn't start claude: \(error.localizedDescription)"))
                    return
                }
                inPipe.fileHandleForWriting.write(Data(stdin.utf8))
                try? inPipe.fileHandleForWriting.close()

                var errData = Data()
                let group = DispatchGroup()
                group.enter()
                DispatchQueue.global().async {
                    errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }
                let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                group.wait()
                p.waitUntilExit()

                if p.terminationStatus != 0, outData.isEmpty {
                    let msg = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    cont.resume(throwing: ClaudeError(message: msg.isEmpty ? "claude exited with \(p.terminationStatus)" : msg))
                } else {
                    cont.resume(returning: outData)
                }
            }
        }
    }
}
