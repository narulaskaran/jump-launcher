# Jump — Agent Guide (`AGENTS.md`)

Jump is a native macOS 26+ app launcher built in Swift 6 + AppKit (`NSPanel`) + SwiftUI + SwiftData + CryptoKit with zero third-party dependencies.

See [SPEC.md](SPEC.md) for the v1 technical specification.

---

## Project Structure

- `Conformance/` and [CONTRIBUTING.md](CONTRIBUTING.md) — follow the cross-platform contract for every feature on either platform. Require implementation and native tests or an explicit unsupported reason on each platform. Regenerate the matrix and run portable checks. Never add wiring-only exceptions.

- `Package.swift` — SwiftPM manifest (`JumpCore` pure library, `JumpApp` executable, `JumpCoreTests`, `JumpAppTests`).
- `Sources/JumpCore/` — Foundation + CryptoKit only (no AppKit/SwiftUI/SwiftData): `Matching/` (`FuzzyMatcher`, `FrecencyScorer`, `PaletteAggregator`, `AppCanonicalizer`, `MessageMatcher`), `Math/` (`MathEngine`), `Scripts/` (`ScriptHeaderParser`), `Security/` (`ClipboardCrypto`), `Models/` (`CoreModels`, `RetentionPolicy`, `CaffeineDurationParser`, `MessageText`).
- `Sources/JumpApp/` — Native macOS app:
  - `App/` — `JumpMain`, `AppDelegate`, `AppCore`, `AppPaths`, `PreferencesStore`, `HotKeyCenter`, `HiddenMainMenu`, `LaunchAtLoginManager`, `FSEventDirectoryWatcher`, `JSONLineProcessSupervisor`, `ProcessDiagnostics`, `SharedUtilities`, `UXSnapshotRenderer` (DEBUG-only offscreen visual QA: `.build/debug/Jump --render-ux-qa <dir>`).
  - `Palette/` — `PalettePanel` (stationary transparent canvas: never resized while visible; SwiftUI draws Liquid Glass bubbles in a `GlassEffectContainer` or the Minimal frosted card and animates all sizing), `PaletteTheme` (incl. `LiquidMetrics`, `LiquidGlassTokens`), `LiquidLayout` (Mix geometry + hit-test), `LiquidSurfaceModel` (observable sub-models + nine-slot pill pool sync), `LiquidPalette` (root glass stack, capsule, `⌘K` chips), `LiquidPillViews` (result pills, lens/highlight, `NeutralGlyphTile`), `SearchField`, `HUDWindowController`, `PaletteState`, `PaletteViews`, `PaletteWindowController`.
  - `Storage/` — `JumpDatabase` (`@ModelActor` SwiftData), `KeychainKeyStore`, `BlobStore`.
  - `Modules/` — `Protocol/` (`JumpModule`, `PaletteScreenController`, `ModuleRegistry`), `Applications/`, `Messages/` (opt-in picker, quick reply, read-only MessageStore and native Apple events), `Clipboard/`, `Caffeine/` (single root row + `CaffeineDurationScreenController`), `Scripts/`, `Calculator/`, `DarkMode/` (System Events appearance toggle, lazy Automation), `CoreCommands/`.
  - `Settings/` — Out-of-process `--role=settings` (`SettingsIPC`, `SettingsProcessController`, `SettingsRoleRunner`, `SettingsWindowController`, `SettingsView`, `SettingsComponents`) so closing Settings exits the helper and returns its memory to macOS.
- `Tests/JumpAppTests/` — synthetic SQLite, Apple event construction, and reply lifecycle tests. Never send real messages in QA.
- `Tests/JumpCoreTests/` — Swift Testing suite (`swift test`).
- `Resources/` — `Info.plist.release` (`com.ksn.jump`) and `Info.plist.dev` (`com.ksn.jump.dev`).
- `Scripts/gen-icon.swift` — Generates the app icon (`.iconset` + Icon Composer `.icon` bundle) into `build/` during app packaging.
- `Scripts/signing-common.sh` — Shared code-signing constants and Keychain identity lookup.
- `Scripts/setup-cert.sh` — One-time helper to create and trust a local self-signed `Jump Local Dev` code-signing certificate in the login Keychain.
- `Scripts/build-app.sh` — Builds, bundles, code-signs, and optionally installs (`--install`) `build/Jump.app` (release) or `build/Jump Dev.app` (debug) using an installed `Apple Development` cert (with `Jump Local Dev` self-signed fallback, then ad-hoc).

---

## Non-Negotiable Engineering Invariants

1. **Hard budgets:**
   - Steady-state idle physical footprint (`footprint -p <pid>`): **`< 40 MB`** (including after opening & closing Settings).
   - Zero compiler warnings in both Debug and Release under Swift 6 (`-strict-concurrency=complete`).
   - Zero third-party packages; Apple SDK frameworks only.
   - Zero Accessibility, Full Disk Access, Screen Recording, Camera, or Microphone permissions in the core app (future opt-in modules gate permissions lazily behind `requiredPermissions`).
2. **Pure / Effect split:**
   - `Sources/JumpCore/` may import **only** `Foundation` and `CryptoKit` (never `AppKit`, `SwiftUI`, or `SwiftData`). Inject clocks, paths, and snapshots so every algorithm is unit-tested via `swift test`.
   - `Tests/JumpCoreTests/` must never import `JumpApp` or `@Model` types.
