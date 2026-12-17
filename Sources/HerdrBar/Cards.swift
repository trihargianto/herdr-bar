import SwiftUI

// MARK: - Attention card

/// An agent that needs a person. The most prominent thing in the popover: an
/// amber plate with the task, why it stopped, what it last said, how long it
/// has waited, and what can be done about it.
///
/// Blocked agents can't take a typed reply (it could answer a permission
/// prompt by accident), so they offer "Jump to agent". Errored agents take a
/// reply. Nothing here invents an approve or reject action: Herdr has none.
struct AttentionCard: View {
    @ObservedObject var store: Store
    let session: Session
    var cue = false
    /// Opens the detail view (peek output, reply).
    let onOpen: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hover = false
    @State private var halo = false

    private var canReply: Bool { session.isAgent && session.status != "blocked" }
    private var message: String? { session.statusMessage ?? store.messages[session.address] }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: HB.Radius.card, style: .continuous)
        let tone = session.tone
        VStack(alignment: .leading, spacing: HB.Space.md + 2) {
            Button { onOpen() } label: {
                HStack(alignment: .top, spacing: 10) {
                    StatusGlyph(session: session, size: 22, cue: cue)
                        .padding(.top, 1)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(session.taskName)
                                .font(HB.Font.titleStrong)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Spacer(minLength: 4)
                            StatusAge(session: session, emphasized: true)
                        }
                        (Text(session.reason).fontWeight(.semibold).foregroundColor(tone.ink)
                         + Text(" · \(session.project)").foregroundColor(.secondary))
                            .font(HB.Font.activity)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if let message {
                            Text(message)
                                .font(HB.Font.message)
                                .foregroundStyle(.primary.opacity(0.88))
                                .lineLimit(3)
                                .truncationMode(.tail)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.top, 3)
                        }
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(session.tooltip)

            HStack(spacing: HB.Space.md) {
                if canReply {
                    Button { onOpen() } label: { Label("Reply", systemImage: "arrowshape.turn.up.left") }
                        .buttonStyle(PrimaryActionStyle(tone: tone))
                        .help("Reply to \(session.agent ?? "the agent")")
                    Button { onOpen() } label: { Label("Peek", systemImage: "text.alignleft") }
                        .buttonStyle(SecondaryActionStyle())
                        .help("See its recent output")
                    Button { store.focus(session) } label: { Image(systemName: "arrow.up.forward.app") }
                        .buttonStyle(SecondaryActionStyle())
                        .help("Jump to agent in Herdr")
                        .accessibilityLabel("Jump to agent")
                } else {
                    Button { store.focus(session) } label: { Label("Jump to agent", systemImage: "arrow.up.forward.app") }
                        .buttonStyle(PrimaryActionStyle(tone: tone))
                        .help("Answer the prompt in Herdr")
                    Button { onOpen() } label: { Label("Peek", systemImage: "text.alignleft") }
                        .buttonStyle(SecondaryActionStyle())
                        .help("See its recent output")
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, 32)
        }
        .padding(.horizontal, HB.Space.lg)
        .padding(.top, HB.Space.lg)
        .padding(.bottom, HB.Space.lg)
        .background(
            shape
                .fill(theme.glassCards
                      ? Color.white.opacity(hover ? 0.13 : 0.09)
                      : tone.solid.opacity(scheme == .dark ? (hover ? 0.17 : 0.13) : (hover ? 0.22 : 0.17)))
        )
        .overlay(shape.strokeBorder(theme.glassCards ? Color.white.opacity(0.16)
                                    : tone.solid.opacity(scheme == .dark ? 0.36 : 0.5), lineWidth: 1))
        .overlay(shape.strokeBorder(tone.solid, lineWidth: 2).opacity(halo ? 0.85 : 0))
        .onHover { on in withAnimation(reduceMotion ? nil : HB.Motion.hover) { hover = on } }
        .onChange(of: cue) { _, on in if on { pulse() } }
        .onAppear { if cue { pulse() } }
        .task(id: session.statusSince) { store.loadMessage(for: session) }
        .contextMenu {
            Button("Jump to agent") { store.focus(session) }
            Button("Peek output") { onOpen() }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Needs you: \(session.spokenSummary)")
    }

    /// A brief amber ring that fades: the state just changed.
    private func pulse() {
        guard !reduceMotion else { return }
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) { halo = true }
        withAnimation(.easeOut(duration: 1.1)) { halo = false }
    }
}

// MARK: - Session row (working, done, idle, shell)

