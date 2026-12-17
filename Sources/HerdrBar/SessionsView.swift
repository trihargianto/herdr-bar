import SwiftUI

// MARK: - Session helpers

extension Session {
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

    /// Blocked (a prompt is waiting) or errored: the person has to act.
    var needsYou: Bool { phase == .attention }

    /// Hover text with the details the row leaves out.
    var tooltip: String {
        var parts = [address]
        if let agent { parts.append(agent) }
        if let t = turn, t > 0 { parts.append("turn \(t)") }
        if let dir = workDir { parts.append((dir as NSString).abbreviatingWithTildeInPath) }
        return "Show details\n" + parts.joined(separator: " · ")
    }
}

// MARK: - Popover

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
    @AppStorage(AppTheme.key) private var themeName = AppTheme.automatic.rawValue
    @AppStorage("idleExpanded") private var idleExpanded = false
    @AppStorage("shellsExpanded") private var shellsExpanded = false
    @ObservedObject private var updater = Updater.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var startAtLogin = LoginItem.isEnabled
    @State private var loginError: String?
    /// The agent whose detail page is open; nil shows the overview.
    @State private var selected: String?
    /// The theme chooser page is open.
    @State private var themesOpen = false
    /// Show only one state. Chosen from the overview.
    @State private var filter: Phase?
    /// States whose long lists are opened up in full.
    @State private var showingAll: Set<Phase> = []
    @State private var refreshTurns = 0
    /// Agents that just finished or just started needing you, for a moment:
    /// their mark plays a cue as the row lands in its new section.
    @State private var cues: Set<String> = []
    /// Whether the popover is on screen. The menu bar window keeps its views
    /// alive while closed, so the animations pause on this.
    @State private var open = true

    /// Offscreen snapshots can't draw a ScrollView.
    private let scrolls: Bool
    /// Rows shown per section before "Show more".
    private static let rowLimit = 8

    private var theme: AppTheme { AppTheme(rawValue: themeName) ?? .automatic }

    init(store: Store, initiallyOpen: String? = nil, scrolls: Bool = true, filter: Phase? = nil,
         themesOpen: Bool = false) {
        self.store = store
        _themesOpen = State(initialValue: themesOpen)
        self.scrolls = scrolls
        _selected = State(initialValue: initiallyOpen)
        _filter = State(initialValue: filter)
    }

    // MARK: Data

    private func rows(_ phase: Phase) -> [Session] {
        let past = Date.distantPast
        let pool = phase == .shell ? (showShells ? store.sessions : []) : store.agents
        let matching = pool.filter { $0.phase == phase }
        switch phase {
        case .attention: return matching.sorted { ($0.statusSince ?? past) < ($1.statusSince ?? past) }   // waiting longest first
        case .working: return matching.sorted { ($0.taskStart ?? past) < ($1.taskStart ?? past) }          // longest-running first
        case .done, .idle: return matching.sorted { ($0.statusSince ?? past) > ($1.statusSince ?? past) }  // most recent first
        case .shell: return matching.sorted { ($0.space, $0.address) < ($1.space, $1.address) }
        }
    }

    private var counts: [StateCount] {
        [Phase.attention, .working, .done, .idle].compactMap { p in
            let n = store.agents.filter { $0.phase == p }.count
            return n > 0 ? StateCount(phase: p, count: n) : nil
        }
    }

    private var visibleCount: Int {
        Phase.allCases.reduce(0) { $0 + rows($1).count }
    }

    /// Which rows sit in which section, in order.
    private var layoutKey: [String] {
        Phase.allCases.flatMap { p in [p.id] + rows(p).map(\.address) } + [filter?.id ?? "", "\(idleExpanded)\(shellsExpanded)\(showingAll.count)"]
    }

    // MARK: Body

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if !store.missingTools.isEmpty {
                // Without the tools nothing below can work: setup help replaces
                // the list and the raw "not found" error.
                SetupView(store: store, missing: store.missingTools)
                UpdateBanner(updater: updater)
            } else {
                if let message = loginError ?? (store.hasLoaded ? store.error : nil) {
                    ErrorBanner(message: message)
                }
                UpdateBanner(updater: updater)
                if store.hasLoaded, !store.connected, visibleCount > 0 {
                    OfflineNote()
                }
                page
            }
            hairline
            footer
        }
        .frame(width: HB.width)
        .background { Backdrop() }
        .background { if !snapshot { PinWindowTop(onVisible: { open = $0 }, appearance: theme.appearance) } }
        .environment(\.popoverOpen, open)
        .environment(\.theme, theme)
        .onChange(of: Set(store.agents.filter(\.isDone).map(\.address))) { old, new in cue(new.subtracting(old)) }
        .onChange(of: Set(store.agents.filter(\.needsYou).map(\.address))) { old, new in cue(new.subtracting(old)) }
        .onChange(of: counts) { _, now in
            // A filter on a state nobody is in any more shows nothing: drop it.
            if let f = filter, !now.contains(where: { $0.phase == f }) { filter = nil }
        }
        .onAppear { startAtLogin = LoginItem.isEnabled }
    }

    private var hairline: some View {
        Rectangle().fill(Surface.hairline).frame(height: 0.5)
    }

    /// The tallest the list may be: leaves room for the header, footer and
    /// menu bar on this screen, so the popover never runs off it.
    private var listMaxHeight: CGFloat {
        let screen = NSScreen.main?.visibleFrame.height ?? 800
        return max(240, min(620, screen - 150))
    }

    // MARK: Pages

    @ViewBuilder private var page: some View {
        ZStack(alignment: .top) {
            if themesOpen {
                ThemePage { navigateThemes(false) }
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(x: 28)))
            } else if let selected {
                DetailView(store: store, address: selected, onBack: { navigate(to: nil) })
                    .transition(reduceMotion ? .opacity : .asymmetric(
                        insertion: .opacity.combined(with: .offset(x: 28)),
                        removal: .opacity.combined(with: .offset(x: 28))))
            } else {
                overviewPage
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(x: -28)))
            }
        }
        .clipped()
    }

    private func navigateThemes(_ on: Bool) {
        withAnimation(reduceMotion ? nil : HB.Motion.navigate) { themesOpen = on }
    }

    private func navigate(to address: String?) {
        withAnimation(reduceMotion ? nil : HB.Motion.navigate) { selected = address }
    }

    @ViewBuilder private var overviewPage: some View {
        if !store.hasLoaded {
            if let message = store.error {
                UnavailableState(message: message, retrying: false, store: store)
            } else {
                LoadingState()
            }
        } else if visibleCount == 0 && store.agents.isEmpty {
            if !store.connected {
                UnavailableState(message: nil, retrying: true, store: store)
            } else if store.error == nil {
                EmptyState(showShells: showShells, store: store)
            }
        } else if scrolls {
            FitScroll(maxHeight: listMaxHeight) { list }
        } else {
            list
        }
    }

    // MARK: List

    private var list: some View {
        VStack(alignment: .leading, spacing: HB.Space.lg) {
            if !store.agents.isEmpty { overview }
            if let filter { filterNote(filter) }
            if visibleCount == 0 {
                // Only shells exist and they're hidden: say so instead of showing nothing.
                EmptyState(showShells: showShells, store: store)
            }
            attentionSection
            workingSection
            doneSection
            collapsibleSection(.idle, expanded: $idleExpanded)
            collapsibleSection(.shell, expanded: $shellsExpanded)
        }
        .padding(.horizontal, HB.Space.md + 2)
        .padding(.top, HB.Space.sm)
        .padding(.bottom, HB.Space.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        // Only a change of order or membership animates, not every refresh.
        .animation(reduceMotion ? nil : HB.Motion.list, value: layoutKey)
    }

    private var rowTransition: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -5))
    }

    private func shows(_ phase: Phase) -> Bool { filter == nil || filter == phase }

    private func cue(_ addresses: Set<String>) {
        guard !addresses.isEmpty, !reduceMotion else { return }
        Log.write("cue \(addresses.sorted().joined(separator: " "))")
        cues.formUnion(addresses)
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            cues.subtract(addresses)
        }
    }

    // MARK: Overview

    private func toggleFilter(_ phase: Phase) {
        withAnimation(reduceMotion ? nil : HB.Motion.list) {
            filter = filter == phase ? nil : phase
            if filter == .idle { idleExpanded = true }
        }
    }

    @ViewBuilder private var overview: some View {
        switch theme.overview {
        case .ring: ringOverview
        case .strip:
            OverviewStrip(counts: counts, filter: filter, toggle: toggleFilter)
        case .tiles:
            OverviewTiles(counts: counts, filter: filter, toggle: toggleFilter)
        }
    }

    private var ringOverview: some View {
        HStack(spacing: HB.Space.lg + 2) {
            StateDonut(counts: counts, total: store.agents.count)
                .frame(width: 84, height: 84)
            VStack(spacing: 1) {
                ForEach(counts) { c in
                    OverviewRow(phase: c.phase, count: c.count, active: filter == c.phase) {
                        withAnimation(reduceMotion ? nil : HB.Motion.list) {
                            filter = filter == c.phase ? nil : c.phase
                            if filter == .idle { idleExpanded = true }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, HB.Space.lg)
        .padding(.vertical, HB.Space.md + 2)
        .background(OverviewPlate())
        .accessibilityElement(children: .contain)
    }

    private func filterNote(_ f: Phase) -> some View {
        HStack(spacing: 6) {
            Text("Showing \(f.label.lowercased()) only")
                .font(HB.Font.activity)
                .foregroundStyle(.secondary)
            Spacer()
            Button("Show all") { withAnimation(reduceMotion ? nil : HB.Motion.list) { filter = nil } }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Tone.teal.ink)
        }
        .padding(.horizontal, HB.Space.md + 2)
    }

    // MARK: Sections

    @ViewBuilder private var attentionSection: some View {
        let list = shows(.attention) ? rows(.attention) : []
        if !list.isEmpty {
            VStack(spacing: HB.Space.md) {
                ForEach(list) { s in
                    AttentionCard(store: store, session: s, cue: cues.contains(s.address)) { navigate(to: s.address) }
                        .transition(rowTransition)
                }
            }
        }
    }

    @ViewBuilder private var workingSection: some View {
        let list = shows(.working) ? rows(.working) : []
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 1) {
                SectionHeader(title: "Working", count: list.count)
                limited(.working, list)
            }
        }
    }

    @ViewBuilder private var doneSection: some View {
        let list = shows(.done) ? rows(.done) : []
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 1) {
                SectionHeader(title: "Done", count: list.count,
                              action: ("Mark all seen", "Move these to Idle", { store.markAllSeen() }))
                limited(.done, list)
            }
        }
    }

    @ViewBuilder private func collapsibleSection(_ phase: Phase, expanded: Binding<Bool>) -> some View {
        let list = shows(phase) ? rows(phase) : []
        if !list.isEmpty {
            // Asking for these (a filter) opens them.
            let isOpen = Binding<Bool>(get: { expanded.wrappedValue || filter == phase }, set: { expanded.wrappedValue = $0 })
            VStack(alignment: .leading, spacing: 1) {
                SectionHeader(title: phase.label, count: list.count, expanded: isOpen)
                if isOpen.wrappedValue { limited(phase, list) }
            }
        }
    }

    /// Rows up to the limit, then a button for the rest.
    @ViewBuilder private func limited(_ phase: Phase, _ list: [Session]) -> some View {
        let all = showingAll.contains(phase)
        let shown = all ? list : Array(list.prefix(Self.rowLimit))
        ForEach(shown) { s in
            SessionRow(store: store, session: s, cue: cues.contains(s.address)) { navigate(to: s.address) }
                .transition(rowTransition)
        }
        if list.count > Self.rowLimit {
            Button {
                withAnimation(reduceMotion ? nil : HB.Motion.list) {
                    if all { showingAll.remove(phase) } else { showingAll.insert(phase) }
                }
            } label: {
                Text(all ? "Show fewer" : "Show \(list.count - Self.rowLimit) more")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle(scale: 0.99))
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: HB.Space.md) {
            Image(systemName: "dot.radiowaves.left.and.right")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Tone.teal.ink)
                .frame(width: 24, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: HB.Radius.control, style: .continuous)
                        .fill(Tone.teal.solid.opacity(0.17))
                )
                .accessibilityHidden(true)
            Text("Herdr Bar")
                .font(HB.Font.brand)
            if !store.connected {
                Pill(text: store.hasLoaded ? "Offline" : "Connecting", symbol: "bolt.slash.fill", tone: .idle)
                    .help("Not connected to herdr-core. Retrying.")
                    .transition(.opacity)
            }
            Spacer()
            settingsMenu
        }
        .padding(.horizontal, HB.Space.lg + 2)
        .padding(.top, HB.Space.lg)
        .padding(.bottom, HB.Space.sm)
        .animation(reduceMotion ? nil : HB.Motion.list, value: store.connected)
    }

    @ViewBuilder private var settingsMenu: some View {
        let glyph = Image(systemName: "gearshape")
            .font(.system(size: 12, weight: .medium))
        if snapshot {
            glyph
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .background(SettingsPlate())
        } else {
            Menu {
                Toggle("Show shells", isOn: $showShells)
                Button("Theme: \(theme.name)…") { navigateThemes(true) }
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
                glyph
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 28, height: 28)
            .background(SettingsPlate())
            .help("Settings")
            .accessibilityLabel("Settings")
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 2) {
            FooterLink(title: "Open Herdr", symbol: "arrow.up.forward.app") { store.openHerdr() }
                .help("Open Herdr")
            Spacer()
            IconButton(symbol: "arrow.clockwise", help: "Refresh",
                       rotation: .degrees(Double(refreshTurns) * 360)) {
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.5)) { refreshTurns += 1 }
                store.refresh()
            }
            .keyboardShortcut("r")
            IconButton(symbol: "power", help: "Quit Herdr Bar") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
        }
        .padding(.horizontal, HB.Space.md)
        .padding(.vertical, HB.Space.sm)
    }
}

