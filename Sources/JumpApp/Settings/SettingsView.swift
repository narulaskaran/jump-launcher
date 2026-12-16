import JumpCore
import ServiceManagement
import SwiftUI

struct SettingsClipboardStatus: Equatable {
    var pasteboard: String
    var keychain: String
}

/// Reads the latest launcher snapshot and forwards actions over IPC.
@MainActor
struct SettingsDiagnostics {
    var hotKeyStatus: () -> HotKeyStatus
    var spotlightConflict: () -> Bool
    var onTestHotKey: () -> Void
    var onOpenSpotlightSettings: () -> Void
    var clipboardStatus: () -> SettingsClipboardStatus
    var onResetClipboardKey: () -> Void
    var onClearClipboardHistory: () -> Void
    var onRetryClipboardKeychain: () -> Void
    var skippedScripts: () -> [SkippedScriptDiagnostic]
    var onOpenScriptsFolder: () -> Void
    var onReloadScripts: () -> Void
    var clipboardCount: () -> Int
    var signingSummary: () -> String
    var footprintMB: () -> Double
    var moduleRows: () -> [SettingsModuleRow]
    var onToggleModule: (String, Bool) -> Void
    var requestSnapshot: () -> Void = {}
    var clipboardModuleSettings: () -> ClipboardModuleSettingsView? = { nil }
}

/// Settings window content: a glass sidebar plus scrollable card panes that
/// share the palette's design language (continuous corners, translucent
/// surfaces, hairline rims, the user's Jump accent).
@MainActor
struct SettingsView: View {
    @Bindable var preferences: PreferencesStore
    var diagnostics: SettingsDiagnostics
    var initialPane: SettingsPane = .general

    @State private var loginState: LaunchAtLoginManager.State = LaunchAtLoginManager.currentState
    @State private var loginError: String?
    @State private var hotKeyTestNote: String?
    @State private var selectedPane: SettingsPane?
    @Namespace private var sidebarNamespace
    @Environment(\.colorScheme) private var colorScheme

    private var moduleRows: [SettingsModuleRow] { diagnostics.moduleRows() }
    private var skipped: [SkippedScriptDiagnostic] { diagnostics.skippedScripts() }
    private var footprint: Double { diagnostics.footprintMB() }
    private var clipboardRecords: Int { diagnostics.clipboardCount() }
    private var signing: String { diagnostics.signingSummary() }

    private var currentPane: SettingsPane { selectedPane ?? initialPane }

    var body: some View {
        Group {
            if PaletteTheme.approximatesGlassForSnapshots {
                // Offscreen capture cannot draw the split view's glass sidebar
                // column, so QA snapshots lay the same views out side by side.
                HStack(spacing: 0) {
                    sidebar
                        .frame(width: 204)
                        .background(Color(nsColor: .underPageBackgroundColor).opacity(0.7).ignoresSafeArea())
                    Rectangle()
                        .fill(Color(nsColor: .separatorColor))
                        .frame(width: 1)
                        .ignoresSafeArea()
                    detailColumn
                }
            } else {
                NavigationSplitView {
                    sidebar
                        .navigationSplitViewColumnWidth(min: 190, ideal: 204, max: 240)
                } detail: {
                    detailColumn
                }
                .navigationSplitViewStyle(.balanced)
            }
        }
        .tint(PaletteTheme.accentSwiftUI)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: currentPane) {
            diagnostics.requestSnapshot()
            switch currentPane {
            case .appearance, .general:
                return
            case .modules, .clipboard, .scripts, .diagnostics:
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                    diagnostics.requestSnapshot()
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            reloadSnapshots()
        }
    }

    // MARK: Sidebar

    /// Custom sidebar so selection uses the palette's own gliding accent
    /// capsule (`PaletteSelectionBackground`) instead of the stock highlight.
    /// ↑/↓ move between panes while the sidebar has focus.
    private var sidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                SidebarHeader()
                    .padding(.horizontal, 8)
                    .padding(.bottom, 12)
                ForEach(SettingsPane.allCases) { pane in
                    SidebarRow(
                        pane: pane,
                        isSelected: currentPane == pane,
                        namespace: sidebarNamespace
                    ) {
                        selectPane(pane)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
        .scrollBounceBehavior(.basedOnSize)
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.upArrow) {
            movePane(by: -1)
            return .handled
        }
        .onKeyPress(.downArrow) {
            movePane(by: 1)
            return .handled
        }
    }

    private func selectPane(_ pane: SettingsPane) {
        PaletteMotion.animateSelection { selectedPane = pane }
    }