/// A compact row: mark, task, latest activity and project, time, navigation.
/// On hover the time makes room for quick actions.
struct SessionRow: View {
    @ObservedObject var store: Store
    let session: Session
    var cue = false
    let onOpen: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.popoverOpen) private var popoverOpen
    @State private var hover = false

    private var phase: Phase { session.phase }

    /// Quiet rows (idle, shells) dim their title.
    private var quiet: Bool { phase == .idle || phase == .shell }

    private var activity: String {
        switch phase {
        case .working: return store.now[session.address] ?? session.statusMessage ?? "Working"
        case .done: return store.messages[session.address] ?? "Finished"
        case .idle: return session.agent ?? "Idle"
        default: return session.agent ?? "Shell"
        }
    }

    private var context: String { phase == .shell ? session.space : session.project }

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onOpen) {
                HStack(spacing: 10) {
                    StatusGlyph(session: session, size: 18, cue: cue)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(session.taskName)
                            .font(HB.Font.title)
                            .foregroundStyle(quiet ? .secondary : .primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        (Text(activity).foregroundColor(.secondary)
                         + Text(" · \(context)").foregroundColor(Color.secondary.opacity(0.7)))
                            .font(HB.Font.activity)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle(scale: 0.99))
            .help(session.tooltip)

            ZStack(alignment: .trailing) {
                StatusAge(session: session)
                    .opacity(hover ? 0 : 1)
                    .accessibilityHidden(hover)
                HStack(spacing: 0) {
                    if session.isDone {
                        IconButton(symbol: "checkmark.circle", help: "Mark as seen (moves it to Idle)", size: 24) {
                            store.markSeen([session])
                        }
                    }
                    IconButton(symbol: "arrow.up.forward.app", help: "Jump to agent in Herdr", size: 24) {
                        store.focus(session)
                    }
                }
                .opacity(hover ? 1 : 0)
                .allowsHitTesting(hover)
                .accessibilityHidden(!hover)
            }

            Button(action: onOpen) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(hover ? .secondary : .tertiary)
                    .frame(width: 18, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(session.isAgent ? "Open details" : "Peek")
            .accessibilityLabel(session.isAgent ? "Open details" : "Peek")
        }
        .padding(.horizontal, HB.Space.md)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: HB.Radius.row, style: .continuous)
                .fill(hover ? Surface.hover(scheme) : .clear)
        )
        .onHover { on in withAnimation(reduceMotion ? nil : HB.Motion.hover) { hover = on } }
        .task(id: session.statusSince) { if phase == .done { store.loadMessage(for: session) } }
        .task(id: "\(session.address)-\(session.status ?? "")-\(popoverOpen)") {
            // Keep "what it's doing now" fresh while the row is on screen.
            guard phase == .working, popoverOpen else { return }
            while !Task.isCancelled {
                store.loadNow(for: session)
                try? await Task.sleep(for: .seconds(8))
            }
        }
        .contextMenu {
            Button("Jump to agent") { store.focus(session) }
            Button(session.isAgent ? "Open details" : "Peek", action: onOpen)
            if session.isDone { Button("Mark as seen") { store.markSeen([session]) } }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(session.spokenSummary)
        .accessibilityHint("Opens details")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: "Jump to agent") { store.focus(session) }
        .accessibilityAction(named: "Open details", onOpen)
        .accessibilityAction(named: "Mark as seen") { if session.isDone { store.markSeen([session]) } }
    }
}

// MARK: - Overview legend

/// One line of the overview: a count with its state, which filters the list.
struct OverviewRow: View {
    let phase: Phase
    let count: Int
    let active: Bool
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: phase.symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(phase.tone.ink)
                    .frame(width: 14)
                Text("\(count)")
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                Text(phase.label)
                    .font(.system(size: 13))
                    .foregroundStyle(phase == .attention ? .primary : .secondary)
                Spacer(minLength: 2)
                Image(systemName: active ? "line.3.horizontal.decrease.circle.fill" : "chevron.right")
                    .font(.system(size: active ? 11 : 9, weight: .semibold))
                    .foregroundStyle(active ? AnyShapeStyle(phase.tone.ink) : AnyShapeStyle(.tertiary))
            }
            .padding(.horizontal, 8)
            .frame(height: 25)
            .background(
                RoundedRectangle(cornerRadius: HB.Radius.control, style: .continuous)
                    .fill(active ? phase.tone.solid.opacity(0.16) : (hover ? Surface.hover(scheme) : .clear))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(scale: 0.985))
        .onHover { on in withAnimation(reduceMotion ? nil : HB.Motion.hover) { hover = on } }
        .help(active ? "Show all agents" : "Show only \(phase.label.lowercased())")
        .accessibilityLabel("\(count) \(phase.label)")
        .accessibilityHint(active ? "Stops filtering the list" : "Filters the list")
        .accessibilityAddTraits(active ? [.isSelected] : [])
    }
}

// MARK: - Section header

/// A section label, optionally collapsible, with an optional action.
struct SectionHeader: View {
    let title: String
    var count: Int? = nil
    var tone: Tone? = nil
    /// nil: not collapsible.
    var expanded: Binding<Bool>? = nil
    var action: (label: String, help: String, run: () -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 4) {
            if let expanded {
                Button {
                    withAnimation(reduceMotion ? nil : HB.Motion.navigate) { expanded.wrappedValue.toggle() }
                } label: { label(chevron: expanded.wrappedValue) }
                .buttonStyle(.plain)
                .help(expanded.wrappedValue ? "Collapse \(title)" : "Expand \(title)")
                .accessibilityLabel("\(title), \(count ?? 0)")
                .accessibilityValue(expanded.wrappedValue ? "Expanded" : "Collapsed")
            } else {
                label(chevron: nil)
            }
            Spacer(minLength: 0)
            if let action {
                Button(action.label, action: action.run)
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .help(action.help)
            }
        }
        .padding(.horizontal, HB.Space.md + 2)
        .padding(.top, HB.Space.xs)
        .accessibilityAddTraits(.isHeader)
    }

    private func label(chevron: Bool?) -> some View {
        HStack(spacing: 5) {
            if let chevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .bold))
                    .rotationEffect(.degrees(chevron ? 90 : 0))
                    .frame(width: 9)
            }
            Text(title.uppercased())
                .font(HB.Font.label)
                .tracking(0.5)
            if let count {
                Text("\(count)")
                    .font(HB.Font.label)
                    .monospacedDigit()
                    .padding(.horizontal, 5)
                    .padding(.vertical, 0.5)
                    .background(Capsule().fill(Color.primary.opacity(0.07)))
            }
        }
        .foregroundStyle(tone.map { AnyShapeStyle($0.ink) } ?? AnyShapeStyle(.secondary))
        .contentShape(Rectangle())
    }
}
