import AppKit
import SwiftUI

/// Keeps the popover window's top edge under the menu bar while its content
/// changes height. AppKit resizes a window from its bottom edge, so without
/// this, opening a row grows the popover up past the top of the screen and
/// closing it leaves a gap under the menu bar.
struct PinWindowTop: NSViewRepresentable {
    /// Called when the popover opens or closes.
    var onVisible: (Bool) -> Void = { _ in }
    /// Forces the window's appearance (a dark or light theme); nil follows the system.
    var appearance: NSAppearance? = nil

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { context.coordinator.attach(to: view.window) }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        context.coordinator.onVisible = onVisible
        let appearance = appearance
        DispatchQueue.main.async { view.window?.appearance = appearance }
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
                if visible && !self.wasVisible {
                    self.capture(window)
                    // AppKit and SwiftUI may still place or size the window
                    // after it shows: check again once they are done.
                    DispatchQueue.main.async { self.pin(window, "open") }
                }
                self.wasVisible = visible
            })
            // A resize moves the top edge (AppKit keeps the bottom one), and an
            // animated resize can end on a plain move, which posts no resize.
            // Either way the top goes back under the menu bar.
            for name in [NSWindow.didResizeNotification, NSWindow.didMoveNotification] {
                observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    self?.pin(window, name == NSWindow.didMoveNotification ? "move" : "resize")
                })
            }
        }

        private func pin(_ window: NSWindow, _ why: String) {
            guard let top = target(window), abs(window.frame.maxY - top) > 0.5 else { return }
            if abs(window.frame.maxY - top) > 2 {
                Log.write("pin \(why): top \(Int(window.frame.maxY)) -> \(Int(top)), height \(Int(window.frame.height)), menu bar \(Int(window.screen?.visibleFrame.maxY ?? -1))")
            }
            window.setFrameTopLeftPoint(NSPoint(x: window.frame.minX, y: top))
        }

        /// Remembers where AppKit placed the popover, but only a top that sits
        /// at the menu bar's bottom edge. A frame read mid-move (the first open
        /// after launch) is lower, or has no screen yet, and is not trusted.
        private func capture(_ window: NSWindow) {
            guard let menuBarBottom = window.screen?.visibleFrame.maxY else { top = nil; return }
            let current = window.frame.maxY
            top = (current >= menuBarBottom - 24 && current <= menuBarBottom + 1) ? current : nil
            Log.write("popover frame top \(Int(current)), height \(Int(window.frame.height)), menu bar \(Int(menuBarBottom)), pin \(top.map { String(Int($0)) } ?? "menu bar")")
        }

        /// The top to hold: the remembered one, else the menu bar's bottom
        /// edge, which the popover always hangs from.
        private func target(_ window: NSWindow) -> CGFloat? {
            top ?? window.screen?.visibleFrame.maxY
        }

        deinit { observers.forEach(NotificationCenter.default.removeObserver) }
    }
}