    private func movePane(by delta: Int) {
        let panes = SettingsPane.allCases
        guard let index = panes.firstIndex(of: currentPane) else { return }
        let next = min(max(index + delta, 0), panes.count - 1)
        selectPane(panes[next])
    }

    private var detailColumn: some View {
        detail(for: currentPane)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(detailBackground)
    }

    /// A faint accent wash at the top so panes feel lit by the same glass as
    /// the palette, not a flat utility form.
    private var detailBackground: some View {
        let dark = colorScheme == .dark
        return ZStack(alignment: .top) {
            Color(nsColor: .windowBackgroundColor)
            LinearGradient(
                colors: [PaletteTheme.accentSwiftUI.opacity(dark ? 0.10 : 0.07), .clear],
                startPoint: .top,
                endPoint: .center
            )
        }
        .ignoresSafeArea()
    }

    @ViewBuilder
    private func detail(for pane: SettingsPane) -> some View {
        switch pane {
        case .appearance: appearancePane
        case .general: generalPane(hotKey: diagnostics.hotKeyStatus())
        case .modules: modulesPane
        case .clipboard: clipboardPane(status: diagnostics.clipboardStatus())
        case .scripts: scriptsPane
        case .diagnostics: diagnosticsPane
        }
    }

    private func paneScroll<Content: View, Accessory: View>(
        _ pane: SettingsPane,
        @ViewBuilder accessory: () -> Accessory = { EmptyView() },
        @ViewBuilder content: () -> Content
    ) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SettingsTheme.cardSpacing) {
                HStack(alignment: .center, spacing: 12) {
                    SettingsIconTile(symbol: pane.symbol, color: pane.tileColor, size: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(pane.title)
                            .font(.system(size: 20, weight: .bold))
                        Text(pane.subtitle)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    accessory()
                }
                .padding(.bottom, 2)
                content()
            }
            .padding(SettingsTheme.outerPadding)
            .frame(maxWidth: 640, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .scrollBounceBehavior(.basedOnSize)
        .id(pane)
    }

    // MARK: Appearance

    private var appearancePane: some View {
        paneScroll(.appearance) {
            SettingsSectionCard("Theme", subtitle: "Applies to the palette and toasts instantly.") {
                HStack(spacing: 14) {
                    ForEach(PaletteThemeStyle.allCases) { style in
                        ThemePreviewCard(style: style, isSelected: PaletteTheme.style == style) {
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                                preferences.paletteThemeStyle = style.rawValue
                            }
                        }
                    }
                }
            }

            SettingsSectionCard(
                "Accent",
                subtitle: "Tints the selection, search glyph, calculator card, badges and toasts."
            ) {
                AccentSwatchRow(selection: $preferences.paletteAccentColor)
            }

            SettingsSectionCard("Live Preview", subtitle: "Your palette, as it looks right now.") {
                PalettePreview()
            }
        }
    }

    // MARK: General

    private func generalPane(hotKey: HotKeyStatus) -> some View {
        let registered = hotKey == .registered
        return paneScroll(.general) {
            SettingsSectionCard {
                HStack(spacing: 16) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 64, height: 64)
                        .shadow(color: .black.opacity(0.18), radius: 6, y: 3)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text("Jump")
                                .font(.system(size: 22, weight: .bold))
                            SettingsStatusPill(
                                text: registered ? "Hotkey active" : "Hotkey unavailable",
                                tone: registered ? .positive : .critical
                            )
                        }
                        HStack(spacing: 6) {
                            Text("Press")
                                .foregroundStyle(.secondary)
                            SettingsKeyCaps(keys: ["⌘", "Space"], size: 11)
                            Text("anywhere to open the palette.")
                                .foregroundStyle(.secondary)
                        }
                        .font(.system(size: 12.5))
                    }
                    Spacer(minLength: 0)
                }
            }

            SettingsSectionCard("Startup", symbol: "power") {
                SettingsRow("Launch at Login", detail: loginDetail) {
                    HStack(spacing: 10) {
                        SettingsStatusPill(text: loginBadge.text, tone: loginBadge.tone)
                        Toggle("Launch at Login", isOn: launchAtLoginBinding)
                            .toggleStyle(.switch)
                            .labelsHidden()
                            .disabled(AppPaths.isDevChannel)
                    }
                }
                if loginState == .requiresApproval {
                    SettingsCallout(symbol: "person.badge.key.fill", tint: Color(nsColor: .systemOrange)) {
                        Text("macOS needs your approval in Login Items before Jump can open at login.")
                            .font(.system(size: 12))
                        Button("Open Login Items") {
                            SMAppService.openSystemSettingsLoginItems()
                        }
                        .settingsButton()
                    }
                }
                if let loginError {
                    SettingsCallout(symbol: "exclamationmark.octagon.fill", tint: Color(nsColor: .systemRed)) {
                        Text(loginError)
                            .font(.system(size: 12))
                    }
                }
            }

            SettingsSectionCard("Hotkey", symbol: "keyboard") {
                SettingsRow("Shortcut", detail: hotKeyLabel(hotKey)) {
                    SettingsKeyCaps(keys: ["⌘", "Space"])
                }
                if diagnostics.spotlightConflict() {
                    SettingsCallout(symbol: "exclamationmark.triangle.fill", tint: Color(nsColor: .systemOrange)) {
                        Text("Spotlight also uses ⌘Space")
                            .font(.system(size: 12.5, weight: .semibold))
                        Text("Turn it off in System Settings → Keyboard → Keyboard Shortcuts → Spotlight, then press Test Hotkey.")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Open Spotlight Settings") {
                            diagnostics.onOpenSpotlightSettings()
                        }
                        .settingsButton()
                    }
                }
                SettingsDivider()
                HStack(spacing: 10) {
                    Button {
                        diagnostics.onTestHotKey()
                        withAnimation(.snappy) {
                            hotKeyTestNote = "Press ⌘Space. The palette should open."
                        }
                    } label: {
                        Label("Test Hotkey", systemImage: "bolt.fill")
                    }
                    .settingsButton(prominent: true)
                    if let hotKeyTestNote {
                        Text(hotKeyTestNote)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .transition(.opacity)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }

    // MARK: Modules

    private var modulesPane: some View {
        paneScroll(.modules) {
            if moduleRows.isEmpty {
                SettingsSectionCard {
                    SettingsRow("No modules registered", detail: "Modules appear here once Jump finishes starting up.", symbol: "square.dashed", tint: .gray)
                }
            } else {
                ForEach(moduleRows) { row in
                    let info = ModuleInfo(id: row.id)
                    SettingsSectionCard {
                        SettingsRow(row.displayName, detail: info.summary, symbol: info.symbol, tint: info.tint) {
                            Toggle(row.displayName, isOn: moduleBinding(row))
                                .toggleStyle(.switch)
                                .labelsHidden()
                        }
                        if row.isEnabled, row.id == "clipboard", let extra = diagnostics.clipboardModuleSettings() {
                            SettingsDivider()
                            extra
                        }
                    }
                }
            }
        }
    }

    // MARK: Clipboard

    private func clipboardPane(status: SettingsClipboardStatus) -> some View {
        paneScroll(.clipboard) {
            SettingsSectionCard("Retention", subtitle: "Oldest items and the largest images are removed first.", symbol: "clock.arrow.circlepath") {
                VStack(alignment: .leading, spacing: 8) {
                    SettingsRow("Keep items for", detail: retentionLabel(preferences.clipboardRetentionDays)) {
                        Stepper("Keep items for", value: $preferences.clipboardRetentionDays, in: 1...3650)
                            .labelsHidden()
                    }
                    HStack(spacing: 6) {
                        ForEach([7, 30, 90, 365], id: \.self) { days in
                            SettingsChip(title: retentionLabel(days), isSelected: preferences.clipboardRetentionDays == days) {
                                preferences.clipboardRetentionDays = days
                            }
                        }
                    }
                }
                SettingsDivider()
                VStack(alignment: .leading, spacing: 8) {
                    SettingsRow("Disk cap", detail: diskLabel(preferences.clipboardMaxBlobMB)) {
                        Stepper("Disk cap", value: $preferences.clipboardMaxBlobMB, in: 1...10_240, step: 50)
                            .labelsHidden()
                    }
                    HStack(spacing: 6) {
                        ForEach([100, 500, 1024, 5120], id: \.self) { mb in
                            SettingsChip(title: diskLabel(mb), isSelected: preferences.clipboardMaxBlobMB == mb) {
                                preferences.clipboardMaxBlobMB = mb
                            }
                        }
                    }
                }
            }

            SettingsSectionCard("Status", symbol: "waveform.path.ecg") {
                HStack(spacing: 10) {
                    StatusTile(title: "Pasteboard", value: status.pasteboard, tone: tone(forStatus: status.pasteboard))
                    StatusTile(title: "Keychain", value: status.keychain, tone: tone(forStatus: status.keychain))
                    StatusTile(title: "Saved Items", value: "\(clipboardRecords)", tone: .accent)
                }
            }

            SettingsSectionCard("Maintenance", subtitle: "Clearing and resetting cannot be undone.", symbol: "wrench.and.screwdriver") {
                HStack(spacing: 10) {
                    Button {
                        diagnostics.onRetryClipboardKeychain()
                    } label: {
                        Label("Retry Access", systemImage: "arrow.clockwise")
                    }
                    .settingsButton()
                    Spacer(minLength: 0)
                    Button(role: .destructive) {
                        diagnostics.onClearClipboardHistory()
                    } label: {
                        Label("Clear History", systemImage: "trash")
                            .foregroundStyle(Color(nsColor: .systemRed))
                    }
                    .settingsButton()
                    Button(role: .destructive) {
                        diagnostics.onResetClipboardKey()
                    } label: {
                        Label("Reset Key", systemImage: "key.slash")
                            .foregroundStyle(Color(nsColor: .systemRed))
                    }
                    .settingsButton()
                }
            }
        }
    }

    // MARK: Scripts

    private var scriptsPane: some View {
        paneScroll(.scripts) {
            SettingsSectionCard("Folder", subtitle: "Executable files with a #! shebang become palette commands.", symbol: "folder") {
                HStack(spacing: 12) {
                    SettingsIconTile(symbol: "folder.fill", color: Color(nsColor: .systemBlue), size: 34)
                    Text(preferences.scriptsDirectoryPath)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.primary.opacity(0.85))
                        .textSelection(.enabled)
                        .lineLimit(2)
                        .truncationMode(.middle)
                    Spacer(minLength: 8)
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(SettingsTheme.insetFill(dark: colorScheme == .dark))
                )
                HStack(spacing: 10) {
                    Button {
                        diagnostics.onOpenScriptsFolder()
                    } label: {
                        Label("Open Folder", systemImage: "folder")
                    }
                    .settingsButton(prominent: true)
                    Button {
                        diagnostics.onReloadScripts()
                    } label: {
                        Label("Reload", systemImage: "arrow.clockwise")
                    }
                    .settingsButton()
                    Spacer(minLength: 0)
                }
            }

            SettingsSectionCard(
                "Diagnostics",
                subtitle: "Files that are not executable or lack a #! shebang are listed here instead of silently ignored.",
                symbol: "stethoscope"
            ) {
                if skipped.isEmpty {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 20))
                            .foregroundStyle(Color(nsColor: .systemGreen))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("All scripts valid")
                                .font(.system(size: 13, weight: .semibold))
                            Text("Nothing was skipped on the last scan.")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 4)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(skipped.enumerated()), id: \.element.id) { index, row in
                            if index > 0 { SettingsDivider() }
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 12))
                                    .foregroundStyle(Color(nsColor: .systemOrange))
                                    .padding(.top, 2)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(row.filename)
                                        .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                                        .lineLimit(1)
                                    Text(row.reason)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, 8)
                        }
                    }
                }
            }
        }
    }

    // MARK: Diagnostics

    private var diagnosticsPane: some View {
        paneScroll(.diagnostics) {
            Button {
                withAnimation(.snappy) { reloadSnapshots() }
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .settingsButton()
        } content: {
            Grid(alignment: .topLeading, horizontalSpacing: 12, verticalSpacing: 12) {
                GridRow {
                    MetricTile(
                        title: "Memory Footprint",
                        value: String(format: "%.1f MB", footprint),
                        caption: footprint < 40 ? "Within the 40 MB budget" : "Over the 40 MB budget",
                        symbol: "memorychip",
                        tint: footprint < 40 ? Color(nsColor: .systemGreen) : Color(nsColor: .systemOrange),
                        progress: min(footprint / 40, 1)
                    )
                    MetricTile(
                        title: "Clipboard Items",
                        value: "\(clipboardRecords)",
                        caption: "Encrypted on disk",
                        symbol: "doc.on.clipboard",
                        tint: Color(nsColor: .systemOrange)
                    )
                }
                GridRow {
                    MetricTile(
                        title: "Channel",
                        value: AppPaths.isDevChannel ? "Dev" : "Release",
                        caption: SidebarHeader.versionString,
                        symbol: "shippingbox",
                        tint: Color(nsColor: .systemBlue)
                    )
                    MetricTile(
                        title: "Code Signing",
                        value: signing.isEmpty ? "—" : signing,
                        caption: "Identity used for this build",
                        symbol: "checkmark.shield",
                        tint: Color(nsColor: .systemPurple),
                        wrapsValue: true
                    )
                }
            }
        }
    }

    // MARK: Helpers

    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: {
                loginState == .enabledSMAppService || loginState == .enabledLaunchAgent
            },
            set: { setLaunchAtLogin($0) }
        )
    }

    private var loginDetail: String {
        if AppPaths.isDevChannel {
            return "Login items are registered from the release app only."
        }
        switch loginState {
        case .enabledSMAppService: return "Jump opens when you log in."
        case .enabledLaunchAgent: return "Jump opens when you log in (via Launch Agent)."
        case .requiresApproval: return "Waiting for approval in System Settings."
        case .disabled: return "Jump will not open at login."
        }
    }

    private var loginBadge: (text: String, tone: SettingsStatusPill.Tone) {
        if AppPaths.isDevChannel { return ("Release only", .neutral) }
        switch loginState {
        case .enabledSMAppService, .enabledLaunchAgent: return ("On", .positive)
        case .requiresApproval: return ("Needs approval", .warning)
        case .disabled: return ("Off", .neutral)
        }
    }

    private func retentionLabel(_ days: Int) -> String {
        switch days {
        case 1: "1 day"
        case 7: "1 week"
        case 30: "30 days"
        case 90: "90 days"
        case 365: "1 year"
        default: "\(days) days"
        }
    }

    private func diskLabel(_ mb: Int) -> String {
        mb >= 1024 && mb % 1024 == 0 ? "\(mb / 1024) GB" : "\(mb) MB"
    }

    /// Maps free-form status strings to a tone without the view knowing module internals.
    private func tone(forStatus text: String) -> SettingsStatusPill.Tone {
        let folded = text.lowercased()
        if folded.contains("unlocked") || folded.contains("watching") || folded.contains("monitoring") {
            return .positive
        }
        if ["fail", "error", "denied", "locked", "unavailable", "reset"].contains(where: folded.contains) {
            return .critical
        }
        if ["check", "retry", "waiting", "paused"].contains(where: folded.contains) {
            return .warning
        }
        return .positive
    }

    private func moduleBinding(_ row: SettingsModuleRow) -> Binding<Bool> {
        Binding(
            get: {
                moduleRows.first { $0.id == row.id }?.isEnabled ?? row.isEnabled
            },
            set: { diagnostics.onToggleModule(row.id, $0) }
        )
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        guard !AppPaths.isDevChannel else { return }
        do {
            try LaunchAtLoginManager.setEnabled(enabled)
            loginError = nil
        } catch {
            loginError = error.localizedDescription
        }
        loginState = LaunchAtLoginManager.currentState
    }

    private func hotKeyLabel(_ status: HotKeyStatus) -> String {
        switch status {
        case .registered:
            return "Registered system-wide"
        case .failed(let code):
            return "Not registered (\(code))"
        }
    }

    private func reloadSnapshots() {
        loginState = LaunchAtLoginManager.currentState
        diagnostics.requestSnapshot()
    }
}

