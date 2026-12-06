<img src="assets/jump-icon.png" width="64" height="64" alt="Jump icon">

# Jump

A small, fast, extensible macOS launcher built in native Swift 6 (AppKit, SwiftUI, SwiftData, CryptoKit) with zero third-party dependencies.

Jump uses macOS Liquid Glass for its palette, stays under **40 MB** of idle RAM (Settings runs in a separate process that exits when you close it), and needs no Accessibility, Screen Recording, or Full Disk Access permissions.

![Jump Liquid Glass palette demo](assets/demo.gif)

## What's built in

- **App launcher** — fuzzy search with frecency ranking, inline ghost completion, and `⌘K` actions (Open, Quit, Force Quit, Restart, Reveal in Finder, Copy Path).
- **Clipboard history** — 30-day text and image history, encrypted at rest (AES-GCM + Keychain). `Return` copies only (no Accessibility needed); skips password-manager copies.
- **Caffeine** — keep your Mac awake with native IOKit assertions (`Return` toggles, `Tab` sets duration). Menu bar icon appears only while active.
- **Scripts** — drop executable scripts into `~/.config/jump/scripts` with optional header metadata, arguments, and output display.
- **Inline math** — exact `Decimal` arithmetic directly in root search.

New features plug in as compiled-in Swift modules conforming to `JumpModule` — disabled modules start no watchers or timers.

## Requirements

- macOS 26+
- Xcode (for `xcrun actool` and Swift 6.2+)

## One-shot install with a coding agent

Copy this into Claude Code, Codex, Cursor, or any coding agent:

```text
Clone https://github.com/narulaskaran/jump-launcher into ~/jump-launcher (or your preferred directory), run `swift test`, check `security find-identity -v -p codesigning` and run `./Scripts/setup-cert.sh` if no `Apple Development` or `Jump Local Dev` cert exists, run `./Scripts/build-app.sh release --install`, and tell me if Spotlight's ⌘Space shortcut needs to be disabled in System Settings.
```

## Manual build & install

```sh
git clone https://github.com/narulaskaran/jump-launcher.git
cd jump-launcher
swift test

# Optional: create a local self-signed cert if you don't have an Apple Development cert
./Scripts/setup-cert.sh

./Scripts/build-app.sh release --install
```

Jump binds `⌘Space`. If Spotlight still opens alongside it, turn off Spotlight's shortcut in **System Settings → Keyboard → Keyboard Shortcuts → Spotlight** (Jump's Settings panel also checks for this).

## Architecture & extending Jump

See [AGENTS.md](AGENTS.md) for the codebase layout, engineering invariants, QA commands, and how to add a `JumpModule`.

## License

[MIT](LICENSE)
