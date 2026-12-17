import SwiftUI
import AppKit

// MARK: - Tokens
//
// One place for what the popover looks like. Views ask for a role (a tone, a
// radius, a font), never for a raw number or color.

enum HB {
    /// Popover width.
    static let width: CGFloat = 384

    enum Space {
        static let xxs: CGFloat = 2
        static let xs: CGFloat = 4
        static let sm: CGFloat = 6
        static let md: CGFloat = 8
        static let lg: CGFloat = 12
        static let xl: CGFloat = 16
    }

    /// A consistent hierarchy: small controls, rows, then cards.
    enum Radius {
        static let control: CGFloat = 7
        static let row: CGFloat = 10
        static let card: CGFloat = 14
    }

    enum Font {
        static let brand = SwiftUI.Font.system(size: 14, weight: .semibold)
        /// Task names.
        static let title = SwiftUI.Font.system(size: 13, weight: .medium)
        static let titleStrong = SwiftUI.Font.system(size: 14, weight: .semibold)
        /// What the agent is doing.
        static let activity = SwiftUI.Font.system(size: 11.5)
        static let message = SwiftUI.Font.system(size: 12)
        /// Times and counts.
        static let meta = SwiftUI.Font.system(size: 11).monospacedDigit()
        /// Section labels.
        static let label = SwiftUI.Font.system(size: 10.5, weight: .semibold)
        static let button = SwiftUI.Font.system(size: 12, weight: .semibold)
        /// Technical output.
        static let code = SwiftUI.Font.system(size: 10.5, design: .monospaced)
        static let prose = SwiftUI.Font.system(size: 11.5)
    }

    enum Motion {
        /// Navigation and expanding: settles with a touch of life.
        static let navigate = Animation.spring(duration: 0.34, bounce: 0.12)
        /// Lists changing shape: no bounce, so rows never overshoot.
        static let list = Animation.smooth(duration: 0.35)
        static let hover = Animation.easeOut(duration: 0.12)
    }
}

// MARK: - Color

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: opacity)
    }

    /// Follows the appearance of whatever draws it.
    init(light: Color, dark: Color) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor(isDark ? dark : light)
        })
    }
}

/// A semantic color: `base` is the brand value (fills, rings, tints), `ink`
/// the same hue adjusted to read as text and icons on either appearance.
struct Tone {
    let base: Color
    let ink: Color
    /// A mid value for filled shapes (rings, badges) that holds up on both
    /// a dark and a light surface.
    let solid: Color

    private init(_ base: UInt32, inkLight: UInt32, solidLight: UInt32) {
        self.base = Color(hex: base)
        self.ink = Color(light: Color(hex: inkLight), dark: Color(hex: base))
        self.solid = Color(light: Color(hex: solidLight), dark: Color(hex: base))
    }

    private init(neutral: Color) {
        base = neutral; ink = neutral; solid = neutral.opacity(0.55)
    }

    static let attention = Tone(0xF5BD74, inkLight: 0x9A5B00, solidLight: 0xE9A23B)
    static let working = Tone(0x77A7FF, inkLight: 0x2A5FD0, solidLight: 0x4A86F2)
    static let done = Tone(0x70CBA1, inkLight: 0x1B7F58, solidLight: 0x37AB78)
    static let error = Tone(0xF87171, inkLight: 0xC02B2B, solidLight: 0xE24A4A)
    static let idle = Tone(neutral: Color.secondary)
    /// The brand accent.
    static let teal = Tone(0x93E5E0, inkLight: 0x0B7A76, solidLight: 0x2BB5AE)
}

enum Surface {
    /// A resting plate for a group (the overview).
    static func plate(_ scheme: ColorScheme) -> Color { Color.primary.opacity(scheme == .dark ? 0.055 : 0.04) }
    static let hairline = Color.primary.opacity(0.09)
    static func hover(_ scheme: ColorScheme) -> Color { Color.primary.opacity(scheme == .dark ? 0.07 : 0.055) }
    /// The plate behind output.
    static func well(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.black.opacity(0.28) : Color.black.opacity(0.045)
    }
}