// MARK: - Navigation

enum SettingsPane: String, CaseIterable, Identifiable, Hashable {
    case appearance, general, modules, clipboard, scripts, diagnostics

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "General"
        case .appearance: "Appearance"
        case .modules: "Modules"
        case .clipboard: "Clipboard"
        case .scripts: "Scripts"
        case .diagnostics: "Diagnostics"
        }
    }

    var subtitle: String {
        switch self {
        case .general: "Hotkey and startup."
        case .appearance: "Theme, accent and a live preview."
        case .modules: "Choose what the palette can do."
        case .clipboard: "History retention, storage and access."
        case .scripts: "Your script folder and anything skipped."
        case .diagnostics: "Memory, data and build details."
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape.fill"
        case .appearance: "paintpalette.fill"
        case .modules: "square.grid.2x2.fill"
        case .clipboard: "doc.on.clipboard.fill"
        case .scripts: "terminal.fill"
        case .diagnostics: "gauge.with.dots.needle.33percent"
        }
    }

    /// Tile colors tuned to sit together like System Settings.
    var tileColor: Color {
        switch self {
        case .general: Color(red: 0.50, green: 0.53, blue: 0.60)
        case .appearance: Color(red: 0.62, green: 0.38, blue: 0.95)
        case .modules: Color(red: 0.16, green: 0.52, blue: 0.98)
        case .clipboard: Color(red: 0.98, green: 0.58, blue: 0.16)
        case .scripts: Color(red: 0.25, green: 0.29, blue: 0.36)
        case .diagnostics: Color(red: 0.20, green: 0.74, blue: 0.45)
        }
    }
}

