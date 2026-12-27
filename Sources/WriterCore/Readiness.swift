import Foundation

/// What "done" means for a post: a short list of checks, shown in the status bar.
/// Most are computed locally; "worth sharing", "delivers" and "voice" come from Claude's verdicts,
/// which go out of date once the text they judged changes significantly.
public enum ReadinessCheck: String, CaseIterable, Sendable {
    case corePinned, worthSharing, written, delivers, flagged, voice, length

    public var title: String {
        switch self {
        case .corePinned: "Core message is yours"
        case .worthSharing: "Core is worth sharing"
        case .written: "Body and title"
        case .delivers: "Body delivers the core"
        case .flagged: "Nothing you flagged"
        case .voice: "Sounds like you"
        case .length: "Length"
        }
    }
}

public enum CheckState: Equatable, Sendable {
    case pass, fail
    /// Not known yet: waiting on another check, or Claude hasn't judged the current text.
    case pending
    /// Doesn't apply to this post (no length range set, no voice described).
    case off
}

public struct CheckResult: Identifiable, Equatable, Sendable {
    public var check: ReadinessCheck
    public var state: CheckState
    /// What it means for this post, or what to do next.
    public var detail: String
    public var questions: [String] = []
    /// A failing Claude verdict the author can overrule.
    public var canOverride = false
    public var id: String { check.rawValue }
}

/// Target length for a persona's posts, written in voice.md or audience.md as "Length: 800–1500 words".
public struct LengthRange: Equatable, Sendable {
    public var min: Int
    public var max: Int

    public init(min: Int, max: Int) {
        self.min = min
        self.max = max
    }

    public static func parse(_ text: String) -> LengthRange? {
        let pattern = #"(?im)^[\s*_-]*(?:target\s+)?length\s*:?[\s*_]*(\d[\d,]*)\s*(?:-|–|—|to)\s*(\d[\d,]*)\s*words"#
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let r1 = Range(m.range(at: 1), in: text), let r2 = Range(m.range(at: 2), in: text),
              let a = Int(text[r1].replacingOccurrences(of: ",", with: "")),
              let b = Int(text[r2].replacingOccurrences(of: ",", with: "")), a <= b else { return nil }
        return LengthRange(min: a, max: b)
    }
}

/// The inputs readiness is computed from, so it can be tested without a document.
public struct ReadinessInput: Sendable {
    public var texts: [Artifact: String]
    public var meta: PostMeta
    public var items: [Item]
    public var voiceDescribed: Bool
    public var length: LengthRange?

    public init(texts: [Artifact: String], meta: PostMeta, items: [Item], voiceDescribed: Bool, length: LengthRange?) {
        self.texts = texts
        self.meta = meta
        self.items = items
        self.voiceDescribed = voiceDescribed
        self.length = length
    }
}

public enum Readiness {
    /// Basis texts for a verdict on these artifacts, as stored with it.
    public static func basis(_ artifacts: [Artifact], _ texts: [Artifact: String]) -> [String: String] {
        Dictionary(uniqueKeysWithValues: artifacts.map { ($0.rawValue, Sync.comparable($0, texts[$0, default: ""])) })
    }

    /// Whether a verdict still describes the current text (no significant change since).
    public static func isCurrent(_ v: Verdict, _ texts: [Artifact: String]) -> Bool {
        v.basis.allSatisfy { key, old in
            guard let a = Artifact(rawValue: key) else { return true }
            return !Sync.isSignificant(a, old: old, new: texts[a, default: ""])
        }
    }

    public static func isCorePinned(_ meta: PostMeta, core: String) -> Bool {
        guard let pin = meta.pinnedCore, !Sync.comparable(.core, core).isEmpty else { return false }
        return !Sync.isSignificant(.core, old: pin, new: core)
    }

    public static func bodyWords(_ post: String) -> Int {
        PostName.wordCount(PostTitle.remove(from: post))
    }

