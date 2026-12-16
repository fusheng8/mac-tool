import AppKit
import Darwin
import Foundation
import MacToolCore

struct PortUsage: Hashable, Identifiable {
    var id: String {
        "\(pid)-\(protocolName)-\(endpoint)"
    }

    let port: Int
    let protocolName: String
    let endpoint: String
    let pid: Int32
    let command: String
    let user: String
    let executablePath: String
    let bundlePath: String?
    let processIdentity: PortProcessIdentity?

    var listenAddress: String {
        Self.parseAddress(endpoint: endpoint)
    }

    var addressScope: PortAddressScope {
        PortAddressScope(address: listenAddress)
    }

    var localizedName: String?
    var displayName: String { localizedName ?? command }
    var canRequestStop: Bool { pid > 1 && pid != getpid() && processIdentity?.pid == pid }

    var displayPath: String {
        if let bundlePath, !bundlePath.isEmpty {
            return bundlePath
        }
        if !executablePath.isEmpty {
            return executablePath
        }
        return "未知路径"
    }

    private static func parseAddress(endpoint: String) -> String {
        if endpoint.hasPrefix("["),
           let closingBracket = endpoint.firstIndex(of: "]") {
            return String(endpoint[endpoint.index(after: endpoint.startIndex)..<closingBracket])
        }

        guard let colonIndex = endpoint.lastIndex(of: ":") else {
            return endpoint
        }
        let address = endpoint[..<colonIndex]
        return address.isEmpty ? "*" : String(address)
    }
}

struct PortProcessGroup: Hashable, Identifiable {
    let pid: Int32
    let usages: [PortUsage]

    var id: String {
        "\(pid)-\(primaryUsage.executablePath)-\(primaryUsage.command)"
    }

    var primaryUsage: PortUsage {
        usages[0]
    }

    var displayName: String { primaryUsage.displayName }
    var displayPath: String { primaryUsage.displayPath }
    var ports: [Int] { Array(Set(usages.map(\.port))).sorted() }
    var protocols: [String] { Array(Set(usages.map(\.protocolName))).sorted() }
    var endpoints: [String] { Array(Set(usages.map(\.endpoint))).sorted() }
    var addressScope: PortAddressScope {
        usages.contains(where: { $0.addressScope == .network }) ? .network : .loopback
    }

    static func grouped(_ usages: [PortUsage]) -> [PortProcessGroup] {
        Dictionary(grouping: usages, by: \.pid)
            .map { pid, values in
                PortProcessGroup(
                    pid: pid,
                    usages: values.sorted {
                        if $0.port != $1.port { return $0.port < $1.port }
                        if $0.protocolName != $1.protocolName { return $0.protocolName < $1.protocolName }
                        return $0.endpoint < $1.endpoint
                    }
                )
            }
            .sorted {
                let nameOrder = $0.displayName.localizedStandardCompare($1.displayName)
                if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
                return $0.pid < $1.pid
            }
    }

    func matches(_ query: String) -> Bool {
        let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return true }
        let values = [
            displayName,
            displayPath,
            primaryUsage.command,
            primaryUsage.user,
            "\(pid)",
            ports.map(String.init).joined(separator: " "),
            protocols.joined(separator: " "),
            endpoints.joined(separator: " "),
            addressScope.displayName
        ]
        return values.contains { $0.lowercased().contains(normalized) }
    }
}

enum PortAddressScope: String, CaseIterable {
    case loopback
    case network

    init(address: String) {
        let normalized = address
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        if normalized == "localhost"
            || normalized == "127.0.0.1"
            || normalized == "::1"
            || normalized == "[::1]" {
            self = .loopback
        } else {
            self = .network
        }
    }

    var displayName: String {
        switch self {
        case .loopback:
            return "本机"
        case .network:
            return "局域网/对外"
        }
    }
}

enum PortStopMethod: String, CaseIterable {
    case graceful
    case terminate
    case kill

    var displayName: String {
        switch self {
        case .graceful:
            return "正常退出"
        case .terminate:
            return "TERM 终止"
        case .kill:
            return "KILL 强制"
        }
    }

    var riskDescription: String {
        switch self {
        case .graceful:
            return "最低风险：请求应用自行退出，可能被应用拒绝或延迟。"
        case .terminate:
            return "中等风险：发送 SIGTERM，请进程尽快结束，通常可做清理。"
        case .kill:
            return "高风险：发送 SIGKILL 立即结束，未保存数据可能丢失。"
        }
    }
}

