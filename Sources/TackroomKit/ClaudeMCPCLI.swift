import Foundation
import Darwin

protocol ClaudeMCPCLI: Sendable {
    var isAvailable: Bool { get }
    func checkWriteSupport() throws
    func add(_ name: String, json: Data) throws
    func remove(_ name: String) throws
}

extension ClaudeMCPCLI {
    func checkWriteSupport() throws {
        guard isAvailable else { throw MCPWriteIssue.missingClaude }
    }
}

struct LocalClaudeMCPCLI: ClaudeMCPCLI {
    let home: URL
    let inherited: [String: String]

    init(home: URL = Paths.home, environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.home = home
        inherited = environment
    }

    var executable: String? {
        if let found = MCPLauncher.resolve("claude", path: inherited["PATH"] ?? "") { return found }
        let candidates = [".local/bin/claude", ".claude/local/claude"].map { home.appendingPathComponent($0).path }
        if let found = candidates.first(where: { MCPLauncher.resolve($0, path: "") != nil }) { return found }
        let pattern = home.appendingPathComponent("Library/Application Support/Claude/claude-code/*/*/claude.app/Contents/MacOS/claude").path
        return Paths.glob(pattern).filter { MCPLauncher.resolve($0, path: "") != nil }.max { first, second in
            let older = (try? FileManager.default.attributesOfItem(atPath: first)[.modificationDate] as? Date) ?? .distantPast
            let newer = (try? FileManager.default.attributesOfItem(atPath: second)[.modificationDate] as? Date) ?? .distantPast
            return older == newer ? first.compare(second, options: .numeric) == .orderedAscending : older < newer
        }
    }

    var environment: [String: String] {
        var clean = ["HOME": home.path, "PATH": inherited["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"]
        if Paths.standInHome(in: inherited) != nil {
            clean["CLAUDE_CONFIG_DIR"] = home.path
            clean["CFFIXED_USER_HOME"] = home.path
            clean["TMPDIR"] = home.path
            clean["DISABLE_AUTOUPDATER"] = "1"
            clean["DISABLE_TELEMETRY"] = "1"
        }
        return clean
    }

    var isAvailable: Bool { executable != nil }

    func checkWriteSupport() throws {
        _ = try writableExecutable()
    }

    private final class SupportCache: @unchecked Sendable {
        struct Entry {
            let target: String
            let modified: Date
            let size: UInt64
            let supportsStdin: Bool
        }

        let lock = NSLock()
        var entries: [String: Entry] = [:]
    }

    private static let support = SupportCache()

    private func writableExecutable() throws -> String {
        guard let executable else { throw MCPWriteIssue.missingClaude }
        guard let target = Paths.realpath(executable),
              let attributes = try? FileManager.default.attributesOfItem(atPath: target),
              let modified = attributes[.modificationDate] as? Date,
              let size = attributes[.size] as? NSNumber else { throw MCPWriteIssue.oldClaude }
        let supports = Self.support.lock.withLock {
            if let cached = Self.support.entries[executable],
               cached.target == target, cached.modified == modified, cached.size == size.uint64Value {
                return cached.supportsStdin
            }
            let supported = probeStdin(executable)
            Self.support.entries[executable] = .init(target: target, modified: modified, size: size.uint64Value,
                                                     supportsStdin: supported)
            return supported
        }
        guard supports else { throw MCPWriteIssue.oldClaude }
        return executable
    }

    private func process(_ executable: String, arguments: [String]) -> Process {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: executable)
        child.arguments = arguments
        child.environment = environment
        child.currentDirectoryURL = home
        return child
    }

    private final class HelpOutput: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()

        func append(_ chunk: Data) {
            lock.withLock { data.append(chunk.prefix(max(0, 32_768 - data.count))) }
        }

        var text: String { lock.withLock { String(decoding: data, as: UTF8.self) } }
    }

    private func probeStdin(_ executable: String) -> Bool {
        let child = process(executable, arguments: ["mcp", "add-json", "--help"])
        let output = Pipe()
        child.standardOutput = output
        child.standardError = output
        child.standardInput = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        child.terminationHandler = { _ in finished.signal() }
        do { try child.run() } catch { return false }
        let drained = DispatchSemaphore(value: 0)
        let help = HelpOutput()
        Thread.detachNewThread {
            while let chunk = try? output.fileHandleForReading.read(upToCount: 4_096), !chunk.isEmpty {
                help.append(chunk)
            }
            drained.signal()
        }
        if finished.wait(timeout: .now() + 3) == .timedOut {
            if child.isRunning { kill(child.processIdentifier, SIGKILL) }
            return false
        }
        guard child.terminationStatus == 0, drained.wait(timeout: .now() + 1) == .success else { return false }
        return help.text.range(of: #"(?i)\bstdin\b|\bstandard input\b|(?<!\S)["'‘“]?-["'’”]?(?!\S)"#,
                               options: .regularExpression) != nil
    }

    func add(_ name: String, json: Data) throws {
        try run("add-json", name: name, input: json)
    }

    func remove(_ name: String) throws {
        try run("remove", name: name, input: nil)
    }

    private func run(_ subcommand: String, name: String, input: Data?) throws {
        let executable = try writableExecutable()
        guard MCPDraft.validName(name) else { throw MCPWriteIssue.invalidName }
        let positional = (name.hasPrefix("-") ? ["--"] : []) + [name] + (input == nil ? [] : ["-"])
        let process = process(executable, arguments: ["mcp", subcommand, "-s", "user"] + positional)
        process.standardOutput = FileHandle.nullDevice
        let errors = Pipe()
        let stdin = Pipe()
        process.standardInput = input == nil ? FileHandle.nullDevice : stdin
        process.standardError = errors
        // Claude can quote configuration on stderr. Consume it without retaining any of its content.
        errors.fileHandleForReading.readabilityHandler = { handle in
            if handle.availableData.isEmpty { handle.readabilityHandler = nil }
        }
        defer { errors.fileHandleForReading.readabilityHandler = nil }
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        if input != nil, fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == -1 {
            throw MCPWriteIssue.claude
        }
        do { try process.run() } catch { throw MCPWriteIssue.claude }
        if let input {
            let writer = stdin.fileHandleForWriting
            Thread.detachNewThread {
                try? writer.write(contentsOf: input)
                try? writer.close()
            }
        }
        if finished.wait(timeout: .now() + 7) == .timedOut {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            throw MCPWriteIssue.claude
        }
        guard process.terminationStatus == 0 else { throw MCPWriteIssue.claude }
    }
}
