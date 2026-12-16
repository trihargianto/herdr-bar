# Herdr Bar

A macOS menu bar app for Herdr. It shows your herdr-core agents at a glance: which ones need you, which have finished, which are still working and for how long.

<img src="docs/screenshot.png" alt="Herdr Bar popover with sections for Needs you, Done, Working and Idle" width="400">

Unofficial and not affiliated with Herdr. It talks to herdr-core only through the `hc` and `herdr-app` command line tools that Herdr installs.

## Features

- **Menu bar icon:** the Herdr ram, with a count: `2` while two agents work, `1!` when one needs you.
- **Sections by status:** Needs you, Done, Working, Idle (and Shells, if you turn them on). Each row shows its space and what the agent is doing or waiting on.
- **Why an agent is blocked:** "Needs permission", "Asked a question" or "Needs login", when the agent says.
- **Time per task:** how long a working agent has been on its current task, including pauses for your prompts. Blocked agents show how long they've waited.
- **Click to jump:** opens Herdr on that agent.
- **Peek:** the chevron shows the agent's last output, without its input box and status line.
- **Reply:** send an agent a message from the popover. Shells and blocked agents can't be messaged here, so nothing runs as a command or answers a permission prompt by accident.
- **Notifications:** when an agent needs you, hits an error, or finishes. Clicking one opens Herdr on it. "Finished" ones have a Reply field, so you can send the agent its next message from the alert.
  - **They say what happened.** A "Finished" alert shows the end of the agent's last message, how long the task took, and what it changed in its git repository (`6 files +120 −34`). A blocked one shows what the agent is waiting on.
  - **Less noise.** By default, "Finished" alerts skip tasks under 30 seconds (the settings menu changes this). No alert comes about an agent that's on screen in Herdr while you're at the Mac. Alerts stack by space in Notification Center.
- **Mark as seen:** the check on a finished agent, or **Mark all seen**, moves it from Done to Idle. Opening it in Herdr does the same. Its next finish shows up as done again. The settings menu can add the count of finished agents to the menu bar (`✓1`).
- **Setup help:** if `hc` or `herdr-app` can't be found, the popover says which and where it looked, and clears once they're installed.
- **Start at login**, from the settings menu.
- **Updates itself** from GitHub Releases: checks at launch and daily, and installs new versions automatically (or after you click Install, if you turn that off). **Check for Updates…** is in the settings menu.

## Install

