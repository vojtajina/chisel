import AppKit
import SwiftUI
import WriterCore

/// The writing surface: an always-editable NSTextView with light markdown styling, AI feedback shown as
/// underlines/highlights, autosave, and live adoption of changes made elsewhere (Obsidian, applied AI edits).
struct WriterTextView: NSViewRepresentable {
    let doc: PostDocument
    let artifact: Artifact
    let decorations: [Item]
    let selectedId: String?
    /// Changes when the side panel asks to bring the selected item's text into view.
    var revealRequest = 0
    let placeholder: String
    let maxWidth: CGFloat
    let onSelectItem: (String) -> Void
    /// Reports the selected text (nil when the selection is empty).
    var onSelectionChange: (String?) -> Void = { _ in }
    /// An edit to show inline as a diff while it's hovered in the side panel. Display only: nothing is saved.
    var preview: Item?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder

        let tv = WriterNSTextView()
        tv.columnWidth = maxWidth
        tv.placeholder = placeholder
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.isContinuousSpellCheckingEnabled = false  // no red underlines on names; Polish catches typos
        tv.isGrammarCheckingEnabled = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.drawsBackground = false
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.minSize = .zero
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        tv.textContainer?.widthTracksTextView = true
        tv.textContainer?.lineFragmentPadding = 0
        tv.typingAttributes = Styler.base
        tv.delegate = context.coordinator
        tv.onClickItem = { id in context.coordinator.parent.onSelectItem(id) }

