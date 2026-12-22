# Jump — Technical Specification (v1, Final)

**Status:** Locked v1 Architecture  
**Target Environment:** macOS 26+ (Apple Silicon / macOS, Swift 6.2+)  
**App Name:** `Jump` (`com.ksn.jump` release / `com.ksn.jump.dev` debug)

---

## 1. Goals, Non-Goals, and Budgets

### Goals
- Fast, modular, native macOS launcher with minimal memory overhead.
- **v1 feature set:** Fuzzy App Launch (with `⌘K` app actions), Encrypted 30-Day Clipboard History (text + images, copy-only), Caffeine (`-di`-equivalent presets + active-only menu bar icon), Local Scripts (watched folder with args + output), and Basic Inline Math.
- **Modular core:** New capabilities plug in as compiled-in Swift modules conforming to a single protocol (supporting both sync fast-path and async streaming search) without modifying the palette shell.

### Non-Goals (v1)
- No Accessibility, Full Disk Access, Screen Recording, Camera, or Microphone permissions in v1.
- No auto-paste (clipboard `Return` copies to pasteboard only).
- No third-party plugin runtime, extension store, cloud sync, Raycast import, snippets, quicklinks, notes, or Windows support.
- No network requests in v1.
- No always-on launcher menu bar icon (only Caffeine shows a status item, and only while active).
- No CJK IME special-casing beyond standard AppKit `NSTextField` behavior.
- Deferred to post-v1 modules: File Search (`NSMetadataQuery`), System Commands, Camera Mirror, Dictation, LLM/AI (OpenRouter first, OpenAI OAuth later, optional local ANE).

### Hard Budgets & Memory Ledger
| Metric | Target | Measurement Condition |
| --- | --- | --- |
| Idle physical footprint (`footprint`) | `< 40 MB` | Login-item idle, palette hidden, clipboard search index **not yet loaded** (cold) and after 72h soak |
| Warm hotkey → search field first responder | `< 30 ms` | Measured via `os_signpost` |
| Cold launch → hotkey registered | `< 300 ms` | Login item startup |
| Third-party dependencies | `0` | Apple SDK frameworks only |

**Expected Memory Ledger (macOS 26+):**
- AppKit + SwiftUI panel shell + SwiftData container baseline: ~18–24 MB
- App index metadata + bounded 64×64 `CGImage` icon cache (`totalCostLimit = 8 MB`): ~4–8 MB
- Lazy clipboard preview index (loaded on first Clipboard open, ≤ 512 chars × ~2,000 items): ~2–4 MB
- **Out-of-process Settings:** macOS retains freed dirty small malloc pages in long-lived processes. Settings runs in a separate helper instance (`--role=settings`) that exits on close so the OS reclaims its pages.

---

## 2. Project Layout, Build, and Local Signing

No `xcodegen` or external build tools are installed. The repo uses **Swift Package Manager** (`Package.swift`) plus two shell scripts:

```
macos-app-launcher/
├── Package.swift
├── Sources/
│   ├── JumpCore/               # Pure Foundation + CryptoKit (zero AppKit/SwiftUI/SwiftData)
│   │   ├── Matching/           # FuzzyMatcher, FrecencyScorer, PaletteAggregator
│   │   ├── Math/               # MathTokenizer, MathParser, MathEvaluator
│   │   ├── Scripts/            # ScriptHeaderParser, ScriptDefinition
│   │   ├── Security/           # ClipboardCipher (AES-GCM + AAD), KeyDerivation (HKDF), ContentMAC (HMAC)
│   │   └── Models/             # Pure DTOs, ModuleRoute, RetentionPolicy, SearchToken
│   └── JumpApp/                # Executable target (AppKit + SwiftUI + SwiftData)
│       ├── App/                # JumpMain, AppDelegate, AppCore, HotKeyCenter, HiddenMainMenu
│       ├── Palette/            # PalettePanel, PaletteWindowController, PaletteState, ActionPanel, HUD
│       ├── Storage/            # JumpDatabase (@ModelActor), KeychainKeyStore, BlobStore
│       ├── Modules/
│       │   ├── Protocol/       # JumpModule, PaletteItem, PaletteAction, PaletteScreen, ModuleRegistry
│       │   ├── Applications/   # AppScanner (FSEvents), IconCache, ApplicationsModule
│       │   ├── Messages/       # Conversation picker, reply screen, read-only history and Apple events
│       │   ├── Clipboard/      # PasteboardMonitor, ClipboardModule, ClipboardScreen
│       │   ├── Caffeine/       # PowerAssertionManager, CaffeineModule, StatusItem
│       │   ├── Scripts/        # ScriptFolderWatcher, ScriptRunner, ScriptsModule, ArgsView, OutputView
│       │   ├── Calculator/     # CalculatorModule
│       │   └── CoreCommands/   # Settings, Quit, Restart, Reload Scripts/Apps
│       └── Settings/           # Lazy NSWindow + SwiftUI SettingsView
├── Tests/
│   └── JumpCoreTests/          # Pure unit & property tests (`swift test`, never imports JumpApp)
├── Resources/
│   ├── Info.plist.release
│   └── Info.plist.dev
└── Scripts/
    ├── setup-cert.sh           # One-time local self-signed Code Signing cert ("Jump Local Dev")
    └── build-app.sh            # Builds SwiftPM binary, assembles Jump.app, signs with Designated Requirement
```

### SwiftPM + SwiftData Bundle Rules
- SwiftData requires a valid `Bundle.main` (`CFBundleIdentifier` and `CFBundleName`) at runtime.
- `Package.swift` embeds `Info.plist.dev` into debug binaries via linker flags (`-Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker Resources/Info.plist.dev`) so direct Xcode/SwiftPM launches never crash with *"Unable to determine Bundle Name"*.
- Production runs always execute the assembled `.app` bundle from `Scripts/build-app.sh`. `AppDelegate` asserts `Bundle.main.bundleIdentifier != nil` at startup and fails fast with a clear log if misconfigured.
- `JumpCoreTests` depends **only** on `JumpCore` (zero `@Model` types in test targets; persistence is tested behind repository protocols).