private struct SidebarRow: View {
    var pane: SettingsPane
    var isSelected: Bool
    var namespace: Namespace.ID
    var action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                SettingsIconTile(symbol: pane.symbol, color: pane.tileColor, size: 22)
                Text(pane.title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(.primary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(height: 34)
            .background(
                PaletteSelectionBackground(
                    isSelected: isSelected,
                    isHovered: isHovered,
                    cornerRadius: 10,
                    namespace: namespace
                )
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel(pane.title)
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
    }
}

/// Squircle app icon, name and version badge at the top of the sidebar.
private struct SidebarHeader: View {
    static var versionString: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        return "v\(version)"
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 34, height: 34)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Jump")
                    .font(.system(size: 14, weight: .bold))
                Text(Self.versionString)
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(PaletteTheme.accentSwiftUI)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(Capsule().fill(PaletteTheme.accentSwiftUI.opacity(0.14)))
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

/// Icon, tint and one-line description for each built-in module.
private struct ModuleInfo {
    var symbol: String
    var tint: Color
    var summary: String

    init(id: String) {
        switch id {
        case "apps":
            (symbol, tint, summary) = ("square.grid.3x3.fill", Color(nsColor: .systemBlue), "Launch and switch apps, ranked by how often you use them.")
        case "calculator":
            (symbol, tint, summary) = ("plus.forwardslash.minus", Color(nsColor: .systemTeal), "Type a sum and the answer appears inline.")
        case "clipboard":
            (symbol, tint, summary) = ("doc.on.clipboard.fill", Color(nsColor: .systemOrange), "Encrypted history of copied text and images.")
        case "messages":
            (symbol, tint, summary) = ("message.fill", .green, "Tab on Messages to set up replies. Requires Full Disk Access and Automation. Contacts optional.")
        case "caffeine":
            (symbol, tint, summary) = ("cup.and.saucer.fill", Color(red: 0.72, green: 0.45, blue: 0.24), "Keep your Mac awake for a set time.")
        case "scripts":
            (symbol, tint, summary) = ("terminal.fill", Color(red: 0.25, green: 0.29, blue: 0.36), "Run your own scripts from the palette.")
        case "darkMode":
            (symbol, tint, summary) = ("circle.lefthalf.filled", Color(nsColor: .systemPurple), "Switch macOS between Light and Dark. Asks for Automation access on first use.")
        case "core":
            (symbol, tint, summary) = ("command", Color(nsColor: .systemIndigo), "Settings, reload and quit commands.")
        default:
            (symbol, tint, summary) = ("puzzlepiece.extension.fill", Color(nsColor: .systemGray), "Palette module.")
        }
    }
}

/// Small labelled status tile (Clipboard pane).
private struct StatusTile: View {
    var title: String
    var value: String
    var tone: SettingsStatusPill.Tone
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.4)
                .foregroundStyle(.secondary)
            SettingsStatusPill(text: value, tone: tone)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(SettingsTheme.insetFill(dark: colorScheme == .dark))
        )
    }
}

