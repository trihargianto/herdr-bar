import SwiftUI

@main
struct HerdrBarApp: App {
    @StateObject private var store = Store.shared

    init() {
        if CommandLine.arguments.contains("--dump") { Dump.run() }
        if CommandLine.arguments.contains("--self-update") { SelfUpdate.run() }
        if let i = CommandLine.arguments.firstIndex(of: "--peek"), i + 1 < CommandLine.arguments.count {
            // Print what peek shows for one terminal.
            let data = (try? HC.run("hc", ["read", CommandLine.arguments[i + 1]])) ?? Data()
            let screen = String(decoding: data, as: UTF8.self)
            print(Peek.lastOutput(screen).joined(separator: "\n"))
            print("now: \(Peek.now(screen) ?? "-")")
            exit(0)
        }
        if CommandLine.arguments.contains("--demo-alerts") { DemoAlerts.run() }
        if let i = CommandLine.arguments.firstIndex(of: "--alert-preview"), i + 1 < CommandLine.arguments.count {
            AlertPreview.run(CommandLine.arguments[i + 1])
        }
        if let i = CommandLine.arguments.firstIndex(of: "--menu-icon"), i + 1 < CommandLine.arguments.count {
            // Write the menu bar silhouette at a large size, for checking it.
            if let img = MenuIcon.make(pointHeight: 128), let tiff = img.tiffRepresentation,
               let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
                exit(0)
            }
            exit(1)
        }
        if let i = CommandLine.arguments.firstIndex(of: "--menu-label"), i + 1 < CommandLine.arguments.count {
            // Write the menu bar label for a count ("2", "1! ✓3", or none) at 8x, on a
            // light plate whose edges are the label's bounds.
            let count = i + 2 < CommandLine.arguments.count ? CommandLine.arguments[i + 2] : ""
            guard let label = MenuIcon.label(count: count) else { exit(1) }
            let scale: CGFloat = 8
            let size = NSSize(width: label.size.width * scale, height: label.size.height * scale)
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
                                       bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                       colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            NSColor(white: 0.85, alpha: 1).setFill()
            NSRect(origin: .zero, size: size).fill()
            label.draw(in: NSRect(origin: .zero, size: size))
            NSGraphicsContext.current = nil
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
            exit(0)
        }
        if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), i + 1 < CommandLine.arguments.count {
            Snapshot.run(to: CommandLine.arguments[i + 1], expand: CommandLine.arguments.contains("--expand"))
        }
    }

    var body: some Scene {
        MenuBarExtra {
            SessionsView(store: store)
        } label: {
            MenuLabel(store: store)
                .task {
                    store.start()
                    Updater.shared.start()
                }
        }
        .menuBarExtraStyle(.window)
    }
}

struct MenuLabel: View {
    @ObservedObject var store: Store
    @AppStorage(Store.menuShowsDoneKey) private var showsDone = false

    var body: some View {
        let count = Self.count(blocked: store.blockedCount, working: store.workingCount,
                               done: showsDone ? store.doneCount : 0)
        // One image, never a Text: see MenuIcon.label.
        if let label = MenuIcon.label(count: count) {
            Image(nsImage: label)
        } else {
            // No Herdr icon to draw the ram from.
            Image(systemName: "terminal")
            if !count.isEmpty { Text(count).monospacedDigit() }
        }
    }

    /// Count of what needs you ("1!") wins over the count of working agents
    /// ("2"). Finished, not yet seen agents add "✓1" when that's turned on.
    static func count(blocked: Int, working: Int, done: Int) -> String {
        var parts: [String] = []
        if blocked > 0 {
            parts.append("\(blocked)!")
        } else if working > 0 {
            parts.append("\(working)")
        }
        if done > 0 { parts.append("✓\(done)") }
        return parts.joined(separator: " ")
    }
}

