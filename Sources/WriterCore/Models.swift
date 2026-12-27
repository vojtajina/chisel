import Foundation

/// The parts of a piece, in tab order. Each lives in its own markdown file, except the title:
/// it's the `# H1` on the first line of post.md (the "Body" tab), so post.md stays publishable as is.
public enum Artifact: String, Codable, CaseIterable, Identifiable, Sendable {
    case core, outline, post, title, blurb

    public var id: String { rawValue }
    /// The file the artifact is stored in.
    public var fileName: String { self == .title ? "post.md" : "\(rawValue).md" }

    public var label: String {
        switch self {
        case .core: "Core"
        case .outline: "Outline"
        case .post: "Body"
        case .title: "Title"
        case .blurb: "Blurb"
        }
    }

    public var longLabel: String {
        switch self {
        case .core: "core message"
        case .outline: "outline"
        case .post: "body"
        case .title: "title"
        case .blurb: "blurb"
        }
    }

    /// Accepts the pre-merge name "nostr" too (it became blurb).
    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        switch raw {
        case "nostr": self = .blurb
        default:
            guard let a = Artifact(rawValue: raw) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Unknown artifact \(raw)"))
            }
            self = a
        }
    }
}

/// The post's title is its first-line `# heading`.
public enum PostTitle {
    /// The H1 text if the first non-blank line is a `# ` heading.
    public static func extract(_ post: String) -> String? {
        guard let line = post.split(separator: "\n", omittingEmptySubsequences: false)
            .first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else { return nil }
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.hasPrefix("# ") else { return nil }
        let title = t.dropFirst(2).trimmingCharacters(in: .whitespaces)
        return title.isEmpty ? nil : title
    }

    /// Removes the leading H1 (and the blank lines after it).
    public static func remove(from post: String) -> String {
        var lines = post.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard let i = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }),
              lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("# ") else { return post }
        lines.removeSubrange(0...i)
        while let first = lines.first, first.trimmingCharacters(in: .whitespaces).isEmpty, lines.count > 1 {
            lines.removeFirst()
        }
        return lines.joined(separator: "\n")
    }

    /// Replaces the leading H1, or inserts one above the text.
    public static func set(_ title: String, in post: String) -> String {
        let clean = title.split(separator: "\n").first.map { String($0) }?
            .trimmingCharacters(in: .whitespaces)
            .trimmingCharacters(in: CharacterSet(charactersIn: "#\"“”").union(.whitespaces)) ?? ""
        var lines = post.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if let i = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }),
           lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("# ") {
            lines[i] = "# \(clean)"
            return lines.joined(separator: "\n")
        }
        let body = post.trimmingCharacters(in: .newlines)
        return body.isEmpty ? "# \(clean)\n" : "# \(clean)\n\n\(body)\n"
    }
}

/// The post's name as shown in the toolbar and post list (separate from the `# H1` in post.md).
public enum PostName {
    /// Words across core, outline and post before a post gets an automatic name.
    public static let autoNameWords = 40

