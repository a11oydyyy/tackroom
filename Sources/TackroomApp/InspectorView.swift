import SwiftUI
import AppKit
import QuickLook
import TackroomKit

/// A global switch records intent, but can also restore an entrance lost outside Tackroom.
enum GlobalSkillSwitch {
    case on, off, missingEntrance

    init(configured: Bool, stored: Bool, foundInGlobalScan: Bool?) {
        if !configured { self = .off }
        else if stored && foundInGlobalScan == false { self = .missingEntrance }
        else { self = .on }
    }
}

/// The right-hand pane: off-white, hairline on the left, top fade, icon buttons top right.
struct DetailPane<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        // The pane takes the width it is given; content that is too wide must
        // wrap or truncate instead of widening the window's content.
        TakesProposedWidth(name: "detail") {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
            .background(Theme.pane)
            .overlay(alignment: .leading) { Theme.line.frame(width: 0.5) }
    }
}

/// Content that joins once what is around it has been drawn. A click answers
/// in the list (or the sidebar) first, then its page is built: both in one go
/// made one long frame. Pages fade in, so the empty frame before one is never seen.
struct NextFrame<Content: View>: View {
    var fade = false
    var delay: Duration = .milliseconds(8)
    @ViewBuilder var content: () -> Content
    @State private var ready = false

    var body: some View {
        ZStack {
            if ready { content().transition(fade ? .opacity : .identity) } else { Color.clear }
        }
        .task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            withAnimation(fade ? Theme.arrival : nil) { ready = true }
        }
    }
}

struct EmptyDetail: View {
    var title = L("未選取")
    var text: String? = nil
    var hint: String? = nil
    var action: (String, () -> Void)? = nil

    var body: some View {
        VStack(spacing: 6) {
            Text(title).font(.system(size: 15, weight: .semibold)).hint(hint)
            if let text {
                Text(text).font(.system(size: 12)).foregroundStyle(Theme.ink2).multilineTextAlignment(.center)
            }
            if let action { PillButton(title: action.0, action: action.1).padding(.top, 10) }
        }
        .padding(.horizontal, 40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .dragsWindow()
    }
}

/// Round icon button used at the top right of detail panes.
struct IconCircleButton: View {
    let systemImage: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage).font(.system(size: 13))
                .foregroundStyle(Theme.ink)
                .frame(width: 32, height: 32)
                .background(Circle().fill(Theme.card).shadow(color: .black.opacity(0.06), radius: 4, y: 1)
                    .overlay(Circle().strokeBorder(Theme.line, lineWidth: 0.5)))
                .hoverWash(Circle())
        }
        .buttonStyle(PressScale())
        .controlHint(help, wash: false)
    }
}

/// The detail pane's top-right actions as one floating capsule, like a small toolbar.
struct PaneToolbar<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 0) { content }
            .padding(2)
            .background(Capsule().fill(Theme.card).shadow(color: .black.opacity(0.07), radius: 6, y: 2)
                .overlay(Capsule().strokeBorder(Theme.line, lineWidth: 0.5)))
    }
}

struct PaneToolbarButton: View {
    let systemImage: String
    let help: String
    let action: () -> Void
    @Environment(\.operationProgress) private var progress

