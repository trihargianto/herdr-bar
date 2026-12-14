import AppKit
import CryptoKit
import Foundation

/// Checks GitHub Releases for a newer Herdr Bar and installs it in place.
///
/// An update is installed only when its zip carries a valid Ed25519
/// signature from the release key (see scripts/update-key.swift), holds an
/// app with this bundle ID, and has the version the release names.
final class Updater: ObservableObject {
    static let shared = Updater()

    /// Public half of the release signing key.
    static let publicKey = "b2XTkJ/imF4qIisabUtbohb6G7+78pZbvGFvBq5gzs8="
    static let repo = "trihargianto/herdr-bar"
    static let autoInstallKey = "autoInstallUpdates"

    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(version: String)
        case installing(version: String)
        case failed(String)
    }

    struct Release: Equatable {
        let version: String
        let zip: URL
        let signature: URL
        let page: URL
    }

    @Published private(set) var state: State = .idle
    private(set) var release: Release?
    private var timer: Timer?

    /// Release builds set HBUpdates in Info.plist; local builds leave it out,
    /// so a release never replaces a copy built from source.
    var isEnabled: Bool { Bundle.main.object(forInfoDictionaryKey: "HBUpdates") as? Bool == true }

    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    var autoInstall: Bool {
        UserDefaults.standard.object(forKey: Self.autoInstallKey) as? Bool ?? true
    }

    /// Where updates come from; HERDR_BAR_UPDATE_URL points it elsewhere for testing.
    private var feedURL: URL {
        if let custom = ProcessInfo.processInfo.environment["HERDR_BAR_UPDATE_URL"], let url = URL(string: custom) {
            return url
        }
        return URL(string: "https://api.github.com/repos/\(Self.repo)/releases/latest")!
    }

    func start() {
        guard isEnabled else { return }
        // Shortly after launch, then once a day.
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in self?.check(userInitiated: false) }
        timer = Timer.scheduledTimer(withTimeInterval: 24 * 60 * 60, repeats: true) { [weak self] _ in
            self?.check(userInitiated: false)
        }
    }

    /// Hides an "up to date" or failure message.
    func dismiss() {
        if case .available = state { return }
        state = .idle
    }

    // MARK: Check

    func check(userInitiated: Bool) {
        if case .installing = state { return }
        if userInitiated { state = .checking }
        Task {
            do {
                let found = try await fetchLatest()
                await MainActor.run {
                    if let found, Self.isNewer(found.version, than: currentVersion) {
                        release = found
                        state = .available(version: found.version)
                        Log.write("update \(found.version) available (have \(currentVersion))")
                        if autoInstall && !userInitiated { install() }
                    } else {
                        release = nil
                        state = userInitiated ? .upToDate : .idle
                    }
                }
            } catch {
                Log.write("update check failed: \(error)")
                await MainActor.run { if userInitiated { state = .failed("Couldn't check for updates: \(error.localizedDescription)") } }
            }
        }
    }

    func fetchLatest() async throws -> Release? {
        struct Payload: Decodable {
            struct Asset: Decodable { let name: String; let browser_download_url: URL }
            let tag_name: String
            let html_url: URL
            let draft: Bool?
            let prerelease: Bool?
            let assets: [Asset]
        }
        var request = URLRequest(url: feedURL)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("HerdrBar/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        let (data, _) = try await URLSession.shared.data(for: request)
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        if payload.draft == true || payload.prerelease == true { return nil }
        let version = payload.tag_name.hasPrefix("v") ? String(payload.tag_name.dropFirst()) : payload.tag_name
        let zipName = "HerdrBar-\(version).zip"
        guard let zip = payload.assets.first(where: { $0.name == zipName })?.browser_download_url,
              let sig = payload.assets.first(where: { $0.name == zipName + ".sig" })?.browser_download_url
        else { return nil } // A release without a signed zip isn't installable.
        return Release(version: version, zip: zip, signature: sig, page: payload.html_url)
    }

    static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }
        let y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }

    // MARK: Install

    func install() {
        guard let release else { return }
        if case .installing = state { return }
        state = .installing(version: release.version)
        Task {
            do {
                let newApp = try await prepare(release)
                try await MainActor.run { try replaceAndRelaunch(with: newApp, version: release.version) }
            } catch {
                Log.write("update \(release.version) failed: \(error)")
                await MainActor.run { state = .failed("Update failed: \(error.localizedDescription)") }
            }
        }
    }

    struct UpdateError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Downloads, verifies and unpacks the update next to the running app
    /// (same volume, so the swap is a rename). Returns the new app's URL.
    func prepare(_ release: Release) async throws -> URL {
        let current = Bundle.main.bundleURL
        if current.path.contains("/AppTranslocation/") {
            throw UpdateError(message: "Move Herdr Bar to your Applications folder, open it from there, then try again.")
        }
        guard FileManager.default.isWritableFile(atPath: current.deletingLastPathComponent().path) else {
            throw UpdateError(message: "Can't write to \(current.deletingLastPathComponent().path).")
        }

        let (zipFile, _) = try await URLSession.shared.download(from: release.zip)
        let (sigData, _) = try await URLSession.shared.data(from: release.signature)
        let zipData = try Data(contentsOf: zipFile)

        guard let keyData = Data(base64Encoded: Self.publicKey),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData),
              let sigText = String(data: sigData, encoding: .utf8),
              let signature = Data(base64Encoded: sigText.trimmingCharacters(in: .whitespacesAndNewlines)),
              key.isValidSignature(signature, for: zipData)
        else { throw UpdateError(message: "The download's signature doesn't match. Nothing was installed.") }

        let work = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                               appropriateFor: current, create: true)
        let zipCopy = work.appendingPathComponent("update.zip")
        try zipData.write(to: zipCopy)
        try run("/usr/bin/ditto", ["-x", "-k", zipCopy.path, work.path])

        let newApp = work.appendingPathComponent("HerdrBar.app")
        guard let info = NSDictionary(contentsOf: newApp.appendingPathComponent("Contents/Info.plist")),
              info["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier,
              info["CFBundleShortVersionString"] as? String == release.version
        else { throw UpdateError(message: "The download isn't the expected Herdr Bar \(release.version).") }
        try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", newApp.path])
        // Files this app downloads aren't quarantined, but clear it anyway.
        _ = try? run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", newApp.path])
        return newApp
    }

    private func replaceAndRelaunch(with newApp: URL, version: String) throws {
        let current = Bundle.main.bundleURL
        _ = try FileManager.default.replaceItemAt(current, withItemAt: newApp)
        Log.write("updated to \(version); relaunching")
        // Reopen once this process has quit.
        let relaunch = Process()
        relaunch.executableURL = URL(fileURLWithPath: "/bin/sh")
        relaunch.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", current.path]
        try relaunch.run()
        NSApp.terminate(nil)
    }

    @discardableResult
    private func run(_ tool: String, _ args: [String]) throws -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        if p.terminationStatus != 0 {
            throw UpdateError(message: "\((tool as NSString).lastPathComponent) failed (\(p.terminationStatus)).")
        }
        return p.terminationStatus
    }
}
