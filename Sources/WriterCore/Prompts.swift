import Foundation

public enum AIAction: String, CaseIterable, Sendable {
    case feedback, ideas, polish

    public func label(for artifact: Artifact) -> String {
        switch (self, artifact) {
        case (.feedback, _): "Feedback"
        case (.ideas, .post): "Ideas & angles"
        case (.ideas, .core): "Suggest core message"
        case (.ideas, .outline): "Suggest outline"
        case (.ideas, .title): "Suggest titles"
        case (.ideas, .nostr): "Suggest announcement"
        case (.polish, _): "Polish"
        }
    }

    public func applies(to artifact: Artifact) -> Bool {
        self != .polish || artifact != .title
    }
}

/// Everything Claude needs to know about a post.
public struct PostContext: Sendable {
    public var texts: [Artifact: String]
    public var notes: String
    public var personaName: String
    public var personaText: String
    public var items: [Item]

    public init(texts: [Artifact: String], notes: String, personaName: String, personaText: String, items: [Item]) {
        self.texts = texts
        self.notes = notes
        self.personaName = personaName
        self.personaText = personaText
        self.items = items
    }
}

public enum Prompts {
    // MARK: Schemas

    static let itemSchema = """
    {"type":"object","properties":{\
    "kind":{"type":"string","enum":["feedback","idea","edit"]},\
    "artifact":{"type":"string","enum":["post","core","outline","title","nostr"]},\
    "text":{"type":"string"},"anchor":{"type":"string"},\
    "before":{"type":"string"},"after":{"type":"string"}},\
    "required":["kind","text"]}
    """

    public static let itemsSchema = """
    {"type":"object","properties":{"items":{"type":"array","items":\(itemSchema)}},"required":["items"]}
    """

    public static let threadSchema = """
    {"type":"object","properties":{"reply":{"type":"string"},"items":{"type":"array","items":\(itemSchema)}},\
    "required":["reply","items"]}
    """

    // MARK: System

    public static func system(_ ctx: PostContext) -> String {
        """
        You are a thoughtful, honest editor helping an author develop their own piece of writing \
        (blog posts, essays). The author's voice matters more than yours: never rewrite wholesale, keep \
        their style and their ideas, be direct and specific, and prefer a few high-value points over many \
        trivial ones. Don't flatter.

        Intended audience for this piece (persona "\(ctx.personaName)"):
        <persona>
        \(ctx.personaText.trimmingCharacters(in: .whitespacesAndNewlines))
        </persona>

        A piece consists of artifacts: post (the actual text), core (its core message), outline, \
        title, and nostr (a short announcement / hook for Nostr). Some may be empty.

        You answer with structured items. Item kinds:
        - feedback: a point for the author to consider. Optional "anchor": a short exact quote, copied \
        character-for-character from the target artifact, that the point refers to.
        - idea: an option for the author to pick (a title, hook, angle, outline, core message…). "text" \
        is the complete option itself, ready to use, with no preamble.
        - edit: a concrete change. "before" is an exact verbatim substring of the target artifact that \
        occurs exactly once (as short as possible while unique, never spanning paragraphs); "after" is \
        its replacement; "text" is a one-line rationale. For an empty artifact use before = "".
        Set "artifact" to the artifact the item targets.
        Never repeat or rephrase items the author already rejected, and respect their reasons.
        """
    }

    // MARK: Context block

    public static func context(_ ctx: PostContext) -> String {
        var s = "<artifacts>\n"
        for a in Artifact.allCases {
            let t = ctx.texts[a, default: ""].trimmingCharacters(in: .whitespacesAndNewlines)
            s += "<\(a.rawValue)>\n\(t.isEmpty ? "(empty)" : t)\n</\(a.rawValue)>\n"
        }
        s += "</artifacts>\n"
        let notes = ctx.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !notes.isEmpty { s += "<author_notes>\n\(notes)\n</author_notes>\n" }
        s += history(ctx.items)
        return s
    }

    static func history(_ items: [Item]) -> String {
        func line(_ i: Item) -> String {
            var l = "- [\(i.artifact.rawValue)/\(i.kind.rawValue)] \(i.text)"
            if i.kind == .edit, let b = i.before, let a = i.after { l += " (\"\(b)\" → \"\(a)\")" }
            if let r = i.rejectReason, !r.isEmpty { l += " — author's reason: \(r)" }
            return l
        }
        let rejected = items.filter { $0.status == .rejected }
        let todo = items.filter { $0.status == .todo }
        let open = items.filter { $0.status == .open }
        let done = items.filter { $0.status == .done }
        guard !items.isEmpty else { return "" }
        var s = "<review_history>\n"
        if !rejected.isEmpty { s += "Rejected by the author (do not suggest again):\n" + rejected.map(line).joined(separator: "\n") + "\n" }
        if !todo.isEmpty { s += "Accepted, author is working on it:\n" + todo.map(line).joined(separator: "\n") + "\n" }
        if !open.isEmpty { s += "Suggested earlier, not reviewed yet:\n" + open.map(line).joined(separator: "\n") + "\n" }
        if !done.isEmpty { s += "Already addressed/applied:\n" + done.suffix(30).map(line).joined(separator: "\n") + "\n" }
        s += "</review_history>\n"
        return s
    }

