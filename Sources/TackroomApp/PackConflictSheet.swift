import SwiftUI
import TackroomKit

struct PackConflictSheet: View {
    @EnvironmentObject private var model: AppModel
    let review: PackConflictReview
    @State private var choices: [PackNameConflict: PackMemberChoice] = [:]
    @State private var comparison: Comparison?

    private struct Comparison: Identifiable {
        let conflict: PackNameConflict
        let path: String
        var id: String { path }
    }

    private var source: String {
        let pack = review.check.pack
        if let name = pack.members.first, let entry = model.lock.skills[name] {
            let remote = UpdateSource(entry)
            if remote.location != nil { return remote.label }
        }
        return pack.title
    }

    var body: some View {
        let ready = choices.count == review.conflicts.count
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "shippingbox").font(.system(size: 18)).foregroundStyle(Theme.brand)
                Text(L("同名技能")).font(.system(size: 17, weight: .semibold))
                Spacer()
                Text(verbatim: source).font(Typeface.data(12)).foregroundStyle(Theme.ink2)
                    .lineLimit(1).truncationMode(.middle)
            }
            ScrollView {
                VStack(spacing: 12) {
                    ForEach(review.conflicts) { conflict in card(conflict) }
                }
            }
            .frame(maxHeight: 330).fixedSize(horizontal: false, vertical: true)
            HStack {
                if review.conflicts.count > 1 {
                    Text("\(choices.count) / \(review.conflicts.count)").monospacedDigit().foregroundStyle(Theme.ink2)
                }
                Spacer()
                PillButton(title: L("取消")) { model.packConflictReview = nil }.keyboardShortcut(.cancelAction)
                PillButton(title: L("預覽變更…"), primary: true) {
                    model.reviewChoices(choices, for: review)
                }
                .disabled(!ready)
                .keyboardShortcut(.defaultAction)
            }
        }
        .foregroundStyle(Theme.ink)
        .padding(22).frame(width: 560).background(Theme.pane)
        .sheet(item: $comparison) { item in
            Self.compare(item.conflict, with: item.path, source: source).environmentObject(model)
        }
    }

    static func compare(_ conflict: PackNameConflict, with path: String, source: String) -> some View {
        SkillComparison(old: path, new: conflict.skill.path, left: L("本機版本"),
                        right: source, title: conflict.skill.name + " · " + Paths.abbreviate(path))
    }

    private func card(_ conflict: PackNameConflict) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(verbatim: conflict.skill.name).font(Typeface.heading).textSelection(.enabled)
            if let path = conflict.skill.pathInSource, path != conflict.skill.name, path != "." {
                Text(verbatim: source + " / " + path).font(Typeface.data()).foregroundStyle(Theme.ink2)
                    .textSelection(.enabled)
            }
            if let entry = conflict.managed, UpdateSource(entry).location != nil {
                Text(L("本機版本") + " · " + UpdateSource(entry).caption).font(Typeface.aux).foregroundStyle(Theme.ink2)
            }
            ForEach(conflict.paths, id: \.self) { path in
                HStack(spacing: 8) {
                    Text(verbatim: Paths.abbreviate(path)).font(Typeface.data()).foregroundStyle(Theme.ink2)
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled).hint(path, wash: false)
                    Spacer(minLength: 0)
                    Button(L("比較版本")) { comparison = Comparison(conflict: conflict, path: path) }
                        .buttonStyle(.plain).foregroundStyle(Theme.brand).font(Typeface.aux).fixedSize()
                }
            }
            Theme.line.frame(height: 0.5).padding(.vertical, 2)
            option(.keep, conflict, title: L("保留現有版本"), detail: L("往後略過此成員"))
            option(.separate, conflict, title: L("另名安裝"), detail: conflict.alternate)
        }
        .padding(16).card()
    }

    private func option(_ choice: PackMemberChoice, _ conflict: PackNameConflict,
                        title: String, detail: String) -> some View {
        let selected = choices[conflict] == choice
        return Button {
            choices[conflict] = choice
        } label: {
            HStack(spacing: 8) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(selected ? Theme.brand : Theme.ink3)
                Text(title).fixedSize()
                Spacer(minLength: 0)
                Text(verbatim: detail).font(choice == .keep ? Typeface.aux : Typeface.data())
                    .foregroundStyle(Theme.ink2).multilineTextAlignment(.trailing)
            }
            .frame(minHeight: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