    var body: some View {
        let place = WorkPlace.preview("toolbar:" + systemImage)
        Button {
            if let progress { progress.pressing(place, action) } else { action() }
        } label: {
            Group {
                if let progress {
                    WorkLabel(.place(progress, place)) { Image(systemName: systemImage) }
                } else {
                    Image(systemName: systemImage)
                }
            }
                .font(.system(size: 13))
                .foregroundStyle(Theme.ink2)
                .frame(width: 32, height: 28)
                .hoverWash(Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(PressScale())
        .controlHint(help, wash: false)
    }
}


struct PaneToolbarMenu<Items: View>: View {
    let help: String
    @ViewBuilder var items: Items

    var body: some View {
        Menu { items } label: {
            Image(systemName: "ellipsis").font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.ink2)
                .frame(width: 32, height: 28)
                .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(MenuButton())
        .menuIndicator(.hidden)
        .fixedSize()
        .hoverWash(Capsule())
        .controlHint(help, wash: false)
    }
}

struct PaneToolbarDivider: View {
    var body: some View {
        Rectangle().fill(Theme.hair).frame(width: 0.5, height: 14).accessibilityHidden(true)
    }
}

struct SkillDetail: View {
    @EnvironmentObject private var model: AppModel
    let name: String
    let item: SidebarItem
    @State private var appeared = false
    /// The agent icons and the receipt join once the head is on screen: the page
    /// is still fading in, and building it all at once made one long frame.
    @State private var settled = false
    /// The card of every agent's switch, dropped from the stack on the particulars line.
    /// Screen check in a stand-in home: `-agentRowOpen YES` opens it.
    @State private var agentsOpen = Paths.standInHome() != nil && UserDefaults.standard.bool(forKey: "agentRowOpen")
    @State private var stackFrame: CGRect = .zero
    @State private var particularsWidth: CGFloat = 0
    /// The agent whose variant is being compared with the general version.
    @State private var comparingVariant: HarnessAdapter?
    @State private var comparisonTarget: ToggleChange?
    private enum ComparisonMode: Equatable {
        case versions
        case duplicates(String)
        case shared
    }
    @State private var comparing: ComparisonMode?
    @State private var scrolled = false
    private struct Comparison: Equatable, Sendable {
        let old: String
        let new: String
        let scan: Date?
    }
    @StateObject private var copies = ReviewLoader<Comparison, [FileChange]>()
    @State private var showingDrift = false
    private struct Drift: Equatable, Sendable {
        let name: String
        let current: String
        let scan: Date?
        let expanded: Bool
    }
    private struct DriftReview: Sendable {
        let whitespaceOnly: Bool
        let changes: [FileChange]?
    }
    @StateObject private var drift = ReviewLoader<Drift, DriftReview>()
    private struct ProjectInput: Equatable, Sendable {
        let folder: ProjectSkillFolder
        let owner: ProjectReceipts.Owner?
        let scan: Date?
    }
    private struct ProjectStatus: Sendable {
        let tracked: Bool
        let version: ProjectVersion?
    }
    @StateObject private var projectStatus = ReviewLoader<ProjectInput, ProjectStatus>()

    private func projectInput(_ group: SkillGroup) -> ProjectInput? {
        guard let folder = model.projectFolder(for: group) else { return nil }
        return ProjectInput(folder: folder, owner: group.projectOwner, scan: model.lastScan)
    }

    @State private var healthReport: SkillHealth.Report?
    private var health: [HealthFinding]? { healthReport?.findings }

    var body: some View {
        if let group = model.detailGroup(named: name, in: item) {
            let input = driftInput(group)
            // The fade and buttons float over the page as overlays, so sizing the
            // pane never has to measure the scrolling page against them.
            ScrollViewReader { proxy in
                GeometryReader { pane in
                    let inset: CGFloat = 40
                    ScrollView(.vertical, showsIndicators: false) {
                        content(group, width: max(0, pane.size.width - 2 * inset), scrollTo: { id in proxy.scrollTo(id, anchor: .top) })
                            .padding(.horizontal, inset)
                            .arrives(appeared)
                            .scrollProbe($scrolled)
                    }
                    .tracksScroll()
                    // 工具列保留自己的高度，搜尋和手動捲動都不會蓋住紙面按鈕。
                    .padding(.top, 48)
                    .onAppear {
                        // Screen check in a stand-in home: `-detailScroll content` scrolls to a section.
                        if Paths.standInHome() != nil,
                           let id = UserDefaults.standard.string(forKey: "detailScroll") {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { proxy.scrollTo(id, anchor: .top) }
                        }
                    }
                }
            }
            .whenChanged(of: model.requestedComparison, initial: true) {
                if model.requestedComparison == group.name {
                    comparing = .versions
                    model.requestedComparison = nil
                }
            }
            // Top fade under the buttons.
            .overlay(alignment: .top) { TopFade(visible: scrolled) }
            .overlay(alignment: .topTrailing) {
                topButtons(group)
                    .padding(.top, 14).padding(.trailing, 16)
            }
            .hostsWork(model.progress, WorkPlace.health)
            // Checked again after every scan, so a file added or changed meanwhile shows up.
            .task(id: "\(model.shownCopy(of: group)?.entryPath ?? "")|\(model.shownCopy(of: group)?.contentHash ?? "")|\(model.lastScan?.timeIntervalSince1970 ?? 0)") {
                let copy = model.shownCopy(of: group)
                // Quiet: a problem shows as its notice; the check itself shows nowhere.
                let result = await model.tracked(L("正在檢查技能…"), priority: .utility, at: WorkPlace.health) { SkillHealth.report(copy) }.value
                if !Task.isCancelled { healthReport = result }
            }
            .task(id: projectInput(group)) {
                let ops = model.operations
                let home = model.home
                await projectStatus.load(projectInput(group)) { query in
                    Paths.$scopedHome.withValue(home) {
                        var version: ProjectVersion?
                        if let owner = query.owner, owner.entry.managedInPlace {
                            version = try? ops.projectVersion(query.folder.name, project: owner.project, entry: owner.entry)
                        }
                        return ProjectStatus(tracked: query.folder.gitTracked, version: version)
                    }
                }
            }
            .task(id: input) {
                let store = model.operations.store
                await drift.load(input) { query in
                    guard let recorded = store.recordedCopy(of: query.name) else {
                        return DriftReview(whitespaceOnly: false, changes: nil)
                    }
                    defer { try? FileManager.default.removeItem(at: recorded) }
                    return DriftReview(whitespaceOnly: Differ.whitespaceOnly(old: recorded.path, new: query.current),
                                       changes: query.expanded ? Differ.compare(old: recorded.path, new: query.current) : nil)
                }
            }
            // Not just the next turn of the run loop, which often ran before the head was drawn.
            .task {
                try? await Task.sleep(for: .milliseconds(16))
                if !Task.isCancelled { settled = true }
            }
            .onAppear {
                withAnimation(Theme.arrival) { appeared = true }
                if Paths.standInHome() != nil {
                    let defaults = UserDefaults.standard
                    if let agent = defaults.string(forKey: "compareDuplicates"),
                       group.duplicateLoads.contains(where: { $0.id == agent }) {
                        comparing = .duplicates(agent)
                    } else if defaults.bool(forKey: "openCompare") {
                        if group.issues.contains(.versionsDiffer) { comparing = .versions }
                        else if let load = group.duplicateLoads.first { comparing = .duplicates(load.id) }
                    }
                }
            }
        }
    }

    // MARK: Top buttons

    private func topButtons(_ group: SkillGroup) -> some View {
        PaneToolbar {
            PaneToolbarButton(systemImage: "folder", help: L("在 Finder 顯示")) {
                if let copy = model.shownCopy(of: group) {
                    NSWorkspace.shared.selectFile(copy.skillFile ?? copy.entryPath, inFileViewerRootedAtPath: "")
                }
            }
            if model.canDelete(group, in: item) {
                PaneToolbarButton(systemImage: "trash", help: L("刪除…")) { model.proposeDelete([group.name], in: item) }
            }
            PaneToolbarDivider()
            PaneToolbarMenu(help: L("更多動作")) { moreMenu(group) }
        }
    }

    /// Grouped by what the action is for: look, organize, then manage.
    @ViewBuilder
    private func moreMenu(_ group: SkillGroup) -> some View {
        Section {
            Button { model.previewedSkill = (group.name, item) } label: {
                Label(L("快速查看"), systemImage: "eye")
            }
            if let url = sourceURL(group.managementEntry) {
                Button { NSWorkspace.shared.open(url) } label: { Label(L("開啟來源網頁"), systemImage: "safari") }
            }
            if group.issues.contains(.versionsDiffer) {
                Button { toggleComparison(.versions) } label: { Label(L("比較兩份副本"), systemImage: "rectangle.split.2x1") }
            }
            ForEach(group.duplicateLoads) { load in
                Button { toggleComparison(.duplicates(load.id)) } label: {
                    Label(L("比較重複載入的副本") + " · " + (model.adapter(load.id)?.name ?? load.id), systemImage: "rectangle.split.2x1")
                }
            }
            Button {
                model.activitySearch = ""
                model.activitySkill = group.name
                model.selection = .activity
            } label: { Label(L("查看紀錄"), systemImage: "clock.arrow.circlepath") }
        }
        Divider()
        Section {
            let pinned = model.isPinned(group.name)
            Button {
                withAnimation(Theme.spring) { model.setPinned(group.name, !pinned) }
            } label: { Label(pinned ? L("取消釘選") : L("釘選"), systemImage: pinned ? "pin.slash" : "pin") }
            Menu { TagMenuItems(names: [group.name]) } label: { Label(L("標籤"), systemImage: "tag") }
            Button { model.writeNote(for: group.name) } label: {
                Label(model.note(of: group.name) == nil ? L("寫備註") : L("改寫備註"), systemImage: "pencil.line")
            }
            let project = group.projectOwner?.project
            if let entry = group.managementEntry, entry.remoteURL != nil, entry.linkedPath == nil,
               project == nil || model.projects.contains(where: { $0.id == project?.id }) {
                let n = group.name
                Button {
                    model.propose { $0.planPin(n, pinned: !entry.pinned, project: project) }
                } label: {
                    Label(entry.pinned ? L("恢復檢查更新") : L("固定目前版本"), systemImage: entry.pinned ? "lock.open" : "lock")
                }
            }
            if group.managementEntry?.source.hasPrefix("github:") == true {
                Button { model.exportSet([group], suggestedName: group.name) } label: {
                    Label(L("匯出分享清單…"), systemImage: "square.and.arrow.up")
                }
            }
            VariantMenu(group: group, inProject: item.isProject, comparing: $comparingVariant)
            gitExclusion(group)
        }
        Divider()
        if case .project(let folder) = model.management(of: group, in: item) {
            ProjectManagementItems(folder: folder)
        } else if let adopt = adoptAction(group) {
            Button(action: adopt) { Label(L("納入 Tackroom 管理…"), systemImage: "tray.and.arrow.down") }
                .waitsWhile(model.directWriteBlocked) { model.waitReason }
        }
        if model.canDelete(group, in: item) {
            RemoveFromAgentMenu(group: group, item: item)
            Button(role: .destructive) { model.proposeDelete([group.name], in: item) } label: {
                Label(L("刪除…"), systemImage: "trash")
            }
        }
        if let owner = group.projectOwner, owner.entry.managedInPlace {
            StopProjectManagement(name: group.name, owner: owner)
        } else if case .project(let pid) = item, let current = model.project(pid), let project = group.projectOwner?.project,
           Paths.realpath(current.path) == Paths.realpath(project.path) {
            Button(role: .destructive) { let n = group.name; model.propose { $0.planProjectRemove(n, project: project) } } label: {
                Label(L("從此專案移除…"), systemImage: "trash")
            }
        }
    }

    /// 「排除 Git 追蹤」 for each agent this skill is switched on for in the project on show.
    @ViewBuilder
    private func gitExclusion(_ group: SkillGroup) -> some View {
        if case .project(let id) = item, let project = model.project(id), group.projectOwner == nil,
           let entry = model.lock.skills[group.name] {
            let name = group.name
            ForEach(entry.projectDeployments?.filter { $0.projectID == project.id } ?? [], id: \.harness) { deployment in
                if let agent = model.installedAdapters.first(where: { $0.id == deployment.harness }) {
                    Toggle(L("\(agent.shortName) · 排除 Git 追蹤"), isOn: Binding(
                        get: { deployment.excludeFromGit },
                        set: { excluded in
                            let change = ToggleChange(name: name, harness: agent.id, on: true)
                            model.propose { $0.planProjectToggle([change], project: project, excludeFromGit: excluded) }
                        }
                    ))
                    .waitsWhile(model.directWriteBlocked) { model.waitReason }
                }
            }
        }
    }

    /// Brings the skill under management: shows the preview, or first the two
    /// versions to choose from. nil when it is managed or can't be.
    private func adoptAction(_ group: SkillGroup) -> (() -> Void)? {
        switch model.management(of: group, in: item) {
        case .adopt: return { model.proposeAdoption(group) }
        case .chooseVersion: return { if comparing != .versions { toggleComparison(.versions) } }
        case .managed, .project, .unavailable: return nil
        }
    }

    // MARK: Body

    /// Name, description, one line of particulars, the agents as a row of
    /// icons, then the skill's own text on a receipt: the content is the
    /// centre of the page, and everything else is printed at its head.
    @ViewBuilder
    private func content(_ group: SkillGroup, width: CGFloat, scrollTo: @escaping (String) -> Void) -> some View {
        let entry = group.managementEntry
        let copy = model.shownCopy(of: group)

        VStack(alignment: .leading, spacing: 0) {
            Text(group.name)
                .font(Typeface.name())
                .tracking(-0.45)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)

            SkillDescription(text: group.description.isEmpty ? L("無說明") : group.description)
                .id(group.name)
                .padding(.top, 8)

            particulars(group, entry: entry)
                .padding(.top, 10)
                // The agent card floats over what follows.
                .zIndex(1)

            if let owner = group.projectOwner, owner.entry.managedInPlace,
               let status = projectStatus.value(for: projectInput(group)) {
                ProjectVersionNotice(name: group.name, owner: owner, version: status.version)
            }
            let list = noticeList(group)
            notices(list)
            driftComparison(group)
            comparison(group, notices: list)
            healthNotice

            if settled { settledPart(group, entry: entry, copy: copy, width: width, scrollTo: scrollTo) }

            Color.clear.frame(height: 48)
        }
    }

    @ViewBuilder
    private func settledPart(_ group: SkillGroup, entry: LockEntry?, copy: SkillCopy?, width: CGFloat, scrollTo: @escaping (String) -> Void) -> some View {
            if let removed = entry?.removedUpstreamAt {
                HStack(spacing: 8) {
                    Image(systemName: "clock").foregroundStyle(Theme.amber)
                    Text(L("上游已移除，預計於 \(removed.addingTimeInterval(14 * 86400).formatted(date: .abbreviated, time: .omitted)) 清理"))
                        .foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 6)
                    noticeButton(L("保留為本機副本"), strong: true) { model.propose { $0.planKeepLocal(group.name) } }
                }
                .font(Typeface.aux).id("agents").padding(.top, 18)
            } else if let plugin = group.plugin {
                PluginSkillActions(group: group, plugin: plugin).id("agents").padding(.top, 18)
            }

            // One receipt per copy the agents read, with a switcher above them (PaperStack.swift).
            VersionedDocument(group: group, fallback: copy, width: width) { copy, edge, sheetHead in
                let scripts = copy?.resolvedPath.map(model.scriptCount) ?? 0
                SkillDocument(copyPath: copy?.entryPath, folder: copy?.isFlatFile == true ? nil : copy?.resolvedPath,
                              entryFile: copy?.skillFile, revision: copy?.contentHash,
                              fileSummary: L("共 \(copy?.fileCount ?? 0) 個檔案") + " · " + L("\(scripts) 個程式"),
                              scrollTo: scrollTo,
                              header: AnyView(VStack(alignment: .leading, spacing: 0) { sheetHead; receiptHeader(group, entry: entry, copy: copy, width: width) }),
                              margin: { AnyView(MarginNote(skill: group.name, headHovered: $0)) },
                              sourceStamp: postmark(group.name, entry: entry),
                              // Aged from the copy on show, the same file its text comes from.
                              wear: ReceiptAge.wear(since: [installedDate(entry), model.updatedDate(file: copy?.skillFile)].compactMap { $0 }.max()),
                              wearSeed: group.name,
                              edge: edge)
                    .id(copy?.entryPath)
            }
            .padding(.top, 20)
            .id("content")
    }

