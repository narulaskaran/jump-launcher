import AppKit

/// Native equivalent of `tell application "System Events" to tell appearance preferences
/// to set dark mode to not dark mode`. Codes from System Events.sdef.
enum SystemAppearance {
    enum Failure: Error { case permission, unavailable }

    static let bundleID = "com.apple.systemevents"
    private static let coreSuite: UInt32 = 0x636f7265 // core
    private static let getData: UInt32 = 0x67657464 // getd
    private static let setData: UInt32 = 0x73657464 // setd
    private static let dataKey: UInt32 = 0x64617461 // data
    private static let appearancePreferences: UInt32 = 0x61707270 // aprp
    private static let darkMode: UInt32 = 0x74686d65 // thme

    static func event(pid: pid_t, set value: Bool?) throws -> NSAppleEventDescriptor {
        let preferences = try property(appearancePreferences, of: .null())
        let event = NSAppleEventDescriptor(
            eventClass: coreSuite,
            eventID: value == nil ? getData : setData,
            targetDescriptor: .init(processIdentifier: pid),
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
        event.setParam(try property(darkMode, of: preferences), forKeyword: keyDirectObject)
        if let value {
            event.setParam(.init(boolean: value), forKeyword: dataKey)
        }
        return event
    }

    @MainActor
    static func prepare() async throws -> pid_t {
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
            return running.processIdentifier
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.hides = true
        config.addsToRecentItems = false
        let url = URL(fileURLWithPath: "/System/Library/CoreServices/System Events.app")
        return try await NSWorkspace.shared.openApplication(at: url, configuration: config).processIdentifier
    }

    /// Blocks while the Automation prompt is up, so it runs on a GCD queue.
    static func toggle(pid: pid_t) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try toggleBlocking(pid: pid) })
            }
        }
    }

    private static func toggleBlocking(pid: pid_t) throws {
        let target = NSAppleEventDescriptor(processIdentifier: pid)
        switch AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, true) {
        case noErr: break
        case OSStatus(errAEEventNotPermitted): throw Failure.permission
        default: throw Failure.unavailable
        }
        let reply = try send(event(pid: pid, set: nil))
        guard let current = reply.paramDescriptor(forKeyword: keyDirectObject) else { throw Failure.unavailable }
        _ = try send(event(pid: pid, set: !current.booleanValue))
    }

    private static func send(_ event: NSAppleEventDescriptor) throws -> NSAppleEventDescriptor {
        let reply = try event.sendEvent(options: [.waitForReply, .neverInteract], timeout: 5)
        if let error = reply.paramDescriptor(forKeyword: keyErrorNumber), error.int32Value != 0 {
            throw Failure.unavailable
        }
        return reply
    }

    private static func property(
        _ code: UInt32, of container: NSAppleEventDescriptor
    ) throws -> NSAppleEventDescriptor {
        let record = NSAppleEventDescriptor.record()
        record.setDescriptor(.init(typeCode: typeProperty), forKeyword: AEKeyword(keyAEDesiredClass))
        record.setDescriptor(.init(enumCode: OSType(formPropertyID)), forKeyword: AEKeyword(keyAEKeyForm))
        record.setDescriptor(.init(typeCode: code), forKeyword: AEKeyword(keyAEKeyData))
        record.setDescriptor(container, forKeyword: AEKeyword(keyAEContainer))
        guard let specifier = record.coerce(toDescriptorType: typeObjectSpecifier) else { throw Failure.unavailable }
        return specifier
    }
}
