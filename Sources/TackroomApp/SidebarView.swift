import SwiftUI
import UniformTypeIdentifiers
import TackroomKit

enum SidebarSection: String, CaseIterable {
    case browse, projects, agents, tags

    var title: String {
        switch self {
        case .browse: L("瀏覽")
        case .projects: L("專案")
        case .agents: L("Agent")
        case .tags: L("標籤")
        }
    }
}

/// Floating rounded sidebar (round 9): views, projects, agents, tags, and the
/// Tackroom library row at the bottom.
struct SidebarView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.tackroomSettings) private var openSettings
    @Environment(\.colorScheme) private var colorScheme
    @State private var pickingProject = false
    @State private var relocating: UUID?
    @Namespace private var selectionNS

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            // 按鈕由 ContentView 置於側欄動畫之外，保留標題列的拖曳區。
            Color.clear.frame(height: 22)
            .padding(.bottom, 25)
            .contentShape(Rectangle())
            .dragsWindow()
            // Above the list below, whose scroll view reaches up under the title bar.
            .zIndex(1)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 2) {
                    let browse: [SidebarItem] = [.overview] + (model.sharedTarget == nil ? [] : [.shared])
                        + [.updates, .proposals, .activity, .docs, .mcp]
                    SidebarSectionHeader(section: .browse, count: browse.count)
                    ForEach(browse.filter { shows($0, in: .browse) }, id: \.self) { browseRow($0).transition(Motion.fold) }

                    SidebarSectionHeader(section: .projects, count: model.projects.count)
                    ForEach(model.projects.filter { shows(.project($0.id), in: .projects) }) { projectRow($0).transition(Motion.fold) }
                    if isOpen(.projects) {
                        Button { relocating = nil; pickingProject = true } label: {
                            row(icon: "M8 3.5v9M3.5 8h9", title: L("登記專案…"), dim: true)
                        }
                        .buttonStyle(HoverButtonStyle())
                        .transition(Motion.fold)
                    }

                    let adapters = model.installedAdapters
                    SidebarSectionHeader(section: .agents, count: adapters.count)
                    ForEach(adapters.filter { shows(.agent($0.id), in: .agents) }) { adapter in
                        agentRow(adapter).transition(Motion.fold)
                    }

                    let tags = isOpen(.tags) ? model.tagCounts : collapsedTags
                    let untagged = model.untaggedPageCount
                    SidebarSectionHeader(section: .tags, count: model.tagBook.tags.count + (untagged == nil ? 0 : 1))
                        .contextMenu {
                            Button("自動分類未加標籤的 skill…") { model.openAutoTag() }
                                .disabled(!model.hasScanned)
                        }
                    ForEach(tags, id: \.name) { tag in
                        SidebarTagRow(name: tag.name, count: tag.count).transition(Motion.fold)
                    }
                    if let untagged, shows(.untagged, in: .tags) {
                        let style = TagStyle.untagged
                        item(.untagged, style.name, glyph: .tag(style.icon), tint: style.color, count: untagged, labelTint: style.color)
                            .contextMenu {
                                Button("自動分類…") { model.openAutoTag() }.disabled(untagged == 0)
                            }
                            .transition(Motion.fold)
                    }
                    if isOpen(.tags) {
                        Button { model.tagPrompt = TagPrompt(.create([])) } label: {
                            row(icon: "M8 3.5v9M3.5 8h9", title: L("新增標籤…"), dim: true)
                        }
                        .buttonStyle(HoverButtonStyle())
                        .transition(Motion.fold)
                    }
                }
            }
            // Built with the macOS 26+ SDK, a scroll view draws past its top edge
            // under the title bar; keep the list below the header and traffic lights.
            .clipped()

            Button { openSettings() } label: {
                HStack(spacing: 9) {
                    Group {
                        if let icon = AppArtwork.icon {
                            Image(nsImage: icon).renderingMode(.original).resizable().interpolation(.high)
                                .frame(width: 28, height: 28)
                        } else {
                            Image(systemName: "tray.full.fill")
                        }
                    }
                    .frame(width: 20, height: 28)
                    .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Tackroom").font(.system(size: 12, weight: .semibold))
                        Text("~/.tackroom").font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.ink3)
                    }
                    Spacer()
                    Image(systemName: "gearshape").font(.system(size: 12)).foregroundStyle(Theme.ink3)
                }
                .padding(.horizontal, 8)
                .frame(height: 36)
                .contentShape(Rectangle())
            }
            .buttonStyle(HoverButtonStyle(radius: 9))
            .controlHint(L("設定"), wash: false)
        }
        .font(.system(size: 13))
        .foregroundStyle(Theme.ink)
        // The selected fill slides from row to row.
        .environment(\.sidebarSelection, selectionNS)
        .animation(Theme.selection, value: model.selection)
        .padding(EdgeInsets(top: 7, leading: 8, bottom: 8, trailing: 8))
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.side)
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.hair, lineWidth: 0.5)))
        .dropDestination(for: URL.self) { urls, _ in
            let folders = urls.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true && $0.pathExtension != "zip" }
            folders.forEach { model.addProject($0) }
            return !folders.isEmpty
        }
        .fileImporter(isPresented: $pickingProject, allowedContentTypes: [.folder]) { result in
            defer { relocating = nil }
            guard case .success(let url) = result else { return }
            if let id = relocating { model.relocateProject(id, to: url) }
            else { model.addProject(url) }
        }
    }

    private func isOpen(_ section: SidebarSection) -> Bool {
        !model.sidebarCollapsed.contains(section)
    }

    private func shows(_ item: SidebarItem, in section: SidebarSection) -> Bool {
        isOpen(section) || (model.selection ?? .overview) == item
    }

    private var collapsedTags: [(name: String, count: Int)] {
        guard case .tag(let name) = model.selection, model.tagBook.tag(named: name) != nil else { return [] }
        return [(name, model.inventoryGroups(for: .tag(name)).count)]
    }

    @ViewBuilder
    private func browseRow(_ target: SidebarItem) -> some View {
        switch target {
        case .overview:
            item(target, L("Skill 總覽"), glyph: .overview, tint: Theme.brand, count: model.skillCount)
        case .shared:
            item(target, L("共用目錄"), glyph: .tag("M2 4.5c0-.6.4-1 1-1h3.2l1.3 1.5H13c.6 0 1 .4 1 1V12c0 .6-.4 1-1 1H3c-.6 0-1-.4-1-1z"),
                 tint: TagStyle.accent("blue"), count: model.sharedCopies.count)
                .hint(SharedSkills.folder)
        case .updates:
            item(target, L("更新"), glyph: .updates, tint: TagStyle.accent("blue"), count: model.pendingUpdateCount, hot: true,
                 playsOnRise: true)
        case .proposals:
            item(target, L("Agent 請求"), glyph: .proposals, tint: TagStyle.accent("purple"),
                 count: model.pendingProposals.count, hot: true, playsOnRise: true)
        case .activity:
            item(target, L("紀錄"), glyph: .activity, tint: TagStyle.accent("teal"))
        case .docs:
            item(target, L("文件"), glyph: .docs,
                 tint: TagStyle.accent("orange"), count: model.globalDocs.count + model.projectDocs.values.reduce(0) { $0 + $1.count })
        case .mcp:
            item(target, L("MCP"), glyph: .mcp,
                 tint: TagStyle.accent("green"), count: model.mcpGroups.filter { !$0.isPluginOnly }.count)
        default:
            EmptyView()
        }
    }

    private func agentRow(_ adapter: HarnessAdapter) -> some View {
        let n = model.globalResults.first { $0.adapter.id == adapter.id }?.activeCount ?? 0
        let selected = model.selection == .agent(adapter.id)
        return Button { model.selection = .agent(adapter.id) } label: {
            HStack(spacing: 9) {
                AgentLogo(adapter: adapter, size: 17)
                Text(adapter.name).lineLimit(1)
                Spacer(minLength: 4)
                if n > 0 { CountPill(n: n) }
            }
            .rowFrame(selected: selected)
        }
        .buttonStyle(HoverButtonStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// A sidebar row. With `playsOnRise` its icon plays its motion once when
    /// something new arrives (the count goes up); otherwise it stays still.
    private func item(_ target: SidebarItem, _ title: String, glyph: Glyph, tint: Color, count: Int = 0,
                      hot: Bool = false, playsOnRise: Bool = false, labelTint: Color = Theme.ink) -> some View {
        Button { model.selection = target } label: {
            PlayOnRise(count: playsOnRise ? count : 0) { plays in
                HStack(spacing: 9) {
                    SidebarWork(progress: model.progress, section: target) {
                        GlyphIcon(glyph: glyph, size: 15, lineWidth: 1.4, play: plays)
                    }
                    .foregroundStyle(tint)
                    Text(title).foregroundStyle(labelTint).lineLimit(1)
                    Spacer(minLength: 4)
                    if count > 0 { CountPill(n: count, hot: hot) }
                }
                .rowFrame(selected: model.selection == target, fill: tint.opacity(colorScheme == .dark ? 0.18 : 0.10))
            }
        }
        .buttonStyle(HoverButtonStyle())
        .accessibilityAddTraits(model.selection == target ? .isSelected : [])
    }

    private func row(icon: String, title: String, dim: Bool = false) -> some View {
        HStack(spacing: 9) {
            PathIcon(d: icon, box: 16, size: 15, lineWidth: 1.4).foregroundStyle(Theme.ink2)
            Text(title).foregroundStyle(dim ? Theme.ink3 : Theme.ink)
            Spacer()
        }
        .rowFrame(selected: false)
    }

    @ViewBuilder
    private func projectRow(_ project: Project) -> some View {
        let scan = model.projectScans[project.id]
        let problem = scan.flatMap { Words.access($0.access) }
        Button { model.selection = .project(project.id) } label: {
            HStack(spacing: 9) {
                PathIcon(d: "M2 4.5c0-.6.4-1 1-1h3.2l1.3 1.5H13c.6 0 1 .4 1 1V12c0 .6-.4 1-1 1H3c-.6 0-1-.4-1-1z", box: 16, size: 15, lineWidth: 1.4)
                    .foregroundStyle(problem == nil ? TagStyle.accent("blue").opacity(0.85) : Theme.red)
                Text(project.name).lineLimit(1)
                Spacer(minLength: 4)
                if problem != nil {
                    Text(scan?.access == .missing ? L("找不到") : L("無法讀取")).font(.system(size: 11)).foregroundStyle(Theme.red)
                } else if let n = model.projectSkillCount(project.id), n > 0 {
                    CountPill(n: n)
                }
            }
            .rowFrame(selected: model.selection == .project(project.id))
        }
        .buttonStyle(HoverButtonStyle())
        .accessibilityAddTraits(model.selection == .project(project.id) ? .isSelected : [])
        .controlHint(problem ?? Paths.abbreviate(project.path), wash: false)
        .contextMenu {
            Button("在 Finder 顯示") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: project.path) }
            Button("重新指定位置…") { relocating = project.id; pickingProject = true }
            Divider()
            Button("移除登記", role: .destructive) { model.removeProject(project.id) }
        }
    }
}

