import Foundation
import Testing
@testable import TackroomKit

@Suite struct DiagnosticsTests {
    @Test func reportHasCountsButNoNamesOrHome() throws {
        let t = try OpsBox()
        try t.box.skill(".codex/skills", "secret-project-helper")
        let results = Inventory.scan(adapters: t.adapters, codexDisabled: [])
        let text = Diagnostics.report(results: results, managed: 0, updates: 0, drifted: 0, projects: 0, mcp: [],
                                      pendingRequests: 0, appVersion: "test")
        #expect(text.contains("Codex [codex]"))
        #expect(text.contains("skills: 1"))
        #expect(!text.contains("secret-project-helper"))
        #expect(!text.contains(NSUserName()) || NSUserName().count <= 2)
        #expect(Diagnostics.scrub(Paths.home.path + "/x") == "~/x")
    }
}