/// Diagnostics metric tile with an optional budget bar.
private struct MetricTile: View {
    var title: String
    var value: String
    var caption: String
    var symbol: String
    var tint: Color
    var progress: Double?
    var wrapsValue = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let dark = colorScheme == .dark
        let shape = RoundedRectangle(cornerRadius: SettingsTheme.cardRadius, style: .continuous)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                SettingsIconTile(symbol: symbol, color: tint, size: 24)
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            Text(value)
                .font(.system(size: wrapsValue ? 13 : 22, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .lineLimit(wrapsValue ? nil : 1)
                .fixedSize(horizontal: false, vertical: true)
                .contentTransition(.numericText())
            if let progress {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.08))
                        Capsule()
                            .fill(LinearGradient(colors: [tint.opacity(0.75), tint], startPoint: .leading, endPoint: .trailing))
                            .frame(width: max(proxy.size.width * progress, 6))
                    }
                }
                .frame(height: 6)
            }
            Text(caption)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(SettingsTheme.cardPadding)
        .frame(maxWidth: .infinity, minHeight: 124, maxHeight: .infinity, alignment: .topLeading)
        .background(shape.fill(SettingsTheme.cardFill(dark: dark)))
        .overlay(shape.strokeBorder(SettingsTheme.cardStroke(dark: dark), lineWidth: 1))
    }
}