private struct SidebarSectionHeader: View {
    @EnvironmentObject private var model: AppModel
    @State private var hovering = false
    let section: SidebarSection
    let count: Int

    var body: some View {
        let collapsed = model.sidebarCollapsed.contains(section)
        Button {
            model.toggleSidebarSection(section, all: NSEvent.modifierFlags.contains(.option))
        } label: {
            HStack(spacing: 6) {
                Text(section.title).tracking(section == .agents ? 0.77 : 0.22)
                Spacer()
                if collapsed {
                    Text(count.formatted()).monospacedDigit()
                }
                PathIcon(d: "M6 3.5 10.5 8 6 12.5", box: 16, size: 11, lineWidth: 1.4)
                    .rotationEffect(.degrees(collapsed ? 0 : 90))
                    .foregroundStyle(hovering ? Theme.ink2 : Theme.ink3)
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Theme.ink3)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(HoverButtonStyle())
        .onHover { hovering = $0 }
        .accessibilityLabel(collapsed ? L("\(section.title)，已收合") : L("\(section.title)，已展開"))
        .accessibilityAddTraits(.isHeader)
        .controlHint(L("按住 ⌥ 點按可全部展開或收合"), wash: false)
        .padding(.top, section == .browse ? 0 : 12)
    }
}

extension EnvironmentValues {
    @Entry var sidebarSelection: Namespace.ID? = nil
}

/// Sidebar row: 28 pt, rounded; the selected one has a soft fill (same weight, no bold).
private struct RowFrame: ViewModifier {
    let selected: Bool
    let fill: Color
    @Environment(\.sidebarSelection) private var ns