    /// Whether the agents sit on the particulars line: not for a plugin's skill,
    /// nor one whose source is gone (its notice takes the agents' place).
    private func agentsOnLine(_ group: SkillGroup, entry: LockEntry?) -> Bool {
        group.plugin == nil && entry?.removedUpstreamAt == nil
    }

    /// The particulars, wrapping in the room left, and the agents that read
    /// the skill pinned to the right end of the first line. A click on them
    /// drops the card of every agent's switch over the page. In a narrow pane
    /// the tags fold sooner, so the line keeps to two lines.
    @ViewBuilder
    private func particulars(_ group: SkillGroup, entry: LockEntry?) -> some View {
        if agentsOnLine(group, entry: entry) {
            let row = agentMarks(group)
            let busy = model.directWriteBlocked
            HStack(alignment: .top, spacing: 14) {
                metaLine(group, entry: entry, tagLimit: particularsWidth > 0 && particularsWidth < 440 ? 1 : 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                AgentStack(marks: row.marks.filter { $0.isOn || $0.half || $0.warning }, open: $agentsOpen)
                    .frame(height: 22)
                    .layoutPriority(1)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { stackFrame = $0 }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { particularsWidth = $0 }
            .overlay(alignment: .topTrailing) {
                if agentsOpen {
                    AgentCard(subject: group.name, marks: row.marks, busy: busy, anchor: stackFrame, close: closeAgents) { mark in
                        row.switches.first { $0.id == mark.id }.flatMap { tap(group, $0, management: row.management) }
                    }
                    .offset(x: 6, y: 30)
                    .transition(Theme.reduceMotion ? .opacity : .asymmetric(
                        insertion: .opacity.combined(with: .scale(scale: 0.97, anchor: .topTrailing)).combined(with: .offset(y: -3)),
                        removal: .opacity))
                }
            }
            .id("agents")
            .modifier(VariantSheet(name: group.name, comparing: $comparingVariant))
        } else {
            metaLine(group, entry: entry)
        }
    }

    private func closeAgents() {
        withAnimation(Theme.reduceMotion ? nil : .easeOut(duration: 0.14)) { agentsOpen = false }
    }

    /// 「✓ 已管理 · GitHub · 全域 · ● 開發工具 ＋」: management, source, scope and tags as one line.
    private func metaLine(_ group: SkillGroup, entry: LockEntry?, tagLimit: Int? = nil) -> some View {
        // A managed skill's source is on the receipt; the line keeps its state and scope.
        let parts = entry != nil ? Array(scopeText(group, entry: entry).dropFirst()) : scopeText(group, entry: entry)
        let origin = model.provenance(of: group)
        return FlowRow(spacing: 6) {
            // A change's result shows here, in place of the badge (`ResultSlot`).
            ResultSlot(feedback: model.feedback, subject: .skill(group.name)) {
                if !group.isHarnessOwned {
                    let management = model.management(of: group, in: item)
                    if management == .chooseVersion && model.openIssues(group).contains(.versionsDiffer) {
                        Text(L("未管理")).foregroundStyle(Theme.ink2)
                    } else {
                        ManageBadge(management: management, inPlace: entry?.managedInPlace == true,
                                    adopt: adoptAction(group), replayMark: model.parting?.adopting != group.name)
                            .waitsWhile(model.directWriteBlocked) { model.waitReason }
                    }
                }
            }
            .frame(height: 22)
            // Where an unmanaged skill came from, as far as this Mac can tell.
            if let origin {
                if !group.isHarnessOwned { separator }
                ProvenanceTag(name: group.name, origin: origin).frame(height: 22)
            }
            ForEach(Array(parts.enumerated()), id: \.offset) { i, part in
                if i > 0 || !group.isHarnessOwned || origin != nil { separator }
                Text(part).lineLimit(1).truncationMode(.middle).frame(maxWidth: 300)
                    .frame(height: 22).hint(part, wash: false)
            }
            if projectStatus.value(for: projectInput(group))?.tracked == true {
                HStack(spacing: 6) {
                    Image(systemName: "point.topleft.down.to.point.bottomright.curvepath").font(.system(size: 10))
                    Text(L("Git 追蹤中"))
                }.frame(height: 22)
            }
            // Tags are a group of their own: set apart by space, as wide as a dot
            // takes between two words, not by a dot.
            Color.clear.frame(width: 0, height: 22)
            SkillTagRow(name: group.name, plain: true, limit: tagLimit)
        }
        .modifier(ResultLineHeight(feedback: model.feedback, subject: .skill(group.name)))
        .font(Typeface.aux).foregroundStyle(Theme.ink3)
    }

    private var separator: some View {
        Text("·").foregroundStyle(Theme.ink3.opacity(0.7)).accessibilityHidden(true)
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, idealHeight: 22, maxHeight: .infinity)
            .clipped().layoutValue(key: FlowSeparator.self, value: true)
    }

    private func label(_ text: String, trailing: String? = nil, hint: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(text).font(Typeface.heading).foregroundStyle(Theme.ink).hint(hint)
            Spacer()
            if let trailing { Text(trailing).font(Typeface.aux).foregroundStyle(Theme.ink3) }
        }
        .padding(.top, 28).padding(.bottom, 10)
    }

