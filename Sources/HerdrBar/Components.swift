import SwiftUI

// MARK: - Environment

private struct SnapshotModeKey: EnvironmentKey { static let defaultValue = false }
private struct PopoverOpenKey: EnvironmentKey { static let defaultValue = true }

extension EnvironmentValues {
    /// True when rendering offscreen (`--snapshot`), where native controls
    /// such as Menu and ScrollView can't be drawn.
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

// MARK: - Status marks

/// A turning arc on a faint track. Drawn by SwiftUI, never ProgressView: that
/// is an AppKit view, and AppKit aborts when a transition hands it a
/// non-finite scale. It only runs while the popover is open, at 30 frames a
/// second, and stands still under Reduce Motion.
struct ActivityRing: View {
    var size: CGFloat = 16
    var tone: Tone = .working
    @Environment(\.snapshotMode) private var snapshot
    @Environment(\.popoverOpen) private var popoverOpen
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.theme) private var theme

    var body: some View {
        let still = snapshot || reduceMotion
        let line = max(1.5, size / 9)
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: still || !popoverOpen)) { context in
            let turn = still ? 0 : context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.1) / 1.1
            if theme == .aurora {
                // Aurora: a ring of dots, brightest at the head.
                ZStack {
                    ForEach(0..<8, id: \.self) { i in
                        Circle()
                            .fill(tone.solid)
                            .frame(width: line * 1.25, height: line * 1.25)
                            .opacity(0.22 + 0.78 * Double(i) / 7)
                            .offset(y: -(size - line * 1.25) / 2)
                            .rotationEffect(.degrees(Double(i) * 45))
                    }
                }
                .rotationEffect(.degrees(turn * 360))
                .frame(width: size, height: size)
            } else {
                ZStack {
                    Circle().stroke(tone.solid.opacity(0.28), lineWidth: line)
                    Circle()
                        .trim(from: 0, to: 0.3)
                        .stroke(tone.solid, style: StrokeStyle(lineWidth: line, lineCap: .round))
                        .rotationEffect(.degrees(-90 + turn * 360))
                }
                .frame(width: size - line, height: size - line)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

private struct CheckStroke: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX + r.width * 0.10, y: r.minY + r.height * 0.55))
        p.addLine(to: CGPoint(x: r.minX + r.width * 0.38, y: r.minY + r.height * 0.82))
        p.addLine(to: CGPoint(x: r.minX + r.width * 0.90, y: r.minY + r.height * 0.20))
        return p
    }
}

/// A filled green disc with a check that draws itself when `cue` fires.
struct DoneMark: View {
    var size: CGFloat = 16
    var cue = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var progress: CGFloat = 1

    var body: some View {
        ZStack {
            Circle().fill(Tone.done.solid)
            CheckStroke()
                .trim(from: 0, to: progress)
                .stroke(Color(light: .white, dark: Color(hex: 0x0B2B1E)),
                        style: StrokeStyle(lineWidth: max(1.6, size / 9), lineCap: .round, lineJoin: .round))
                .frame(width: size * 0.5, height: size * 0.5)
        }
        .frame(width: size, height: size)
        .onAppear { if cue { draw() } }
        .onChange(of: cue) { _, on in if on { draw() } }
        .accessibilityHidden(true)
    }

    private func draw() {
        guard !reduceMotion else { return }
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) { progress = 0 }
        withAnimation(.easeOut(duration: 0.4).delay(0.05)) { progress = 1 }
    }
}

/// The leading mark of a row or card: a shape per phase, with a short cue
/// (a ring spreading, a bounce, a check drawing) when the agent arrives here.
struct StatusGlyph: View {
    let session: Session
    var size: CGFloat = 18
    var cue = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var ringScale: CGFloat = 1
    @State private var ringOpacity: Double = 0
    @State private var nudge = 0

