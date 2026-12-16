import SwiftUI

// MARK: - Status

extension Session {
    /// Section order: needs you, done (finished while you weren't looking),
    /// working, idle, then plain shells.
    var priority: Int {
        switch status {
        case "blocked", "error": return 0
        // Seen: sorted with idle, since nothing is left to look at.
        case "done": return seen ? 3 : 1
        case "working": return 2
        case "idle": return 3
        default: return 4
        }
    }

    var statusColor: Color {
        switch status {
        case "working": return .blue
        case "blocked": return .orange
        case "error": return .red
        case "done": return seen ? .secondary : .green
        default: return .secondary
        }
    }

    /// Blocked (a prompt is waiting) or errored: the person has to act.
    var needsYou: Bool { priority == 0 }

    /// What the agent is doing or waiting on, in plain words.
    var activity: String {
        switch status {
        case "blocked":
            switch statusKind {
            case "permission": return "Needs permission"
            case "question": return "Asked a question"
            case "auth": return "Needs login"
            default: return statusMessage ?? "Waiting for you"
            }
        case "error": return statusMessage.map { "Error: \($0)" } ?? "Error"
        case "working": return statusMessage ?? "Working"
        case "done": return "Finished"
        case "idle": return "Idle"
        case nil: return "Shell"
        default: return status ?? ""
        }
    }

    /// Hover text with the details the row leaves out.
    var tooltip: String {
        var parts = [address]
        if let agent { parts.append(agent) }
        if let t = turn, t > 0 { parts.append("turn \(t)") }
        if let dir = workDir { parts.append((dir as NSString).abbreviatingWithTildeInPath) }
        return "Show in Herdr\n" + parts.joined(separator: " · ")
    }
}

// MARK: - Popover

private struct SnapshotModeKey: EnvironmentKey { static let defaultValue = false }
private struct PopoverOpenKey: EnvironmentKey { static let defaultValue = true }

extension EnvironmentValues {
    /// True when rendering offscreen (`--snapshot`), where native controls
    /// such as Menu can't be drawn.
    var snapshotMode: Bool {
        get { self[SnapshotModeKey.self] }
        set { self[SnapshotModeKey.self] = newValue }
    }

    /// False while the menu bar popover is closed (its views stay alive).
    var popoverOpen: Bool {
        get { self[PopoverOpenKey.self] }
        set { self[PopoverOpenKey.self] = newValue }
    }
}

struct SessionsView: View {
    @ObservedObject var store: Store
    @Environment(\.snapshotMode) private var snapshot
    @AppStorage("showShells") private var showShells = false
    @AppStorage(Store.notifyBlockedKey) private var notifyBlocked = true
    @AppStorage(Store.notifyDoneKey) private var notifyDone = true
    @AppStorage(Store.finishedMinSecondsKey) private var finishedMinSeconds = Store.finishedMinSecondsDefault
    @AppStorage(Store.quietWhileWatchingKey) private var quietWhileWatching = true
    @AppStorage(Store.menuShowsDoneKey) private var menuShowsDone = false
    @AppStorage(Updater.autoInstallKey) private var autoInstallUpdates = true
    @ObservedObject private var updater = Updater.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var startAtLogin = LoginItem.isEnabled
    @State private var loginError: String?
    /// One row open at a time keeps the popover a sensible height.
    @State private var expanded: String?
    @State private var refreshTurns = 0
    /// Agents that just finished or just started needing you, for a moment:
    /// their mark plays a cue as the row lands in its new section.
    @State private var cues: Set<String> = []
    /// Whether the popover is on screen. The menu bar window keeps its views
    /// alive while closed, so the spinners pause on this.
    @State private var open = true

    /// Offscreen snapshots can't draw a ScrollView.
    private let scrolls: Bool

    init(store: Store, initiallyExpanded: String? = nil, scrolls: Bool = true) {
        self.store = store
        self.scrolls = scrolls
        _expanded = State(initialValue: initiallyExpanded)
    }

    private var visible: [Session] {
        showShells ? store.sessions : store.agents
    }

    struct Section: Identifiable {
        let title: String
        let color: Color?
        let symbol: String?
        let rows: [Session]
        /// A small text button on the right of the title.
        var action: (label: String, help: String, run: () -> Void)? = nil
        var id: String { title }
    }