    func body(content: Content) -> some View {
        content
            .standsStill()
            .padding(.leading, 8).padding(.trailing, 6)
            .frame(height: 28)
            .background {
                if selected {
                    let shape = RoundedRectangle(cornerRadius: 8, style: .continuous).fill(fill)
                    if let ns, !Theme.reduceMotion {
                        shape.matchedGeometryEffect(id: "sidebar-selection", in: ns)
                    } else {
                        shape.transition(.opacity)
                    }
                }
            }
            .contentShape(Rectangle())
    }
}

extension View {
    func rowFrame(selected: Bool, fill: Color = Theme.sel) -> some View { modifier(RowFrame(selected: selected, fill: fill)) }
}

/// Plain button that shows the mockup's faint hover fill.
struct HoverButtonStyle: ButtonStyle {
    var radius: CGFloat = 8
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(hovering && enabled ? Theme.hover : .clear))
            .onHover { hovering = $0 }
            .animation(Theme.hoverFade, value: hovering)
    }
}

/// A tag in the sidebar: click to list its skills, right-click to rename,
/// recolor or delete, and drop skills from the list onto it to tag them.
struct SidebarTagRow: View {
    @EnvironmentObject private var model: AppModel
    let name: String
    let count: Int
    @State private var targeted = false

    var body: some View {
        let style = model.style(ofTag: name)
        Button { model.selection = .tag(name) } label: {
            // The tag swings once when a skill is added to it.
            PlayOnRise(count: count) { plays in
                HStack(spacing: 9) {
                    GlyphIcon(glyph: .tag(style.icon), size: 15, lineWidth: 1.8, play: plays).foregroundStyle(style.color)
                    Text(name).lineLimit(1)
                    Spacer(minLength: 4)
                    if count > 0 { CountPill(n: count) }
                }
                .rowFrame(selected: model.selection == .tag(name))
            }
            // While skills are dragged over it: a soft wash in the tag's color.
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(style.color.opacity(targeted ? 0.16 : 0)))
            .animation(.easeOut(duration: 0.15), value: targeted)
        }
        .buttonStyle(HoverButtonStyle())
        .accessibilityAddTraits(model.selection == .tag(name) ? .isSelected : [])
        .controlHint(count == 0 ? L("將 skill 拖到此處即可加上此標籤") : L("\(count) 個 skill"), wash: false)
        .contextMenu {
            Button("重新命名…") { model.tagPrompt = TagPrompt(.rename(name)) }
            Menu("顏色") {
                ForEach(TagBook.palette, id: \.self) { key in
                    Toggle(isOn: Binding(get: { model.tagBook.tag(named: name)?.color == key },
                                         set: { _ in model.recolorTag(name, to: key) })) {
                        Text(TagStyle.colorNames[key] ?? key)
                    }
                }
            }
            Button("匯出分享清單…") {
                model.exportSet(model.groups(for: .tag(name), search: false), suggestedName: name)
            }
            Divider()
            Button("刪除標籤…", role: .destructive) { model.tagPrompt = TagPrompt(.delete(name)) }
        }
        // Skill rows dragged from the list carry their names, one per line.
        .dropDestination(for: String.self) { items, _ in
            let names = items.flatMap { $0.split(separator: "\n").map(String.init) }.filter { !$0.isEmpty }
            guard !names.isEmpty else { return false }
            model.setTag(name, on: true, for: names)
            return true
        } isTargeted: { targeted = $0 }
    }
}

