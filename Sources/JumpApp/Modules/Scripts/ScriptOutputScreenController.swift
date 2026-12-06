import AppKit
import Foundation
import JumpCore
import SwiftUI

@MainActor
@Observable
final class ScriptOutputScreenController: PaletteScreenController {
    let route: ModuleRoute
    let title: String
    let searchPlaceholder: String? = nil

    var searchQuery: String = ""
    var selectedIndex: Int = 0

    private let module: ScriptsModule
    private(set) var script: ScriptDefinition?
    private var runArgs: [String] = []
    private var runTask: Task<Void, Never>?

    var outputText: String = ""
    var isRunning = false
    var exitCode: Int32?
    var wasCancelled = false
    var wasTimedOut = false
    var containsBinaryOutput = false
    var wasTruncated = false
    var didStart = false

    init(route: ModuleRoute, module: ScriptsModule) {
        self.route = route
        self.module = module
        if let payload = module.decodeRunPayload(route.payload),
           let definition = module.script(forID: payload.scriptID) {
            script = definition
            runArgs = payload.args
            title = definition.title
        } else {
            title = "Script Output"
        }
    }

    func actionsForSelectedRow() -> [PaletteActionDescriptor] { [] }

    func performSelectedPrimary(context: any PaletteContext) async -> ActionOutcome {
        .none
    }

    func performAction(_ actionID: String, context: any PaletteContext) async -> ActionOutcome {
        _ = actionID
        _ = context
        return .none
    }

    func handleKeyEquivalent(_ event: NSEvent, context: any PaletteContext) -> Bool {
        if KeyChord.matches(event, key: "c", modifiers: .command) {
            copyOutput(context: context)
            return true
        }
        if KeyChord.matches(event, key: "r", modifiers: .command) {
            Task { await rerun(context: context) }
            return true
        }
        if KeyChord.matches(event, key: ".", modifiers: .command) {
            stopRunning()
            return true
        }
        return false
    }

    func onDismiss() {
        stopRunning()
    }

    func makeBodyView() -> AnyView {
        AnyView(ScriptOutputBody(controller: self))
    }

    func startIfNeeded() {
        guard !didStart else { return }
        didStart = true
        Task { await startExecution() }
    }

    func startExecution() async {
        guard let script else { return }
        resetOutputState()
        isRunning = true
        module.setRunning(script.id, running: true)
        let home = FileManager.default.homeDirectoryForCurrentUser
        let runner = module.runnerHandle()
        let argsToPass = runArgs
        let mod = module
        let scriptsRoot = module.scriptsRootURL()

        runTask = Task { [weak self] in
            defer {
                Task { @MainActor [weak self] in
                    self?.isRunning = false
                    mod.setRunning(script.id, running: false)
                }
            }

            do {
                let result = try await runner.run(
                    scriptID: script.id,
                    scriptPath: script.fileURL.path,
                    scriptsRoot: scriptsRoot,
                    args: argsToPass,
                    workingDirectory: home,
                    timeout: nil,
                    onChunk: { [weak self] chunk in
                        Task { @MainActor in
                            self?.outputText += chunk
                        }
                    }
                )
                await MainActor.run {
                    guard let self else { return }
                    self.exitCode = result.exitCode
                    self.wasCancelled = result.wasCancelled
                    self.wasTimedOut = result.timedOut
                    self.containsBinaryOutput = result.containsBinaryOutput
                    self.wasTruncated = result.wasTruncated
                    if self.outputText.isEmpty {
                        self.outputText = result.output
                    }
                }
            } catch ScriptRunnerError.alreadyRunning {
                await MainActor.run {
                    self?.outputText += "\nScript is already running.\n"
                    self?.exitCode = -1
                }
            } catch {
                await MainActor.run {
                    self?.outputText += "\n\(error.localizedDescription)\n"
                    self?.exitCode = -1
                }
            }
        }

        _ = await runTask?.value
    }

    func rerun(context: any PaletteContext) async {
        _ = context
        stopRunning()
        didStart = false
        await startExecution()
        didStart = true
    }

    func copyOutput(context: any PaletteContext) {
        context.copyToPasteboard(.text(outputText), markInternal: true)
    }

    func stopRunning() {
        guard let script else { return }
        runTask?.cancel()
        runTask = nil
        Task {
            await module.runnerHandle().cancel(scriptID: script.id)
        }
        if isRunning {
            wasCancelled = true
            isRunning = false
            module.setRunning(script.id, running: false)
        }
    }

    private func resetOutputState() {
        outputText = ""
        exitCode = nil
        wasCancelled = false
        wasTimedOut = false
        containsBinaryOutput = false
        wasTruncated = false
    }
}

// MARK: - SwiftUI

private struct ScriptOutputBody: View {
    @Bindable var controller: ScriptOutputScreenController

    var body: some View {
        VStack(spacing: 0) {
            outputHeader
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    Text(controller.outputText.isEmpty ? " " : controller.outputText)
                        .font(.system(size: 12, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .id("output-bottom")
                        .padding(.horizontal, PaletteTheme.contentHorizontalPadding)
                        .padding(.vertical, 8)
                }
                .onChange(of: controller.outputText) { _, _ in
                    withAnimation(.linear(duration: 0.05)) {
                        proxy.scrollTo("output-bottom", anchor: .bottom)
                    }
                }
            }
            Divider()
            outputFooter
        }
        .onAppear {
            controller.startIfNeeded()
        }
    }

    @ViewBuilder
    private var outputHeader: some View {
        HStack(spacing: 8) {
            Text(controller.title)
                .font(.system(size: 14, weight: .semibold))
                .lineLimit(1)

            statusBadge

            if controller.containsBinaryOutput {
                badgeLabel("Binary output")
            }
            if controller.wasTruncated {
                badgeLabel("Truncated (256 KB)")
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, PaletteTheme.contentHorizontalPadding)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var statusBadge: some View {
        if controller.isRunning {
            HStack(spacing: 4) {
                ProgressView()
                    .controlSize(.small)
                badgeLabel("Running…")
            }
        } else if controller.wasCancelled {
            badgeLabel("Cancelled", color: PaletteTheme.destructive)
        } else if controller.wasTimedOut {
            badgeLabel("Timed out", color: PaletteTheme.destructive)
        } else if let code = controller.exitCode {
            if code == 0 {
                badgeLabel("Exit 0", color: NSColor.systemGreen)
            } else {
                badgeLabel("Exit \(code)", color: PaletteTheme.destructive)
            }
        }
    }

    private var outputFooter: some View {
        HStack(spacing: 16) {
            keyHint("⌘C", "Copy")
            keyHint("⌘R", "Re-run")
            if controller.isRunning {
                keyHint("⌘.", "Stop")
            }
            keyHint("Esc", "Close")
            Spacer()
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .padding(.horizontal, PaletteTheme.contentHorizontalPadding)
        .frame(height: PaletteTheme.footerHeight)
    }

    private func badgeLabel(_ text: String, color: NSColor = PaletteTheme.secondaryText) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Color(nsColor: color))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color(nsColor: PaletteTheme.badgeFill))
            .clipShape(RoundedRectangle(cornerRadius: 4))
    }

    private func keyHint(_ key: String, _ label: String) -> some View {
        HStack(spacing: 4) {
            Text(key)
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
                .background(Color(nsColor: PaletteTheme.keyCapFill))
                .clipShape(RoundedRectangle(cornerRadius: 3))
            Text(label)
        }
    }
}