// MARK: - Appearance controls

/// Theme choice with a miniature of the real palette over a sample wallpaper:
/// two detached glass bubbles for Liquid Glass, one frosted card for Minimal.
@MainActor
private struct ThemePreviewCard: View {
    var style: PaletteThemeStyle
    var isSelected: Bool
    var onSelect: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    var body: some View {
        let accent = PaletteTheme.accentSwiftUI
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 10) {
                ZStack {
                    PreviewWallpaper()
                    miniPalette
                        .padding(.horizontal, 20)
                }
                .frame(height: 128)
                .clipShape(shape)
                .overlay {
                    shape.strokeBorder(isSelected ? accent : Color.primary.opacity(0.10), lineWidth: isSelected ? 2.5 : 1)
                }
                .overlay(alignment: .topTrailing) {
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, accent)
                            .padding(8)
                            .transition(.scale(scale: 0.5).combined(with: .opacity))
                    }
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text(style.displayName)
                        .font(.system(size: 13, weight: .semibold))
                    Text(style.summary)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 2)
            }
            .scaleEffect(isHovered && !isSelected ? 1.015 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
        .onHover { hovering in
            withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) { isHovered = hovering }
        }
        .accessibilityLabel("\(style.displayName) theme")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private var miniPalette: some View {
        let dark = colorScheme == .dark
        switch style {
        case .liquidGlass:
            VStack(spacing: 5) {
                miniSearch
                    .frame(height: 22)
                    .paletteGlass(in: Capsule(), approximation: Color.white.opacity(dark ? 0.12 : 0.45))
                miniRows
                    .padding(6)
                    .paletteGlass(
                        in: RoundedRectangle(cornerRadius: 11, style: .continuous),
                        approximation: Color.white.opacity(dark ? 0.12 : 0.45)
                    )
            }
        case .minimal:
            let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
            VStack(spacing: 0) {
                miniSearch.frame(height: 22)
                Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 1)
                miniRows.padding(6)
            }
            .background(.regularMaterial, in: shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5))
        }
    }

    private var miniSearch: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(PaletteTheme.accentSwiftUI)
            Capsule().fill(Color.primary.opacity(0.28)).frame(width: 46, height: 4)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9)
    }

    private var miniRows: some View {
        VStack(alignment: .leading, spacing: 4) {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(PaletteTheme.selectionFill(dark: colorScheme == .dark))
                .overlay {
                    HStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 2).fill(PaletteTheme.accentSwiftUI).frame(width: 7, height: 7)
                        Capsule().fill(Color.primary.opacity(0.45)).frame(width: 40, height: 3.5)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 4)
                }
                .frame(height: 13)
            ForEach(0..<2, id: \.self) { index in
                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 2).fill(Color.primary.opacity(0.25)).frame(width: 7, height: 7)
                    Capsule().fill(Color.primary.opacity(0.22)).frame(width: index == 0 ? 52 : 36, height: 3.5)
                }
                .padding(.horizontal, 4)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Sample wallpaper behind theme previews.
