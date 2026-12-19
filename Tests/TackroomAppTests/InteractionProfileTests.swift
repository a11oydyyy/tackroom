import SwiftUI
import Testing
@testable import TackroomApp
@testable import TackroomKit

/// 只在手動量測時執行。統計主執行緒處理操作到同步排版完成的時間，不含螢幕合成。
@MainActor struct InteractionProfileTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TACKROOM_PROFILE_UI"] == "1"))
    func hiddenWindowInteractions() async throws {
        // 關閉隔離模式額外的欄寬診斷，避免每次拖曳多做一次量測。
        let motion = ProcessInfo.processInfo.environment["TACKROOM_PROFILE_MOTION"] == "1"
        if motion {
            UserDefaults.standard.register(defaults: ["tourMeter": true])
        }
        _ = NSApplication.shared
        let box = try AppTestSandbox()
        defer { box.remove() }
        try await Paths.$scopedHome.withValue(box.root) {
            let model = AppModel(home: box.root, adapters: [DefaultAdapters.claudeCode], defaults: nil)
            defer { model.watcher = nil; model.changeTask?.cancel(); model.usageTimer?.cancel() }
            let lines = (0..<240).map { i in
                i % 12 == 0 ? "## Section \(i)" : "- Step \(i) with **emphasis**, a `command` and a few more words."
            }
            for i in 0..<140 {
                let name = String(format: "library-%03d", i)
                let dir = box.url(".claude/skills/" + name)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let file = dir.appendingPathComponent("SKILL.md")
                let text = "---\nname: \(name)\ndescription: Sample \(i)\n---\n" + lines.prefix(60).joined(separator: "\n") + (i % 7 == 0 ? "\nneedle" : "")
                try text.write(to: file, atomically: true, encoding: .utf8)
            }
            model.welcomeShown = false
            model.hasScanned = true
            model.globalResults = Inventory.scan(adapters: model.adapters)
            for placement in model.globalResults.flatMap(\.placements) {
                let path = try #require(placement.copy.skillFile)
                model.skillText[path] = try String(contentsOfFile: path, encoding: .utf8)
            }
            let groups = model.groups(for: .overview)
            try #require(groups.count == 140)
            let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 1180, height: 760),
                                  styleMask: .borderless, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            let host = NSHostingView(rootView: ContentView().environmentObject(model).environmentObject(model.picks))
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(550))
            host.layoutSubtreeIfNeeded()
            if motion {
                try await profileMotion(model, groups: groups, host: host, window: window, lines: lines)
                #expect(!window.isVisible)
                return
            }
            @MainActor func measure(_ label: String, _ action: @MainActor (Int) -> Void) async throws {
                var values = [Double]()
                for i in 0..<14 {
                    let start = CACurrentMediaTime()
                    action(i)
                    host.layoutSubtreeIfNeeded()
                    let elapsed = (CACurrentMediaTime() - start) * 1000
                    if i >= 2 { values.append(elapsed) }
                    try await Task.sleep(for: .milliseconds(60))
                    host.layoutSubtreeIfNeeded()
                }
                values.sort()
                print("PERF \(label) median ms", (values[5]+values[6])/2, "max", values.last ?? 0)
            }
            try await measure("select") { model.pickOnly(groups[$0 % 7].name) }
            try await measure("sidebar") { _ in model.columns.sidebarShown.toggle() }
            try await measure("search") { model.searchText = $0.isMultiple(of: 2) ? "needle" : "need" }
            #expect(model.searchText == "need")
            #expect(model.skillText.count == 140)
            #expect(model.groups(for: .overview).count == 20)
            model.searchText = ""
            try await measure("filter") { model.listFilter = $0.isMultiple(of: 2) ? .manual : .all }
            try await measure("listModel") { _ in _ = model.visibleGroups(in: .overview) }
            // 測試已顯示的視窗有跟著查詢重排，避免把漏掉畫面更新誤判成提速。
            model.searchText = "library-119"
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(250))
            host.layoutSubtreeIfNeeded()
            #expect(model.selectedSkill == "library-119")
            model.listFilter = .manual
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(150))
            host.layoutSubtreeIfNeeded()
            #expect(model.selectedSkill == nil)
            let article = NSHostingView(rootView: ProfileArticle(lines: Array(lines.prefix(60)), expanded: false))
            window.contentView = article
            article.layoutSubtreeIfNeeded()
            try await measure("expand") { _ in
                article.rootView = ProfileArticle(lines: lines, expanded: true)
                article.layoutSubtreeIfNeeded()
                article.rootView = ProfileArticle(lines: Array(lines.prefix(60)), expanded: false)
                article.layoutSubtreeIfNeeded()
            }
            let jump = NSHostingView(rootView: HeadingJump(lines: lines))
            window.contentView = jump
            jump.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(600))
            jump.layoutSubtreeIfNeeded()
            @MainActor func reader(in view: NSView) -> ReadingTextView? {
                if let text = view as? ReadingTextView { return text }
                for child in view.subviews {
                    if let text = reader(in: child) { return text }
                }
                return nil
            }
            let text = try #require(reader(in: jump))
            let layout = try #require(text.layoutManager)
            let target = (text.string as NSString).range(of: "Section 192")
            try #require(target.location != NSNotFound)
            let glyph = layout.glyphIndexForCharacter(at: target.location)
            let y = layout.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil).minY
            let distance = y + text.textContainerOrigin.y - text.visibleRect.minY
            #expect((0...100).contains(distance), "目標標題距離可視區頂端 \(distance) pt")
            try capture(jump, as: "heading.png")

            // 原地還原不會改變檔名或選取，已顯示的正文仍須更新。
            let path = box.url(".claude/skills/library-000")
            let file = path.appendingPathComponent("SKILL.md")
            @MainActor func document() -> some View {
                SkillDocument(copyPath: path.path, folder: path.path, entryFile: file.path,
                              revision: Scanner.hashFolder(path.path).0)
                    .environmentObject(model)
                    .frame(width: 390)
            }
            let receipt = NSHostingView(rootView: document())
            window.contentView = receipt
            @MainActor func displays(_ phrase: String) async throws -> Bool {
                for _ in 0..<100 {
                    receipt.layoutSubtreeIfNeeded()
                    if reader(in: receipt)?.string.contains(phrase) == true { return true }
                    try await Task.sleep(for: .milliseconds(20))
                }
                return false
            }
            #expect(try await displays("Section 0"))
            try "# Restored content".write(to: file, atomically: true, encoding: .utf8)
            receipt.rootView = document()
            #expect(try await displays("Restored content"))
            #expect(reader(in: receipt)?.string.contains("Section 0") == false)
            #expect(!window.isVisible)
        }
    }
}

