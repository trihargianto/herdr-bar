import AppKit
import SwiftUI

/// Keeps the popover window's top edge under the menu bar while its content
/// changes height. AppKit resizes a window from its bottom edge, so without
/// this, opening a row grows the popover up past the top of the screen and
/// closing it leaves a gap under the menu bar.
struct PinWindowTop: NSViewRepresentable {
    /// Called when the popover opens or closes.
    var onVisible: (Bool) -> Void = { _ in }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { context.coordinator.attach(to: view.window) }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        context.coordinator.onVisible = onVisible
        if context.coordinator.window == nil {
            DispatchQueue.main.async { context.coordinator.attach(to: view.window) }
        }
    }

    func makeCoordinator() -> Pinner { Pinner() }

    final class Pinner {
        private(set) weak var window: NSWindow?
        /// Where the top edge sits when the popover opens.
        private var top: CGFloat?
        private var wasVisible = false
        private var observers: [NSObjectProtocol] = []
        var onVisible: (Bool) -> Void = { _ in }

        func attach(to window: NSWindow?) {
            guard let window, self.window == nil else { return }
            self.window = window
            wasVisible = window.occlusionState.contains(.visible)
            onVisible(wasVisible)
            capture(window)
            let center = NotificationCenter.default
            // The top is captured only when the popover is shown, where AppKit
            // has just placed it under the menu bar item. Not on becoming key:
            // opening a row focuses its reply field, which makes the window key
            // in the middle of a resize, and capturing then pinned the popover
            // lower each time.
            observers.append(center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in
                guard let self else { return }
                let visible = window.occlusionState.contains(.visible)
                if visible != self.wasVisible {
                    Log.write("popover \(visible ? "open" : "closed")")
                    self.onVisible(visible)
                }
                if visible && !self.wasVisible { self.capture(window) }
                self.wasVisible = visible
            })
            observers.append(center.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: .main) { [weak self] _ in
                guard let self, let top = self.target(window), abs(window.frame.maxY - top) > 0.5 else { return }
                window.setFrameTopLeftPoint(NSPoint(x: window.frame.minX, y: top))
            })
        }

        /// Remembers where AppKit placed the popover, but only a top that sits
        /// at the menu bar's bottom edge. A frame read mid-move (the first open
        /// after launch) is lower, or has no screen yet, and is not trusted.
        private func capture(_ window: NSWindow) {
            guard let menuBarBottom = window.screen?.visibleFrame.maxY else { top = nil; return }
            let current = window.frame.maxY
            top = (current >= menuBarBottom - 24 && current <= menuBarBottom + 1) ? current : nil
        }

        /// The top to hold: the remembered one, else the menu bar's bottom
        /// edge, which the popover always hangs from.
        private func target(_ window: NSWindow) -> CGFloat? {
            top ?? window.screen?.visibleFrame.maxY
        }

        deinit { observers.forEach(NotificationCenter.default.removeObserver) }
    }
}
