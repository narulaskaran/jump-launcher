import Foundation
import JumpCore
import Testing

@Test func scriptHeaderParsesRecognizedMetadata() {
    let content = """
    #!/bin/zsh
    # @jump.title Ship It
    # @jump.subtitle Push the branch
    # @jump.mode view
    # @jump.arg2 ?Second
    # @jump.arg1 Name
    # @jump.arg3 ? Extra
    # @jump.confirm true
    # @jump.icon hammer.fill
    echo hi
    """
    let url = URL(fileURLWithPath: "/tmp/ship.sh")
    let script = ScriptHeaderParser.parse(content: content, fileURL: url)
    #expect(script.id == url.path)
    #expect(script.title == "Ship It")
    #expect(script.subtitle == "Push the branch")
    #expect(script.mode == .view)
    #expect(script.requiresConfirmation)
    #expect(script.iconName == "hammer.fill")
    #expect(script.arguments.map(\.index) == [1, 2, 3])
    #expect(script.arguments.map(\.label) == ["Name", "Second", "Extra"])
    #expect(script.arguments.map(\.isOptional) == [false, true, true])
    #expect(ScriptHeaderParser.hasShebang(content))
}

@Test func scriptHeaderFallsBackWhenHeadersAreMissingOrMalformed() {
    let url = URL(fileURLWithPath: "/Users/me/.config/jump/scripts/cleanup.sh")
    let script = ScriptHeaderParser.parse(content: "echo nope\n", fileURL: url)
    #expect(script.title == "cleanup")
    #expect(script.subtitle == nil)
    #expect(script.mode == .toast)
    #expect(script.requiresConfirmation == false)
    #expect(script.iconName == "terminal")
    #expect(script.arguments.isEmpty)
    #expect(ScriptHeaderParser.hasShebang("echo nope\n") == false)
    #expect(ScriptHeaderParser.hasShebang("\n#!/bin/zsh") == false)
    #expect(ScriptHeaderParser.hasShebang("\u{FEFF}#!/bin/bash"))

    let malformed = """
    # @jump.mode banana
    # @jump.confirm maybe
    # @jump.icon
    # @jump.arg0 Ignored
    # @jump.arg10 Ignored
    # @jump.arg1
    # @jump.unknown something
    """
    let fallback = ScriptHeaderParser.parse(content: malformed, fileURL: url)
    #expect(fallback.mode == .toast)
    #expect(fallback.requiresConfirmation == false)
    #expect(fallback.iconName == "terminal")
    #expect(fallback.arguments.isEmpty)
    #expect(fallback.title == "cleanup")
}

@Test func scriptHeaderIgnoresMetadataPastThirtyLines() {
    var lines = Array(repeating: "# comment", count: 30)
    lines.append("# @jump.title Too Late")
    lines.insert("# @jump.title Early", at: 0)
    let script = ScriptHeaderParser.parse(
        content: lines.joined(separator: "\n"),
        fileURL: URL(fileURLWithPath: "/tmp/early.sh")
    )
    #expect(script.title == "Early")
    #expect(script.mode == .toast)
}

@Test func scriptHeaderConfirmAndModeRoundTrip() {
    let content = """
    # @jump.mode silent
    # @jump.confirm true
    # @jump.confirm false
    # @jump.mode toast
    """
    let script = ScriptHeaderParser.parse(content: content, fileURL: URL(fileURLWithPath: "/tmp/x.sh"))
    #expect(script.mode == .toast)
    #expect(script.requiresConfirmation == false)

    let view = ScriptHeaderParser.parse(
        content: "# @jump.mode VIEW\n# @jump.confirm TRUE\n",
        fileURL: URL(fileURLWithPath: "/tmp/y")
    )
    #expect(view.mode == .view)
    #expect(view.requiresConfirmation)
    #expect(view.title == "y")
}

@Test func scriptResolveArgumentsOmitsTrailingEmptyOptionals() {
    let required = ScriptArgumentSpec(index: 1, label: "Name", isOptional: false)
    let optional = ScriptArgumentSpec(index: 2, label: "Note", isOptional: true)
    let another = ScriptArgumentSpec(index: 3, label: "Extra", isOptional: true)
    #expect(ScriptHeaderParser.resolveArguments(specs: [required, optional, another], values: ["Ada", "", ""]) == ["Ada"])
    #expect(ScriptHeaderParser.resolveArguments(specs: [required, optional, another], values: ["Ada", "", "kept"]) == ["Ada", "", "kept"])
    #expect(ScriptHeaderParser.resolveArguments(specs: [optional, required], values: ["", ""]) == ["", ""])
    #expect(ScriptHeaderParser.resolveArguments(specs: [optional], values: [""]) == [])
    #expect(ScriptHeaderParser.resolveArguments(specs: [required], values: []) == [""])
    #expect(ScriptHeaderParser.resolveArguments(specs: [required], values: ["A", "extra"]) == ["A"])
    #expect(ScriptHeaderParser.resolveArguments(specs: [], values: ["A"]).isEmpty)
    #expect(ScriptHeaderParser.resolveArguments(specs: [optional, another], values: [" ", ""]) == [" "])
}
