import AppKit
import Foundation

/// Live list of hc sessions. Events only signal "something changed";
/// the list itself always comes from `hc ls --json`.
final class Store: ObservableObject {
    static let shared = Store()

    @Published private(set) var sessions: [Session] = []
    @Published private(set) var error: String?
    @Published private(set) var connected = false
    /// True once a first list has arrived (or been set), so the popover can
    /// tell "still connecting" from "nothing running".
    @Published private(set) var hasLoaded = false
    /// The agent's latest message per terminal, read from its screen for the
    /// cards that show one (needs you, done). Filled by `loadMessage`.
    @Published private(set) var messages: [String: String] = [:]
    private var messageStamps: [String: Double] = [:]
    /// What a working agent is doing right now, from its screen (see `Peek.now`).
    @Published private(set) var now: [String: String] = [:]
    private var nowReads: [String: Date] = [:]
    /// The command line tools that can't be found (`hc`, `herdr-app`).
    /// Non-empty means the app can't work at all: the popover shows setup help.
    @Published private(set) var missingTools: [String] = []

    private var stream: EventStream?
    private var started = false
    private var loaded = false
    private var refreshPending = false
    private var lastLine = Date()
    private var watchdog: Timer?
    private var backoff: TimeInterval = 1
    private let work = DispatchQueue(label: "herdrbar.refresh")
    /// Gathers what an alert says (the agent's screen, its changes) off the
    /// main thread. Serial, so alerts post in the order things happened.
    private let alerts = DispatchQueue(label: "herdrbar.alerts")

    /// Event types that never change what the menu shows. `title` alone fires
    /// several times a second while an agent's spinner turns.
    private static let ignored: Set<String> = ["title", "size", "doc"]

    var agents: [Session] { sessions.filter(\.isAgent) }
    var blockedCount: Int { agents.filter { $0.status == "blocked" || $0.status == "error" }.count }
    var workingCount: Int { agents.filter { $0.status == "working" }.count }
    var doneCount: Int { agents.filter(\.isDone).count }

