import Foundation
import Testing
@testable import TackroomApp

@MainActor
struct AppUpdatesTests {
    @Test func isolatedChecksRequireExplicitOptIn() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".app")
        defer { try? FileManager.default.removeItem(at: root) }
        let contents = root.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let info = ["CFBundleIdentifier": "local.tackroom.app", "SUFeedURL": "https://example.invalid/appcast.xml"]
        try PropertyListEncoder().encode(info).write(to: contents.appendingPathComponent("Info.plist"))
        let app = try #require(Bundle(url: root))
        #expect(AppUpdates.enabled(bundle: app, isolated: false, verifying: false))
        #expect(!AppUpdates.enabled(bundle: app, isolated: true, verifying: false))
        #expect(AppUpdates.enabled(bundle: app, isolated: true, verifying: true))
        #expect(!AppUpdates.enabled(bundle: .main, isolated: true, verifying: true))
    }

    @Test func installationWaitsForAnActiveWrite() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = AppModel(home: root, adapters: [], defaults: nil)
        var installs = 0
        #expect(!AppUpdates.postponeIfWriting(model) { installs += 1 })
        model.isWriting = true
        #expect(AppUpdates.postponeIfWriting(model) { installs += 1 })
        try await Task.sleep(for: .milliseconds(250))
        #expect(installs == 0)
        model.isWriting = false
        for _ in 0..<60 where installs == 0 { try await Task.sleep(for: .milliseconds(50)) }
        #expect(installs == 1)
    }
}
