# AGENTS.md

This file provides guidance to Agents when working with code in this repository.

Herdr Bar is a macOS 14+ menu bar app (SwiftUI `MenuBarExtra`, `LSUIElement`) that shows herdr-core agents. It's unofficial: it talks to Herdr only through the `hc` and `herdr-app` CLIs. It's a single SwiftPM executable target with no dependencies, no Xcode project, and no tests or linter.

## Commands

```sh
./build.sh                    # release build -> build/HerdrBar.app, ad hoc signed, registered with Launch Services
open build/HerdrBar.app
swift build                   # compile check only (no .app bundle, no Info.plist)
./release.sh 0.2.0 --local    # universal zip in dist/ without publishing
./release.sh 0.2.0            # also publishes a GitHub release (needs a clean tree and gh)
```

`build.sh` is configured by environment variables, all documented at the top of the script: `VERSION`, `BUILD`, `ARCHS`, `BUNDLE_HERDR_ICON`, `HERDR_APP`, `OUT`, `REGISTER` and `UPDATES`. Raise `BUILD` when the icon changes, because Notification Center caches icons per build number.

### Verifying changes without the UI

The binary has CLI modes, handled in `HerdrBarApp.init` in `App.swift`. Use them to check work, because the popover can't be screenshotted directly:

```sh
B=build/HerdrBar.app/Contents/MacOS/HerdrBar
$B --dump                                  # sessions as the app parses them
$B --peek t3                               # what Peek shows for terminal t3
$B --snapshot out.png [--expand] [--demo] [--demo-blocked] [--demo-missing]   # render the popover offscreen (dark mode, 2x); --demo-missing shows the setup screen
$B --menu-icon out.png                     # menu bar silhouette, large
$B --menu-label out.png "1! ✓2"            # whole menu bar label at 8x; the label is one template image (MenuIcon.label), never Image + Text
HERDR_BAR_UPDATE_URL=file:///path/latest.json $B --self-update   # run the updater headless
```

Use `--demo` for any screenshot that will be shared, since it shows made-up agents instead of real work. Runtime logs (notifications, reconnects) go to `~/Library/Logs/HerdrBar.log`.

## Architecture

**Data flow (`HC.swift`, `Store.swift`):**

- `EventStream` runs `hc events --json` as a long-lived child process.
- Events are only a "something changed" signal. `Store.handle` drops heartbeats and noisy event types (`title`, `size`, `doc`), then debounces a refresh by 250 ms.
- The refresh calls `HC.list()`, which pipes one JSON-RPC `terminal.list` request into `hc connect`. It does not use `hc ls`, because `hc ls` leaves out the status kind, message and timestamp. Note that the doc comment on `Store` still says `hc ls --json`; that comment is stale.
- A watchdog reconnects after 40 s with no lines (`hc` sends a heartbeat every 15 s). If the stream exits, the app reconnects with exponential backoff capped at 30 s.

**Agent vs shell:** a terminal is an agent if and only if it reports a status (OSC 7501), so `Session.isAgent` is `status != nil`. Statuses are idle, working, done, blocked and error. Shells can't receive replies, because the text would run as a command. Blocked agents can't receive replies either, so a reply never answers a permission prompt by accident.

**Task timing:** herdr-core's `status_ms` resets on every status change. So `Store.stampTasks` keeps its own task start per terminal address, persisted in `UserDefaults` (`taskStarts`). A task spans working and blocked, and ends at idle or done.

**Seen (done agents):** marking a done agent seen, or opening it, moves it from Done to Idle. This is only the app's view; herdr-core still reports `done`. `Store.seenDone` maps address to the `statusSince` at the time it was seen, persisted in `UserDefaults` (`seenDone`), so the agent's next finish shows as done again. `Session.seen` is stamped in `refresh` and `load`. Use `Session.isDone` for "unseen done" in the UI and counts. `notifyChanges` keeps comparing the raw `status`.

**Missing tools:** each refresh checks `HC.locate` for `hc` and `herdr-app` and publishes `Store.missingTools`. When it's non-empty, the list is cleared and `SetupView` replaces the popover's content. The stream's reconnect backoff keeps refreshing, so the screen clears itself once the tools appear.

**Notifications:** `Store.notifyChanges` diffs the old and new session lists and posts or clears alerts through `Notifier`. It skips the first load, so a launch doesn't trigger a burst of alerts. Clicking a notification calls `Store.focus`, which runs `herdr-app do agent.focus` (or `pane.focus` for shells). Only "Finished" notifications carry the Reply text field (`Notifier.replyCategory`); blocked and error alerts never do. `Store.replyFromNotification` looks the agent up again and refuses if it's gone, isn't an agent, or is now blocked; a failed send posts a "Reply not sent" notification.

**Finding tools:** apps launched from Finder don't get the shell's PATH. `HC.locate` searches `HC_INSTALL_DIR`, `~/.local/bin`, Homebrew and system directories, and `HC.childEnvironment` puts those directories on PATH for child processes. Run every external tool through `HC.run` or `HC.locate`.

**Peek (`Peek.swift`):** this is screen scraping of `hc read` output. It cuts off the agent's own UI: Agent's input box between `─` rules, and Codex's `›` prompt and footer. If an agent changes its TUI, this file is what breaks.

**UI:** almost all of the UI is in `SessionsView.swift`. The `snapshotMode` environment key changes the rendering for `--snapshot`. `MenuIcon` builds a template image from Herdr's own icon at runtime. It uses the bundled `AppIcon.icns` from local builds, or the installed `/Applications/Herdr.app`; it never uses `HerdrBar.icns`.

## Icons and licensing

Herdr's icon is Herdr's logo, so it's never committed or shipped. `build.sh` copies it from the installed Herdr for local builds only. Releases set `BUNDLE_HERDR_ICON=0` and use `Resources/HerdrBar.icns`, which `scripts/make-icon.swift` draws.

## Updates and releases

- Self-update is on only when `Info.plist` has `HBUpdates=true`. Only `release.sh` sets it (`UPDATES=1`), so copies built from source never update themselves.
- `Updater` installs an update only if all three checks pass:
  - the zip's `.sig` is a valid Ed25519 signature from the public key embedded in `Updater.publicKey`;
  - the app inside has bundle ID `local.herdrbar.app` and the version the release names;
  - its code signature verifies.
- `release.sh` signs zips with the private key at `~/.config/herdr-bar/update-signing-key` (managed by `scripts/update-key.swift`). Never move that key into the repo. If the key changes, `Updater.publicKey` must change too, and installed copies will stop accepting updates.
- The release version comes from `release.sh`'s argument. The build number is a UTC timestamp, so it always increases.
- Normal releases run in CI: pushing a `vX.Y.Z` tag starts `.github/workflows/release.yml`. It waits for approval in the `release` environment, writes the `UPDATE_SIGNING_KEY` secret to the key path, checks it against `Updater.publicKey`, then runs `release.sh`. Keep `release.sh` runnable unattended (no prompts), since CI calls it.