private struct PreviewWallpaper: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let accent = PaletteTheme.accentSwiftUI
        ZStack {
            LinearGradient(
                colors: colorScheme == .dark
                    ? [Color(red: 0.10, green: 0.12, blue: 0.22), Color(red: 0.22, green: 0.10, blue: 0.26)]
                    : [Color(red: 0.70, green: 0.81, blue: 0.98), Color(red: 0.97, green: 0.80, blue: 0.84)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Circle()
                .fill(accent.opacity(0.55))
                .frame(width: 110)
                .blur(radius: 22)
                .offset(x: 80, y: -30)
            Circle()
                .fill(Color.orange.opacity(colorScheme == .dark ? 0.35 : 0.45))
                .frame(width: 90)
                .blur(radius: 24)
                .offset(x: -90, y: 40)
        }
    }
}

/// Circular accent swatches with a glass ring and a springy selection.
@MainActor
private struct AccentSwatchRow: View {
    @Binding var selection: String
    @Namespace private var ringNamespace

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ForEach(PaletteAccentOption.all) { option in
                    swatch(option)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 6) {
                Circle()
                    .fill(PaletteTheme.accentSwiftUI)
                    .frame(width: 7, height: 7)
                Text(PaletteAccentOption.all.first { $0.id == selection }?.name ?? "System")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .contentTransition(.opacity)
            }
        }
    }

    private func swatch(_ option: PaletteAccentOption) -> some View {
        let isSelected = option.id == selection
        let color = Color(nsColor: option.color)
        return Button {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.68)) {
                selection = option.id
            }
        } label: {
            ZStack {
                if isSelected {
                    Circle()
                        .strokeBorder(
                            AngularGradient(
                                colors: [color, color.opacity(0.55), Color.white.opacity(0.9), color],
                                center: .center
                            ),
                            lineWidth: 2.5
                        )
                        .matchedGeometryEffect(id: "accent.ring", in: ringNamespace)
                }
                Group {
                    if option.id == "system" {
                        // System follows the macOS accent: a multicolor wheel.
                        ZStack {
                            Circle()
                                .fill(AngularGradient(
                                    colors: [.red, .orange, .yellow, .green, .blue, .purple, .pink, .red],
                                    center: .center
                                ))
                            Circle()
                                .fill(color)
                                .padding(6)
                        }
                    } else {
                        Circle().fill(color.gradient)
                    }
                }
                .overlay {
                    // Glassy highlight so each swatch reads as a tactile bead.
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [Color.white.opacity(0.45), Color.white.opacity(0)],
                                startPoint: .top,
                                endPoint: .center
                            )
                        )
                        .padding(2)
                }
                .overlay(Circle().strokeBorder(Color.black.opacity(0.12), lineWidth: 0.5))
                .padding(4)
                .scaleEffect(isSelected ? 1 : 0.92)
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .heavy))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.3), radius: 1, y: 0.5)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .frame(width: 32, height: 32)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(option.name)
        .accessibilityLabel(option.name)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Live miniature palette: search capsule + results bubble, built from the