    var body: some View {
        mark
            .frame(width: size, height: size)
            .background {
                Circle()
                    .stroke(session.tone.solid, lineWidth: 1.5)
                    .frame(width: size * 0.6, height: size * 0.6)
                    .scaleEffect(ringScale)
                    .opacity(ringOpacity)
            }
            .onAppear { if cue { play() } }
            .onChange(of: cue) { _, on in if on { play() } }
            .accessibilityHidden(true)
    }

    private func play() {
        guard !reduceMotion else { return }
        if session.phase == .attention { nudge += 1 }
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) { ringScale = 1; ringOpacity = 0.9 }
        withAnimation(.easeOut(duration: 0.9)) { ringScale = 2.6; ringOpacity = 0 }
    }

    @ViewBuilder private var mark: some View {
        Group {
            switch session.phase {
            case .attention:
                Image(systemName: session.isError ? "exclamationmark.triangle.fill" : "exclamationmark.circle.fill")
                    .font(.system(size: size * 0.95, weight: .semibold))
                    .foregroundStyle(session.tone.ink)
                    .symbolEffect(.bounce, options: .speed(1.2), value: nudge)
            case .working:
                ActivityRing(size: size * 0.9)
            case .done:
                DoneMark(size: size * 0.9, cue: cue)
            case .idle:
                Image(systemName: "moon.zzz.fill")
                    .font(.system(size: size * 0.6))
                    .foregroundStyle(.tertiary)
            case .shell:
                Image(systemName: "terminal.fill")
                    .font(.system(size: size * 0.58))
                    .foregroundStyle(.tertiary)
            }
        }
        .transition(reduceMotion ? .opacity : .scale(scale: 0.6).combined(with: .opacity))
        .id(session.phase)
        .animation(reduceMotion ? nil : .spring(duration: 0.3, bounce: 0.25), value: session.phase)
    }
}

// MARK: - Overview donut

struct StateCount: Identifiable, Equatable {
    let phase: Phase
    let count: Int
    var id: Phase { phase }
}

/// One arc per agent state, sized by how many agents are in it. It shows the
/// real distribution, never a progress estimate.
struct StateDonut: View {
    let counts: [StateCount]
    let total: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Arc: Identifiable {
        let phase: Phase
        let from: CGFloat
        let to: CGFloat
        var id: Phase { phase }
    }

    private var arcs: [Arc] {
        guard total > 0 else { return [] }
        let gap: CGFloat = counts.count > 1 ? 0.018 : 0
        var cursor: CGFloat = 0
        return counts.map { c in
            let span = CGFloat(c.count) / CGFloat(total)
            defer { cursor += span }
            let a = cursor + gap / 2
            let b = max(a, cursor + span - gap / 2)
            return Arc(phase: c.phase, from: a, to: b)
        }
    }

