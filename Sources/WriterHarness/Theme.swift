import AppKit
import SwiftUI

/// The few styles the app's chrome uses, so everything outside the editor looks the same.
enum Theme {
    /// Item text, tabs, menus, messages.
    static let font = Font.system(size: 13)
    /// Secondary lines: reasons, quotes, counts, the status bar.
    static let small = Font.system(size: 11)
    static let corner: CGFloat = 8
    /// "Something is waiting" (tabs, the side panel button).
    static let badge = Color.accentColor
}

/// An icon-only button with a soft rounded hover, like toolbar buttons in Apple's apps. Describe what
/// it does with `.help`.
struct IconButton: View {
    let systemImage: String
    var tint: Color? = nil
    let action: () -> Void
    @State private var hovering = false

    init(_ systemImage: String, tint: Color? = nil, action: @escaping () -> Void) {
        self.systemImage = systemImage
        self.tint = tint
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(hovering ? .primary : .secondary))
                .frame(width: 26, height: 22)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(hovering ? 0.08 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

/// A rounded text field with a send button, used to start and continue discussions.
struct MessageField: View {
    let placeholder: String
    @Binding var text: String
    var disabled = false
    var focused: FocusState<Bool>.Binding
    let onSend: () -> Void

    private var canSend: Bool { !disabled && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        HStack(alignment: .bottom, spacing: 4) {
            TextField(placeholder, text: $text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(Theme.font)
                .lineLimit(1...6)
                .focused(focused)
                // Return sends; Shift-Return starts a new line, as in Messages.
                .onSubmit { if canSend { onSend() } }
                .onKeyPress(.return, phases: .down) { press in
                    guard press.modifiers.contains(.shift) else { return .ignored }
                    (NSApp.keyWindow?.firstResponder as? NSTextView)?.insertNewlineIgnoringFieldEditor(nil)
                    return .handled
                }
                .padding(.vertical, 6)
            Button(action: onSend) {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(canSend ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary))
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .padding(.bottom, 3)
            .help("Send")
        }
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(nsColor: .textBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
    }
}

/// A small label above an item ("Out of scope", "Voice", "Keeps parts in sync").
struct Tag: View {
    let text: String
    var body: some View {
        Text(text)
            .font(Theme.small.weight(.medium))
            .foregroundStyle(.secondary)
    }
}