struct ProcessResourceSnapshot: Hashable {
    let cpuPercent: Double?
    let residentMemoryBytes: UInt64?
    let virtualMemoryBytes: UInt64?
    let threadCount: Int?
    let openFileCount: Int?
    let parentPID: Int32?
    let state: String
    let elapsedTime: String
    let commandLine: String
}

enum PortManagerError: LocalizedError {
    case commandFailed(String)
    case killFailed(pid: Int32, reason: String)
    case staleProcess(String)

    var errorDescription: String? {
        switch self {
        case .commandFailed(let message):
            return message
        case .killFailed(let pid, let reason):
            return "无法停止进程 \(pid)：\(reason)"
        case .staleProcess(let message):
            return message
        }
    }
}

struct PortProcessIdentity: Hashable {
    let pid: Int32
    let startTimeMicroseconds: UInt64
    let executablePath: String
}

protocol PortProcessInspecting {
    func identity(pid: Int32) -> PortProcessIdentity?
}

protocol PortSignalSending {
    func send(_ signal: Int32, to pid: Int32) throws
}

struct DarwinPortSignalSender: PortSignalSending {
    func send(_ signal: Int32, to pid: Int32) throws {
        if Darwin.kill(pid, signal) != 0 {
            throw PortManagerError.killFailed(pid: pid, reason: String(cString: strerror(errno)))
        }
    }
}

struct DarwinPortProcessInspector: PortProcessInspecting {
    func identity(pid: Int32) -> PortProcessIdentity? {
        var info = proc_bsdinfo()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: UInt8.self, capacity: MemoryLayout<proc_bsdinfo>.size) { rebound in
                proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, rebound, Int32(MemoryLayout<proc_bsdinfo>.size))
            }
        }
        guard result == MemoryLayout<proc_bsdinfo>.size else { return nil }
        return PortProcessIdentity(
            pid: pid,
            startTimeMicroseconds: info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec,
            executablePath: PortManager.executablePath(pid: pid)
        )
    }
}

struct PortCommandOutput {
    let exitCode: Int32
    let stdout: Data
    let stderr: Data
}

protocol PortCommandRunning {
    func run(executableURL: URL, arguments: [String], timeout: TimeInterval, outputLimit: Int) throws -> PortCommandOutput
}

final class PortCommandRunner: PortCommandRunning {
    private final class Accumulator: @unchecked Sendable {
        private let lock = NSLock()
        private let limit: Int
        private var data = Data()
        private var exceeded = false

        init(limit: Int) {
            self.limit = limit
        }

        func append(_ chunk: Data) {
            lock.lock()
            defer { lock.unlock() }
            guard data.count < limit else {
                exceeded = exceeded || !chunk.isEmpty
                return
            }
            let remaining = limit - data.count
            data.append(chunk.prefix(remaining))
            exceeded = exceeded || chunk.count > remaining
        }

        func snapshot() -> (data: Data, exceeded: Bool) {
            lock.lock()
            defer { lock.unlock() }
            return (data, exceeded)
        }
    }

    func run(
        executableURL: URL,
        arguments: [String],
        timeout: TimeInterval = 15,
        outputLimit: Int = 16 * 1_024 * 1_024
    ) throws -> PortCommandOutput {
        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        do {
            try launchProcessSafely(process, executableURL: executableURL)
        } catch {
            throw PortManagerError.commandFailed("无法运行 \(executableURL.lastPathComponent)：\(error.localizedDescription)")
        }

        let stdout = Accumulator(limit: outputLimit)
        let stderr = Accumulator(limit: outputLimit)
        let readers = DispatchGroup()
        drain(stdoutPipe.fileHandleForReading, into: stdout, group: readers)
        drain(stderrPipe.fileHandleForReading, into: stderr, group: readers)

        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.03)
        }
        if process.isRunning {
            process.terminate()
            let terminateDeadline = Date().addingTimeInterval(0.3)
            while process.isRunning && Date() < terminateDeadline {
                Thread.sleep(forTimeInterval: 0.02)
            }
            if process.isRunning {
                Darwin.kill(process.processIdentifier, SIGKILL)
            }
            process.waitUntilExit()
            guard waitForReaders(readers, stdoutPipe: stdoutPipe, stderrPipe: stderrPipe) else {
                throw PortManagerError.commandFailed("外部命令已终止，但输出管道未关闭：\(executableURL.lastPathComponent)")
            }
            throw PortManagerError.commandFailed("外部命令超时，已终止：\(executableURL.lastPathComponent)")
        }

        guard waitForReaders(readers, stdoutPipe: stdoutPipe, stderrPipe: stderrPipe) else {
            throw PortManagerError.commandFailed("外部命令输出管道超时未关闭：\(executableURL.lastPathComponent)")
        }
        let capturedStdout = stdout.snapshot()
        let capturedStderr = stderr.snapshot()
        if capturedStdout.exceeded || capturedStderr.exceeded {
            throw PortManagerError.commandFailed("外部命令输出超过安全限制：\(executableURL.lastPathComponent)")
        }
        return PortCommandOutput(
            exitCode: process.terminationStatus,
            stdout: capturedStdout.data,
            stderr: capturedStderr.data
        )
    }

    private func drain(_ handle: FileHandle, into accumulator: Accumulator, group: DispatchGroup) {
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            defer { group.leave() }
            while true {
                let chunk = handle.availableData
                guard !chunk.isEmpty else { return }
                accumulator.append(chunk)
            }
        }
    }

    private func waitForReaders(_ readers: DispatchGroup, stdoutPipe: Pipe, stderrPipe: Pipe) -> Bool {
        guard readers.wait(timeout: .now() + 2) == .timedOut else { return true }
        stdoutPipe.fileHandleForReading.closeFile()
        stderrPipe.fileHandleForReading.closeFile()
        return false
    }
}

