import Foundation

/// Turns a post's markdown into HTML for pasting into web editors like Substack's, which render pasted
/// HTML but not markdown. Covers what blog posts use: headings, paragraphs, lists, quotes, code, rules,
/// images, links, bold, italic, strikethrough. Obsidian-only syntax ([[links]], embeds, %%comments%%)
/// is resolved to plain text or dropped. Tables aren't supported by Substack; they pass as plain text.
public enum MarkdownHTML {
    public struct Result: Sendable {
        public var html: String
        /// Markdown with Obsidian-only syntax resolved (the plain-text fallback).
        public var markdown: String
        public var hasTable: Bool
    }

    /// The body ready for Substack: without the `# H1` (Substack has its own title field). The charset
    /// makes browsers read the clipboard as UTF-8 (curly quotes, dashes) instead of Latin-1.
    public static func forSubstack(post: String) -> Result {
        let md = clean(PostTitle.remove(from: post)).trimmingCharacters(in: .whitespacesAndNewlines)
        let (blocks, hasTable) = render(md)
        let html = #"<meta charset="utf-8">"# + "\n" + blocks.joined(separator: "\n")
        return Result(html: html, markdown: md + "\n", hasTable: hasTable)
    }

    /// Resolves Obsidian syntax: drops comments and embeds, `[[a|b]]` → b, `[[a]]` → a.
    static func clean(_ md: String) -> String {
        var s = md
        for (pattern, template) in [(#"%%[\s\S]*?%%"#, ""), (#"<!--[\s\S]*?-->"#, ""),
                                    (#"!\[\[[^\]]*\]\]"#, ""),
                                    (#"\[\[[^\]|]*\|([^\]]*)\]\]"#, "$1"), (#"\[\[([^\]]*)\]\]"#, "$1")] {
            s = s.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        return s
    }

    /// One HTML string per block.
    static func render(_ md: String) -> (blocks: [String], hasTable: Bool) {
        var out: [String] = []
        var paragraph: [String] = []
        var list: (tag: String, items: [String])?
        var quote: [String] = []
        var code: [String]?
        var hasTable = false

        func flushParagraph() {
            // Each line is a paragraph, as when pressing Return in a web editor (not markdown's joining).
            out += paragraph.map { "<p>\(inline($0))</p>" }
            paragraph = []
        }
        func flushList() {
            if let l = list { out.append("<\(l.tag)>" + l.items.map { "<li>\(inline($0))</li>" }.joined() + "</\(l.tag)>") }
            list = nil
        }
        func flushQuote() {
            if !quote.isEmpty { out.append("<blockquote>\(render(quote.joined(separator: "\n")).blocks.joined())</blockquote>") }
            quote = []
        }
        func flushAll() { flushParagraph(); flushList(); flushQuote() }
        func addItem(_ tag: String, _ text: String) {
            flushParagraph(); flushQuote()
            if list?.tag != tag { flushList(); list = (tag, []) }
            list!.items.append(text)
        }

        for raw in md.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if var c = code {
                if line.hasPrefix("```") {
                    out.append("<pre><code>\(escape(c.joined(separator: "\n")))</code></pre>")
                    code = nil
                } else { c.append(raw); code = c }
                continue
            }
            if line.hasPrefix(">") {
                flushParagraph(); flushList()
                quote.append(String(line.dropFirst()).trimmingCharacters(in: .whitespaces))
                continue
            }
            flushQuote()
            if line.isEmpty { flushParagraph(); flushList(); continue }
            if line.hasPrefix("```") { flushAll(); code = []; continue }
            if let m = line.firstMatch(of: #/^(#{1,6})\s+(.+)$/#) {
                flushAll()
                out.append("<h\(m.1.count)>\(inline(String(m.2)))</h\(m.1.count)>")
                continue
            }
            if line.wholeMatch(of: #/([-*_])(\s*\1){2,}/#) != nil { flushAll(); out.append("<hr>"); continue }
            if let m = line.firstMatch(of: #/^[-*+]\s+(.*)$/#) { addItem("ul", String(m.1)); continue }
            if let m = line.firstMatch(of: #/^\d+[.)]\s+(.*)$/#) { addItem("ol", String(m.1)); continue }
            if line.hasPrefix("|") { hasTable = true }
            if list != nil, raw.hasPrefix("  ") || raw.hasPrefix("\t") {
                // A wrapped list item.
                list!.items[list!.items.count - 1] += " " + line
                continue
            }
            flushList()
            paragraph.append(line)
        }
        if let c = code { out.append("<pre><code>\(escape(c.joined(separator: "\n")))</code></pre>") }
        flushAll()
        return (out, hasTable)
    }

    /// Inline formatting. Code spans are kept verbatim.
    static func inline(_ text: String) -> String {
        text.components(separatedBy: "`").enumerated().map { i, part in
            i % 2 == 1 ? "<code>\(escape(part))</code>" : spans(escape(part))
        }.joined()
    }

    private static func spans(_ s: String) -> String {
        var s = s
        for (pattern, template) in [
            (#"!\[([^\]]*)\]\(([^)\s]+)\)"#, #"<img src="$2" alt="$1">"#),
            (#"\[([^\]]+)\]\(([^)\s]+)\)"#, #"<a href="$2">$1</a>"#),
            (#"\*\*(.+?)\*\*"#, "<strong>$1</strong>"), (#"__(.+?)__"#, "<strong>$1</strong>"),
            (#"(?<![\w*])\*(?!\s)(.+?)(?<!\s)\*(?![\w*])"#, "<em>$1</em>"),
            (#"(?<!\w)_(?!\s)(.+?)(?<!\s)_(?!\w)"#, "<em>$1</em>"),
            (#"~~(.+?)~~"#, "<s>$1</s>"),
        ] {
            s = s.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        return s
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}
