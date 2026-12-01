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
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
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
    @Environment(AppModel.self) private var model
    let name: String
    let item: SidebarItem
    @State private var appeared = false
    @State private var shaking: String?
    @State private var shakeCount: CGFloat = 0
    @State private var comparing = false
    @State private var scrolled = false
    @State private var compareChanges: [FileChange]?
    @State private var showingDrift = false
    @State private var driftChanges: [FileChange]?
    @State private var driftWhitespaceOnly: Bool?
    @State private var health: [HealthFinding]?
    @State private var explainSubject: ExplainRequest.Subject?

    var body: some View {
        if let group = model.detailGroup(named: name, in: item) {
            ZStack(alignment: .topTrailing) {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        content(group, scrollTo: { id in proxy.scrollTo(id, anchor: .top) })
                            .onPreferenceChange(ExplainSubjectKey.self) { explainSubject = $0 }
                            .padding(EdgeInsets(top: 44, leading: 40, bottom: 0, trailing: 40))
                            .opacity(appeared ? 1 : 0)
                            .offset(y: appeared ? 0 : 6)
                            .scrollProbe()
                    }
                    .tracksScroll($scrolled)
                    .onAppear {
                        // Screen check in a stand-in home: `-detailScroll content` scrolls to a section.
                        if ProcessInfo.processInfo.environment["TACKROOM_HOME"] != nil,
                           let id = UserDefaults.standard.string(forKey: "detailScroll") {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { proxy.scrollTo(id, anchor: .top) }
                        }
                    }
                }
                // Top fade under the buttons.
                TopFade(visible: scrolled)
                topButtons(group)
                    .padding(.top, 14).padding(.trailing, 16)
            }
            // Checked again after every scan, so a file added or changed meanwhile shows up.
            .task(id: "\(model.shownCopy(of: group)?.entryPath ?? "")|\(model.shownCopy(of: group)?.contentHash ?? "")|\(model.lastScan?.timeIntervalSince1970 ?? 0)") {
                guard let copy = model.shownCopy(of: group) else { health = []; return }
                let result = await Task.detached(priority: .utility) { SkillHealth.check(copy) }.value
                if !Task.isCancelled { health = result }
            }
            .task(id: group.issues.contains(.drifted)) {
                guard group.issues.contains(.drifted) else { driftWhitespaceOnly = nil; return }
                let store = Store(), name = group.name
                let current = store.location(of: name, entry: model.lock.skills[name] ?? LockEntry(source: "", contentHash: "", harnesses: []))
                driftWhitespaceOnly = await Task.detached {
                    guard let recorded = store.recordedCopy(of: name) else { return nil }
                    defer { try? FileManager.default.removeItem(at: recorded) }
                    return Differ.whitespaceOnly(old: recorded.path, new: current)
                }.value
            }
            .onAppear {
                withAnimation(Theme.ease.speed(0.92)) { appeared = true }
                // Screen check in a stand-in home: `-openCompare YES`.
                if ProcessInfo.processInfo.environment["TACKROOM_HOME"] != nil, UserDefaults.standard.bool(forKey: "openCompare"),
                   differingPair(group) != nil { compare(group) }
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
            if differingPair(group) != nil {
                Button { compare(group) } label: { Label(L("比較兩份副本"), systemImage: "rectangle.split.2x1") }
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
        if !item.isProject, model.isManaged(group.name) {
            Button(role: .destructive) { let n = group.name; model.propose { $0.planRemove(n) } } label: {
                Label(L("移除…"), systemImage: "trash")
            }
        } else if model.adoptBlock(group, in: item) == nil {
            Button { let g = group; model.propose { $0.planAdopt(g) } } label: {
                Label(L("納入 Tackroom 管理…"), systemImage: "tray.and.arrow.down")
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

    @ViewBuilder
    private func content(_ group: SkillGroup, scrollTo: @escaping (String) -> Void) -> some View {
        let entry = group.managementEntry
        let copy = model.shownCopy(of: group)

        VStack(alignment: .leading, spacing: 0) {
            // One plain line, no badges: management state first, with the list's check mark.
            HStack(spacing: 0) {
                if !group.isHarnessOwned { ManageBadge(managed: entry != nil) }
                Text((group.isHarnessOwned ? "" : " · ") + scopeText(group, entry: entry))
                    .font(.system(size: 12)).foregroundStyle(Theme.ink2)
            }

            Text(group.name)
                .font(.system(size: 30, weight: .bold, design: .serif))
                .tracking(-0.54)
                .textSelection(.enabled)
                .padding(.top, 10)

            Text(group.description.isEmpty ? L("無說明") : group.description)
                .font(.system(size: 13.5))
                .lineSpacing(13.5 * 0.7 - 4)
                .foregroundStyle(Theme.ink2)
                .frame(maxWidth: 540, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .padding(.top, 10)

            SkillExplanation(group: group) {
                SkillTagRow(name: group.name)
            }
            .padding(.top, 14)

            notices(group)
            healthNotice
            driftComparison(group)
            comparison(group)

            label(L("使用的 agent"), icon: "rectangle.on.rectangle", tint: TagStyle.accent("blue")).id("agents")
            agentCard(group)

            label(L("內容"), icon: "doc.text", tint: TagStyle.accent("orange")).id("content")
            SkillDocument(copyPath: copy?.entryPath, folder: copy?.isFlatFile == true ? nil : copy?.resolvedPath,
                          entryFile: copy?.skillFile, scrollTo: scrollTo)
                .id(copy?.entryPath)

            label(L("資訊"), icon: "doc.plaintext", tint: TagStyle.accent("teal"))
            skillCard(group, entry: entry, copy: copy)

            Color.clear.frame(height: 48)
        }
    }

    private func label(_ text: String, icon: String, tint: Color, trailing: String? = nil, hint: String? = nil) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 10)).foregroundStyle(tint)
            Text(text).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.ink2).hint(hint)
            Spacer()
            if let trailing { Text(trailing).font(.system(size: 11)).foregroundStyle(Theme.ink3) }
        }
        .padding(.top, 30).padding(.bottom, 10)
    }

    // MARK: Notices

    @ViewBuilder
    private func notices(_ group: SkillGroup) -> some View {
        let list = noticeList(group)
        if !list.isEmpty {
            VStack(spacing: 8) {
                ForEach(list, id: \.head) { n in
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: n.red ? "exclamationmark.octagon" : n.neutral ? "tray.and.arrow.down" : "exclamationmark.triangle")
                            .font(.system(size: 13))
                            .foregroundStyle(n.red ? Theme.red : (n.neutral ? Theme.ink2 : Theme.amber))
                            .frame(width: 28, height: 28)
                            .background(RoundedRectangle(cornerRadius: 8).fill((n.red ? Theme.red : (n.neutral ? Theme.ink2 : Theme.amber)).opacity(0.13)))
                        // Buttons sit beside the text when it fits on one line, else below it.
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 12) {
                                noticeText(n).fixedSize(horizontal: true, vertical: false)
                                Spacer(minLength: 6)
                                noticeButtons(n)
                            }
                            VStack(alignment: .leading, spacing: 8) {
                                noticeText(n)
                                noticeButtons(n).padding(.leading, n.dismiss == nil ? 0 : -10)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14))
                    .card()
                    .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: -6)),
                                            removal: .opacity.combined(with: .scale(scale: 0.97, anchor: .top))))
                }
            }
            .padding(.top, 12)
        }
        let quiet = group.issues.filter { model.dismissed.contains(group, $0) }
        if !quiet.isEmpty {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle").font(.system(size: 11)).foregroundStyle(Theme.ink3)
                Text(L("已忽略：") + quiet.map(Words.issueName).joined(separator: L("、")))
                    .font(.system(size: 11.5)).foregroundStyle(Theme.ink2)
                Spacer()
                Button("恢復提醒") { withAnimation(Theme.ease) { quiet.forEach { model.setDismissed(group, $0, false) } } }
                    .buttonStyle(HoverTint(radius: 12, hPad: 8, height: 24)).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Theme.ink)
            }
            .padding(.top, 10)
        }
    }

    private func noticeText(_ n: Notice) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(n.head).font(.system(size: 12.5, weight: .semibold)).hint(n.why)
            if let text = n.text {
                Text(text).font(.system(size: 12.5)).foregroundStyle(Theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func noticeButtons(_ n: Notice) -> some View {
        HStack(spacing: 2) {
            if let dismiss = n.dismiss {
                Button("忽略", action: dismiss)
                    .buttonStyle(HoverTint(radius: 14, hPad: 10, height: 28))
                    .font(.system(size: 11.5)).foregroundStyle(Theme.ink2)
                    .controlHint(L("不再提醒；狀況變更時會重新顯示"), wash: false)
            }
            if let second = n.secondary {
                Button(second.title, action: second.run)
                    .buttonStyle(HoverTint(radius: 14, hPad: 10, height: 28))
                    .font(.system(size: 12, weight: .medium))
            }
            if let act = n.action {
                Button(act.title, action: act.run)
                    .buttonStyle(HoverTint(radius: 14, base: Theme.soft, hPad: 12, height: 28))
                    .font(.system(size: 12, weight: .semibold))
            }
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
    }

    private func noticeList(_ group: SkillGroup) -> [Notice] {
        var out: [Notice] = []
        if let update = model.update(for: group, in: item) {
            let high = model.severity(of: update) == .high
            let text: String
            switch update.local {
            case .none: text = high ? L("新版有高風險的改動。") : L("\(update.fromCommit ?? L("本機版")) → \(update.toCommit)")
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
                let names = group.activeHarnessIDs.compactMap { model.adapter($0)?.name }.joined(separator: L("、"))
                out.append(Notice(head: L("各 agent 使用的版本不同"), text: L("\(names) 各有一份，內容不一致。"),
                                  action: differingPair(group).map { _ in (comparing ? L("收起比較") : L("並排比較"), { compare(group) }) },
                                  why: L("Tackroom 逐一比對各份的所有檔案後發現內容不同，其中可能有較舊的版本。若為刻意保留，可選擇「忽略」。"),
                                  dismiss: quiet))
            case .drifted:
                let n = group.name
                out.append(Notice(head: L("在 Tackroom 外部被修改"),
                                  text: driftWhitespaceOnly == true ? L("只有空格或換行不同。") : L("檔案與上次記錄的內容不同。"),
                                  action: (L("保留修改…"), { model.propose { $0.planAcceptDrift(n) } }),
                                  secondary: (showingDrift ? L("收起修改") : L("查看修改"), { toggleDrift(group) }),
                                  why: L("檔案內容與 Tackroom 上次記錄的不同，可能由使用者或 agent 修改。選擇「保留」會記為本機版本，日後上游更新時將分別列出本機修改與作者修改；若要捨棄，請在比較下方選擇「還原」。")))
            case .duplicate(let id):
                let loaded = group.placements.filter { $0.harnessID == id && $0.state.isActive }
                let sameContent = Set(loaded.map { $0.copy.contentHash ?? $0.copy.entryPath }).count < loaded.count
                let g = group
                out.append(Notice(head: L("重複載入"), text: L("\(model.adapter(id)?.name ?? id) 會同時載入每一份。"),
                                  action: sameContent ? (L("移除多餘的捷徑…"), { model.propose { $0.planRemoveDuplicateLinks(g, harness: id) } }) : nil,
                                  why: L("此 agent 讀取的資料夾中有多份同名 skill，AI 可能收到不一致的說明。移除前會先列出要動哪些捷徑，之後可在紀錄裡恢復。"),
                                  dismiss: quiet))
            case .brokenLink:
                let g = group
                out.append(Notice(head: L("捷徑失效"), text: L("連結指向的資料夾已不存在，agent 無法載入。"), red: true,
                                  action: (L("移除失效的捷徑…"), { model.propose { $0.planRemoveBrokenLinks(g) } }),
                                  why: L("這是符號連結（symlink），但其目標位置不存在。移除的只是這個捷徑，之後可在紀錄裡恢復。"), dismiss: quiet))
            case .unused:
                let entry = model.lock.skills[group.name]
                let changes = (entry?.harnesses ?? []).map { ToggleChange(name: group.name, harness: $0, on: false) }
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
        if group.managementEntry == nil, !group.isHarnessOwned, out.isEmpty {
            if let why = model.adoptBlock(group, in: item) {
                out.append(Notice(head: L("未由 Tackroom 管理"), text: why, neutral: true))
            } else {
                out.append(Notice(head: L("尚未納入 Tackroom 管理"), neutral: true,
                                  action: (L("納入管理…"), { let g = group; model.propose { $0.planAdopt(g) } }),
                                  why: L("納入管理後，可為各 agent 開關並檢查更新。")))
            }
        }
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
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "stethoscope")
                    .font(.system(size: 13)).foregroundStyle(Theme.amber)
                    .frame(width: 28, height: 28)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.amber.opacity(0.13)))
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("健檢有 \(health.count) 項建議")).font(.system(size: 12.5, weight: .semibold))
                        .hint(L("檢查可能導致 agent 略過或誤用此 skill 的問題，以及分享前需留意的檔案。僅讀取，不會修改。"))
                    ForEach(health) { f in
                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                            Circle().fill(Theme.amber).frame(width: 4, height: 4).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
                            Text(f.text).font(.system(size: 12.5)).foregroundStyle(Theme.ink2)
                                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14))
            .card()
            .padding(.top, 8)
        }
    }

    // MARK: Agents card

    private func agentCard(_ group: SkillGroup) -> some View {
        let projectScope = item.isProject
        let managed = group.managementEntry != nil
        let adapters = model.installedAdapters
        return VStack(alignment: .leading, spacing: 0) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 8)], spacing: 8) {
                ForEach(adapters, id: \.id) { adapter in
                    agentTile(group, adapter: adapter, managed: managed, projectScope: projectScope)
                }
            }
            readOnlyNote(adapters)
        }
    }

    /// One agent as a tile: lit when the skill is on for it, quiet when off.
    /// The path and the reason for a lock live in the hover hint, not on the tile.
    @ViewBuilder
    private func agentTile(_ group: SkillGroup, adapter: HarnessAdapter, managed: Bool, projectScope: Bool) -> some View {
        let placements = group.placements.filter { $0.harnessID == adapter.id }
        let active = placements.first { $0.state.isActive }
        let readOnly = projectScope || group.projectOwner != nil || adapter.writeDir == nil
        let usesGlobalSwitch = managed && !readOnly
        let globalSwitch: GlobalSkillSwitch? = usesGlobalSwitch ? GlobalSkillSwitch(
            configured: group.managementEntry?.harnesses.contains(adapter.id) == true,
            stored: model.storedCopies[group.name] != nil,
            foundInGlobalScan: model.globalResults.first { $0.adapter.id == adapter.id }?.placements
                .contains { $0.copy.name == group.name }
        ) : nil
        let isOn = usesGlobalSwitch ? globalSwitch == .on
            : active != nil || placements.contains { $0.state == .runtimeCandidate }
        let via = managed && !isOn ? active.flatMap { p in
            model.adapters.first { other in
                other.id != adapter.id && other.writeDir.map { dir in
                    let d = Paths.expand(dir)
                    return (Paths.realpath(d) ?? d) == (Paths.realpath(p.rootPath) ?? p.rootPath)
                } == true
            }
        } : nil
        let configOff = isOn && active == nil && placements.contains { $0.state == .disabledInConfig }
        let locked = readOnly || !managed
        let key = group.name + adapter.id
        // Only states worth a second line get one; plain on and off do not.
        let note: String? = globalSwitch == .missingEntrance ? L("入口遺失")
            : configOff ? L("在 \(adapter.name) 設定中關閉")
            : via.map { L("經由 \($0.name)") }
            ?? (shaking == key ? (readOnly ? L("唯讀") : L("請先納入管理")) : nil)
        let path = active.map { (projectScope ? model.copyStatus($0) + " · " : "") + Paths.abbreviate($0.copy.entryPath) }
        let detail = [path ?? (placements.first.map { Words.shortState($0) } ?? (managed ? L("未開啟") : L("未安裝"))),
                      globalSwitch == .missingEntrance ? L("未掃描到全域入口，開啟可重新建立") : nil,
                      configOff ? L("已在 \(adapter.name) 自己的設定中關閉，Tackroom 不會改動設定檔") : nil,
                      via.map { L("經由 \($0.name) 的資料夾使用中") },
                      readOnly ? L("唯讀") : (!managed ? L("納入管理後才能在這裡開關") : nil)]
            .compactMap { $0 }.joined(separator: "\n")
        let lit = isOn || via != nil
        HStack(spacing: 10) {
            AgentLogo(adapter: adapter, size: 22)
                .saturation(lit ? 1 : 0)
                .opacity(lit ? 1 : 0.55)
            VStack(alignment: .leading, spacing: 1) {
                Text(adapter.name).font(.system(size: 13, weight: .medium))
                    .foregroundStyle(lit ? Theme.ink : Theme.ink2)
                    .lineLimit(1)
                if let note {
                    Text(note).font(.system(size: 10.5))
                        .foregroundStyle(shaking == key ? Theme.amber : Theme.ink3)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if locked {
                Image(systemName: "lock.fill").font(.system(size: 10))
                    .foregroundStyle(shaking == key ? Theme.amber : Theme.ink3)
                    .modifier(Shake(amount: shaking == key ? shakeCount : 0))
                    .accessibilityLabel(readOnly ? L("唯讀") : L("未管理"))
            } else {
                // The whole tile is the button; the switch only shows the state.
                BrandSwitch(isOn: isOn, label: adapter.name) {}
                    .allowsHitTesting(false)
                    .opacity(model.isWriting ? 0.5 : 1)
            }
        }
        .padding(.leading, 12).padding(.trailing, 12)
        .frame(height: 50)
        .background {
            let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
            shape.fill(lit ? Theme.card : Color.clear)
                .shadow(color: .black.opacity(lit ? 0.04 : 0), radius: 3, y: 1)
                .overlay(shape.strokeBorder(lit ? Theme.brand.opacity(0.28) : Theme.hair,
                                            style: StrokeStyle(lineWidth: lit ? 1 : 0.8, dash: via != nil ? [3, 3] : [])))
        }
        .contentShape(Rectangle())
        .hint(detail, wash: false)
        .onTapGesture {
            if locked {
                shaking = key
                withAnimation(.easeInOut(duration: 0.36)) { shakeCount += 1 }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { if shaking == key { shaking = nil } }
            } else if !model.isWriting {
                model.toggle(group.name, harness: adapter.id, on: !isOn, in: item)
            }
        }
        .animation(Theme.ease, value: lit)
    }

    @ViewBuilder
    private func readOnlyNote(_ adapters: [HarnessAdapter]) -> some View {
        let names = adapters.filter { $0.writeDir == nil }.map(\.name)
        if !names.isEmpty {
            Text(L("Tackroom 目前僅能檢視 \(names.joined(separator: L("、")))"))
                .font(.system(size: 11.5)).foregroundStyle(Theme.ink2)
                .hint(L("Tackroom 僅寫入已實際驗證的 agent 資料夾。這些 agent 的資料夾尚未在 Mac 上驗證，因此僅顯示、不修改。"))
                .padding(.top, 6).padding(.horizontal, 4)
        }
    }

    // MARK: Skill card

    private func skillCard(_ group: SkillGroup, entry: LockEntry?, copy: SkillCopy?) -> some View {
        let scripts = copy?.resolvedPath.map(model.scriptCount) ?? 0
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                stat("\(copy?.fileCount ?? 0)", L("檔案"), color: Theme.ink)
                Theme.line.frame(width: 0.5)
                stat("\(scripts)", L("程式"), color: scripts > 0 ? Theme.amber : Theme.ink)
                Theme.line.frame(width: 0.5)
                stat("\(group.distinctCopies.count)", L("副本"), color: Theme.ink)
            }
            .padding(.vertical, 12)
            .overlay(alignment: .bottom) { Theme.line.frame(height: 1) }

            VStack(spacing: 0) {
                ruled(L("來源"), sourceLong(entry))
                if group.projectOwner == nil, let line = model.upstreamLine(group.name) {
                    ruled(L("更新"), line.text, color: line.tone)
                }
                ruled(L("上下文用量"), model.contextCharacters(of: group).map {
                    $0 == 0 ? L("僅限指定，不佔用") : L("每次對話大約 \($0.formatted()) 字元")
                } ?? L("未開啟，不佔用"))
                if let health {
                    ruled(L("健檢"), health.isEmpty ? L("沒有發現問題") : L("\(health.count) 項建議"),
                          color: health.isEmpty ? Theme.green : Theme.amber)
                }
                ruled(L("最後更新"), model.updatedDate(of: group).map { $0.formatted(date: .long, time: .omitted) } ?? "—")
                if let entry, let date = ISO8601DateFormatter().date(from: entry.installedAt) {
                    ruled(L("納入管理"), date.formatted(date: .long, time: .omitted))
                }
                ruled(L("存放位置"), copy.map { Paths.abbreviate($0.resolvedPath ?? $0.entryPath) } ?? "—", mono: true, last: true)
            }
            .padding(EdgeInsets(top: 4, leading: 16, bottom: 10, trailing: 16))
        }
        .card()
    }

    private func stat(_ value: String, _ label: String, color: Color) -> some View {
        VStack(spacing: 3) {
            Text(value).font(.system(size: 21, weight: .semibold, design: .rounded).monospacedDigit()).foregroundStyle(color)
            Text(label).font(.system(size: 11)).foregroundStyle(Theme.ink3)
        }
        .frame(maxWidth: .infinity)
    }

    private func ruled(_ key: String, _ value: String, mono: Bool = false, last: Bool = false, color: Color = Theme.ink) -> some View {
        HStack(spacing: 0) {
            Text(key).font(.system(size: 11)).foregroundStyle(Theme.ink3).frame(width: 72, alignment: .leading)
            Text(value).font(mono ? .system(size: 11, design: .monospaced) : .system(size: 12))
                .foregroundStyle(color)
                .lineLimit(1).truncationMode(.middle).hint(value)
            Spacer(minLength: 0)
        }
        .frame(height: 32)
        .overlay(alignment: .bottom) { if !last { Theme.line.frame(height: 0.5) } }
    }

    // MARK: Helpers

    private func scopeText(_ group: SkillGroup, entry: LockEntry?) -> String {
        var parts: [String] = []
        if let entry {
            parts.append(entry.source.hasPrefix("github:") ? "GitHub" : entry.linkedPath != nil ? L("自訂資料夾")
                         : entry.remoteURL != nil ? "git" : L("本機建立"))
            if entry.hasLocalEdits == true { parts.append(L("含本機修改")) }
        } else if group.isHarnessOwned {
            parts.append(L("隨 agent 附帶"))
        }
        parts.append(group.projectOwner?.project.name ?? (group.hasProjectCopy ? L("專案") : L("全域")))
        if group.distinctCopies.count > 1 { parts.append(L("\(group.distinctCopies.count) 份副本")) }
        if group.placements.contains(where: { $0.state.isActive }) && group.placements.filter({ $0.state.isActive }).allSatisfy({ !$0.modelCanUse }) {
            parts.append(L("僅限指定"))
        }
        return parts.joined(separator: " · ")
    }

    private func sourceLong(_ entry: LockEntry?) -> String {
        guard let entry else { return L("尚未納入 Tackroom 管理") }
        if entry.source.hasPrefix("github:") { return String(entry.source.dropFirst(7)) + (entry.path.map { " · " + $0 } ?? "") }
        if let linked = entry.linkedPath { return L("自訂資料夾 \(Paths.abbreviate(linked))") }
        if entry.source.hasPrefix("git:") { return "git " + String(entry.source.dropFirst(4)) + (entry.path.map { " · " + $0 } ?? "") }
        if entry.source.hasPrefix("local:") { return L("從 \(String(entry.source.dropFirst(6))) 安裝") }
        return L("本機建立（未連結 GitHub）")
    }

    private func sourceURL(_ entry: LockEntry?) -> URL? {
        guard let entry, entry.source.hasPrefix("github:") else { return nil }
        var s = "https://github.com/" + entry.source.dropFirst(7)
        if let path = entry.path { s += "/tree/\(entry.ref ?? "HEAD")/" + path }
        return URL(string: s)
    }

    private func scriptCount(_ path: String) -> Int {
        guard let walker = FileManager.default.enumerator(atPath: path) else { return 0 }
        var n = 0
        for case let rel as String in walker {
            // Leftovers like __pycache__ or node_modules are not the skill's own programs.
            if Scanner.isIgnored((rel as NSString).lastPathComponent) { walker.skipDescendants(); continue }
            if Scanner.scriptExtensions.contains((rel as NSString).pathExtension.lowercased()) { n += 1 }
        }
        return n
    }

    /// Two copies with different content, each with the agents that use it.
    private func differingPair(_ group: SkillGroup) -> (a: SkillCopy, b: SkillCopy)? {
        guard group.issues.contains(.versionsDiffer) else { return nil }
        let copies = group.distinctCopies.filter { !$0.isBrokenLink && $0.resolvedPath != nil }
        guard let a = copies.first, let b = copies.first(where: { $0.contentHash != a.contentHash }) else { return nil }
        return (a, b)
    }

    private func users(of copy: SkillCopy, in group: SkillGroup) -> String {
        let ids = group.placements.filter { $0.copy.contentHash == copy.contentHash }.map(\.harnessID)
        let names = model.adapters.filter { ids.contains($0.id) }.map(\.name)
        return names.isEmpty ? Paths.abbreviate(copy.entryPath) : L("\(names.joined(separator: L("、"))) 用的")
    }

    /// Opens or closes the side-by-side comparison inside the pane.
    private func compare(_ group: SkillGroup) {
        withAnimation(Theme.ease) { comparing.toggle() }
        guard comparing, compareChanges == nil, let pair = differingPair(group),
              let a = pair.a.resolvedPath, let b = pair.b.resolvedPath else { return }
        Task {
            let changes = await Task.detached { Differ.compare(old: a, new: b) }.value
            withAnimation(Theme.ease) { compareChanges = changes }
        }
    }

    /// Recorded version next to the files now.
    private func toggleDrift(_ group: SkillGroup) {
        withAnimation(Theme.ease) { showingDrift.toggle() }
        guard showingDrift, driftChanges == nil, let entry = model.lock.skills[group.name] else { return }
        let store = Store(), name = group.name
        let current = store.location(of: name, entry: entry)
        Task {
            let changes = await Task.detached { () -> [FileChange] in
                guard let recorded = store.recordedCopy(of: name) else { return [] }
                defer { try? FileManager.default.removeItem(at: recorded) }
                return Differ.compare(old: recorded.path, new: current)
            }.value
            withAnimation(Theme.ease) { driftChanges = changes }
        }
    }

    @ViewBuilder
    private func driftComparison(_ group: SkillGroup) -> some View {
        if showingDrift, group.issues.contains(.drifted) {
            VStack(alignment: .leading, spacing: 0) {
                label(L("外部修改"), icon: "rectangle.split.2x1", tint: TagStyle.accent("purple"),
                      trailing: L("左：上次記錄　右：現在"))
                if let changes = driftChanges {
                    VStack(spacing: 10) {
                        ForEach(changes) { change in DiffCard(change: change, left: L("上次記錄"), right: L("現在")) }
                    }
                    HStack(spacing: 8) {
                        Spacer()
                        PillButton(title: L("還原成上次記錄…")) { let n = group.name; model.propose { $0.planRestoreDrift(n) } }
                        PillButton(title: L("保留修改…"), primary: true) { let n = group.name; model.propose { $0.planAcceptDrift(n) } }
                    }
                    .padding(.top, 10)
                } else {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(20)
                }
            }
            .transition(.opacity.combined(with: .offset(y: -8)))
        }
    }

    @ViewBuilder
    private func comparison(_ group: SkillGroup) -> some View {
        if comparing, let pair = differingPair(group) {
            VStack(alignment: .leading, spacing: 0) {
            label(L("並排比較"), icon: "rectangle.split.2x1", tint: TagStyle.accent("teal"),
                  hint: L("唯讀，不會修改檔案"))
            if let changes = compareChanges {
                VStack(spacing: 10) {
                    ForEach(changes) { change in
                        DiffCard(change: change, left: users(of: pair.a, in: group), right: users(of: pair.b, in: group))
                    }
                    if changes.isEmpty {
                        Text("檔案內容相同，僅權限或連結不同。").font(.system(size: 12)).foregroundStyle(Theme.ink2)
                    }
                    if let a = pair.a.resolvedPath, let b = pair.b.resolvedPath {
                        HStack(spacing: 8) {
                            Spacer()
                            let g = group
                            PillButton(title: L("統一使用 \(users(of: pair.a, in: group)) 的版本…")) { model.propose { $0.planUseOneCopy(g, keepPath: a) } }
                            PillButton(title: L("統一使用 \(users(of: pair.b, in: group)) 的版本…")) { model.propose { $0.planUseOneCopy(g, keepPath: b) } }
                        }
                        .padding(.top, 4)
                    }
                }
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(20)
            }
            }
            .transition(.opacity.combined(with: .offset(y: -8)))
        }
    }
}


/// 「已管理」 or 「未管理」 with the same check mark as the list, as plain text.
struct ManageBadge: View {
    let managed: Bool

    var body: some View {
        HStack(spacing: 4) {
            if managed { ManagedMark(size: 11) } else {
                Circle().strokeBorder(Theme.ink3, style: StrokeStyle(lineWidth: 1, dash: [2, 1.6])).frame(width: 10.5, height: 10.5)
            }
            Text(managed ? L("已管理") : L("未管理")).font(.system(size: 12, weight: .semibold))
        }
        .foregroundStyle(managed ? Theme.green : Theme.ink2)
        .hint(managed ? L("由 Tackroom 保管：可為各 agent 開關、檢查上游更新，並偵測與還原外部修改。")
              : L("Tackroom 僅顯示，不會修改，也不檢查更新。"), wash: false)
    }
}
