import Foundation

/// What a task changed in its git repository, for the "Finished" alert:
/// files, lines added and lines removed.
struct Changes: Equatable {
    var files = 0
    var added = 0
    var removed = 0

    /// "no file changes", "1 file +12 −3", "6 files +120 −34".
    var text: String {
        guard files > 0 else { return "no file changes" }
        return "\(files) \(files == 1 ? "file" : "files") +\(added) −\(removed)"
    }
}

/// Measures what each task changed in its repository.
///
/// When a task starts, it records the working tree as a git tree object (the
/// baseline). When the task ends, it records the tree again and compares the
/// two, so changes that were already there before the task don't count, and
/// commits made during the task still do. New untracked files count when
/// they were written after the task started.
///
/// The person's own index is never written: the trees are built in a copy of
/// it (GIT_INDEX_FILE), and every git call runs without optional locks, so an
/// agent's own git commands never find the index locked by this app. Building
/// a tree does add objects for changed files to the repository's object
/// store; git's garbage collection removes them later, as it does for
/// `git stash create`.
///
/// Agents that share one working tree see each other's changes: the
/// repository can't tell who wrote what.
final class ChangeTracker {
    static let shared = ChangeTracker()

    struct Baseline: Codable, Equatable {
        /// The repository's top folder.
        let repo: String
        /// The working tree as a git tree object.
        let tree: String
    }

    private static let key = "taskBaselines"
    private let queue = DispatchQueue(label: "herdrbar.changes")
    /// Terminal address to the baseline of its current task. Kept across
    /// launches, like task starts. Only touched on `queue`.
    private var baselines: [String: Baseline] = {
        guard let data = UserDefaults.standard.data(forKey: ChangeTracker.key) else { return [:] }
        return (try? JSONDecoder().decode([String: Baseline].self, from: data)) ?? [:]
    }()

    /// Records the baseline for a task that just started in `dir`.
    func begin(address: String, dir: String?) {
        queue.async {
            let result = Result { () throws -> Baseline in
                guard let dir else { throw HC.Failure(description: "no local folder") }
                let repo = try Self.repo(at: dir)
                return Baseline(repo: repo, tree: try Self.tree(repo: repo, timeout: 10))
            }
            self.baselines[address] = try? result.get()
            self.save()
            switch result {
            case .success(let b): Log.write("changes begin \(address) \(b.repo) \(b.tree.prefix(8))")
            case .failure(let e): Log.write("changes begin \(address) none: \(e)")
            }
        }
    }

    /// What the task changed since its baseline, or nil when there's none
    /// (not a repository, started before this app saw it, or another folder).
    /// Calls back on the tracker's queue.
    func finish(address: String, dir: String?, started: Date?, timeout: TimeInterval,
                done: @escaping (Changes?) -> Void) {
        queue.async {
            guard let baseline = self.baselines.removeValue(forKey: address) else { return done(nil) }
            self.save()
            guard let dir, (try? Self.repo(at: dir)) == baseline.repo,
                  let now = try? Self.tree(repo: baseline.repo, timeout: timeout) else { return done(nil) }
            var changes = Self.diff(repo: baseline.repo, from: baseline.tree, to: now, timeout: timeout)
            if let started, changes != nil {
                let new = Self.newUntracked(repo: baseline.repo, since: started, timeout: timeout)
                changes?.files += new.files
                changes?.added += new.added
            }
            done(changes)
        }
    }

    /// Forgets a task's baseline without measuring it (its alert was skipped).
    func discard(address: String) {
        queue.async {
            guard self.baselines.removeValue(forKey: address) != nil else { return }
            self.save()
        }
    }

    /// Forgets baselines for terminals that are gone.
    func keep(_ addresses: Set<String>) {
        queue.async {
            let next = self.baselines.filter { addresses.contains($0.key) }
            guard next != self.baselines else { return }
            self.baselines = next
            self.save()
        }
    }