    /// One section per status, in the order that asks the most of you first.
    private var sections: [Section] {
        let past = Date.distantPast
        func rows(_ keep: (Session) -> Bool) -> [Session] { visible.filter(keep) }
        return [
            // Waiting longest first.
            Section(title: "Needs you", color: .orange, symbol: "hand.raised.fill",
                    rows: rows(\.needsYou).sorted { ($0.statusSince ?? past) < ($1.statusSince ?? past) }),
            // Most recently finished first.
            Section(title: "Done", color: .green, symbol: "checkmark",
                    rows: rows(\.isDone).sorted { ($0.statusSince ?? past) > ($1.statusSince ?? past) },
                    action: ("Mark all seen", "Move these to Idle", { store.markAllSeen() })),
            // Longest-running first.
            Section(title: "Working", color: .blue, symbol: nil,
                    rows: rows { $0.status == "working" }.sorted { ($0.taskStart ?? past) < ($1.taskStart ?? past) }),
            Section(title: "Idle", color: nil, symbol: nil,
                    rows: rows { $0.status == "idle" || ($0.status == "done" && $0.seen) }.sorted { ($0.statusSince ?? past) > ($1.statusSince ?? past) }),
            Section(title: "Shells", color: nil, symbol: nil,
                    rows: rows { !$0.isAgent }.sorted { ($0.space, $0.address) < ($1.space, $1.address) }),
        ].filter { !$0.rows.isEmpty }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if !store.missingTools.isEmpty {
                // Without the tools nothing below can work: setup help replaces
                // the list and the raw "not found" error.
                SetupView(store: store, missing: store.missingTools)
                UpdateBanner(updater: updater)
            } else {
                if let message = store.error ?? loginError {
                    ErrorBanner(message: message)
                }
                UpdateBanner(updater: updater)
                content
            }
            Divider()
            footer
        }
        .frame(width: 400)
        .background { if !snapshot { PinWindowTop { open = $0 } } }
        .environment(\.popoverOpen, open)
        .onChange(of: Set(store.agents.filter(\.isDone).map(\.address))) { old, new in cue(new.subtracting(old)) }
        .onChange(of: Set(store.agents.filter(\.needsYou).map(\.address))) { old, new in cue(new.subtracting(old)) }
        .onAppear { startAtLogin = LoginItem.isEnabled }
    }

    /// The tallest the list may be: leaves room for the header, footer and
    /// menu bar on this screen, so the popover never runs off it.
    private var listMaxHeight: CGFloat {
        let screen = NSScreen.main?.visibleFrame.height ?? 800
        return max(240, min(620, screen - 140))
    }

    @ViewBuilder private var content: some View {
        if visible.isEmpty {
            if store.error == nil { emptyState }
        } else if scrolls {
            FitScroll(maxHeight: listMaxHeight) { list }
        } else {
            list
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "moon.zzz")
                .font(.system(size: 22, weight: .light))
                .foregroundStyle(.tertiary)
            Text(showShells ? "No live terminals" : "No agents running")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(sections) { section in
                VStack(alignment: .leading, spacing: section.title == "Needs you" ? 4 : 2) {
                    sectionTitle(section)
                    ForEach(section.rows) { s in
                        // No matchedGeometryEffect glide between sections: it
                        // scales the leaving row, and a zero size gave a
                        // non-finite transform that AppKit aborts on (0.4.0).
                        row(s)
                            .transition(.opacity)
                    }
                }
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        // Only a change of order or membership animates, not every refresh.
        .animation(reduceMotion ? nil : .smooth(duration: 0.35), value: layoutKey)
    }

    private func cue(_ addresses: Set<String>) {
        guard !addresses.isEmpty, !reduceMotion else { return }
        Log.write("cue \(addresses.sorted().joined(separator: " "))")
        cues.formUnion(addresses)
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            cues.subtract(addresses)
        }
    }

    /// Which rows sit in which section, in order.
    private var layoutKey: [String] {
        sections.flatMap { [$0.id] + $0.rows.map(\.address) }
    }

    private func sectionTitle(_ section: Section) -> some View {
        HStack(spacing: 4) {
            if let symbol = section.symbol { Image(systemName: symbol).font(.system(size: 9, weight: .bold)) }
            Text(section.title.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.4)
            Spacer(minLength: 0)
            if let action = section.action {
                Button(action.label, action: action.run)
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .help(action.help)
            }
        }
        .foregroundStyle(section.color.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.tertiary))
        .padding(.horizontal, 10)
        .padding(.bottom, 2)
    }

    private func row(_ s: Session) -> some View {
        SessionRow(
            store: store,
            session: s,
            expanded: expanded == s.address,
            cue: cues.contains(s.address),
            onToggle: {
                // Critically damped: settles without bounce.
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.25)) {
                    expanded = expanded == s.address ? nil : s.address
                }
            }
        )
    }

    private var header: some View {
        HStack(spacing: 6) {
            Text("Herdr")
                .font(.system(size: 13, weight: .semibold))
            if !store.connected {
                Pill(text: "Offline", color: .secondary)
                    .help("Not connected to herdr-core. Retrying.")
            }
            Spacer()
            if store.blockedCount > 0 {
                Pill(text: "\(store.blockedCount) need you", color: .orange, solid: true)
                    .transition(pillTransition)
            }
            if store.doneCount > 0 {
                Pill(text: "\(store.doneCount) done", color: .green)
                    .transition(pillTransition)
            }
            if store.workingCount > 0 {
                Pill(text: "\(store.workingCount) working", color: .blue)
                    .transition(pillTransition)
            }
            if store.blockedCount == 0 && store.workingCount == 0 && store.doneCount == 0 && !store.agents.isEmpty {
                Text("All quiet")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .animation(reduceMotion ? nil : .smooth(duration: 0.3),
                   value: [store.blockedCount, store.doneCount, store.workingCount])
    }

    private var pillTransition: AnyTransition {
        reduceMotion ? .opacity : .scale(scale: 0.85).combined(with: .opacity)
    }

    private var footer: some View {
        HStack(spacing: 2) {
            if snapshot {
                Image(systemName: "gearshape")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 24)
            } else {
            Menu {
                Toggle("Show shells", isOn: $showShells)
                Divider()
                Toggle("Notify when an agent needs you", isOn: $notifyBlocked)
                Toggle("Notify when an agent finishes", isOn: $notifyDone)
                Picker("Finished alerts", selection: $finishedMinSeconds) {
                    Text("For every task").tag(0)
                    Text("For tasks over 30 seconds").tag(30)
                    Text("For tasks over 1 minute").tag(60)
                    Text("For tasks over 2 minutes").tag(120)
                    Text("For tasks over 5 minutes").tag(300)
                }
                .disabled(!notifyDone)
                Toggle("Stay quiet about agents on screen in Herdr", isOn: $quietWhileWatching)
                    .disabled(!notifyBlocked && !notifyDone)
                Toggle("Show finished count in menu bar", isOn: $menuShowsDone)
                Divider()
                if updater.isEnabled {
                    Button("Check for Updates…") { updater.check(userInitiated: true) }
                    Toggle("Install updates automatically", isOn: $autoInstallUpdates)
                }
                Text("Herdr Bar \(updater.currentVersion)\(updater.isEnabled ? "" : " (local build, no updates)")")
                Divider()
                Toggle("Start at login", isOn: Binding(
                    get: { startAtLogin },
                    set: { on in
                        do {
                            try LoginItem.set(on)
                            loginError = nil
                        } catch {
                            loginError = "Start at login: \(error.localizedDescription)"
                        }
                        startAtLogin = LoginItem.isEnabled
                    }
                ))
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 12, weight: .medium))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 26, height: 24)
            .help("Settings")
            }

            Spacer()

            IconButton(symbol: "macwindow", help: "Open Herdr") { store.openHerdr() }
            IconButton(symbol: "arrow.clockwise", help: "Refresh",
                       rotation: .degrees(Double(refreshTurns) * 360)) {
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.5)) { refreshTurns += 1 }
                store.refresh()
            }
            IconButton(symbol: "power", help: "Quit Herdr Bar") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }
}

