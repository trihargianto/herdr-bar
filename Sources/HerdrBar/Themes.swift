import SwiftUI
import AppKit

// MARK: - Theme

/// The look of the popover. Every theme shares the same layout rules and
/// semantic colors; a theme changes the surface, the appearance, how the
/// overview is drawn, and whether cards are tinted or glassy.
enum AppTheme: String, CaseIterable, Identifiable {
    /// Aurora's layout, following the system's light or dark appearance.
    case automatic, obsidian, aurora, porcelain

    static let key = "theme"

    var id: String { rawValue }

    var name: String {
        switch self {
        case .automatic: return "Automatic"
        case .obsidian: return "Obsidian"
        case .aurora: return "Aurora"
        case .porcelain: return "Porcelain"
        }
    }

    var detail: String {
        switch self {
        case .automatic: return "Follows macOS"
        case .obsidian: return "Dark, dense"
        case .aurora: return "Dark glass, teal"
        case .porcelain: return "Light, airy"
        }
    }

    /// nil follows the system.
    var scheme: ColorScheme? {
        switch self {
        case .automatic: return nil
        case .obsidian, .aurora: return .dark
        case .porcelain: return .light
        }
    }

    var appearance: NSAppearance? {
        scheme.map { NSAppearance(named: $0 == .dark ? .darkAqua : .aqua) } ?? nil
    }

    enum OverviewStyle { case ring, strip, tiles }

    var overview: OverviewStyle {
        switch self {
        case .obsidian: return .strip
        case .porcelain: return .tiles
        default: return .ring
        }
    }

    /// Cards sit on frosted glass with only the mark tinted, instead of
    /// being washed in the state's color.
    var glassCards: Bool { self == .aurora }
}

private struct ThemeKey: EnvironmentKey { static let defaultValue = AppTheme.automatic }

extension EnvironmentValues {
    var theme: AppTheme {
        get { self[ThemeKey.self] }
        set { self[ThemeKey.self] = newValue }
    }
}

// MARK: - Overview variants

/// Obsidian: one dense line of counts.
struct OverviewStrip: View {
    let counts: [StateCount]
    let filter: Phase?
    let toggle: (Phase) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(counts) { c in
                StripItem(count: c, active: filter == c.phase) { toggle(c.phase) }
            }
        }
        .padding(.horizontal, 2)
        .accessibilityElement(children: .contain)
    }

    private struct StripItem: View {
        let count: StateCount
        let active: Bool
        let action: () -> Void
        @State private var hover = false
        @Environment(\.colorScheme) private var scheme

        var body: some View {
            Button(action: action) {
                HStack(spacing: 5) {
                    Image(systemName: count.phase.symbol)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(count.phase.tone.ink)
                    Text("\(count.count)").fontWeight(.semibold).monospacedDigit().contentTransition(.numericText())
                    Text(count.phase.label).foregroundStyle(.secondary).lineLimit(1)
                }
                .font(.system(size: 12.5))
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity)
                .frame(height: 30)
                .background(
                    RoundedRectangle(cornerRadius: HB.Radius.control, style: .continuous)
                        .fill(active ? count.phase.tone.solid.opacity(0.18) : (hover ? Surface.hover(scheme) : .clear))
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle(scale: 0.98))
            .onHover { hover = $0 }
            .help(active ? "Show all agents" : "Show only \(count.phase.label.lowercased())")
            .accessibilityLabel("\(count.count) \(count.phase.label)")
            .accessibilityHint(active ? "Stops filtering the list" : "Filters the list")
            .accessibilityAddTraits(active ? [.isSelected] : [])
        }
    }
}

/// Porcelain: a tile per state with a big number.
struct OverviewTiles: View {
    let counts: [StateCount]
    let filter: Phase?
    let toggle: (Phase) -> Void

    var body: some View {
        HStack(spacing: HB.Space.md) {
            ForEach(counts) { c in
                Tile(count: c, active: filter == c.phase) { toggle(c.phase) }
            }
        }
        .accessibilityElement(children: .contain)
    }

    private struct Tile: View {
        let count: StateCount
        let active: Bool
        let action: () -> Void
        @State private var hover = false
        @Environment(\.colorScheme) private var scheme

        var body: some View {
            let tone = count.phase.tone
            let shape = RoundedRectangle(cornerRadius: HB.Radius.row + 2, style: .continuous)
            Button(action: action) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(count.count)")
                        .font(.system(size: 24, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                    HStack(spacing: 4) {
                        Image(systemName: count.phase.symbol)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(tone.ink)
                        Text(count.phase.label)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 9)
                .padding(.vertical, 9)
                .background(shape.fill(tone.solid.opacity(active ? 0.28 : (hover ? 0.2 : 0.14))))
                .overlay(shape.strokeBorder(active ? tone.solid : Surface.hairline, lineWidth: active ? 1.5 : 0.5))
                .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle(scale: 0.98))
            .onHover { hover = $0 }
            .help(active ? "Show all agents" : "Show only \(count.phase.label.lowercased())")
            .accessibilityLabel("\(count.count) \(count.phase.label)")
            .accessibilityHint(active ? "Stops filtering the list" : "Filters the list")
            .accessibilityAddTraits(active ? [.isSelected] : [])
        }
    }
}

// MARK: - Picker page

/// Choose a theme: a small drawing of each, with its name.
struct ThemePage: View {
    @AppStorage(AppTheme.key) private var themeName = AppTheme.automatic.rawValue
    let onBack: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var current: AppTheme { AppTheme(rawValue: themeName) ?? .automatic }

