import SwiftUI
import TackroomKit

/// First launch: where things stand and three ways in, in the detail pane
/// (no pop-up). Closes for good once a way is picked or it is dismissed.
struct WelcomePanel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let groups = model.groups(for: .overview, search: false).filter { !$0.isHarnessOwned }
        let attention = groups.filter { model.needsAttention($0, in: .overview) }.count
        let unmanaged = groups.filter { $0.managementEntry == nil }.count
        let agents = model.installedAdapters.count

        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                Text(L("歡迎使用 Tackroom"))
                    .font(.system(size: 30, weight: .bold, design: .serif))
                    .tracking(-0.54)
                    .hint(L("Tackroom 不會自己改動任何檔案，每次變更都會先給你看，之後也能恢復。"))
                Text(L("在這台 Mac 上找到 \(agents) 個 agent、\(groups.count) 個 skill。"))
                    .font(.system(size: 13.5)).foregroundStyle(Theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 540, alignment: .leading)
                    .padding(.top, 10)

                VStack(spacing: 0) {
                    step(number: 1,
                         title: attention > 0 ? L("先看需要留意的 \(attention) 個") : L("目前沒有需要留意的 skill"),
                         hint: L("例如捷徑失效、同一個 skill 被載入兩次、作者有新版本。每一項都會說明原因和建議做法。"),
                         button: attention > 0 ? L("查看") : nil) {
                        model.listFilter = .attention
                        model.closeWelcome()
                    }
                    step(number: 2,
                         title: L("把常用的 skill 納入管理"),
                         text: unmanaged > 0
                             ? L("目前有 \(unmanaged) 個尚未管理。")
                             : L("每個 skill 都已由 Tackroom 管理。"),
                         hint: L("納入管理後可以為各 agent 開關、自動檢查更新，改錯了也能恢復。"),
                         button: unmanaged > 0 ? L("查看未管理的") : nil) {
                        model.manageFilter = .unmanaged
                        model.closeWelcome()
                    }
                    step(number: 3,
                         title: L("安裝一個新的 skill"),
                         hint: L("貼上 GitHub 網址，或把資料夾、.zip 拖進視窗。安裝前會先顯示內容與風險。"),
                         button: L("安裝…"), last: true) {
                        model.closeWelcome()
                        model.showingInstall = true
                    }
                }
                .card()
                .padding(.top, 24)

                Button { model.closeWelcome() } label: {
                    Text("知道了，直接開始").font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.ink2)
                }
                .buttonStyle(.plain)
                .padding(.top, 16)
            }
            .padding(EdgeInsets(top: 72, leading: 36, bottom: 40, trailing: 36))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .dragsWindow()
    }

    private func step(number: Int, title: String, text: String? = nil, hint: String, button: String?, last: Bool = false,
                      action: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Text("\(number)")
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundStyle(Theme.brand)
                .frame(width: 26, height: 26)
                .background(Circle().fill(Theme.brand.opacity(0.12)))
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.ink)
                    .hint(hint)
                if let text {
                    Text(text).font(.system(size: 12)).foregroundStyle(Theme.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            if let button { PillButton(title: button, action: action) }
        }
        .padding(16)
        .overlay(alignment: .bottom) { if !last { Theme.line.frame(height: 0.5) } }
    }
}
