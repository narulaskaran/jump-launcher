import Foundation

@MainActor
final class SettingsProcessController {
    private let snapshot: () -> SettingsSnapshot
    private let handle: (SettingsToParentMessage) async -> Void
    private var supervisor: JSONLineProcessSupervisor<ParentToSettingsMessage, SettingsToParentMessage>!

    init(
        snapshot: @escaping () -> SettingsSnapshot,
        handle: @escaping (SettingsToParentMessage) async -> Void
    ) {
        self.snapshot = snapshot
        self.handle = handle
        self.supervisor = JSONLineProcessSupervisor(
            role: "settings",
            onMessage: { [weak self] message in
                guard let self else { return }
                await self.handle(message)
                self.supervisor.send(.snapshot(self.snapshot()))
            },
            onExit: {
                ProcessDiagnostics.reclaimIdleMemory(after: 0.5)
            }
        )
    }

    func show() {
        if supervisor.isRunning {
            supervisor.send(.focus)
            supervisor.send(.snapshot(snapshot()))
            supervisor.activateRunningApp()
            return
        }
        _ = supervisor.ensureRunning()
    }

    func terminateIfRunning() {
        let wasRunning = supervisor.isRunning
        supervisor.terminateIfRunning()
        if wasRunning {
            ProcessDiagnostics.reclaimIdleMemory(after: 0.8)
        }
    }
}