// MARK: - Row

struct SessionRow: View {
    @ObservedObject var store: Store
    let session: Session
    let expanded: Bool
    var cue = false
    let onToggle: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Offscreen snapshots can't draw a ScrollView.
    @Environment(\.snapshotMode) private var snapshot
    @State private var hover = false
    /// nil until the first read lands; later reads replace it without a flash.
    @State private var screen: [String]?
    @State private var draft = ""
    @State private var sending = false
    @State private var sendNote: (text: String, isError: Bool)?
    @FocusState private var fieldFocused: Bool

    private var isBlocked: Bool { session.status == "blocked" }
    private var canSend: Bool {
        !sending && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            summaryRow
            if expanded {
                detailPanel
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -4)))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(rowBackground)
        .onHover { on in
            withAnimation(reduceMotion ? nil : .easeOut(duration: on ? 0.1 : 0.2)) { hover = on }
        }
        // Re-read the screen when the row opens and whenever the agent moves on.
        .task(id: "\(expanded)-\(session.status ?? "")-\(session.turn ?? 0)") {
            guard expanded else { return }
            screen = await store.peek(session)
        }
    }

    /// Rows that need the person carry a tinted plate and border, so they
    /// read as different at a glance, not only by color of a small dot.
    @ViewBuilder private var rowBackground: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        if session.needsYou {
            shape
                .fill(session.statusColor.opacity(hover || expanded ? 0.2 : 0.14))
                .overlay(shape.strokeBorder(session.statusColor.opacity(0.45), lineWidth: 1))
        } else {
            shape.fill(Color.primary.opacity(expanded ? 0.06 : hover ? 0.05 : 0))
        }
    }

    private var summaryRow: some View {
        HStack(spacing: 6) {
            Button { store.focus(session) } label: {
                HStack(spacing: 10) {
                    StatusDot(session: session, cue: cue)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(session.title)
                            .font(.system(size: 13, weight: session.needsYou ? .semibold : .medium))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Text(detail)
                            .font(.system(size: 11))
                            .foregroundStyle(session.needsYou ? AnyShapeStyle(session.statusColor) : AnyShapeStyle(.secondary))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Spacer(minLength: 6)
                    // The section, hand and orange plate already say "needs you".
                    StatusAge(session: session)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle(scale: 0.985))
            .help(session.tooltip)

            if session.isDone {
                Button { store.markSeen([session]) } label: {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(hover ? .secondary : .tertiary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle(scale: 0.9))
                .help("Mark as seen (moves it to Idle)")
            }

            Button(action: onToggle) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(expanded || hover ? .secondary : .tertiary)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle(scale: 0.9))
            .help(expanded ? "Hide" : session.isAgent ? "Peek and reply" : "Peek")
        }
    }

    private var detailPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            peekBox

            if !session.isAgent {
                // Text sent to a shell would run as a command: peek only.
                EmptyView()
            } else if isBlocked {
                HStack(spacing: 8) {
                    Image(systemName: "hand.raised.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                    Text("Waiting on a prompt")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Answer in Herdr") { store.focus(session) }
                        .controlSize(.small)
                }
            } else {
                replyField
            }

            if let note = sendNote {
                Label(note.text, systemImage: note.isError ? "exclamationmark.triangle.fill" : "checkmark")
                    .font(.system(size: 11))
                    .foregroundStyle(note.isError ? Color.orange : Color.green)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -3)))
            }
        }
        .onAppear { if session.isAgent && !isBlocked { fieldFocused = true } }
    }

    /// Long output scrolls inside the box, starting at its end, so an open row
    /// never pushes the popover off the screen.
    @ViewBuilder private var peekBox: some View {
        if snapshot {
            peekPlate
        } else {
            FitScroll(maxHeight: 220, startAtBottom: true) { peekContent }
                .padding(8)
                .background(peekBackground)
        }
    }

    private var peekPlate: some View {
        peekContent.padding(8).background(peekBackground)
    }

    private var peekBackground: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(Color.black.opacity(0.18))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
            )
    }

    private var peekContent: some View {
        Group {
            if let screen {
                if screen.isEmpty {
                    Text(session.isAgent ? "No output yet" : "Nothing on screen")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else if session.isAgent {
                    // Agent output is prose: the system font fits the
                    // terminal's line width without wrapping again.
                    Text(Self.dedent(screen).joined(separator: "\n"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineSpacing(2)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(screen.enumerated()), id: \.offset) { _, line in
                            Text(line.isEmpty ? " " : line)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, minHeight: 48)
            }
        }
    }

    private var replyField: some View {
        HStack(spacing: 4) {
            TextField("Message \(session.agent ?? "agent")", text: $draft)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .focused($fieldFocused)
                .disabled(sending)
                .onSubmit(send)
            Button(action: send) {
                Group {
                    if sending {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 18))
                            .foregroundStyle(canSend ? Color.accentColor : Color.secondary.opacity(0.35))
                    }
                }
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle(scale: 0.9))
            .disabled(!canSend)
            .help("Send (Return)")
        }
        .padding(.leading, 10)
        .padding(.trailing, 3)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(fieldFocused ? Color.accentColor.opacity(0.6) : Color.primary.opacity(0.1), lineWidth: 1)
        )
    }

    /// Removes the indent every line shares (agents indent their replies).
    static func dedent(_ lines: [String]) -> [String] {
        let indent = lines.filter { !$0.isEmpty }
            .map { $0.prefix { $0 == " " }.count }.min() ?? 0
        return lines.map { String($0.dropFirst(min(indent, $0.count))) }
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !sending else { return }
        sending = true
        sendNote = nil
        Task {
            // hc holds a send while a person is mid-draft in that terminal (up to 60 s).
            let result = await store.send(text, to: session)
            sending = false
            switch result {
            case .success:
                draft = ""
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.25)) { sendNote = ("Sent", false) }
                try? await Task.sleep(for: .seconds(1))
                screen = await store.peek(session)
                try? await Task.sleep(for: .seconds(1))
                withAnimation(.easeOut(duration: 0.2)) {
                    if sendNote?.isError == false { sendNote = nil }
                }
            case .failure(let error):
                sendNote = ("\(error)", true)
            }
        }
    }

    /// The space, then what's worth knowing beyond the section: what it's
    /// doing or waiting on, else which agent (or program) it is.
    private var detail: String {
        var parts = [session.space]
        if session.needsYou || session.status == "working" {
            parts.append(session.activity)
        } else if let agent = session.agent {
            parts.append(agent)
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Pieces

/// The row's leading mark: a hand or warning when the agent needs you, the
/// system spinner while it works, else a dot in the status color.
struct StatusDot: View {
    let session: Session
    /// Play the finish ring or the hand bounce: the row just got here.
    var cue = false
    @Environment(\.snapshotMode) private var snapshot
    @Environment(\.popoverOpen) private var popoverOpen
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Bumped when an agent finishes while the popover is open: one ring
    /// spreads from the dot.
    @State private var pings = 0
    /// Bumped when the agent starts needing you, to bounce the hand once.
    @State private var nudge = 0

    private struct Ring {
        var scale: CGFloat = 1
        var opacity: Double = 0
    }

    var body: some View {
        mark
            .frame(width: 14, height: 14)
            .background {
                Circle()
                    .stroke(session.statusColor, lineWidth: 1.5)
                    .frame(width: 8, height: 8)
                    .keyframeAnimator(initialValue: Ring(), trigger: pings) { ring, value in
                        ring.scaleEffect(value.scale).opacity(value.opacity)
                    } keyframes: { _ in
                        // MoveKeyframe, never a zero-length LinearKeyframe: that
                        // before a CubicKeyframe makes every value of the track
                        // NaN, and AppKit aborts on the NaN scale (0.4.0-0.4.3).
                        KeyframeTrack(\.scale) {
                            MoveKeyframe(1)
                            CubicKeyframe(2.8, duration: 0.9)
                        }
                        KeyframeTrack(\.opacity) {
                            MoveKeyframe(0.9)
                            CubicKeyframe(0, duration: 0.9)
                        }
                    }
            }
            .onAppear { if cue { play() } }
            .onChange(of: cue) { _, on in if on { play() } }
    }

    private func play() {
        if session.needsYou { nudge += 1 } else if session.isDone { pings += 1 }
    }

    @ViewBuilder private var mark: some View {
        Group {
            if session.needsYou {
                Image(systemName: session.status == "error" ? "exclamationmark.triangle.fill" : "hand.raised.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(session.statusColor)
                    .symbolEffect(.bounce, options: .speed(1.2), value: nudge)
            } else if session.status == "working" {
                Spinner(still: snapshot, paused: !popoverOpen)
            } else {
                Image(systemName: "circle.fill")
                    .font(.system(size: 7))
                    .foregroundStyle(session.statusColor)
            }
        }
        .transition(reduceMotion ? .opacity : .scale(scale: 0.5).combined(with: .opacity))
        .id(session.needsYou ? "needs" : session.status ?? "shell")
        .animation(reduceMotion ? nil : .spring(duration: 0.3, bounce: 0.3), value: session.status)
    }
}

/// A turning arc, drawn by SwiftUI. Not ProgressView: that is an AppKit view,
/// and AppKit aborts the app when a transition hands it a non-finite scale.
/// `still` draws one frame, for offscreen snapshots.
struct Spinner: View {
    var still = false
    /// Stops the frames (and their CPU) while nobody can see it.
    var paused = false

    var body: some View {
        TimelineView(.animation(paused: still || paused)) { context in
            let turn = still ? 0 : context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.9) / 0.9
            Circle()
                .trim(from: 0, to: 0.7)
                .stroke(Color.secondary, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                .frame(width: 9, height: 9)
                .rotationEffect(.degrees(-90 + turn * 360))
        }
    }
}

/// The time on the right of a row. Working: how long the task has run,
/// pauses for prompts included. Blocked: how long it has waited for you.
/// Otherwise: how long ago it stopped.
struct StatusAge: View {
    let session: Session

    var body: some View {
        if let since = session.status == "working" ? session.taskStart : session.statusSince {
            TimelineView(.periodic(from: .now, by: 15)) { context in
                let elapsed = context.date.timeIntervalSince(since)
                Text(text(elapsed))
                    .font(.system(size: 11, weight: session.status == "working" ? .medium : .regular))
                    .monospacedDigit()
                    .foregroundStyle(session.status == "working" ? .secondary : .tertiary)
                    .help(help(elapsed, since: since))
            }
        }
    }

    private func text(_ elapsed: TimeInterval) -> String {
        session.status == "working" ? Self.duration(elapsed) : Self.short(elapsed)
    }

    private func help(_ elapsed: TimeInterval, since: Date) -> String {
        let clock = since.formatted(date: .omitted, time: .shortened)
        switch session.status {
        case "working":
            let waited = session.statusSince.map { $0 > since } ?? false
            return "Working for \(Self.duration(elapsed)), since \(clock)" + (waited ? ", including time waiting for you" : "")
        case "blocked", "error":
            return "Waiting since \(clock)"
        default:
            return "Stopped at \(clock)"
        }
    }

    /// "<1m", "14m", "1h 05m": precise enough to watch a task grow.
    static func duration(_ seconds: TimeInterval) -> String {
        let m = Int(seconds / 60)
        if m < 1 { return "<1m" }
        if m < 60 { return "\(m)m" }
        return String(format: "%dh %02dm", m / 60, m % 60)
    }

    /// "now", "6m", "2h", "3d": for how long ago something happened.
    static func short(_ seconds: TimeInterval) -> String {
        let m = Int(seconds / 60)
        if m < 1 { return "now" }
        if m < 60 { return "\(m)m" }
        if m < 60 * 24 { return "\(m / 60)h" }
        return "\(m / 60 / 24)d"
    }
}

/// A small tinted capsule for a count or a status.
struct Pill: View {
    let text: String
    let color: Color
    /// Solid fill for what needs action; tinted for information.
    var solid = false

    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: solid ? .semibold : .medium))
            .monospacedDigit()
            .contentTransition(.numericText())
            .foregroundStyle(solid ? Color.white : color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(solid ? color : color.opacity(0.15)))
    }
}

