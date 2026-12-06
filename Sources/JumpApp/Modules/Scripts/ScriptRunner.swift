import Darwin
import Foundation

public struct ScriptExecutionResult: Sendable {
    public let exitCode: Int32
    public let output: String
    public let wasTruncated: Bool
    public let containsBinaryOutput: Bool
    public let wasCancelled: Bool
    public let timedOut: Bool

    public init(
        exitCode: Int32,
        output: String,
        wasTruncated: Bool,
        containsBinaryOutput: Bool,
        wasCancelled: Bool,
        timedOut: Bool
    ) {
        self.exitCode = exitCode
        self.output = output
        self.wasTruncated = wasTruncated
        self.containsBinaryOutput = containsBinaryOutput
        self.wasCancelled = wasCancelled
        self.timedOut = timedOut
    }
}

enum ScriptRunnerError: Error, LocalizedError, Sendable {
    case alreadyRunning(String)
    case spawnFailed(Int32)
    case invalidScript(String)

    var errorDescription: String? {
        switch self {
        case .alreadyRunning(let id):
            return "Script is already running: \(id)"
        case .spawnFailed(let code):
            return "Failed to spawn script (errno \(code))"
        case .invalidScript(let reason):
            return "Invalid script: \(reason)"
        }
    }
}

actor ScriptRunner {
    private static let maxOutputBytes = 256 * 1024
    private static let sanitizedPATH = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    private static let terminationGracePeriod: TimeInterval = 2

    private var runningByScriptID: [String: RunningScriptHandle] = [:]

    func isRunning(scriptID: String) -> Bool {
        runningByScriptID[scriptID] != nil
    }

    func cancel(scriptID: String) {
        guard let handle = runningByScriptID[scriptID] else { return }
        handle.markCancelled()
        terminateProcessGroup(handle: handle, gracefulThenForce: true)
    }

    func cancelAll() {
        let handles = Array(runningByScriptID.values)
        for handle in handles {
            handle.markCancelled()
            terminateProcessGroup(handle: handle, gracefulThenForce: true)
        }
    }

    private static let pipeDrainQueue = DispatchQueue(
        label: "com.ksn.jump.script-pipe-drain",
        qos: .utility,
        attributes: .concurrent
    )

    func run(
        scriptID: String,
        scriptPath: String,
        scriptsRoot: URL? = nil,
        args: [String],
        workingDirectory: URL? = nil,
        timeout: TimeInterval? = nil,
        onChunk: (@Sendable (String) -> Void)? = nil
    ) async throws -> ScriptExecutionResult {
        if runningByScriptID[scriptID] != nil {
            throw ScriptRunnerError.alreadyRunning(scriptID)
        }

        // Re-validate symlink containment right before spawn to prevent TOCTOU jail escape.
        if let scriptsRoot {
            let canonicalBase = PathContainment.canonicalPath(for: scriptsRoot)
            guard PathContainment.isPath(scriptPath, containedInCanonical: canonicalBase) else {
                throw ScriptRunnerError.invalidScript("Script escapes allowed scripts directory")
            }
        }

        guard FileManager.default.isExecutableFile(atPath: scriptPath) else {
            throw ScriptRunnerError.invalidScript("Not executable or missing at \(scriptPath)")
        }

        let workDir = workingDirectory ?? FileManager.default.homeDirectoryForCurrentUser
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: workDir.path, isDirectory: &isDirectory),
              isDirectory.boolValue
        else {
            throw ScriptRunnerError.invalidScript("Working directory does not exist: \(workDir.path)")
        }

        let handle = RunningScriptHandle(scriptID: scriptID)
        runningByScriptID[scriptID] = handle
        defer { runningByScriptID.removeValue(forKey: scriptID) }

        let pid: pid_t
        let stdoutReadFD: Int32
        let stderrReadFD: Int32

        do {
            let spawnResult = try posixSpawnScript(
                scriptPath: scriptPath,
                args: args,
                workingDirectory: workDir
            )
            pid = spawnResult.pid
            stdoutReadFD = spawnResult.stdoutReadFD
            stderrReadFD = spawnResult.stderrReadFD
            handle.pid = pid
        } catch let error as ScriptRunnerError {
            throw error
        } catch {
            throw ScriptRunnerError.spawnFailed(errno)
        }

        let collector = OutputCollector(maxBytes: Self.maxOutputBytes, onChunk: onChunk)

        let timeoutTask: Task<Void, Never>? = timeout.map { interval in
            Task {
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                guard !Task.isCancelled else { return }
                handle.markTimedOut()
                terminateProcessGroup(handle: handle, gracefulThenForce: true)
            }
        }

        // Drain stdout & stderr on a dedicated GCD queue (never block Swift's cooperative thread pool).
        let drainGroup = DispatchGroup()
        drainGroup.enter()
        Self.pipeDrainQueue.async {
            drainPipe(fd: stdoutReadFD, label: "stdout", collector: collector)
            drainGroup.leave()
        }
        drainGroup.enter()
        Self.pipeDrainQueue.async {
            drainPipe(fd: stderrReadFD, label: "stderr", collector: collector)
            drainGroup.leave()
        }

        let exitCode = await withCheckedContinuation { (continuation: CheckedContinuation<Int32, Never>) in
            DispatchQueue.global(qos: .utility).async {
                var status: Int32 = 0
                let waitResult = waitpid(pid, &status, 0)
                handle.markReaped()
                if waitResult == -1 {
                    continuation.resume(returning: 127)
                    return
                }
                if (status & 0x7F) == 0 {
                    continuation.resume(returning: (status >> 8) & 0xFF)
                } else {
                    continuation.resume(returning: 128 + (status & 0x7F))
                }
            }
        }

        timeoutTask?.cancel()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            drainGroup.notify(queue: DispatchQueue.global(qos: .utility)) {
                continuation.resume()
            }
        }

        let summary = collector.snapshot()
        return ScriptExecutionResult(
            exitCode: exitCode,
            output: summary.text,
            wasTruncated: summary.wasTruncated,
            containsBinaryOutput: summary.containsBinaryOutput,
            wasCancelled: handle.wasCancelled,
            timedOut: handle.wasTimedOut
        )
    }

    // MARK: - Spawn

    private struct SpawnResult {
        let pid: pid_t
        let stdoutReadFD: Int32
        let stderrReadFD: Int32
    }

    private func posixSpawnScript(
        scriptPath: String,
        args: [String],
        workingDirectory: URL
    ) throws -> SpawnResult {
        var stdoutPipe: [Int32] = [0, 0]
        var stderrPipe: [Int32] = [0, 0]
        guard pipe(&stdoutPipe) == 0, pipe(&stderrPipe) == 0 else {
            throw ScriptRunnerError.spawnFailed(Int32(errno))
        }

        var fileActions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?

        guard posix_spawn_file_actions_init(&fileActions) == 0 else {
            closeUnusedPipeEnds(stdout: stdoutPipe, stderr: stderrPipe)
            throw ScriptRunnerError.spawnFailed(Int32(errno))
        }
        defer { posix_spawn_file_actions_destroy(&fileActions) }

        guard posix_spawnattr_init(&attributes) == 0 else {
            closeUnusedPipeEnds(stdout: stdoutPipe, stderr: stderrPipe)
            throw ScriptRunnerError.spawnFailed(Int32(errno))
        }
        defer { posix_spawnattr_destroy(&attributes) }

        guard posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP)) == 0,
              posix_spawnattr_setpgroup(&attributes, 0) == 0
        else {
            closeUnusedPipeEnds(stdout: stdoutPipe, stderr: stderrPipe)
            throw ScriptRunnerError.spawnFailed(Int32(errno))
        }

        addSpawnFileActions(
            &fileActions,
            stdoutPipe: stdoutPipe,
            stderrPipe: stderrPipe,
            workingDirectory: workingDirectory
        )

        let argvStrings = [scriptPath] + args
        let envStrings = sanitizedEnvironmentStrings()
        var argv = duplicatedCStringArray(argvStrings)
        var envp = duplicatedCStringArray(envStrings, nullTerminated: true)
        defer {
            freeCStringArray(argv)
            freeCStringArray(envp)
        }

        var childPID: pid_t = 0
        let spawnStatus: Int32 = argv.withUnsafeMutableBufferPointer { argvBuffer in
            envp.withUnsafeMutableBufferPointer { envBuffer in
                posix_spawn(
                    &childPID,
                    scriptPath,
                    &fileActions,
                    &attributes,
                    argvBuffer.baseAddress,
                    envBuffer.baseAddress
                )
            }
        }

        close(stdoutPipe[1])
        close(stderrPipe[1])

        if spawnStatus != 0 {
            close(stdoutPipe[0])
            close(stderrPipe[0])
            throw ScriptRunnerError.spawnFailed(spawnStatus)
        }

        return SpawnResult(pid: childPID, stdoutReadFD: stdoutPipe[0], stderrReadFD: stderrPipe[0])
    }

    private func addSpawnFileActions(
        _ actions: inout posix_spawn_file_actions_t?,
        stdoutPipe: [Int32],
        stderrPipe: [Int32],
        workingDirectory: URL
    ) {
        _ = posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)

        _ = posix_spawn_file_actions_addclose(&actions, stdoutPipe[0])
        _ = posix_spawn_file_actions_adddup2(&actions, stdoutPipe[1], STDOUT_FILENO)
        _ = posix_spawn_file_actions_addclose(&actions, stdoutPipe[1])

        _ = posix_spawn_file_actions_addclose(&actions, stderrPipe[0])
        _ = posix_spawn_file_actions_adddup2(&actions, stderrPipe[1], STDERR_FILENO)
        _ = posix_spawn_file_actions_addclose(&actions, stderrPipe[1])

        workingDirectory.path.withCString { cPath in
            _ = posix_spawn_file_actions_addchdir(&actions, cPath)
        }
    }

    private func sanitizedEnvironmentStrings() -> [String] {
        let whitelist = ["HOME", "USER", "LOGNAME", "SHELL", "LANG", "TMPDIR"]
        let processEnv = ProcessInfo.processInfo.environment
        var pairs: [String] = []

        for key in whitelist {
            if let value = processEnv[key], !value.isEmpty {
                pairs.append("\(key)=\(value)")
            } else if let cValue = getenv(key) {
                pairs.append("\(key)=\(String(cString: cValue))")
            }
        }
        pairs.append("TERM=dumb")
        pairs.append("PATH=\(Self.sanitizedPATH)")
        return pairs
    }

    private func duplicatedCStringArray(_ strings: [String], nullTerminated: Bool = true) -> [UnsafeMutablePointer<CChar>?] {
        var pointers = strings.map { strdup($0) }
        if nullTerminated {
            pointers.append(nil)
        }
        return pointers
    }

    private func freeCStringArray(_ pointers: [UnsafeMutablePointer<CChar>?]) {
        for pointer in pointers {
            if let pointer {
                free(pointer)
            }
        }
    }

    private func closeUnusedPipeEnds(stdout: [Int32], stderr: [Int32]) {
        close(stdout[0])
        close(stdout[1])
        close(stderr[0])
        close(stderr[1])
    }

    private func terminateProcessGroup(handle: RunningScriptHandle, gracefulThenForce: Bool) {
        let pid = handle.pid
        guard pid > 0, !handle.isReaped else { return }
        kill(-pid, SIGTERM)
        guard gracefulThenForce else { return }
        let work = DispatchWorkItem { [weak handle] in
            guard let handle, !handle.isReaped else { return }
            kill(-pid, SIGKILL)
        }
        handle.setKillWorkItem(work)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Self.terminationGracePeriod, execute: work)
    }
}

