import Foundation
import Testing
@testable import TackroomKit

@Test func geminiTrustUsesTheConfiguredInputsInSettingsOrder() throws {
    let box = try Sandbox()
    defer { try? FileManager.default.removeItem(at: box.root) }
    let home = box.root.appendingPathComponent("home")
    try FileManager.default.createDirectory(at: home.appendingPathComponent(".gemini"), withIntermediateDirectories: true)
    let systemSettings = box.path("system-settings.json")
    let systemDefaults = box.path("system-defaults.json")
    let trustedFolders = box.path("trust.json")
    let environment = ["GEMINI_CLI_SYSTEM_SETTINGS_PATH": systemSettings,
                       "GEMINI_CLI_SYSTEM_DEFAULTS_PATH": systemDefaults,
                       "GEMINI_CLI_TRUSTED_FOLDERS_PATH": trustedFolders]
    let inputs = GeminiTrust.inputPaths(environment, home: home)
    #expect(inputs.settings == [systemSettings, box.path("home/.gemini/settings.json"), systemDefaults])
    #expect(inputs.trustedFolders == trustedFolders)

    let workspace = box.path("workspace")
    try FileManager.default.createDirectory(atPath: workspace, withIntermediateDirectories: true)
    let trustOff = #"{"security":{"folderTrust":{"enabled":false}}}"#
    let trustOn = #"{"security":{"folderTrust":{"enabled":true}}}"#
    try trustOff.write(toFile: systemDefaults, atomically: true, encoding: .utf8)
    #expect(GeminiTrust.allows(workspace, environment: environment, home: home))
    try trustOn.write(toFile: systemSettings, atomically: true, encoding: .utf8)
    #expect(!GeminiTrust.allows(workspace, environment: environment, home: home))
    try JSONEncoder().encode([workspace: "TRUST_FOLDER"]).write(to: URL(fileURLWithPath: trustedFolders))
    #expect(GeminiTrust.allows(workspace, environment: environment, home: home))
}