private struct ProfileArticle: View {
    let lines: [String]
    let expanded: Bool
    var width: CGFloat = 390
    var anchorsChanged: ([ReadingAnchor]) -> Void = { _ in }
    var body: some View {
        ScrollView {
            ReadingText(lines: lines, numbered: true, anchorsChanged: anchorsChanged)
                .frame(width: width)
        }
    }
}

private struct HeadingJump: View {
    let lines: [String]
    @State private var expanded = false

    var body: some View {
        ScrollViewReader { proxy in
            ProfileArticle(lines: expanded ? lines : Array(lines.prefix(60)), expanded: expanded, anchorsChanged: { anchors in
                if anchors.contains(where: { $0.id == "L192" }) {
                    proxy.scrollTo("L192", anchor: .top)
                }
            })
                .task {
                    try? await Task.sleep(for: .milliseconds(80))
                    expanded = true
                }
        }
    }
}

extension InteractionProfileTests {
    private func capture(_ view: NSView, as name: String) throws {
        guard let dir = ProcessInfo.processInfo.environment["TACKROOM_PROFILE_CAPTURE"] else { return }
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
    }

    /// 連續輸入間只讓出約 8 ms。同步排版與主執行緒恢復執行的延遲分開計算。
    private func profileMotion(_ model: AppModel, groups: [SkillGroup], host: NSView,
                               window: NSWindow, lines: [String]) async throws {
        @MainActor func panes(_ view: NSView) -> [NSScrollView] {
            if let scroll = view as? NSScrollView { return [scroll] }
            return view.subviews.flatMap { panes($0) }
        }
        @MainActor func sample(_ name: String, view: NSView, count: Int = 60,
                               _ action: @MainActor (Int) -> Void) async throws {
            var work = [Double](), delays = [Double]()
            for i in 0..<(count + 6) {
                let start = CACurrentMediaTime()
                action(i)
                view.layoutSubtreeIfNeeded()
                let end = CACurrentMediaTime()
                try await Task.sleep(for: .milliseconds(8))
                let resumed = CACurrentMediaTime()
                if i >= 6 {
                    work.append((end - start) * 1000)
                    delays.append(max(0, (resumed - end) * 1000 - 8))
                }
            }
            work.sort()
            delays.sort()
            let mid = count / 2, p95 = (count * 95 + 99) / 100 - 1
            print("PERF \(name) median ms", (work[mid-1]+work[mid])/2, "p95", work[p95],
                  "max", work[count-1], "delay-p95", delays[p95])
            try await Task.sleep(for: .milliseconds(480))
            view.layoutSubtreeIfNeeded()
        }
        @MainActor func sweep(_ pane: NSScrollView, in view: NSView, name: String) async throws {
            let doc = try #require(pane.documentView)
            try #require(doc.bounds.height > 5000)
            try await sample(name, view: view) { i in
                doc.scroll(NSPoint(x: 0, y: (i+1) * 62))
            }
            #expect(pane.documentVisibleRect.minY > 3500)
            try await sample(name + "Back", view: view) { i in
                doc.scroll(NSPoint(x: 0, y: (65-i) * 62))
            }
            #expect(pane.documentVisibleRect.minY < 2)
        }
        let list = try #require(panes(host).first { ($0.documentView?.bounds.height ?? 0) > 8000 })
        try await sweep(list, in: host, name: "scroll")
        try await sample("rapid", view: host) { i in
            withAnimation(Theme.selection) { model.pickOnly(groups[i % 7].name) }
        }
        #expect(model.selectedSkill == groups[65 % 7].name)
        try await sample("resize", view: host) { i in
            model.columns.listWidth = 392 + CGFloat(i <= 32 ? i : 65-i) * 3
        }
        #expect(model.columns.listColumnWidth == 392)
        try await sample("reverse", view: host, count: 20) { _ in
            withAnimation(Theme.spring) { model.columns.sidebarShown.toggle() }
        }
        #expect(model.columns.sidebarShown)
        #expect(model.selectedSkill == "library-002")
        try capture(host, as: "motion.png")
        let short = NSHostingView(rootView: ProfileArticle(lines: Array(lines.prefix(60)), expanded: false))
        window.contentView = short
        short.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(480))
        short.layoutSubtreeIfNeeded()
        try await sample("reflow", view: short, count: 30) { i in
            short.rootView = ProfileArticle(lines: Array(lines.prefix(60)), expanded: false, width: CGFloat(390 + 3*i))
        }
        let article = NSHostingView(rootView: ProfileArticle(lines: lines, expanded: true))
        window.contentView = article
        article.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(250))
        let scroll = try #require(panes(article).first)
        try await sweep(scroll, in: article, name: "article")
    }
}
