import Foundation
import Security
import CryptoKit
import Darwin

public struct MCPLaunch: Codable, Sendable, Equatable {
    public let command: String
    public let args: [String]
    public let env: [String: String]
    public let searchPath: String?
    let originalCommand: String?

    public init(command: String, args: [String], env: [String: String], searchPath: String? = nil) {
        self.init(command: command, args: args, env: env, searchPath: searchPath, originalCommand: nil)
    }

    init(command: String, args: [String], env: [String: String], searchPath: String?, originalCommand: String?) {
        self.command = command
        self.originalCommand = originalCommand
        self.args = args
        self.env = env
        self.searchPath = searchPath
    }

    var fingerprint: String {
        let args = Secrets.cleanArgs(args).0
        let command = Secrets.hasSensitiveValue(command) ? "•••" : command
        let original = originalCommand.map { Secrets.hasSensitiveValue($0) ? "•••" : $0 }
        let shape = Self(command: command, args: args, env: env.mapValues { _ in "•••" }, searchPath: searchPath, originalCommand: original)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return MCPFingerprint.hash((try? encoder.encode(shape)) ?? Data())
    }

    var isExecutable: Bool {
        !command.isEmpty && !command.utf8.contains(0)
            && args.allSatisfy { !$0.utf8.contains(0) }
            && env.allSatisfy { !$0.key.isEmpty && !$0.key.contains("=") && !$0.key.utf8.contains(0) && !$0.value.utf8.contains(0) }
    }
}

enum MCPFingerprint {
    static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
}

protocol SecretStore: Sendable {
    func put(_ id: String, _ launch: MCPLaunch) throws
    func get(_ id: String) throws -> MCPLaunch?
}

struct KeychainSecretStore: SecretStore {
    private let home: URL
    private let allowInteraction: Bool
    private let isolated: Bool
    private static let service = "Tackroom MCP"

    init(allowInteraction: Bool = true) {
        let home = Paths.home
        self.init(home: home, isolated: Paths.isStandInHome(home), allowInteraction: allowInteraction)
    }

    init(home: URL, isolated: Bool, allowInteraction: Bool = true) {
        self.home = home
        self.isolated = isolated
        self.allowInteraction = allowInteraction
    }

    private func keychain(create: Bool) throws -> SecKeychain? {
        let path = home.appendingPathComponent(isolated ? ".tackroom/mcp-test.keychain-db" : "Library/Keychains/login.keychain-db")
        var keychain: SecKeychain?
        if !allowInteraction && SecKeychainSetUserInteractionAllowed(false) != errSecSuccess { throw MCPWriteIssue.keychain }
        if !isolated {
            guard SecKeychainOpen(path.path, &keychain) == errSecSuccess, let keychain else { throw MCPWriteIssue.keychain }
            if !allowInteraction {
                var status: SecKeychainStatus = 0
                guard SecKeychainGetStatus(keychain, &status) == errSecSuccess, status & UInt32(kSecUnlockStateStatus) != 0 else {
                    throw MCPWriteIssue.keychain
                }
            }
            return keychain
        }

        let file = try MCPConfigFile(url: path, home: home)
        guard file.url.path.hasPrefix(Paths.resolveAllowingMissing(home).path + "/"),
              (try? FileManager.default.destinationOfSymbolicLink(atPath: path.path)) == nil else { throw MCPWriteIssue.keychain }
        let exists = file.data != nil
        guard exists || create else { return nil }
        // This password protects only the disposable isolated keychain.
        let password = Data("Tackroom isolated test keychain".utf8)
        if !exists { try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true) }
        let status = password.withUnsafeBytes { bytes -> OSStatus in
            if exists { return SecKeychainOpen(path.path, &keychain) }
            let created = SecKeychainCreate(path.path, UInt32(bytes.count), bytes.baseAddress, false, nil, &keychain)
            if created == errSecDuplicateKeychain { return SecKeychainOpen(path.path, &keychain) }
            return created
        }
        guard status == errSecSuccess, let keychain, password.withUnsafeBytes({
            SecKeychainUnlock(keychain, UInt32($0.count), $0.baseAddress, true)
        }) == errSecSuccess else { throw MCPWriteIssue.keychain }
        return keychain
    }

    private func query(_ id: String, in keychain: SecKeychain) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service,
         kSecAttrAccount as String: id, kSecMatchSearchList as String: [keychain]]
    }

    func put(_ id: String, _ launch: MCPLaunch) throws {
        guard MCPLauncher.validID(id), let keychain = try keychain(create: true) else { throw MCPWriteIssue.keychain }
        let data = try JSONEncoder().encode(launch)
        let match = query(id, in: keychain)
        var attributes = match
        attributes.removeValue(forKey: kSecMatchSearchList as String)
        attributes[kSecUseKeychain as String] = keychain
        attributes[kSecValueData as String] = data
        var trusted: [SecTrustedApplication] = []
        var application: SecTrustedApplication?
        if SecTrustedApplicationCreateFromPath(nil, &application) == errSecSuccess, let application {
            trusted.append(application)
        }
        let launcherPath = MCPLauncher.url(home: home).path
        var launcher: SecTrustedApplication?
        if SecTrustedApplicationCreateFromPath(launcherPath, &launcher) == errSecSuccess, let launcher {
            trusted.append(launcher)
        }
        if !trusted.isEmpty {
            var access: SecAccess?
            guard SecAccessCreate(Self.service as CFString, trusted as CFArray, &access) == errSecSuccess, let access else {
                throw MCPWriteIssue.keychain
            }
            attributes[kSecAttrAccess as String] = access
        }
        let status = SecItemAdd(attributes as CFDictionary, nil)
        if status == errSecDuplicateItem, try get(id) == launch { return }
        guard status == errSecSuccess else { throw MCPWriteIssue.keychain }
    }

    func get(_ id: String) throws -> MCPLaunch? {
        guard MCPLauncher.validID(id), let keychain = try keychain(create: false) else { return nil }
        var attributes = query(id, in: keychain)
        attributes[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let launch = try? JSONDecoder().decode(MCPLaunch.self, from: data) else { throw MCPWriteIssue.keychain }
        return launch
    }

    func deleteTestItem(_ id: String) throws {
        guard isolated, MCPLauncher.validID(id), let keychain = try keychain(create: false) else { return }
        let status = SecItemDelete(query(id, in: keychain) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw MCPWriteIssue.keychain }
    }
}