3. **Compiled-in modularity (`JumpModule`):**
   - Every feature conforms to `JumpModule` (`Sources/JumpApp/Modules/Protocol/JumpModule.swift`).
   - Modules must **not** import each other; only `AppCore` wires concrete types.
   - Disabled modules start zero watchers, timers, or status items.
   - Actions dispatch by value ID (`perform(actionID:itemID:context:)`) — never capture `@MainActor` closures inside `PaletteItem`.
   - Keep root search clean: **one row per plugin** (use `Tab` / `⌘K` + a dedicated `PaletteScreenController` for configuration instead of spamming preset rows).
4. **Zero-stutter Liquid Glass palette:**
   - `PalettePanel` is a **stationary transparent canvas** (`isOpaque = false`, `backgroundColor = .clear`, `hasShadow = false`). **Never** call `NSWindow.setFrame` or `invalidateShadow()` while typing, browsing, opening `⌘K`, or switching sub-screens.
   - All Liquid Glass bubbles (`GlassEffectContainer` + `.glassEffect`) animate purely inside SwiftUI on the GPU, respecting Reduce Motion. This covers the Liquid Mix bead that hugs the query, the result pills that drip out after a pause, the inline `⌘K` chips, and the capsule-to-card sub-screens.
   - `LiquidLayout` is the only source of the glass geometry. Drawing and pointer hit-testing both read from it, so never hard-code bubble rects elsewhere.
   - In the Liquid theme, `.glassEffect` shapes live in the `GlassEffectContainer` layer; all text, icons, and `Canvas` rows render in a sibling content layer above it (never `.background { glass }` on content inside the container, never glass wrapping text).
   - Never decode full-size icons or images synchronously on `@MainActor`; prewarm app icons off-main inside tight `autoreleasepool`s and purge transient thumbnails on hide.
5. **Memory hygiene:**
   - `LSEnvironment.MallocSpaceEfficient = "1"` stays in both `Info.plist.release` and `Info.plist.dev`.
   - Settings runs out-of-process as `Jump --role=settings` (typed stdin/stdout JSON-line IPC via `SettingsProcessController` / `SettingsRoleRunner`) and exits immediately on `⌘W` so macOS reclaims 100% of Settings' SwiftUI pages. Do **not** move Settings back in-process.
   - Call `ProcessDiagnostics.reclaimIdleMemory()` after tearing down heavy transient state.
6. **Security & process safety:**
   - Clipboard payloads and `>16 KB` text/image blobs are always encrypted at rest via HKDF-derived `AES-GCM` + versioned AAD + keyed `HMAC-SHA256` dedup (`contentMAC` — never store plaintext SHA-256). Keychain fails closed; never silently overwrite an existing store.
   - Skip concealed/password-manager pasteboard types and Finder file/folder icons (ingest single copied image files from disk bytes only).
   - Scripts execute via `posix_spawn` + `POSIX_SPAWN_SETPGROUP`, sanitized env whitelist, `/dev/null` stdin, concurrent GCD pipe draining (never blocking Swift's cooperative pool), reap-safe `SIGTERM`→`SIGKILL`, and symlink-jail re-check right before spawn.

---

## Build, Install, and Verification Commands

```sh
# 1. Unit tests (JumpCore — must pass 100%, 0 warnings)
swift test

# 2. Optional one-time local signing cert (avoids Keychain re-prompts if no Apple Development cert is installed)
./Scripts/setup-cert.sh

# 3. Build, sign, install to /Applications/Jump.app, and launch on ⌘Space
./Scripts/build-app.sh release --install

# 4. Verify live physical footprint (< 40 MB steady state)
footprint -p "$(pgrep -f '/Applications/Jump.app/Contents/MacOS/Jump' | head -1)" | head -15
```

**Debug QA harnesses (build with `swift build` first):**
- `.build/debug/Jump --render-ux-qa /tmp/jump-ux-qa` — renders offscreen palette + Settings PNGs (note: real `GlassEffectContainer` backdrop is approximated offscreen; follow up with live desktop verification).
- `--qa-live-palette` — exercises show, typing, `↓` browse-all, `⌘K`, and `Esc`, printing per-step timings and asserting 0 window moves/resizes. Run it from the **signed dev bundle** (`./Scripts/build-app.sh debug`, then `"build/Jump Dev.app/Contents/MacOS/Jump" --qa-live-palette`): an unsigned debug binary may trigger a Keychain prompt for the Clipboard key.

---

## Doc Hygiene
- Keep this file's Project Structure section up to date when adding modules or top-level files.
- Keep [SPEC.md](SPEC.md) aligned whenever architecture or module contracts change.
## Windows

- `Windows/App` contains the .NET 10 WPF launcher, input handling, out-of-process Shell catalog and Windows modules. Read the footprint rules in [Windows setup](Windows/README.md) before changing rendering, indexing or hooks.
- `Windows/Core` contains portable matching, ranking and calculator code. Run `Windows/Tests` for shared fixtures and `Windows/NativeTests` for WPF checks with synthetic data. See [Windows setup](Windows/README.md).
