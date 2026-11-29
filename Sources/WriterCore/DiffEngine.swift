import Foundation

public enum DiffOp: Equatable, Sendable {
    case same(String)
    case removed(String)
    case added(String)

    public var text: String {
        switch self {
        case .same(let s), .removed(let s), .added(let s): s
        }
    }
}

public enum ApplyError: Error, Equatable, Sendable {
    /// `before` no longer occurs in the file (the author edited it).
    case notFound
    /// `before` occurs more than once, so the target is ambiguous.
    case ambiguous
}

public enum DiffEngine {
    // MARK: Apply

    /// Replaces the single occurrence of `before` with `after`.
    /// An empty `before` is only valid against an empty (whitespace-only) document.
    public static func apply(before: String, after: String, to content: String) throws -> String {
        if before.isEmpty {
            guard content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ApplyError.notFound }
            return after
        }
        let ranges = content.ranges(of: before)
        guard let first = ranges.first else { throw ApplyError.notFound }
        guard ranges.count == 1 else { throw ApplyError.ambiguous }
        return content.replacingCharacters(in: first, with: after)
    }

    /// Whether an edit would still apply cleanly.
    public static func canApply(before: String, to content: String) -> Bool {
        (try? apply(before: before, after: "", to: content)) != nil
    }

    // MARK: Diff

    /// Word-level diff for displaying edits inline.
    public static func wordDiff(_ a: String, _ b: String) -> [DiffOp] {
        diff(tokenize(a), tokenize(b))
    }

    /// Line-level diff for comparing whole-file versions.
    public static func lineDiff(_ a: String, _ b: String) -> [DiffOp] {
        diff(lines(a), lines(b))
    }

    /// Splits into word runs, whitespace runs and single punctuation characters.
    public static func tokenize(_ s: String) -> [String] {
        enum Cls { case word, space, other }
        func cls(_ c: Character) -> Cls {
            if c.isLetter || c.isNumber || c == "'" || c == "’" { return .word }
            if c.isWhitespace { return .space }
            return .other
        }
        var tokens: [String] = []
        var current = ""
        var currentCls: Cls?
        for c in s {
            let k = cls(c)
            if k == .other {
                if !current.isEmpty { tokens.append(current) }
                tokens.append(String(c))
                current = ""
                currentCls = nil
            } else if k == currentCls {
                current.append(c)
            } else {
                if !current.isEmpty { tokens.append(current) }
                current = String(c)
                currentCls = k
            }
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }

    static func lines(_ s: String) -> [String] {
        var out: [String] = []
        var current = ""
        for c in s {
            current.append(c)
            if c == "\n" {
                out.append(current)
                current = ""
            }
        }
        if !current.isEmpty { out.append(current) }
        return out
    }

    /// LCS diff of two token sequences, with adjacent ops of the same type merged.
    public static func diff(_ a: [String], _ b: [String]) -> [DiffOp] {
        // Trim common prefix/suffix to keep the DP table small.
        var prefix = 0
        while prefix < a.count, prefix < b.count, a[prefix] == b[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < a.count - prefix, suffix < b.count - prefix,
              a[a.count - 1 - suffix] == b[b.count - 1 - suffix] { suffix += 1 }
        let am = Array(a[prefix..<(a.count - suffix)])
        let bm = Array(b[prefix..<(b.count - suffix)])

        var ops: [DiffOp] = []
        if prefix > 0 { ops.append(.same(a[0..<prefix].joined())) }

        let n = am.count, m = bm.count
        if n == 0 || m == 0 || n * m > 6_000_000 {
            // Nothing in common to find (or too big): plain replace.
            if n > 0 { ops.append(.removed(am.joined())) }
            if m > 0 { ops.append(.added(bm.joined())) }
        } else {
            // dp[i][j] = LCS length of am[i...] and bm[j...]
            var dp = [Int32](repeating: 0, count: (n + 1) * (m + 1))
            let w = m + 1
            for i in stride(from: n - 1, through: 0, by: -1) {
                for j in stride(from: m - 1, through: 0, by: -1) {
                    dp[i * w + j] = am[i] == bm[j]
                        ? dp[(i + 1) * w + j + 1] + 1
                        : max(dp[(i + 1) * w + j], dp[i * w + j + 1])
                }
            }
            var i = 0, j = 0
            while i < n || j < m {
                if i < n, j < m, am[i] == bm[j] {
                    ops.append(.same(am[i])); i += 1; j += 1
                } else if j < m, i == n || dp[i * w + j + 1] >= dp[(i + 1) * w + j] {
                    ops.append(.added(bm[j])); j += 1
                } else {
                    ops.append(.removed(am[i])); i += 1
                }
            }
        }

        if suffix > 0 { ops.append(.same(a[(a.count - suffix)...].joined())) }
        return merge(ops)
    }

    static func merge(_ ops: [DiffOp]) -> [DiffOp] {
        var out: [DiffOp] = []
        for op in ops where !op.text.isEmpty {
            switch (out.last, op) {
            case (.same(let x)?, .same(let y)): out[out.count - 1] = .same(x + y)
            case (.removed(let x)?, .removed(let y)): out[out.count - 1] = .removed(x + y)
            case (.added(let x)?, .added(let y)): out[out.count - 1] = .added(x + y)
            default: out.append(op)
            }
        }
        // Readability: a lone whitespace "same" between changes reads better folded into them.
        return foldTinyCommon(out)
    }

    private static func foldTinyCommon(_ ops: [DiffOp]) -> [DiffOp] {
        guard ops.count >= 3 else { return ops }
        var removed = "", added = ""
        var out: [DiffOp] = []
        func flush() {
            if !removed.isEmpty { out.append(.removed(removed)) }
            if !added.isEmpty { out.append(.added(added)) }
            removed = ""; added = ""
        }
        for (idx, op) in ops.enumerated() {
            switch op {
            case .removed(let s): removed += s
            case .added(let s): added += s
            case .same(let s):
                let betweenChanges = idx > 0 && idx < ops.count - 1 && (!removed.isEmpty || !added.isEmpty)
                if betweenChanges, s.allSatisfy(\.isWhitespace), s.count <= 2 {
                    removed += s; added += s
                } else {
                    flush()
                    out.append(op)
                }
            }
        }
        flush()
        return out
    }
}
