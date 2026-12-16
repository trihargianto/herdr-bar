import Foundation

/// One terminal, from herdr-core's `terminal.list`.
struct Session: Identifiable, Hashable {
    let address: String
    /// The agent's own name for itself (`claude-code`), or the foreground program for shells.
    let agent: String?
    /// The terminal's own folder: where its shell started.
    let cwd: String?
    /// Where the program running in it works now. An agent started from a
    /// shell may run in another folder than the terminal's.
    var foregroundCwd: String? = nil
    let state: String?
    /// idle, working, done, blocked or error; nil for plain programs.
    let status: String?
    /// Why it's blocked: permission, question or auth (when the agent said).
    var statusKind: String? = nil
    /// The agent's own line about what it's doing ("Running npm test…").
    var statusMessage: String? = nil
    /// When the status last changed.
    var statusSince: Date? = nil
    /// When the current task began: the move from idle/done to working, kept
    /// through pauses for prompts. Set by the Store, not by herdr-core.
    var taskStart: Date? = nil
    /// Done, and the person marked it seen (or opened it). Set by the Store;
    /// herdr-core still reports "done".
    var seen = false
    let turn: Int?
    let `where`: String?
    let name: String?

    var id: String { address }

    /// The folder the agent works in: its program's, else the terminal's.
    var workDir: String? { foregroundCwd ?? cwd }

    /// `workDir` when the terminal runs on this Mac. Another machine's
    /// terminal (`machine/t7`) has paths on that machine.
    var localWorkDir: String? { address.contains("/") ? nil : workDir }

    /// Space part of `where` ("space / tab · title"), else the folder name.
    var space: String {
        if let w = `where`, let first = w.components(separatedBy: " / ").first, !first.isEmpty {
            return first
        }
        return (cwd as NSString?)?.lastPathComponent ?? "Other"
    }

    /// Tab part of `where`, without the space prefix.
    var tab: String? {
        guard let w = `where` else { return nil }
        let parts = w.components(separatedBy: " / ")
        return parts.count > 1 ? parts.dropFirst().joined(separator: " / ") : nil
    }

    /// A terminal's own name (set with `hc run --name`) wins: sub-agents
    /// otherwise show their parent's tab label.
    var title: String { name ?? tab ?? address }

    /// Agents report a status (OSC 7501); plain programs never do.
    var isAgent: Bool { status != nil }

    /// Finished and not yet seen: what the Done section and its count show.
    var isDone: Bool { status == "done" && !seen }
}

/// The parts of herdr-core's Terminal record the app uses.
private struct RawTerminal: Decodable {
    struct Status: Decodable {
        let app: String?
        let state: String
        let kind: String?
        let msg: String?
    }
    struct Foreground: Decodable {
        let argv: [String]?
        let cwd: String?
    }

    let address: String
    let name: String?
    let cwd: String?
    let state: String?
    let status: Status?
    let status_ms: Double?
    let turn: Int?
    let labels: [String: String]?
    let foreground: Foreground?
    let argv: [String]?

    var session: Session {
        let program = (foreground?.argv?.first ?? argv?.first).map { ($0 as NSString).lastPathComponent }
        let message = status?.msg?.trimmingCharacters(in: .whitespacesAndNewlines)
        return Session(
            address: address,
            agent: status?.app ?? program,
            cwd: cwd,
            // A short-lived foreground program can report no folder ("").
            foregroundCwd: foreground?.cwd.flatMap { $0.isEmpty ? nil : $0 },
            state: state,
            status: status?.state,
            statusKind: status?.kind,
            statusMessage: message?.isEmpty == false ? message : nil,
            statusSince: status_ms.map { Date(timeIntervalSince1970: $0 / 1000) },
            turn: turn,
            where: labels?["where"],
            name: name
        )
    }
}

private struct RPCReply: Decodable {
    struct Payload: Decodable { let terminals: [RawTerminal] }
    struct RPCError: Decodable { let message: String }
    let result: Payload?
    let error: RPCError?
}