final class PortManager {
    private let commandRunner: any PortCommandRunning
    private let processInspector: any PortProcessInspecting
    private let signalSender: any PortSignalSending

    init(
        commandRunner: any PortCommandRunning = PortCommandRunner(),
        processInspector: any PortProcessInspecting = DarwinPortProcessInspector(),
        signalSender: any PortSignalSending = DarwinPortSignalSender()
    ) {
        self.commandRunner = commandRunner
        self.processInspector = processInspector
        self.signalSender = signalSender
    }

    func shellKillCommand(pid: Int32, method: PortStopMethod) -> String? {
        switch method {
        case .graceful:
            return nil
        case .terminate:
            return "kill -TERM \(pid)"
        case .kill:
            return "kill -9 \(pid)"
        }
    }

    func locationURL(for usage: PortUsage) -> URL? {
        if let bundlePath = usage.bundlePath, FileManager.default.fileExists(atPath: bundlePath) {
            return URL(fileURLWithPath: bundlePath)
        }
        if !usage.executablePath.isEmpty, FileManager.default.fileExists(atPath: usage.executablePath) {
            return URL(fileURLWithPath: usage.executablePath)
        }
        return nil
    }

    func listListeningPorts() throws -> [PortUsage] {
        let tcpOutput = try runLsof(arguments: ["-nP", "-iTCP", "-sTCP:LISTEN", "-F", "pcLnP"])
        let udpOutput = (try? runLsof(arguments: ["-nP", "-iUDP", "-F", "pcLnP"])) ?? ""
        return parseLsofOutput(tcpOutput + "\n" + udpOutput)
            .sorted {
                if $0.port != $1.port {
                    return $0.port < $1.port
                }
                if $0.protocolName != $1.protocolName {
                    return $0.protocolName.localizedStandardCompare($1.protocolName) == .orderedAscending
                }
                if $0.displayName != $1.displayName {
                    return $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
                }
                return $0.pid < $1.pid
            }
    }

    func stop(_ usage: PortUsage, method: PortStopMethod) throws {
        let pid = usage.pid
        guard pid > 1 else {
            throw PortManagerError.killFailed(pid: pid, reason: "无效或受保护的 PID")
        }
        guard pid != getpid() else {
            throw PortManagerError.killFailed(pid: pid, reason: "不能停止当前应用")
        }
        guard let expectedIdentity = usage.processIdentity, expectedIdentity.pid == pid,
              let currentIdentity = processInspector.identity(pid: pid),
              currentIdentity == expectedIdentity else {
            throw PortManagerError.staleProcess("端口列表已过期：PID \(pid) 已退出或已被其他进程复用，请刷新后重试。")
        }
        guard try processStillOwnsEndpoint(usage), processInspector.identity(pid: pid) == expectedIdentity else {
            throw PortManagerError.staleProcess("端口列表已过期：进程 \(pid) 已不再占用 \(usage.endpoint)，请刷新后重试。")
        }

        switch method {
        case .graceful:
            guard let app = NSRunningApplication(processIdentifier: pid) else {
                throw PortManagerError.killFailed(pid: pid, reason: "找不到可正常退出的应用实例，请改用 TERM 终止")
            }
            guard app.terminate() else {
                throw PortManagerError.killFailed(pid: pid, reason: "应用拒绝正常退出，请改用 TERM 终止")
            }
        case .terminate:
            try sendSignal(SIGTERM, pid: pid)
        case .kill:
            try sendSignal(SIGKILL, pid: pid)
        }
    }

