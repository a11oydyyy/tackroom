import SwiftUI
import TackroomKit

/// 同名技能在不同頁面可能只列出部分副本，來源只供相同的副本組合使用。
struct OriginKey: Hashable, Sendable {
    let name: String
    let entries: [String]
    let project: Bool
    let text: String?
    let date: Date?

    init(_ group: SkillGroup, mark: SkillNotes.Note?) {
        name = group.name
        entries = group.placements.map(\.id)
        project = group.hasProjectCopy
        text = mark?.text
        date = mark?.date
    }
}

/// 重新掃描時只預讀上次實際用過的資料。依本次掃描重新判定來源，
/// 即使技能檔本身未變，也能反映安裝紀錄、Git 遠端和使用者註記的變更。
struct ScanMetadata: Sendable {
    var dates: [String: Date?] = [:]
    var records: ProvenanceRecords?
    var origins: [OriginKey: SkillProvenance] = [:]

    init(global: [HarnessResult], lock: Lockfile, visibility: [String: Bool], marksURL: URL,
         requestedOrigins: Set<String>, requestedDates: Set<String>) {
        for file in requestedDates {
            let attributes = try? FileManager.default.attributesOfItem(atPath: file)
            dates[file] = .some(attributes?[.modificationDate] as? Date)
        }
        guard !requestedOrigins.isEmpty else { return }
        let placements = global.flatMap(\.placements).filter {
            requestedOrigins.contains($0.copy.name) && lock.skills[$0.copy.name] == nil && visibility[$0.harnessID] != false
        }
        let records = ProvenanceRecords.load()
        self.records = records
        let marks = SkillNotes(url: marksURL)
        for group in Overview.groups(placements: placements, harnessOrder: global.map(\.id)) {
            let mark = marks.note(of: group.name)
            origins[OriginKey(group, mark: mark)] = records.origin(of: group, mark: mark)
        }
    }
}

extension AppModel {
    /// Where an unmanaged skill came from; nil for a managed one, whose
    /// source Tackroom recorded itself. Cached until the next scan.
    func provenance(of group: SkillGroup) -> SkillProvenance? {
        guard group.managementEntry == nil, !group.placements.isEmpty else { return nil }
        let mark = originMarks.note(of: group.name)
        let id = OriginKey(group, mark: mark)
        if let hit = provenanceCache[id] { return hit }
        if provenanceRecords == nil { provenanceRecords = Paths.$scopedHome.withValue(home) { ProvenanceRecords.load() } }
        let found = Paths.$scopedHome.withValue(home) { provenanceRecords!.origin(of: group, mark: mark) }
        provenanceCache[id] = found
        return found
    }

    /// Writes down where a skill came from; empty text rubs the mark out.
    /// Kept in Tackroom's own file, like a note: the skill's files are never touched.
    func markOrigin(_ text: String, for name: String) {
        var book = SkillNotes(url: originMarks.url)
        do {
            try book.set(text, for: name)
            withAnimation(Theme.ease) { originMarks = book }
        } catch {
            fail(L("來源沒有存好：\(error.localizedDescription)"))
        }
    }

    /// The short words for the line of particulars, and how they were worked out.
    func provenanceWords(_ origin: SkillProvenance) -> (text: String, hint: String) {
        switch origin {
        case .skillsSh(let repo, _, let date):
            return (L("來自 \(repo)"), L("依 skills.sh 的安裝紀錄（npx skills add）") + (date.map { L("，\(Postmark.day($0))安裝") } ?? ""))
        case .claudePlugin(let plugin):
            return (L("Claude 外掛 \(plugin.name)"),
                    L("隨 Claude Code 外掛「\(plugin.id)」附帶，由 Claude Code 管理。外掛更新時會換成新版；要停用，請在 Claude Code 裡關掉這個外掛。"))
        case .plugin(let plugin):
            return (L("外掛 \(plugin.name)"), L("隨外掛附帶，由原來的 agent 管理。"))
        case .bundled(let id):
            return (L("隨 \(adapter(id)?.name ?? "agent") 附帶"), L("這個 skill 是 agent 自己帶的，由它自己管理。"))
        case .git(let remote):
            return (L("來自 \(SkillProvenance.shortRemote(remote))"), L("這個資料夾是用 git 拉下來的，依它記下的網址判斷。"))
        case .link(let target):
            return (L("連到 \(URL(fileURLWithPath: target).deletingLastPathComponent().lastPathComponent)"),
                    L("這個 skill 是捷徑，指向 \(Paths.abbreviate(target))"))
        case .marked(let text, _):
            let line = text.split(separator: "\n").first.map(String.init) ?? text
            return (L("來源：\(line.count > 26 ? String(line.prefix(25)) + "…" : line)"), L("你標記的來源：\(text)") + "\n" + L("點一下修改"))
        case .unknown(let seen):
            return (L("來源不明"), L("沒有找到任何安裝紀錄") + (seen.map { L("，最早出現在 \(Postmark.day($0))") } ?? ""))
        }
    }

    /// The value of the receipt's 「來源」 row.
    func provenanceDetail(_ origin: SkillProvenance) -> String {
        switch origin {
        case .skillsSh(let repo, _, _): "skills.sh · " + repo
        case .claudePlugin(let plugin): L("Claude 外掛 \(plugin.name)") + (plugin.version.map { " · " + $0 } ?? "")
        case .plugin(let plugin): L("外掛 \(plugin.name)") + (plugin.version.map { " · " + $0 } ?? "")
        case .bundled(let id): L("隨 \(adapter(id)?.name ?? "agent") 附帶")
        case .git(let remote): "git · " + SkillProvenance.shortRemote(remote)
        case .link(let target): L("捷徑 → \(Paths.abbreviate(target))")
        case .marked(let text, _): text.split(separator: "\n").first.map(String.init) ?? text
        case .unknown: L("來源不明")
        }
    }
}