    var body: some View {
        let line: CGFloat = 8
        ZStack {
            Circle().stroke(Color.primary.opacity(0.07), lineWidth: line)
            ForEach(arcs) { arc in
                Circle()
                    .trim(from: arc.from, to: arc.to)
                    .stroke(arc.phase.tone.solid, style: StrokeStyle(lineWidth: line, lineCap: .butt))
                    .rotationEffect(.degrees(-90))
            }
            VStack(spacing: -1) {
                Text("\(total)")
                    .font(.system(size: 25, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                Text(total == 1 ? "Agent" : "Agents")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(line / 2)
        .animation(reduceMotion ? nil : HB.Motion.list, value: arcs.map(\.to))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(counts.map { "\($0.count) \($0.phase.label)" }.joined(separator: ", "))
    }
}

// MARK: - Buttons

/// Filled action: the one thing to do on a card.
struct PrimaryActionStyle: ButtonStyle {
    var tone: Tone = .attention

    func makeBody(configuration: Configuration) -> some View {
        Label(configuration: configuration, tone: tone)
    }

    private struct Label: View {
        let configuration: Configuration
        let tone: Tone
        @Environment(\.theme) private var theme

        var body: some View {
            // Aurora's action is a frosted white pill; the others are filled.
            let glass = theme.glassCards
            configuration.label
                .font(HB.Font.button)
                .foregroundStyle(glass ? Color(hex: 0x12201F) : Color(light: .white, dark: Color(hex: 0x1D1500)))
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(
                    RoundedRectangle(cornerRadius: HB.Radius.control + 1, style: .continuous)
                        .fill(glass ? Color.white.opacity(0.92) : Color(light: Color(hex: 0x24242B), dark: tone.base))
                        .opacity(configuration.isPressed ? 0.82 : 1)
                )
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
        }
    }
}

/// Quiet action beside the primary one.
struct SecondaryActionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        SecondaryLabel(configuration: configuration)
    }

    private struct SecondaryLabel: View {
        let configuration: Configuration
        @State private var hover = false
        @Environment(\.colorScheme) private var scheme

        var body: some View {
            configuration.label
                .font(HB.Font.button)
                .foregroundStyle(.primary)
                .padding(.horizontal, 11)
                .frame(height: 30)
                .background(
                    RoundedRectangle(cornerRadius: HB.Radius.control + 1, style: .continuous)
                        .fill(Color.primary.opacity(scheme == .dark ? (hover ? 0.14 : 0.09) : (hover ? 0.11 : 0.07)))
                )
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
                .onHover { hover = $0 }
        }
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

/// Icon with a hover plate, press feedback and a tooltip, for secondary actions.
struct IconButton: View {
    let symbol: String
    let help: String
    var rotation: Angle = .zero
    var size: CGFloat = 26
    let action: () -> Void
    @State private var hover = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .rotationEffect(rotation)
                .foregroundStyle(hover ? .primary : .secondary)
                .frame(width: size, height: size)
                .background(
                    RoundedRectangle(cornerRadius: HB.Radius.control, style: .continuous)
                        .fill(hover ? Surface.hover(scheme) : .clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(scale: 0.92))
        .onHover { on in withAnimation(reduceMotion ? nil : HB.Motion.hover) { hover = on } }
        .help(help)
        .accessibilityLabel(help)
    }
}

// MARK: - Pieces

/// A small tinted capsule for a count or a status.
struct Pill: View {
    let text: String
    var symbol: String? = nil
    var tone: Tone = .idle

    var body: some View {
        HStack(spacing: 3) {
            if let symbol { Image(systemName: symbol).font(.system(size: 8.5, weight: .bold)) }
            Text(text)
        }
        .font(.system(size: 10.5, weight: .semibold))
        .foregroundStyle(tone.ink)
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background(Capsule().fill(tone.solid.opacity(0.16)))
    }
}

/// The time on the right of a row. Working: how long the task has run,
/// pauses for prompts included. Blocked: how long it has waited for you.
/// Otherwise: how long ago it stopped.
struct StatusAge: View {
    let session: Session
    var emphasized = false

    var body: some View {
        if let since = session.status == "working" ? session.taskStart : session.statusSince {
            TimelineView(.periodic(from: .now, by: 15)) { context in
                let elapsed = max(0, context.date.timeIntervalSince(since))
                Text(text(elapsed))
                    .font(HB.Font.meta)
                    .fontWeight(emphasized ? .semibold : .regular)
                    .foregroundStyle(emphasized ? AnyShapeStyle(session.tone.ink) : AnyShapeStyle(.secondary))
                    .help(help(elapsed, since: since))
                    .accessibilityLabel(spoken(elapsed))
            }
        }
    }

    private func text(_ elapsed: TimeInterval) -> String {
        session.status == "working" ? Self.duration(elapsed) : Self.short(elapsed)
    }

    private func spoken(_ elapsed: TimeInterval) -> String {
        let m = Int(elapsed / 60)
        let span = m < 1 ? "under a minute" : m < 60 ? "\(m) minutes" : "\(m / 60) hours"
        return session.status == "working" ? "Working for \(span)" : "\(span) ago"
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