/// `HerdrBar --snapshot out.png [--expand]`: render the popover offscreen with
/// live data, for checking the design without screen recording.
enum Snapshot {
    @MainActor
    static func run(to path: String, expand: Bool) -> Never {
        let store = Store()
        // --demo: made-up agents, for screenshots that show nobody's real work.
        var list = CommandLine.arguments.contains("--demo-empty") ? [] : CommandLine.arguments.contains("--demo") ? Demo.sessions : ((try? HC.list()) ?? [])
        // --demo-blocked: show how a blocked agent looks, using the first idle one.
        if CommandLine.arguments.contains("--demo-blocked"),
           let i = list.firstIndex(where: { $0.status == "idle" }) {
            let s = list[i]
            list[i] = Session(address: s.address, agent: s.agent, cwd: s.cwd, state: s.state,
                              status: "blocked", statusKind: "permission",
                              statusSince: Date().addingTimeInterval(-360),
                              turn: s.turn, where: s.where, name: s.name)
        }
        // --demo-missing: the setup help shown when hc and herdr-app aren't found.
        // The Store drops the list when tools are missing; so does the snapshot.
        if CommandLine.arguments.contains("--demo-missing") {
            store.load([], missingTools: ["hc", "herdr-app"])
        } else {
            store.load(list)
        }
        // --light: the light appearance. --filter working|attention|done|idle: as if
        // that state was picked in the overview. --idle: idle section open.
        let args = CommandLine.arguments
        let light = args.contains("--light")
        let filter = args.firstIndex(of: "--filter").flatMap { i in
            i + 1 < args.count ? Phase(rawValue: args[i + 1]) : nil
        }
        if args.contains("--idle") { UserDefaults.standard.set(true, forKey: "idleExpanded") }
        // --theme automatic|obsidian|aurora|porcelain; --themes shows the chooser page.
        let themeArg = args.firstIndex(of: "--theme").flatMap { i in i + 1 < args.count ? AppTheme(rawValue: args[i + 1]) : nil }
        UserDefaults.standard.set((themeArg ?? .automatic).rawValue, forKey: AppTheme.key)
        let scheme: ColorScheme = (themeArg ?? .automatic).scheme ?? (light ? .light : .dark)
        let view = SessionsView(store: store, initiallyOpen: expand ? store.agents.first?.address : nil,
                                scrolls: false, filter: filter, themesOpen: args.contains("--themes"))
            .background(Color(nsColor: scheme == .light ? NSColor(white: 0.97, alpha: 1) : NSColor(white: 0.13, alpha: 1)))
            .environment(\.colorScheme, scheme)
            .environment(\.snapshotMode, true)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { exit(1) }
        try? png.write(to: URL(fileURLWithPath: path))
        exit(0)
    }
}

/// `HerdrBar --self-update`: check, download, verify and swap in an update
/// without the UI or the relaunch, printing each step. For testing the
/// updater (point HERDR_BAR_UPDATE_URL at a local release file).
enum SelfUpdate {
    static func run() -> Never {
        let done = DispatchSemaphore(value: 0)
        var code: Int32 = 0
        Task.detached {
            let u = Updater.shared
            do {
                print("current \(u.currentVersion), updates \(u.isEnabled ? "on" : "off")")
                guard let release = try await u.fetchLatest() else { print("no installable release"); done.signal(); return }
                print("latest \(release.version)")
                guard Updater.isNewer(release.version, than: u.currentVersion) else { print("up to date"); done.signal(); return }
                let newApp = try await u.prepare(release)
                print("verified \(newApp.path)")
                _ = try FileManager.default.replaceItemAt(Bundle.main.bundleURL, withItemAt: newApp)
                print("installed \(release.version) at \(Bundle.main.bundleURL.path)")
            } catch {
                print("refused: \(error.localizedDescription)")
                code = 2
            }
            done.signal()
        }
        done.wait()
        exit(code)
    }
}

/// Made-up sessions for `--snapshot --demo`.
enum Demo {
    static var sessions: [Session] {
        func ago(_ minutes: Double) -> Date { Date().addingTimeInterval(-minutes * 60) }
        func s(_ address: String, _ agent: String, _ status: String, _ space: String, _ tab: String,
               kind: String? = nil, message: String? = nil, since: Double, task: Double? = nil,
               seen: Bool = false) -> Session {
            Session(address: address, agent: agent, cwd: "~/code/\(space)", state: "live", status: status,
                    statusKind: kind, statusMessage: message, statusSince: ago(since),
                    taskStart: task.map(ago), seen: seen, turn: 3, where: "\(space) / 1 · \(tab)", name: nil)
        }
        // --demo-many: a crowded popover, to check long lists and long names.
        if CommandLine.arguments.contains("--demo-many") {
            let names = ["Fix flaky auth tests", "Migrate the billing service to the new payment provider API and update every webhook",
                         "Checkout redesign", "Navbar polish", "Vue 3 upgrade", "Payment tests", "Design tokens", "Brag document",
                         "Changelog", "Rate limiter", "Search indexing", "Onboarding emails"]
            var list: [Session] = names.enumerated().map { i, name in
                s("t\(i + 20)", i % 3 == 0 ? "codex" : "claude-code", i < 10 ? "working" : "idle", ["api", "web", "docs"][i % 3],
                  name, message: i < 10 ? "Running pnpm test \(name.prefix(12))" : nil, since: Double(i * 3), task: Double(i * 4 + 2))
            }
            list.append(s("t90", "claude-code", "blocked", "api", "Rotate the production signing keys", kind: "permission",
                          message: "Bash: pnpm db:migrate --force --env production --verbose --no-backup", since: 7, task: 20))
            list.append(s("t91", "codex", "error", "web", "Checkout redesign", message: "Build failed: 3 type errors in cart.ts", since: 3, task: 9))
            list.append(s("t92", "claude-code", "done", "docs", "Migration guide", since: 2))
            list.append(s("t93", "codex", "done", "web", "Navbar polish", since: 11))
            return list
        }
        return [
            s("t3", "claude-code", "blocked", "api", "Rate limiter", kind: "permission", message: "Bash: pnpm db:migrate --force", since: 4, task: 22),
            s("t7", "codex", "done", "web", "Checkout redesign", since: 2),
            s("t2", "claude-code", "working", "api", "Fix flaky auth tests", message: "Running pnpm test auth", since: 1, task: 38),
            s("t9", "claude-code", "working", "docs", "Migration guide", message: "Editing docs/migrate.md", since: 0, task: 6),
            s("t5", "codex", "idle", "web", "Navbar polish", since: 75),
            // Finished and marked seen: shows under Idle.
            s("t4", "claude-code", "done", "docs", "Changelog", since: 40, seen: true),
        ]
    }
}

