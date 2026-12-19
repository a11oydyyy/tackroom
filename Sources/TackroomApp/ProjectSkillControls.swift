import SwiftUI
import TackroomKit

struct ProjectManagementItems: View {
    @EnvironmentObject private var model: AppModel
    let folder: ProjectSkillFolder
    var onChoose: (() -> Void)?

    var body: some View {
        Group {
            Button {
                onChoose?()
                let source = folder
                model.propose { $0.planManageProjectSkill(source) }
            } label: {
                Label(L("在原處管理…"), systemImage: "folder.badge.plus")
            }
            Button {
                onChoose?()
                let source = folder
                model.propose { $0.planManageProjectSkill(source, globalCopy: true) }
            } label: {
                Label(L("建立全域副本…"), systemImage: "square.on.square")
            }
        }
        .labelStyle(.titleAndIcon)
        .waitsWhile(model.directWriteBlocked) { model.waitReason }
    }
}

struct StopProjectManagement: View {
    @EnvironmentObject private var model: AppModel
    let name: String
    let owner: ProjectReceipts.Owner

    var body: some View {
        Button {
            let (skill, current) = (name, owner)
            model.propose { $0.planProjectVersion(skill, project: current.project, entry: current.entry, action: .stop) }
        } label: {
            Label(L("停止管理…"), systemImage: "minus.circle")
        }
        .waitsWhile(model.directWriteBlocked) { model.waitReason }
    }
}

struct ManageBadge: View {
    let management: SkillManagement
    let inPlace: Bool
    let adopt: (() -> Void)?
    let replayMark: Bool
    @State private var replay = 0
    @State private var choosingScope: ProjectSkillFolder?
    @Environment(\.operationProgress) private var progress
    /// The adoption preview this badge starts turns on the badge itself.
    private let place = WorkPlace.preview("manage")

    var body: some View {
        Group {
            switch management {
            case .managed:
                HStack(spacing: 5) {
                    ManagedMark(size: 13, replay: replay)
                    Text(L("已管理")).foregroundStyle(Theme.ink2)
                }
                .hint(inPlace ? L("保留專案原件，可比較與復原已記錄的版本。") : L("已由 Tackroom 管理"), wash: false)
            case .project(let folder):
                Button { choosingScope = folder } label: { actionLabel }
                    .buttonStyle(HoverTint(radius: 8, hPad: 6, height: 22))
                    .padding(.horizontal, -6)
                    .popover(item: $choosingScope, arrowEdge: .bottom) { selected in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(selected.project.name).font(Typeface.aux).foregroundStyle(Theme.ink3)
                                .lineLimit(1).truncationMode(.middle).padding(.horizontal, 10).padding(.vertical, 4)
                            ProjectManagementItems(folder: selected, onChoose: { choosingScope = nil })
                                .buttonStyle(HoverTint(radius: 8, hPad: 10, height: 30))
                        }
                        .padding(6).frame(maxWidth: 290).fixedSize()
                    }
                    .id(folder)
            case .adopt, .chooseVersion:
                if let adopt {
                    Button {
                        if let progress { progress.pressing(place, adopt) } else { adopt() }
                    } label: {
                        Group {
                            if let progress { WorkLabel(.place(progress, place)) { actionLabel } } else { actionLabel }
                        }
                        .foregroundStyle(Theme.brand)
                        .padding(.horizontal, 6).frame(height: 22)
                    }
                    .buttonStyle(HoverTint(radius: 8)).padding(.horizontal, -6)
                }
            case .unavailable(let reason):
                HStack(spacing: 4) {
                    Image(systemName: "lock").font(.system(size: 10))
                    Text(reason.count > 20 ? L("唯讀") : reason)
                }
                .hint(reason, wash: false)
            }
        }
        .font(Typeface.aux)
        .whenChanged(of: management == .managed) { _, now in if now && replayMark { replay += 1 } }
    }

    private var actionLabel: some View {
        let compare = management == .chooseVersion
        return HStack(spacing: 4) {
            Image(systemName: compare ? "square.split.2x1" : "plus.circle")
            Text(compare ? L("比較並納管…") : L("納入管理…"))
        }
        .font(Typeface.aux).foregroundStyle(Theme.brand).fixedSize()
    }
}

struct ProjectVersionNotice: View {
    @EnvironmentObject private var model: AppModel
    let name: String
    let owner: ProjectReceipts.Owner
    let version: ProjectVersion?
    @State private var comparing = false

    var body: some View {
        if let version {
            if version.changed {
                FlowRow(spacing: 6) {
                    Text(L("專案檔案已變更")).foregroundStyle(Theme.amber).frame(height: 26)
                    Button(L("比較版本")) { comparing = true }
                    Menu {
                        Button(L("記錄目前版本…")) { propose(.record) }
                        Button(L("復原到上次記錄…")) { propose(.restore) }
                    } label: {
                        Image(systemName: "ellipsis.circle").frame(width: 20, height: 26)
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().frame(height: 26)
                    .accessibilityLabel(L("版本管理"))
                }
                .font(Typeface.aux).buttonStyle(HoverTint(radius: 10, hPad: 6, height: 26))
                .waitsWhile(model.directWriteBlocked) { model.waitReason }
                .padding(.top, 12)
                .sheet(isPresented: $comparing) {
                    SkillComparison(old: version.snapshot, new: version.path, left: L("上次記錄"),
                                    right: L("目前版本"), title: name).environmentObject(model)
                }
            }
        } else {
            Text(L("無法核對專案檔案與記錄")).font(Typeface.aux).foregroundStyle(Theme.amber).padding(.top, 12)
        }
    }

    private func propose(_ action: ProjectVersionAction) {
        let (skill, current) = (name, owner)
        model.propose { $0.planProjectVersion(skill, project: current.project, entry: current.entry, action: action) }
    }
}
