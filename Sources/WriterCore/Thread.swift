import Foundation

public struct ThreadMessage: Hashable, Sendable, Identifiable {
    public enum Role: String, Sendable { case author = "You", claude = "Claude" }
    public var role: Role
    public var text: String
    public var date: Date
    public var id: String { "\(role.rawValue)-\(date.timeIntervalSince1970)-\(text.hashValue)" }

    public init(role: Role, text: String, date: Date = Date()) {
        self.role = role
        self.text = text
        self.date = date
    }
}

/// Thread transcripts are stored as readable markdown so they make sense in Obsidian too.
public enum ThreadTranscript {
    static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    public static func render(topic: String, messages: [ThreadMessage]) -> String {
        var s = "# Thread: \(topic.split(separator: "\n").first.map(String.init) ?? "")\n"
        for m in messages {
            s += "\n### \(m.role.rawValue) · \(formatter.string(from: m.date))\n\n"
            s += m.text.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
        }
        return s
    }

    public static func parse(_ md: String) -> [ThreadMessage] {
        var messages: [ThreadMessage] = []
        var current: (ThreadMessage.Role, Date, [Substring])?
        func flush() {
            if let (role, date, lines) = current {
                let text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                messages.append(ThreadMessage(role: role, text: text, date: date))
            }
        }
        for line in md.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("### ") {
                let header = line.dropFirst(4)
                let parts = header.components(separatedBy: " · ")
                if let role = ThreadMessage.Role(rawValue: parts[0]) {
                    flush()
                    let date = parts.count > 1 ? formatter.date(from: parts[1]) ?? .distantPast : .distantPast
                    current = (role, date, [])
                    continue
                }
            }
            current?.2.append(line)
        }
        flush()
        return messages
    }
}

/// A coarse markdown block, enough to lay out a readable view.
public struct MarkdownBlock: Hashable, Sendable, Identifiable {
    public enum Kind: Hashable, Sendable { case heading(Int), paragraph, list, quote, code }
    public var kind: Kind
    /// Raw source text of the block (including list markers etc.).
    public var raw: String
    public var index: Int
    public var id: Int { index }

    /// Text shown to the reader (markers stripped for headings).
    public var display: String {
        if case .heading(let level) = kind {
            return String(raw.dropFirst(level)).trimmingCharacters(in: .whitespaces)
        }
        if case .code = kind {
            var lines = raw.split(separator: "\n", omittingEmptySubsequences: false)
            if lines.first?.hasPrefix("```") == true { lines.removeFirst() }
            if lines.last?.hasPrefix("```") == true { lines.removeLast() }
            return lines.joined(separator: "\n")
        }
        return raw
    }

    public static func parse(_ text: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var buffer: [Substring] = []
        var inFence = false

        func flush() {
            let raw = buffer.joined(separator: "\n")
            buffer = []
            guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            blocks.append(MarkdownBlock(kind: classify(raw), raw: raw, index: blocks.count))
        }

        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if inFence {
                    buffer.append(line); inFence = false; flush()
                } else {
                    flush(); inFence = true; buffer.append(line)
                }
                continue
            }
            if inFence { buffer.append(line); continue }
            if trimmed.isEmpty { flush(); continue }
            if trimmed.hasPrefix("#") { flush(); buffer.append(line); flush(); continue }
            buffer.append(line)
        }
        flush()
        return blocks
    }

    static func classify(_ raw: String) -> Kind {
        let t = raw.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("```") { return .code }
        if t.hasPrefix("#") {
            let level = t.prefix(while: { $0 == "#" }).count
            if level <= 6, t.dropFirst(level).first == " " { return .heading(level) }
        }
        if t.hasPrefix(">") { return .quote }
        if t.hasPrefix("- ") || t.hasPrefix("* ") || t.hasPrefix("+ ") || t.first?.isNumber == true && t.contains(". ") {
            return .list
        }
        return .paragraph
    }
}