    /// "2026-11-28-walking-daily" → "Walking daily". Date-only folders ("2026-11-28-1432") → nil.
    public static func fromFolder(_ folder: String) -> String? {
        guard let range = folder.range(of: #"^\d{4}-\d{2}-\d{2}-?"#, options: .regularExpression) else {
            return folder.isEmpty ? nil : folder
        }
        let rest = String(folder[range.upperBound...])
        if rest.isEmpty || rest.range(of: #"^\d{4}(-\d+)?$"#, options: .regularExpression) != nil { return nil }
        let words = rest.replacingOccurrences(of: "-", with: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    /// The `yyyy-MM-dd` a folder name starts with.
    public static func datePrefix(_ folder: String) -> String? {
        folder.range(of: #"^\d{4}-\d{2}-\d{2}"#, options: .regularExpression).map { String(folder[$0]) }
    }

    /// What an unnamed post is called: the day it was started.
    public static func dateLabel(_ date: Date) -> String {
        date.formatted(.dateTime.month(.wide).day().year())
    }

    /// The explicit name, else the post's H1, else a name derived from the folder; nil when untitled.
    public static func resolve(meta: PostMeta?, post: String, folder: String) -> String? {
        meta?.name ?? PostTitle.extract(post) ?? fromFolder(folder)
    }

    /// Cleans user or Claude input into a one-line name.
    public static func clean(_ raw: String) -> String {
        (raw.split(whereSeparator: \.isNewline).first.map(String.init) ?? "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "#\"“”'.").union(.whitespaces))
    }

    public static func wordCount(_ s: String) -> Int {
        s.split(whereSeparator: { $0.isWhitespace }).filter { $0.contains(where: \.isLetter) }.count
    }
}

public enum ItemKind: String, Codable, Sendable {
    case feedback, idea, edit
    /// A title candidate for the post; accepting it sets the post's `# H1`.
    case title
    /// A conversation the author started (about the artifact or a passage in "anchor"); "text" is
    /// their opening message. Claude never proposes these.
    case discussion
}

public enum ItemStatus: String, Codable, Sendable {
    /// Not reviewed yet.
    case open
    /// Accepted feedback the author still needs to address.
    case todo
    case rejected
    /// Addressed / applied.
    case done
    /// An edit whose `before` text no longer matches the file.
    case stale
}

/// A quick take on a title candidate.
public struct TitleNote: Codable, Hashable, Sendable {
    public var good: String?
    public var bad: String?
    /// How readers would likely take it.
    public var perceived: String?

    public init(good: String? = nil, bad: String? = nil, perceived: String? = nil) {
        self.good = good
        self.bad = bad
        self.perceived = perceived
    }

    public var isEmpty: Bool { [good, bad, perceived].allSatisfy { $0?.isEmpty ?? true } }
}

/// What a feedback item is about, when it's one of the special kinds of feedback.
public enum ItemTag: String, Codable, Sendable {
    /// An interesting passage that takes the piece beyond its core message; can be extracted.
    case scope
    /// A passage that doesn't sound like the author (judged against voice.md).
    case voice
}

/// The single reviewable unit: a feedback point, an idea/option, or an edit hunk.
public struct Item: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var artifact: Artifact
    public var kind: ItemKind
    /// Feedback point, the idea itself, or the rationale of an edit.
    public var text: String
    /// Exact quote from the artifact this item refers to.
    public var anchor: String?
    public var before: String?
    public var after: String?
    /// For title candidates: why it works, what's risky, how it reads.
    public var titleNote: TitleNote?
    /// Proposed by the consistency check after another part of the piece changed.
    public var fromSync: Bool?
    /// The author marked this as something that must be addressed before the post is done.
    public var flagged: Bool?
    public var tag: ItemTag?
    /// For out-of-scope feedback: the exact passage to move into a new post.
    public var passage: String?
    public var status: ItemStatus
    public var rejectReason: String?
    /// Claude CLI session id of this item's discussion thread.
    public var threadId: String?
    /// Item whose discussion produced this one.
    public var parentId: String?
    public var createdAt: Date
    public var resolvedAt: Date?

    public init(
        id: String = UUID().uuidString,
        artifact: Artifact,
        kind: ItemKind,
        text: String,
        anchor: String? = nil,
        before: String? = nil,
        after: String? = nil,
        status: ItemStatus = .open,
        rejectReason: String? = nil,
        threadId: String? = nil,
        parentId: String? = nil,
        createdAt: Date = Date(),
        resolvedAt: Date? = nil
    ) {
        self.id = id
        self.artifact = artifact
        self.kind = kind
        self.text = text
        self.anchor = anchor
        self.before = before
        self.after = after
        self.status = status
        self.rejectReason = rejectReason
        self.threadId = threadId
        self.parentId = parentId
        self.createdAt = createdAt
        self.resolvedAt = resolvedAt
    }

    public var isActive: Bool { status == .open || status == .todo || status == .stale }
    public var isFlagged: Bool { flagged == true }
}

public enum Stage: String, Codable, CaseIterable, Sendable {
    case idea, exploring, outline, drafting, polish, ready
}

public struct PostMeta: Codable, Hashable, Sendable {
    public var stage: Stage
    /// The post's name (toolbar, post list, folder slug). nil until named by the author or automatically.
    public var name: String?
    /// Legacy (per-post audience persona); no longer used.
    public var persona: String?
    public var createdAt: Date
    public var updatedAt: Date
    /// Text of each synced artifact (by raw value) when the piece was last known to be consistent.
    public var syncBaseline: [String: String]?
    /// The core message as the author pinned it ("this is it"). A significant edit unpins it.
    public var pinnedCore: String?
    /// Claude's latest readiness verdicts, by check (see `ReadinessCheck`).
    public var verdicts: [String: Verdict]?
    /// The post this one was extracted from (folder name).
    public var extractedFrom: String?

    public init(stage: Stage = .idea, name: String? = nil, persona: String? = nil, createdAt: Date = Date(), updatedAt: Date = Date()) {
        self.stage = stage
        self.name = name
        self.persona = persona
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

/// Claude's judgment on one readiness check, and the text it judged.
public struct Verdict: Codable, Hashable, Sendable {
    public var pass: Bool
    /// One sentence of why.
    public var reason: String
    /// For "worth sharing": questions that help the author sharpen the idea.
    public var questions: [String]?
    /// The text judged, by artifact raw value (comparable form). A significant change makes it outdated.
    public var basis: [String: String]
    /// The author disagreed with a failing verdict and passed it themselves.
    public var overridden: Bool?
    public var date: Date

    public init(pass: Bool, reason: String, questions: [String]? = nil, basis: [String: String],
                overridden: Bool? = nil, date: Date = Date()) {
        self.pass = pass
        self.reason = reason
        self.questions = questions
        self.basis = basis
        self.overridden = overridden
        self.date = date
    }

    public var passes: Bool { pass || overridden == true }
}

public struct Revision: Identifiable, Hashable, Sendable {
    public var hash: String
    public var date: Date
    public var message: String
    public var id: String { hash }

    public init(hash: String, date: Date, message: String) {
        self.hash = hash
        self.date = date
        self.message = message
    }
}

public enum JSONCoding {
    public static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    public static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}
