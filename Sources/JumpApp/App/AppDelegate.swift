import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        AppCore.shared.start()
        if CommandLine.arguments.contains("--qa-live-palette") {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(6))
                guard let palette = AppCore.shared.paletteController else { exit(2) }
                let result = await palette.runLiveSmokeTest()
                print(result.output)
                fflush(stdout)
                exit(result.passed ? 0 : 1)
            }
        } else if CommandLine.arguments.contains("--qa-memory") {
            let hold = CommandLine.arguments.contains("--qa-memory-hold")
            let includeSettings = CommandLine.arguments.contains("--qa-memory-settings")
            Task { @MainActor in
                guard let palette = AppCore.shared.paletteController else { exit(2) }
                await palette.runMemoryProfile(includeSettings: includeSettings, holdForInspection: hold)
                fflush(stdout)
                exit(0)
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppCore.shared.settingsController?.terminateIfRunning()
        AppCore.shared.hotKeyCenter.unregister()
        AppCore.shared.caffeineModule?.stopSynchronouslyForTermination()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        AppCore.shared.paletteController?.show()
        return true
    }
}
