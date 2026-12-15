import AppKit
import JumpCore

/// Native equivalent of Messages' "send text to chat id …". Codes from Messages.sdef.
enum MessageSender {
    static let bundleID = "com.apple.MobileSMS"
    static let eventClass: UInt32 = 0x69636874 // icht
    static let sendID: UInt32 = 0x73656e64 // send
    static let recipient: UInt32 = 0x544f2020 // TO␠␠

    @MainActor
    static func prepare() async throws -> pid_t {
        let url = URL(fileURLWithPath: "/System/Applications/Messages.app")
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .first(where: { $0.bundleURL == url }) { return running.processIdentifier }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.hides = true
        config.addsToRecentItems = false
        let app = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
        guard app.bundleIdentifier == bundleID else { throw MessageError.unavailable }
        return app.processIdentifier
    }

    static func permission(pid: pid_t, prompt: Bool) throws {
        let target = NSAppleEventDescriptor(processIdentifier: pid)
        guard AEDeterminePermissionToAutomateTarget(target.aeDesc, eventClass, sendID, prompt) == noErr
        else { throw MessageError.automation }
    }

    static func event(pid: pid_t, guid: String, text: String) throws -> NSAppleEventDescriptor {
        guard MessageText.isChat(guid), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw MessageError.unavailable }
        let chat = NSAppleEventDescriptor.record()
        chat.setDescriptor(.init(typeCode: 0x696d6374), forKeyword: AEKeyword(keyAEDesiredClass)) // imct
        chat.setDescriptor(.init(enumCode: OSType(formUniqueID)), forKeyword: AEKeyword(keyAEKeyForm))
        chat.setDescriptor(.init(string: guid), forKeyword: AEKeyword(keyAEKeyData))
        chat.setDescriptor(.null(), forKeyword: AEKeyword(keyAEContainer))
        guard let specifier = chat.coerce(toDescriptorType: typeObjectSpecifier) else { throw MessageError.unavailable }
        let command = NSAppleEventDescriptor(eventClass: eventClass, eventID: sendID,
            targetDescriptor: .init(processIdentifier: pid), returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID))
        command.setParam(.init(string: text), forKeyword: keyDirectObject)
        command.setParam(specifier, forKeyword: recipient)
        return command
    }

    // Permission dialogs and Apple event replies may block for seconds.
    static func performBlocking(_ operation: @escaping @Sendable () throws -> Void) async throws {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try operation() })
            }
        }
    }

    static func confirmed(_ lines: [ChatLine], after baseline: Int64, text: String) -> Bool {
        lines.contains { $0.id > baseline && $0.mine && !$0.failed && $0.text == text }
    }

    static func send(store: any MessageReading, guid: String, text: String) async throws {
        let pid = try await prepare()
        try Task.checkCancellation()
        try await performBlocking { try permission(pid: pid, prompt: false) }
        let baseline = try await store.outgoingBaseline(guid)
        try Task.checkCancellation()
        try await performBlocking {
            let command = try event(pid: pid, guid: guid, text: text)
            let reply = try command.sendEvent(options: [.waitForReply, .neverInteract], timeout: 10)
            if let error = reply.paramDescriptor(forKeyword: keyErrorNumber), error.int32Value != 0 {
                throw MessageError.uncertain
            }
        }
        // Some Messages versions accept a group event without adding the
        // outgoing row. Observe the selected thread, never resend on timeout.
        for _ in 0..<12 {
            try Task.checkCancellation()
            let lines = try await store.lines(guid)
            if confirmed(lines, after: baseline, text: text) { return }
            try await Task.sleep(for: .milliseconds(250))
        }
        throw MessageError.uncertain
    }
}