/// The sidebar show/hide button. It sits in the title bar's height, where
/// (built with the macOS 27 SDK) SwiftUI no longer receives clicks, so a small
/// AppKit view on top takes the click and the hover; the look stays SwiftUI's.
struct SidebarToggleButton: View {
    var progress: OperationProgress? = nil
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let glyph = PathIcon(d: "M2 3h12v10H2zM6 3v10", box: 16, size: 16, lineWidth: 1.3)
        // 保持標題列的 AppKit 點擊區不變，只有內層圖示隨側欄狀態切換。
        ZStack {
            if let progress { SidebarWork(progress: progress, section: nil) { glyph } }
            else { glyph }
        }
            .frame(width: 26, height: 22)
            .foregroundStyle(Theme.ink3)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hovering ? Theme.hover : .clear))
            .animation(Theme.hoverFade, value: hovering)
            .overlay {
                GeometryReader { geometry in
                    TitlebarClickArea(origin: geometry.frame(in: .global).origin, action: action, hovering: $hovering)
                }
            }
            .hint(help, wash: false)
            .accessibilityElement()
            .accessibilityLabel(help)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { action() }
    }
}

/// Takes clicks and hover in the title bar's height for the SwiftUI view under it.
/// The window keeps mouse-downs there for itself unless the view that should get
/// them lives in the title bar, so this places a transparent AppKit view over the
/// same spot inside the title bar and keeps it aligned.
struct TitlebarClickArea: NSViewRepresentable {
    let origin: CGPoint
    let action: () -> Void
    @Binding var hovering: Bool

