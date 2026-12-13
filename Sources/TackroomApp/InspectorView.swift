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

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage).font(.system(size: 13))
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
            Image(systemName: "ellipsis").font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.ink2)
                .frame(width: 32, height: 28)
                .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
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
    /// The agent icons and the receipt join a frame after the head: the page
    /// is still fading in, and building it all at once made one long frame.
    @State private var settled = false
    @State private var shaking: String?
    @State private var shakeCount: CGFloat = 0
    /// Why the clicked agent can't be switched here, beside the icons for a moment.
    @State private var shakeReason: String?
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
    @State private var health: [HealthFinding]?
    @State private var explainSubject: ExplainRequest.Subject?

    var body: some View {
        if let group = model.detailGroup(named: name, in: item) {
            let input = driftInput(group)
            // The fade and buttons float over the page as overlays, so sizing the
            // pane never has to measure the scrolling page against them.
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    content(group, scrollTo: { id in proxy.scrollTo(id, anchor: .top) })
                        .onPreferenceChange(ExplainSubjectKey.self) { explainSubject = $0 }
                        .padding(EdgeInsets(top: 48, leading: 40, bottom: 0, trailing: 40))
                        .arrives(appeared)
                        .scrollProbe($scrolled)
                }
                .tracksScroll()
                .onAppear {
                    // Screen check in a stand-in home: `-detailScroll content` scrolls to a section.
                    if Paths.standInHome() != nil,
                       let id = UserDefaults.standard.string(forKey: "detailScroll") {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { proxy.scrollTo(id, anchor: .top) }
                    }
                }
            }
            // Top fade under the buttons.
            .overlay(alignment: .top) { TopFade(visible: scrolled) }
            .overlay(alignment: .topTrailing) {
                topButtons(group)
                    .padding(.top, 14).padding(.trailing, 16)
            }
            // Checked again after every scan, so a file added or changed meanwhile shows up.
            .task(id: "\(model.shownCopy(of: group)?.entryPath ?? "")|\(model.shownCopy(of: group)?.contentHash ?? "")|\(model.lastScan?.timeIntervalSince1970 ?? 0)") {
                guard let copy = model.shownCopy(of: group) else { health = []; return }
                let result = await model.tracked(L("正在檢查技能…"), priority: .utility) { SkillHealth.check(copy) }.value
                if !Task.isCancelled { health = result }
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
            .onAppear {
                withAnimation(Theme.ease.speed(0.92)) { appeared = true }
                DispatchQueue.main.async { settled = true }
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
            if let subject = explainSubject {
                if let waiting = model.explanation(for: subject, status: .waiting) {
                    Button { model.cancelExplanation(waiting) } label: { Label(L("取消等待 agent 回覆"), systemImage: "xmark.circle") }
                } else {
                    Button { model.askForExplanation(subject) } label: { Label(L("取得 agent 說明"), systemImage: "text.bubble") }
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
        }
        Divider()
        if model.adoptBlock(group, in: item) == nil {
            Button { let g = group; model.propose { $0.planAdopt(g) } } label: {
                Label(L("納入 Tackroom 管理…"), systemImage: "tray.and.arrow.down")
            }
        }
        if model.canDelete(group, in: item) {
            RemoveFromAgentMenu(group: group, item: item)
            Button(role: .destructive) { model.proposeDelete([group.name], in: item) } label: {
                Label(L("刪除…"), systemImage: "trash")
            }
        }
        if case .project(let pid) = item, let current = model.project(pid), let project = group.projectOwner?.project,
           Paths.realpath(current.path) == Paths.realpath(project.path) {
            Button(role: .destructive) { let n = group.name; model.propose { $0.planProjectRemove(n, project: project) } } label: {
                Label(L("從此專案移除…"), systemImage: "trash")
            }
        }
    }

    // MARK: Body

    /// Name, description, one line of particulars, the agents as a row of
    /// icons, then the skill's own text on a receipt: the content is the
    /// centre of the page, and everything else is printed at its head.
    @ViewBuilder
    private func content(_ group: SkillGroup, scrollTo: @escaping (String) -> Void) -> some View {
        let entry = group.managementEntry
        let copy = model.shownCopy(of: group)

        VStack(alignment: .leading, spacing: 0) {
            Text(group.name)
                .font(Typeface.name())
                .tracking(-0.45)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)

            // At most four lines, so a long description never pushes the skill
            // itself down the page; the whole text is in the hint.
            Text(group.description.isEmpty ? L("無說明") : group.description)
                .font(.system(size: 13.5))
                .lineSpacing(5)
                .lineLimit(4)
                .foregroundStyle(Theme.ink2)
                .frame(maxWidth: 540, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .hint(group.description.count > 160 ? group.description : nil, wash: false)
                .padding(.top, 8)

            SkillExplanation(group: group) {
                metaLine(group, entry: entry)
            }
            .padding(.top, 10)

            notices(group)
            healthNotice
            driftComparison(group)
            comparison(group)

            if settled { settledPart(group, entry: entry, copy: copy, scrollTo: scrollTo) }

            Color.clear.frame(height: 48)
        }
    }

    @ViewBuilder
    private func settledPart(_ group: SkillGroup, entry: LockEntry?, copy: SkillCopy?, scrollTo: @escaping (String) -> Void) -> some View {
            if let removed = entry?.removedUpstreamAt {
                Label(L("上游已移除，預計於 \(removed.addingTimeInterval(14 * 86400).formatted(date: .abbreviated, time: .omitted)) 清理"), systemImage: "clock")
                Button(L("保留為本機副本")) { model.propose { $0.planKeepLocal(group.name) } }
            } else if let plugin = group.plugin {
                PluginSkillActions(group: group, plugin: plugin).id("agents").padding(.top, 18)
            } else {
                agentRow(group).id("agents").padding(.top, 18)
                VariantControls(group: group)
            }

            let scripts = copy?.resolvedPath.map(model.scriptCount) ?? 0
            SkillDocument(copyPath: copy?.entryPath, folder: copy?.isFlatFile == true ? nil : copy?.resolvedPath,
                          entryFile: copy?.skillFile,
                          fileSummary: L("共 \(copy?.fileCount ?? 0) 個檔案") + " · " + L("\(scripts) 個程式"),
                          scrollTo: scrollTo,
                          header: AnyView(receiptHeader(group, entry: entry, copy: copy)),
                          margin: { AnyView(MarginNote(skill: group.name, headHovered: $0)) },
                          sourceStamp: postmark(group.name, entry: entry),
                          // Aged from the copy on show, the same file its text comes from.
                          wear: ReceiptAge.wear(since: [installedDate(entry), model.updatedDate(file: copy?.skillFile)].compactMap { $0 }.max()),
                          wearSeed: group.name)
                .id(copy?.entryPath)
                .padding(.top, 20)
                .id("content")
    }

    /// 「✓ 已管理 · GitHub · 全域 · ● 開發工具 ＋」: management, source, scope and tags as one line.
    private func metaLine(_ group: SkillGroup, entry: LockEntry?) -> some View {
        // A managed skill's source is on the receipt; the line keeps its state and scope.
        let parts = entry != nil ? Array(scopeText(group, entry: entry).dropFirst()) : scopeText(group, entry: entry)
        let origin = model.provenance(of: group)
        return FlowRow(spacing: 6) {
            if !group.isHarnessOwned {
                let block = entry == nil ? model.adoptBlock(group, in: item) : nil
                // 「未管理」 is itself the way into management.
                ManageBadge(managed: entry != nil, blocked: block,
                            adopt: entry == nil && block == nil ? { let g = group; model.propose { $0.planAdopt(g) } } : nil)
                    .frame(height: 22)
            }
            // Where an unmanaged skill came from, as far as this Mac can tell.
            if let origin {
                HStack(spacing: 6) {
                    if !group.isHarnessOwned { separator }
                    ProvenanceTag(name: group.name, origin: origin)
                }
                .frame(height: 22)
            }
            ForEach(Array(parts.enumerated()), id: \.offset) { i, part in
                HStack(spacing: 6) {
                    if i > 0 || !group.isHarnessOwned || origin != nil { separator }
                    Text(part)
                }
                .frame(height: 22)
            }
            // Tags are a group of their own: set apart by space, not by a dot.
            Color.clear.frame(width: 6, height: 22)
            SkillTagRow(name: group.name, plain: true)
        }
        .font(Typeface.aux).foregroundStyle(Theme.ink3)
    }

    private var separator: some View {
        Text("·").foregroundStyle(Theme.ink3.opacity(0.7)).accessibilityHidden(true)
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
    private func notices(_ group: SkillGroup) -> some View {
        let list = noticeList(group)
        if !list.isEmpty {
            // Plain rows between hairlines rather than cards, so they read as
            // margin notes and the skill itself stays the centre of the page.
            VStack(spacing: 0) {
                ForEach(list, id: \.id) { n in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: n.red ? "exclamationmark.octagon" : n.neutral ? "tray.and.arrow.down" : "exclamationmark.triangle")
                            .font(.system(size: 13))
                            .foregroundStyle(n.red ? Theme.red : (n.neutral ? Theme.ink2 : Theme.amber))
                            .frame(width: 18, height: 18)
                        // Buttons sit beside the text when it fits on one line, else below it.
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 12) {
                                noticeText(n).fixedSize(horizontal: true, vertical: false)
                                Spacer(minLength: 6)
                                HStack(spacing: 2) { noticeButtons(n) }.fixedSize()
                            }
                            VStack(alignment: .leading, spacing: 8) {
                                noticeText(n)
                                FlowRow(spacing: 2) { noticeButtons(n) }.padding(.leading, n.dismiss == nil ? 0 : -10)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .noticeRow()
                    .transition(Theme.reduceMotion ? .opacity : .asymmetric(insertion: .opacity.combined(with: .offset(y: -6)),
                                            removal: .opacity.combined(with: .scale(scale: 0.97, anchor: .top))))
                }
            }
            .padding(.top, 16)
        }
    }

    private func noticeText(_ n: Notice) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(n.head).font(.system(size: 12.5, weight: .semibold)).hint(n.why)
            if let text = n.text {
                Text(text).font(Typeface.aux).foregroundStyle(Theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private func noticeButtons(_ n: Notice) -> some View {
        if let dismiss = n.dismiss {
            Button("忽略", action: dismiss)
                .buttonStyle(HoverTint(radius: 14, hPad: 10, height: 28))
                .font(.system(size: 11.5)).foregroundStyle(Theme.ink2)
                .controlHint(L("不再提醒；狀況變更時會重新顯示"), wash: false)
        }
        if let second = n.secondary {
            Button(second.title, action: second.run)
                .buttonStyle(HoverTint(radius: 14, hPad: 10, height: 28))
                .font(.system(size: 12))
        }
        if let act = n.action {
            Button(act.title, action: act.run)
                .buttonStyle(HoverTint(radius: 14, hPad: 10, height: 28))
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.brand)
        }
    }

    struct Notice {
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
                let compare = group.duplicateLoads.isEmpty ? L("並排比較") : L("比較不同版本")
                out.append(Notice(head: L("各 agent 使用的版本不同"),
                                  action: (comparing == .versions ? L("收起比較") : compare, { toggleComparison(.versions) }),
                                  why: L("Tackroom 逐一比對各份的所有檔案後發現內容不同，其中可能有較舊的版本。若為刻意保留，可選擇「忽略」。"),
                                  dismiss: quiet))
            case .drifted:
                let n = group.name
                out.append(Notice(head: L("在 Tackroom 外部被修改"),
                                  text: drift.value(for: driftInput(group))?.whitespaceOnly == true ? L("只有空格或換行不同。") : L("檔案與上次記錄的內容不同。"),
                                  action: (L("保留修改…"), { model.propose { $0.planAcceptDrift(n) } }),
                                  secondary: (showingDrift ? L("收起修改") : L("查看修改"), { withAnimation(Theme.ease) { showingDrift.toggle() } }),
                                  why: L("檔案內容與 Tackroom 上次記錄的不同，可能由使用者或 agent 修改。選擇「保留」會記為本機版本，日後上游更新時將分別列出本機修改與作者修改；若要捨棄，請在比較下方選擇「還原」。")))
            case .duplicate(let id):
                let agent = model.adapter(id)?.name ?? id
                let mode = ComparisonMode.duplicates(id)
                var notice = Notice(head: L("重複載入"), text: L("\(agent) 會同時載入每一份。"),
                                    why: L("可並排檢視入口與檔案。只能移除內容相同且可安全移除的全域捷徑。"),
                                    dismiss: quiet, harness: id)
                if group.duplicateLoads.contains(where: { $0.id == id }) {
                    notice.action = (comparing == mode ? L("收起比較") : L("並排比較"), { toggleComparison(mode) })
                }
                if group.hasDuplicateShortcut(for: id) {
                    notice.secondary = (L("移除多餘的捷徑…"), { model.propose { $0.planRemoveDuplicateLinks(group, harness: id) } })
                }
                out.append(notice)
            case .brokenLink:
                let g = group
                out.append(Notice(head: L("捷徑失效"), text: L("連結指向的資料夾已不存在，agent 無法載入。"), red: true,
                                  action: (L("移除失效的捷徑…"), { model.propose { $0.planRemoveBrokenLinks(g) } }),
                                  why: L("這是符號連結（symlink），但其目標位置不存在。移除的只是這個捷徑，之後可在紀錄裡恢復。"), dismiss: quiet))
            case .unused:
                let entry = model.lock.skills[group.name]
                let changes = (entry?.harnesses ?? []).filter { model.agentVisibility[$0] != false }.map { ToggleChange(name: group.name, harness: $0, on: false) }
                let advice = entry == nil ? L("納入管理後可一次關閉，日後隨時重新開啟。") : L("可對所有 agent 關閉，日後隨時重新開啟。")
                out.append(Notice(head: L("最近 30 天未使用"),
                                  neutral: true,
                                  action: changes.isEmpty ? nil : (L("全部關閉…"), { let c = changes; model.propose { $0.planToggleMany(c, title: L("關閉未使用的 \(group.name)")) } }),
                                  why: advice + "\n\n" + L("Tackroom 僅能從 Claude Code 與 Codex 的對話紀錄判斷是否使用（僅統計名稱）；其他 agent 無法取得紀錄，因此不會顯示此標示。開啟中的 skill 每次對話都會佔用部分上下文空間。"),
                                  dismiss: quiet))
            case .problem(let text):
                out.append(Notice(head: L("格式有誤"), text: text,
                                  why: L("SKILL.md 開頭的名稱或說明格式不正確，部分 agent 可能會略過。"), dismiss: quiet))
            }
        }
        // Not managed yet: said by 「未管理」 on the line of particulars, with the way in beside it.
        if group.isOffEverywhere, out.isEmpty {
            out.append(Notice(head: L("目前沒有 agent 使用"), text: L("檔案仍保存在 Tackroom。"), neutral: true,
                              why: L("於下方開啟任一 agent 即可恢復。")))
        }
        return out
    }

    /// Health findings join the other notices at the top; nothing shows when all is well.
    @ViewBuilder
    private var healthNotice: some View {
        if let health, !health.isEmpty {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "stethoscope")
                    .font(.system(size: 13)).foregroundStyle(Theme.amber)
                    .frame(width: 18, height: 18)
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
    private struct AgentSwitch: Identifiable {
        let adapter: HarnessAdapter
        let isOn: Bool
        /// Read through another agent's folder while its own switch is off.
        let via: HarnessAdapter?
        /// On, but the entrance is missing or the agent's own settings turn it off.
        let warning: Bool
        let locked: Bool
        let readOnly: Bool
        let detail: String
        var id: String { adapter.id }
    }

    /// 「使用的 agent」 and one 28 pt icon per agent: full color when on, grey
    /// when off, half-lit with a small ring when used through another agent.
    /// Click to switch; the hint names the agent and its state. When there are
    /// more agents than fit on one line, the ones that are off fold into a
    /// 「+N」 chip (see AgentStrip).
    private func agentRow(_ group: SkillGroup) -> some View {
        let adapters = model.installedAdapters + AgentStripDemo.extra
        let switches = adapters.map { agentSwitch(group, adapter: $0) }
        let on = switches.filter(\.isOn).count
        return VStack(alignment: .leading, spacing: 6) {
            AgentStrip(skill: group.name, switches: switches, notice: shakeReason != nil) { sw, keep in
                switchIcon(group, sw, keep: keep)
            } trailing: {
                onCount(on, indirect: switches.contains { $0.via != nil })
            }
            if !item.isProject, group.projectOwner == nil, !group.isHarnessOwned,
               let entry = group.managementEntry, let shared = model.sharedTarget {
                sharedRow(group.name, entry: entry, shared: shared)
            }
            if case .project(let id) = item, let project = model.project(id), group.projectOwner == nil,
               let entry = model.lock.skills[group.name] {
                projectModes(group.name, entry: entry, project: project, adapters: adapters)
            } else if group.projectOwner != nil {
                Text(L("這是專案獨立副本，請在專案資料夾中管理。")).font(Typeface.aux).foregroundStyle(Theme.ink2)
            } else if model.adoptBlock(group, in: item) == nil {
                HStack {
                    Text(L("納入管理後才能在這裡開關")).foregroundStyle(Theme.ink2)
                    Button(L("納入 Tackroom 管理…")) { model.propose { $0.planAdopt(group) } }
                        .buttonStyle(.link).disabled(model.isWriting)
                }.font(Typeface.aux)
            } else if item.isProject && group.managementEntry == nil && !group.isHarnessOwned {
                Text(L("專案副本由專案管理。要切換啟用範圍，請先納管全域技能。")).font(Typeface.aux).foregroundStyle(Theme.ink2)
            }
        }
    }

    private func sharedRow(_ name: String, entry: LockEntry, shared: HarnessAdapter) -> some View {
        let configured = entry.harnesses.contains(shared.id)
        let copies = model.unclaimedSharedCopies([name])
        let readers = model.installedAdapters.filter { model.sharedLoads[$0.id]?.contains(name) == true }.map(\.shortName)
        let path = model.sharedCopies[name]?.first.map { Paths.abbreviate($0.entryPath) } ?? SharedSkills.folder
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 7) {
                Image(systemName: "folder.badge.person.crop").foregroundStyle(Theme.ink2)
                Text(shared.name)
                Text(SharedSkills.folder).foregroundStyle(Theme.ink2).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                if !copies.isEmpty {
                    if model.storedCopies[name] != nil {
                        Button(comparing == .shared ? L("收起比較") : L("並排比較")) { toggleComparison(.shared) }
                            .buttonStyle(.link)
                    }
                    Button(L("納管現有副本…")) { model.propose { $0.planAdoptSharedCopies(copies) } }
                        .buttonStyle(.link)
                } else {
                    Toggle(shared.name, isOn: Binding(get: { configured }, set: { on in
                        model.propose { $0.planToggle(name, harness: shared.id, on: on) }
                    })).labelsHidden().toggleStyle(.switch).controlSize(.mini).tint(Theme.brand)
                        .disabled(!configured && entry.removedUpstreamAt != nil)
                }
            }
            if !readers.isEmpty {
                Text(L("從此處載入的 agent 有 \(readers.joined(separator: L("、")))"))
                    .foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
            if comparing == .shared, let stored = model.storedCopies[name], !copies.isEmpty {
                SharedComparison(stored: stored, copies: copies)
            }
        }
        .font(Typeface.aux).hint(path).disabled(model.isWriting || model.proposal != nil)
    }

    @ViewBuilder
    private func projectModes(_ name: String, entry: LockEntry, project: Project, adapters: [HarnessAdapter]) -> some View {
        let inherited = adapters.filter { entry.harnesses.contains($0.id) }.map(\.shortName)
        if !inherited.isEmpty {
            Text(L("繼承全域：\(inherited.joined(separator: L("、")))"))
                .font(Typeface.aux).foregroundStyle(Theme.ink2)
                .hint(L("點選 agent 可改為僅在指定專案開啟。"))
        }
        let deployments = entry.projectDeployments?.filter { $0.projectID == project.id } ?? []
        ForEach(deployments, id: \.harness) { deployment in
            if let agent = adapters.first(where: { $0.id == deployment.harness }) {
                Toggle(L("\(agent.shortName) · 排除 Git 追蹤"), isOn: Binding(
                    get: { deployment.excludeFromGit },
                    set: { excluded in
                        let change = ToggleChange(name: name, harness: agent.id, on: true)
                        model.propose { $0.planProjectToggle([change], project: project, excludeFromGit: excluded) }
                    }
                ))
                .font(Typeface.aux).toggleStyle(.switch).controlSize(.mini)
                .disabled(model.isWriting)
                .hint(L("開啟時使用捷徑，關閉時改為可提交的獨立副本。"))
            }
        }
    }

    private func switchIcon(_ group: SkillGroup, _ sw: AgentSwitch, keep: @escaping () -> Void) -> some View {
        AgentSwitchIcon(adapter: sw.adapter, isOn: sw.isOn, via: sw.via != nil, warning: sw.warning,
                        fixed: sw.locked || sw.readOnly, lockMark: sw.readOnly, hint: sw.detail,
                        shake: shaking == group.name + sw.id ? shakeCount : 0, busy: model.isWriting) {
            keep()
            tap(group, sw)
        }
    }

    /// 「已開啟 N 個」, or for a moment why the clicked agent can't be switched.
    private func onCount(_ on: Int, indirect: Bool) -> some View {
        Group {
            if let reason = shakeReason {
                Text(reason).foregroundStyle(Theme.amber)
            } else {
                Group {
                    if indirect { Text(L("單獨開啟 \(on) 個")) }
                    else if on == 0 { Text(L("都未開啟")) }
                    else { Odometer.inline(L("已開啟 \(on) 個"), on) }
                }
                .foregroundStyle(Theme.ink2)
            }
        }
        .font(Typeface.aux).monospacedDigit()
        .frame(height: 30).padding(.leading, 6)
        .animation(Theme.hoverFade, value: shakeReason)
        .animation(Theme.ease, value: on)
    }

    /// The agent icons on one line. Agents that are on (or read through
    /// another, or need a look) always show; the off ones fill what room is
    /// left in the usual agent order, and the rest fold into a 「+N」 chip
    /// that opens the full set in place. An icon clicked while this skill is
    /// shown keeps its place, so nothing slides away under the pointer.
    private struct AgentStrip<Icon: View, Trailing: View>: View {
        let skill: String
        let switches: [AgentSwitch]
        /// The trailing text is a passing notice (why a click did nothing), not the count.
        var notice = false
        @ViewBuilder let icon: (AgentSwitch, _ keep: @escaping () -> Void) -> Icon
        @ViewBuilder let trailing: () -> Trailing
        /// Remembered for every skill: someone who opened the full set keeps seeing it.
        @AppStorage("agentRowExpanded") private var expanded = false
        @State private var width = AgentStripMemory.width
        @State private var labelWidth = AgentStripMemory.label
        @State private var trailingWidth = AgentStripMemory.trailing
        @State private var chipWidth = AgentStripMemory.chip
        @State private var kept: Set<String> = []

        /// One icon and the gap before it.
        private static var slot: CGFloat { 30 + 6 }

        /// Whether every icon fits on the label's line (leaving out the count).
        private var allFit: Bool {
            width == 0 || labelWidth + CGFloat(switches.count) * Self.slot <= width
        }

        /// The icons to draw, in agent order, the ones folded into the chip,
        /// and whether 「已開啟 N 個」 has room. Icons come first: the count is
        /// left out when the line is full, since lit and grey icons say the same.
        private var plan: (shown: [AgentSwitch], folded: [AgentSwitch], count: Bool) {
            let iconsWidth = labelWidth + CGFloat(switches.count) * Self.slot
            if allFit || expanded {
                return (switches, [], width == 0 || (expanded && !allFit) || iconsWidth + 6 + trailingWidth <= width)
            }
            let room = max(0, Int((width - labelWidth - 6 - chipWidth) / Self.slot))
            let must = Set(switches.filter { $0.isOn || $0.via != nil || $0.warning || kept.contains($0.id) }.map(\.id))
            var extra = Array(switches.filter { !must.contains($0.id) }.prefix(max(0, room - must.count)).map(\.id))
            var folded = switches.filter { !must.contains($0.id) && !extra.contains($0.id) }
            // A chip for a single agent says less than the icon itself: fold two or none.
            if folded.count == 1 {
                guard extra.popLast() != nil else { return (switches, [], false) }
                folded = switches.filter { !must.contains($0.id) && !extra.contains($0.id) }
            }
            return (switches.filter { must.contains($0.id) || extra.contains($0.id) }, folded, false)
        }

        var body: some View {
            let (shown, folded, count) = plan
            FlowRow(spacing: 6) {
                Text(L("使用的 agent")).font(Typeface.aux).foregroundStyle(Theme.ink3)
                    .frame(height: 30).padding(.trailing, 4)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { labelWidth = $0; AgentStripMemory.label = $0 }
                ForEach(shown) { sw in
                    icon(sw) { kept.insert(sw.id) }
                        .transition(Theme.reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.8)))
                }
                if !folded.isEmpty || (expanded && !allFit) {
                    chip(folded)
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
                            if !folded.isEmpty { chipWidth = $0; AgentStripMemory.chip = $0 }
                        }
                }
                // A reason the click did nothing always shows, on the next line if need be.
                if count || notice {
                    trailing()
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
                            if !notice { trailingWidth = $0; AgentStripMemory.trailing = $0 }
                        }
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0; AgentStripMemory.width = $0 }
            .whenChanged(of: skill) { kept = [] }
        }

        /// The folded agents Tackroom only shows, as a second line of the chip's hint.
        private func readOnlyLine(_ folded: [AgentSwitch]) -> String {
            let n = folded.filter { $0.readOnly }.count
            return n == 0 ? "" : "\n" + L("其中 \(n) 個 agent 目前僅能檢視")
        }

        /// 「+N」 with the folded agents' faces, small and grey; 「收起」 once opened.
        private func chip(_ folded: [AgentSwitch]) -> some View {
            Button {
                withAnimation(Theme.reduceMotion ? nil : Theme.settle) { expanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    if folded.isEmpty {
                        Image(systemName: "chevron.left").font(.system(size: 9.5, weight: .semibold))
                        Text(L("收起"))
                    } else {
                        HStack(spacing: -6) {
                            ForEach(folded.prefix(3)) { sw in
                                AgentLogo(adapter: sw.adapter, size: 16, hinted: false)
                                    .saturation(0).opacity(0.5)
                                    .padding(1.5)
                                    .background(RoundedRectangle(cornerRadius: 5.5, style: .continuous).fill(Theme.soft))
                            }
                        }
                        Text("+\(folded.count)").monospacedDigit()
                    }
                }
                .font(Typeface.aux)
                .foregroundStyle(Theme.ink2)
                .padding(.horizontal, 9)
                .frame(height: 26)
                .background(Capsule().fill(Theme.soft))
                .frame(height: 30)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .controlHint(folded.isEmpty ? L("只顯示開啟中的 agent")
                         : L("其他未開啟的 agent：\(folded.map(\.adapter.name).joined(separator: L("、")))")
                            + readOnlyLine(folded), wash: false)
            .accessibilityLabel(folded.isEmpty ? L("收起") : L("另外 \(folded.count) 個 agent"))
        }
    }

    private func tap(_ group: SkillGroup, _ sw: AgentSwitch) {
        let key = group.name + sw.id
        if sw.locked {
            shaking = key
            shakeReason = sw.readOnly ? L("\(sw.adapter.name) 唯讀") : group.projectOwner != nil
                ? L("這是專案獨立副本，請在專案資料夾中管理。") : L("請先納入管理")
            withAnimation(.easeInOut(duration: 0.36)) { shakeCount += 1 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                if shaking == key { shaking = nil; shakeReason = nil }
            }
        } else if !model.isWriting {
            model.toggle(group.name, harness: sw.id, on: !sw.isOn, in: item, replacingSharedOwner: sw.via != nil)
        }
    }

    private func agentSwitch(_ group: SkillGroup, adapter: HarnessAdapter) -> AgentSwitch {
        let projectScope = item.isProject
        let placements = group.placements.filter { $0.harnessID == adapter.id }
        let active = placements.first { $0.state.isActive }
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
            let detail = [adapter.name, state, action, active.map { Paths.abbreviate($0.copy.entryPath) }]
                .compactMap { $0 }.joined(separator: "\n")
            let missing = own.map { !placements.contains(where: $0.matches) } ?? false
            return AgentSwitch(adapter: adapter, isOn: own != nil, via: via, warning: missing,
                               locked: readOnly, readOnly: readOnly, detail: detail)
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
        let via = managed && !isOn ? active.flatMap { p in
            if p.rootPath == model.sharedTarget?.writeDir { return model.sharedTarget }
            return model.adapters.first { other in
                other.id != adapter.id && other.writeDir.map { dir in
                    return model.samePlace(Paths.expand(dir), p.rootPath)
                } == true
            }
        } : nil
        let configOff = isOn && active == nil && placements.contains { $0.state == .disabledInConfig }
        let locked = readOnly || !managed || independent
        let state = isOn ? L("已開啟") : via.map { L("經由 \($0.name) 讀取") } ?? (managed ? L("未開啟") : L("未安裝"))
        let action = locked ? nil : isOn ? L("點一下關閉") : L("點一下開啟")
        let path = active.map { (projectScope ? model.copyStatus($0) + " · " : "") + Paths.abbreviate($0.copy.entryPath) }
        let detail = [adapter.name + L("：") + ([state, action].compactMap { $0 }.joined(separator: L("，"))),
                      path ?? placements.first.map { Words.shortState($0) },
                      globalSwitch == .missingEntrance ? L("未掃描到全域入口，開啟可重新建立") : nil,
                      configOff ? L("已在 \(adapter.name) 自己的設定中關閉，Tackroom 不會改動設定檔") : nil,
                      readOnly ? L("唯讀") : (!managed ? L("納入管理後才能在這裡開關") : nil),
                      independent ? L("專案副本由專案管理。要切換啟用範圍，請先納管全域技能。") : nil,
                      readOnly ? Self.readOnlyWhy : nil]
            .compactMap { $0 }.joined(separator: "\n")
        return AgentSwitch(adapter: adapter, isOn: isOn, via: via, warning: globalSwitch == .missingEntrance || configOff,
                           locked: locked, readOnly: readOnly, detail: detail)
    }

    private static var readOnlyWhy: String {
        L("Tackroom 僅寫入已實際驗證的 agent 資料夾。這些 agent 的資料夾尚未在 Mac 上驗證，因此僅顯示、不修改。")
    }

    // MARK: Receipt head

    /// The skill's particulars, printed at the head of its receipt. What needs
    /// a look comes first, in colour; then 來源, 更新 and 上下文 in full ink;
    /// the rest is kept for reference as a stub grid below a perforation, with
    /// where the skill is kept in its hint.
    private func receiptHeader(_ group: SkillGroup, entry: LockEntry?, copy: SkillCopy?) -> some View {
        let origin = model.provenance(of: group)
        let source = entry.flatMap { $0.source.hasPrefix("github:") ? String($0.source.dropFirst(7)) : nil }
            ?? origin.map(model.provenanceDetail) ?? sourceLong(entry)
        // The row shows the short form (「upstream/batch-direct」), the hint the whole address.
        let shortSource = Self.compactSource(source)
        var sourceItem = LeaderItem(key: L("來源"), value: shortSource, full: shortSource == source ? nil : source)
        if let url = entry == nil ? origin?.url : sourceURL(entry) { sourceItem.link = (L("打開"), { NSWorkspace.shared.open(url) }) }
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
        // Kept for reference.
        var minor: [LeaderItem] = []
        if let day = origin?.installedAt { minor.append(LeaderItem(key: L("安裝"), value: Self.day(day))) }
        if case .unknown(let seen?) = origin { minor.append(LeaderItem(key: L("出現"), value: Self.day(seen))) }
        if let commit = entry?.commit { minor.append(LeaderItem(key: L("版本"), value: Words.shortCommit(commit))) }
        if let date = installedDate(entry) { minor.append(LeaderItem(key: L("納入"), value: Self.day(date))) }
        if let date = model.updatedDate(of: group) { minor.append(LeaderItem(key: L("修改"), value: Self.day(date))) }
        if let health, health.isEmpty { minor.append(LeaderItem(key: L("健檢"), value: L("沒有發現問題"))) }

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
                                         count: Self.stubColumns(minor.count)),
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
    private static func stubColumns(_ count: Int) -> Int {
        count == 4 ? 2 : min(max(count, 1), 3)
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
        parts.append(group.projectOwner?.project.name ?? (group.hasProjectCopy ? L("專案") : L("全域")))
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
                        PillButton(title: L("還原成上次記錄…")) { let n = group.name; model.propose { $0.planRestoreDrift(n) } }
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
    private func comparison(_ group: SkillGroup) -> some View {
        if case .duplicates(let id) = comparing, let load = group.duplicateLoads.first(where: { $0.id == id }) {
            VStack(alignment: .leading, spacing: 0) {
                label(L("並排比較") + " · " + (model.adapter(id)?.name ?? id), hint: L("唯讀，不會修改檔案"))
                DuplicateComparison(load: load).id(id)
            }
            .transition(Motion.rise(-8))
        } else if comparing == .versions, let pair = group.differingPair, let a = pair.left.copy.resolvedPath, let b = pair.right.copy.resolvedPath {
            let input = Comparison(old: a, new: b, scan: model.lastScan)
            VStack(alignment: .leading, spacing: 0) {
                label(L("並排比較"), hint: L("確認前不會進行任何變更。"))
                if let changes = copies.value(for: input) {
                    VStack(spacing: 10) {
                        DiffReceipt(changes: changes, left: users(of: pair.left), right: users(of: pair.right),
                                    empty: L("檔案內容相同，僅權限或連結不同。"))
                        HStack(spacing: 8) {
                            PillButton(title: L("採用左側版本…")) { model.propose { $0.planUseOneCopy(group, keepPath: a) } }
                                .frame(maxWidth: .infinity)
                            PillButton(title: L("採用右側版本…")) { model.propose { $0.planUseOneCopy(group, keepPath: b) } }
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


/// 「已管理」 or 「未管理」 with the same check mark as the list, as plain text.
struct ManageBadge: View {
    let managed: Bool
    /// Why it can't be brought under management, when it can't.
    var blocked: String? = nil
    /// Brings it under management (shows the preview first); nil = only a word.
    var adopt: (() -> Void)? = nil
    /// The tick draws itself once, when the skill becomes managed.
    @State private var replay = 0
    /// Screen check in a stand-in home only: `-mockBadgeHover YES` draws it as under the pointer.
    @State private var hovering = ProcessInfo.processInfo.environment["TACKROOM_HOME"]?.isEmpty == false
        && UserDefaults.standard.bool(forKey: "mockBadgeHover")

    var body: some View {
        Group {
            if let adopt {
                // Under the pointer the word turns into what a click does.
                Button(action: adopt) { label(lit: hovering).padding(.horizontal, 6).frame(height: 22) }
                    .buttonStyle(HoverTint(radius: 8))
                    .padding(.horizontal, -6)
                    .onHover { hovering = $0 }
                    .animation(Theme.hoverFade, value: hovering)
                    .controlHint(L("點一下納入 Tackroom 管理：可為各 agent 開關、檢查上游更新。會先給你看預覽。"), wash: false)
            } else {
                label(lit: false)
                    .hint(managed ? L("由 Tackroom 保管：可為各 agent 開關、檢查上游更新，並偵測與還原外部修改。")
                          : L("Tackroom 僅顯示，不會修改，也不檢查更新。") + (blocked.map { "\n" + L("無法納入管理：") + $0 } ?? ""), wash: false)
            }
        }
        .whenChanged(of: managed) { _, now in if now { DispatchQueue.main.async { replay += 1 } } }
    }

    private func label(lit: Bool) -> some View {
        HStack(spacing: 5) {
            if managed {
                ManagedMark(size: 13, replay: replay)
            } else if lit {
                Image(systemName: "plus.circle").font(.system(size: 12)).foregroundStyle(Theme.brand)
                    .frame(width: 12, height: 12)
            } else {
                Circle().strokeBorder(Theme.ink3, style: StrokeStyle(lineWidth: 1, dash: [2, 1.6])).frame(width: 12, height: 12)
            }
            // Both words take the same room, so nothing beside them moves.
            ZStack(alignment: .leading) {
                if adopt != nil { Text(L("納入管理…")).opacity(lit ? 1 : 0).foregroundStyle(Theme.brand).fontWeight(.medium) }
                Text(managed ? L("已管理") : L("未管理")).opacity(lit ? 0 : 1).foregroundStyle(Theme.ink2)
            }
            .font(Typeface.aux)
        }
    }
}

/// The agent strip's widths from the last skill shown, so a new one lays out
/// right on its first frame.
@MainActor enum AgentStripMemory {
    static var width: CGFloat = 0
    static var label: CGFloat = 96
    static var trailing: CGFloat = 70
    static var chip: CGFloat = 80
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

/// One agent in the detail pane's row: its icon, lit or grey. Under the
/// pointer it rises a little on a soft wash, and a grey one takes some of
/// its colour back, a preview of switching it on; one Tackroom can't switch
/// gets the wash only. It gives one small pop when clicked.
struct AgentSwitchIcon: View {
    let adapter: HarnessAdapter
    let isOn: Bool
    var via = false
    var warning = false
    /// Tackroom cannot change this one; it shakes and says why instead.
    var fixed = false
    /// A small lock: Tackroom only shows this agent's skills.
    var lockMark = false
    let hint: String
    var shake: CGFloat = 0
    var busy = false
    let action: () -> Void
    @State private var pops = 0
    @State private var hovering = false

    /// Screen check in a stand-in home only: `-mockStripHover <agent id>` draws that icon under the pointer.
    private static let demoHover: String? = ProcessInfo.processInfo.environment["TACKROOM_HOME"]?.isEmpty == false
        ? UserDefaults.standard.string(forKey: "mockStripHover") : nil

    var body: some View {
        // Only a switch that a click would change answers the pointer with more than the wash.
        let live = hovering && !fixed && !busy
        Button {
            if !Theme.reduceMotion { pops += 1 }
            action()
        } label: {
            AgentLogo(adapter: adapter, size: 28, hinted: false)
                .saturation(isOn || via ? 1 : live ? 0.6 : 0)
                .opacity(isOn ? 1 : via ? 0.72 : live ? 0.7 : 0.38)
                .scaleEffect(live && !Theme.reduceMotion ? 1.06 : 1)
                .offset(y: live && !Theme.reduceMotion ? -1 : 0)
                .shadow(color: .black.opacity(live && isOn ? 0.12 : 0), radius: 3, y: 2)
                .overlay(alignment: .bottomTrailing) {
                    if via || warning {
                        Circle().fill(Theme.pane).frame(width: 10, height: 10)
                            .overlay(Circle().strokeBorder(warning ? Theme.amber : Theme.ink3, lineWidth: 1.5))
                            .offset(x: 3, y: 3)
                    } else if lockMark {
                        Circle().fill(Theme.pane).frame(width: 12, height: 12)
                            .overlay(Image(systemName: "lock.fill").font(.system(size: 6.5, weight: .semibold)).foregroundStyle(Theme.ink3))
                            .offset(x: 3, y: 3)
                    }
                }
                .modifier(AgentPop(pops: pops))
                .modifier(Shake(amount: shake))
                .frame(width: 30, height: 30)
                .background {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Theme.hover)
                        .frame(width: 36, height: 36)
                        .opacity(hovering ? 1 : 0)
                }
                .contentShape(Rectangle())
                .animation(Theme.ease, value: isOn)
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(h ? .tackroomSpring(duration: 0.22, bounce: 0.3) : Theme.hoverFade) { hovering = h } }
        .onAppear { if Self.demoHover == adapter.id { hovering = true } }
        .disabled(busy)
        .hint(hint, wash: false)
        .accessibilityLabel(adapter.name)
        .accessibilityValue(lockMark ? (isOn ? L("開啟，唯讀") : L("關閉，唯讀")) : (isOn ? L("開啟") : L("關閉")))
        .agentToggleTrait()
    }
}

private extension View {
    @ViewBuilder func agentToggleTrait() -> some View {
        if #available(macOS 14, *) { accessibilityAddTraits(.isToggle) } else { self }
    }

    /// A notice as a margin note: a hairline above, no card.
    func noticeRow() -> some View {
        padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .top) { Rectangle().fill(Theme.hair).frame(height: 0.5) }
    }
}

private struct AgentPop: ViewModifier {
    let pops: Int

    func body(content: Content) -> some View {
        if #available(macOS 14, *) {
            content.keyframeAnimator(initialValue: CGFloat(1), trigger: pops) { content, scale in
                content.scaleEffect(scale)
            } keyframes: { _ in
                KeyframeTrack {
                    CubicKeyframe(0.88, duration: 0.08)
                    CubicKeyframe(1.04, duration: 0.11)
                    CubicKeyframe(1, duration: 0.09)
                }
            }
        } else {
            content
        }
    }
}
