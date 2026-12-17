import Foundation

/// Turns an agent's screen into its last output: what sits above the input
/// box, without the agent's own chrome (input box, status lines, rules).
///
/// Claude Code draws output, then an input box between two `─` rules, then
/// status lines. Codex draws output, then a `› Ask Codex…` prompt and a
/// footer. Either way the output ends where the input area starts.
enum Peek {
    static func lastOutput(_ screen: String, count: Int = 10) -> [String] {
        var lines = screen.components(separatedBy: "\n").map {
            $0.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
        }

        let rules = lines.indices.filter { isRule(lines[$0]) }
        if let last = rules.last {
            // The input box sits between the last two rules when they're close.
            let previous = rules.dropLast().last
            let cut = previous.map { last - $0 <= 6 ? $0 : last } ?? last
            lines = Array(lines[..<cut])
        } else if let prompt = lines.lastIndex(where: isPrompt) {
            lines = Array(lines[..<prompt])
        }

        // Drop leftover rules, collapse blank runs, trim the ends.
        var out: [String] = []
        for line in lines where !isRule(line) {
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                if out.last?.isEmpty == false { out.append("") }
            } else {
                out.append(line)
            }
        }
        while out.last?.isEmpty == true { out.removeLast() }
        while out.first?.isEmpty == true { out.removeFirst() }
        return Array(out.suffix(count))
    }

    /// The end of the agent's last message, as one short text for an alert:
    /// its last paragraph (with the one before it when that's very short),
    /// cut to `limit` characters. Nil when the screen has no message text.
    ///
    /// Below its last message Claude Code draws a turn line ("✻ Crunched for
    /// 14s · done 4:03 PM"), sometimes a "※ recap:" paragraph, and hints set
    /// far to the right ("new task? /clear to save…"). None of that is the
    /// message, so it's dropped first. So are tool calls ("⏺ Bash(…)") and
    /// their results ("⎿ …" and the lines under it). A short last line never
    /// takes in text from before a tool call: that's older news.
    static func summary(_ screen: String, limit: Int = 240) -> String? {
        /// Paragraphs of message text; `afterTool` marks one that comes right
        /// after a tool block.
        var paragraphs: [(lines: [String], afterTool: Bool)] = []
        var current: [String] = []
        var skipping = false
        var sawTool = false
        func flush() {
            guard !current.isEmpty else { return }
            paragraphs.append((current, sawTool))
            sawTool = false
            current = []
        }
        for line in lastOutput(screen, count: 80) {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.isEmpty {
                skipping = false
                flush()
                continue
            }
            // A recap or a tool block runs on to the next blank line.
            if t.hasPrefix("※") { skipping = true }
            if t.hasPrefix("⎿") || isToolCall(t) {
                flush()
                skipping = true
                sawTool = true
            }
            if skipping || isTurnLine(t) { continue }
            // Hints sit far to the right; message text is indented a little at most.
            if line.prefix(while: { $0 == " " }).count >= 24 { continue }
            current.append(line)
        }
        flush()

        guard let last = paragraphs.last else { return nil }
        var text = join(last.lines)
        if text.count < 60, !last.afterTool, paragraphs.count > 1 {
            text = join(paragraphs[paragraphs.count - 2].lines) + "\n" + text
        }
        guard !text.isEmpty else { return nil }
        return cut(text, to: limit)
    }

    /// What the agent is doing right now, as a short phrase ("Running pnpm
    /// test", "Editing src/cart.ts"): its latest tool call on screen. Nil when
    /// the screen shows none.
    static func now(_ screen: String) -> String? {
        let verbs: [String: String] = [
            "Bash": "Running", "Update": "Editing", "Edit": "Editing", "MultiEdit": "Editing", "Write": "Writing",
            "Read": "Reading", "Grep": "Searching", "Glob": "Searching", "Search": "Searching", "List": "Listing",
            "Task": "Delegating", "Agent": "Delegating", "WebFetch": "Fetching", "WebSearch": "Searching the web",
        ]
        let codex: [String: String] = ["Ran": "Running", "Edited": "Editing", "Added": "Adding", "Read": "Reading",
                                       "Explored": "Exploring", "Searched": "Searching", "Deleted": "Deleting"]
        var sawSpinner = false
        for line in lastOutput(screen, count: 60).reversed() {
            let t = line.trimmingCharacters(in: .whitespaces)
            if isTurnLine(t), t.hasSuffix(")") || t.contains("…") { sawSpinner = true }
            // Newer Claude Code: a call in progress is a plain "Running hc read …" line
            // (finished ones read "Ran 1 shell command").
            if t.range(of: #"^(Running|Reading|Editing|Writing|Searching|Listing|Fetching|Delegating)\b"#,
                       options: .regularExpression) != nil {
                return cut(t.replacingOccurrences(of: #"(\s*\(.*\)|\s*·\s*[\dhms ]+)$"#, with: "", options: .regularExpression), to: 90)
            }
            // The agent's own message came after any earlier call: it is writing, not calling.
            if t.hasPrefix("⏺ "), !isToolCall(t) { break }
            if isToolCall(t), let open = t.firstIndex(of: "(") {
                let name = String(t[..<open]).drop { !$0.isLetter }
                var arg = String(t[t.index(after: open)...])
                if arg.hasSuffix(")") { arg.removeLast() }
                arg = arg.trimmingCharacters(in: .whitespaces)
                let verb = verbs[String(name)] ?? "Using \(name)"
                return arg.isEmpty ? verb : cut("\(verb) \(arg)", to: 90)
            }
            if t.hasPrefix("• ") {
                let words = t.dropFirst(2).split(separator: " ", maxSplits: 1)
                if let first = words.first, let verb = codex[String(first)] {
                    let arg = words.count > 1 ? String(words[1]) : ""
                    return arg.isEmpty ? verb : cut("\(verb) \(arg)", to: 90)
                }
            }
        }
        return sawSpinner ? "Thinking…" : nil
    }

    /// Claude Code's line for a tool call: "⏺ Bash(pnpm test)", "⏺ Update(src/a.ts)".
    private static func isToolCall(_ t: String) -> Bool {
        t.range(of: #"^[⏺●]\s*\p{Lu}[\w.:-]*\("#, options: .regularExpression) != nil
    }

    /// One paragraph as text: wrapped lines joined with spaces, list items
    /// and lines after a colon on lines of their own.
    private static func join(_ lines: [String]) -> String {
        var out = ""
        // Codex marks its message with "• ", like a list item: a lone one is the mark.
        let lone = lines.filter { isListItem($0.trimmingCharacters(in: .whitespaces)) }.count == 1
        for line in lines {
            var t = line.trimmingCharacters(in: .whitespaces)
            // Claude Code's mark for its own message, and Codex's.
            for mark in ["⏺ ", "● "] + (lone && out.isEmpty ? ["• "] : []) where t.hasPrefix(mark) {
                t.removeFirst(mark.count)
            }
            t = t.replacingOccurrences(of: "**", with: "")
            guard !t.isEmpty else { continue }
            if out.isEmpty {
                out = t
            } else if isListItem(t) || out.hasSuffix(":") {
                out += "\n" + t
            } else {
                out += " " + t
            }
        }
        return out
    }

    /// Cuts at a word boundary and marks the cut with an ellipsis.
    private static func cut(_ text: String, to limit: Int) -> String {
        guard text.count > limit else { return text }
        var head = String(text.prefix(limit))
        if let space = head.lastIndex(where: { $0 == " " || $0 == "\n" }),
           head.distance(from: head.startIndex, to: space) > limit / 2 {
            head = String(head[..<space])
        }
        return head.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)) + "…"
    }

    private static func isListItem(_ t: String) -> Bool {
        t.hasPrefix("- ") || t.hasPrefix("• ") || t.hasPrefix("* ")
            || t.range(of: #"^\d{1,2}[.)] "#, options: .regularExpression) != nil
    }

    /// The line an agent draws when a turn ends, "✻ Crunched for 14s · done
    /// 4:03 PM" (Claude Code) or "─ Worked for 1m 02s ──" (Codex), and its
    /// spinner while it works, "✽ Tempering… (18m 1s · ↓ 44.0k tokens)".
    private static func isTurnLine(_ t: String) -> Bool {
        t.range(of: #"^[^\p{L}\p{N}\s]{1,3}\s*\p{Lu}\p{Ll}+( for \d|…)"#, options: .regularExpression) != nil
    }

    private static let ruleChars = Set("─━═╌┄-_")

    private static func isRule(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        return t.count >= 10 && t.allSatisfy { ruleChars.contains($0) }
    }

    private static func isPrompt(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        return t.hasPrefix("›") || t.hasPrefix("❯")
    }
}