    // MARK: Notices

    @ViewBuilder
    private func notices(_ list: [Notice]) -> some View {
        if !list.isEmpty {
            // Plain rows between hairlines rather than cards, so they read as
            // margin notes and the skill itself stays the centre of the page.
            VStack(spacing: 0) {
                ForEach(list) { n in
                    // Buttons sit beside the text when it fits on one line, else below it.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 12) {
                            noticeText(n).fixedSize(horizontal: true, vertical: false)
                            Spacer(minLength: 6)
                            noticeButtons(n)
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            noticeText(n)
                            noticeButtons(n).padding(.leading, NoticeMark.indent - (n.dismiss == nil ? 0 : 10))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .noticeRow()
                    .transition(Theme.reduceMotion ? .opacity : .asymmetric(insertion: .opacity.combined(with: .offset(y: -6)),
                                            removal: .opacity.combined(with: .scale(scale: 0.97, anchor: .top))))
                }
            }
            .padding(.top, 16)
        }
    }

    private func noticeText(_ n: Notice) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: NoticeMark.gap) {
            NoticeMark(icon: n.red ? "exclamationmark.octagon" : n.neutral ? "tray.and.arrow.down" : "exclamationmark.triangle",
                       color: n.red ? Theme.red : n.neutral ? Theme.ink2 : Theme.amber)
            VStack(alignment: .leading, spacing: 2) {
                Text(n.head).font(.system(size: 12.5, weight: .semibold)).hint(n.why)
                if let text = n.text {
                    Text(text).font(Typeface.aux).foregroundStyle(Theme.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func noticeButtons(_ n: Notice) -> some View {
        HStack(spacing: 2) {
            if let dismiss = n.dismiss {
                noticeButton(L("忽略"), action: dismiss).foregroundStyle(Theme.ink2)
                    .controlHint(L("不再提醒；狀況變更時會重新顯示"), wash: false)
            }
            if let second = n.secondary { noticeButton(second.title, action: second.run) }
            if let act = n.action { noticeButton(act.title, strong: true, action: act.run) }
        }
        .waitsWhile(model.directWriteBlocked) { model.waitReason }
    }

    private func noticeButton(_ title: String, strong: Bool = false, action: @escaping () -> Void) -> some View {
        let place = WorkPlace.preview("notice:" + title)
        return Button { model.progress.pressing(place, action) } label: {
            WorkLabel(.place(model.progress, place)) { SwapText(title) }
        }
            .buttonStyle(HoverTint(radius: 14, hPad: 10, height: 28))
            .font(.system(size: 12, weight: strong ? .semibold : .regular))
            .foregroundStyle(strong ? Theme.brand : Theme.ink)
    }

    private struct Notice: Identifiable {
        var head: String
        var text: String? = nil
        var red = false
        var neutral = false
        var action: (title: String, run: () -> Void)?
        /// A quieter second button, left of the main one.
        var secondary: (title: String, run: () -> Void)?
        /// How Tackroom decided this, in plain words.
        var why: String?
        var dismiss: (() -> Void)?
        var harness: String?
        var retainedEntries: [String: String] = [:]
        var id: String { head + (harness ?? "") }
    }

    private func noticeList(_ group: SkillGroup) -> [Notice] {
        var out: [Notice] = []
        if let update = model.update(for: group, in: item) {
            let high = model.severity(of: update) == .high
            let text: String
            switch update.local {
            case .none: text = high ? L("新版有高風險的改動。") : L("\(update.fromCommit.map(Words.shortCommit) ?? L("本機版")) → \(Words.shortCommit(update.toCommit))")
            case .edited: text = L("上游有新版本，且此 skill 已在本機修改。")
            case .unknown: text = L("上游版本與本機版本不同。")
            }
            out.append(Notice(head: L("有新版本"), text: text, red: high, action: (L("查看更新"), { model.selection = .updates; model.selectUpdate(update) }),
                              why: update.local == .unknown ? L("無法判定本機版本對應的上游版本，因此無法區分差異來自本機修改或作者更新。") : nil))
        }
        for issue in model.openIssues(group) {
            let quiet = { withAnimation(Theme.ease) { model.setDismissed(group, issue, true) } }
            switch issue {
            case .versionsDiffer:
                let compare = model.management(of: group, in: item) == .chooseVersion
                    ? L("比較並納管…") : group.duplicateLoads.isEmpty ? L("並排比較") : L("比較不同版本")
                out.append(Notice(head: group.duplicateLoads.isEmpty ? L("各 agent 使用的版本不同") : L("副本內容不同"),
                                  action: (comparing == .versions ? L("收起比較") : compare, { toggleComparison(.versions) }),
                                  why: L("Tackroom 逐一比對各份的所有檔案後發現內容不同，其中可能有較舊的版本。若為刻意保留，可選擇「忽略」。"),
                                  dismiss: quiet))
            case .drifted:
                let n = group.name
                out.append(Notice(head: L("在 Tackroom 外部被修改"),
                                  text: drift.value(for: driftInput(group))?.whitespaceOnly == true ? L("只有空格或換行不同。") : L("檔案與上次記錄的內容不同。"),
                                  action: (L("保留修改…"), { model.propose { $0.planAcceptDrift(n) } }),
                                  secondary: (showingDrift ? L("收起修改") : L("查看修改"), { withAnimation(Theme.ease) { showingDrift.toggle() } }),
                                  why: L("檔案內容與 Tackroom 上次記錄的不同，可能由使用者或 agent 修改。選擇「保留」會記為本機版本，日後上游更新時將分別列出本機修改與作者修改；若要捨棄，請在比較下方選擇「復原到上次記錄」。")))
            case .duplicate(let id):
                let agent = model.adapter(id)?.name ?? id
                let mode = ComparisonMode.duplicates(id)
                let load = group.duplicateLoads.first { $0.id == id }
                var notice = Notice(head: L("重複載入"), text: load.map { L("\(agent) 有 \($0.entries.count) 個同名入口") } ?? agent,
                                    why: L("可並排檢視入口與檔案。只能移除內容相同且可安全移除的全域捷徑。"),
                                    dismiss: quiet, harness: id)
                if load != nil {
                    notice.action = (comparing == mode ? L("收起比較") : L("並排比較"), { toggleComparison(mode) })
                }
                // Only a step that would change something is offered.
                let review = group.hasDuplicateShortcut(for: id) ? model.operations.duplicateReview(group, harness: id) : nil
                notice.retainedEntries = review?.reasons ?? [:]
                switch review?.remedy {
                case .removeLinks:
                    notice.secondary = (L("移除多餘的捷徑…"), { model.propose { $0.planRemoveDuplicateLinks(group, harness: id) } })
                case .turnOff where !item.isProject:
                    notice.secondary = (L("關閉 \(agent) 的捷徑…"), { model.toggle(group.name, harness: id, on: false, in: item) })
                    notice.why = L("其中一份是 Tackroom 為 \(agent) 建立的捷徑，另一份內容相同。關閉捷徑後，\(agent) 仍會載入另一份。")
                default: break
                }
                out.append(notice)
            case .brokenLink(let path):
                let canLocate = group.managementEntry == nil && model.operations.canRepairBrokenLinks(group)
                let remove = (L("移除失效的捷徑…"), { model.propose { $0.planRemoveBrokenLinks(group) } })
                let locate = (L("重新定位…"), { model.locateTarget(for: group) })
                out.append(Notice(head: L("捷徑失效"), text: Paths.abbreviate(path), red: true,
                                  action: canLocate ? locate : remove, secondary: canLocate ? remove : nil,
                                  why: L("捷徑指向的資料夾已不存在，agent 無法載入。"), dismiss: quiet, harness: path))
            case .unused:
                let entry = model.lock.skills[group.name]
                let changes = (entry?.harnesses ?? []).filter { model.agentVisibility[$0] != false }.map { ToggleChange(name: group.name, harness: $0, on: false) }
                let advice = entry == nil ? L("納入管理後可一次關閉，日後隨時重新開啟。") : L("可對所有 agent 關閉，日後隨時重新開啟。")
                out.append(Notice(head: L("最近 30 天無使用紀錄"),
                                  neutral: true,
                                  action: changes.isEmpty ? nil : (L("全部關閉…"), { let c = changes; model.propose { $0.planToggleMany(c, title: L("關閉未使用的 \(group.name)")) } }),
                                  why: advice + "\n\n" + L("只統計 Claude Code 和 Codex 對話紀錄中的 skill 名稱。"),
                                  dismiss: quiet))
            case .problem(let text):
                out.append(Notice(head: L("格式有誤"), text: text,
                                  why: L("SKILL.md 開頭的名稱或說明格式不正確，部分 agent 可能會略過。"), dismiss: quiet))
            }
        }
        // Copies in the shared folder that aren't managed along with the skill yet.
        if showsShared(group), let shared = model.sharedTarget {
            let copies = model.unclaimedSharedCopies([group.name])
            if let first = copies.first {
                out.append(Notice(head: L("共用目錄有尚未納管的副本"), text: Paths.abbreviate(first.entryPath),
                                  action: (L("納管現有副本…"), { model.propose { $0.planAdoptSharedCopies(copies) } }),
                                  secondary: model.storedCopies[group.name] == nil ? nil
                                      : (comparing == .shared ? L("收起比較") : L("並排比較"), { toggleComparison(.shared) }),
                                  why: sharedReaders(group.name), harness: shared.id))
            }
        }
        // Not managed yet: said by 「未管理」 on the line of particulars, the way in itself.
        if group.isOffEverywhere, out.isEmpty {
            out.append(Notice(head: L("目前沒有 agent 使用"), text: L("檔案仍保存在 Tackroom。"), neutral: true,
                              why: agentsOnLine(group, entry: group.managementEntry)
                                  ? L("點按上方的 agent 圖示即可重新開啟。") : nil))
        }
        return out
    }

    /// Health findings join the other notices at the top; nothing shows when all is well.
    @ViewBuilder
    private var healthNotice: some View {
        if let health, !health.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: NoticeMark.gap) {
                NoticeMark(icon: "stethoscope", color: Theme.amber)
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("健檢有 \(health.count) 項建議")).font(.system(size: 12.5, weight: .semibold))
                        .hint(L("檢查可能導致 agent 略過或誤用此 skill 的問題，以及分享前需留意的檔案。僅讀取，不會修改。"))
                    ForEach(health) { f in
                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                            Circle().fill(Theme.amber).frame(width: 4, height: 4).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
                            Text(f.text).font(Typeface.aux).foregroundStyle(Theme.ink2)
                                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .noticeRow()
        }
    }

    // MARK: Agents

    /// One agent's switch for this skill, worked out once for the icon and its hint.
    private struct AgentSwitch {
        let adapter: HarnessAdapter
        let isOn: Bool
        /// Read through another agent's folder, not by its own switch.
        let via: HarnessAdapter?
        /// On, but the entrance is missing or the agent's own settings turn it off.
        let warning: Bool
        let locked: Bool
        let readOnly: Bool
        let state: String
        let detail: String
        var id: String { adapter.id }
    }

    /// Every agent's switch for this skill (see AgentCard): full color when on,
    /// grey when off, half-lit when used through another agent, the shared
    /// folder or every project. Click to switch; each change shows its preview
    /// first. The hint names the agent and its state.
    private func agentMarks(_ group: SkillGroup) -> (marks: [AgentMark], switches: [AgentSwitch], management: SkillManagement) {
        let management = model.management(of: group, in: item)
        let access = SkillAccess(group: group, adapters: model.adapters, inProject: item.isProject)
        let installed = Set(model.installedAdapters.map(\.id))
        let agents = model.visibleAdapters.filter { installed.contains($0.id) || access.available.contains($0.id) }
        var switches = (agents + AgentStripDemo.extra).map { agentSwitch(group, adapter: $0, management: management) }
        if let shared = sharedSwitch(group) { switches.append(shared) }
        let marks = switches.map { sw in
            let indirect = access.indirect.contains(sw.id)
            let on = sw.id == SharedSkills.id ? sw.isOn : access.available.contains(sw.id)
            let state = access.candidates.contains(sw.id) ? L("同名副本由 OpenCode 啟動時擇一載入")
                : indirect ? L("經由其他資料夾讀取") : sw.warning ? sw.state : nil
            return AgentMark(adapter: sw.adapter, isOn: on && !indirect, half: indirect,
                             warning: sw.warning, fixed: sw.locked && !startsAdoption(sw, management),
                             accessState: state, hint: sw.detail)
        }
        return (marks, switches, management)
    }

    /// An unmanaged skill's agent can still be switched: adoption comes first, then the switch.
    private func startsAdoption(_ sw: AgentSwitch, _ management: SkillManagement) -> Bool {
        sw.locked && !sw.readOnly && sw.via == nil && (management == .adopt || management == .chooseVersion)
    }

    /// Switches the agent, or says why it can't be switched here.
    private func tap(_ group: SkillGroup, _ sw: AgentSwitch, management: SkillManagement) -> String? {
        if sw.id == SharedSkills.id, sw.warning {
            let copies = model.unclaimedSharedCopies([group.name])
            model.propose { $0.planAdoptSharedCopies(copies) }
        } else if !sw.locked {
            model.toggle(group.name, harness: sw.id, on: !sw.isOn, in: item, replacingSharedOwner: sw.via != nil)
        } else if startsAdoption(sw, management) {
            let change = ToggleChange(name: group.name, harness: sw.id, on: !sw.isOn)
            if management == .chooseVersion {
                withAnimation(Theme.ease) { comparisonTarget = change; comparing = .versions }
            } else {
                model.proposeAdoption(group, then: change)
            }
        } else if group.projectOwner != nil || group.hasProjectCopy && group.managementEntry == nil {
            return L("由專案資料夾提供")
        } else if sw.readOnly {
            return sw.warning ? sw.state : L("\(sw.adapter.name) 唯讀")
        } else {
            return sw.via == nil ? L("請先納入管理") : sw.state
        }
        return nil
    }

    private func showsShared(_ group: SkillGroup) -> Bool {
        !item.isProject && group.projectOwner == nil && !group.isHarnessOwned && group.managementEntry != nil
    }

    /// Which agents load the skill from the shared folder.
    private func sharedReaders(_ name: String) -> String? {
        let readers = model.installedAdapters.filter { model.sharedLoads[$0.id]?.contains(name) == true }.map(\.shortName)
        return readers.isEmpty ? nil : L("從此處載入的 agent 有 \(readers.joined(separator: L("、")))")
    }

    /// The shared folder as one more icon at the end of the row.
    private func sharedSwitch(_ group: SkillGroup) -> AgentSwitch? {
        guard showsShared(group), let entry = group.managementEntry, let shared = model.sharedTarget else { return nil }
        let name = group.name
        let on = entry.harnesses.contains(shared.id)
        let unclaimed = !model.unclaimedSharedCopies([name]).isEmpty
        let locked = !unclaimed && !on && entry.removedUpstreamAt != nil
        let state = unclaimed ? L("共用目錄有尚未納管的副本") : on ? L("已開啟") : L("未開啟")
        let action = unclaimed ? L("納管現有副本…") : locked ? nil : on ? L("點一下關閉") : L("點一下開啟")
        let detail = [shared.name + L("：") + [state, action].compactMap { $0 }.joined(separator: L("，")),
                      model.sharedCopies[name]?.first.map { Paths.abbreviate($0.entryPath) } ?? SharedSkills.folder,
                      sharedReaders(name)].compactMap { $0 }.joined(separator: "\n")
        return AgentSwitch(adapter: shared, isOn: on, via: nil, warning: unclaimed, locked: locked, readOnly: false,
                           state: state, detail: detail)
    }

    private func agentSwitch(_ group: SkillGroup, adapter: HarnessAdapter, management: SkillManagement) -> AgentSwitch {
        let projectScope = item.isProject
        let placements = group.placements.filter { $0.harnessID == adapter.id }
        let active = placements.first { $0.state.isActive }
        if group.managementEntry == nil, active == nil, let broken = placements.first(where: { $0.copy.isBrokenLink }) {
            return AgentSwitch(adapter: adapter, isOn: false, via: nil, warning: true, locked: true, readOnly: true,
                               state: L("捷徑失效"), detail: Paths.abbreviate(broken.copy.entryPath))
        }
        if case .project(let id) = item, group.projectOwner == nil, !group.isHarnessOwned,
           let entry = model.lock.skills[group.name] {
            let projectEntries = entry.projectDeployments?.filter { $0.projectID == id } ?? []
            let own = projectEntries.first { $0.harness == adapter.id }
            let inherited = entry.harnesses.contains(adapter.id)
            let via = projectEntries.first { record in
                record.harness != adapter.id && placements.contains(where: record.matches)
            }.flatMap { model.adapter($0.harness) }
            let readOnly = adapter.projectWriteDir == nil || entry.removedUpstreamAt != nil
            let state = own != nil ? L("專案") : via.map { L("經由 \($0.name) 讀取") } ?? (inherited ? L("繼承全域") : L("未開啟"))
            let shared = via != nil && via?.projectWriteDir == adapter.projectWriteDir
            let action = readOnly ? L("唯讀") : own != nil ? L("點一下關閉")
                : shared ? L("點一下切換共用入口的管理者") : L("點一下改為專案啟用")
            let git = own.map { $0.excludeFromGit ? L("已排除 Git 追蹤，使用捷徑。可在「更多動作」變更。")
                : L("未排除 Git 追蹤，使用可提交的獨立副本。可在「更多動作」變更。") }
            let detail = [adapter.name + L("：") + state + L("，") + action, active.map { Paths.abbreviate($0.copy.entryPath) }, git]
                .compactMap { $0 }.joined(separator: "\n")
            let missing = own.map { !placements.contains(where: $0.matches) } ?? false
            return AgentSwitch(adapter: adapter, isOn: own != nil, via: via, warning: missing,
                               locked: readOnly, readOnly: readOnly, state: missing ? L("缺少入口") : state, detail: detail)
        }
        let managed = group.managementEntry != nil
        let readOnly = (projectScope ? adapter.projectWriteDir : adapter.writeDir) == nil
        let independent = projectScope || group.projectOwner != nil
        let usesGlobalSwitch = managed && !readOnly && !independent
        let globalSwitch: GlobalSkillSwitch? = usesGlobalSwitch ? GlobalSkillSwitch(
            configured: group.managementEntry?.harnesses.contains(adapter.id) == true,
            stored: model.storedCopies[group.name] != nil,
            foundInGlobalScan: model.globalResults.first { $0.adapter.id == adapter.id }?.placements
                .contains { $0.copy.name == group.name }
        ) : nil
        let isOn = usesGlobalSwitch ? globalSwitch == .on
            : active != nil || placements.contains { $0.state == .runtimeCandidate }
        let via = !independent && (!managed || !isOn) ? active.flatMap { p in
            if p.rootPath == model.sharedTarget?.writeDir { return model.sharedTarget }
            return model.adapters.first { other in
                other.id != adapter.id && other.writeDir.map { dir in
                    return model.samePlace(Paths.expand(dir), p.rootPath)
                } == true
            }
        } : nil
        let configOff = active == nil && placements.contains { $0.state == .disabledInConfig }
        let locked = readOnly || !managed || independent
        let state = configOff ? L("已在 agent 設定中停用")
            : active?.state == .loadedDuplicate ? L("重複載入")
            : via.map { L("經由 \($0.name) 讀取") } ?? (isOn ? L("已開啟") : managed ? L("未開啟") : L("未安裝"))
        let adopts = !managed && !readOnly && via == nil && (management == .adopt || management == .chooseVersion)
        let action = locked && !adopts ? nil : isOn ? L("點一下關閉") : L("點一下開啟")
        let path = active.map { (projectScope ? model.copyStatus($0) + " · " : "") + Paths.abbreviate($0.copy.entryPath) }
        let detail = [adapter.name + L("：") + ([state, action].compactMap { $0 }.joined(separator: L("，"))),
                      path ?? placements.first.map { Words.shortState($0) },
                      globalSwitch == .missingEntrance ? L("未掃描到全域入口，開啟可重新建立") : nil,
                      configOff ? L("已在 \(adapter.name) 自己的設定中關閉，Tackroom 不會改動設定檔") : nil,
                      readOnly ? L("唯讀") : adopts ? L("會先預覽納入管理，再預覽這項變更。")
                          : !managed && !group.hasProjectCopy ? L("納入管理後才能在這裡開關") : nil,
                      independent || (!managed && group.hasProjectCopy) ? L("由專案資料夾提供") : nil,
                      readOnly ? Self.readOnlyWhy : nil]
            .compactMap { $0 }.joined(separator: "\n")
        return AgentSwitch(adapter: adapter, isOn: isOn, via: via, warning: globalSwitch == .missingEntrance || configOff,
                           locked: locked, readOnly: readOnly,
                           state: globalSwitch == .missingEntrance ? L("缺少入口") : state,
                           detail: detail)
    }

    private static var readOnlyWhy: String {
        L("Tackroom 僅寫入已實際驗證的 agent 資料夾。這些 agent 的資料夾尚未在 Mac 上驗證，因此僅顯示、不修改。")
    }

    // MARK: Receipt head

    /// The skill's particulars, printed at the head of its receipt. What needs
    /// a look comes first, in colour; then 來源, 更新 and 上下文 in full ink;
    /// the rest is kept for reference as a stub grid below a perforation, with
    /// where the skill is kept in its hint.
    private func receiptHeader(_ group: SkillGroup, entry: LockEntry?, copy: SkillCopy?, width: CGFloat) -> some View {
        let origin = model.provenance(of: group)
        let source = entry.flatMap { $0.source.hasPrefix("github:") ? String($0.source.dropFirst(7)) : nil }
            ?? origin.map(model.provenanceDetail) ?? sourceLong(entry)
        // The row shows the short form (「upstream/batch-direct」), the hint the whole address.
        let shortSource = Self.compactSource(source)
        var sourceItem = LeaderItem(key: L("來源"), value: shortSource, full: shortSource == source ? nil : source)
        if let url = entry == nil ? origin?.url : sourceURL(entry) { sourceItem.link = (L("打開"), { NSWorkspace.shared.open(url) }) }
        if let folder = model.projectFolder(for: group) {
            let location = LeaderItem(key: L("位置"), value: folder.relativePath, full: Paths.abbreviate(folder.path))
            if entry?.managedInPlace == true { sourceItem = location }
            if case .unknown = origin { sourceItem = location }
        }
        let hasSource = entry != nil || origin != nil
        let context = LeaderItem(key: L("上下文"), value: model.contextCharacters(of: group).map {
            $0 == 0 ? L("僅限指定，不佔用") : L("每次對話大約 \($0.formatted()) 字元")
        } ?? L("未開啟，不佔用"))
        let upstream = group.projectOwner == nil ? model.upstreamLine(group.name) : nil
        let updateNeedsLook = upstream.map { $0.tone == Theme.brand || $0.tone == Theme.amber } ?? false
        let copies = group.distinctCopies.count
        let stored = copy.map { Paths.abbreviate($0.resolvedPath ?? $0.entryPath) } ?? "—"

        // Needs a look: first, in colour.
        var attention: [LeaderItem] = []
        if let upstream, updateNeedsLook { attention.append(LeaderItem(key: L("更新"), value: upstream.text, tone: upstream.tone)) }
        if let health, !health.isEmpty { attention.append(LeaderItem(key: L("健檢"), value: L("\(health.count) 項建議"), tone: Theme.amber)) }
        if copies > 1 { attention.append(LeaderItem(key: L("副本"), value: L("\(copies) 份"), tone: Theme.amber)) }
        let quiet = group.issues.filter { model.dismissed.contains(group, $0) }
        if !quiet.isEmpty {
            attention.append(LeaderItem(key: L("提醒"), value: L("已忽略：") + quiet.map(Words.issueName).joined(separator: L("、")),
                                        link: (L("恢復提醒"), { withAnimation(Theme.ease) { quiet.forEach { model.setDismissed(group, $0, false) } } })))
        }
        // What one reads every time.
        var main: [LeaderItem] = hasSource ? [sourceItem] : []
        if let upstream, !updateNeedsLook { main.append(LeaderItem(key: L("更新"), value: upstream.text, tone: Theme.ink)) }
        main.append(context)
        let independent = model.adapters.filter { entry?.independentBases?[$0.id] != nil }.map(\.shortName)
        if !independent.isEmpty { main.append(LeaderItem(key: L("獨立版"), value: independent.joined(separator: L("、")))) }
        let variants = model.adapters.filter { entry?.variants?[$0.id] != nil && entry?.independentBases?[$0.id] == nil }.map(\.shortName)
            + (entry?.variants?[SharedSkills.id] == nil ? [] : [model.sharedTarget?.name].compactMap { $0 })
        if !variants.isEmpty { main.append(LeaderItem(key: L("適配版"), value: variants.joined(separator: L("、")))) }
        // Kept for reference.
        var minor: [LeaderItem] = []
        if let day = origin?.installedAt { minor.append(LeaderItem(key: L("安裝"), value: Self.day(day))) }
        if case .unknown(let seen?) = origin { minor.append(LeaderItem(key: L("出現"), value: Self.day(seen))) }
        if let commit = entry?.commit { minor.append(LeaderItem(key: L("版本"), value: Words.shortCommit(commit))) }
        if let date = installedDate(entry) { minor.append(LeaderItem(key: L("納入"), value: Self.day(date))) }
        if let date = model.updatedDate(of: group) { minor.append(LeaderItem(key: L("修改"), value: Self.day(date))) }
        switch healthReport {
        case .unavailable: minor.append(LeaderItem(key: L("健檢"), value: L("無法檢查")))
        case .checked(let items) where items.isEmpty: minor.append(LeaderItem(key: L("健檢"), value: L("沒有發現問題")))
        default: break
        }

        return VStack(alignment: .leading, spacing: 0) {
            ForEach(attention) { LeaderRow(item: $0) }
            ForEach(main) { LeaderRow(item: $0) }
            // The reference part, as a ticket's stub: below a perforation,
            // small names over their values in even columns.
            if !minor.isEmpty {
                RuleLine()
                    .stroke(Theme.selStroke, style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [0.5, 3]))
                    .frame(height: 1)
                    .padding(.top, 14).padding(.bottom, 12)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .topLeading),
                                         count: Self.stubColumns(minor.count, width: width)),
                          alignment: .leading, spacing: 10) {
                    ForEach(minor) { m in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(m.key).font(.system(size: 10.5)).foregroundStyle(Theme.ink3)
                            Text(m.value).font(Typeface.data(11)).monospacedDigit().foregroundStyle(Theme.ink2)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                }
                .contentShape(Rectangle())
                .hint(L("存放") + L("：") + stored)
                .padding(.bottom, 6)
            }
        }
    }

    /// 「git https://gitlab.com/team/skills.git · tools/pdf」 → 「gitlab.com/team/skills」;
    /// 「git file:///…/upstream/batch-direct」 → 「batch-direct」. The subfolder and the
    /// full address stay in the hover hint. Anything else is left as it is.
    nonisolated static func compactSource(_ source: String) -> String {
        var head = source.components(separatedBy: " · ")[0]
        if head.hasPrefix("git ") { head = String(head.dropFirst(4)) }
        guard let url = URL(string: head), let scheme = url.scheme, !url.path.isEmpty else { return source }
        var folders = url.path.split(separator: "/").map(String.init)
        if let last = folders.last, last.hasSuffix(".git") { folders[folders.count - 1] = String(last.dropLast(4)) }
        if scheme == "file" {
            head = folders.last ?? ""
        } else {
            head = ([url.host].compactMap { $0 } + folders).joined(separator: "/")
        }
        return head.isEmpty ? source : head
    }

    /// A skill installed from the web is stamped with the site and the day it arrived.
    private func postmark(_ name: String, entry: LockEntry?) -> AnyView? {
        guard let entry, let site = Postmark.site(of: entry.source), let date = installedDate(entry) else { return nil }
        return AnyView(Postmark(site: site, date: date, seed: name))
    }

    /// Columns for the receipt's stub, so no row is left with one lone item:
    /// four make two by two, otherwise rows of up to three.
    static func stubColumns(_ count: Int, width: CGFloat) -> Int {
        // 最窄的加算機紙張扣掉兩側留白後，三欄放不下一個完整日期。
        let limit = width < 350 || count == 4 ? 2 : 3
        return min(max(count, 1), limit)
    }

    private func installedDate(_ entry: LockEntry?) -> Date? {
        entry.flatMap { ISO8601DateFormatter().date(from: $0.installedAt) }
    }

    /// The local day, as the source stamp prints it, so the two never disagree across midnight UTC.
    private static func day(_ date: Date) -> String { Postmark.day(date) }

    // MARK: Helpers

    /// Source and scope, for the line under the description.
    private func scopeText(_ group: SkillGroup, entry: LockEntry?) -> [String] {
        var parts: [String] = []
        if let entry {
            parts.append(entry.source.hasPrefix("plugin:") ? L("外掛的獨立副本")
                         : entry.source.hasPrefix("github:") ? "GitHub" : entry.linkedPath != nil ? L("自訂資料夾")
                         : entry.remoteURL != nil ? "git" : L("本機建立"))
            if entry.hasLocalEdits == true { parts.append(L("含本機修改")) }
        } else if group.isHarnessOwned, model.provenance(of: group) == nil {
            parts.append(L("隨 agent 附帶"))
        }
        parts += model.scopeLabels(for: group)
        if group.placements.contains(where: { $0.state.isActive }) && group.placements.filter({ $0.state.isActive }).allSatisfy({ !$0.modelCanUse }) {
            parts.append(L("僅限指定"))
        }
        return parts
    }

    private func sourceLong(_ entry: LockEntry?) -> String {
        guard let entry else { return L("尚未納入 Tackroom 管理") }
        if entry.source.hasPrefix("plugin:") {
            return L("外掛的獨立副本") + " · " + entry.source.dropFirst(7).split(separator: "/").joined(separator: " · ")
        }
        if entry.source.hasPrefix("github:") { return String(entry.source.dropFirst(7)) + (entry.path.map { " · " + $0 } ?? "") }
        if let linked = entry.linkedPath { return L("自訂資料夾 \(Paths.abbreviate(linked))") }
        if entry.source.hasPrefix("git:") { return "git " + String(entry.source.dropFirst(4)) + (entry.path.map { " · " + $0 } ?? "") }
        if entry.source.hasPrefix("local:") { return L("從 \(String(entry.source.dropFirst(6))) 安裝") }
        return L("本機建立（未連結 GitHub）")
    }

    private func sourceURL(_ entry: LockEntry?) -> URL? {
        entry?.gitHubPage(folder: entry?.path)
    }

    private func users(of side: SkillGroup.ComparedCopy) -> String {
        let names = model.visibleAdapters.filter { side.harnessIDs.contains($0.id) }.map(\.name)
        return names.isEmpty ? Paths.abbreviate(side.copy.entryPath) : L("\(names.joined(separator: L("、"))) 用的")
    }

    private func toggleComparison(_ mode: ComparisonMode) {
        comparisonTarget = nil
        withAnimation(Theme.ease) { comparing = comparing == mode ? nil : mode }
    }

    private func driftInput(_ group: SkillGroup) -> Drift? {
        guard group.issues.contains(.drifted), let entry = model.lock.skills[group.name] else { return nil }
        let current = model.operations.store.location(of: group.name, entry: entry)
        return Drift(name: group.name, current: current, scan: model.lastScan, expanded: showingDrift)
    }

    @ViewBuilder
    private func driftComparison(_ group: SkillGroup) -> some View {
        if showingDrift, let input = driftInput(group) {
            VStack(alignment: .leading, spacing: 0) {
                label(L("外部修改"))
                if let changes = drift.value(for: input)?.changes {
                    DiffReceipt(changes: changes, left: L("上次記錄"), right: L("現在"))
                    HStack(spacing: 8) {
                        Spacer()
                        PillButton(title: L("復原到上次記錄…")) { let n = group.name; model.propose { $0.planRestoreDrift(n) } }
                        PillButton(title: L("保留修改…"), primary: true) { let n = group.name; model.propose { $0.planAcceptDrift(n) } }
                    }
                    .padding(.top, 10)
                } else if drift.value(for: input) != nil {
                    Text(L("無法核對檔案：\(group.name)")).font(Typeface.aux).foregroundStyle(Theme.amber)
                } else {
                    ProgressLine(title: L("正在比較檔案…")).padding(20)
                }
            }
            .transition(Motion.rise(-8))
        }
    }

    @ViewBuilder
    private func comparison(_ group: SkillGroup, notices: [Notice]) -> some View {
        if case .duplicates(let id) = comparing, let load = group.duplicateLoads.first(where: { $0.id == id }) {
            VStack(alignment: .leading, spacing: 0) {
                label(L("並排比較") + " · " + (model.adapter(id)?.name ?? id), hint: L("唯讀，不會修改檔案"))
                DuplicateComparison(load: load, item: item, reasons: notices.first { $0.harness == id }?.retainedEntries ?? [:])
                    .id(id)
            }
            .transition(Motion.rise(-8))
        } else if comparing == .shared, let stored = model.storedCopies[group.name] {
            let shared = model.unclaimedSharedCopies([group.name])
            if !shared.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    label(L("並排比較"), hint: L("唯讀，不會修改檔案"))
                    SharedComparison(stored: stored, copies: shared)
                }
                .transition(Motion.rise(-8))
            }
        } else if comparing == .versions, let pair = group.differingPair, let a = pair.left.copy.resolvedPath, let b = pair.right.copy.resolvedPath {
            let input = Comparison(old: a, new: b, scan: model.lastScan)
            VStack(alignment: .leading, spacing: 0) {
                label(L("並排比較"), hint: L("確認前不會進行任何變更。"))
                if let changes = copies.value(for: input) {
                    VStack(spacing: 10) {
                        DiffReceipt(changes: changes, left: users(of: pair.left), right: users(of: pair.right),
                                    empty: L("檔案內容相同，僅權限或捷徑不同。"),
                                    entries: (pair.left.copy, pair.right.copy))
                        let next: SkillFollowUp? = model.management(of: group, in: item) == .chooseVersion
                            ? .adopt(group.name, then: comparisonTarget) : nil
                        if let target = comparisonTarget, let adapter = model.adapter(target.harness) {
                            Text(target.on ? L("選擇版本後，繼續設定 \(adapter.shortName) 啟用。") : L("選擇版本後，繼續設定 \(adapter.shortName) 停用。"))
                                .font(Typeface.body).foregroundStyle(Theme.ink2)
                        }
                        HStack(spacing: 8) {
                            PillButton(title: L("採用左側版本…")) { model.propose(next: next) { $0.planUseOneCopy(group, keepPath: a) } }
                                .frame(maxWidth: .infinity)
                            PillButton(title: L("採用右側版本…")) { model.propose(next: next) { $0.planUseOneCopy(group, keepPath: b) } }
                                .frame(maxWidth: .infinity)
                        }
                        .padding(.top, 12)
                    }
                } else {
                    ProgressLine(title: L("正在比較檔案…")).padding(20)
                }
            }
            .task(id: input) {
                await copies.load(input) { Differ.compare(old: $0.old, new: $0.new) }
            }
            .transition(Motion.rise(-8))
        }
    }
}


