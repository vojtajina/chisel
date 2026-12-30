import Foundation

public struct ThreadMessage: Hashable, Sendable, Identifiable {
    /// Raw values are the on-disk thread headings; the UI labels the AI side "AI".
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
