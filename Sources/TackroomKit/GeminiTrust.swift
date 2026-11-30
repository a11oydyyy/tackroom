import Foundation

public enum GeminiTrust {
    private static let userSettingsPath = ".gemini/settings.json"
    static let userSettingsFile = "~/" + userSettingsPath

    public static var watchedInputs: [String] {
        let inputs = inputPaths(ProcessInfo.processInfo.environment, home: Paths.home)
        return inputs.settings + [inputs.trustedFolders]
    }

    static func inputPaths(_ environment: [String: String], home: URL) -> (settings: [String], trustedFolders: String) {
        let system = "/Library/Application Support/GeminiCli"
        return ([environment["GEMINI_CLI_SYSTEM_SETTINGS_PATH"] ?? system + "/settings.json",
                 home.appendingPathComponent(userSettingsPath).path,
                 environment["GEMINI_CLI_SYSTEM_DEFAULTS_PATH"] ?? system + "/system-defaults.json"],
                environment["GEMINI_CLI_TRUSTED_FOLDERS_PATH"] ?? home.appendingPathComponent(".gemini/trustedFolders.json").path)
    }

    static func allows(_ workspace: String, environment: [String: String] = ProcessInfo.processInfo.environment,
                       home: URL = Paths.home) -> Bool {
        if environment["GEMINI_CLI_TRUST_WORKSPACE"] == "true" { return true }

        func json(_ path: String) -> [String: Any] {
            guard let data = FileManager.default.contents(atPath: path) else { return [:] }
            return (try? JSONSerialization.jsonObject(with: data, options: .json5Allowed)) as? [String: Any] ?? [:]
        }
        let inputs = inputPaths(environment, home: home)
        for file in inputs.settings {
            if let security = json(file)["security"] as? [String: Any],
               let trust = security["folderTrust"] as? [String: Any], let enabled = trust["enabled"] as? Bool {
                if !enabled { return true }
                break
            }
        }
        let directory = URL(fileURLWithPath: Paths.realpath(workspace) ?? workspace).standardizedFileURL.pathComponents.map { $0.lowercased() }
        let rules = json(inputs.trustedFolders)
        for path in rules.keys.sorted(by: { $0.utf16.count > $1.utf16.count }) {
            guard let value = rules[path] as? String, ["TRUST_FOLDER", "TRUST_PARENT", "DO_NOT_TRUST"].contains(value) else { continue }
            let root = value == "TRUST_PARENT" ? (path as NSString).deletingLastPathComponent : path
            if directory.starts(with: URL(fileURLWithPath: Paths.realpath(root) ?? root).standardizedFileURL.pathComponents.map { $0.lowercased() }) {
                return value != "DO_NOT_TRUST"
            }
        }
        return false
    }
}