/// A skill's description: two lines, so the name and the skill itself stay the
/// centre of the page. When there is more, a click opens the rest in place and
/// another folds it; a short one is plain text.
private struct SkillDescription: View {
    let text: String
    /// Screen check in a stand-in home only: `-mockDescriptionOpen YES` shows it opened.
    @State private var open = ProcessInfo.processInfo.environment["TACKROOM_HOME"]?.isEmpty == false
        && UserDefaults.standard.bool(forKey: "mockDescriptionOpen")
    @State private var foldedHeight: CGFloat = 0
    @State private var fullHeight: CGFloat = 0
    /// Reduce Motion: the new lines fade in instead of sliding open.
    @State private var faded = false
    /// 「拷貝簡介」 tints the text for a moment: the menu has closed, so the text confirms it.
    @State private var copied = false

    private var folds: Bool { fullHeight > foldedHeight + 1 }

    var body: some View {
        Group {
            if folds {
                // Text that can be selected keeps its clicks, so this one is copied from its menu.
                Button(action: toggle) { words(lines: open ? nil : 2).contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .modifier(LinkPointer())
                    .contextMenu {
                        Button(L("拷貝簡介")) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(text, forType: .string)
                            withAnimation(.easeOut(duration: 0.15)) { copied = true }
                            Task {
                                try? await Task.sleep(for: .milliseconds(600))
                                withAnimation(.easeOut(duration: 0.3)) { copied = false }
                            }
                        }
                    }
            } else {
                words(lines: 2).textSelection(.enabled)
            }
        }
        .background {
            RoundedRectangle(cornerRadius: 5).fill(Theme.brand.opacity(0.1))
                .padding(-4).opacity(copied ? 1 : 0)
        }
        .opacity(faded ? 0 : 1)
        .clipped()
        .background(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                words(lines: 2).onGeometryChange(for: CGFloat.self) { $0.size.height } action: { foldedHeight = $0 }
                words(lines: nil).onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
            }
            .hidden()
            .accessibilityHidden(true)
        }
        .frame(maxWidth: 540, alignment: .leading)
    }

    private func words(lines: Int?) -> some View {
        Text(text).font(Typeface.body).lineSpacing(4).lineLimit(lines)
            .foregroundStyle(Theme.ink2)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func toggle() {
        guard Theme.reduceMotion else {
            withAnimation(.easeInOut(duration: 0.2)) { open.toggle() }
            return
        }
        open.toggle()
        faded = true
        DispatchQueue.main.async { withAnimation(.easeOut(duration: 0.15)) { faded = false } }
    }
}

