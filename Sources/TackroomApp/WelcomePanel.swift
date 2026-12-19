import SwiftUI
import TackroomKit

/// First launch: where things stand and three ways in, in the detail pane
/// (no pop-up). Closes for good once a way is picked or it is dismissed.
struct WelcomePanel: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let groups = model.groups(for: .overview, search: false).filter { !$0.isHarnessOwned }
        let attention = groups.filter { model.needsAttention($0, in: .overview) }.count
        let unmanaged = groups.filter { $0.managementEntry == nil }.count
        let agents = model.installedAdapters.count

        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                Text(L("歡迎使用 Tackroom"))
                    .font(Typeface.name())
                    .tracking(-0.54)
                Text(L("在此 Mac 上找到 \(agents) 個 agent、\(groups.count) 個 skill。"))
                    .font(.system(size: 13.5)).foregroundStyle(Theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 540, alignment: .leading)
                    .padding(.top, 10)

                VStack(spacing: 0) {
                    step(number: 1,
                         title: attention > 0 ? L("檢視需留意的 \(attention) 個") : L("目前沒有需要留意的 skill"),
                         hint: L("包括失效的捷徑、重複載入的 skill 和可用更新。"),
                         button: attention > 0 ? L("查看") : nil) {
                        model.listFilter = .attention
                        model.closeWelcome()
                    }
                    step(number: 2,
                         title: L("將常用的 skill 納入管理"),
                         text: unmanaged > 0
                             ? L("目前有 \(unmanaged) 個尚未管理。")
                             : L("每個 skill 都已由 Tackroom 管理。"),
                         hint: L("納入管理後可為各 agent 開關、自動檢查更新，並可恢復先前的狀態。"),
                         button: unmanaged > 0 ? L("檢視未管理項目") : nil) {
                        model.manageFilter = .unmanaged
                        model.closeWelcome()
                    }
                    step(number: 3,
                         title: L("安裝新的 skill"),
                         hint: L("貼上 GitHub 網址，或將資料夾、.zip 拖入視窗。安裝前會先顯示內容與風險。"),
                         button: L("安裝…"), last: true) {
                        model.closeWelcome()
                        model.showingInstall = true
                    }
                }
                .card()
                .padding(.top, 24)

                HStack {
                    Spacer()
                    PillButton(title: L("直接瀏覽")) { model.closeWelcome() }
                }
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
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.brand)
                .frame(width: 26, height: 26)
                .background(Circle().fill(Theme.brand.opacity(0.12)))
            let copy = VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.ink)
                    .hint(hint)
                if let text {
                    Text(text).font(.system(size: 12)).foregroundStyle(Theme.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let button {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 12) {
                        copy.fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: 0)
                        PillButton(title: button, action: action)
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        copy.fixedSize(horizontal: false, vertical: true)
                        PillButton(title: button, action: action)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                copy.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(16)
        .overlay(alignment: .bottom) { if !last { Theme.line.frame(height: 0.5) } }
    }
}
