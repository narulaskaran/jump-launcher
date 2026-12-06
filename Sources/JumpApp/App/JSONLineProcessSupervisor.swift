import AppKit
import Darwin
import Foundation
import os

/// Reusable newline-delimited JSON transport over stdio pipes for out-of-process
/// `Jump --role=<name>` helpers (Settings today, Dictation and future helpers next).
enum JSONLineIPC {
    static func messages<Message: Decodable & Sendable>(
        _: Message.Type,
        from input: FileHandle
    ) -> AsyncStream<Message> {
        AsyncStream { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                defer {
                    try? input.close()
                    continuation.finish()
                }
                let decoder = JSONDecoder()
                var buffer = [UInt8](repeating: 0, count: 8192)
                var pending = Data()
                while true {
                    let count = buffer.withUnsafeMutableBytes {
                        Darwin.read(input.fileDescriptor, $0.baseAddress, $0.count)
                    }
                    if count == -1 && errno == EINTR { continue }
                    guard count > 0 else { break }
                    pending.append(contentsOf: buffer.prefix(count))
                    while let newline = pending.firstIndex(of: 0x0A) {
                        if let message = try? decoder.decode(Message.self, from: pending[..<newline]) {
                            continuation.yield(message)
                        }
                        pending.removeSubrange(...newline)
                    }
                }
            }
        }
    }

    final class Writer: Sendable {
        private let output: FileHandle
        private let queue: DispatchQueue

        init(_ output: FileHandle, label: String = "com.ksn.jump.jsonline-ipc") {
            self.output = output
            self.queue = DispatchQueue(label: label, qos: .userInitiated)
            // A helper can exit between checking its state and writing.
            _ = fcntl(output.fileDescriptor, F_SETNOSIGPIPE, 1)
        }

        func send(_ message: some Encodable & Sendable) {
            queue.async { [output] in
                guard var bytes = try? JSONEncoder().encode(message) else { return }
                bytes.append(0x0A)
                try? output.write(contentsOf: bytes)
            }
        }

        func close() {
            queue.async { [output] in try? output.close() }
        }
    }
}

/// Supervises a single short-lived `Jump --role=<role>` subprocess over typed JSON-line stdio pipes.
@MainActor
final class JSONLineProcessSupervisor<Outbound: Encodable & Sendable, Inbound: Decodable & Sendable> {
    private struct Session {
        let id = UUID()
        let process: Process
        let writer: JSONLineIPC.Writer
    }

    private let role: String
    private let log: Logger
    private let onMessage: (Inbound) async -> Void
    private let onExit: (() -> Void)?
    private var session: Session?

    init(
        role: String,
        onMessage: @escaping (Inbound) async -> Void,
        onExit: (() -> Void)? = nil
    ) {
        self.role = role
        self.log = Logger(subsystem: "com.ksn.jump", category: "Role.\(role)")
        self.onMessage = onMessage
        self.onExit = onExit
    }

    var isRunning: Bool {
        session?.process.isRunning == true
    }

    var processIdentifier: pid_t? {
        guard let session, session.process.isRunning else { return nil }
        return session.process.processIdentifier
    }

    /// Starts the helper if not running. Returns `true` if running (either already or newly spawned).
    @discardableResult
    func ensureRunning(extraArguments: [String] = []) -> Bool {
        if isRunning { return true }

        terminateIfRunning()
        guard let executableURL = Bundle.main.executableURL else { return false }

        let input = Pipe()
        let output = Pipe()
        let process = Process()
        process.executableURL = executableURL
        process.arguments = ["--role=\(role)"] + extraArguments
        process.standardInput = input
        process.standardOutput = output

        do {
            try process.run()
        } catch {
            log.error("Couldn't start --role=\(self.role, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return false
        }

        let writer = JSONLineIPC.Writer(input.fileHandleForWriting, label: "com.ksn.jump.role.\(role)")
        let session = Session(process: process, writer: writer)
        self.session = session
        let id = session.id
        let stream = JSONLineIPC.messages(Inbound.self, from: output.fileHandleForReading)

        Task { [weak self] in
            for await message in stream {
                guard let self, self.session?.id == id else { return }
                await self.onMessage(message)
            }
            if let self, self.session?.id == id {
                self.terminateIfRunning()
                self.onExit?()
            }
        }
        return true
    }

    func send(_ message: Outbound) {
        guard let session, session.process.isRunning else { return }
        session.writer.send(message)
    }

    func activateRunningApp() {
        guard let pid = processIdentifier else { return }
        NSRunningApplication(processIdentifier: pid)?.activate()
    }

    func terminateIfRunning() {
        // Closing stdin signals the helper to exit cleanly via NSApplication / EOF.
        session?.writer.close()
        session = nil
    }
}