/// Shown instead of the list when `hc` or `herdr-app` can't be found.
struct SetupView: View {
    @ObservedObject var store: Store
    let missing: [String]

    private var herdrApp: URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: "dev.herdr.app")
    }

    private var tools: String {
        missing.map { "`\($0)`" }.joined(separator: " and ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "wrench.and.screwdriver")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.orange)
                Text("Herdr Bar needs herdr-core")
                    .font(.system(size: 13, weight: .semibold))
            }

            Text(.init("Couldn't find \(tools). Herdr installs them in `~/.local/bin` with herdr-core."
                       + (herdrApp == nil ? " Herdr doesn't seem to be installed on this Mac." : "")))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 2) {
                Text("Looked in")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.tertiary)
                ForEach(HC.searchDirs, id: \.self) { dir in
                    Text((dir as NSString).abbreviatingWithTildeInPath)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                Text("and your PATH")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
            }

            Text("This clears by itself once they're found.")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)

            HStack(spacing: 8) {
                Spacer()
                if herdrApp != nil {
                    Button("Open Herdr") { store.openHerdr() }
                        .controlSize(.small)
                }
                Button("Check Again") { store.refresh() }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ErrorBanner: View {
    let message: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 11))
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.orange.opacity(0.1))
        )
        .padding(.horizontal, 10)
        .padding(.top, 10)
    }
}

