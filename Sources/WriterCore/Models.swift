import Foundation

/// The five things a post is made of. Each lives in its own markdown file.
public enum Artifact: String, Codable, CaseIterable, Identifiable, Sendable {
    case post, core, outline, title, nostr

    public var id: String { rawValue }
    public var fileName: String { "\(rawValue).md" }

    public var label: String {
        switch self {
        case .post: "Post"
        case .core: "Core"
        case .outline: "Outline"
        case .title: "Title"
        case .nostr: "Nostr"
        }
    }

    public var longLabel: String {
        switch self {
        case .post: "post"
        case .core: "core message"
        case .outline: "outline"
        case .title: "title"
        case .nostr: "Nostr announcement"
        }
    }
}

public enum ItemKind: String, Codable, Sendable {
    case feedback, idea, edit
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
    public var persona: String
    public var createdAt: Date
    public var updatedAt: Date

    public init(stage: Stage = .idea, persona: String, createdAt: Date = Date(), updatedAt: Date = Date()) {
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