/// `HerdrBar --alert-preview t3`: print the Finished alert this terminal
/// would get now. A real alert counts changes since its task started; with no
/// task start here, the preview counts changes against HEAD instead (without
/// new untracked files), and leaves the duration out.
enum AlertPreview {
    static func run(_ address: String) -> Never {
        guard let s = (try? HC.list())?.first(where: { $0.address == address }) else {
            FileHandle.standardError.write("no live terminal \(address)\n".data(using: .utf8)!)
            exit(1)
        }
        let data: Data? = try? HC.run("hc", ["read", address], timeout: 5)
        let screen: String? = data.map { String(decoding: $0, as: UTF8.self) }
        let summary: String? = screen.flatMap { Peek.summary($0) }
        let changes: Changes? = s.workDir.flatMap { ChangeTracker.sinceHead(dir: $0) }
        let text = Store.finishedText(s, took: nil, summary: summary, changes: changes)
        print("title:    \(text.title)")
        print("subtitle: \(text.subtitle)")
        print("body:     \(text.body.replacingOccurrences(of: "\n", with: "\n          "))")
        print("folder:   \(s.workDir ?? "-")\(changes == nil ? " (no repository)" : " (changes vs HEAD)")")
        let front = Attention.herdrIsFrontmost
        let watching = Attention.isWatching(address, herdrFrontmost: front)
        let idle = Int(Attention.secondsSinceInput)
        let shown = Attention.shownTerminals().sorted().joined(separator: " ")
        print("watching: \(watching) (Herdr frontmost \(front), idle \(idle) s, shown \(shown))")
        exit(0)
    }
}

/// `HerdrBar --demo-alerts`: post one Needs-you and one Finished alert about
/// made-up agents, to see how real alerts look. Needs the .app bundle.
enum DemoAlerts {
    static func run() -> Never {
        Notifier.shared.setUp()
        // Addresses no terminal can have: clicking or replying to a demo alert
        // never reaches a real agent (a reply gets "That terminal is gone").
        func demo(_ s: Session, _ address: String) -> Session {
            Session(address: address, agent: s.agent, cwd: s.cwd, state: s.state, status: s.status,
                    statusKind: s.statusKind, statusMessage: s.statusMessage, statusSince: s.statusSince,
                    turn: s.turn, where: s.where, name: s.name)
        }
        let agents = Demo.sessions
        if let blocked = agents.first(where: { $0.status == "blocked" }) {
            var s = demo(blocked, "demo:needs-you")
            s.statusMessage = "Bash: pnpm db:migrate --force"
            Store.postNeedsYou(s)
        }
        if let done = agents.first(where: { $0.status == "done" }) {
            Store.postFinished(demo(done, "demo:finished"), took: 14 * 60, summary: "Checkout now keeps the cart when the session expires. "
                               + "Tests pass. Want me to open a PR?",
                               changes: Changes(files: 6, added: 120, removed: 34))
        }
        // Give Notification Center a moment to take them before exiting.
        Thread.sleep(forTimeInterval: 2)
        exit(0)
    }
}

/// `HerdrBar --dump`: print the parsed sessions once and exit.
enum Dump {
    static func run() -> Never {
        do {
            let list = try HC.list()
            for (space, items) in Dictionary(grouping: list, by: \.space).sorted(by: { $0.key < $1.key }) {
                print(space)
                for s in items {
                    print("  \(s.address)  \(s.agent ?? "shell")  \(s.status ?? "-")  \(s.tab ?? "")")
                }
            }
            exit(0)
        } catch {
            FileHandle.standardError.write("error: \(error)\n".data(using: .utf8)!)
            exit(1)
        }
    }
}
