import AppKit
import JumpCore

/// One root row that flips the system between Light and Dark.
/// Automation access for System Events is requested on first use, never earlier.
@MainActor
final class DarkModeModule: JumpModule {
    let id = "darkMode"
    let displayName = "Dark Mode"
    let requiredPermissions: [PermissionKind] = [.automation]

    var isEnabled: Bool = true
    private var isToggling = false

    func start() async {}

    func stop() async {}

    func rootItems(for query: String) -> [PaletteItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = "Toggle Dark Mode"
        let keywords = ["dark", "light", "mode", "appearance", "theme"]
        guard !trimmed.isEmpty,
              let score = FuzzyMatcher.score(query: trimmed, title: title, keywords: keywords)
        else { return [] }
        let itemID = "\(id):toggle"
        return [
            PaletteItem(
                id: itemID,
                moduleID: id,
                title: title,
                keywords: keywords,
                icon: .sfSymbol("circle.lefthalf.filled"),
                matchScore: score,
                frecencyKey: itemID,
                primaryActionID: "toggle",
                actions: [
                    PaletteActionDescriptor(id: "toggle", title: title, icon: "circle.lefthalf.filled")
                ]
            )
        ]
    }

    func perform(actionID: String, itemID: String, context: any PaletteContext) async -> ActionOutcome {
        guard actionID == "toggle", !isToggling else { return .none }
        isToggling = true
        // Keep the palette up if the system Automation prompt takes focus.
        context.isPresentingModal = true
        defer {
            isToggling = false
            context.isPresentingModal = false
        }
        do {
            try await SystemAppearance.toggle(pid: SystemAppearance.prepare())
            return .dismiss
        } catch SystemAppearance.Failure.permission {
            return .toast("Allow Jump → System Events in Privacy & Security → Automation", .error, dismiss: false)
        } catch {
            return .toast("Couldn't toggle Dark Mode", .error, dismiss: false)
        }
    }
}
