# Claude Desktop on macOS 12 Monterey

[![Release](https://img.shields.io/github/v/release/ivdezine/claude-desktop-monterey-rebuild?style=flat-square)](https://github.com/ivdezine/claude-desktop-monterey-rebuild/releases/latest)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue?style=flat-square)](LICENSE)
[![macOS 12 Monterey](https://img.shields.io/badge/macOS-12%20Monterey-000000?style=flat-square&logo=apple&logoColor=white)](#requirements)
[![Intel & Apple Silicon](https://img.shields.io/badge/arch-x64%20%7C%20arm64-lightgrey?style=flat-square)](#tested-on)
[![Electron 43](https://img.shields.io/badge/Electron-43.x-47848F?style=flat-square&logo=electron&logoColor=white)](https://www.electronjs.org/blog/electron-43-0)
[![Shell](https://img.shields.io/badge/shell-bash-4EAA25?style=flat-square&logo=gnubash&logoColor=white)](build-claude-monterey.sh)
[![Unofficial](https://img.shields.io/badge/status-unofficial-orange?style=flat-square)](#claude-desktop-on-macos-12-monterey)
[![Last commit](https://img.shields.io/github/last-commit/ivdezine/claude-desktop-monterey-rebuild?style=flat-square)](https://github.com/ivdezine/claude-desktop-monterey-rebuild/commits/main)

Run the **current** Claude Desktop release on macOS 12 Monterey, which Anthropic
no longer supports. A single script rebuilds the official app on an older
Electron runtime that still works on Monterey.

> **Unofficial.** Not affiliated with or endorsed by Anthropic. This project
> contains no Anthropic code and redistributes nothing from Anthropic: the
> script downloads the official release onto *your* Mac from Anthropic's own
> CDN and modifies that local copy. You are responsible for complying with
> [Anthropic's terms of service](https://www.anthropic.com/legal/consumer-terms).
> Provided as is, with no warranty.

## The problem

Claude Desktop builds from September 2026 onward ship on Electron 44 or later,
and [Electron 44 requires macOS 13](https://www.electronjs.org/blog/electron-44-0).
Anthropic's update server reads the macOS version your app reports and simply
stops offering new builds to Monterey machines. The last version a Monterey Mac
can get officially is **1.46388.4**. Newer models and features never show up.

| Mac reports | Server offers |
|---|---|
| macOS 12.x | 1.46388.4 (September 2026) |
| macOS 13+ | the current release |

## How the fix works

Claude's application code lives in one archive (`app.asar`) inside the app
bundle and does not depend on which Electron major it runs on. The script:

1. **Asks the update server what macOS 13 users get** and downloads that exact
   release zip from `downloads.claude.ai`, verifying the SHA-256 the server
   publishes for it.
2. **Downloads Electron 43** from the official
   [electron/electron releases](https://github.com/electron/electron/releases),
   the last major that runs on macOS 12, and verifies it against Electron's
   `SHASUMS256.txt`.
3. **Moves Claude's code into the Electron 43 shell**: `app.asar`, the
   unpacked native modules, resources and helper binaries.
4. **Turns the in-app updater off.** Left on, it would reinstall an Electron 44
   build and break the app. Every place the desktop updater reads its
   "disabled by enterprise policy" setting is made to read true. Claude Code
   and extension updates, which live elsewhere, keep working.
5. **Fixes `Info.plist`**: executable name, a distinct bundle ID, version
   number, `claude://` sign-in URL scheme, and the privacy permission strings
   for microphone, screen recording and so on.
6. **Shims the Swift native addons.** Claude's `@ant/claude-swift` modules are
   compiled for macOS 13, where Apple moved some Swift runtime symbols into
   different system libraries. A small re-export dylib points dyld at where
   macOS 12 keeps them. Each addon is test-loaded; one that needs a genuinely
   macOS 13-only API is left untouched so the app's own fallback kicks in.
7. **Sets Electron fuses** to match the official build (cookie encryption on,
   Node debugging switches off) and **ad-hoc signs** the result.

The output is `Claude-Monterey.app`. It uses the same data folder as the
official app, so sign-in, settings and local history carry over.

## Requirements

- macOS 12 Monterey (Intel or Apple Silicon; see *Tested on* below)
- [Node.js](https://nodejs.org) (for `npx @electron/asar` and `@electron/fuses`)
- Xcode or the Command Line Tools (`clang`, `codesign`, `install_name_tool`,
  `PlistBuddy`). The Swift addon shim needs a macOS SDK; without one that step
  is skipped and the app still works.
- A Claude account
- About 1 GB of free disk space for the downloads and build

## Usage

```bash
git clone https://github.com/ivdezine/claude-desktop-monterey-rebuild.git
cd claude-desktop-monterey-rebuild

./build-claude-monterey.sh --check      # compare installed vs available versions, downloads nothing
./build-claude-monterey.sh --install    # build and install /Applications/Claude-Monterey.app
```

Or grab just the script from the
[latest release](https://github.com/ivdezine/claude-desktop-monterey-rebuild/releases/latest):

```bash
curl -fsSLO https://github.com/ivdezine/claude-desktop-monterey-rebuild/releases/latest/download/build-claude-monterey.sh
chmod +x build-claude-monterey.sh && ./build-claude-monterey.sh --install
```

Then quit the old `Claude.app` (Cmd+Q) and open **Claude-Monterey**. The first
launch shows a Keychain prompt for **"Claude Safe Storage"**. Enter your Mac
login password and click **Always Allow**. That is macOS letting the new bundle
read the encryption key the official app created; it is expected.

Keep the old `Claude.app` around for a few days as a fallback, then delete it.
**Do not run both at the same time**; they share one data folder.

### Updating

The rebuilt app **never updates itself**; an automatic update would install an
Electron 44 build that cannot launch on Monterey, so the in-app updater is
switched off. When the app tells you updates are unavailable, that is expected.
To update, re-run the script. It always fetches whatever is current, and your
sign-in and history are untouched.

```bash
./build-claude-monterey.sh --check      # is there a newer release?
./build-claude-monterey.sh --install    # build it, quit the running app, swap, relaunch
```

Building works while Claude-Monterey is running. Only the final swap needs it
closed, and the script quits and relaunches it for you. If you built without
`--install`, finish with `--install-only`.

### Options

| Variable / flag | Default | Purpose |
|---|---|---|
| `--check` | | Print versions and exit |
| `--install` | | Build, then copy to `/Applications` (quits a running Claude-Monterey first, relaunches after) |
| `--install-only` | | Skip the build and install the last one built |
| `SRC_APP` | *(download)* | Path to an official `Claude.app` to use instead of downloading, e.g. `/Volumes/Claude/Claude.app` from a mounted DMG |
| `ELECTRON_VERSION` | `43.9.2` | Electron release to use. Stay on 43.x |
| `WORKDIR` | `~/claude-monterey` | Build and cache directory |

If the update endpoint ever stops answering, download the DMG from
[claude.com/download](https://claude.com/download) in a browser, mount it, and
run with `SRC_APP=/Volumes/Claude/Claude.app`.

## Known limitations

- **No native macOS notifications.** The `swift_addon.node` module also uses
  `SwiftUI.ImageRenderer`, a macOS 13 API, so it cannot load on 12. The app logs
  `Failed to load claude-swift` and continues. Low Data Mode detection is lost
  for the same reason. The Computer Use addon does load through the shim.
- **Claude Code tab.** Anthropic's desktop-bundled Claude Code binaries have
  crashed on macOS 12 in some builds
  ([#91381](https://github.com/anthropics/claude-code/issues/91381),
  [#96105](https://github.com/anthropics/claude-code/issues/96105)). If the
  Code tab fails to start a session, use the standalone CLI in a terminal.
- **Electron 43 reaches end of life around 5 January 2027.** After that the
  browser engine inside stops receiving security fixes, though the Claude code
  on top keeps updating. There is no newer Electron for Monterey.
- **Unsupported configuration.** Features relying on macOS 13+ APIs may
  misbehave. Anthropic does not test on Monterey.
- **Undocumented endpoint.** The script discovers the current release through
  the app's own update API. Anthropic could change it at any time; the
  `SRC_APP` fallback above does not depend on it.

## Tested on

- MacBook Pro (Intel, x86_64), macOS 12.7.6, Claude 19.9903.1 and 20.3155.2 on
  Electron 43.9.2. Chat, Code tab, sign-in, MCP connectors all working.

Apple Silicon is detected and should work, but has not been tried. Reports
welcome.

## Troubleshooting

| Symptom | What to do |
|---|---|
| `Updater patch matched nothing` | Anthropic changed the updater code. Open an issue with the Claude version printed by `--check`. |
| App launches but cannot find its resources | The executable was left named `Electron`. Re-run the script. |
| Second launch does nothing | An instance is still running: `pkill -f Claude-Monterey.app/Contents` |
| Sign-in link does nothing | Another app owns `claude://`. Quit the old `Claude.app` and re-run with `--install`. |
| Checksum mismatch | A download was corrupted or tampered with. Delete `~/claude-monterey/cache` and retry. |
| Anything else | Check `~/Library/Logs/Claude/main.log` |

## Credits

The runtime-swap approach was first published by
[osamaalgendy/claude-desktop-monterey](https://github.com/osamaalgendy/claude-desktop-monterey).
This script was written independently and adds release discovery with checksum
verification, the Swift addon shim, fuse configuration, and `Info.plist`
carry-over.

## License

[MIT](LICENSE) for the script and documentation. Claude Desktop and Electron
remain under their own licenses.