/// Update status under the header: available, installing, up to date, or failed.
struct UpdateBanner: View {
    @ObservedObject var updater: Updater

    var body: some View {
        switch updater.state {
        case .idle:
            EmptyView()
        case .checking:
            row(tint: .secondary) {
                ProgressView().controlSize(.mini)
                Text("Checking for updates…")
            }
        case .upToDate:
            row(tint: .secondary) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text("Herdr Bar \(updater.currentVersion) is up to date")
                Spacer()
                Button("OK") { updater.dismiss() }.controlSize(.small)
            }
        case .available(let version):
            row(tint: .accentColor) {
                Image(systemName: "arrow.down.circle.fill").foregroundStyle(Color.accentColor)
                Text("Herdr Bar \(version) is available")
                Spacer()
                if let page = updater.release?.page {
                    Button("What's new") { NSWorkspace.shared.open(page) }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                }
                Button("Install") { updater.install() }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
            }
        case .installing(let version):
            row(tint: .accentColor) {
                ProgressView().controlSize(.mini)
                Text("Installing Herdr Bar \(version)…")
            }
        case .failed(let message):
            row(tint: .orange) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(message).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("OK") { updater.dismiss() }.controlSize(.small)
            }
        }
    }

    private func row<Content: View>(tint: Color, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 8) { content() }
            .font(.system(size: 11))
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(tint.opacity(0.1)))
            .padding(.horizontal, 10)
            .padding(.top, 10)
    }
}