    func start() {
        guard !started else { return }
        started = true
        Notifier.shared.onOpen = { [weak self] address in
            guard let self else { return }
            let s = self.sessions.first { $0.address == address }
                ?? Session(address: address, agent: "agent", cwd: nil, state: nil, status: "idle", turn: nil, where: nil, name: nil)
            self.focus(s)
        }
        Notifier.shared.onReply = { [weak self] address, text in self?.replyFromNotification(text, to: address) }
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
            // Checked on every refresh, so the setup help goes away on its own
            // once the tools are installed (the stream's backoff keeps refreshing).
            let missing = ["hc", "herdr-app"].filter { HC.locate($0) == nil }
            let result = Result { try HC.list() }
            DispatchQueue.main.async {
                if self.missingTools != missing { self.missingTools = missing }
                guard missing.isEmpty else {
                    // The setup help shows instead of the list. Drop the stale
                    // list (no counts in the menu bar), and treat the next good
                    // list as a first load, so it doesn't re-post every alert.
                    self.sessions = []
                    self.loaded = false
                    return
                }
                switch result {
                case .success(let list):
                    let live = self.stampSeen(self.stampTasks(list.filter { $0.state == nil || $0.state == "live" }))
                    ChangeTracker.shared.keep(Set(live.map(\.address)))
                    if self.loaded { self.notifyChanges(from: self.sessions, to: live) }
                    self.loaded = true
                    self.hasLoaded = true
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
                if taskStarts[s.address] == nil, loaded {
                    // Seen starting (not first seen mid-task at launch): record
                    // the repository as it is, to tell what the task changes.
                    ChangeTracker.shared.begin(address: s.address, dir: s.localWorkDir)
                }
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
    func load(_ list: [Session], missingTools: [String] = []) {
        sessions = list.filter { $0.state == nil || $0.state == "live" }.map { s in
            var s = s
            if s.taskStart == nil, s.status == "working" || s.status == "blocked" {
                s.taskStart = taskStarts[s.address] ?? s.statusSince
            }
            if !s.seen { s.seen = isSeen(s) }
            return s
        }
        self.missingTools = missingTools
        connected = true
        hasLoaded = true
    }

    // MARK: Seen

    private static let seenKey = "seenDone"

    /// Done agents the person has marked seen: terminal address to the status
    /// time it was seen at. A later finish has a new time, so it shows as done
    /// again. Kept across launches, like task starts.
    private var seenDone: [String: Double] =
        UserDefaults.standard.dictionary(forKey: Store.seenKey) as? [String: Double] ?? [:]

    private static func stamp(_ s: Session) -> Double { s.statusSince?.timeIntervalSince1970 ?? 0 }

    private func isSeen(_ s: Session) -> Bool {
        s.status == "done" && seenDone[s.address] == Self.stamp(s)
    }

    private func saveSeen(_ next: [String: Double]) {
        guard next != seenDone else { return }
        seenDone = next
        UserDefaults.standard.set(next, forKey: Self.seenKey)
    }

    /// Marks each session seen or not, and forgets marks for agents that are
    /// no longer in the finish they were seen in.
    private func stampSeen(_ list: [Session]) -> [Session] {
        saveSeen(seenDone.filter { address, at in
            list.contains { $0.address == address && $0.status == "done" && Self.stamp($0) == at }
        })
        return list.map { s in
            var s = s
            s.seen = isSeen(s)
            return s
        }
    }

    /// Moves finished agents out of Done (into Idle) and clears their alerts.
    /// Only this app's view changes: herdr-core still says "done".
    func markSeen(_ list: [Session]) {
        let done = list.filter { $0.status == "done" }
        guard !done.isEmpty else { return }
        var next = seenDone
        for s in done {
            next[s.address] = Self.stamp(s)
            Notifier.shared.clear(address: s.address)
        }
        saveSeen(next)
        sessions = sessions.map { s in
            var s = s
            s.seen = isSeen(s)
            return s
        }
    }

    func markAllSeen() { markSeen(sessions.filter(\.isDone)) }

    // MARK: Notifications

    static let notifyBlockedKey = "notifyBlocked"
    static let notifyDoneKey = "notifyDone"
    static let menuShowsDoneKey = "menuShowsDone"
    /// Finished alerts only for tasks at least this long, in seconds (0: all).
    static let finishedMinSecondsKey = "finishedMinSeconds"
    static let finishedMinSecondsDefault = 30
    /// No alert about an agent the person is looking at in Herdr.
    static let quietWhileWatchingKey = "quietWhileWatching"

    /// What changed for one agent, as an alert to post.
    private enum Alert {
        case needsYou(Session)
        /// The finished session, and how long its task ran (nil: unknown).
        case finished(Session, took: TimeInterval?, started: Date?)
    }

    /// Compares two lists and alerts about agents that now need the person or
    /// just finished a task. The first load never notifies.
    private func notifyChanges(from old: [Session], to new: [Session]) {
        let defaults = UserDefaults.standard
        let notifyBlocked = defaults.object(forKey: Self.notifyBlockedKey) as? Bool ?? true
        let notifyDone = defaults.object(forKey: Self.notifyDoneKey) as? Bool ?? true
        let minSeconds = defaults.object(forKey: Self.finishedMinSecondsKey) as? Int ?? Self.finishedMinSecondsDefault
        let before = Dictionary(old.map { ($0.address, $0) }, uniquingKeysWith: { a, _ in a })

        for s in new where s.isAgent {
            let previous = before[s.address]
            let was = previous?.status
            guard was != s.status else { continue }
            switch s.status {
            case "blocked", "error":
                if notifyBlocked { announce(.needsYou(s)) }
            case "done", "idle":
                if was == "working" && notifyDone {
                    // The task's start is on the old session: the Store drops
                    // it once the agent stops.
                    let started = previous?.taskStart
                    let took = started.map { Date().timeIntervalSince($0) }
                    if let took, took < TimeInterval(minSeconds) {
                        Log.write("skip finished \(s.address): task took \(Int(took)) s, under \(minSeconds) s")
                        Notifier.shared.clear(address: s.address)
                        ChangeTracker.shared.discard(address: s.address)
                    } else {
                        announce(.finished(s, took: took, started: started))
                    }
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

    /// Posts an alert once its details are in, unless the person is already
    /// looking at the agent in Herdr. Gathering is bounded: what isn't in
    /// after a second and a half is left out, and the alert goes without it.
    private func announce(_ alert: Alert) {
        let s: Session
        switch alert {
        case .needsYou(let x), .finished(let x, _, _): s = x
        }
        let quietWhileWatching = UserDefaults.standard.object(forKey: Self.quietWhileWatchingKey) as? Bool ?? true
        let herdrFrontmost = Attention.herdrIsFrontmost

        alerts.async {
            if quietWhileWatching, Attention.isWatching(s.address, herdrFrontmost: herdrFrontmost) {
                Log.write("skip alert \(s.address) \(s.status ?? "-"): on screen in Herdr")
                if case .finished = alert { ChangeTracker.shared.discard(address: s.address) }
                return
            }

            let details = Details()
            if case .finished(_, _, let started) = alert {
                let group = DispatchGroup()
                group.enter()
                DispatchQueue.global().async {
                    let screen = (try? HC.run("hc", ["read", s.address], timeout: 1.5))
                        .map { String(decoding: $0, as: UTF8.self) }
                    details.set(summary: screen.flatMap { Peek.summary($0) })
                    group.leave()
                }
                group.enter()
                ChangeTracker.shared.finish(address: s.address, dir: s.localWorkDir, started: started, timeout: 1.5) { c in
                    details.set(changes: c)
                    group.leave()
                }
                if group.wait(timeout: .now() + 1.5) == .timedOut {
                    Log.write("alert \(s.address): details late, posting without them")
                }
            }
            let (text, delta) = details.close()

            DispatchQueue.main.async {
                // The agent may have moved on while the details came in:
                // a late alert would undo the clear that came after it.
                guard let now = self.sessions.first(where: { $0.address == s.address }),
                      now.status == s.status, now.statusSince == s.statusSince else {
                    Log.write("skip alert \(s.address): status moved on")
                    return
                }
                // Opened or marked seen meanwhile: that cleared its alert already.
                if case .finished = alert, now.seen {
                    Log.write("skip alert \(s.address): seen meanwhile")
                    return
                }
                switch alert {
                case .needsYou:
                    Self.postNeedsYou(now)
                case .finished(_, let took, _):
                    Self.postFinished(now, took: took, summary: text, changes: delta)
                }
            }
        }
    }

    /// An alert's details, filled in from two threads. Once closed, late
    /// results are dropped, so the alert that went without them stays as sent.
    private final class Details {
        private let lock = NSLock()
        private var closed = false
        private var summary: String?
        private var changes: Changes?

        func set(summary: String?) { lock.withLock { if !closed { self.summary = summary } } }
        func set(changes: Changes?) { lock.withLock { if !closed { self.changes = changes } } }
        func close() -> (String?, Changes?) {
            lock.withLock {
                closed = true
                return (summary, changes)
            }
        }
    }

    static func postNeedsYou(_ s: Session) {
        let title = s.status == "error" ? "Error: \(s.title)" : "Needs you: \(s.title)"
        var body: String
        if s.status == "error" {
            // The title already says "Error".
            body = s.statusMessage ?? "It stopped with an error"
        } else {
            body = s.activity
            // The agent's own words, when they say more than the kind does.
            if let message = s.statusMessage, message != body { body += ": \(message)" }
        }
        Notifier.shared.post(title: title, subtitle: "\(s.space) · \(s.agent ?? "agent")", body: body,
                             address: s.address, thread: s.space, urgency: .needsYou)
    }

    /// "Finished: Rate limiter" / "api · 12m · 6 files +120 −34" / the end
    /// of the agent's last message. Finished agents wait for their next
    /// message, so the alert takes a reply.
    static func postFinished(_ s: Session, took: TimeInterval?, summary: String?, changes: Changes?) {
        let text = finishedText(s, took: took, summary: summary, changes: changes)
        Notifier.shared.post(title: text.title, subtitle: text.subtitle, body: text.body, address: s.address,
                             thread: s.space, urgency: .finished, category: Notifier.replyCategory)
    }

    /// A Finished alert's words; also printed by `--alert-preview`.
    static func finishedText(_ s: Session, took: TimeInterval?, summary: String?,
                             changes: Changes?) -> (title: String, subtitle: String, body: String) {
        var subtitle = [s.space]
        // "32s" says more than the popover's "<1m" for a short task.
        if let took { subtitle.append(took < 60 ? "\(Int(took))s" : StatusAge.duration(took)) }
        if let changes { subtitle.append(changes.text) }
        if took == nil && changes == nil, let agent = s.agent { subtitle.append(agent) }
        return ("Finished: \(s.title)", subtitle.joined(separator: " · "), summary ?? "Ready for its next message")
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

    /// Reads the agent's latest message (see `Peek.summary`) once per status
    /// change, and publishes it in `messages` for the cards.
    func loadMessage(for s: Session) {
        let stamp = Self.stamp(s)
        guard s.isAgent, messageStamps[s.address] != stamp else { return }
        messageStamps[s.address] = stamp
        Task.detached {
            guard let data = try? HC.run("hc", ["read", s.address]),
                  let text = Peek.summary(String(decoding: data, as: UTF8.self)) else { return }
            await MainActor.run { [weak self] in
                if self?.messages[s.address] != text { self?.messages[s.address] = text }
            }
        }
    }

    /// Reads what a working agent is doing right now. Never more than once in
    /// 5 s per agent, so several rows asking cost one read.
    func loadNow(for s: Session) {
        guard s.status == "working" else { return }
        if let last = nowReads[s.address], Date().timeIntervalSince(last) < 5 { return }
        nowReads[s.address] = Date()
        Task.detached {
            let text = (try? HC.run("hc", ["read", s.address])).flatMap { Peek.now(String(decoding: $0, as: UTF8.self)) }
            await MainActor.run { [weak self] in
                if self?.now[s.address] != text { self?.now[s.address] = text }
            }
        }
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
        // Since macOS 14 an app may bring another to the front only while it's
        // active itself and hands over focus. From the popover this app is
        // active; from a notification click it isn't, so take focus first
        // (the click allows that), then pass it to Herdr. Without this, Herdr
        // stays in the background when a notification is clicked.
        NSApp.activate()
        NSApp.yieldActivation(toApplicationWithBundleIdentifier: "dev.herdr.app")
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "dev.herdr.app") {
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
        }
    }

    /// Sends a reply typed into a "Finished" notification. The agent may have
    /// moved on since the alert: send only if it's still an agent that isn't
    /// waiting on a prompt, and say so in a new alert when the reply can't go.
    private func replyFromNotification(_ text: String, to address: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard let s = sessions.first(where: { $0.address == address }) else {
            Notifier.shared.post(title: "Reply not sent", body: "That terminal is gone.", address: address)
            return
        }
        guard s.isAgent, s.status != "blocked" else {
            Notifier.shared.post(title: "Reply not sent: \(s.title)",
                                 body: s.isAgent ? "It's waiting on a prompt. Answer it in Herdr." : "Replies go to agents only.",
                                 address: address)
            return
        }
        Task {
            let result = await send(text, to: s)
            Log.write("notification reply \(address) ok=\((try? result.get()) != nil)")
            await MainActor.run {
                switch result {
                case .success:
                    // Seen only once the reply went, so a failed one stays in Done.
                    self.markSeen([s])
                case .failure(let error):
                    Notifier.shared.post(title: "Reply not sent: \(s.title)", body: "\(error)", address: address)
                }
            }
        }
    }

    /// Brings Herdr forward and shows this terminal. Opening a finished agent
    /// counts as seeing it.
    func focus(_ s: Session) {
        markSeen([s])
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
