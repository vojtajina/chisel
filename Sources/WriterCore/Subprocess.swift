import Foundation

/// Runs a process with stdin/stdout/stderr backed by temp files rather than pipes.
///
/// With pipes, a child spawned concurrently on another thread can inherit a pipe's write end and keep it
/// open, so a read never sees EOF until that unrelated process exits (a long Claude call would stall git,
/// and two such children can wait on each other forever). Files have no EOF to wait for.
enum Subprocess {
    static func run(_ path: String, _ args: [String], cwd: URL, environment: [String: String]? = nil,
                    stdin: String? = nil) throws -> (status: Int32, out: Data, err: Data) {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("chisel-proc-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let inURL = dir.appendingPathComponent("in"), outURL = dir.appendingPathComponent("out"),
            errURL = dir.appendingPathComponent("err")
        try Data((stdin ?? "").utf8).write(to: inURL)
        fm.createFile(atPath: outURL.path, contents: nil)
        fm.createFile(atPath: errURL.path, contents: nil)
        let inHandle = try FileHandle(forReadingFrom: inURL)
        let outHandle = try FileHandle(forWritingTo: outURL)
        let errHandle = try FileHandle(forWritingTo: errURL)
        defer { try? inHandle.close(); try? outHandle.close(); try? errHandle.close() }

        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.currentDirectoryURL = cwd
        if let environment { p.environment = environment }
        p.standardInput = stdin == nil ? FileHandle.nullDevice : inHandle
        p.standardOutput = outHandle
        p.standardError = errHandle
        let name = URL(fileURLWithPath: path).lastPathComponent
        // Claude's arguments are long schemas and prompts; ClaudeRunner logs what matters.
        let shown = name == "claude" ? "" : " " + args.prefix(4).map { String($0.prefix(40)) }.joined(separator: " ")
        let started = Date()
        Log.write("exec \(name)\(shown)")
        try p.run()
        p.waitUntilExit()
        Log.write(String(format: "exit \(name) %d after %.2fs", p.terminationStatus, Date().timeIntervalSince(started)))
        return (p.terminationStatus, (try? Data(contentsOf: outURL)) ?? Data(), (try? Data(contentsOf: errURL)) ?? Data())
    }
}
