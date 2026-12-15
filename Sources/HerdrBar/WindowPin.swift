import AppKit
import SwiftUI

/// Keeps the popover window's top edge under the menu bar while its content
/// changes height. AppKit resizes a window from its bottom edge, so without
/// this, opening a row grows the popover up past the top of the screen and
/// closing it leaves a gap under the menu bar.
struct PinWindowTop: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { context.coordinator.attach(to: view.window) }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        if context.coordinator.window == nil {
            DispatchQueue.main.async { context.coordinator.attach(to: view.window) }
        }
    }

    func makeCoordinator() -> Pinner { Pinner() }

    final class Pinner {
        private(set) weak var window: NSWindow?
        /// Where the top edge sits when the popover opens.
        private var top: CGFloat?
        private var observers: [NSObjectProtocol] = []

        func attach(to window: NSWindow?) {
            guard let window, self.window == nil else { return }
            self.window = window
            top = window.frame.maxY
            let center = NotificationCenter.default
            // Each time the popover opens, AppKit places it under the menu bar item.
            observers.append(center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
                self?.top = window.frame.maxY
            })
            observers.append(center.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: .main) { [weak self] _ in
                guard let top = self?.top, abs(window.frame.maxY - top) > 0.5 else { return }
                window.setFrameTopLeftPoint(NSPoint(x: window.frame.minX, y: top))
            })
        }

        deinit { observers.forEach(NotificationCenter.default.removeObserver) }
    }
}
