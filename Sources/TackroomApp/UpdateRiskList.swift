import SwiftUI
import TackroomKit

/// 只合併顯示方式。套用前的確認、風險總數仍使用完整檢查結果。
struct UpdateRiskGroup: Identifiable {
    struct Key: Hashable {
        let severity: RiskSeverity
        let title: String
    }

    struct Evidence {
        let file: FileChange
        let finding: RiskFinding

        var location: String {
            file.path + (finding.lineNumber.map { ":\($0)" } ?? "")
        }

        var context: String? {
            guard let lines = file.lines, let number = finding.lineNumber,
                  let index = lines.firstIndex(where: { $0.newNumber == number && $0.kind == .added })
            else { return finding.line }
            // 只取新版實際存在的相鄰行，不把已刪除的內容當作新版本。
            let before = lines[..<index].last(where: { $0.newNumber != nil })
            let after = lines[(index + 1)...].first(where: { $0.newNumber != nil })
            return [before, lines[index], after].compactMap { line -> String? in
                guard let line, !line.text.isEmpty else { return nil }
                return (line.newNumber == number ? "› " : "  ") + line.text
            }.joined(separator: "\n")
        }
    }

    let id: Key
    var evidence: [Evidence]

    static func group(_ changes: [FileChange]) -> [Self] {
        var groups: [Self] = []
        var indices: [Key: Int] = [:]
        for file in changes {
            for finding in file.risks {
                let title = switch finding.topic {
                case .network: L("新增外部網址")
                case .addsProgram: L("新增可執行檔或指令碼")
                default: finding.text
                }
                let key = Key(severity: finding.severity, title: title)
                if indices[key] == nil {
                    indices[key] = groups.count
                    groups.append(Self(id: key, evidence: []))
                }
                if let index = indices[key] {
                    groups[index].evidence.append(Evidence(file: file, finding: finding))
                }
            }
        }
        return groups.sorted { $0.id.severity > $1.id.severity }
    }
}

struct UpdateRiskList<Header: View>: View {
    let groups: [UpdateRiskGroup]
    let header: Header
    @State private var page = 0
    @State private var expanded: Set<UpdateRiskGroup.Key> = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let window = ReviewWindow(count: groups.count, page: page, limit: 5)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                header
                Spacer(minLength: 0)
                if window.last > 0 {
                    ReviewPager(window: window, page: $page)
                } else {
                    let count = groups.reduce(0) { $0 + $1.evidence.count }
                    Text(count == 1 ? L("1 項") : L("\(count) 項"))
                        .font(Typeface.data(11.5)).foregroundStyle(Theme.ink3)
                }
            }
            VStack(spacing: 0) {
                ForEach(groups[window.range]) { group in
                    if group.id != groups[window.range.lowerBound].id { Theme.line.frame(height: 0.5) }
                    row(group)
                }
            }
            .card()
        }
        .onAppear {
            if Paths.standInHome() != nil, UserDefaults.standard.bool(forKey: "showRiskDetails"),
               let first = groups.first { expanded.insert(first.id) }
        }
    }

    private func row(_ group: UpdateRiskGroup) -> some View {
        let key = group.id
        let open = expanded.contains(key)
        let high = key.severity == .high
        let medium = key.severity == .medium
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : Theme.ease) {
                    if open { expanded.remove(key) } else { expanded.insert(key) }
                }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(high ? L("高") : medium ? L("注意") : L("提醒"))
                        .font(Typeface.data(11)).fontWeight(.semibold)
                        .foregroundStyle(high ? Theme.red : medium ? Theme.amber : Theme.ink2)
                        .fixedSize().frame(minWidth: 30, alignment: .leading)
                    Text(key.title)
                        .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Text(group.evidence.count == 1 ? L("1 處") : L("\(group.evidence.count) 處"))
                        .font(Typeface.data(11.5)).foregroundStyle(Theme.ink2).fixedSize()
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.ink3).rotationEffect(.degrees(open ? 90 : 0))
                }
                .frame(minHeight: 42).padding(.horizontal, 14).padding(.vertical, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(open ? L("已展開") : L("已收合"))
            if open {
                VStack(alignment: .leading, spacing: 10) {
                    let why = Words.riskWhy(group.evidence[0].finding.text)
                    if !why.isEmpty { Text(why).font(.system(size: 12)).foregroundStyle(Theme.ink2) }
                    ReviewPages(items: group.evidence, limit: 5) { evidence in
                        ForEach(evidence.indices, id: \.self) { index in
                            let item = evidence[index]
                            VStack(alignment: .leading, spacing: 4) {
                                if item.finding.topic == .network {
                                    Text(item.finding.text).font(.system(size: 12)).foregroundStyle(Theme.ink)
                                }
                                Text(verbatim: item.location).font(Typeface.data(11.5)).foregroundStyle(Theme.ink2)
                                if let context = item.context {
                                    Text(verbatim: context).font(.system(size: 11.5, design: .monospaced))
                                        .foregroundStyle(Theme.ink).lineSpacing(2)
                                }
                            }
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(Theme.soft, in: RoundedRectangle(cornerRadius: 6))
                        }
                    }
                }
                .padding(.horizontal, 14).padding(.bottom, 14)
            }
        }
    }
}