1. Download **HerdrBar-x.y.z.zip** from the [latest release](https://github.com/trihargianto/herdr-bar/releases/latest) and unzip it.
2. Move **HerdrBar.app** to your Applications folder.
3. Open it. macOS blocks it the first time, because the app isn't notarized by Apple. Open **System Settings > Privacy & Security**, scroll down, and click **Open Anyway** next to HerdrBar. You only do this once.

   Or, in Terminal:

   ```sh
   xattr -dr com.apple.quarantine /Applications/HerdrBar.app
   ```

4. Look for the ram in your menu bar.

Releases run on Apple Silicon and Intel. The menu bar shows the Herdr ram, taken from your installed Herdr. The app itself uses Herdr Bar's own icon, since releases don't include Herdr's logo.

## Requirements

- macOS 14 or later
- Herdr with herdr-core (`hc` and `herdr-app` in `~/.local/bin`)

## Build from source

Needs Swift 5.9 or later. The Command Line Tools are enough (`xcode-select --install`); Xcode is not needed.

```sh
git clone https://github.com/trihargianto/herdr-bar.git
cd herdr-bar
./build.sh
open build/HerdrBar.app
```

`build.sh` builds a release binary, wraps it in `build/HerdrBar.app` and signs it ad hoc. For the app icon it copies Herdr's from `/Applications/Herdr.app` (set `HERDR_APP` if Herdr lives elsewhere); Herdr's icon is their logo, so it isn't kept in this repo. Without Herdr installed, it uses Herdr Bar's own icon, which `scripts/make-icon.swift` draws.

The first time it posts a notification, macOS asks whether to allow them. To start it at login, use the gear menu in the popover. That registers the app where it is, so move it to `/Applications` first if you want it there.

## How it works

- `hc events --json` runs as a child process. Its events only signal that something changed (spinner title updates are ignored). The list is then fetched with a `terminal.list` request over `hc connect` (about 20 ms), which includes why an agent is blocked, its own status message, and when its status changed.
- An agent is a terminal that reports a status (OSC 7501). Plain programs don't, so they show as shells.
- If the stream ends or stops sending heartbeats, the app reconnects with backoff.
- Task time runs from an agent's move out of idle or done until it's idle or done again. The app keeps these start times across its own restarts.
- Clicking a row runs `herdr-app do agent.focus --terminal <t>` (`pane.focus` for shells).
- To count a task's changes, the app records the agent's repository as a git tree when the task starts and again when it ends, and compares the two. Changes that were there before the task don't count, and commits made during it do. The trees are built in a copy of the index, so your own index is never written or locked. Agents that share one working tree count each other's changes.
- `hc` and `herdr-app` are found in `~/.local/bin` (or `HC_INSTALL_DIR`), since apps opened from Finder don't get your shell's PATH.

## Updates

Release builds check `https://api.github.com/repos/trihargianto/herdr-bar/releases/latest` at launch and once a day. An update is installed only if:

- its zip has a valid Ed25519 signature from the release key (the public key is built into the app),
- the app inside has the same bundle ID and the version the release names, and
- its code signature verifies.

The app then replaces itself in place and relaunches. Copies built from source don't update themselves.

## Releasing

Push a version tag. GitHub Actions (`.github/workflows/release.yml`) runs `release.sh` on a macOS runner after you approve the run:

```sh
git tag v0.3.0 && git push origin v0.3.0
```

The job uses the `release` environment, which holds the signing key as the `UPDATE_SIGNING_KEY` secret and needs a reviewer's approval before it starts. It stops if the key doesn't match the public key built into the app. To set it up once, in **Settings > Environments**, create `release`, add yourself as a required reviewer, limit it to tags matching `v*`, and add the secret with the contents of `~/.config/herdr-bar/update-signing-key`.

To release from your own Mac instead:

```sh
./release.sh 0.2.0           # build a universal zip in dist/ and publish release v0.2.0
./release.sh 0.2.0 --local   # build the zip only
```

Release zips are built for Apple Silicon and Intel, signed ad hoc, and use Herdr Bar's own icon instead of Herdr's. `release.sh` also signs each zip for the updater with the private key at `~/.config/herdr-bar/update-signing-key` (made by `swift scripts/update-key.swift public`). Keep a backup of that key: without it, installed copies can't verify new releases.

## Debugging

```sh
B=build/HerdrBar.app/Contents/MacOS/HerdrBar
$B --dump                          # print the sessions the app sees
$B --peek t3                       # print what peek shows for terminal t3
$B --alert-preview t3              # print the Finished alert t3 would get (changes against HEAD)
$B --demo-alerts                   # post a Needs-you and a Finished alert about made-up agents
$B --snapshot out.png [--expand]   # render the popover offscreen with live data
$B --snapshot out.png --demo       # same, with made-up agents
$B --snapshot out.png --demo-missing   # the setup help shown when hc and herdr-app aren't found
$B --menu-icon out.png             # render the menu bar silhouette large
$B --menu-label out.png "1! ✓2"    # render the whole menu bar label (ram and count) at 8x
HERDR_BAR_UPDATE_URL=file:///path/latest.json $B --self-update   # run an update without the UI
```

The app logs notifications and reconnects to `~/Library/Logs/HerdrBar.log`.

## License

[MIT](LICENSE), including Herdr Bar's own icon. Herdr and its icon belong to their owners.