    // MARK: Tasks

    public static func task(_ action: AIAction, _ artifact: Artifact) -> String {
        switch (action, artifact) {
        case (.feedback, .post):
            return """
            Give feedback on the post. The first item must be your overall verdict: is there something \
            here worth posting for this audience, and what is the core message as you read it (or the \
            strongest candidate if it's not clear yet)? Then the most important points about the argument, \
            structure, clarity, opening, and audience fit. 3–8 feedback items targeting "post"; no edits.
            """
        case (.feedback, _):
            return """
            Give feedback on the \(artifact.longLabel), judged against the rest of the piece and the \
            audience. 1–5 feedback items targeting "\(artifact.rawValue)"; no edits.
            """
        case (.ideas, .post):
            return """
            Propose 4–6 distinct angles or directions this piece could take, grounded in what the author \
            actually wrote. Each idea is 1–3 sentences. Idea items targeting "post".
            """
        case (.ideas, .core):
            return """
            Propose 3–5 candidate core messages (one or two sentences each), grounded in the author's \
            text and notes, each a different take. Idea items targeting "core".
            """
        case (.ideas, .outline):
            return """
            Propose 2–3 alternative outlines as markdown bullet lists, each following a different \
            structure, using the author's material. Idea items targeting "outline".
            """
        case (.ideas, .title):
            return """
            Propose 6–8 title options in varied styles (plain, provocative, question, playful). No \
            clickbait clichés, no quotes around the title. Idea items targeting "title".
            """
        case (.ideas, .nostr):
            return """
            Propose 4–6 Nostr announcement posts for this piece: a strong hook, under 280 characters, \
            in the author's voice, ending with the placeholder [link]. At most one hashtag. Idea items \
            targeting "nostr".
            """
        case (.polish, _):
            return """
            Polish the \(artifact.longLabel): fix typos, grammar, punctuation, and clearly clunky phrasing \
            only. Don't change meaning, voice, or structure. One edit item per distinct fix, targeting \
            "\(artifact.rawValue)". If there's nothing to fix, return no items.
            """
        }
    }

    public static func actionPrompt(_ action: AIAction, _ artifact: Artifact, _ ctx: PostContext) -> String {
        context(ctx) + "\n<task>\n" + task(action, artifact) + "\n</task>"
    }

    // MARK: Threads

    static let threadRules = """
    Reply conversationally in "reply" (concise; it's a chat). If the author asks for options, return \
    them as idea items. When proposing a concrete change to the text, return it as edit items whose \
    "before" matches the current text exactly. Otherwise return no items.
    """

    public static func threadOpening(item: Item, message: String, ctx: PostContext) -> String {
        var s = context(ctx)
        s += "\n<discussion_topic>\nThe author wants to discuss this \(item.kind.rawValue) on the \(item.artifact.longLabel):\n"
        s += item.text + "\n"
        if let a = item.anchor { s += "Referring to: \"\(a)\"\n" }
        if let b = item.before, let a = item.after { s += "Proposed change: \"\(b)\" → \"\(a)\"\n" }
        s += "</discussion_topic>\n\n\(threadRules)\n\n<author_message>\n\(message)\n</author_message>"
        return s
    }

    public static func threadFollowUp(item: Item, message: String, ctx: PostContext, children: [Item]) -> String {
        var s = ""
        let t = ctx.texts[item.artifact, default: ""]
        s += "<current_\(item.artifact.rawValue)>\n\(t)\n</current_\(item.artifact.rawValue)>\n"
        let reviewed = children.filter { $0.status != .open }
        if !reviewed.isEmpty {
            s += "<option_status>\n"
            for c in reviewed {
                s += "- \(c.status == .rejected ? "rejected" : "accepted"): \(c.text)"
                if let r = c.rejectReason, !r.isEmpty { s += " (reason: \(r))" }
                s += "\n"
            }
            s += "</option_status>\n"
        }
        s += "\n<author_message>\n\(message)\n</author_message>"
        return s
    }

    public static func regenerate(stale item: Item, ctx: PostContext) -> String {
        context(ctx) + """

        <task>
        You earlier proposed this edit to the \(item.artifact.longLabel), but the author has since changed \
        the text and it no longer applies:
        Rationale: \(item.text)
        Before: "\(item.before ?? "")"
        After: "\(item.after ?? "")"
        If the change still makes sense, return it as edit item(s) against the current text. If it's \
        no longer relevant, return no items.
        </task>
        """
    }
}