// MARK: - Small views

private struct OverviewPlate: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        RoundedRectangle(cornerRadius: HB.Radius.card, style: .continuous)
            .fill(Surface.plate(scheme))
            .overlay(RoundedRectangle(cornerRadius: HB.Radius.card, style: .continuous)
                .strokeBorder(Surface.hairline, lineWidth: 0.5))
    }
}

private struct SettingsPlate: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        RoundedRectangle(cornerRadius: HB.Radius.control + 1, style: .continuous)
            .fill(Surface.plate(scheme))
            .overlay(RoundedRectangle(cornerRadius: HB.Radius.control + 1, style: .continuous)
                .strokeBorder(Surface.hairline, lineWidth: 0.5))
    }
}

/// A labeled footer action: the primary one, so it says what it does.
private struct FooterLink: View {
    let title: String
    let symbol: String
    let action: () -> Void
    @State private var hover = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 11.5, weight: .medium))
                Text(title).font(.system(size: 12.5, weight: .medium))
            }
            .foregroundStyle(hover ? .primary : .secondary)
            .padding(.horizontal, 9)
            .frame(height: 26)
            .background(
                RoundedRectangle(cornerRadius: HB.Radius.control, style: .continuous)
                    .fill(hover ? Surface.hover(scheme) : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(scale: 0.96))
        .onHover { on in withAnimation(reduceMotion ? nil : HB.Motion.hover) { hover = on } }
    }
}

