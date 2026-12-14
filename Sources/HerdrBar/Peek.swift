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
