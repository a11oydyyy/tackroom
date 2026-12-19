import SwiftUI
import AppKit
import TackroomKit

/// Agent instruction and reference files (CLAUDE.md, AGENTS.md, DESIGN.md …),
/// global and per project, readable and editable in place.
struct DocsView: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage("docGroupsOpen") private var storedGroupOverrides = "{}"
    @State private var selected: String?
    @Namespace private var ns

    private var groupOverrides: [String: Bool] {
        (try? JSONDecoder().decode([String: Bool].self, from: Data(storedGroupOverrides.utf8))) ?? [:]
    }

    var body: some View {
        let sections = (
            [(key: "global", title: L("全域"), docs: model.globalDocs)]
            + model.projects.map { (key: $0.id.uuidString, title: $0.name, docs: model.projectDocs[$0.id] ?? []) }
        ).filter { !$0.docs.isEmpty }
        let projectsOpenByDefault = sections.filter { $0.key != "global" }.count <= 3
        let overrides = groupOverrides
        let all = sections.flatMap(\.docs)
        let current = all.first { $0.path == selected } ?? all.first

        HStack(spacing: 0) {
            ListColumn(strong: L("文件"), rest: all.isEmpty ? L("尚未找到文件。") : L("\(all.count) 份文件。"),
                       hint: L("列出全域的 CLAUDE.md、AGENTS.md、GEMINI.md，以及已登記專案最上層的 .md 檔。")
                           + "\n\n" + L("每次儲存都會記錄，並可復原。"), page: .docs) {
                DocSyncCard().padding(.horizontal, 2)
                ForEach(sections, id: \.key) { section in
                    let isOpen = overrides[section.key] ?? (section.key == "global" || projectsOpenByDefault)
                    DisclosureGroupHeader(title: section.title, n: section.docs.count, isOpen: isOpen,
                                          hasHiddenDraft: !isOpen && section.docs.contains { model.docDrafts[$0.path] != nil }) {
                        let keys = NSEvent.modifierFlags.contains(.option) ? sections.map(\.key) : [section.key]
                        setGroups(keys, open: !isOpen)
                    }
                    if isOpen {
                        ForEach(section.docs) { doc in
                            TileRow(icon: "M4 1.8h5.5L12.5 5v9.2H4zM9.5 1.8V5h3M6 8h4.5M6 10.5h4.5",
                                    color: doc.readBy != nil ? Theme.brand : Theme.ink2,
                                    isSelected: doc.path == current?.path, namespace: ns) {
                                HStack {
                                    Text(doc.name).font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
                                    Spacer()
                                    if model.docDrafts[doc.path] != nil {
                                        Text("未儲存").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.amber)
                                    }
                                }
                                .frame(height: 19)
                                Text(Paths.abbreviate((doc.path as NSString).deletingLastPathComponent))
                                    .font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Theme.ink2)
                                    .lineLimit(1).truncationMode(.head).frame(height: 17)
                                Text(doc.readBy ?? L("參考文件"))
                                    .font(.system(size: 11)).foregroundStyle(doc.readBy != nil ? Theme.ink2 : Theme.ink3)
                                    .frame(height: 16).padding(.top, 3)
                            }
                            .onTapGesture {
                                model.recordInteraction()
                                withAnimation(Theme.selection) { selected = doc.path }
                            }
                        }
                    }
                }
            } footer: { EmptyView() }

            DetailPane {
                if let current {
                    DocEditor(doc: current).id(current.path)
                } else {
                    EmptyDetail(title: L("沒有文件"), hint: L("登記專案後，專案中的 AGENTS.md、DESIGN.md 等文件會顯示於此。"))
                }
            }
        }
        .onAppear { model.refreshDocs() }
    }

    private func setGroups(_ keys: [String], open: Bool) {
        var overrides = groupOverrides
        for key in keys { overrides[key] = open }
        guard let data = try? JSONEncoder().encode(overrides) else { return }
        withAnimation(Theme.spring) {
            storedGroupOverrides = String(decoding: data, as: UTF8.self)
        }
    }
}

private struct DisclosureGroupHeader: View {
    let title: String
    let n: Int
    let isOpen: Bool
    let hasHiddenDraft: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .lastTextBaseline, spacing: 6) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
                    .animation(Theme.reduceMotion ? nil : Theme.spring, value: isOpen)
                    .frame(width: 10)
                Text(title).fontWeight(.semibold)
                Text("\(n)").monospacedDigit()
                if hasHiddenDraft {
                    Circle().fill(Theme.amber).frame(width: 6, height: 6)
                }
                Spacer()
            }
            .font(.system(size: 11))
            .foregroundStyle(Theme.ink3)
            .padding(EdgeInsets(top: 0, leading: 12, bottom: 8, trailing: 12))
            .frame(height: 34, alignment: .bottom)
            .contentShape(Rectangle())
        }
        .buttonStyle(HoverButtonStyle())
        .accessibilityLabel(L("\(title)（\(n) 份文件）"))
        .accessibilityValue(isOpen ? L("已展開") : hasHiddenDraft ? L("已收合，含未儲存的文件") : L("已收合"))
        .accessibilityAddTraits(.isHeader)
        .controlHint(L("按住 ⌥ 點按可全部展開或收合"), wash: false)
    }
}