        let text = doc.text(artifact)
        tv.string = text
        context.coordinator.saved = text
        context.coordinator.textView = tv
        context.coordinator.restyle()
        tv.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))

        scroll.documentView = tv
        DispatchQueue.main.async {
            tv.window?.makeFirstResponder(tv)
            if text.isEmpty == false { tv.scrollToBeginningOfDocument(nil) }
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let c = context.coordinator
        c.parent = self
        c.updatePreview()
        c.adoptDiskTextIfNeeded()
        c.restyle()
        c.revealSelectionIfNeeded()
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        coordinator.flush()
        coordinator.parent.onSelectionChange(nil)
    }

    // MARK: Coordinator

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: WriterTextView
        weak var textView: WriterNSTextView?
        /// What's on disk as far as this view knows.
        var saved = ""
        private var pendingSave: Task<Void, Never>?
        private var lastReveal: Int?
        /// The edit shown as a diff right now, and what to put back afterwards.
        private var previewing: String?
        private var beforePreview: (selection: [NSValue], scroll: NSPoint)?
        /// What the text was last styled for. A full restyle re-lays out the whole document, and SwiftUI
        /// updates the view for unrelated reasons (hovering the side panel, spinners), so unchanged input skips it.
        private var styled: (text: String, decorations: [Item], selectedId: String?)?

        init(_ parent: WriterTextView) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            restyle()
            textView?.needsDisplay = true  // placeholder
            guard let text = textView?.string, text != saved else { return }
            pendingSave?.cancel()
            pendingSave = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
                self?.save(text)
            }
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard previewing == nil, let tv = textView else { return }
            let range = tv.selectedRange()
            let text = (tv.string as NSString).substring(with: range)
            // An AI action on the selection needs the text it quotes to be saved.
            if range.length > 0 { flush() }
            parent.onSelectionChange(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text)
        }

        /// The title is one line: Return doesn't add another.
        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            parent.artifact == .title && selector == #selector(NSResponder.insertNewline(_:))
        }

        func flush() {
            guard previewing == nil else { return }  // never save a preview
            pendingSave?.cancel()
            if let text = textView?.string, text != saved { save(text) }
        }

        private func save(_ text: String) {
            saved = text
            parent.doc.setText(text, for: parent.artifact)
        }

        /// The file changed elsewhere. Take it unless the user has unsaved typing;
        /// replace only the changed span so the caret stays put and ⌘Z can undo it.
        func adoptDiskTextIfNeeded() {
            guard let tv = textView else { return }
            let disk = parent.doc.text(parent.artifact)
            guard disk != saved else { return }
            defer { saved = disk }
            guard tv.string == saved else {
                Log.write("editor: \(parent.artifact.rawValue) changed on disk while typing; keeping the typed text")
                return
            }
            Log.write("editor: adopt \(parent.artifact.rawValue) from disk (\(tv.string.count) → \(disk.count) chars)")
            let old = tv.string as NSString, new = disk as NSString
            var prefix = 0
            while prefix < old.length, prefix < new.length,
                  old.character(at: prefix) == new.character(at: prefix) { prefix += 1 }
            var suffix = 0
            while suffix < old.length - prefix, suffix < new.length - prefix,
                  old.character(at: old.length - 1 - suffix) == new.character(at: new.length - 1 - suffix) { suffix += 1 }
            let range = NSRange(location: prefix, length: old.length - prefix - suffix)
            let replacement = new.substring(with: NSRange(location: prefix, length: new.length - prefix - suffix))
            if tv.shouldChangeText(in: range, replacementString: replacement) {
                tv.textStorage?.replaceCharacters(in: range, with: replacement)
                tv.didChangeText()
            }
        }

        func restyle() {
            guard previewing == nil, let tv = textView, let storage = tv.textStorage else { return }
            if let s = styled, s.text == tv.string, s.decorations == parent.decorations, s.selectedId == parent.selectedId {
                return
            }
            styled = (tv.string, parent.decorations, parent.selectedId)
            Styler.apply(to: storage, artifact: parent.artifact, decorations: parent.decorations,
                         selectedId: parent.selectedId)
            tv.typingAttributes = Styler.base
        }

        // MARK: Preview

        func updatePreview() {
            let want = parent.preview
            guard want?.id != previewing else { return }
            if previewing != nil { endPreview() }
            if let want { beginPreview(want) }
        }

        /// Shows the edit in place: removed words struck through in red, added words in green.
        private func beginPreview(_ item: Item) {
            flush()
            guard let tv = textView, let storage = tv.textStorage, let clip = tv.enclosingScrollView?.contentView,
                  tv.string == saved else { return }
            let before = item.before ?? "", after = item.after ?? ""
            guard DiffEngine.canApply(before: before, to: tv.string) else {
                Log.write("editor: can't preview \(item.id.prefix(8)), its text isn't in the editor")
                return
            }
            let range = before.isEmpty ? NSRange(location: 0, length: 0) : (tv.string as NSString).range(of: before)

            beforePreview = (tv.selectedRanges, clip.bounds.origin)
            previewing = item.id
            styled = nil
            tv.isEditable = false

            // The plain styled text, without the other suggestions' highlights.
            Styler.apply(to: storage, artifact: parent.artifact, decorations: [], selectedId: nil)
            let attrs = storage.length > 0
                ? storage.attributes(at: min(range.location, storage.length - 1), effectiveRange: nil) : Styler.base
            let diff = NSMutableAttributedString()
            for op in DiffEngine.wordDiff(before, after) {
                var a = attrs
                switch op {
                case .same: break
                case .removed:
                    a[.foregroundColor] = NSColor.systemRed
                    a[.backgroundColor] = NSColor.systemRed.withAlphaComponent(0.12)
                    a[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                    a[.strikethroughColor] = NSColor.systemRed.withAlphaComponent(0.7)
                case .added:
                    a[.foregroundColor] = NSColor.systemGreen.blended(withFraction: 0.35, of: .labelColor) ?? .systemGreen
                    a[.backgroundColor] = NSColor.systemGreen.withAlphaComponent(0.16)
                }
                diff.append(NSAttributedString(string: op.text, attributes: a))
            }
            // Not through shouldChangeText: no undo entry, no textDidChange, nothing saved.
            storage.replaceCharacters(in: range, with: diff)
            tv.setSelectedRange(NSRange(location: range.location, length: 0))
            tv.scrollRangeToVisible(NSRange(location: range.location, length: diff.length))
        }

        /// Puts the real text back. If the edit was applied meanwhile, adoptDiskTextIfNeeded then brings
        /// it in as a normal change (so ⌘Z undoes it).
        private func endPreview() {
            guard let tv = textView, let storage = tv.textStorage else { previewing = nil; return }
            storage.setAttributedString(NSAttributedString(string: saved, attributes: Styler.base))
            previewing = nil
            tv.isEditable = true
            if let b = beforePreview {
                let length = storage.length
                let kept = b.selection.filter { NSMaxRange($0.rangeValue) <= length }
                tv.selectedRanges = kept.isEmpty ? [NSValue(range: NSRange(location: length, length: 0))] : kept
                if let clip = tv.enclosingScrollView?.contentView {
                    clip.setBoundsOrigin(b.scroll)
                    tv.enclosingScrollView?.reflectScrolledClipView(clip)
                }
            }
            beforePreview = nil
            restyle()
        }

        /// Clicking an item in the side panel centers its text in the editor and flashes it.
        func revealSelectionIfNeeded() {
            guard parent.revealRequest != lastReveal else { return }
            let first = lastReveal == nil
            lastReveal = parent.revealRequest
            // A view created by switching tabs to the item isn't laid out yet; reveal on the next turn.
            if first {
                guard parent.revealRequest > 0 else { return }
                DispatchQueue.main.async { [weak self] in self?.reveal() }
            } else {
                reveal()
            }
        }

        private func reveal() {
            guard let id = parent.selectedId, let tv = textView, let item = parent.doc.item(id),
                  item.artifact == parent.artifact,
                  let range = Styler.range(of: item, in: tv.string),
                  let lm = tv.layoutManager, let container = tv.textContainer,
                  let clip = tv.enclosingScrollView?.contentView else { return }
            lm.ensureLayout(for: container)
            let glyphs = lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            var rect = lm.boundingRect(forGlyphRange: glyphs, in: container)
            rect.origin.y += tv.textContainerOrigin.y
            let y = max(0, min(rect.midY - clip.bounds.height / 2, tv.frame.height - clip.bounds.height))
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.2
                clip.animator().setBoundsOrigin(NSPoint(x: 0, y: y))
            } completionHandler: {
                tv.enclosingScrollView?.reflectScrolledClipView(clip)
                tv.showFindIndicator(for: range)
            }
        }
    }
}