/// The surface behind the popover, per theme. Automatic and Aurora lay quiet
/// radial washes over the system's own material; Obsidian and Porcelain are
/// solid, so they read the same on any wallpaper. No animation.
struct Backdrop: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.theme) private var theme

    var body: some View {
        Group {
            switch theme {
            case .obsidian:
                Color(hex: 0x18181C)
            case .porcelain:
                ZStack {
                    LinearGradient(colors: [Color(hex: 0xFAF9F7), Color(hex: 0xEFEEEB)], startPoint: .top, endPoint: .bottom)
                    RadialGradient(colors: [Tone.teal.base.opacity(0.14), .clear], center: .topTrailing, startRadius: 0, endRadius: 260)
                }
            case .aurora:
                ZStack {
                    Color(hex: 0x0C1D20).opacity(0.62)
                    RadialGradient(colors: [Color(hex: 0x3DBFB2).opacity(0.34), .clear],
                                   center: UnitPoint(x: 0.95, y: 0.32), startRadius: 0, endRadius: 330)
                    RadialGradient(colors: [Tone.working.base.opacity(0.16), .clear],
                                   center: .bottomLeading, startRadius: 0, endRadius: 280)
                }
            case .automatic:
                ZStack {
                    RadialGradient(colors: [Tone.teal.base.opacity(scheme == .dark ? 0.16 : 0.13), .clear],
                                   center: .topTrailing, startRadius: 0, endRadius: 280)
                    RadialGradient(colors: [Tone.working.base.opacity(scheme == .dark ? 0.10 : 0.08), .clear],
                                   center: .bottomLeading, startRadius: 0, endRadius: 260)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Phase

/// Where an agent stands, for sorting, counting and drawing.
enum Phase: String, CaseIterable, Identifiable {
    case attention, working, done, idle, shell

    var id: String { rawValue }

    var label: String {
        switch self {
        case .attention: return "Needs you"
        case .working: return "Working"
        case .done: return "Done"
        case .idle: return "Idle"
        case .shell: return "Shells"
        }
    }

    /// Singular label for one session ("Needs you" reads the same).
    var tone: Tone {
        switch self {
        case .attention: return .attention
        case .working: return .working
        case .done: return .done
        case .idle, .shell: return .idle
        }
    }

    /// A shape for each phase, so status never depends on color alone.
    var symbol: String {
        switch self {
        case .attention: return "exclamationmark.circle.fill"
        case .working: return "circle.dotted"
        case .done: return "checkmark.circle.fill"
        case .idle: return "moon.zzz.fill"
        case .shell: return "terminal.fill"
        }
    }
}

extension Session {
    var phase: Phase {
        switch status {
        case "blocked", "error": return .attention
        case "done": return seen ? .idle : .done
        case "working": return .working
        case "idle": return .idle
        default: return .shell
        }
    }

    var isError: Bool { status == "error" }

    /// Tone of the session's mark: errors are red, not amber.
    var tone: Tone { isError ? .error : phase.tone }

    /// Short reason an agent wants you.
    var reason: String {
        switch status {
        case "blocked":
            switch statusKind {
            case "permission": return "Needs permission"
            case "question": return "Asked a question"
            case "auth": return "Needs login"
            default: return "Waiting for you"
            }
        case "error": return "Hit an error"
        default: return phase.label
        }
    }

    /// The project the agent works in, for context under the title.
    var project: String {
        if let dir = workDir {
            let name = (dir as NSString).lastPathComponent
            if !name.isEmpty, name != "/" { return name }
        }
        return space
    }

    /// Spoken description of a row.
    var spokenSummary: String {
        var parts = [taskName, phase == .attention ? reason : phase.label]
        if let a = statusMessage, phase == .working || phase == .attention { parts.append(a) }
        parts.append("in \(project)")
        return parts.joined(separator: ", ")
    }
}

extension Session {
    /// The human-readable task name: Herdr numbers its tabs ("2 · Fix auth"),
    /// and the number is noise next to the name.
    var taskName: String {
        let t = title
        guard let r = t.range(of: #"^\d+\s*[·•:.\-]\s+"#, options: .regularExpression), r.upperBound < t.endIndex else { return t }
        return String(t[r.upperBound...])
    }
}
