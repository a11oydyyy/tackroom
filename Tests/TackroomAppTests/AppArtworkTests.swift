import AppKit
import Testing
@testable import TackroomApp

@MainActor struct AppArtworkTests {
    @Test func sidebarLoadsTheAppIconAlongsideAgentArtwork() throws {
        let icon = try #require(AppArtwork.icon)
        #expect(icon.isValid)
        #expect(icon.size.width == icon.size.height)
        #expect(AgentIcons.bundled("codex")?.isValid == true)
    }

    @Test func menuBarUsesATemplateUntilHighlighted() {
        let normal = MenuBarIcon.image(attention: false)
        let highlighted = MenuBarIcon.image(attention: false, hot: true)
        #expect(normal.isTemplate && !highlighted.isTemplate)
        #expect(normal.size == NSSize(width: 22, height: 18))
        #expect(highlighted.size == normal.size)
        #expect(normal.tiffRepresentation != nil)
        #expect(highlighted.tiffRepresentation != nil)
    }
}
