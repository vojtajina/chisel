import Foundation

public enum AIAction: String, CaseIterable, Sendable {
    case feedback, audience, ideas, titles, polish, simplify
    /// Fact-checks the body (or a selection) on the web.
    case claims
    /// Finds sources for the selected passage on the web and links them.
    case sources

    /// A narrow, mechanical task that runs at `PostDocument.routineEffort`.
    public var isRoutine: Bool { self == .polish || self == .simplify }

    /// Searches the web; much slower than the rest.
    public var usesWeb: Bool { self == .claims || self == .sources }

    /// Works on the passage selected in the editor, if any (`sources` needs one). Titles, and ideas
    /// for a whole part (core, outline, blurb), always look at everything.
    public func usesSelection(on artifact: Artifact) -> Bool {
        switch self {
        case .titles: false
        case .ideas: artifact == .post
        default: true
        }
    }

    /// What this action may produce: Polish and Simplify only edits; the web actions only links and
    /// claim feedback.
    func allows(_ p: ProposedItem) -> Bool {
        switch self {
        case .polish, .simplify: p.kind == .edit
        case .claims, .sources:
            p.kind == .edit ? (p.after ?? "").contains("](http") : p.kind == .feedback && p.tag == .claim
        default: true
        }
    }

    /// SF Symbol for the actions bar.
    public var icon: String {
        switch self {
        case .feedback: "megaphone"  // the critique, said out loud
        case .audience: "person.2"
        case .ideas: "lightbulb"
        case .titles: "textformat"
        case .polish: "paintbrush.pointed"  // finishing touches
        case .simplify: "scissors"
        case .claims: "checkmark.shield"
        case .sources: "link.badge.plus"
        }
    }

    /// Its keyboard shortcut, as shown in the Post menu.
    public var shortcut: String? {
        switch self {
        case .feedback: "⇧⌘F"
        case .audience: "⇧⌘A"
        case .ideas: "⇧⌘I"
        case .titles: "⇧⌘T"
        case .polish: "⇧⌘P"
        case .claims: "⇧⌘K"
        case .simplify, .sources: nil
        }
    }

    /// The label when text is selected in the editor.
    public func selectionLabel(for artifact: Artifact) -> String? {
        guard usesSelection(on: artifact) else { return nil }
        return switch self {
        case .feedback: "Feedback on Selection"
        case .audience: "Audience Feedback on Selection"
        case .ideas: "Ideas for Selection"
        case .polish: "Polish Selection"
        case .simplify: "Simplify Selection"
        case .claims: "Check Claims in Selection"
        case .sources: "Find Sources for Selection"
        case .titles: nil
        }
    }

    public func label(for artifact: Artifact) -> String {
        switch (self, artifact) {
        case (.feedback, _): "Feedback"
        case (.audience, _): "Audience feedback"
        case (.ideas, .post): "Ideas & angles"
        case (.ideas, .core): "Suggest core message"
        case (.ideas, .outline): "Suggest outline"
        case (.ideas, .blurb): "Suggest blurb"
        case (.ideas, .title), (.titles, _): "Suggest titles"
        case (.polish, _): "Polish"
        case (.simplify, _): "Simplify"
        case (.claims, _): "Check Claims"
        case (.sources, _): "Find Sources"
        }
    }

