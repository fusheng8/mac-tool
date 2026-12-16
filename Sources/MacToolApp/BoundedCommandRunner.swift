import Darwin
import Foundation

enum CommandFailure: LocalizedError {
    case commandFailed(String), cancelled, timedOut, pipeTimeout, outputTooLarge

    var errorDescription: String? {
        switch self {
        case .commandFailed(let message): return message
        case .cancelled: return "操作已取消"
        case .timedOut: return "外部命令超时，已终止"
        case .pipeTimeout: return "外部命令输出管道超时未关闭"
        case .outputTooLarge: return "外部命令输出超过安全限制"
        }
    }
}

final class CommandCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool { lock.withLock { cancelled } }
    func cancel() { lock.withLock { cancelled = true } }
}

final class BoundedCommandRunner: Sendable {
    struct Result {
        let status: Int32
        let stdout: Data
        let stderr: Data

        var stdoutString: String { String(decoding: stdout, as: UTF8.self) }
        var stderrString: String { String(decoding: stderr, as: UTF8.self) }
    }

    private final class Accumulator: @unchecked Sendable {
        private let lock = NSLock()
        private var storage = Data()
        private var exceeded = false
        private let limit: Int

        init(limit: Int) { self.limit = limit }

        func append(_ data: Data) {
            lock.withLock {
                guard storage.count < limit else { exceeded = true; return }
                let remaining = limit - storage.count
                storage.append(data.prefix(remaining))
                exceeded = exceeded || data.count > remaining
            }
        }

        func snapshot() -> (Data, Bool) { lock.withLock { (storage, exceeded) } }
    }

    func run(
        executableURL: URL,
        arguments: [String],
        currentDirectory: URL? = nil,
        environment: [String: String] = [:],
        timeout: TimeInterval = 60 * 60,
        outputLimit: Int = 64 * 1_024 * 1_024,
        cancellation: CommandCancellation? = nil,
        progressHandler: (@Sendable (Double) -> Void)? = nil
    ) throws -> Result {
        if cancellation?.isCancelled == true { throw CommandFailure.cancelled }
        guard FileManager.default.isExecutableFile(atPath: executableURL.path) else {
            throw CommandFailure.commandFailed("无法运行 \(executableURL.lastPathComponent)")
        }

        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments
        process.currentDirectoryURL = currentDirectory
        if !environment.isEmpty {
            process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, value in value }
        }

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        do {
            try launchProcessSafely(process, executableURL: executableURL)
        } catch {
            throw CommandFailure.commandFailed(error.localizedDescription)
        }

        let stdout = Accumulator(limit: outputLimit)
        let stderr = Accumulator(limit: outputLimit)
        let readers = DispatchGroup()
        let stopReading = CommandCancellation()
        defer { stopReading.cancel() }
        drain(stdoutPipe.fileHandleForReading, into: stdout, group: readers, stop: stopReading, progressHandler: progressHandler)
        drain(stderrPipe.fileHandleForReading, into: stderr, group: readers, stop: stopReading, progressHandler: progressHandler)

        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while process.isRunning {
            let cancelled = cancellation?.isCancelled == true
            if cancelled || ProcessInfo.processInfo.systemUptime >= deadline {
                process.terminate()
                let grace = ProcessInfo.processInfo.systemUptime + 0.3
                while process.isRunning && ProcessInfo.processInfo.systemUptime < grace {
                    Thread.sleep(forTimeInterval: 0.01)
                }
                if process.isRunning { Darwin.kill(process.processIdentifier, SIGKILL) }
                _ = readers.wait(timeout: .now() + 1)
                throw cancelled ? CommandFailure.cancelled : CommandFailure.timedOut
            }
            Thread.sleep(forTimeInterval: 0.03)
        }
        // A child process may inherit the output pipes after the tool exits.
        guard readers.wait(timeout: .now() + 2) == .success else {
            throw CommandFailure.pipeTimeout
        }
        if cancellation?.isCancelled == true { throw CommandFailure.cancelled }

        let out = stdout.snapshot()
        let err = stderr.snapshot()
        if out.1 || err.1 { throw CommandFailure.outputTooLarge }
        return Result(status: process.terminationStatus, stdout: out.0, stderr: err.0)
    }

    private func drain(
        _ handle: FileHandle,
        into accumulator: Accumulator,
        group: DispatchGroup,
        stop: CommandCancellation,
        progressHandler: (@Sendable (Double) -> Void)?
    ) {
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            defer { group.leave() }
            // Stop even if a descendant keeps its inherited write end open.
            var descriptor = pollfd(fd: handle.fileDescriptor, events: Int16(POLLIN), revents: 0)
            while !stop.isCancelled {
                let ready = Darwin.poll(&descriptor, 1, 150)
                if ready == 0 || (ready < 0 && errno == EINTR) { continue }
                guard ready > 0, descriptor.revents & Int16(POLLNVAL) == 0 else { return }
                let data = handle.availableData
                guard !data.isEmpty else { return }
                accumulator.append(data)
                if let progressHandler { for progress in Self.progressValues(in: data) { progressHandler(progress) } }
            }
        }
    }

    private static func progressValues(in data: Data) -> [Double] {
        let bytes = [UInt8](data)
        var result: [Double] = []
        for percentIndex in bytes.indices where bytes[percentIndex] == 0x25 {
            var start = percentIndex
            while start > bytes.startIndex, (0x30...0x39).contains(bytes[bytes.index(before: start)]) {
                start = bytes.index(before: start)
            }
            guard start < percentIndex,
                  let text = String(bytes: bytes[start..<percentIndex], encoding: .ascii),
                  let value = Int(text),
                  (0...100).contains(value) else { continue }
            result.append(Double(value) / 100.0)
        }
        return result
    }
}
