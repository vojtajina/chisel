import Foundation

/// Keeping core, outline, body and title consistent. Each is compared with its text when the piece was
/// last known to be in sync (its baseline), so small edits add up until they matter.
public enum Sync {
    public static let artifacts: [Artifact] = [.core, .outline, .post, .title]

    /// The text compared for an artifact: the body without its H1 (the title is tracked on its own).
    public static func comparable(_ a: Artifact, _ text: String) -> String {
        let t = a == .post ? PostTitle.remove(from: text) : text
        return t.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func words(_ s: String) -> Int { s.split(whereSeparator: \.isWhitespace).count }

    /// Words changed (the larger of removed and added) and the longer version's length.
    public static func changedWords(_ old: String, _ new: String) -> (changed: Int, total: Int) {
        var removed = 0, added = 0
        for op in DiffEngine.wordDiff(old, new) {
            switch op {
            case .same: break
            case .removed(let s): removed += words(s)
            case .added(let s): added += words(s)
            }
        }
        return (max(removed, added), max(words(old), words(new)))
    }

    /// Whether a change is big enough to ask Claude if the rest of the piece still fits.
    public static func isSignificant(_ a: Artifact, old: String, new: String) -> Bool {
        let o = comparable(a, old), n = comparable(a, new)
        guard o != n else { return false }
        let (changed, total) = changedWords(o, n)
        let ratio = Double(changed) / Double(max(total, 1))
        switch a {
        // A one-word fix never counts; otherwise enough words, or a large enough share of a short text.
        case .core: return changed >= 3 || (changed >= 2 && ratio >= 0.25)
        case .title: return changed >= 2
        case .outline: return changed >= 8 || (changed >= 3 && ratio >= 0.15)
        case .post: return changed >= 25 || (changed >= 5 && ratio >= 0.1)
        case .blurb: return false
        }
    }
}
