import Foundation
import JumpCore

@MainActor
final class CalculatorModule: JumpModule {
    let id = "calculator"
    let displayName = "Inline Math"

    var isEnabled: Bool = true

    private var evaluationsByID: [String: MathEvaluation] = [:]

    private enum ActionID {
        static let copyFormatted = "copyFormatted"
        static let copyRaw = "copyRaw"
    }

    private static let inlineActions: [PaletteActionDescriptor] = [
        PaletteActionDescriptor(
            id: ActionID.copyFormatted,
            title: "Copy Result",
            icon: "doc.on.doc",
            shortcutHint: "Return"
        ),
        PaletteActionDescriptor(
            id: ActionID.copyRaw,
            title: "Copy Raw Number",
            icon: "number"
        ),
    ]

    func start() async {}

    func stop() async {
        evaluationsByID.removeAll()
    }

    func rootItems(for query: String) -> [PaletteItem] {
        []
    }

    func inlineResult(for query: String) -> InlineResult? {
        guard let evaluation = MathEngine.evaluate(query) else { return nil }
        let resultID = "\(id):\(evaluation.expression)"
        evaluationsByID.removeAll(keepingCapacity: true)
        evaluationsByID[resultID] = evaluation
        return InlineResult(
            id: resultID,
            moduleID: id,
            expression: evaluation.expression,
            formattedValue: evaluation.formattedValue,
            rawValue: evaluation.rawValue,
            primaryActionID: ActionID.copyFormatted,
            actions: Self.inlineActions
        )
    }

    func perform(actionID: String, itemID: String, context: any PaletteContext) async -> ActionOutcome {
        guard let evaluation = evaluationsByID[itemID] ?? evaluationsByID.values.first else {
            return .none
        }
        let value: String
        switch actionID {
        case ActionID.copyFormatted:
            value = evaluation.formattedValue
        case ActionID.copyRaw:
            value = evaluation.rawValue
        default:
            return .none
        }
        context.copyToPasteboard(.text(value), markInternal: false)
        return .toast("Copied \(value)", .success, dismiss: true)
    }
}
