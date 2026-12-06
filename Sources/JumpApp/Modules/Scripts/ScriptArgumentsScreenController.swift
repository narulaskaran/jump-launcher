import AppKit
import Foundation
import JumpCore
import SwiftUI

@MainActor
@Observable
final class ScriptArgumentsScreenController: PaletteScreenController {
    let route: ModuleRoute
    let title: String
    let searchPlaceholder: String? = nil

    var searchQuery: String = ""
    var selectedIndex: Int = 0

    private let module: ScriptsModule
    private(set) var script: ScriptDefinition?

    var fieldValues: [String] = []
    var focusedFieldIndex: Int = 0
    var validationMessage: String?

    init(route: ModuleRoute, module: ScriptsModule) {
        self.route = route
        self.module = module
        if let scriptID = module.decodeScriptIDPayload(route.payload),
           let definition = module.script(forID: scriptID) {
            script = definition
            title = definition.title
            fieldValues = Array(repeating: "", count: definition.arguments.count)
        } else {
            title = "Script Arguments"
        }
    }

    func actionsForSelectedRow() -> [PaletteActionDescriptor] { [] }

    func performSelectedPrimary(context: any PaletteContext) async -> ActionOutcome {
        await submit(context: context)
    }

    func performAction(_ actionID: String, context: any PaletteContext) async -> ActionOutcome {
        guard actionID == "submit" else { return .none }
        return await submit(context: context)
    }

    func handleKeyEquivalent(_ event: NSEvent, context: any PaletteContext) -> Bool {
        switch event.keyCode {
        case 48:
            if event.modifierFlags.contains(.shift) {
                cycleFocus(forward: false)
            } else {
                cycleFocus(forward: true)
            }
            return true
        default:
            return false
        }
    }

    func onDismiss() {}

    func makeBodyView() -> AnyView {
        AnyView(ScriptArgumentsBody(controller: self))
    }

    func submit(context: any PaletteContext) async -> ActionOutcome {
        guard let script else {
            context.pop()
            return .pop
        }

        validationMessage = nil
        for (index, spec) in script.arguments.enumerated() where !spec.isOptional {
            let value = index < fieldValues.count ? fieldValues[index] : ""
            if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                validationMessage = "\(spec.label) is required"
                focusedFieldIndex = index
                return .none
            }
        }

        let resolved = ScriptHeaderParser.resolveArguments(specs: script.arguments, values: fieldValues)
        let itemID = "\(module.id):\(script.id)"
        return await module.beginRun(script: script, itemID: itemID, args: resolved, context: context)
    }

    private func cycleFocus(forward: Bool) {
        guard let script, !script.arguments.isEmpty else { return }
        let count = script.arguments.count
        if forward {
            focusedFieldIndex = (focusedFieldIndex + 1) % count
        } else {
            focusedFieldIndex = (focusedFieldIndex - 1 + count) % count
        }
    }
}

// MARK: - SwiftUI

private struct ScriptArgumentsBody: View {
    @Bindable var controller: ScriptArgumentsScreenController
    @FocusState private var focusedIndex: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let script = controller.script {
                VStack(alignment: .leading, spacing: 4) {
                    Text(script.title)
                        .font(.system(size: 15, weight: .semibold))
                    if let subtitle = script.subtitle {
                        Text(subtitle)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                }

                ForEach(Array(script.arguments.enumerated()), id: \.element.id) { offset, spec in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(spec.label)
                                .font(.system(size: 12, weight: .medium))
                            if spec.isOptional {
                                Text("(optional)")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        TextField(spec.label, text: binding(for: offset))
                            .textFieldStyle(.roundedBorder)
                            .focused($focusedIndex, equals: offset)
                    }
                }

                if let message = controller.validationMessage {
                    Text(message)
                        .font(.system(size: 12))
                        .foregroundStyle(Color(nsColor: PaletteTheme.destructive))
                }
            } else {
                Text("Script not found")
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, PaletteTheme.contentHorizontalPadding)
        .padding(.vertical, 12)
        .onAppear {
            focusedIndex = controller.focusedFieldIndex
        }
        .onChange(of: controller.focusedFieldIndex) { _, newValue in
            focusedIndex = newValue
        }
        .onChange(of: focusedIndex) { _, newValue in
            if let newValue {
                controller.focusedFieldIndex = newValue
            }
        }
    }

    private func binding(for index: Int) -> Binding<String> {
        Binding(
            get: {
                guard index < controller.fieldValues.count else { return "" }
                return controller.fieldValues[index]
            },
            set: { newValue in
                while controller.fieldValues.count <= index {
                    controller.fieldValues.append("")
                }
                controller.fieldValues[index] = newValue
            }
        )
    }
}