    struct ResourceBaseline {
        let time: TimeInterval
        let cpuNanos: UInt64?
        let commandLine: String
    }

    func resourceSnapshot(for usage: PortUsage, previous: ResourceBaseline?) throws -> (ProcessResourceSnapshot, ResourceBaseline) {
        let pid = usage.pid
        if let expected = usage.processIdentity, processInspector.identity(pid: pid) != expected {
            throw PortManagerError.staleProcess("进程已退出或发生变化，请刷新。")
        }
        let now = ProcessInfo.processInfo.systemUptime
        // Read the command line only when opening. Subsequent samples stay in process.
        let psInfo = previous == nil ? try? runPS(pid: pid) : nil
        let task = Self.taskInfo(pid: pid)
        var bsd = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        let hasInfo = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, size) == size
        guard hasInfo || task != nil || psInfo != nil else {
            throw PortManagerError.commandFailed("无法读取进程")
        }
        var cpu = psInfo?.cpuPercent
        if let previous, let start = previous.cpuNanos, let end = task?.cpuNanos, end >= start, now > previous.time {
            cpu = Double(end - start) / (now - previous.time) / 1e7
        }
        let command = previous?.commandLine ?? psInfo?.commandLine ?? usage.command
        let seconds = max(0, Int(Date().timeIntervalSince1970) - Int(bsd.pbi_start_tvsec))
        let elapsed = String(format: "%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
        let states: [UInt32: String] = [1: "启动中", 2: "运行", 3: "休眠", 4: "已暂停", 5: "已退出"]
        let snapshot = ProcessResourceSnapshot(
            cpuPercent: cpu,
            residentMemoryBytes: task?.residentMemoryBytes,
            virtualMemoryBytes: task?.virtualMemoryBytes,
            threadCount: task?.threadCount,
            openFileCount: Self.openFileCount(pid: pid),
            parentPID: hasInfo ? Int32(exactly: bsd.pbi_ppid) : psInfo?.parentPID,
            state: states[bsd.pbi_status] ?? psInfo?.state ?? "",
            elapsedTime: hasInfo ? elapsed : psInfo?.elapsedTime ?? "",
            commandLine: command
        )
        return (snapshot, ResourceBaseline(time: now, cpuNanos: task?.cpuNanos, commandLine: command))
    }

