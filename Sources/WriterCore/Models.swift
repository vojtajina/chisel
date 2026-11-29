import Foundation

/// The parts of a piece, in tab order. Each lives in its own markdown file.
/// The title is not separate: it's the `# H1` on the first line of post.md.
public enum Artifact: String, Codable, CaseIterable, Identifiable, Sendable {
    case core, outline, post, blurb

    public var id: String { rawValue }
    public var fileName: String { "\(rawValue).md" }

    public var label: String {
        switch self {
        case .core: "Core"
        case .outline: "Outline"
        case .post: "Post"
        case .blurb: "Blurb"
        }
    }

    public var longLabel: String {
        switch self {
        case .core: "core message"
        case .outline: "outline"
        case .post: "post"
        case .blurb: "blurb"
        }
    }

    /// Accepts the pre-merge names too ("title" now lives in post, "nostr" became blurb).
    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        switch raw {
        case "title": self = .post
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

public enum ItemKind: String, Codable, Sendable {
    case feedback, idea, edit
    /// A title candidate for the post; accepting it sets the post's `# H1`.
    case title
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
}

public enum Stage: String, Codable, CaseIterable, Sendable {
    case idea, exploring, outline, drafting, polish, ready
}

public struct PostMeta: Codable, Hashable, Sendable {
    public var stage: Stage
    /// Legacy (per-post audience persona); no longer used.
    public var persona: String?
    public var createdAt: Date
    public var updatedAt: Date

    public init(stage: Stage = .idea, persona: String? = nil, createdAt: Date = Date(), updatedAt: Date = Date()) {
        self.stage = stage
        self.persona = persona
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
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