private struct OfflineNote: View {
    var body: some View {
        Label("Offline. Showing what was last known.", systemImage: "bolt.slash.fill")
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, HB.Space.lg + 2)
            .padding(.vertical, HB.Space.xs)
    }
}

/// First moments after launch, before the first list arrives.
private struct LoadingState: View {
    var body: some View {
        VStack(spacing: 10) {
            ActivityRing(size: 20, tone: .teal)
            Text("Connecting to Herdr…")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 34)
        .accessibilityElement(children: .combine)
    }
}

/// Nothing is running. Says what to do, and offers the way there.
private struct EmptyState: View {
    let showShells: Bool
    @ObservedObject var store: Store

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "moon.zzz")
                .font(.system(size: 24, weight: .light))
                .foregroundStyle(Tone.teal.ink.opacity(0.8))
            Text(showShells ? "No live terminals" : "No agents running")
                .font(.system(size: 13, weight: .medium))
            Text("Start an agent in Herdr and it shows up here.")
                .font(HB.Font.activity)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 26)
        .padding(.horizontal, HB.Space.xl)
        .accessibilityElement(children: .contain)
    }
}

/// Herdr can't be reached: still connecting after a drop, or the first list failed.
private struct UnavailableState: View {
    let message: String?
    let retrying: Bool
    @ObservedObject var store: Store

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "bolt.horizontal.circle")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(Tone.attention.ink)
            Text("Can't reach Herdr")
                .font(.system(size: 13, weight: .medium))
            Text(message ?? (retrying ? "Retrying in the background. This clears by itself." : "Herdr isn't answering."))
                .font(HB.Font.activity)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(4)
                .truncationMode(.tail)
            Button { store.refresh() } label: { Label("Try again", systemImage: "arrow.clockwise") }
                .buttonStyle(PrimaryActionStyle(tone: .teal))
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
        .padding(.horizontal, HB.Space.xl)
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Setup and banners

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
                    .foregroundStyle(Tone.attention.ink)
                Text("Herdr Bar needs herdr-core")
                    .font(HB.Font.titleStrong)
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
                        .buttonStyle(SecondaryActionStyle())
                }
                Button("Check Again") { store.refresh() }
                    .buttonStyle(PrimaryActionStyle(tone: .teal))
            }
        }
        .padding(HB.Space.xl)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ErrorBanner: View {
    let message: String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Tone.attention.ink)
            Text(message)
                .foregroundStyle(.secondary)
                .lineLimit(4)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 11))
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: HB.Radius.row, style: .continuous)
                .fill(Tone.attention.solid.opacity(scheme == .dark ? 0.12 : 0.16))
        )
        .padding(.horizontal, HB.Space.md + 2)
        .padding(.top, HB.Space.sm)
        .accessibilityElement(children: .combine)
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
            row(tint: .idle) {
                ActivityRing(size: 13, tone: .teal)
                Text("Checking for updates…")
            }
        case .upToDate:
            row(tint: .idle) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Tone.done.ink)
                Text("Herdr Bar \(updater.currentVersion) is up to date")
                Spacer()
                Button("OK") { updater.dismiss() }.buttonStyle(.plain).foregroundStyle(Tone.teal.ink)
            }
        case .available(let version):
            row(tint: .teal) {
                Image(systemName: "arrow.down.circle.fill").foregroundStyle(Tone.teal.ink)
                Text("Herdr Bar \(version) is available")
                Spacer()
                if let page = updater.release?.page {
                    Button("What's new") { NSWorkspace.shared.open(page) }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                }
                Button("Install") { updater.install() }
                    .buttonStyle(PrimaryActionStyle(tone: .teal))
                    .controlSize(.small)
            }
        case .installing(let version):
            row(tint: .teal) {
                ActivityRing(size: 13, tone: .teal)
                Text("Installing Herdr Bar \(version)…")
            }
        case .failed(let message):
            row(tint: .attention) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Tone.attention.ink)
                Text(message).fixedSize(horizontal: false, vertical: true).lineLimit(4)
                Spacer()
                Button("OK") { updater.dismiss() }.buttonStyle(.plain).foregroundStyle(Tone.teal.ink)
            }
        }
    }

    private func row<Content: View>(tint: Tone, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 8) { content() }
            .font(.system(size: 11.5))
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: HB.Radius.row, style: .continuous).fill(tint.solid.opacity(0.13)))
            .padding(.horizontal, HB.Space.md + 2)
            .padding(.top, HB.Space.sm)
    }
}