struct DocEditor: View {
    @EnvironmentObject private var model: AppModel
    let doc: AgentDoc
    @State private var original: String?
    @State private var text = ""
    @State private var editing = false
    @State private var conflict = false
    @State private var saving = false
    @State private var appeared = false

    private var changed: Bool { original != nil && text != original }

    var body: some View {
        ZStack(alignment: .bottom) {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 8) {
                            Text("文件").font(.system(size: 10, weight: .semibold, design: .monospaced)).tracking(0.7)
                                .foregroundStyle(Theme.ink2)
                                .padding(.horizontal, 7).frame(height: 20)
                                .background(RoundedRectangle(cornerRadius: 6).fill(Theme.pillBg))
                            ResultSlot(feedback: model.feedback, subject: .document(doc.path)) {
                                let path = Paths.abbreviate(doc.path)
                                if path != doc.name {
                                    Text(path).foregroundStyle(Theme.ink2).lineLimit(1).truncationMode(.head)
                                }
                            }.font(.system(size: 12))
                        }
                        Text(doc.name).font(Typeface.name()).tracking(-0.45)
                            .hint(doc.readBy.map { $0 + L("，每次開始工作時都會遵循。") } ?? L("參考文件，agent 不會自動讀取。"))
                            .padding(.top, 10)

                        if conflict {
                            HStack(spacing: 10) {
                                Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.amber)
                                Text("編輯期間，此檔案已被其他程式修改。").font(.system(size: 12.5))
                                Spacer()
                                PillButton(title: L("載入最新版本")) { load(force: true) }
                                    .disabled(saving)
                                PillButton(title: L("保留本機版本"), primary: true) { save(force: true) }
                                    .disabled(saving)
                                    .waitsWhile(model.directWriteBlocked) { model.waitReason }
                            }
                            .padding(14).card().padding(.top, 18)
                        }

                        Group {
                            if original == nil {
                                Text("無法讀取此檔案。").font(.system(size: 12.5)).foregroundStyle(Theme.ink2)
                            } else if editing {
                                TextEditor(text: $text)
                                    .disabled(saving)
                                    .font(.system(size: 13, design: .monospaced))
                                    .scrollContentBackground(.hidden)
                                    .frame(height: 560)
                                    .whenChanged(of: text) { model.docDrafts[doc.path] = changed ? text : nil }
                            } else if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                Text("文件為空，按「編輯」開始撰寫。").font(.system(size: 12.5)).foregroundStyle(Theme.ink2)
                            } else {
                                ReadingText(lines: text.components(separatedBy: "\n"), file: doc.path,
                                            scrollTo: { id in withAnimation(Theme.ease) { proxy.scrollTo(id, anchor: .top) } })
                            }
                        }
                        .padding(EdgeInsets(top: 20, leading: 22, bottom: 22, trailing: 22))
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.paper)
                            .shadow(color: .black.opacity(0.07), radius: 10, y: 4)
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(editing ? Theme.brandSoft : Theme.hair, lineWidth: editing ? 1.2 : 0.5)))
                        .padding(.top, 22)

                        Color.clear.frame(height: 100)
                    }
                    .padding(EdgeInsets(top: 44, leading: 40, bottom: 0, trailing: 40))
                    .arrives(appeared)
                }
            }

            ActionDock {
                if editing {
                    if changed { Text("未儲存").font(.system(size: 11.5)).foregroundStyle(Theme.amber).padding(.horizontal, 8) }
                    PillButton(title: changed ? L("放棄修改") : L("完成")) {
                        withAnimation(Theme.ease) {
                            text = original ?? ""; model.docDrafts[doc.path] = nil; editing = false; conflict = false
                        }
                    }
                    .disabled(saving)
                    PillButton(title: L("儲存"), primary: true, work: .place(model.progress, WorkPlace.docSave(doc.path))) { save(force: false) }
                        .keyboardShortcut("s")
                        .disabled(!changed || saving)
                        .waitsWhile(model.directWriteBlocked) { model.waitReason }
                } else {
                    PillButton(title: L("在 Finder 顯示")) { NSWorkspace.shared.selectFile(doc.path, inFileViewerRootedAtPath: "") }
                    PillButton(title: L("編輯"), primary: true) { withAnimation(Theme.ease) { editing = true } }
                        .disabled(original == nil)
                }
            }
        }
        .onAppear {
            load(force: false)
            withAnimation(Theme.arrival) { appeared = true }
        }
    }

    private func load(force: Bool) {
        original = model.readDoc(doc)
        if !force, let draft = model.docDrafts[doc.path] {
            text = draft; editing = true
        } else {
            text = original ?? ""
            model.docDrafts[doc.path] = nil
        }
        conflict = false
    }

    private func save(force: Bool) {
        // Someone else changed the file while it was open: ask first.
        guard !saving else { return }
        let onDisk = model.readDoc(doc)
        if !force, onDisk != original {
            withAnimation(Theme.ease) { conflict = true }
            return
        }
        saving = true
        let saved = text
        model.saveDoc(doc, text: saved, expected: onDisk) { error in
            saving = false
            if error == nil {
                withAnimation(Theme.ease) {
                    original = saved
                    editing = text != saved || model.docDrafts[doc.path] != nil
                    conflict = false
                }
            }
        }
    }
}