// MARK: - Text view

final class WriterNSTextView: NSTextView {
    var columnWidth: CGFloat = 660
    var placeholder = ""
    var onClickItem: ((String) -> Void)?

    /// Keep a centered column with generous margins.
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        let inset = max(40, (newSize.width - columnWidth) / 2)
        if textContainerInset.width != inset {
            textContainerInset = NSSize(width: inset, height: 48)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !placeholder.isEmpty else { return }
        var attrs = Styler.base
        attrs[.foregroundColor] = NSColor.tertiaryLabelColor
        let origin = textContainerOrigin
        (placeholder as NSString).draw(
            in: NSRect(x: origin.x, y: origin.y, width: bounds.width - origin.x * 2, height: 200),
            withAttributes: attrs)
    }

    /// Clicking underlined/highlighted text also selects that item in the side panel.
    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        guard event.clickCount == 1, selectedRange().length == 0, let storage = textStorage else { return }
        let index = selectedRange().location
        for i in [index, index - 1] where i >= 0 && i < storage.length {
            if let id = storage.attribute(.writerItem, at: i, effectiveRange: nil) as? String {
                onClickItem?(id)
                return
            }
        }
    }
}

extension NSAttributedString.Key {
    static let writerItem = NSAttributedString.Key("writerItem")
}

// MARK: - Styling