### Local Code Signing & Keychain (No Paid Apple Developer Account)
- **Primary identity:** Sign with an installed **`Apple Development`** certificate if available in Keychain (detected dynamically in `Scripts/build-app.sh` via `security find-identity -v -p codesigning`), giving Team ID stability across rebuilds.
- **Fallback:** `Scripts/setup-cert.sh` creates a local self-signed Code Signing certificate (`Jump Local Dev`) if no `Apple Development` cert is installed (with ad-hoc fallback if neither exists).
- **Keychain backend:** Use the standard file-based Login Keychain (`kSecUseDataProtectionKeychain: false`) consistently across add/copy/delete (Data Protection Keychain requires a provisioned App ID). If a rebuild ever triggers a Keychain prompt, `"Always Allow"` restores access; fail-closed recovery UX remains active either way.
- **Channel isolation:** Debug builds (`com.ksn.jump.dev`, `Jump Dev.app`) use `~/Library/Application Support/Jump-Dev/` and Keychain service `com.ksn.jump.dev.clipboard-key`, never touching production data or the Login Item.
- **Login Item (`SMAppService.mainApp`):** Only registered from the release bundle (`/Applications/Jump.app`). Settings inspects `SMAppService.mainApp.status` (`.enabled`, `.requiresApproval`, `.notRegistered`) and provides a button to open *System Settings → General → Login Items & Extensions* when `.requiresApproval`.

---

## 3. Core Architecture & Concurrency

- **Swift 6 strict concurrency** enabled across all targets (`-strict-concurrency=complete`).
- **Single Composition Root (`AppCore`):** `@MainActor` singleton initialized in `AppDelegate.applicationDidFinishLaunching`. Owns `HotKeyCenter`, `PaletteWindowController`, `PaletteState`, `JumpDatabase`, `ModuleRegistry`, and `SettingsWindowController`.
- **Forbidden Dependency Edges:**
  - `JumpCore` may import only `Foundation` and `CryptoKit`.
  - Modules under `JumpApp/Modules/<Name>/` may **not** import each other; they depend only on `JumpCore`, `Modules/Protocol`, and injected narrow service protocols.
  - Only `AppCore` instantiates concrete modules and wires dependencies.
  - Only `JumpDatabase` (`@ModelActor`) touches SwiftData `ModelContext`; `@MainActor` code never opens a `ModelContext`.
- **Single Reset Funnel (`PaletteState.resetOnHide()`):** Every dismiss path (`Esc`, `⌘Space` toggle, `windowDidResignKey`, action `.dismiss`) calls `PaletteState.resetOnHide()`, which:
  1. Pops navigation stack back to Root Search.
  2. Closes the `⌘K` Action Panel and clears action filter text.
  3. Clears root search query and resets selection index to `0`.
  4. Cancels any active `SearchToken` async streams.
  5. Purges transient decrypted full-text / image previews and script output buffers.

---

## 4. Windowing, Hotkey, and Keyboard Navigation

### Global Hotkey (`HotKeyCenter`)
- Registers **only `⌘Space`** (`kVK_Space` = `49`, `cmdKey`) synchronously in `applicationDidFinishLaunching` via Carbon `InstallEventHandler(GetApplicationEventTarget(), ...)` and `RegisterEventHotKey(...)`. Both `OSStatus` codes are logged and exposed in Settings.
- **Spotlight conflict reality:** On macOS, `RegisterEventHotKey` for `⌘Space` often **succeeds** while Spotlight still opens (dual delivery). Jump therefore:
  1. Checks `~/Library/Preferences/com.apple.symbolichotkeys.plist` (key `64`, read-only) on startup and in Settings to detect whether Spotlight's `⌘Space` shortcut is still enabled: **if key `64` is absent**, assume macOS's default `⌘Space` binding is enabled; if present, treat as conflicting whenever `enabled == true` and parameters match `(32, 49, 1048576)`.
  2. If conflicting (or if registration fails), shows a one-time onboarding notice / Settings warning with exact steps to disable Spotlight's `⌘Space` in *System Settings → Keyboard → Keyboard Shortcuts → Spotlight*, plus a `"Test Hotkey"` button in Settings.
- **Toggle semantics:** Pressing `⌘Space` while the palette is hidden shows it; pressing `⌘Space` while the palette is visible dismisses it (plain `Space` types into the search field; `⌘Space` is never forwarded to the text field). Pressing `⌘Space` while Settings is key brings up the palette cleanly.

