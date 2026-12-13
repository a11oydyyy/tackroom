import SwiftUI
import TackroomKit

struct AutoTagDraft {
    struct Group: Identifiable {
        let tag: String
        let suggestions: [AutoTagger.Suggestion]
        var id: String { tag }
        var createsTag: Bool { suggestions.first?.createsTag == true }
        var preferredColor: String? { suggestions.first?.preferredColor }
    }

    let suggestions: [AutoTagger.Suggestion]
    let groups: [Group]
    var selected: Set<String>

    init(suggestions: [AutoTagger.Suggestion]) {
        self.suggestions = suggestions
        let grouped = Dictionary(grouping: suggestions, by: \.tag)
        groups = grouped.keys.sorted().map { Group(tag: $0, suggestions: grouped[$0] ?? []) }
        selected = Set(suggestions.map(\.skill))
    }
}

struct AutoTagPanel: View {
    @EnvironmentObject private var model: AppModel
    let draft: AutoTagDraft

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("自動分類")
                .font(Typeface.name()).tracking(-0.45)
                .accessibilityAddTraits(.isHeader)
            if draft.groups.isEmpty {
                Text("沒有可自動分類的 skill")
                    .font(.system(size: 13)).foregroundStyle(Theme.ink2)
                    .hint(L("同一來源、同系列或關鍵詞有明確的分類依據時，才會顯示建議。"))
                    .padding(.top, 8)
                Spacer()
            } else {
                Text(L("為 \(draft.suggestions.count) 個 skill 建議 \(draft.groups.count) 個標籤"))
                    .font(.system(size: 13)).foregroundStyle(Theme.ink2)
                    .padding(.top, 8)
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ReviewPages(items: draft.groups, limit: 4) { page in
                            ForEach(page) { group in groupCard(group) }
                        }
                    }
                    .padding(.vertical, 1)
                }
                .padding(.top, 18)
            }
            HStack(spacing: 8) {
                if !draft.groups.isEmpty { applyButton }
                PillButton(title: L("取消")) { model.closeAutoTag() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.top, 18)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(EdgeInsets(top: 44, leading: 32, bottom: 28, trailing: 32))
    }

    private func groupCard(_ group: AutoTagDraft.Group) -> some View {
        let colorKey = model.tagBook.tag(named: group.tag)?.color ?? group.preferredColor ?? "gray"
        return VStack(alignment: .leading, spacing: 2) {
            Toggle(sources: group.suggestions.map { binding(for: $0.skill) }, isOn: \.self) {
                HStack(spacing: 6) {
                    Circle().fill(TagStyle.accent(colorKey)).frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                    Text(group.tag).fontWeight(.semibold).lineLimit(1)
                    CountPill(n: group.suggestions.count)
                    Spacer(minLength: 0)
                    if group.createsTag {
                        Text("新標籤").font(.system(size: 11)).foregroundStyle(Theme.ink3)
                    }
                }
            }
            .accessibilityLabel(L("選取「\(group.tag)」的所有建議"))
            .padding(.bottom, 4)

            ReviewPages(items: group.suggestions, limit: 8) { page in
                ForEach(page, id: \.skill) { suggestion in
                    Toggle(isOn: binding(for: suggestion.skill)) {
                        Text(suggestion.skill).lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.leading, 19)
                    .padding(.vertical, 3)
                    .controlHint(reason(suggestion.reason))
                }
            }
        }
        .toggleStyle(.checkbox)
        .font(.system(size: 13))
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private var applyButton: some View {
        Button { model.applyAutoTag() } label: {
            Text(L("套用（\(draft.selected.count)）"))
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 18).frame(height: 32)
                .background(Capsule().fill(Theme.brandFill))
                .hoverWash(Capsule(), color: .white.opacity(0.14))
        }
        .buttonStyle(PressScale())
        .disabled(draft.selected.isEmpty)
        .opacity(draft.selected.isEmpty ? 0.5 : 1)
    }

    private func binding(for skill: String) -> Binding<Bool> {
        Binding(get: { model.autoTagDraft?.selected.contains(skill) == true }, set: { selected in
            if selected { model.autoTagDraft?.selected.insert(skill) }
            else { model.autoTagDraft?.selected.remove(skill) }
        })
    }

    private func reason(_ reason: AutoTagger.Reason) -> String {
        switch reason {
        case .sameFamily(let peers):
            if peers.count == 1, let first = peers.first { return L("與同系列的 \(first) 一致") }
            return L("與 \(peers.first ?? "") 等 \(peers.count) 個同系列 skill 一致")
        case .sameSource(let peers):
            if peers.count == 1, let first = peers.first { return L("與同一來源的 \(first) 一致") }
            return L("與同一來源的 \(peers.first ?? "") 等 \(peers.count) 個 skill 一致")
        case .keywords(let terms):
            return L("名稱或說明含有「\(terms.joined(separator: L("、")))」")
        case .familyConsensus(let peers):
            return L("與 \(peers.first ?? "") 等 \(peers.count) 個同系列 skill 的建議一致")
        }
    }
}

/// Beside the sort button on the 未分類 page: opens the 自動分類 review.
struct AutoTagButton: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let open = model.autoTagDraft != nil
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        Button { open ? model.closeAutoTag() : model.openAutoTag() } label: {
            Image(systemName: "tag")
                .font(.system(size: 12.5))
                .foregroundStyle(open ? Theme.brand : Theme.ink2)
                .frame(width: 32, height: 32)
                .background(shape.fill(open ? Theme.brand.opacity(0.10) : Theme.soft))
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .hoverWash(shape, color: Theme.tint)
        .controlHint(L("為未加標籤的 skill 建議標籤（⇧⌘T）"), id: "list.autotag", wash: false)
        .accessibilityLabel(L("自動分類"))
    }
}
