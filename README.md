<img src="assets/jump-icon.png" width="64" height="64" alt="Jump icon">

# Jump

A small, fast, extensible macOS launcher built in native Swift 6 (AppKit, SwiftUI, SwiftData, CryptoKit) with zero third-party dependencies.

Jump uses macOS Liquid Glass for its palette, stays under **40 MB** of idle RAM (Settings runs in a separate process that exits when you close it), and needs no Accessibility, Screen Recording, or Full Disk Access permissions by default.

![Jump Liquid Glass palette demo](assets/demo.gif)

## What's built in

- **App launcher** — fuzzy search with frecency ranking, inline ghost completion, and `⌘K` actions (Open, Quit, Force Quit, Restart, Reveal in Finder, Copy Path).
- **Messages Quick Reply** (opt-in) — select Messages and press `Tab` to find an existing iMessage conversation.
- **Clipboard history** — 30-day text and image history, encrypted at rest (AES-GCM + Keychain). `Return` copies only (no Accessibility needed); skips password-manager copies.
- **Caffeine** — keep your Mac awake with native IOKit assertions (`Return` toggles, `Tab` sets duration). Menu bar icon appears only while active.
- **Scripts** — drop executable scripts into `~/.config/jump/scripts` with optional header metadata, arguments, and output display.
- **Inline math** — exact `Decimal` arithmetic directly in root search.
- **Dark Mode toggle** — type `dark` or `light` to switch macOS appearance. Asks for Automation access to System Events on first use.

New features plug in as compiled-in Swift modules conforming to `JumpModule` — disabled modules start no watchers or timers.

## Messages Quick Reply

Enable **Messages Quick Reply** in Jump Settings → Modules. Leave Applications enabled.
Search for Messages. Return opens the app as usual. Tab opens the chat picker.

- Reading history requires Full Disk Access for Jump. This grants access beyond Messages. After granting it in System Settings → Privacy & Security, relaunch Jump.
- Choose **Use Contact Names** for optional Contacts access. Otherwise search by phone number, email, or group name.
- Choose **Allow Replies** to grant Automation for Messages. This may start Messages in the background.

Choose a conversation with the arrow keys and Return. Quick Reply shows the last two messages. Click Expand or type a second line to see up to 60 recent messages. Shift-Return inserts a newline. Return sends and keeps the composer open. Escape goes back. Hiding Jump clears all drafts.

Only existing iMessage chats support replies. Jump reads the local Messages database without changing it. macOS updates can affect compatibility. If a send is unconfirmed, check Messages before retrying. A matching outgoing message does not guarantee delivery.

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

## Platform support

See the [support matrix](Conformance/SUPPORT.md) and [contributor checks](CONTRIBUTING.md).
## Windows

See [Jump for Windows](Windows/README.md) for setup, keyboard shortcuts and Windows-specific behavior.