/// A notice's icon. It sits on the first line's baseline, so it stays level with
/// the words whatever is beside or below them.
private struct NoticeMark: View {
    static let gap: CGFloat = 6
    /// Where the words start: under them go the buttons that don't fit beside.
    static let indent: CGFloat = 16 + gap
    let icon: String
    let color: Color

    var body: some View {
        Image(systemName: icon).font(.system(size: 13)).foregroundStyle(color)
            .frame(width: 16, alignment: .leading)
            .accessibilityHidden(true)
    }
}

/// Screen check in a stand-in home only: `-mockAgents kiro,Windsurf,…` adds
/// agents (off, read only) to the detail pane's row, to see it with many: a
/// known agent's id gives that agent, any other name a made-up one.
@MainActor enum AgentStripDemo {
    static let extra: [HarnessAdapter] = {
        guard ProcessInfo.processInfo.environment["TACKROOM_HOME"]?.isEmpty == false,
              let names = UserDefaults.standard.string(forKey: "mockAgents") else { return [] }
        let tints = ["#0EA5E9", "#F59E0B", "#10B981", "#EF4444", "#8B5CF6", "#EC4899", "#14B8A6", "#64748B"]
        return names.split(separator: ",").enumerated().map { i, name in
            if var known = DefaultAdapters.all.first(where: { $0.id == name }) {
                known.writeDir = nil
                return known
            }
            var a = DefaultAdapters.devin
            a.id = "mock-\(i)"
            a.name = String(name)
            a.shortName = String(name)
            a.appPath = nil
            a.accentHex = tints[i % tints.count]
            a.writeDir = nil
            return a
        }
    }()
}

private extension View {
    /// A notice as a margin note: a hairline above, no card.
    func noticeRow() -> some View {
        padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .top) { Rectangle().fill(Theme.hair).frame(height: 0.5) }
    }
}
