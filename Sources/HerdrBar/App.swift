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
            print(Peek.lastOutput(String(decoding: data, as: UTF8.self)).joined(separator: "\n"))
            exit(0)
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

    var body: some View {
        if let ram = MenuIcon.ram {
            Image(nsImage: ram)
        } else {
            Image(systemName: "terminal")
        }
        // Count of what needs you ("!") wins over the count of working agents.
        // The menu bar ignores stack spacing, so the gap is a leading space.
        if store.blockedCount > 0 {
            Text(" \(store.blockedCount)!").monospacedDigit()
        } else if store.workingCount > 0 {
            Text(" \(store.workingCount)").monospacedDigit()
        }
    }
}

/// `HerdrBar --snapshot out.png [--expand]`: render the popover offscreen with
/// live data, for checking the design without screen recording.
enum Snapshot {
    @MainActor
    static func run(to path: String, expand: Bool) -> Never {
        let store = Store()
        // --demo: made-up agents, for screenshots that show nobody's real work.
        var list = CommandLine.arguments.contains("--demo") ? Demo.sessions : ((try? HC.list()) ?? [])
        // --demo-blocked: show how a blocked agent looks, using the first idle one.
        if CommandLine.arguments.contains("--demo-blocked"),
           let i = list.firstIndex(where: { $0.status == "idle" }) {
            let s = list[i]
            list[i] = Session(address: s.address, agent: s.agent, cwd: s.cwd, state: s.state,
                              status: "blocked", statusKind: "permission",
                              statusSince: Date().addingTimeInterval(-360),
                              turn: s.turn, where: s.where, name: s.name)
        }
        store.load(list)
        let view = SessionsView(store: store, initiallyExpanded: expand ? store.agents.first?.address : nil, scrolls: false)
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, .dark)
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
               kind: String? = nil, message: String? = nil, since: Double, task: Double? = nil) -> Session {
            Session(address: address, agent: agent, cwd: "~/code/\(space)", state: "live", status: status,
                    statusKind: kind, statusMessage: message, statusSince: ago(since),
                    taskStart: task.map(ago), turn: 3, where: "\(space) / 1 · \(tab)", name: nil)
        }
        return [
            s("t3", "claude-code", "blocked", "api", "Rate limiter", kind: "permission", since: 4, task: 22),
            s("t7", "codex", "done", "web", "Checkout redesign", since: 2),
            s("t2", "claude-code", "working", "api", "Fix flaky auth tests", message: "Running pnpm test auth", since: 1, task: 38),
            s("t9", "claude-code", "working", "docs", "Migration guide", message: "Editing docs/migrate.md", since: 0, task: 6),
            s("t5", "codex", "idle", "web", "Navbar polish", since: 75),
        ]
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