    func makeNSView(context: Context) -> Anchor { Anchor() }

    func updateNSView(_ view: Anchor, context: Context) {
        view.target.action = action
        view.target.hover = { hovering = $0 }
        // 拖曳欄寬時只有 SwiftUI 外層位移，錨點本身的 frame 可能完全不變。
        if view.lastOrigin != origin {
            view.lastOrigin = origin
            DispatchQueue.main.async { [weak view] in view?.place() }
        }
    }

    static func dismantleNSView(_ view: Anchor, coordinator: ()) { view.target.removeFromSuperview() }

    /// Marks the spot in the SwiftUI layout; takes no events itself.
    final class Anchor: NSView {
        let target = ClickView()
        var lastOrigin: CGPoint?
        private var observers: [NSObjectProtocol] = []

        override func hitTest(_ point: NSPoint) -> NSView? {
            target.superview === self ? super.hitTest(point) : nil
        }
        override func setFrameOrigin(_ newOrigin: NSPoint) { super.setFrameOrigin(newOrigin); place() }
        override func setFrameSize(_ newSize: NSSize) { super.setFrameSize(newSize); place() }
        override func layout() { super.layout(); place() }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { target.removeFromSuperview(); return }
            for name in [NSWindow.didResizeNotification, NSWindow.didEndLiveResizeNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.place() }
                })
            }
            DispatchQueue.main.async { [weak self] in self?.place() }
        }

        /// The title bar view that holds the traffic lights.
        private var titlebar: NSView? { window?.standardWindowButton(.closeButton)?.superview }

        func place() {
            guard let window, !isHiddenOrHasHiddenAncestor else {
                target.removeFromSuperview(); return
            }
            // 全螢幕時標題列可能屬於另一個視窗，改由原位的錨點承接點擊。
            let parent = titlebar.flatMap { $0.window === window ? $0 : nil } ?? self
            if target.superview !== parent { parent.addSubview(target) }
            target.frame = parent.convert(bounds, from: self)
        }
    }

    final class ClickView: NSView {
        var action: () -> Void = {}
        var hover: (Bool) -> Void = { _ in }
        private var pressed = false
        private var tracking: NSTrackingArea?

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self, userInfo: nil)
            addTrackingArea(area)
            tracking = area
        }

        override func mouseEntered(with event: NSEvent) { hover(true) }
        override func mouseExited(with event: NSEvent) { hover(false) }
        override func mouseDown(with event: NSEvent) { pressed = true }

        override func mouseUp(with event: NSEvent) {
            defer { pressed = false }
            guard pressed, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
            hover(false)
            action()
        }
    }
}

/// 只替換圖示，保留標題、數量與點擊範圍。快速完成的工作不閃動。
struct SidebarWork<Icon: View>: View {
    @ObservedObject var progress: OperationProgress
    let section: SidebarItem?
    @ViewBuilder let icon: Icon
    @State private var active: UUID?

    var body: some View {
        let entry = section.map { progress.sidebar[$0] } ?? progress.current
        let visible = entry != nil && entry?.id == active
        Swaps(on: visible) {
            if visible, let entry {
                WorkGlyph(fraction: entry.fraction, lineWidth: 2)
                    .frame(width: 15, height: 15)
                    .controlHint(entry.title, wash: false)
            } else { icon }
        }
        .accessibilityValue(visible ? entry?.title ?? "" : "")
        .task(id: entry?.id) {
            guard let entry else { active = nil; return }
            let remaining = 0.2 - Date().timeIntervalSince(entry.started)
            if remaining > 0 { try? await Task.sleep(for: .seconds(remaining)) }
            if !Task.isCancelled { active = entry.id }
        }
    }
}