// MARK: - Running handle

private final class RunningScriptHandle: @unchecked Sendable {
    let scriptID: String
    var pid: pid_t = 0
    private let lock = NSLock()
    private var cancelled = false
    private var timedOut = false
    private var reaped = false
    private var killWorkItem: DispatchWorkItem?

    init(scriptID: String) {
        self.scriptID = scriptID
    }

    var wasCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    var wasTimedOut: Bool {
        lock.lock()
        defer { lock.unlock() }
        return timedOut
    }

    var isReaped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return reaped
    }

    func markCancelled() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    func markTimedOut() {
        lock.lock()
        timedOut = true
        lock.unlock()
    }

    func setKillWorkItem(_ item: DispatchWorkItem) {
        lock.lock()
        if reaped {
            lock.unlock()
            return
        }
        killWorkItem?.cancel()
        killWorkItem = item
        lock.unlock()
    }

    func markReaped() {
        lock.lock()
        reaped = true
        killWorkItem?.cancel()
        killWorkItem = nil
        lock.unlock()
    }
}

// MARK: - Output collection

private final class OutputCollector: @unchecked Sendable {
    struct Snapshot {
        let text: String
        let wasTruncated: Bool
        let containsBinaryOutput: Bool
    }

    private let lock = NSLock()
    private let maxBytes: Int
    private let onChunk: (@Sendable (String) -> Void)?
    private var buffer = Data()
    private var wasTruncated = false
    private var containsBinaryOutput = false
    init(maxBytes: Int, onChunk: (@Sendable (String) -> Void)?) {
        self.maxBytes = maxBytes
        self.onChunk = onChunk
    }

