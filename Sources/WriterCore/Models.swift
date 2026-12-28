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

    /// First line only, without "#", quotes or surrounding whitespace.
    public static func clean(_ title: String) -> String {
        (title.split(separator: "\n").first.map(String.init) ?? "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "#\"“”").union(.whitespaces))
    }

    /// Replaces the leading H1, or inserts one above the text.
    public static func set(_ title: String, in post: String) -> String {
        let clean = clean(title)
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

/// What an item is. See "Items" in the README.
public enum ItemKind: String, Codable, Sendable {
    /// A point for the author to consider. Accepting it means "I'll work on it"; done once addressed.
    /// Can be tagged (`ItemTag`), and Claude can turn it into concrete edits (`ItemSource.fix`).
    case feedback
    /// A complete option to pick: a core message, outline or blurb (written into its file), or an
    /// angle for the body (a todo).
    case idea
    /// A concrete change: `before` → `after`, applied directly. Hovering previews it in the editor.
    case edit
    /// A title candidate for the post; accepting it sets the post's `# H1`.
    case title
    /// A conversation the author started (about the artifact or a passage in "anchor"); "text" is
    /// their opening message. Claude never proposes these.
    case discussion

    public var label: String {
        switch self {
        case .feedback: "Feedback"
        case .idea: "Idea"
        case .edit: "Edit"
        case .title: "Title"
        case .discussion: "Discussion"
        }
    }
}

/// What produced an item.
public enum ItemSource: String, Codable, Sendable {
    // The ✦ actions (`AIAction`).
    case feedback, audience, ideas, titles, polish, simplify, claims, sources
    /// "Is it ready?"
    case ready
    /// The consistency check after another part of the piece changed.
    case sync
    /// Smoothing the text around a passage extracted into a new post.
    case seam
    /// Proposed in a discussion thread.
    case thread
    /// One of the alternative fixes for a feedback item ("Suggest fixes").
    case fix

    public init(_ action: AIAction) {
        switch action {
        case .feedback: self = .feedback
        case .audience: self = .audience
        case .ideas: self = .ideas
        case .titles: self = .titles
        case .polish: self = .polish
        case .simplify: self = .simplify
        case .claims: self = .claims
        case .sources: self = .sources
        }
    }

    public var label: String {
        switch self {
        case .feedback: "Feedback"
        case .audience: "Audience feedback"
        case .ideas: "Ideas"
        case .titles: "Suggest titles"
        case .polish: "Polish"
        case .simplify: "Simplify"
        case .claims: "Check claims"
        case .sources: "Find sources"
        case .ready: "Is it ready?"
        case .sync: "Keeping the parts in sync"
        case .seam: "Smoothing after an extract"
        case .thread: "Discussion"
        case .fix: "Suggested fix"
        }
    }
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
    /// A factual claim that's wrong, disputed or couldn't be verified (from a web check).
    case claim
}

/// A web page Claude relied on.
public struct Source: Codable, Hashable, Sendable {
    public var title: String?
    public var url: String

    public init(title: String? = nil, url: String) {
        self.title = title
        self.url = url
    }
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
    /// What produced it (nil for the author's own discussions).
    public var source: ItemSource?
    /// The author marked this as something that must be addressed before the post is done.
    public var flagged: Bool?
    public var tag: ItemTag?
    /// For out-of-scope feedback: the exact passage to move into a new post.
    public var passage: String?
    /// Pages backing a claim check or a suggested link.
    public var sources: [Source]?
    public var status: ItemStatus
    public var rejectReason: String?
    /// Claude CLI session id of this item's discussion thread.
    public var threadId: String?
    /// Item whose discussion produced this one.
    public var parentId: String?
    public var createdAt: Date
    public var resolvedAt: Date?

    public init(artifact: Artifact, kind: ItemKind, text: String, anchor: String? = nil,
                before: String? = nil, after: String? = nil, parentId: String? = nil) {
        self.id = UUID().uuidString
        self.artifact = artifact
        self.kind = kind
        self.text = text
        self.anchor = anchor
        self.before = before
        self.after = after
        self.status = .open
        self.parentId = parentId
        self.createdAt = Date()
    }

    public var isActive: Bool { status == .open || status == .todo || status == .stale }
    public var isFlagged: Bool { flagged == true }

    /// What kind of item this is and where it came from, e.g. "Voice feedback · Is it ready?".
    public var typeLabel: String {
        let kind = switch tag {
        case .scope: "Out-of-scope feedback"
        case .voice: "Voice feedback"
        case .claim: "Claim feedback"
        case nil: self.kind.label
        }
        guard let source, source.label != kind else { return kind }
        return "\(kind) · \(source.label)"
    }

    /// Feedback Claude can turn into concrete edits.
    public var canSuggestFixes: Bool {
        kind == .feedback && tag != .scope && parentId == nil && (status == .open || status == .todo)
    }
}

public struct PostMeta: Codable, Hashable, Sendable {
    /// The post's name (toolbar, post list, folder slug). nil until named by the author or automatically.
    public var name: String?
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

    public init(name: String? = nil, createdAt: Date = Date(), updatedAt: Date = Date()) {
        self.name = name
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
