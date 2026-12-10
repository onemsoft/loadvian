# Installation

## Requirements

| Item | Requirement |
|---|---|
| Hardware | Mac with Apple silicon |
| macOS | 26 or later. Tested: macOS 27.2.1 (26B131) |
| Xcode | Required for simulator features (`xcrun simctl`). Tested: Xcode 27.2 |
| Disk | About 30 MB for the app; the state folder stays well under 1 MB |

Intel Macs are not supported.

## Install from the DMG (recommended)

1. Download `Loadvian-1.0.0.dmg` and `Loadvian-1.0.0.dmg.sha256` from the [v1.0.0 release](https://github.com/onemsoft/loadvian/releases/tag/v1.0.0).
2. [Verify the download](#verify-the-download).
3. Open the DMG and drag **Loadvian** into **Applications**.
4. Open Loadvian from Applications. macOS shows the standard "downloaded from the internet" prompt; the app is signed with Developer ID and notarized by Apple.

### Verify the download

```sh
cd ~/Downloads
shasum -a 256 -c Loadvian-1.0.0.dmg.sha256
# Loadvian-1.0.0.dmg: OK
```

Expected SHA-256: `d8fbf6fac9505e00757a8d04b56541ad34d65a770b4cce3468fb5ccdc64cda31`

Optional signature checks:

```sh
xcrun stapler validate Loadvian-1.0.0.dmg
spctl --assess --type open --context context:primary-signature -vv Loadvian-1.0.0.dmg   # accepted, source=Notarized Developer ID
```

## Homebrew

```sh
brew tap onemsoft/tap
brew trust onemsoft/tap
brew install --cask onemsoft/tap/loadvian
```

Recent Homebrew versions load casks from third-party taps only after you trust the tap once (`brew trust`). The cask installs `Loadvian.app` and links the `loadvian` CLI. `brew uninstall --cask loadvian` quits Loadvian and removes the app and the link; your Loadvian data stays in place. See [distribution.md](distribution.md).

## Using the CLI

The CLI ships inside the app:

```sh
/Applications/Loadvian.app/Contents/Helpers/loadvian version   # loadvian 1.0.0
```

Optionally add it to your shell for convenience (Homebrew does this for you):

```sh
mkdir -p ~/.local/bin && ln -s /Applications/Loadvian.app/Contents/Helpers/loadvian ~/.local/bin/loadvian
```

## First run

- Loadvian starts in **observation mode**. Active management is off; nothing is booted, built, deleted or changed.
- The background service (`loadviand`) starts when you press **Start Service** or, if you enable it, when the app opens (Settings → Startup). It runs as your user, with no root and no network listener.
- To connect an AI agent, see [agent-integration.md](agent-integration.md).
- To let Loadvian coordinate real simulators and builds, see [production-activation.md](production-activation.md).

## Build from source

```sh
git clone https://github.com/onemsoft/loadvian.git && cd loadvian
swift build -j 2 -c release --product loadvian --product loadviand
scripts/build-app.sh            # ad-hoc signed build/Loadvian.app for local use
```

Self-built apps are ad-hoc signed. Notifications and login items need a properly signed app.

## Uninstall

1. Quit Loadvian (menu bar panel → Quit, or ⌘Q). If you started `loadviand run` in a terminal, stop it with Ctrl-C.
2. Remove MCP entries you added to your agents (for example `claude mcp remove loadvian`).
3. Move `/Applications/Loadvian.app` to the Trash (or `brew uninstall --cask loadvian`).
4. Optional: remove local state yourself:
   - `~/Library/Application Support/Loadvian`
   - `~/Library/Preferences/com.onemsoft.labs.loadvian.plist`

Loadvian never deletes these for you.
