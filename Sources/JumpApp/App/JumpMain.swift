import AppKit

@main
enum JumpMain {
    @MainActor
    static func main() {
        // LaunchServices inherits this flag, which makes Electron apps open as Node.
        unsetenv("ELECTRON_RUN_AS_NODE")

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        #if DEBUG
        if UXSnapshotRenderer.runIfRequested() { return }
        #endif
        if CommandLine.arguments.contains("--role=settings") {
            SettingsRoleRunner.run(app)
            return
        }
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