    func append(pipe _: String, data: Data) {
        guard !data.isEmpty else { return }

        lock.lock()
        defer { lock.unlock() }

        if containsBinaryOutput == false, String(data: data, encoding: .utf8) == nil {
            containsBinaryOutput = true
        }

        let remaining = maxBytes - buffer.count
        if remaining <= 0 {
            wasTruncated = true
            return
        }

        let chunk = data.prefix(remaining)
        if chunk.count < data.count {
            wasTruncated = true
        }
        buffer.append(chunk)

        if let onChunk {
            let decoded = String(decoding: chunk, as: UTF8.self)
            onChunk(decoded)
        }
    }

    func snapshot() -> Snapshot {
        lock.lock()
        defer { lock.unlock() }
        let text = String(decoding: buffer, as: UTF8.self)
        return Snapshot(text: text, wasTruncated: wasTruncated, containsBinaryOutput: containsBinaryOutput)
    }
}

private func drainPipe(fd: Int32, label: String, collector: OutputCollector) {
    let chunkSize = 4096
    var buffer = [UInt8](repeating: 0, count: chunkSize)
    defer { close(fd) }

    while true {
        let bytesRead = buffer.withUnsafeMutableBytes { rawBuffer in
            read(fd, rawBuffer.baseAddress, chunkSize)
        }
        if bytesRead <= 0 {
            break
        }
        collector.append(pipe: label, data: Data(buffer.prefix(bytesRead)))
    }
}