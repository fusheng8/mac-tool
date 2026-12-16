import Foundation

protocol CommandRunning: Sendable {
    func run(executable: URL, arguments: [String], timeout: TimeInterval, environment: [String: String]) throws -> CommandOutput
}

extension CommandRunning {
    func run(executable: URL, arguments: [String], timeout: TimeInterval) throws -> CommandOutput {
        try run(executable: executable, arguments: arguments, timeout: timeout, environment: [:])
    }
}

struct CommandOutput {
    let exitCode: Int32
    let stdout: String
    let stderr: String
}

struct ProcessCommandRunner: CommandRunning {
    func run(executable: URL, arguments: [String], timeout: TimeInterval, environment: [String: String] = [:]) throws -> CommandOutput {
        do {
            let result = try BoundedCommandRunner().run(executableURL: executable, arguments: arguments,
                                                        environment: environment, timeout: timeout)
            return CommandOutput(exitCode: result.status, stdout: result.stdoutString, stderr: result.stderrString)
        } catch {
            throw ApplicationUninstallerError.commandFailed("\(executable.lastPathComponent)：\(error.localizedDescription)")
        }
    }
}