@MainActor
enum Styler {
    static func serif(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        let f = NSFont.systemFont(ofSize: size, weight: weight)
        return f.fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: size) } ?? f
    }

    static let paragraph: NSParagraphStyle = {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = 6
        p.paragraphSpacing = 10
        return p
    }()

    static var base: [NSAttributedString.Key: Any] {
        [.font: serif(17.5), .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph]
    }

    static func apply(to storage: NSTextStorage, artifact: Artifact, decorations: [Item], selectedId: String?) {
        let string = storage.string as NSString
        let full = NSRange(location: 0, length: string.length)
        storage.beginEditing()
        storage.setAttributes(base, range: full)
        if artifact == .title {
            storage.addAttribute(.font, value: serif(32, .semibold), range: full)
        }

        // Markdown, line by line.
        var inFence = false
        var seenContent = false
        var location = artifact == .title ? string.length : 0  // the title is plain text
        while location < string.length {
            let lineRange = string.lineRange(for: NSRange(location: location, length: 0))
            let line = string.substring(with: lineRange)
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            defer {
                location = NSMaxRange(lineRange)
                if !trimmed.isEmpty { seenContent = true }
            }
            if trimmed.hasPrefix("```") {
                inFence.toggle()
                storage.addAttributes([.font: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular),
                                       .foregroundColor: NSColor.tertiaryLabelColor], range: lineRange)
                continue
            }
            if inFence {
                storage.addAttributes([.font: NSFont.monospacedSystemFont(ofSize: 14, weight: .regular),
                                       .foregroundColor: NSColor.secondaryLabelColor], range: lineRange)
                continue
            }
            let level = trimmed.prefix(while: { $0 == "#" }).count
            if level > 0, level <= 6, trimmed.dropFirst(level).first == " " {
                let isTitle = artifact == .post && level == 1 && !seenContent
                let size: CGFloat = isTitle ? 32 : [26, 22, 19, 18, 17.5, 17.5][level - 1]
                storage.addAttribute(.font, value: serif(size, .semibold), range: lineRange)
                let leading = line.prefix(while: { $0 == " " }).utf16.count
                storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor,
                                     range: NSRange(location: lineRange.location + leading, length: level + 1))
                if isTitle {
                    let p = NSMutableParagraphStyle()
                    p.paragraphSpacing = 18
                    storage.addAttribute(.paragraphStyle, value: p, range: lineRange)
                }
                continue
            }
            if trimmed.hasPrefix(">") {
                storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: lineRange)
                continue
            }
            if let marker = ["- ", "* ", "+ "].first(where: { trimmed.hasPrefix($0) }) {
                let leading = line.prefix(while: { $0 == " " || $0 == "\t" }).utf16.count
                storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor,
                                     range: NSRange(location: lineRange.location + leading, length: marker.utf16.count))
            }
        }

        // AI items.
        for item in decorations {
            guard let range = range(of: item, in: storage.string) else { continue }
            let selected = item.id == selectedId
            var attrs: [NSAttributedString.Key: Any] = [.writerItem: item.id]
            if item.isFlagged {
                // Must-fix: a solid red underline, whatever the kind.
                attrs[.underlineStyle] = NSUnderlineStyle.thick.rawValue
                attrs[.underlineColor] = NSColor.systemRed
                attrs[.backgroundColor] = NSColor.systemRed.withAlphaComponent(selected ? 0.24 : 0.12)
                attrs[.toolTip] = item.kind == .edit ? "Must fix. Suggested: \(item.after ?? "")\n\(item.text)" : "Must fix: \(item.text)"
            } else if item.kind == .edit {
                attrs[.backgroundColor] = NSColor.systemRed.withAlphaComponent(selected ? 0.22 : 0.1)
                attrs[.toolTip] = "Suggested: \(item.after ?? "")\n\(item.text)"
            } else {
                attrs[.underlineStyle] = NSUnderlineStyle.single.union(.patternDot).rawValue
                attrs[.underlineColor] = NSColor.systemOrange
                attrs[.backgroundColor] = NSColor.systemOrange.withAlphaComponent(selected ? 0.22 : 0.07)
                attrs[.toolTip] = item.text
            }
            storage.addAttributes(attrs, range: range)
        }
        storage.endEditing()
    }

    static func range(of item: Item, in string: String) -> NSRange? {
        let needle = item.kind == .edit ? (item.before ?? "") : (item.anchor ?? "")
        guard !needle.isEmpty else { return nil }
        let r = (string as NSString).range(of: needle)
        return r.location == NSNotFound ? nil : r
    }
}