public enum MCPLauncher {
    public static func url(home: URL = Paths.home) -> URL { home.appendingPathComponent(".tackroom/bin/tackroom") }

    static func validID(_ id: String) -> Bool { UUID(uuidString: id)?.uuidString.lowercased() == id }

    public static func refresh(from executable: URL, home: URL = Paths.home) throws {
        let target = url(home: home)
        let payload = try Data(contentsOf: executable)
        let file = try MCPConfigFile(url: target, home: home)
        if payload == file.data, FileManager.default.isExecutableFile(atPath: target.path) { return }
        let parent = target.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let staged = parent.appendingPathComponent(".tackroom-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: staged) }
        try payload.write(to: staged, options: .withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: staged.path)
        guard AtomicRename.replace.move(staged.path, to: target.path) == 0 else { throw MCPWriteIssue.io }
    }

    public static func run(_ id: String) throws -> Never {
        try run(id, store: KeychainSecretStore(allowInteraction: false))
    }

    static func run(_ id: String, store: any SecretStore) throws -> Never {
        guard validID(id), let launch = try store.get(id) else { throw MCPWriteIssue.missingSecret }
        let inherited = ProcessInfo.processInfo.environment
        let home = Paths.home
        var environment = try launchEnvironment(launch, inherited: inherited)
        if Paths.standInHome(in: inherited) != nil {
            var template = Array(home.appendingPathComponent(".tackroom-mcp-tmp.XXXXXX").path.utf8CString)
            guard mkdtemp(&template) != nil else { throw MCPWriteIssue.launcher }
            environment["HOME"] = home.path
            environment["CFFIXED_USER_HOME"] = home.path
            environment["TMPDIR"] = String(decoding: template.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
        }
        var arguments = [UnsafeMutablePointer<CChar>?]()
        var variables = [UnsafeMutablePointer<CChar>?]()
        defer {
            arguments.forEach { free($0) }
            variables.forEach { free($0) }
        }
        for argument in [launch.command] + launch.args {
            guard let buffer = strdup(argument) else { throw MCPWriteIssue.launcher }
            arguments.append(buffer)
        }
        for (key, value) in environment {
            guard let buffer = strdup(key + "=" + value) else { throw MCPWriteIssue.launcher }
            variables.append(buffer)
        }
        arguments.append(nil)
        variables.append(nil)
        guard chdir(home.path) == 0 else { throw MCPWriteIssue.launcher }
        _ = execve(launch.command, &arguments, &variables)
        throw MCPWriteIssue.launcher
    }

    public static func errorMessage(_ error: Error) -> String {
        switch error as? MCPWriteIssue {
        case .legacyLaunch?, .relativeKeyedArgument?, .keyedLoaderOption?:
            return error.localizedDescription
        default: return L("無法讀取或執行 MCP 啟動設定。")
        }
    }

    private static let inheritedNames: Set<String> = [
        "HOME", "USER", "LOGNAME", "SHELL", "TMPDIR", "LANG", "TERM", "TZ", "__CF_USER_TEXT_ENCODING",
        "HTTP_PROXY", "HTTPS_PROXY", "NO_PROXY", "ALL_PROXY", "http_proxy", "https_proxy", "no_proxy", "all_proxy"
    ]

    private static let scriptSuffixes = [".py", ".js", ".mjs", ".cjs", ".ts", ".rb", ".sh", ".pl", ".php", ".jar"]
    private static let loaderNames: Set<String> = [
        "NODE_OPTIONS", "NODE_PATH", "PYTHONPATH", "PYTHONSTARTUP", "PYTHONHOME", "RUBYOPT", "RUBYLIB",
        "PERL5OPT", "PERL5LIB", "BASH_ENV", "ENV", "JAVA_TOOL_OPTIONS", "_JAVA_OPTIONS", "JDK_JAVA_OPTIONS", "CLASSPATH"
    ]

    private static func checkKeyedOptions(_ launch: MCPLaunch) throws {
        // Paths the working directory decides; package names (`@scope/name`) and addresses are fine.
        if launch.args.contains(where: { raw in
            var argument = raw.lowercased()
            if argument.hasPrefix("-"), let eq = argument.firstIndex(of: "=") { argument = String(argument[argument.index(after: eq)...]) }
            if argument.hasPrefix("/") || argument.hasPrefix("@") || argument.hasPrefix("-") || argument.contains("://") { return false }
            return argument.hasPrefix("~") || argument.contains("/") || scriptSuffixes.contains(where: argument.hasSuffix)
        }) {
            throw MCPWriteIssue.relativeKeyedArgument
        }
        if let name = launch.env.keys.sorted().first(where: {
            loaderNames.contains($0) || $0.hasPrefix("DYLD_") || $0.hasPrefix("LD_")
        }) {
            throw MCPWriteIssue.keyedLoaderOption(name)
        }
    }

    static func pinKeyed(_ launch: MCPLaunch, home: URL) throws -> MCPLaunch {
        try checkKeyedOptions(launch)
        return try pin(launch, home: home)
    }

    static func launchEnvironment(_ launch: MCPLaunch, inherited: [String: String]) throws -> [String: String] {
        guard launch.command.hasPrefix("/"), let searchPath = launch.searchPath else { throw MCPWriteIssue.legacyLaunch }
        guard launch.isExecutable, !searchPath.utf8.contains(0),
              !Secrets.hasSensitiveValue(launch.command),
              Secrets.cleanArgs(launch.args).1.isEmpty else { throw MCPWriteIssue.launcher }
        try checkKeyedOptions(launch)
        var environment = inherited.filter {
            inheritedNames.contains($0.key) || $0.key.hasPrefix("LC_")
        }
        environment.merge(launch.env) { _, reviewed in reviewed }
        environment["PATH"] = searchPath
        return environment
    }

    static func pin(_ launch: MCPLaunch, home: URL, appPath: String = ProcessInfo.processInfo.environment["PATH"] ?? "") throws -> MCPLaunch {
        let fixed = ["/opt/homebrew/bin", "/usr/local/bin", home.appendingPathComponent(".local/bin").path,
                     "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        let lookup = fixed + appPath.split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
        guard let command = resolve(launch.command, path: lookup.joined(separator: ":")) else {
            throw MCPWriteIssue.missingExecutable(launch.command)
        }
        guard !Secrets.hasSensitiveValue(command) else { throw MCPWriteIssue.launcher }
        let path = ([URL(fileURLWithPath: command).deletingLastPathComponent().path] + fixed)
            .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.joined(separator: ":")
        return MCPLaunch(command: command, args: launch.args, env: launch.env, searchPath: path)
    }

    static func resolve(_ command: String, path: String) -> String? {
        let candidates: [String]
        if command.hasPrefix("/") { candidates = [command] }
        else if command.contains("/") { return nil }
        else {
            candidates = path.split(separator: ":", omittingEmptySubsequences: false).map {
                $0.isEmpty ? "./" + command : String($0) + "/" + command
            }
        }
        return candidates.first {
            FileManager.default.isExecutableFile(atPath: $0) &&
                (try? FileManager.default.attributesOfItem(atPath: URL(fileURLWithPath: $0).resolvingSymlinksInPath().path)[.type]
                    as? FileAttributeType) == .typeRegular
        }
    }
}