/// A ScrollView as tall as its content, up to `maxHeight`. In a menu bar
/// window a ScrollView has no height of its own, so this measures the content
/// and sets the height: short content shows whole, long content scrolls.
struct FitScroll<Content: View>: View {
    let maxHeight: CGFloat
    /// Start scrolled to the end (for terminal output).
    var startAtBottom = false
    @ViewBuilder let content: () -> Content
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        ScrollView(.vertical) {
            content()
                .background(GeometryReader { g in
                    Color.clear.preference(key: ContentHeightKey.self, value: g.size.height)
                })
        }
        .defaultScrollAnchor(startAtBottom ? .bottom : .top)
        .scrollIndicators(contentHeight > maxHeight ? .automatic : .never)
        .frame(height: min(contentHeight, maxHeight))
        .onPreferenceChange(ContentHeightKey.self) { contentHeight = $0 }
    }
}

private struct ContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Footer icon with a hover plate and press feedback.
struct IconButton: View {
    let symbol: String
    let help: String
    var rotation: Angle = .zero
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .rotationEffect(rotation)
                .foregroundStyle(hover ? .primary : .secondary)
                .frame(width: 26, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.primary.opacity(hover ? 0.08 : 0))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(scale: 0.92))
        .onHover { on in withAnimation(.easeOut(duration: on ? 0.1 : 0.2)) { hover = on } }
        .help(help)
    }
}

/// Instant feedback on press: a slight scale, released quickly.
struct PressStyle: ButtonStyle {
    var scale: CGFloat = 0.97

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}
