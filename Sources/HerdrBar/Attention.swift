import AppKit
import CoreGraphics

/// Whether the person is looking at a terminal in Herdr right now, so an
/// alert about it would only repeat what's on their screen.
enum Attention {
    static let herdrBundleID = "dev.herdr.app"

    /// Input within this long counts as someone at the Mac. An agent that
    /// blocks after the person walked away from a frontmost Herdr still alerts.
    static let activeWindow: TimeInterval = 120

    /// Herdr is frontmost; read on the main thread, before `isWatching`.
    static var herdrIsFrontmost: Bool {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier == herdrBundleID
    }

    /// True only when all of these hold: Herdr is frontmost, the screen is
    /// unlocked, there was input in the last two minutes, and the terminal is
    /// in the tab Herdr shows. Anything unknown counts as not watching, so a
    /// failed check never hides an alert. Blocks for up to a second (`herdr-app ls`).
    static func isWatching(_ address: String, herdrFrontmost: Bool) -> Bool {
        guard herdrFrontmost, !screenIsLocked, secondsSinceInput < activeWindow else { return false }
        return shownTerminals().contains(address)
    }

    static var secondsSinceInput: TimeInterval {
        // kCGAnyInputEventType: the last key, click, scroll or move.
        guard let any = CGEventType(rawValue: ~0) else { return .infinity }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: any)
    }

    static var screenIsLocked: Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return session["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    /// Terminals with a pane in the tab Herdr shows: the selected tab of the
    /// selected space, from `herdr-app ls`.
    static func shownTerminals() -> Set<String> {
        struct Listing: Decodable {
            struct Space: Decodable { let active: Bool; let tabs: [Tab] }
            struct Tab: Decodable { let active: Bool; let terminals: [Terminal] }
            struct Terminal: Decodable { let terminal: String }
            let spaces: [Space]
        }
        guard let data = try? HC.run("herdr-app", ["ls"], timeout: 1),
              let listing = try? JSONDecoder().decode(Listing.self, from: data) else { return [] }
        let terminals = listing.spaces.filter(\.active)
            .flatMap { $0.tabs.filter(\.active) }
            .flatMap { $0.terminals.map(\.terminal) }
        return Set(terminals)
    }
}
