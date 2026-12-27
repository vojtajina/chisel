import AppKit
import SwiftUI

/// Removes the toolbar's right-click "Icon and Text / Icon Only" menu, which means nothing for this toolbar.
/// SwiftUI may swap the window's toolbar, so it's re-applied whenever that happens.
struct ToolbarLock: NSViewRepresentable {
    func makeNSView(context: Context) -> LockView { LockView() }
    func updateNSView(_ view: LockView, context: Context) { view.apply() }

    final class LockView: NSView {
        private var observation: NSKeyValueObservation?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observation = window?.observe(\.toolbar, options: [.initial, .new]) { window, _ in
                DispatchQueue.main.async { Self.lock(window.toolbar) }
            }
        }

        func apply() { DispatchQueue.main.async { [weak self] in Self.lock(self?.window?.toolbar) } }

        private static func lock(_ toolbar: NSToolbar?) {
            guard let toolbar else { return }
            toolbar.allowsUserCustomization = false
            toolbar.allowsDisplayModeCustomization = false
            toolbar.displayMode = .iconOnly
        }
    }
}
