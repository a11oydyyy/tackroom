import SwiftUI
import Testing
@testable import TackroomApp

@MainActor struct SidebarToggleTests {
    @Test func columnWidthsFollowTheAvailableSpace() {
        let columns = ColumnLayout(defaults: nil)
        columns.windowWidth = 900
        #expect(columns.listColumnWidth == 300)
        columns.sidebarShown = false
        #expect(columns.listColumnWidth == 392)
        columns.listWidth = 540
        #expect(columns.listColumnWidth == 520)
        columns.windowWidth = 1200
        columns.sidebarShown = true
        #expect(columns.listColumnWidth == 540)
    }

    @Test func repeatedClicksStayOnOneTitlebarTarget() async throws {
        _ = NSApplication.shared
        let box = try AppTestSandbox()
        defer { box.remove() }
        let model = AppModel(home: box.root, adapters: [], defaults: nil)
        model.selection = .updates
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 540),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.identifier = .init("main-sidebar-test")
        AppDelegate.configureWindow(window)
        let host = NSHostingView(rootView: ContentView().environmentObject(model).environmentObject(model.picks))
        window.contentView = host
        let bar = try #require(window.standardWindowButton(.closeButton)?.superview)
        let barParent = try #require(bar.superview)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(35))
        host.layoutSubtreeIfNeeded()
        let target = try #require(bar.subviews.first { $0 is TitlebarClickArea.ClickView })
        let point = target.convert(NSPoint(x: target.bounds.midX, y: target.bounds.midY), to: nil)

        func event(_ type: NSEvent.EventType, at location: NSPoint, count: Int) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                                           timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil,
                                           eventNumber: count, clickCount: count, pressure: 1))
        }
        for n in 1...10 {
            let hit = try #require(bar.hitTest(barParent.convert(point, from: nil)))
            try #require(hit === target)
            hit.mouseDown(with: try event(.leftMouseDown, at: point, count: n))
            hit.mouseUp(with: try event(.leftMouseUp, at: point, count: n))
            let shown = model.columns.sidebarShown
            #expect(shown == n.isMultiple(of: 2))
            host.layoutSubtreeIfNeeded()
            if n == 9 {
                try await Task.sleep(for: .milliseconds(500))
                host.layoutSubtreeIfNeeded()
            } else if n.isMultiple(of: 2) {
                try await Task.sleep(for: .milliseconds(30))
            }
        }
        target.mouseDown(with: try event(.leftMouseDown, at: point, count: 1))
        target.mouseUp(with: try event(.leftMouseUp, at: .zero, count: 1))
        #expect(model.columns.sidebarShown)
        model.columns.sidebarWidth += 40
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        host.layoutSubtreeIfNeeded()
        let moved = target.convert(NSPoint(x: target.bounds.midX, y: target.bounds.midY), to: nil)
        #expect(abs(moved.x - point.x - 40) < 1)
        #expect(bar.subviews.count { $0 is TitlebarClickArea.ClickView } == 1)
        #expect(!window.isVisible)
    }
}