### Hidden Main Menu (`HiddenMainMenu`)
- Because `LSUIElement = true`, Jump has no visible menu bar, which breaks standard AppKit responder-chain shortcuts (`⌘C`, `⌘V`, `⌘X`, `⌘A`, `⌘Z`, `⇧⌘Z`, `⌘,`) inside text fields.
- At launch, `AppDelegate` installs a minimal hidden `NSApp.mainMenu` containing standard **App** (`⌘,` Settings, `⌘Q` disabled while palette is key so user doesn't accidentally kill the daemon) and **Edit** (`Cut`, `Copy`, `Paste`, `Select All`, `Undo`, `Redo`) items routed through First Responder.

### Palette Window (`PalettePanel` & `PaletteWindowController`)
- `NSPanel` subclass with:
  - `styleMask`: `[.borderless, .nonactivatingPanel]`
  - `level`: `.floating`
  - `collectionBehavior`: `[.canJoinAllSpaces, .fullScreenAuxiliary, .transient]`
  - `isFloatingPanel = true`, `hidesOnDeactivate = false`, `becomesKeyOnlyIfNeeded = false`
  - `canBecomeKey = true`, `canBecomeMain = false`
- **AppKit-Owned Sizing (Zero Drift / Zero Constraint Loops):**
  - `NSHostingView.sizingOptions = []` — SwiftUI never drives `NSWindow` frame dimensions.
  - `PaletteWindowController` exclusively computes frames: fixed width `680 pt`, explicit target height based on state (compact `56 pt` bar vs expanded `420 pt` list / sub-screen), **top-edge anchored** (`frame.origin.y = topAnchor - height`) so height transitions expand strictly downward without vertical drift.
  - **Multi-monitor placement precedence:** Screen containing `NSEvent.mouseLocation` at hotkey time → fallback `NSScreen.main` → fallback `NSScreen.screens.first`. Horizontally centered, top edge at `14%` (Liquid Glass, Liquid Mix — see `docs/roadmap/08-liquid-mix-palette.md`) or `22%` (Minimal) below the screen's `visibleFrame.maxY` (automatically clears menu bar / notch).
- **Ordered Focus Sequence (`show()`):**
  1. Compute and apply frame on target screen.
  2. `orderFrontRegardless()` then `makeKey()`.
  3. Call `contentView?.layoutSubtreeIfNeeded()`.
  4. Focus the search `NSTextField` (via an `NSViewRepresentable` `SearchField` wrapping `NSTextField` rather than relying on SwiftUI `@FocusState` timing!) synchronously via `panel.makeFirstResponder(searchTextField)`. Using a real AppKit `NSTextField` eliminates SwiftUI focus races and guarantees the very first keystroke after `⌘Space` lands immediately.
- **Guarded `windowDidResignKey` Dismiss:**
  - Dismiss on `windowDidResignKey` **only** when `!isTransitioningToSettings && !isPresentingModal && !isInShowTransition` (`isInShowTransition` is set `true` at entry to `show()` and cleared to `false` on the next main-runloop turn after `makeFirstResponder` completes, preventing mid-show bounce dismissals).
  - Opening Settings (`⌘,`) sets `isTransitioningToSettings = true`, dismisses the palette cleanly, creates the titled `NSWindow`, and calls `NSApp.activate(ignoringOtherApps: true)`. Closing Settings tears down the window and its controller.
- **Liquid Mix glass surface (`.liquidGlass` theme):**
  - `LiquidLayout` is the single geometry source for drawing and `panelContainsPointer` hit-testing.
  - `LiquidSurfaceModel` sub-models sync from `PaletteState.performBatch` so selection and typing invalidate only affected pill slots.
  - `GlassEffectContainer` holds **glass shapes only** (capsule, sub-screen card, per-pill glass in background layers). Text, `NSTextField`, chips, `Canvas` pill interiors, and sub-screen bodies sit in a **sibling content layer above** the container — never `.glassEffect` wrapping live text inside the container (avoids vibrancy glyph caches).
  - After `hide()`, `PaletteWindowController` tears down the SwiftUI hosting view following a **4 s** idle grace period so GPU/AttributeGraph state returns to the OS.

### Uniform Keyboard Routing
A single local event monitor (`NSEvent.addLocalMonitorForEvents(matching: .keyDown)`) active **only while `PalettePanel` is `keyWindow`** routes navigation deterministically across Root Search and all sub-screens:
- `↓` / `↑` (and `⌃N` / `⌃P`): move selection (clamped at ends).
- `Return`: execute primary action of selected row (or highlighted inline math result).
- `⌘K`: toggle the **Action Panel** overlay for the selected row.
  - While Action Panel is open: swallow all non-panel key equivalents; literal character typing filters actions; `↑`/`↓` moves selection; `Return` executes; `Esc` or `⌘K` closes Action Panel and returns focus to the underlying screen's search field.
- `Esc` stack:
  1. Action Panel open → close Action Panel.
  2. Sub-screen open (Clipboard, Script Args, Script Output) → pop to Root Search (cancelling any streaming view).
  3. Root Search: if query is non-empty → clear query and reset selection to `0` (Raycast style); if query is empty → dismiss panel.
- `⌘,`: open Settings window.
- `⌘.`: cancel active running script (when on `ScriptOutputScreen`).

---

## 5. Modular Architecture (`JumpModule` Protocol)

All features—including Applications—conform to `JumpModule`:

```swift
enum PermissionKind: String, Sendable {
    case pasteboard, fullDiskAccess, automation, contacts, camera, microphone, accessibility
}

struct SearchToken: Hashable, Sendable {
    let generation: UInt64
}

struct ModuleRoute: Hashable, Sendable {
    let moduleID: String
    let screenID: String
    let payload: Data?
}

enum ItemIcon: Hashable, Sendable {
    case sfSymbol(String)
    case appBundlePath(String)        // decoded lazily to 64x64 CGImage on @MainActor per visible row
    case clipboardThumbnail(UUID)     // decrypted/decoded lazily on @MainActor per visible row
}

enum ActionRole: Sendable { case normal, destructive }
enum ToastStyle: Sendable { case info, success, error }

enum PasteboardPayload: Sendable {
    case text(String)
    case png(Data)
}

enum ActionOutcome: Sendable {
    case none
    case dismiss
    case push(ModuleRoute)
    case pop
    case toast(String, ToastStyle, dismiss: Bool)
    case requireConfirmation(title: String, message: String, confirmActionID: String)
}

@MainActor
protocol PaletteContext: AnyObject {
    var isPresentingModal: Bool { get set }
    func screenHeightChanged()
    func dismiss()
    func push(_ route: ModuleRoute)
    func pop()
    func showToast(_ message: String, style: ToastStyle)
    func copyToPasteboard(_ content: PasteboardPayload, markInternal: Bool)
}

/// Uniform contract for every pushed sub-screen (Clipboard, ScriptArgs, ScriptOutput, future screens).
/// When the navigation stack is non-empty, PaletteWindowController's local keyDown monitor delegates
/// navigation and key equivalents to the top active PaletteScreen before falling back to Esc->pop.
@MainActor
protocol PaletteScreenController: AnyObject {
    var route: ModuleRoute { get }
    var searchPlaceholder: String? { get }        // nil hides the shared search bar (e.g. ScriptArgs)
    var searchQuery: String { get set }
    var rows: [PaletteItem] { get }               // empty for non-list screens (ScriptArgs/Output)
    var selectedIndex: Int { get set }

    func actionsForSelectedRow() -> [PaletteActionDescriptor]
    func performSelectedPrimary(context: any PaletteContext) async -> ActionOutcome
    func performAction(_ actionID: String, context: any PaletteContext) async -> ActionOutcome
    /// Handles screen-specific chords (Tab on ScriptArgs, ⌘C/⌘R/⌘. on ScriptOutput). Returns true if consumed.
    func handleKeyEquivalent(_ event: NSEvent, context: any PaletteContext) -> Bool
    func makeBodyView() -> AnyView
}

@MainActor
protocol JumpModule: AnyObject {
    var id: String { get }
    var displayName: String { get }
    var isEnabled: Bool { get set }
    var requiredPermissions: [PermissionKind] { get }

    func start() async
    func stop() async

    /// Synchronous fast path (< 5 ms). Never performs disk/network I/O.
    func rootItems(for query: String) -> [PaletteItem]

    /// Optional async stream for future I/O modules (File Search, LLM, iMessage).
    func asyncRootUpdates(for query: String, token: SearchToken) -> AsyncStream<[PaletteItem]>?

    /// Optional instant top banner (e.g. Inline Math).
    func inlineResult(for query: String) -> InlineResult?

    /// Action dispatch by value ID (no closures captured in PaletteItem -> zero retain cycles).
    func perform(actionID: String, itemID: String, context: any PaletteContext) async -> ActionOutcome

    /// Optional pushed sub-screen controller.
    func makeScreenController(route: ModuleRoute, context: any PaletteContext) -> (any PaletteScreenController)?

    /// Optional module-specific Settings section.
    func makeSettingsView() -> AnyView?
}

/// Default implementations provided in `extension JumpModule`:
/// `requiredPermissions` -> `[]`, `asyncRootUpdates` -> `nil`, `inlineResult` -> `nil`,
/// `makeScreenController` -> `nil`, `makeSettingsView` -> `nil`.
```

### Core Data Types (Value Types, `Sendable`)
- **`PaletteItem`:** `id: String` (`"<moduleID>:<localID>"`), `moduleID: String`, `title: String`, `subtitle: String?`, `keywords: [String]`, `icon: ItemIcon`, `badge: String?`, `matchScore: Int` (normalized `0...1000`), `frecencyKey: String`, `primaryActionID: String`, `actions: [PaletteActionDescriptor]`. (Never carries `NSImage`/`CGImage` directly so items cross actor boundaries cleanly under Swift 6.)
- **`PaletteActionDescriptor`:** `id: String`, `title: String`, `icon: String?`, `shortcutHint: String?`, `role: ActionRole`, `requiresConfirmation: Bool`.
- **`InlineResult`:** `id: String`, `moduleID: String`, `expression: String`, `formattedValue: String`, `rawValue: String`, `primaryActionID: String`, `actions: [PaletteActionDescriptor]`.
- **`FrecencySnapshot`:** `struct FrecencySnapshot: Sendable { let boostsByKey: [String: Int]; let topKeys: [String] }` — loaded asynchronously from `JumpDatabase` (`@ModelActor`) into `PaletteState` on launch and updated in memory on every launch event, then passed purely into `JumpCore.PaletteAggregator` so `JumpCore` never touches SwiftData.

### Shell Action Dispatch (`PaletteState`)
After calling `perform(...)`, `PaletteState` interprets `ActionOutcome` in one place:
- `.none`: no navigation change.
- `.dismiss`: calls `PaletteWindowController.hide()` (which runs `resetOnHide()`).
- `.push(route)`: resolves `makeScreenController(route:)` on the target module and pushes it onto the navigation stack.
- `.pop`: pops top screen back to root.
- `.toast(msg, style, dismiss)`: shows HUD pill and optionally dismisses palette.
- `.requireConfirmation(title, msg, confirmActionID)`: presents inline confirmation overlay (keyboard-driven: `Return` confirms and re-dispatches `confirmActionID`, `Esc` cancels).

### Global Merge & Ranking (`JumpCore.PaletteAggregator`)
Pure function `PaletteAggregator.merge(query:items:frecency:pinnedIDs:limit:) -> [PaletteItem]`:
- **Empty Query (`""`):**
  1. Top 8 frecency-ranked applications (ordered by `frecency.topKeys`, deduped by `id`).
  2. Pinned module entry rows in fixed order: `Clipboard History`, `Caffeine` (showing live active badge if awake), and top 3 recently run scripts.
  3. Default selection: index `0`.
- **Typed Query:**
  1. Collect sync `rootItems(for:)` across all enabled modules (plus versioned `asyncRootUpdates` when present, ignoring stale `SearchToken.generation`).
  2. Deduplicate by `PaletteItem.id`.
  3. Score uniformly: `totalScore = item.matchScore + min(frecency.boostsByKey[item.frecencyKey] ?? 0, 200)` (exact prefix matches still beat unrelated frequently-launched apps).
  4. Sort descending by `totalScore`, tie-break by module priority (`apps > scripts > caffeine > clipboard > core`) then alphabetical title. Cap rendered list to top `40` rows.
  5. Inline Math card (`inlineResult`): when present, always takes top selection (index `-1` / highlighted banner) so `Return` immediately copies the answer; pressing `↓` moves focus into list row `0` (apps/commands).

---

## 6. v1 Modules Specification

### 6.1 Applications Module (`apps`)
- **Scan Scopes:**
  - `/Applications`
  - `/System/Applications`
  - `/System/Applications/Utilities`
  - `~/Applications`
  - `/System/Volumes/Preboot/Cryptexes/App/System/Applications` (checked for existence before scanning; covers macOS 26/27 Safari & Cryptex system apps)
  - `/System/Library/CoreServices/Finder.app`
  - Plus **1 level** of immediate non-`.app` subdirectories under `/Applications` and `~/Applications` (catches vendor folders like `/Applications/Utilities`). **Invariant:** Never descend inside an `.app` bundle (excludes Electron Helper apps).
- **Canonicalization & Deduplication:**
  - Resolve symlinks via `URL.resolvingSymlinksInPath()` for inspection while preserving user-facing path where appropriate.
  - Deduplicate by `CFBundleIdentifier` (fallback to resolved path if bundle ID missing). Tie-breaker when multiple copies share a bundle ID: prefer user/non-`/System` path → highest `CFBundleShortVersionString` (numeric compare) → shallowest path. Stable `PaletteItem.id = "apps:\(bundleID)"`.
  - **Searchable names:** Index localized display name (`FileManager.displayName`), English `CFBundleName`/`CFBundleDisplayName`, filesystem stem, and bundle ID components as keywords.
- **Live Watching (`FSEventStream`):**
  - Single lightweight `FSEventStream` watching existing roots among `/Applications`, `/System/Applications`, and `~/Applications` (`latency = 1.0 s`, `kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagIgnoreSelf`), triggering an off-main rescan whenever `.app` entries change. If `~/Applications` does not exist at startup, watch `~` (or re-check on palette/Reload Applications) and refresh the stream once `~/Applications` appears.
- **Icons:** Decode at `64×64 px` into explicit `CGImage` stored in a bounded `NSCache` (`totalCostLimit = 8 MB`), loaded lazily per visible row.
- **Running State & Actions:**
  - Track running bundle IDs via `NSWorkspace.didLaunchApplicationNotification` / `didTerminateApplicationNotification`.
  - **Primary (`Return`):** `NSWorkspace.shared.openApplication(at:configuration:)` + bump frecency.
  - **`⌘K` Actions:**
    1. `Open` (`Return`)
    2. `Quit` (when running): calls `terminate()`. If `terminate()` returns `false` (e.g. unsaved document dialog), show toast `"<App> needs your attention to quit"`.
    3. `Force Quit` (when running): calls `forceTerminate()`, destructive role, requires inline confirmation before executing.
    4. `Restart` (when running): calls `terminate()`. If `terminate()` returns `false`, abort with toast `"<App> refused Quit — save or dismiss dialog"`. Otherwise observe `didTerminateApplicationNotification` up to `5.0 s`; **only** reopen after confirmed termination (never spawn a duplicate instance on timeout; toast `"Timed out waiting for <App> to quit"`).
    5. `Reveal in Finder`: `NSWorkspace.shared.activateFileViewerSelecting([url])`.
    6. `Copy Path`: copies POSIX path with internal marker (`markInternal: true`) so it skips clipboard history.

### 6.2 Clipboard History Module (`clipboard`)
- **Access:** Root item `"Clipboard History"` (keywords: `clip`, `paste`, `history`). Pushing opens two-pane `ClipboardScreen` (searchable list on left, read-only text/image preview + metadata on right). Search field remains focused at all times; typing filters text previews and metadata (`"image"`, `sourceApp`, dimensions); empty filter shows an empty state where `Return` is a no-op and `Esc` pops to root.
- **Capture (`PasteboardMonitor`):**
  - Lightweight timer polling `NSPasteboard.general.changeCount` every `500 ms` (`tolerance = 100 ms`).
  - **macOS Pasteboard Privacy (`accessBehavior`):** Before reading content, check `NSPasteboard.general.accessBehavior` (`.alwaysAllow`, `.alwaysDeny`, `.ask`, `.default`). Use non-notifying type/pattern checks (`canReadItemWithDataConformingToTypes` / `detectPatterns(for:)`) where available before pulling full bytes. If `.alwaysDeny` or if programmatic reads fail under `.ask`/`.default`, pause polling cleanly and show a Settings / Clipboard banner guiding the user to *System Settings → Privacy & Security → Paste from Other Apps* (noting Jump may appear there only after the first pasteboard prompt).
  - **Atomic Snapshot:** Run capture on a serial queue; read `changeCount` before and after extracting pasteboard data. If `changeCount` changed mid-read, discard and retry once to prevent torn captures.
  - **Hard Skip Rules:**
    1. Internal write marker: `com.ksn.jump.internal` containing a **per-install random UUID token** (stored in `UserDefaults` / Keychain). When detected, skip new capture (recency was already updated by Jump).
    2. Password managers / transient data: skip if `pasteboard.types` contains any of `org.nspasteboard.ConcealedType`, `org.nspasteboard.TransientType`, `org.nspasteboard.AutoGeneratedType`, `com.agilebits.onepassword`, `de.petermaurer.TransientPasteboardType`, or any UTI prefixed with `com.bitwarden.` / `org.keepassxc.`.
    3. **Finder File-Copy Rule:** If `pasteboard.types` contains `public.file-url` or `NSFilenamesPboardType`:
       - **Never** ingest the Finder `.tiff`/`.png` pasteboard representation (that is just a file/folder icon).
       - If **exactly one** file URL is present and its `UTType` conforms to `.image` (e.g. PNG, JPEG, HEIC, WebP, GIF, TIFF) and file size `<= 25 MB`, read the actual image file bytes from disk, convert to PNG, and store it as an image entry.
       - For all other file copies (folders, non-image files, or multiple files), **skip completely**.
  - **Supported Content:**
    - **Text:** `.string` (skip empty/whitespace-only; cap at `1 MB`). Normalized in `ContentHasher` (Unicode NFC, `\r\n`/`\r` → `\n`, no trimming).
    - **Image:** `.png` or `.tiff` (only when no file URL types present; cap raw input at `25 MB`). Convert to compressed PNG off-main, generate `160 px` thumbnail via `CGImageSourceCreateThumbnailAtIndex` in a bounded serial queue (concurrency = 1 to cap peak RAM).
    - **`sourceBundleID`:** Sampled from `NSWorkspace.shared.frontmostApplication?.bundleIdentifier` as a best-effort UI hint only.
- **Cryptography (`JumpCore.ClipboardCipher` + `KeyDerivation` + `ContentMAC`):**
  - Master key: 256-bit `SymmetricKey` in Login Keychain (`com.ksn.jump.clipboard-key`, `kSecUseDataProtectionKeychain: false`).
  - Derive two purpose-bound keys via `HKDF<SHA256>`:
    - `payloadKey` (`info: "jump-clipboard-aesgcm-v1"`)
    - `dedupKey` (`info: "jump-clipboard-hmac-v1"`)
  - **Keyed Deduplication (`contentMAC`):** `HMAC<SHA256>(key: dedupKey, data: normalizedBytes)` stored as base64. Never store plaintext SHA-256 of clipboard text (prevents offline brute-forcing of short OTPs/PINs).
  - **Authenticated Encryption with AAD:** Every `AES.GCM.seal` uses a fresh random 96-bit nonce (CryptoKit default, never reused) AND passes versioned AAD `"v1|\(recordID.uuidString)|\(kind)|\(field)"` (`"preview"`, `"payload"`, `"blob"`, `"thumb"`). Opening verifies AAD; mismatches reject the row/blob.
  - **Failure & Recovery UX (Fail Closed):**
    - Before login unlock (`errSecInteractionNotAllowed`): pause capture transiently and retry on wake/palette open.
    - Keychain ACL denial (`errSecAuthFailed`): pause capture, show `"Keychain access required"` banner with `"Retry Access"` button.
    - Missing key (`errSecItemNotFound`) while `Jump.store` already contains rows: **never** silently overwrite key; present explicit destructive `"Reset Clipboard History & Create New Key"` confirmation.
- **SwiftData Persistence (`JumpDatabase` `@ModelActor`):**
  - `@Model final class ClipboardRecord`: `id: UUID`, `kind: String`, `contentMAC: String`, `createdAt: Date`, `lastUsedAt: Date`, `sourceBundleID: String?`, `byteSize: Int`, `imageWidth: Int?`, `imageHeight: Int?`, `encryptedPreview: Data`, `encryptedPayload: Data?`, `blobFilename: String?`.
  - **No `@Attribute(.unique)` race crash:** Single serialized `ingestCapture(_ dto:)` method on `JumpDatabase` fetches by `contentMAC` and updates `lastUsedAt` or inserts inside one transaction.
  - **External encrypted blobs:** All images AND text payloads `> 16 KB` are written atomically (`0600`) to `~/Library/Application Support/Jump/blobs/<uuid>.enc`; SQLite rows stay compact.
  - **Corrupt DB recovery:** If `ModelContainer` fails to initialize, move `Jump.store*` aside to `Jump.store.corrupt.<timestamp>`, notify user in Settings/HUD, and start clean.
- **Lazy Search Index & Pruning:**
  - Search index (`[ClipboardSummary]`) builds **lazily on first Clipboard open** by fetching only preview metadata (not full payloads) and decrypting `encryptedPreview` (≤ 512 chars). Incrementally updated on new captures. Full payload/image decrypted off-main on demand and released on `resetOnHide()`.
  - **30-day TTL + 500 MB blob cap:** Pruned at startup (async, low priority) and every 24h; deletes expired SwiftData rows and corresponding `.enc` files.
- **Actions (`ClipboardScreen` implements `PaletteScreen`):**
  - `Return`: decrypt off-main → write to `NSPasteboard.general` with internal marker → bump `lastUsedAt` → dismiss palette → show `"Copied"` HUD after `changeCount` advances.
  - `⌘K`: `Copy` (`Return`), `Delete Entry` (`⌃X`), `Clear All History` (destructive, requires confirmation).

### 6.3 Caffeine Module (`caffeine`)
- **Mechanism:** Native IOKit power assertions holding **both**:
  1. `kIOPMAssertionTypePreventUserIdleDisplaySleep` (prevents display sleep — `-d`)
  2. `kIOPMAssertionTypePreventUserIdleSystemSleep` (prevents idle system sleep — `-i`)
  - Exact semantic match for `caffeinate -di`, zero child process, and kernel-guaranteed release if Jump crashes. (Note: macOS lid-closed clamshell behavior still follows OS power policy.)
- **Wall-Clock Expiration:** Store `expiresAt: Date?` (nil = indefinite). Drive all countdown labels from `expiresAt.timeIntervalSince(Date())` recomputed on palette open, menu open, and `NSWorkspace.didWakeNotification`. A `DispatchSourceTimer` fires cleanup at `expiresAt`.
- **Root Command:** Single `Caffeine` row (`caffeine:toggle`, badge `"42m"` or `"Indefinite"` when active). `Return` toggles indefinite ON/OFF with a glass HUD toast. `Tab` or `⌘K → Set Duration…` pushes `CaffeineDurationScreenController` (auto-focused hours entry parsed via `JumpCore.CaffeineDurationParser`, live end-time preview, quick-select pills `0.5h` / `1h` / `2h` / `4h` / `∞`). Next iteration adds local-LLM natural-language duration parsing (`"90 min"`, `"until 5:08pm"`).
- **Active-Only Menu Bar Icon:** `NSStatusItem` (`cup.and.saucer.fill` template) exists **only while caffeinated**. Clicking opens a minimal `NSMenu` (`Status`, `Extend +30m`, `Turn Off`). Immediately removed when deactivated or on `stop()`.

### 6.4 Scripts Module (`scripts`)
- **Watched Folder:** `~/.config/jump/scripts` (created on first run with a commented `README.md` explaining header syntax and non-interactive constraint).
- **Watcher:** `FSEventStream` on the scripts folder (debounced `300 ms`) + mtime check on palette open.
- **Security & Discovery:**
  - **No escaping symlinks:** Reject any symlink whose canonical path does not reside inside `~/.config/jump/scripts`.
  - **Diagnostics for skipped files:** Files missing `+x` or missing a `#!` shebang are **not** silently ignored—they appear in *Settings → Scripts → Skipped Files* with the exact reason (`"Not executable — run chmod +x"` / `"Missing #! shebang"`).
  - **Metadata Headers** (first 30 lines, parsed in `JumpCore.ScriptHeaderParser`):
    - `# @jump.title`, `# @jump.subtitle`, `# @jump.mode` (`silent` | `toast` | `view`, default `toast`), `# @jump.arg1..N` (`Label` or `?Label` for optional), `# @jump.confirm` (`true`|`false`), `# @jump.icon` (SF Symbol).
    - Scripts without `@jump.*` headers default to filename title and `toast` mode.
- **Safe Execution (`actor ScriptRunner`):**
  - Spawned via a dedicated Swift wrapper around `posix_spawn` with `POSIX_SPAWN_SETPGROUP` (since `Foundation.Process` lacks process-group configuration), passing `args` directly — never shell string interpolation. Trailing empty optional args are omitted.
  - **Sanitized Environment:** Replace child environment with a clean whitelist (`HOME`, `USER`, `LOGNAME`, `SHELL`, `LANG`, `TMPDIR`, `TERM=dumb`, `PATH=/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin`)—strips `DYLD_*`, `NODE_OPTIONS`, `BASH_ENV`.
  - Working directory: user's home directory (`~`).
  - `stdin` mapped to `/dev/null` (prevents scripts calling `read` from hanging silently).
  - **Concurrent pipe draining:** Read `stdout` and `stderr` concurrently on separate async tasks into a bounded `256 KB` buffer (prevents full-pipe deadlock). Decode UTF-8 lossily with a `"Binary output"` indicator if invalid UTF-8 bytes appear.
  - **Per-script concurrency lock:** Prevent accidental duplicate concurrent runs of the same script (shows `"Already running"` toast; `⌘K` offers `Stop Running Script`).
  - **Process-group cancellation & cleanup:** On `Esc` / `⌘.` / `30s` timeout, send `SIGTERM` to `-pgid`, followed by `SIGKILL` after 2s, and always `waitpid` to prevent zombies.
- **UX Flows:**
  - **Confirmation (`@jump.confirm true`):** Returns `.requireConfirmation` so the palette shows the inline confirmation overlay before spawning (or after collecting args if `@jump.arg*` are also declared).
  - **Args:** If `@jump.arg*` declared, push `ScriptArgumentsScreen` (`Tab` between fields, `Return` runs, `Esc` pops).
  - **`toast` vs `silent` in-flight feedback:** If a `toast` script runs longer than `400 ms`, display a lightweight non-blocking `"Running <title>…"` HUD pill until exit. `silent` scripts show no in-flight HUD and surface a toast only on non-zero exit.
  - **`view`:** Pushes `ScriptOutputScreen` with live monospace stdout/stderr, exit code badge, `⌘C` copy output, `⌘R` re-run, `⌘.` stop, `Esc` close.
  - **`⌘K` Actions:** `Run`, `Stop` (when running), `Edit in Default Editor`, `Reveal in Finder`, `Copy Path`.

### 6.5 Basic Inline Math Module (`calculator`)
- **Pure Swift Parser (`JumpCore.MathTokenizer` + `MathParser` + `MathEvaluator`):** No `NSExpression`.
- **Zero-False-Positive Grammar:**
  - Rejects ISO/date patterns (`^\d{4}-\d{1,2}-\d{1,2}$`) and any query containing unrecognized identifier tokens (so `1Password`, `2026-12-04`, `macOS 26-1`, `foo-2` never parse as math).
  - Fixed parse syntax: `.` decimal point, `,` thousands separator only (e.g. `1,250 * 4`). Output formatted via locale `NumberFormatter` with clean trailing-zero trimming.
  - Exact **`Decimal`** arithmetic for `+`, `-`, `*`, `/` (so `0.1 + 0.2 == 0.3`), falling back to `Double` only for non-integer `^` and transcendentals (`sqrt`, `sin`, `cos`, `tan`, `log`, `ln`, `abs`, `round`, `floor`, `ceil`, `pi`, `e`).
  - Supports parentheses `()`, unary `+`/`-`, right-associative `^`, modulo `%` (`10 % 3 = 1`), implicit multiplication for `2(3+4)` and `2pi`, and max recursion depth `64`. Guard against division by zero / `NaN` / `Infinity`.
  - Trigger requires at least one operator or function call.
- **Actions:** `Return` copies formatted result, dismisses palette, shows `"Copied <result>"` HUD. `⌘K`: `Copy Formatted`, `Copy Raw Number`.

### 6.6 Core Commands Module (`core`)
- Root rows: `Jump Settings` (`⌘,`), `Reload Applications` (triggers async rescan + toast `"Reloaded N apps"`), `Reload Scripts`, `Quit Jump`, `Restart Jump` (spawns detached `/usr/bin/open -n <BundleURL>` after brief delay or `NSWorkspace.openApplication` with `createsNewApplicationInstance = true`, then calls `NSApp.terminate(nil)`).

---

## 7. Settings & Data Layout

### Settings Window (`⌘,`)
Lazy standard macOS titled `NSWindow` hosting SwiftUI `Form` (torn down on close):
- **General:** Launch at Login (`SMAppService.mainApp` status + System Settings button if `.requiresApproval`), `⌘Space` Hotkey health + Spotlight conflict check + `"Test Hotkey"`.
- **Modules:** Enable/disable switches synced directly with `ModuleRegistry` (`start()` / `await stop()`), plus module-provided `makeSettingsView()` sections.
- **Clipboard:** Retention days (`30`), disk blob cap (`500 MB`), Pasteboard access status, Keychain status + `"Reset Clipboard History"` (destructive), `"Clear History"`.
- **Scripts:** Folder path (`~/.config/jump/scripts`), Open in Finder, Skipped Files diagnostics (`+x` / shebang warnings).
- **Diagnostics:** Live `phys_footprint` readout, clipboard record count, signing identity status.

### Filesystem Layout
- `~/Library/Application Support/Jump/` (or `Jump-Dev/`): `Jump.store*` (SwiftData) + `blobs/<uuid>.enc` (`0600`).
- `~/.config/jump/scripts/`: user executable scripts.
- `UserDefaults` (`com.ksn.jump` / `com.ksn.jump.dev`): scalar preferences.

---

## 8. Security & Failure Modes

| Threat / Failure | Mitigation |
| --- | --- |
| Password manager / transient copies | Skip `ConcealedType`, `TransientType`, `AutoGeneratedType`, 1Password/Bitwarden/KeePassXC types |
| Plaintext clipboard or dedup hash leakage | AES-GCM (`payloadKey`) + versioned AAD binding + keyed HMAC-SHA256 (`dedupKey`) derived via HKDF |
| Keychain locked / ACL denied / missing key | Fail closed; distinguish locked vs ACL vs missing; never silently overwrite existing DB |
| Finder icon spam in clipboard | Hard skip of image types whenever `public.file-url` / `NSFilenamesPboardType` present |
| macOS pasteboard privacy denial | Check `NSPasteboard.general.accessBehavior`; pause cleanly & guide user to Privacy settings |
| Shell injection / env hijacking / escaping symlinks | Direct `Process` args, sanitized env whitelist, reject symlinks escaping scripts dir |
| Runaway script OOM / deadlock / orphans | Concurrent stdout/stderr drain, `256 KB` cap, `stdin = /dev/null`, process-group `SIGTERM`→`SIGKILL` |
| Orphaned caffeine state on crash | Native `IOPMAssertion` (`-d` + `-i`) auto-released by macOS kernel |
| Spotlight dual-firing on `⌘Space` | Read `com.apple.symbolichotkeys` key `64` + surface Settings instructions & Test Hotkey |

---

## 9. Verification & Testing Plan

1. **Automated Unit Tests (`swift test` on `JumpCore`):**
   - `FuzzyMatcher` & `PaletteAggregator`: ranking invariants, Unicode, camelCase, empty-query dedup, module priority tie-breaking, `< 5 ms` benchmark on 500 synthetic items.
   - `FrecencyScorer`: exponential decay with injected clocks.
   - `MathParser` & `MathEvaluator`: exact `Decimal` (`0.1 + 0.2 == 0.3`), precedence, right-associative `^`, implicit mult, `%`, AND false-positive rejection suite (`2026-12-04`, `1Password`, `macOS 26-1`, `foo-2`, partial input `"2 +"`).
   - `ScriptHeaderParser`: valid headers, missing headers, malformed tags, optional `?arg` omission.
   - `ClipboardCipher` & `ContentMAC`: HKDF key separation, AES-GCM round-trip, tampered ciphertext rejection, AAD row-swap rejection, HMAC dedup normalization.
   - `RetentionPolicy`: 30-day TTL pruning + 500 MB oldest-image eviction.
   - App canonicalization: fixture bundle-ID dedup, symlink → Cryptex resolution, nested `.app` exclusion.
2. **Manual / Integration QA Checklist:**
   - `⌘Space` over native full-screen Safari, secondary monitor, and tiling window manager spaces; first-keystroke timing (`os_signpost` `< 30 ms`).
   - Hidden Edit menu (`⌘C`/`⌘V`/`⌘A`/`⌘Z`) inside search field and script arg fields; `⌘,` opens Settings without losing panel stability.
   - Clipboard: Finder file copy (no icon captured), password manager concealed copy (skipped), rapid duplicate copies (no crash, bumps recency), 1 MB text copy (no UI hitch), Keychain denial fail-closed banner.
   - Apps: Quit/Restart on an app with an unsaved document dialog (aborts cleanly with toast).
   - Scripts: non-executable & missing-shebang diagnostics, concurrent run guard, `stdin` script does not hang, `⌘.` kills child process group.
   - **Memory Soak:** Measure `footprint -p <pid>` at cold idle (`< 40 MB`), after 20 palette opens, after 50 screenshots + Settings open/close, and after 72h uptime.

---

## 10. Resolved Product Decisions (Locked 2026-12-04)

1. **Signing:** Prefer an installed `Apple Development` cert in Keychain, falling back to `Jump Local Dev` (`Scripts/setup-cert.sh`), then ad-hoc.
2. **`Esc` with non-empty root query:** Clear query first; dismiss on 2nd `Esc` (Raycast style).
3. **Inline math focus:** Valid inline math takes top selection so `Return` immediately copies the answer (`↓` moves into rows).
4. **Inline math `%`:** Modulo (`10 % 3 = 1`).
5. **Finder file copies in Clipboard:** Skip non-image file/folder copies; if a single image file is copied in Finder, ingest the actual image file bytes (never the Finder icon).
6. **App `⌘K` actions:** Confirm before `Force Quit`; `Copy Path` skips clipboard history.
7. **Scripts default CWD:** Home directory (`~`).

## Messages quick reply (post-v1, 2026-12-14)

Opt-in module, disabled by default. AppCore adds a Tab action to the existing
Messages application result. Return continues to launch the app. Tab shows
recent existing iMessage chats with searchable handles, optional Contacts
names, and group names. Return explicitly selects a chat by GUID. Never
auto-open a recipient. Escape returns to the picker, then root.

Show two recent messages with an inline composer. Expand on manual request
or second line, respect Reduce Motion, and keep the window stationary.
Shift-Return inserts a newline. Return sends plain text, keeps Jump open,
and refocuses the composer. Preserve drafts per GUID until the palette hides.
No new chats, SMS, media sending, reactions, edit, or delete.

Read the local Messages SQLite database read-only off the main actor with
Full Disk Access. Bound transcript reads and refresh only while visible.
Never persist or log chat content or include it in root search or frecency.
Request optional Contacts and Automation explicitly during setup. Start
Messages hidden without activation only if stopped. Address an existing
scriptable chat by exact GUID with data arguments, never interpolated source.
Preserve drafts on errors and never automatically retry uncertain sends.
Verify with synthetic data and a simulated sender. Live QA delivery needs
separate explicit authorization. Verify focus, permissions, and idle memory.

AppCore injects a bundle-specific action and route into ApplicationsModule.
The messages module does no I/O on start. Tab pushes picker, which pushes
thread (no search field). Full Disk Access gates reads, Automation gates
sends, Contacts is optional. Guard system prompts against focus loss.
Hide cancels reads and clears all session data including identifiers and
drafts. No conversation metadata in logs, preferences, or usage records.
Use WAL-aware read-only connections with bounded busy timeout. Reject
unknown schemas, non-iMessage services and mismatched GUIDs. Both body
and GUID are Apple event data. Clear a draft only after observing a matching new outgoing row in the selected chat. This does not confirm delivery. On timeout advise checking Messages.

## Dark Mode toggle (post-v1, 2026-12-16)

Module `darkMode`, enabled by default, one typed-query-only root row. `Return`
reads and inverts `dark mode` of System Events' `appearance preferences` with
native Apple events. No I/O on start. Automation access is requested on first
use, with the palette held open while the system prompt is up.
## Windows implementation

The [Windows launcher](Windows/README.md) uses WPF with Acrylic or Minimal presentation, Windows Shell app identities, DPAPI for opt-in history and PowerShell scripts. Win+Space toggles the panel and Ctrl+K opens application actions. The [capability matrix](Conformance/SUPPORT.md) records platform differences and shared behavioral coverage.