    var body: some View {
        VStack(alignment: .leading, spacing: HB.Space.lg) {
            HStack {
                Button(action: onBack) {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left").font(.system(size: 10.5, weight: .bold))
                        Text("Agents").font(.system(size: 12.5, weight: .medium))
                    }
                    .foregroundStyle(Tone.teal.ink)
                    .padding(.horizontal, 8)
                    .frame(height: 28)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle(scale: 0.96))
                .help("Back to all agents (Esc)")
                .accessibilityLabel("Back to all agents")
                Spacer()
            }
            .padding(.horizontal, HB.Space.md)
            .padding(.top, HB.Space.xs)

            VStack(alignment: .leading, spacing: HB.Space.md + 2) {
                Text("Theme")
                    .font(HB.Font.titleStrong)
                HStack(spacing: HB.Space.md + 2) {
                    card(.obsidian)
                    card(.aurora)
                }
                HStack(spacing: HB.Space.md + 2) {
                    card(.porcelain)
                    card(.automatic)
                }
            }
            .padding(.horizontal, HB.Space.lg + 2)
            .padding(.bottom, HB.Space.lg + 2)
        }
        .onExitCommand(perform: onBack)
    }

    private func card(_ theme: AppTheme) -> some View {
        let selected = current == theme
        return Button {
            withAnimation(reduceMotion ? nil : HB.Motion.navigate) { themeName = theme.rawValue }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                ThemeSwatch(theme: theme)
                    .frame(height: 92)
                    .clipShape(RoundedRectangle(cornerRadius: HB.Radius.row, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: HB.Radius.row, style: .continuous)
                            .strokeBorder(selected ? Tone.teal.solid : Surface.hairline, lineWidth: selected ? 2 : 0.5)
                    )
                HStack(spacing: 5) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(theme.name).font(.system(size: 12.5, weight: .semibold))
                        Text(theme.detail).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(Tone.teal.solid)
                    }
                }
                .padding(.horizontal, 2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(scale: 0.97))
        .frame(maxWidth: .infinity)
        .accessibilityLabel("\(theme.name), \(theme.detail)")
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    }
}

/// A tiny drawing of a theme's popover.
private struct ThemeSwatch: View {
    let theme: AppTheme

    var body: some View {
        if theme == .automatic {
            HStack(spacing: 0) {
                mock(.obsidian)
                mock(.porcelain)
            }
            .overlay(alignment: .center) { Rectangle().fill(.white.opacity(0.25)).frame(width: 0.5) }
        } else {
            mock(theme)
        }
    }

    private func mock(_ t: AppTheme) -> some View {
        let dark = t != .porcelain
        let ink = dark ? Color.white : Color.black
        return ZStack(alignment: .topLeading) {
            switch t {
            case .porcelain: LinearGradient(colors: [Color(hex: 0xFAF9F7), Color(hex: 0xECEBE8)], startPoint: .top, endPoint: .bottom)
            case .aurora:
                ZStack {
                    Color(hex: 0x10282A)
                    RadialGradient(colors: [Color(hex: 0x3DBFB2).opacity(0.55), .clear], center: .trailing, startRadius: 0, endRadius: 120)
                }
            default: Color(hex: 0x18181C)
            }
            VStack(alignment: .leading, spacing: 5) {
                Capsule().fill(ink.opacity(0.7)).frame(width: 40, height: 5)
                // Overview
                switch t {
                case .obsidian:
                    HStack(spacing: 4) {
                        ForEach(0..<3, id: \.self) { i in
                            Circle().fill([Tone.attention, .working, .done][i].solid).frame(width: 5, height: 5)
                            Capsule().fill(ink.opacity(0.3)).frame(width: 12, height: 3)
                        }
                    }
                case .porcelain:
                    HStack(spacing: 3) {
                        ForEach(0..<3, id: \.self) { i in
                            RoundedRectangle(cornerRadius: 3).fill([Tone.attention, .working, .done][i].solid.opacity(0.3)).frame(height: 13)
                        }
                    }
                default:
                    HStack(spacing: 6) {
                        Circle().trim(from: 0, to: 0.7).stroke(Tone.working.solid, lineWidth: 4).frame(width: 20, height: 20).rotationEffect(.degrees(-90))
                            .overlay(Circle().trim(from: 0.7, to: 0.92).stroke(Tone.attention.solid, lineWidth: 4).rotationEffect(.degrees(-90)))
                        VStack(alignment: .leading, spacing: 3) {
                            Capsule().fill(ink.opacity(0.3)).frame(width: 30, height: 3)
                            Capsule().fill(ink.opacity(0.3)).frame(width: 24, height: 3)
                        }
                    }
                }
                // Attention card
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(t == .aurora ? Color.white.opacity(0.12) : Tone.attention.solid.opacity(dark ? 0.22 : 0.3))
                    .frame(height: 22)
                    .overlay(alignment: .leading) {
                        HStack(spacing: 4) {
                            Circle().fill(Tone.attention.solid).frame(width: 6, height: 6)
                            Capsule().fill(ink.opacity(0.45)).frame(width: 26, height: 3)
                        }.padding(.leading, 5)
                    }
                ForEach(0..<2, id: \.self) { _ in
                    HStack(spacing: 4) {
                        Circle().strokeBorder(Tone.working.solid, lineWidth: 1.5).frame(width: 6, height: 6)
                        Capsule().fill(ink.opacity(0.3)).frame(width: 34, height: 3)
                    }
                }
            }
            .padding(8)
        }
        .frame(maxWidth: .infinity)
        .clipped()
    }
}