/// palette's own row components, over a sample wallpaper.
@MainActor
private struct PalettePreview: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let dark = colorScheme == .dark
        let glass = PaletteTheme.isGlass
        ZStack {
            PreviewWallpaper()
            VStack(spacing: glass ? 8 : 0) {
                searchBar
                    .frame(height: 40)
                    .modifier(PreviewSurface(shape: AnyInsettableShape(Capsule()), active: glass, dark: dark))
                if !glass {
                    Rectangle().fill(Color(nsColor: PaletteTheme.divider)).frame(height: 1)
                }
                rows
                    .padding(6)
                    .modifier(PreviewSurface(shape: AnyInsettableShape(RoundedRectangle(cornerRadius: glass ? 16 : 10, style: .continuous)), active: glass, dark: dark))
            }
            .background {
                if !glass {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(.regularMaterial)
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color(nsColor: PaletteTheme.panelStroke), lineWidth: 1))
                }
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 18)
        }
        .frame(height: 196)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(PaletteTheme.accentSwiftUI)
            Text("24 * 18")
                .font(.system(size: 15))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
    }

    private var rows: some View {
        VStack(spacing: 2) {
            HStack(spacing: 12) {
                AccentGlyphTile(symbol: "equal", size: 26)
                Text("24 × 18")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("432")
                    .font(.system(size: 18, weight: .semibold, design: .rounded))
                    .monospacedDigit()
            }
            .padding(.horizontal, 10)
            .frame(height: 40)
            .background(PaletteSelectionBackground(isSelected: true, cornerRadius: 10))

            HStack(spacing: 12) {
                AccentGlyphTile(symbol: "cup.and.saucer.fill", size: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Caffeine")
                        .font(.system(size: 12.5, weight: .medium))
                    Text("Keep Mac awake")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                StatusBadge(text: "58m left")
            }
            .padding(.horizontal, 10)
            .frame(height: 40)
        }
    }
}

/// Type-erased insettable shape so the preview can switch capsule ⇄ card.
private struct AnyInsettableShape: InsettableShape {
    private let pathBuilder: @Sendable (CGRect) -> Path
    private let insetBuilder: @Sendable (CGFloat) -> AnyInsettableShape

    init<S: InsettableShape & Sendable>(_ shape: S) where S.InsetShape: Sendable {
        pathBuilder = { shape.path(in: $0) }
        insetBuilder = { AnyInsettableShape(shape.inset(by: $0)) }
    }

    func path(in rect: CGRect) -> Path { pathBuilder(rect) }
    func inset(by amount: CGFloat) -> AnyInsettableShape { insetBuilder(amount) }
}

/// Glass bubble in Liquid Glass, nothing extra in Minimal (the shared card
/// behind the stack is the surface there).
private struct PreviewSurface: ViewModifier {
    var shape: AnyInsettableShape
    var active: Bool
    var dark: Bool

    func body(content: Content) -> some View {
        if active {
            content.paletteGlass(in: shape, approximation: Color.white.opacity(dark ? 0.10 : 0.42))
        } else {
            content
        }
    }
}
