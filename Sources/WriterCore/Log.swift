import Foundation

/// A plain-text debug log, ~/Library/Logs/Chisel/chisel.log, to reconstruct what happened before a
/// problem (a freeze, a wrong result). Each line: time, thread (main/bg), message. Off until `start()`
/// (the app calls it; tests don't), so tests never write to it.
///
/// A watchdog notices when the main thread stops responding: it logs the hang, and after 3 seconds
/// samples the process (`sample`) into hang-<time>.txt next to the log, so a freeze shows where it's stuck.
public enum Log {
    public static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/Chisel", isDirectory: true)
    public static let file = directory.appendingPathComponent("chisel.log")

    private static let queue = DispatchQueue(label: "chisel.log")
    private static let maxSize = 5_000_000
    // Only touched on `queue`.
    nonisolated(unsafe) private static var handle: FileHandle?
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()

    public static func start() {
        queue.sync {
            guard handle == nil else { return }
            let fm = FileManager.default
            try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
            // Keep one previous log, so the last session survives a relaunch after a crash.
            if let size = (try? fm.attributesOfItem(atPath: file.path))?[.size] as? Int, size > maxSize {
                let old = directory.appendingPathComponent("chisel.1.log")
                try? fm.removeItem(at: old)
                try? fm.moveItem(at: file, to: old)
            }
            if !fm.fileExists(atPath: file.path) { fm.createFile(atPath: file.path, contents: nil) }
            handle = try? FileHandle(forWritingTo: file)
            _ = try? handle?.seekToEnd()
        }
        let info = ProcessInfo.processInfo
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
        write("──── launch: Chisel \(version), pid \(info.processIdentifier), macOS \(info.operatingSystemVersionString)")
        NSSetUncaughtExceptionHandler { e in
            Log.write("CRASH: uncaught \(e.name.rawValue): \(e.reason ?? "")\n\(e.callStackSymbols.joined(separator: "\n"))")
            Log.flush()
        }
        Watchdog.start()
    }

    /// Appends a line. Cheap and safe from any thread; a no-op until `start()`.
    public static func write(_ message: String) {
        let date = Date(), thread = Thread.isMainThread ? "main" : "bg  "
        queue.async {
            guard let handle else { return }
            handle.write(Data("\(formatter.string(from: date)) [\(thread)] \(message)\n".utf8))
        }
    }

    /// Waits until everything written so far is on disk.
    public static func flush() { queue.sync { try? handle?.synchronize() } }
}

/// Pings the main thread twice a second from a background thread and logs when it doesn't answer.
private enum Watchdog {
    static let sampleAfter: TimeInterval = 3

    static func start() {
        let t = Thread { loop() }
        t.name = "chisel.watchdog"
        t.qualityOfService = .utility
        t.start()
    }

    private static func loop() {
        while true {
            let pong = DispatchSemaphore(value: 0)
            let sent = Date()
            DispatchQueue.main.async { pong.signal() }
            if pong.wait(timeout: .now() + 1) == .timedOut {
                Log.write("HANG: main thread not responding (1s)…")
                var sampled = false
                while pong.wait(timeout: .now() + 1) == .timedOut {
                    let elapsed = Date().timeIntervalSince(sent)
                    if !sampled && elapsed >= sampleAfter {
                        sampled = true
                        sample(after: elapsed)
                    }
                }
                Log.write(String(format: "HANG: main thread responsive again after %.1fs", Date().timeIntervalSince(sent)))
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
    }

    /// Writes every thread's stack (main included) to a file next to the log.
    private static func sample(after elapsed: TimeInterval) {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        let stamp = f.string(from: Date())
        let out = Log.directory.appendingPathComponent("hang-\(stamp).txt")
        Log.write(String(format: "HANG: still stuck after %.0fs; sampling stacks to %@", elapsed, out.path))
        Log.flush()
        DispatchQueue.global(qos: .utility).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
            p.arguments = ["\(ProcessInfo.processInfo.processIdentifier)", "2", "-file", out.path]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            do { try p.run(); p.waitUntilExit() } catch { Log.write("HANG: couldn't sample: \(error)") }
            Log.write("HANG: sample written (\(out.lastPathComponent))")
        }
    }
}