    public func applies(to artifact: Artifact) -> Bool {
        switch self {
        case .titles: artifact == .title
        case .feedback: true
        case .audience: artifact != .outline  // an outline is for the author, not readers
        case .ideas, .polish, .simplify: artifact != .title
        case .claims, .sources: artifact == .post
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
    "perceived":{"type":"string"}}},\
    "tag":{"type":"string","enum":["scope","voice","claim"]},"passage":{"type":"string"},\
    "sources":{"type":"array","items":{"type":"object","properties":{"title":{"type":"string"},\
    "url":{"type":"string"}},"required":["url"]}}},\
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
        Two special kinds of feedback carry a "tag" (only when a task asks for them):
        - "scope": a passage of the body that is interesting but takes the piece beyond its core \
        message (a second argument, a detour that deserves its own post). Say why it's worth keeping \
        and why it widens this piece. "passage" is the exact text to move out: whole sentences or \
        paragraphs, copied character-for-character from the body, occurring exactly once.
        - "voice": a passage that doesn't sound like the author as described above (generic, \
        corporate, hype, or AI-sounding phrasing included). "anchor" quotes it.
        - "claim": a factual claim that is wrong, outdated, disputed or couldn't be verified. "anchor" \
        quotes it; "sources" lists the pages you relied on.
        Never use these tags for anything else. "sources" (title and url) is only for pages you \
        actually found with web search; never make up a URL.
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

    /// What was suggested before, so Claude doesn't repeat itself. Compact: the point and a short quote
    /// are enough to recognize a suggestion (full edit texts made this most of the prompt).
    static func history(_ all: [Item]) -> String {
        let items = all.filter { $0.kind != .discussion }  // the author's own conversations aren't suggestions
        func line(_ i: Item) -> String {
            var l = "- [\(i.artifact.rawValue)/\(i.kind.rawValue)] \(clip(i.text, 200))"
            if i.kind == .edit, let b = i.before, let a = i.after { l += " (\"\(clip(b, 60))\" → \"\(clip(a, 60))\")" }
            if let r = i.rejectReason, !r.isEmpty { l += " — author's reason: \(r)" }
            return l
        }
        let rejected = items.filter { $0.status == .rejected }.suffix(40)
        let todo = items.filter { $0.status == .todo }
        let open = items.filter { $0.status == .open }
        let done = items.filter { $0.status == .done }.suffix(20)
        guard !items.isEmpty else { return "" }
        var s = "<review_history>\n"
        if !rejected.isEmpty { s += "Rejected by the author (do not suggest again):\n" + rejected.map(line).joined(separator: "\n") + "\n" }
        if !todo.isEmpty { s += "Accepted, author is working on it:\n" + todo.map(line).joined(separator: "\n") + "\n" }
        if !open.isEmpty { s += "Suggested earlier, not reviewed yet:\n" + open.map(line).joined(separator: "\n") + "\n" }
        if !done.isEmpty { s += "Already addressed/applied:\n" + done.map(line).joined(separator: "\n") + "\n" }
        s += "</review_history>\n"
        return s
    }

    /// The first `n` characters on one line, with "…" if cut.
    static func clip(_ s: String, _ n: Int) -> String {
        let one = s.split(whereSeparator: \.isNewline).joined(separator: " ")
        return one.count <= n ? one : String(one.prefix(n)).trimmingCharacters(in: .whitespaces) + "…"
    }

    // MARK: Tasks

    public static func task(_ action: AIAction, _ artifact: Artifact, selection: String? = nil) -> String {
        let task = baseTask(action, artifact, selection: selection)
        guard let selection, [.feedback, .audience, .ideas, .polish].contains(action) else { return task }
        return task + """

        Limit this to this passage of the \(artifact.longLabel), which the author selected:
        <passage>
        \(selection)
        </passage>
        Read the rest only as context. Every item must be about the passage and anchored inside it; \
        leave everything outside it untouched. Scale the number of items down to fit a short passage.
        """
    }

    static func baseTask(_ action: AIAction, _ artifact: Artifact, selection: String?) -> String {
        switch (action, artifact) {
        case (.feedback, .post) where selection != nil:
            return """
            Give feedback on a passage of the post: does it serve the core message, is it clear, does it \
            earn its place, would this audience follow it? 1–4 feedback items targeting "post"; no edits.
            \(scopeRule)
            """
        case (.feedback, .post):
            return """
            Give feedback on the post. The first item must be your overall verdict: is there something \
            here worth posting for this audience, and what is the core message as you read it (or the \
            strongest candidate if it's not clear yet)? Then the most important points about the argument, \
            structure, clarity, title (if there is one), opening, and audience fit. 3–8 feedback items targeting "post"; no edits.
            \(scopeRule)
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
            possible; no edits.\(artifact == .post ? "\n" + scopeRule : "")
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
        case (.claims, _):
            let scope = selection.map { "this passage of the body:\n<passage>\n\($0)\n</passage>\n" } ?? "the body."
            return """
            Fact-check \(scope)
            Find the checkable factual claims: numbers, dates, quotes, attributions, research findings, \
            named facts. Skip opinions, arguments, predictions and the author's own experience. Verify \
            each with web search, then report only what needs the author:
            - wrong, outdated or disputed: a feedback item tagged "claim", anchored to it, saying in one \
            or two sentences what's off and what the sources say;
            - couldn't verify: a feedback item tagged "claim", anchored to it, saying so briefly;
            - correct but not linked: a link to the best source.
            \(linkRule)
            If everything checks out and is linked, return no items.
            """
        case (.sources, _):
            return """
            Find sources for this passage of the body:
            <passage>
            \(selection ?? "")
            </passage>
            Search the web for the best sources for what it says. Return 1–3 links, each on a different \
            phrase inside the passage.
            \(linkRule)
            If what it says is wrong or unsupported, return a feedback item tagged "claim" instead, \
            anchored to it, saying what the sources say.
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

    static let linkRule = """
    A link is an edit that wraps an exact short phrase of the body in an inline markdown link without \
    changing its words: "before" the phrase (occurring exactly once, not already inside a link), \
    "after" "[phrase](url)", "text" the source's name, "sources" that page. Prefer primary sources (the \
    study, the official page, the original quote) over articles about them.
    """

    /// Asks feedback to point out real detours from the core message.
    static let scopeRule = """
    If a passage is a real detour from the core message (interesting, but it widens the piece into a \
    second topic), add a feedback item tagged "scope" with its "passage". Use this rarely: only for \
    detours a reader would notice, never for a sentence of colour. Judge scope by the core message if \
    written, otherwise by the body's main thread.
    """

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

    // MARK: Readiness

    public static let worthSchema = """
    {"type":"object","properties":{"pass":{"type":"boolean"},"reason":{"type":"string"},\
    "questions":{"type":"array","items":{"type":"string"}}},"required":["pass","reason","questions"]}
    """

    /// Is the pinned core message worth a post for this audience?
    public static func worthPrompt(_ ctx: PostContext) -> String {
        let core = ctx.texts[.core, default: ""].trimmingCharacters(in: .whitespacesAndNewlines)
        return """
        <core_message>
        \(core)
        </core_message>

        <task>
        The author pinned this as the core message of a post. Judge whether it's worth sharing with the \
        audience described above. It passes if it is:
        - non-obvious: not a truism this audience already agrees with;
        - specific: a claim someone could disagree with, not a topic;
        - earned: it carries the author's own angle, experience or evidence;
        - valuable: a reader would come away thinking, doing or feeling something new.
        A simple idea told from real experience can pass; be fair, not harsh. "reason" is one sentence. \
        If it doesn't pass, "questions" has 1–3 short sharpening questions that push the author to dig \
        into their own idea (e.g. "What did you find that others miss?"). Never propose a different \
        core message or write one for them. If it passes, "questions" is empty.
        </task>
        """
    }

    public static let readySchema = """
    {"type":"object","properties":{\
    "verdict":{"type":"string","enum":["ship","not yet"]},"summary":{"type":"string"},\
    "delivers":{"type":"object","properties":{"pass":{"type":"boolean"},"reason":{"type":"string"}},"required":["pass","reason"]},\
    "voice":{"type":"object","properties":{"pass":{"type":"boolean"},"reason":{"type":"string"}},"required":["pass","reason"]},\
    "items":{"type":"array","items":\(itemSchema)}},\
    "required":["verdict","summary","delivers","voice","items"]}
    """

    /// The editor's verdict: is the post ready to ship?
    public static func readyPrompt(_ ctx: PostContext, checkVoice: Bool) -> String {
        context(ctx) + """

        <task>
        Act as the author's editor deciding whether this post is ready to ship. The goal is a finished, \
        authentic post, not a perfect one: a post that says its one thing clearly, in the author's \
        voice, is ready even if it could be polished forever.

        - "delivers": does the body deliver the core message (or, if the core is empty, a clear single \
        point)? One-sentence "reason".
        - "voice": \(checkVoice ? "does the body sound like the author as described in their voice notes? One-sentence \"reason\". For each passage that doesn't, add a feedback item tagged \"voice\" targeting \"post\", anchored to it." : "voice isn't described; set pass true and reason \"(not described)\".")
        - "verdict": "ship" or "not yet"; "summary": one or two plain sentences to the author. If it's \
        ready, say so plainly and tell them to ship it.
        - "items": if not ready, at most 3 feedback items naming what stands in the way (anchored where \
        possible), most important first. Add a "scope" item for any real detour from the core message, \
        with its "passage". Don't raise minor polish, and don't repeat open or rejected items. No edits.
        </task>
        """
    }

    /// After a passage was cut, asks for at most one small edit if the text around the cut no longer flows.
    public static func seamPrompt(post: String, removed: String, _ ctx: PostContext) -> String {
        """
        <body>
        \(post)
        </body>

        <removed_passage>
        \(removed)
        </removed_passage>

        <task>
        The author just moved the passage above out of this body into a separate post. Check whether \
        the text around where it was still reads smoothly (a dangling reference, a missing transition). \
        If it does, return no items. If not, return one small edit item targeting "post" that fixes \
        the seam: "before" an exact, unique substring of the body near the cut, "after" its \
        replacement, "text" a one-line reason. Change as few words as possible and keep the author's \
        wording. Never reintroduce the removed content.
        </task>
        """
    }

    // MARK: Fixes

    /// Asks for alternative edits that each resolve a feedback item on their own.
    public static func fixesPrompt(_ item: Item, _ ctx: PostContext) -> String {
        var anchor = item.anchor.map { "\nReferring to: \"\($0)\"" } ?? ""
        for s in item.sources ?? [] { anchor += "\nSource: \(s.title.map { "\($0) " } ?? "")\(s.url)" }
        return context(ctx) + """

        <feedback>
        \(item.text)\(anchor)
        </feedback>

        <task>
        The author agrees with this feedback on the \(item.artifact.longLabel) and wants concrete ways to \
        resolve it. Propose exactly \(PostDocument.fixCount) alternative fixes, each a single edit item \
        targeting "\(item.artifact.rawValue)" that resolves the feedback on its own: "before" an exact \
        verbatim substring of the current \(item.artifact.longLabel) occurring exactly once (it may span \
        consecutive paragraphs if the fix needs it), "after" its replacement, "text" a few words naming \
        the approach (e.g. "Cut the aside", "Lead with the example"). Make the fixes genuinely different \
        approaches, each as small as it can be. Keep the author's voice and their wording outside what \
        must change. Never add ideas or claims the author didn't make.
        </task>
        """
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
