import SwiftUI

/// One agent (or shell) up close: who it is, what state it is in, its recent
/// output, and a way to answer or jump to it. Replaces the overview inside
/// the popover, with a clear way back.
struct DetailView: View {
    @ObservedObject var store: Store
    let address: String
    let onBack: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.snapshotMode) private var snapshot
    @Environment(\.colorScheme) private var scheme
    /// nil until the first read lands; later reads replace it without a flash.
    @State private var screen: [String]?
    @State private var draft = ""
    @State private var sending = false
    @State private var sendNote: (text: String, isError: Bool)?
    @FocusState private var fieldFocused: Bool

    private var session: Session? { store.sessions.first { $0.address == address } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            topBar
            if let session {
                VStack(alignment: .leading, spacing: HB.Space.lg) {
                    identity(session)
                    if session.phase == .working { rightNow(session) }
                    if session.phase == .attention, session.statusMessage != nil || store.messages[session.address] != nil { reason(session) }
                    output(session)
                    interaction(session)
                    if let note = sendNote {
                        Label(note.text, systemImage: note.isError ? "exclamationmark.triangle.fill" : "checkmark")
                            .font(.system(size: 11))
                            .foregroundStyle(note.isError ? Tone.attention.ink : Tone.done.ink)
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -3)))
                    }
                }
                .padding(.horizontal, HB.Space.lg + 2)
                .padding(.top, HB.Space.xs)
                .padding(.bottom, HB.Space.lg + 2)
                // Re-read the screen when the page opens and whenever the agent moves on.
                .task(id: "\(session.status ?? "")-\(session.turn ?? 0)") {
                    screen = await store.peek(session)
                }
                .onAppear { if session.isAgent && session.status != "blocked" { fieldFocused = true } }
            } else {
                gone
            }
        }
        .onExitCommand(perform: onBack)
    }

    // MARK: Pieces

    private var topBar: some View {
        HStack(spacing: HB.Space.sm) {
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
            if let session {
                Button { store.focus(session) } label: {
                    Label("Jump to agent", systemImage: "arrow.up.forward.app")
                }
                .buttonStyle(SecondaryActionStyle())
                .controlSize(.small)
                .help(session.tooltip)
            }
        }
        .padding(.horizontal, HB.Space.md)
        .padding(.top, HB.Space.xs)
        .padding(.bottom, HB.Space.xs)
    }

    private func identity(_ s: Session) -> some View {
        HStack(alignment: .top, spacing: 12) {
            StatusGlyph(session: s, size: 28)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 5) {
                Text(s.taskName)
                    .font(.system(size: 16, weight: .semibold))
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    Pill(text: s.phase == .attention ? s.reason : s.phase.label, symbol: s.phase.symbol, tone: s.tone)
                    if let agent = s.agent {
                        Text(agent).font(HB.Font.activity).foregroundStyle(.secondary).lineLimit(1)
                    }
                    StatusAge(session: s)
                }
                if let dir = s.workDir {
                    Text((dir as NSString).abbreviatingWithTildeInPath)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
        }
    }

    /// What a working agent is doing at this moment.
    private func rightNow(_ s: Session) -> some View {
        HStack(spacing: 10) {
            ActivityRing(size: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text("RIGHT NOW")
                    .font(HB.Font.label).tracking(0.5)
                    .foregroundStyle(Tone.working.ink)
                Text(store.now[s.address] ?? s.statusMessage ?? "Working")
                    .font(HB.Font.message)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 0)
        }
        .padding(HB.Space.lg - 1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: HB.Radius.row, style: .continuous)
            .fill(Tone.working.solid.opacity(0.12)))
        .task(id: "\(s.address)-\(s.status ?? "")") {
            while !Task.isCancelled {
                store.loadNow(for: s)
                try? await Task.sleep(for: .seconds(8))
            }
        }
    }

    /// Why an agent that needs you stopped, in its own words.
    private func reason(_ s: Session) -> some View {
        let tone = s.tone
        return VStack(alignment: .leading, spacing: 3) {
            Text(s.reason)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tone.ink)
            if let message = s.statusMessage ?? store.messages[s.address] {
                Text(message)
                    .font(HB.Font.message)
                    .foregroundStyle(.primary.opacity(0.88))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(HB.Space.lg - 1)
        .background(
            RoundedRectangle(cornerRadius: HB.Radius.row, style: .continuous)
                .fill(tone.solid.opacity(scheme == .dark ? 0.13 : 0.17))
        )
        .overlay(
            RoundedRectangle(cornerRadius: HB.Radius.row, style: .continuous)
                .strokeBorder(tone.solid.opacity(scheme == .dark ? 0.34 : 0.48), lineWidth: 1)
        )
        .task(id: s.statusSince) { store.loadMessage(for: s) }
    }

    private func output(_ s: Session) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(s.isAgent ? "RECENT OUTPUT" : "TERMINAL")
                    .font(HB.Font.label)
                    .tracking(0.5)
                    .foregroundStyle(.secondary)
                Spacer()
                IconButton(symbol: "arrow.clockwise", help: "Read the screen again", size: 22) {
                    Task { screen = await store.peek(s) }
                }
            }
            .accessibilityElement(children: .contain)
            Group {
                if snapshot {
                    outputContent(s).padding(HB.Space.md + 2)
                } else {
                    FitScroll(maxHeight: 240, startAtBottom: true) { outputContent(s) }
                        .padding(HB.Space.md + 2)
                }
            }
            .background(
                RoundedRectangle(cornerRadius: HB.Radius.row, style: .continuous)
                    .fill(Surface.well(scheme))
            )
            .overlay(
                RoundedRectangle(cornerRadius: HB.Radius.row, style: .continuous)
                    .strokeBorder(Surface.hairline, lineWidth: 0.5)
            )
        }
    }

    @ViewBuilder private func outputContent(_ s: Session) -> some View {
        if let screen {
            if screen.isEmpty {
                Text(s.isAgent ? "No output yet" : "Nothing on screen")
                    .font(HB.Font.activity)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if s.isAgent {
                Self.styled(screen)
                    .foregroundStyle(.primary.opacity(0.78))
                    .lineSpacing(2.5)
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
                .font(HB.Font.code)
                .foregroundStyle(.primary.opacity(0.72))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            // A plain arc, not ProgressView (see ActivityRing).
            ActivityRing(size: 18)
                .frame(maxWidth: .infinity, minHeight: 48)
        }
    }

    @ViewBuilder private func interaction(_ s: Session) -> some View {
        if !s.isAgent {
            // Text sent to a shell would run as a command: peek only.
            Label("Shells can't take replies. Text would run as a command.", systemImage: "terminal")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
        } else if s.status == "blocked" {
            HStack(spacing: 8) {
                Image(systemName: "hand.raised.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(Tone.attention.ink)
                Text("Waiting on a prompt. Answer it in Herdr.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
        } else {
            replyField(s)
        }
    }

    private var canSend: Bool {
        !sending && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func replyField(_ s: Session) -> some View {
        HStack(spacing: 4) {
            TextField("Message \(s.agent ?? "agent")", text: $draft)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .focused($fieldFocused)
                .disabled(sending)
                .onSubmit { send(s) }
            Button { send(s) } label: {
                Group {
                    if sending {
                        ActivityRing(size: 16)
                    } else {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 20))
                            .foregroundStyle(canSend ? Tone.teal.solid : Color.secondary.opacity(0.35))
                    }
                }
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle(scale: 0.9))
            .disabled(!canSend)
            .help("Send (Return)")
            .accessibilityLabel("Send reply")
        }
        .padding(.leading, 12)
        .padding(.trailing, 4)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: HB.Radius.row, style: .continuous)
                .fill(Surface.plate(scheme))
        )
        .overlay(
            RoundedRectangle(cornerRadius: HB.Radius.row, style: .continuous)
                .strokeBorder(fieldFocused ? Tone.teal.solid.opacity(0.75) : Surface.hairline, lineWidth: fieldFocused ? 1.5 : 1)
        )
        .animation(reduceMotion ? nil : HB.Motion.hover, value: fieldFocused)
    }

    private var gone: some View {
        VStack(spacing: 8) {
            Image(systemName: "questionmark.circle")
                .font(.system(size: 22, weight: .light))
                .foregroundStyle(.tertiary)
            Text("This terminal is gone")
                .font(.system(size: 12.5, weight: .medium))
            Text("It closed in Herdr.")
                .font(HB.Font.activity)
                .foregroundStyle(.secondary)
            Button("Back to agents", action: onBack)
                .buttonStyle(SecondaryActionStyle())
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 30)
    }

    // MARK: Output formatting

    /// Prose in the system font, indented blocks (code, tables) in monospace.
    static func styled(_ lines: [String]) -> Text {
        let rows = dedent(lines)
        var out = Text("")
        for (i, line) in rows.enumerated() {
            let technical = line.hasPrefix("  ") || line.hasPrefix("\t")
            let piece = technical ? Text(line).font(HB.Font.code) : Text(line).font(HB.Font.prose)
            out = out + piece + Text(i < rows.count - 1 ? "\n" : "")
        }
        return out
    }

    /// Removes the indent every line shares (agents indent their replies).
    static func dedent(_ lines: [String]) -> [String] {
        let indent = lines.filter { !$0.isEmpty }
            .map { $0.prefix { $0 == " " }.count }.min() ?? 0
        return lines.map { String($0.dropFirst(min(indent, $0.count))) }
    }

    // MARK: Reply

    private func send(_ s: Session) {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !sending else { return }
        sending = true
        sendNote = nil
        Task {
            // hc holds a send while a person is mid-draft in that terminal (up to 60 s).
            let result = await store.send(text, to: s)
            sending = false
            switch result {
            case .success:
                draft = ""
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.25)) { sendNote = ("Sent", false) }
                try? await Task.sleep(for: .seconds(1))
                screen = await store.peek(s)
                try? await Task.sleep(for: .seconds(1))
                withAnimation(.easeOut(duration: 0.2)) {
                    if sendNote?.isError == false { sendNote = nil }
                }
            case .failure(let error):
                sendNote = ("\(error)", true)
            }
        }
    }
}