/// Finds and runs the `hc` and `herdr-app` command line tools.
enum HC {
    static let searchDirs: [String] = {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [
            ProcessInfo.processInfo.environment["HC_INSTALL_DIR"],
            "\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin",
        ].compactMap { $0 }
    }()

    static func locate(_ tool: String) -> String? {
        let pathDirs = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        for dir in searchDirs + pathDirs {
            let p = "\(dir)/\(tool)"
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }

    /// The app's environment with the tool folders on PATH (apps opened from Finder lack them).
    static var childEnvironment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = (searchDirs + [env["PATH"] ?? ""]).joined(separator: ":")
        return env
    }

    struct Failure: Error, CustomStringConvertible { let description: String }

    /// Runs a tool to completion and returns its stdout. With a timeout, the
    /// tool is stopped once it runs longer, and the call throws.
    static func run(_ tool: String, _ args: [String], input: Data? = nil,
                    timeout: TimeInterval? = nil, environment: [String: String] = [:]) throws -> Data {
        guard let exe = locate(tool) else { throw Failure(description: "\(tool) not found") }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.environment = childEnvironment.merging(environment) { _, new in new }
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        let inPipe = Pipe()
        if input != nil { p.standardInput = inPipe }
        try p.run()
        let stopper = DispatchWorkItem { if p.isRunning { p.terminate() } }
        if let timeout { DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: stopper) }
        defer { stopper.cancel() }
        if let input {
            inPipe.fileHandleForWriting.write(input)
            try? inPipe.fileHandleForWriting.close()
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        if p.terminationReason == .uncaughtSignal, let timeout {
            throw Failure(description: "\(tool) stopped after \(Int(timeout)) s")
        }
        if p.terminationStatus != 0 {
            let msg = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw Failure(description: msg.isEmpty ? "\(tool) exited \(p.terminationStatus)" : msg)
        }
        return data
    }

    /// Live terminals with full status (kind, message, since), through the
    /// API over stdin/stdout: `hc ls` leaves those out.
    static func list() throws -> [Session] {
        let request = #"{"jsonrpc":"2.0","id":1,"method":"terminal.list","params":{}}"# + "\n"
        let data = try run("hc", ["connect"], input: Data(request.utf8))
        guard let line = data.split(separator: 0x0A).first else { throw Failure(description: "no reply from hc") }
        let reply = try JSONDecoder().decode(RPCReply.self, from: Data(line))
        if let error = reply.error { throw Failure(description: error.message) }
        return (reply.result?.terminals ?? []).map(\.session)
    }
}

/// Follows `hc events --json` and calls back once per line.
/// Lines are buffered until a newline: the first line (the snapshot) is large.
final class EventStream {
    private var process: Process?
    private var buffer = Data()
    private let onLine: (Data) -> Void
    private let onExit: () -> Void
    private let queue = DispatchQueue(label: "herdrbar.events")

    init(onLine: @escaping (Data) -> Void, onExit: @escaping () -> Void) {
        self.onLine = onLine
        self.onExit = onExit
    }

    func start() throws {
        guard let exe = HC.locate("hc") else { throw HC.Failure(description: "hc not found") }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = ["events", "--json"]
        p.environment = HC.childEnvironment
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let chunk = h.availableData
            self?.queue.async { self?.consume(chunk) }
        }
        p.terminationHandler = { [weak self] _ in
            out.fileHandleForReading.readabilityHandler = nil
            DispatchQueue.main.async { self?.onExit() }
        }
        try p.run()
        process = p
    }

    func stop() {
        guard let p = process else { return }
        p.terminationHandler = nil
        if p.isRunning { p.terminate() }
        process = nil
    }

    private func consume(_ chunk: Data) {
        if chunk.isEmpty { return }
        buffer.append(chunk)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer.subdata(in: buffer.startIndex..<nl)
            buffer.removeSubrange(buffer.startIndex...nl)
            if !line.isEmpty { onLine(line) }
        }
    }
}
