import Foundation

public enum AIAction: String, CaseIterable, Sendable {
    case feedback, audience, ideas, titles, polish, simplify

    public func label(for artifact: Artifact) -> String {
        switch (self, artifact) {
        case (.feedback, _): "Feedback"
        case (.audience, _): "Audience feedback"
        case (.ideas, .post): "Ideas & angles"
        case (.ideas, .core): "Suggest core message"
        case (.ideas, .outline): "Suggest outline"
        case (.ideas, .blurb): "Suggest blurb"
        case (.titles, _), (.ideas, .title): "Suggest titles"
        case (.polish, _): "Polish"
        case (.simplify, _): "Simplify"
        }
    }

    public func applies(to artifact: Artifact) -> Bool {
        switch self {
        case .titles: artifact == .title
        case .feedback: true
        case .audience: artifact != .outline  // an outline is for the author, not readers
        case .ideas, .polish, .simplify: artifact != .title
        }
    }
}

/// Everything Claude needs to know about a post.
public struct PostContext: Sendable {
    public var texts: [Artifact: String]
    public var notes: String
    /// The author's voice, style and values (voice.md).
    public var voice: String
    /// Who the writing is for (audience.md).
    public var audience: String
    public var items: [Item]

    public init(texts: [Artifact: String], notes: String, voice: String, audience: String, items: [Item]) {
        self.texts = texts
        self.notes = notes
        self.voice = voice
        self.audience = audience
        self.items = items
    }
}

public enum Prompts {
    // MARK: Schemas

    static let itemSchema = """
    {"type":"object","properties":{\
    "kind":{"type":"string","enum":["feedback","idea","edit","title"]},\
    "artifact":{"type":"string","enum":["core","outline","post","title","blurb"]},\
    "text":{"type":"string"},"anchor":{"type":"string"},\
    "before":{"type":"string"},"after":{"type":"string"},\
    "note":{"type":"object","properties":{"good":{"type":"string"},"bad":{"type":"string"},\
    "perceived":{"type":"string"}}}},\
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

    public static let nameSchema = #"{"type":"object","properties":{"name":{"type":"string"}},"required":["name"]}"#

    public static let nameSystem = "You give drafts short working names for the author's list of posts."

    /// Asks for a working name for the post list and folder (not the published title).
    public static func namePrompt(_ ctx: PostContext) -> String {
        context(PostContext(texts: ctx.texts, notes: ctx.notes, voice: "", audience: "", items: [])) + """

        Give this draft a short, specific working name: 2–6 words, sentence case, in the draft's language, \
        no quotes and no trailing punctuation. It should tell the author at a glance what the piece is about.
        """
    }

    public static func system(_ ctx: PostContext) -> String {
        """
        You are a thoughtful, honest editor helping an author develop their own piece of writing \
        (blog posts, essays). The author's voice matters more than yours: never rewrite wholesale, keep \
        their style and their ideas, be direct and specific, and prefer a few high-value points over many \
        trivial ones. Don't flatter.

        <author_voice>
        \(ctx.voice.isEmpty ? "(not described yet)" : ctx.voice)
        </author_voice>

        <audience>
        \(ctx.audience.isEmpty ? "(not described yet)" : ctx.audience)
        </audience>

        Use these throughout. Anything you write for the author (ideas, titles, blurbs, edits) must sound \
        like them and respect their values and do/don't rules. When giving feedback, judge the piece \
        against this audience, and point out where it drifts from the author's own voice or values. \
        Never push the author toward a generic voice.

        A piece consists of artifacts: core (its core message), outline, post (the body, the actual \
        text; its first-line "# heading" is the title), title (that heading on its own, without "#"), \
        and blurb (a short announcement / hook for social media such as Nostr or X). Some may be empty.

        You answer with structured items. Item kinds:
        - feedback: a point for the author to consider. Optional "anchor": a short exact quote, copied \
        character-for-character from the target artifact, that the point refers to.
        - idea: an option for the author to pick (a hook, angle, outline, core message, blurb…). "text" \
        is the complete option itself, ready to use, with no preamble. Never use an idea item for \
        commentary or caveats; if you have a concern, make it a separate feedback item.
        - title: a title candidate for the post (artifact "title"). "text" is just the title: no "#", \
        no quotes. "note" is a quick, honest take, one short sentence each: "good" (why it works), \
        "bad" (its weakness or risk), "perceived" (how the audience would likely read or react to it).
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