    private func runLsof(arguments: [String]) throws -> String {
        let result = try commandRunner.run(
            executableURL: URL(fileURLWithPath: "/usr/sbin/lsof"),
            arguments: arguments,
            timeout: 20,
            outputLimit: 16 * 1_024 * 1_024
        )
        let output = String(decoding: result.stdout, as: UTF8.self)
        let errorOutput = String(decoding: result.stderr, as: UTF8.self)

        if result.exitCode != 0 && output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // lsof exits with 1 and no diagnostic when a filter matches no sockets.
            let message = errorOutput.trimmingCharacters(in: .whitespacesAndNewlines)
            if result.exitCode == 1 && message.isEmpty { return "" }
            throw PortManagerError.commandFailed(message.isEmpty ? "lsof 查询失败" : message)
        }
        return output
    }

    private func processStillOwnsEndpoint(_ usage: PortUsage) throws -> Bool {
        var arguments = ["-nP", "-a", "-p", "\(usage.pid)"]
        if usage.protocolName == "TCP" {
            arguments += ["-iTCP", "-sTCP:LISTEN", "-F", "pcLnP"]
        } else {
            arguments += ["-iUDP", "-F", "pcLnP"]
        }
        return parseLsofOutput(try runLsof(arguments: arguments)).contains {
            $0.pid == usage.pid
                && $0.protocolName == usage.protocolName
                && $0.port == usage.port
                && $0.endpoint == usage.endpoint
        }
    }

    private func sendSignal(_ signal: Int32, pid: Int32) throws {
        try signalSender.send(signal, to: pid)
    }

    private func runPS(pid: Int32) throws -> PSProcessInfo {
        let result = try commandRunner.run(
            executableURL: URL(fileURLWithPath: "/bin/ps"),
            arguments: ["-p", "\(pid)", "-o", "ppid=", "-o", "pcpu=", "-o", "stat=", "-o", "etime=", "-o", "command="],
            timeout: 10,
            outputLimit: 1 * 1_024 * 1_024
        )
        let output = String(decoding: result.stdout, as: UTF8.self)
        let errorOutput = String(decoding: result.stderr, as: UTF8.self)

        guard result.exitCode == 0 else {
            throw PortManagerError.commandFailed(errorOutput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "ps 查询失败" : errorOutput)
        }

        guard let line = output.split(separator: "\n", omittingEmptySubsequences: true).first else {
            throw PortManagerError.commandFailed("进程 \(pid) 不存在或已退出")
        }

        let fields = line.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: true)
        guard fields.count >= 4 else {
            throw PortManagerError.commandFailed("ps 输出格式无法解析")
        }

        return PSProcessInfo(
            parentPID: Int32(String(fields[0])),
            cpuPercent: Double(String(fields[1])),
            state: String(fields[2]),
            elapsedTime: String(fields[3]),
            commandLine: fields.count >= 5 ? String(fields[4]) : ""
        )
    }

    private static func openFileCount(pid: Int32) -> Int? {
        let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0, size <= 1_048_576 else { return nil }
        let storage = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<proc_fdinfo>.alignment)
        defer { storage.deallocate() }
        let result = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, storage, size)
        guard result > 0, result < size else { return nil }
        return Int(result) / MemoryLayout<proc_fdinfo>.stride
    }

    private func parseLsofOutput(_ output: String) -> [PortUsage] {
        var currentPID: Int32?
        var currentCommand = ""
        var currentUser = ""
        var currentProtocol = ""
        var results: [PortUsage] = []
        var seenIDs = Set<String>()
        // A single proxy or container runtime can own thousands of endpoints.
        // Scope the lookup to this scan so a reused PID never inherits old data.
        var processes: [Int32: (name: String?, bundle: String?, path: String, identity: PortProcessIdentity?)] = [:]

        for rawLine in output.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let field = rawLine.first else { continue }
            let value = String(rawLine.dropFirst())
            switch field {
            case "p":
                currentPID = Int32(value)
                currentCommand = ""
                currentUser = ""
                currentProtocol = ""
            case "c":
                currentCommand = value
            case "L":
                currentUser = value
            case "P":
                currentProtocol = value.uppercased()
            case "n":
                guard let pid = currentPID, let parsedEndpoint = PortEndpointParser.parse(value) else {
                    continue
                }
                let protocolName = currentProtocol.isEmpty ? PortEndpointParser.inferredProtocol(from: value) : currentProtocol
                guard protocolName != "UDP" || !parsedEndpoint.hasRemoteEndpoint else { continue }
                let endpoint = parsedEndpoint.localDescription
                let port = parsedEndpoint.localPort
                let id = "\(pid)-\(protocolName)-\(endpoint)"
                guard !seenIDs.contains(id) else {
                    continue
                }
                seenIDs.insert(id)

                if processes[pid] == nil {
                    let app = NSRunningApplication(processIdentifier: pid)
                    let identity = processInspector.identity(pid: pid)
                    processes[pid] = (app?.localizedName, app?.bundleURL?.path,
                                      identity?.executablePath ?? Self.executablePath(pid: pid), identity)
                }
                guard let process = processes[pid] else { continue }
                results.append(PortUsage(
                    port: port,
                    protocolName: protocolName,
                    endpoint: endpoint,
                    pid: pid,
                    command: currentCommand,
                    user: currentUser,
                    executablePath: process.path,
                    bundlePath: process.bundle,
                    processIdentity: process.identity,
                    localizedName: process.name
                ))
            default:
                continue
            }
        }

        return results
    }

    static func executablePath(pid: Int32) -> String {
        var buffer = [CChar](repeating: 0, count: 4096)
        let result = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard result > 0 else {
            return ""
        }
        return String(cString: buffer)
    }

    static func taskInfo(pid: Int32) -> TaskProcessInfo? {
        var info = proc_taskinfo()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: UInt8.self, capacity: MemoryLayout<proc_taskinfo>.size) { rebound in
                proc_pidinfo(pid, PROC_PIDTASKINFO, 0, rebound, Int32(MemoryLayout<proc_taskinfo>.size))
            }
        }
        guard result == MemoryLayout<proc_taskinfo>.size else {
            return nil
        }
        return TaskProcessInfo(
            residentMemoryBytes: info.pti_resident_size,
            virtualMemoryBytes: info.pti_virtual_size,
            cpuNanos: info.pti_total_user + info.pti_total_system,
            threadCount: Int(info.pti_threadnum)
        )
    }
}

private struct PSProcessInfo {
    let parentPID: Int32?
    let cpuPercent: Double?
    let state: String
    let elapsedTime: String
    let commandLine: String
}

struct TaskProcessInfo {
    let residentMemoryBytes: UInt64
    let virtualMemoryBytes: UInt64
    let cpuNanos: UInt64
    let threadCount: Int
}