    /// For `--alert-preview`: what the working tree changed against HEAD.
    static func sinceHead(dir: String) -> Changes? {
        guard let repo = try? repo(at: dir),
              let head = try? git(repo, ["rev-parse", "--verify", "HEAD^{tree}"], timeout: 5),
              let now = try? tree(repo: repo, timeout: 10) else { return nil }
        return diff(repo: repo, from: head, to: now, timeout: 10)
    }

    private func save() {
        let data = try? JSONEncoder().encode(baselines)
        UserDefaults.standard.set(data, forKey: Self.key)
    }

    // MARK: git

    private static func git(_ repo: String, _ args: [String], timeout: TimeInterval,
                            environment: [String: String] = [:]) throws -> String {
        let data = try HC.run("git", ["--no-optional-locks", "-C", repo] + args,
                              timeout: timeout, environment: environment)
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The repository's top folder, for a folder on this Mac. Throws with
    /// the reason, which `begin` logs.
    private static func repo(at dir: String) throws -> String {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dir, isDirectory: &isDir), isDir.boolValue else {
            throw HC.Failure(description: "no folder \(dir)")
        }
        let top = try git(dir, ["rev-parse", "--show-toplevel"], timeout: 3)
        guard !top.isEmpty else { throw HC.Failure(description: "no repository top for \(dir)") }
        return top
    }

    /// The working tree's tracked files (and files staged as new) as a tree
    /// object, built in a copy of the index.
    private static func tree(repo: String, timeout: TimeInterval) throws -> String {
        let index = try git(repo, ["rev-parse", "--path-format=absolute", "--git-path", "index"], timeout: 3)
        guard FileManager.default.fileExists(atPath: index) else {
            throw HC.Failure(description: "no index at \(index)")
        }
        let copy = FileManager.default.temporaryDirectory
            .appendingPathComponent("herdrbar-index-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: copy) }
        // Git replaces the index by renaming a new file over it, so a copy is
        // always one whole version. Its file stats let `add -u` skip
        // unchanged files instead of reading every file.
        try FileManager.default.copyItem(at: URL(fileURLWithPath: index), to: copy)
        let indexCopy = ["GIT_INDEX_FILE": copy.path]
        _ = try git(repo, ["add", "-u"], timeout: timeout, environment: indexCopy)
        let tree = try git(repo, ["write-tree"], timeout: timeout, environment: indexCopy)
        guard !tree.isEmpty else { throw HC.Failure(description: "write-tree printed nothing") }
        return tree
    }

    private static func diff(repo: String, from a: String, to b: String, timeout: TimeInterval) -> Changes? {
        guard let out = try? git(repo, ["diff", "--shortstat", a, b], timeout: timeout) else { return nil }
        // " 6 files changed, 120 insertions(+), 34 deletions(-)"; empty when equal.
        func number(_ word: String) -> Int {
            guard let r = out.range(of: #"(\d+) \#(word)"#, options: .regularExpression) else { return 0 }
            return Int(out[r].split(separator: " ")[0]) ?? 0
        }
        return Changes(files: number("file"), added: number("insertion"), removed: number("deletion"))
    }

    /// Untracked files (not ignored) written since the task started, and
    /// their lines. Binary files and files over 1 MB count, without lines.
    private static func newUntracked(repo: String, since: Date, timeout: TimeInterval) -> Changes {
        guard let out = try? git(repo, ["ls-files", "--others", "--exclude-standard", "-z"], timeout: timeout)
        else { return Changes() }
        let paths = out.split(separator: "\0").prefix(2000)
        var changes = Changes()
        for path in paths {
            let url = URL(fileURLWithPath: repo).appendingPathComponent(String(path))
            guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                  let modified = values.contentModificationDate, modified >= since else { continue }
            changes.files += 1
            guard let size = values.fileSize, size <= 1_000_000,
                  let data = try? Data(contentsOf: url), !data.prefix(8000).contains(0) else { continue }
            var lines = data.reduce(0) { $1 == 0x0A ? $0 + 1 : $0 }
            if let last = data.last, last != 0x0A { lines += 1 }
            changes.added += lines
        }
        return changes
    }
}