    static func history(_ all: [Item]) -> String {
        let items = all.filter { $0.kind != .discussion }  // the author's own conversations aren't suggestions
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

    public static func task(_ action: AIAction, _ artifact: Artifact, selection: String? = nil) -> String {
        switch (action, artifact) {
        case (.feedback, .post):
            return """
            Give feedback on the post. The first item must be your overall verdict: is there something \
            here worth posting for this audience, and what is the core message as you read it (or the \
            strongest candidate if it's not clear yet)? Then the most important points about the argument, \
            structure, clarity, title (if there is one), opening, and audience fit. 3–8 feedback items targeting "post"; no edits.
            """
        case (.feedback, _):
            return """
            Give feedback on the \(artifact.longLabel), judged against the rest of the piece and the \
            audience. 1–5 feedback items targeting "\(artifact.rawValue)"; no edits.
            """
        case (.audience, _):
            return """
            Give audience feedback on the \(artifact.longLabel): read it as a typical member of the \
            audience described above would (if it isn't described, infer the most likely audience from the \
            piece and say who you assumed in the first item). Report their perception, not your editorial \
            opinion: their first impression, whether they'd keep reading (and where they'd lose interest), \
            what they'd misread, find unclear, already know, or push back on, what resonates, and whether \
            they'd share or reply. Phrase points from the reader's side ("A reader here would…"). \
            2–6 feedback items targeting "\(artifact.rawValue)", anchored to the text they react to where \
            possible; no edits.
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
        case (.titles, _), (.ideas, .title):
            return """
            Propose 6–8 title options for the post. Read the full body first. If the author wrote a core \
            message, every title must carry that message; otherwise use the strongest core message you find \
            in the body. A title should promise exactly what the body delivers, nothing it doesn't. Vary the \
            styles (plain, provocative, question, playful), stay in the author's voice and the body's \
            language, and avoid clickbait clichés. Items of kind "title" targeting "title", each with a \
            "note": why it's good, why it's bad, and how this audience would likely perceive it.
            """
        case (.ideas, .blurb):
            return """
            Propose 4–6 blurbs announcing this piece on social media (Nostr, X, etc.): a strong hook, \
            under 280 characters, in the author's voice, ending with the placeholder [link]. At most one \
            hashtag. Idea items targeting "blurb".
            """
        case (.polish, _):
            return """
            Polish the \(artifact.longLabel): fix typos, grammar, punctuation, and clearly clunky phrasing \
            only. Don't change meaning, voice, or structure. One edit item per distinct fix, targeting \
            "\(artifact.rawValue)". If there's nothing to fix, return no items.
            """
        case (.simplify, _):
            let scope = selection.map {
                "only this passage of the \(artifact.longLabel) (leave everything outside it untouched):\n<passage>\n\($0)\n</passage>\n"
            } ?? "the \(artifact.longLabel)."
            return """
            Simplify \(scope)
            Make it plainer and easier to read: shorter sentences, simpler words, less jargon and hedging, \
            cut redundancy and filler. Keep the meaning, the author's voice, and every point they make. \
            One edit item per change (a sentence or two at a time), targeting "\(artifact.rawValue)". \
            If it's already simple, return no items.
            """
        }
    }

    public static func actionPrompt(_ action: AIAction, _ artifact: Artifact, _ ctx: PostContext,
                                    selection: String? = nil) -> String {
        context(ctx) + "\n<task>\n" + task(action, artifact, selection: selection) + "\n</task>"
    }

    // MARK: Consistency

    public static func syncPrompt(changes: [(artifact: Artifact, before: String, after: String)],
                                  targets: [Artifact], _ ctx: PostContext) -> String {
        var s = context(ctx) + "\n<changes_since_last_in_sync>\n"
        for c in changes {
            s += "<\(c.artifact.rawValue)>\n<before>\n\(c.before.isEmpty ? "(empty)" : c.before)\n</before>\n"
            s += "<after>\n\(c.after)\n</after>\n</\(c.artifact.rawValue)>\n"
        }
        s += "</changes_since_last_in_sync>\n"
        let names = targets.map { "\"\($0.rawValue)\"" }.joined(separator: ", ")
        s += """

        <task>
        The core message, outline, body (post) and title must stay consistent with each other. The \
        author just changed some of them (above, compared with when they last agreed). First decide \
        whether the changes alter meaning or direction, not just wording. If not, return no items.

        If they do, find what in \(names) no longer fits, and propose the smallest edits that bring it in \
        line: edit items targeting those artifacts, "before" copied exactly from their current text. \
        Touch only what conflicts and keep the author's wording elsewhere. Never fill an empty artifact. \
        In the body, edit only the conflicting passages; if more than a passage would need rewriting, \
        use a feedback item anchored to it instead.

        If the body changed and now argues something different from the core message, offer both \
        directions and let the author pick: an edit to the core that matches the body, and a feedback \
        item on the body pointing to where it drifted from the core.

        Don't duplicate suggestions that are still open. Each item's "text" is a one-line reason \
        (e.g. "The core now says X; the outline still says Y").
        </task>
        """
        return s
    }

    // MARK: Threads

    static let threadRules = """
    Reply conversationally in "reply" (concise; it's a chat). Anything the author could accept (an \
    option, a suggestion, a rewrite, a title) must be an edit item they can apply: "before" copied \
    exactly from the current text of the artifact it targets, "after" its replacement. Several \
    alternatives for the same passage are separate edit items with the same "before". A title change \
    targets "title" (before = the current title, or "" if there is none). To fill an empty artifact use \
    before = "". Never use idea or title items here. If nothing is concrete enough to apply, return no items.
    """

    public static func threadOpening(item: Item, message: String, ctx: PostContext) -> String {
        var s = context(ctx)
        if item.kind == .discussion {
            s += "\n<discussion_topic>\nThe author wants to talk about the \(item.artifact.longLabel)"
            if let a = item.anchor { s += ", specifically this passage:\n\"\(a)\"\n" } else { s += ".\n" }
            s += "Edit items should target \"\(item.artifact.rawValue)\" unless the author asks about another part.\n"
            s += "</discussion_topic>\n\n\(threadRules)\n\n<author_message>\n\(message)\n</author_message>"
            return s
        }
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