    public static func evaluate(_ input: ReadinessInput) -> [CheckResult] {
        let texts = input.texts
        let core = texts[.core, default: ""]
        let post = texts[.post, default: ""]
        let pinned = isCorePinned(input.meta, core: core)
        let verdicts = input.meta.verdicts ?? [:]
        func verdict(_ c: ReadinessCheck) -> Verdict? {
            verdicts[c.rawValue].flatMap { isCurrent($0, texts) ? $0 : nil }
        }
        var out: [CheckResult] = []

        // Core pinned
        if Sync.comparable(.core, core).isEmpty {
            out.append(.init(check: .corePinned, state: .fail, detail: "Write the one thing a reader should take away, then pin it."))
        } else if pinned {
            out.append(.init(check: .corePinned, state: .pass, detail: "Pinned. A significant edit unpins it."))
        } else if input.meta.pinnedCore != nil {
            out.append(.init(check: .corePinned, state: .fail, detail: "The core changed since you pinned it. Pin it again when it says what you mean."))
        } else {
            out.append(.init(check: .corePinned, state: .fail, detail: "Pin the core when it says what you mean."))
        }

        // Worth sharing
        if !pinned {
            out.append(.init(check: .worthSharing, state: .pending, detail: "Checked once you pin the core."))
        } else if let v = verdict(.worthSharing) {
            if v.passes {
                out.append(.init(check: .worthSharing, state: .pass,
                                 detail: v.overridden == true ? "You decided it's worth it." : v.reason))
            } else {
                out.append(.init(check: .worthSharing, state: .fail, detail: v.reason, questions: v.questions ?? [],
                                 canOverride: true))
            }
        } else {
            out.append(.init(check: .worthSharing, state: .pending, detail: "Not checked yet."))
        }

        // Body and title
        let words = bodyWords(post)
        let title = PostTitle.extract(post)
        switch (words > 0, title != nil) {
        case (true, true): out.append(.init(check: .written, state: .pass, detail: "\(words) words, titled “\(title!)”."))
        case (false, true): out.append(.init(check: .written, state: .fail, detail: "The body is empty."))
        case (true, false): out.append(.init(check: .written, state: .fail, detail: "No title yet."))
        case (false, false): out.append(.init(check: .written, state: .fail, detail: "Write the body and give it a title."))
        }

        // Delivers the core
        let syncOpen = input.items.filter { $0.fromSync == true && $0.isActive && $0.parentId == nil }.count
        if Sync.comparable(.core, core).isEmpty || words == 0 {
            out.append(.init(check: .delivers, state: .pending, detail: "Needs a core message and a body."))
        } else if syncOpen > 0 {
            out.append(.init(check: .delivers, state: .fail,
                             detail: "\(syncOpen) consistency proposal\(syncOpen == 1 ? "" : "s") to review."))
        } else if let v = verdict(.delivers) {
            out.append(.init(check: .delivers, state: v.passes ? .pass : .fail, detail: v.reason, canOverride: !v.passes))
        } else {
            out.append(.init(check: .delivers, state: .pending, detail: "Not checked since the last big change. Ask “Is it ready?”"))
        }

        // Flagged
        let flagged = input.items.filter { $0.isFlagged && $0.isActive }.count
        out.append(.init(check: .flagged, state: flagged == 0 ? .pass : .fail,
                         detail: flagged == 0 ? "Nothing marked must-fix." : "\(flagged) flagged item\(flagged == 1 ? "" : "s") left."))

        // Voice
        let voiceOpen = input.items.filter { $0.tag == .voice && $0.isActive }.count
        if !input.voiceDescribed {
            out.append(.init(check: .voice, state: .off, detail: "Describe your voice in voice.md to turn this on."))
        } else if words == 0 {
            out.append(.init(check: .voice, state: .pending, detail: "Needs a body."))
        } else if voiceOpen > 0 {
            out.append(.init(check: .voice, state: .fail,
                             detail: "\(voiceOpen) passage\(voiceOpen == 1 ? "" : "s") that may not sound like you."))
        } else if let v = verdict(.voice) {
            // Once its flagged passages are dealt with, the author has decided.
            out.append(.init(check: .voice, state: .pass, detail: v.pass ? v.reason : "You went through the passages it raised."))
        } else {
            out.append(.init(check: .voice, state: .pending, detail: "Not checked since the last big change. Ask “Is it ready?”"))
        }

        // Length
        if let r = input.length {
            let ok = words >= r.min && words <= r.max
            out.append(.init(check: .length, state: ok ? .pass : .fail,
                             detail: "\(words) words; this persona aims for \(r.min)–\(r.max)."))
        } else {
            out.append(.init(check: .length, state: .off,
                             detail: "Add a line like “Length: 800–1500 words” to voice.md or audience.md to turn this on."))
        }
        return out
    }

    /// Every check that applies passes.
    public static func isReady(_ results: [CheckResult]) -> Bool {
        results.allSatisfy { $0.state == .pass || $0.state == .off }
    }
}
