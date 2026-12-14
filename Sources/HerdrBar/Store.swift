import AppKit
import Foundation

/// Live list of hc sessions. Events only signal "something changed";
/// the list itself always comes from `hc ls --json`.
final class Store: ObservableObject {
    static let shared = Store()

    @Published private(set) var sessions: [Session] = []
    @Published private(set) var error: String?
    @Published private(set) var connected = false

    private var stream: EventStream?
    private var started = false
    private var loaded = false
    private var refreshPending = false
    private var lastLine = Date()
    private var watchdog: Timer?
    private var backoff: TimeInterval = 1
    private let work = DispatchQueue(label: "herdrbar.refresh")

    /// Event types that never change what the menu shows. `title` alone fires
    /// several times a second while an agent's spinner turns.
    private static let ignored: Set<String> = ["title", "size", "doc"]

    var agents: [Session] { sessions.filter(\.isAgent) }
    var blockedCount: Int { agents.filter { $0.status == "blocked" || $0.status == "error" }.count }
    var workingCount: Int { agents.filter { $0.status == "working" }.count }
    var doneCount: Int { agents.filter { $0.status == "done" }.count }

    func start() {
        guard !started else { return }
        started = true
        Notifier.shared.onOpen = { [weak self] address in
            guard let self else { return }
            let s = self.sessions.first { $0.address == address }
                ?? Session(address: address, agent: "agent", cwd: nil, state: nil, status: "idle", turn: nil, where: nil, name: nil)
            self.focus(s)
        }
        Notifier.shared.setUp()
        refresh()
        connect()
        watchdog = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            guard let self else { return }
            // hc sends a heartbeat every 15 s; 40 s of silence means the stream is stuck.
            if Date().timeIntervalSince(self.lastLine) > 40 { self.reconnect() }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.stop() }
    }

    func stop() {
        watchdog?.invalidate()
        stream?.stop()
        stream = nil
    }

    private func connect() {
        lastLine = Date()
        let s = EventStream(
            onLine: { [weak self] line in self?.handle(line) },
            onExit: { [weak self] in self?.streamEnded() }
        )
        do {
            try s.start()
            stream = s
        } catch {
            self.error = "\(error)"
            streamEnded()
        }
    }

    private func reconnect() {
        stream?.stop()
        stream = nil
        connected = false
        connect()
        refresh()
    }

    private func streamEnded() {
        Log.write("event stream ended; retrying in \(backoff)s")
        connected = false
        stream = nil
        let delay = backoff
        backoff = min(backoff * 2, 30)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.stream == nil else { return }
            self.connect()
            self.refresh()
        }
    }

    /// Runs on the stream's queue.
    private func handle(_ line: Data) {
        let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any]
        let method = obj?["method"] as? String
        let type = (obj?["params"] as? [String: Any])?["type"] as? String
        DispatchQueue.main.async {
            self.lastLine = Date()
            if !self.connected { self.connected = true; self.backoff = 1 }
            if method == "heartbeat" { return }
            if method == "event", let type, Self.ignored.contains(type) { return }
            self.scheduleRefresh()
        }
    }

    private func scheduleRefresh() {
        guard !refreshPending else { return }
        refreshPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.refreshPending = false
            self?.refresh()
        }
    }

    func refresh() {
        work.async {
            let result = Result { try HC.list() }
            DispatchQueue.main.async {
                switch result {
                case .success(let list):
                    let live = self.stampTasks(list.filter { $0.state == nil || $0.state == "live" })
                    if self.loaded { self.notifyChanges(from: self.sessions, to: live) }
                    self.loaded = true
                    self.sessions = live
                    self.error = nil
                case .failure(let e):
                    self.error = "\(e)"
                }
            }
        }
    }

    // MARK: Task timing

    private static let taskStartsKey = "taskStarts"

    /// Task start per terminal, kept across launches so a restart of this app
    /// doesn't reset a long task's clock.
    private var taskStarts: [String: Date] = {
        let saved = UserDefaults.standard.dictionary(forKey: Store.taskStartsKey) as? [String: Double] ?? [:]
        return saved.mapValues { Date(timeIntervalSince1970: $0) }
    }()

    /// A task runs from the move into working until the agent is idle or done
    /// again; a blocked pause (a prompt) stays part of it. herdr-core's own
    /// timestamp restarts at every status change, so it can't tell this alone.
    private func stampTasks(_ list: [Session]) -> [Session] {
        var next: [String: Date] = [:]
        let stamped = list.map { s -> Session in
            var s = s
            if s.status == "working" || s.status == "blocked" {
                // First seen mid-task: the status change is the best known start.
                let start = taskStarts[s.address] ?? s.statusSince ?? Date()
                next[s.address] = start
                s.taskStart = start
            }
            return s
        }
        if next != taskStarts {
            taskStarts = next
            UserDefaults.standard.set(next.mapValues(\.timeIntervalSince1970), forKey: Self.taskStartsKey)
        }
        return stamped
    }

    /// Sets the list directly (for the offscreen snapshot).
    /// Leaves saved task times alone and keeps any start already on a session.
    func load(_ list: [Session]) {
        sessions = list.filter { $0.state == nil || $0.state == "live" }.map { s in
            var s = s
            if s.taskStart == nil, s.status == "working" || s.status == "blocked" {
                s.taskStart = taskStarts[s.address] ?? s.statusSince
            }
            return s
        }
        connected = true
    }

    // MARK: Notifications

    static let notifyBlockedKey = "notifyBlocked"
    static let notifyDoneKey = "notifyDone"

    /// Compares two lists and notifies about agents that now need the person
    /// or just finished a turn. The first load never notifies.
    private func notifyChanges(from old: [Session], to new: [Session]) {
        let defaults = UserDefaults.standard
        let notifyBlocked = defaults.object(forKey: Self.notifyBlockedKey) as? Bool ?? true
        let notifyDone = defaults.object(forKey: Self.notifyDoneKey) as? Bool ?? true
        let before = Dictionary(old.map { ($0.address, $0) }, uniquingKeysWith: { a, _ in a })

        for s in new where s.isAgent {
            let was = before[s.address]?.status
            guard was != s.status else { continue }
            let name = s.title
            let place = "\(s.space) · \(s.agent ?? "agent")"
            switch s.status {
            case "blocked" where notifyBlocked:
                Notifier.shared.post(title: "Needs you: \(name)", body: "\(s.activity) · \(place)", address: s.address)
            case "error" where notifyBlocked:
                Notifier.shared.post(title: "Error: \(name)", body: "\(s.activity) · \(place)", address: s.address)
            case "done", "idle":
                if was == "working" && notifyDone {
                    Notifier.shared.post(title: "Finished: \(name)", body: place, address: s.address)
                } else if was == "blocked" || was == "error" {
                    Notifier.shared.clear(address: s.address)
                }
            case "working":
                // Answered or resumed: the old alert no longer applies.
                Notifier.shared.clear(address: s.address)
            default:
                break
            }
        }
    }

    // MARK: Peek and reply

    /// What the row's peek shows: for an agent, its last output above the
    /// input box (see Peek); for a shell, the last lines as they are.
    func peek(_ s: Session) async -> [String] {
        await Task.detached {
            guard let data = try? HC.run("hc", ["read", s.address]) else { return [] }
            let screen = String(decoding: data, as: UTF8.self)
            if s.isAgent { return Peek.lastOutput(screen) }
            var lines = screen.components(separatedBy: "\n").map {
                $0.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
            }
            while lines.last?.isEmpty == true { lines.removeLast() }
            return Array(lines.suffix(12))
        }.value
    }

    /// Sends text to an agent and presses Enter. hc refuses while the agent is
    /// blocked (a permission prompt), and this never forces it.
    func send(_ text: String, to s: Session) async -> Result<Void, Error> {
        // Only agents: in a shell the text would run as a command.
        guard s.isAgent else { return .failure(HC.Failure(description: "Replies go to agents only")) }
        return await Task.detached {
            Result { _ = try HC.run("hc", ["send", s.address, "--", text]) }
        }.value
    }

    func openHerdr() {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "dev.herdr.app") {
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
        }
    }

    /// Brings Herdr forward and shows this terminal.
    func focus(_ s: Session) {
        openHerdr()
        let command = s.isAgent ? "agent.focus" : "pane.focus"
        work.async {
            if (try? HC.run("herdr-app", ["do", command, "--terminal", s.address])) == nil {
                // The window may still be opening; try once more.
                Thread.sleep(forTimeInterval: 1)
                _ = try? HC.run("herdr-app", ["do", command, "--terminal", s.address])
            }
        }
    }
}
