import SwiftUI
import AppKit
import TackroomKit

// A managed skill whose agents read more than one copy shows each copy as its
// own receipt: the shared version, an agent's own version (a variant in the
// store), or an old copy left in an agent's folder. One receipt is on show;
// the others are reached from a switcher above it, either a row of ticket
// stubs or a 1970s adding machine that feeds the chosen receipt out of its
// slot (Settings → 版本切換). A skill with one copy shows the same switcher
// with that copy alone, so the receipt looks the same before and after a
// second version appears.
//
// 票根只切換閱讀內容，變更一律由既有的預覽與確認流程處理。

/// How the copies of a skill are switched (`versionSwitcher` in user defaults).
enum VersionSwitcher: String, CaseIterable, Identifiable {
    case stubs, machine
    var id: String { rawValue }
    var title: String { self == .stubs ? L("票根") : L("加算機") }
}

/// One receipt of a skill: the shared version, an agent's own version, or an
/// old copy in an agent's folder that is not Tackroom's.
struct VersionSheet: Identifiable, Hashable, Sendable {
    enum Kind: Hashable, Sendable { case shared, variant(String), stray, lone(Lone) }
    /// What the only copy of a skill is called on its stub or key.
    enum Lone: Hashable, Sendable { case shared, project, local }
    /// The real path of the copy, which also tells the receipts apart.
    let id: String
    let kind: Kind
    let copy: SkillCopy
    /// Agents that load this copy.
    let readers: [String]

    var independent = false
    var isShared: Bool { kind == .shared }
    var isStray: Bool { kind == .stray }
    var isLone: Bool { if case .lone = kind { true } else { false } }
    /// The agent whose sheet this is: a variant's agent, or the first reader of an old copy.
    var owner: String? {
        switch kind {
        case .shared, .lone: return nil
        case .variant(let id): return id
        case .stray: return readers.first
        }
    }
}

extension AppModel {
    /// The receipts of a managed global skill, shared first, then each agent's
    /// own version, then old copies whose text differs. Empty when the skill
    /// has one copy, isn't managed, or the shared copy isn't on disk.
    func versionSheets(_ group: SkillGroup) -> [VersionSheet] {
        guard selection?.isProject != true, let entry = group.managementEntry,
              group.projectOwner == nil, !group.isHarnessOwned, entry.removedUpstreamAt == nil,
              let sharedCopy = storedCopies[group.name] ?? group.stored,
              !sharedCopy.isFlatFile, let storePath = sharedCopy.resolvedPath else { return [] }
        let active = group.placements.filter { $0.scope == .global && $0.state.isActive && !$0.isHarnessOwned && !$0.copy.isBrokenLink }
        var byPath: [String: [Placement]] = [:]
        var order: [String] = []
        for p in active {
            guard let path = p.copy.resolvedPath else { continue }
            if byPath[path] == nil { order.append(path) }
            byPath[path, default: []].append(p)
        }
        func readers(_ path: String) -> [String] {
            var seen: [String] = []
            for p in byPath[path] ?? [] where !seen.contains(p.harnessID) { seen.append(p.harnessID) }
            return seen
        }
        var sheets = [VersionSheet(id: storePath, kind: .shared, copy: sharedCopy, readers: readers(storePath))]
        if let variants = entry.variants {
            let store = operations.store
            for id in variants.keys.sorted() {
                guard let path = Paths.realpath(store.variantDir(group.name, harness: id).path),
                      !sheets.contains(where: { $0.id == path }), let copy = byPath[path]?.first?.copy else { continue }
                sheets.append(VersionSheet(id: path, kind: .variant(id), copy: copy, readers: readers(path),
                                           independent: entry.independentBases?[id] != nil))
            }
        }
        let known = Set(sheets.map(\.id))
        for path in order where !known.contains(path) {
            guard let copy = byPath[path]?.first?.copy, copy.contentHash != sharedCopy.contentHash, !copy.isFlatFile else { continue }
            sheets.append(VersionSheet(id: path, kind: .stray, copy: copy, readers: readers(path)))
        }
        return sheets.count > 1 ? sheets : []
    }

    /// The receipt of a skill's only copy, or of the project copy on show: one
    /// stub or one key, already chosen. Empty when there is no copy to print.
    func loneSheet(_ group: SkillGroup, copy: SkillCopy?) -> [VersionSheet] {
        guard let copy else { return [] }
        // 專案頁也列出全域 skill，名稱跟著正在閱讀的那份檔案。
        let placement = group.placements.first { $0.copy.entryPath == copy.entryPath }
        let lone: VersionSheet.Lone
        if placement?.isHarnessOwned == true || group.isHarnessOwned {
            lone = .local
        } else if placement?.scope == .project || (placement == nil && group.projectOwner != nil) {
            lone = .project
        } else if group.managementEntry != nil && group.projectOwner == nil && !copy.isBrokenLink {
            lone = .shared
        } else {
            lone = .local
        }
        return [VersionSheet(id: copy.resolvedPath ?? copy.entryPath, kind: .lone(lone), copy: copy, readers: [])]
    }

    /// Why the adding machine's lamp is lit, most urgent first: an agent
    /// reading two different copies, then the skill's open faults. A new
    /// version or a skill left unused is not a fault. Empty: the lamp is dark.
    func lampFaults(_ group: SkillGroup, sheets: [VersionSheet]) -> [String] {
        guard !group.isHarnessOwned else { return [] }
        // 不同路徑可能是同一份內容。未管理的 skill 也可能有重複載入。
        var hashes: [String: String] = [:]
        let doubled = sheets.contains { sheet in
            guard let hash = sheet.copy.contentHash else { return false }
            for reader in sheet.readers {
                if let first = hashes[reader], first != hash { return true }
                hashes[reader] = hash
            }
            return false
        } || group.duplicateLoads.contains { load in
            load.entries.contains { entry in
                guard let hash = entry.copy.contentHash else { return false }
                return load.alternatives(to: entry).contains { other in
                    other.copy.contentHash.map { $0 != hash } ?? false
                }
            }
        }
        var kinds = Set(openIssues(group).map(AttentionKind.init))
        kinds.remove(.unused)
        if doubled { kinds.remove(.versionsDiffer) }
        return (doubled ? [L("有 agent 同時讀到兩份不同的內容")] : [])
            + kinds.sorted().map { L("\($0.title)：\($0.explanation)") }
    }

    /// What resting on a stub or key says.
    func sheetHint(_ sheet: VersionSheet) -> String {
        sheet.kind == .lone(.shared) ? L("所有 agent 讀取同一份內容") : sheetTitle(sheet)
    }

    /// 共用版 · Claude 獨立版 · Grok 舊檔案.
    func sheetTitle(_ sheet: VersionSheet, _ mode: SheetLabelMode = .full) -> String {
        let short = sheet.owner.flatMap { adapter($0)?.shortName } ?? ""
        switch sheet.kind {
        case .shared, .lone(.shared): return L("共用版")
        case .lone(.project): return L("專案版")
        case .lone(.local): return L("目前版本")
        case .variant:
            guard mode == .full else { return mode == .compact ? short : "" }
            return sheet.independent ? L("\(short) 獨立版") : L("\(short) 適配版")
        case .stray: return mode == .full ? L("\(short) 舊檔案") : mode == .compact ? L("舊檔案") : ""
        }
    }

}

extension VersionSheet {
    func matches(_ wanted: String) -> Bool {
        switch kind {
        case .shared: return wanted == "shared"
        case .variant(let id): return wanted == "variant:\(id)"
        case .stray: return wanted == "stray" || wanted == "stray:\(owner ?? "")"
        case .lone: return wanted == "lone"
        }
    }

    func plan(for group: SkillGroup, shared: SkillCopy, promote: Bool, ops: Operations) -> Plan {
        switch kind {
        case .stray:
            return ops.planResolveCopy(group, shared: shared, selected: copy, promote: promote)
        case .variant(let id):
            return ops.planResetVariant(group.name, harness: id, reviewing: group.managementEntry)
        case .shared, .lone:
            return Plan(title: group.name, op: .setting(name: group.name), actor: "gui",
                        preview: [], steps: [], blocker: L("重新掃描"))
        }
    }
}

// MARK: - Labels and widths

enum SheetLabelMode { case full, compact, icon }

struct SheetSpec {
    var x: CGFloat
    var width: CGFloat
    var mode: SheetLabelMode
}

extension AppModel {
    /// Where each label sits in a row `width` wide: full names when they fit,
    /// then short names, then icons alone. The shared version keeps its name.
    func sheetSpecs(_ sheets: [VersionSheet], front: String, width: CGFloat, inset: CGFloat, gap: CGFloat, pad: CGFloat) -> [String: SheetSpec] {
        let font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        func text(_ s: String) -> CGFloat { s.isEmpty ? 0 : ceil((s as NSString).size(withAttributes: [.font: font]).width) }
        func w(_ sheet: VersionSheet, _ mode: SheetLabelMode) -> CGFloat {
            var total = pad
            if sheet.owner != nil { total += 13 }
            let t = text(sheetTitle(sheet, mode))
            if t > 0 { total += t + (sheet.owner != nil ? 5 : 0) }
            if mode == .icon, sheet.isStray { total += 8 }
            return total
        }
        let room = width - inset - 12
        var mode = SheetLabelMode.full
        for m in [SheetLabelMode.full, .compact, .icon] {
            mode = m
            let sum = sheets.map { w($0, m != .full && $0.isLone ? .full : m == .icon && $0.isShared ? .compact : m) }.reduce(0, +) + CGFloat(max(sheets.count - 1, 0)) * gap
            if sum <= room { break }
        }
        var out: [String: SheetSpec] = [:]
        var x = inset
        for s in sheets {
            let m: SheetLabelMode = s.isLone ? .full : s.isShared && mode == .icon ? .compact : mode
            let width = w(s, m)
            out[s.id] = SheetSpec(x: x, width: width, mode: m)
            x += width + gap
        }
        // 圖示仍放不下時，保留選中的版本，其餘依原順序放入現有的更多選單。
        guard x - gap > width - 12, sheets.count > 1 else { return out }
        let limit = width - 12 - 40
        for sheet in sheets.reversed() where sheet.id != front && x - gap > limit {
            if let removed = out.removeValue(forKey: sheet.id) { x -= removed.width + gap }
        }
        x = inset
        for sheet in sheets {
            guard let spec = out[sheet.id] else { continue }
            out[sheet.id]?.x = x
            x += spec.width + gap
        }
        return out
    }
}

private struct MoreSheets: View {
    @EnvironmentObject private var model: AppModel
    let hidden: [VersionSheet]
    let choose: (VersionSheet) -> Void

    var body: some View {
        PaneToolbarMenu(help: L("另外 \(hidden.count) 個")) {
            ForEach(hidden) { sheet in
                Button(model.sheetTitle(sheet)) { choose(sheet) }
            }
        }
    }
}

/// An agent's icon, a name and, for an old copy shown as an icon alone, a small「!」.
struct SheetLabel: View {
    @EnvironmentObject private var model: AppModel
    let sheet: VersionSheet
    let mode: SheetLabelMode
    let on: Bool
    /// Not chosen and not under the pointer: printed faint, like thermal paper that has faded.
    let faded: Bool
    var onBrick = false

    var body: some View {
        HStack(spacing: 5) {
            if let owner = sheet.owner, let adapter = model.adapter(owner) {
                AgentLogo(adapter: adapter, size: 13, hinted: false)
                    .saturation(faded ? 0 : 1).opacity(faded ? 0.5 : 1)
                    .overlay(alignment: .bottomTrailing) {
                        if sheet.isStray && mode == .icon {
                            Image(systemName: "exclamationmark").font(.system(size: 6.5, weight: .semibold))
                                .foregroundStyle(onBrick ? Color.white : Theme.amber).offset(x: 5, y: 1)
                        }
                    }
            }
            let title = model.sheetTitle(sheet, mode)
            if !title.isEmpty {
                Text(title)
                    .foregroundStyle(onBrick ? Color.white : sheet.isStray ? Theme.amber : on ? Theme.ink : Theme.ink2)
            }
        }
        .font(.system(size: 11.5, weight: on || onBrick ? .semibold : .regular))
        .lineLimit(1)
    }
}

// MARK: - The receipts and their switcher

/// The receipt of the chosen copy, with its switcher above it. `document` prints one receipt: its copy, its top edge
/// and the line to print at its head.
struct VersionedDocument<Doc: View>: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage("versionSwitcher") private var switcher = VersionSwitcher.stubs.rawValue
    let group: SkillGroup
    let fallback: SkillCopy?
    let width: CGFloat
    @ViewBuilder let document: (SkillCopy?, ReceiptEdge, AnyView) -> Doc
    @State private var chosen: String?

    var body: some View {
        let versions = model.versionSheets(group)
        let projectCopy = fallback.map { shown in group.placements.contains { $0.scope == .project && $0.copy == shown } } ?? false
        let sheets = versions.isEmpty || projectCopy ? model.loneSheet(group, copy: fallback) : versions
        if sheets.isEmpty {
            document(fallback, .perforated, AnyView(EmptyView()))
        } else {
            let front = sheets.first { $0.id == chosen } ?? sheets[0]
            let head = AnyView(SheetHead(group: group, sheet: front, sheets: sheets))
            Group {
                if width <= 0 {
                    Color.clear.frame(height: 1)
                } else if VersionSwitcher(rawValue: switcher) == .machine {
                    MachineStack(sheets: sheets, front: front, width: width, faults: model.lampFaults(group, sheets: sheets), choose: choose) { edge in
                        document(front.copy, edge, head)
                    }
                } else {
                    StubStack(sheets: sheets, front: front, width: width, choose: choose) { edge in
                        document(front.copy, edge, head)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onAppear { pickFromDefaults(sheets) }
            .whenChanged(of: sheets.map(\.id)) {
                if !sheets.contains(where: { $0.id == chosen }) { chosen = nil }
            }
        }
    }

    private func choose(_ sheet: VersionSheet) {
        withAnimation(Theme.reduceMotion ? nil : Theme.spring) { chosen = sheet.id }
    }

    /// Screen check in a stand-in home: `-showSheet variant:codex`, `stray` or `shared`.
    private func pickFromDefaults(_ sheets: [VersionSheet]) {
        guard Paths.isIsolatedStandInHome(model.home), let wanted = UserDefaults.standard.string(forKey: "showSheet"),
              let match = sheets.first(where: { $0.matches(wanted) }) else { return }
        chosen = match.id
    }
}

/// At the head of a receipt that isn't the shared one: who reads it, and the two things to do with it.
struct SheetHead: View {
    @EnvironmentObject private var model: AppModel
    let group: SkillGroup
    let sheet: VersionSheet
    let sheets: [VersionSheet]

    var body: some View {
        if !sheet.isShared && !sheet.isLone {
            let names = sheet.readers.compactMap { model.adapter($0)?.name }
            let who = names.isEmpty ? L("沒有 agent") : names.joined(separator: L("、"))
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    line(who).fixedSize()
                    Spacer(minLength: 8)
                    actions
                }
                VStack(alignment: .leading, spacing: 8) {
                    line(who)
                    actions
                }
            }
            .padding(.bottom, 16)
        }
    }

    private func line(_ who: String) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: -3) {
                ForEach(sheet.readers.prefix(4), id: \.self) { id in
                    if let adapter = model.adapter(id) { AgentLogo(adapter: adapter, size: 18, hinted: false) }
                }
            }
            Text(sheet.isStray ? L("\(who) 會讀到") : L("\(who) 用這份"))
                .font(Typeface.aux).foregroundStyle(Theme.ink2).lineLimit(1)
        }
        .hint(sheet.isStray ? L("這份在 agent 自己的資料夾裡，不是 Tackroom 管理的檔案：\(sheet.copy.entryPath)")
              : model.sheetTitle(sheet))
    }

    private var actions: some View {
        HStack(spacing: 2) {
            Button(L("改回共用版")) { review(promote: false) }
                .foregroundStyle(Theme.ink2)
                .controlHint(L("檢視將改用共用版的入口"), wash: false)
            if sheet.isStray && group.managementEntry?.linkedPath == nil {
                Text("·").foregroundStyle(Theme.ink3)
                Button(L("用這份當共用版")) { review(promote: true) }
                    .foregroundStyle(Theme.brand)
                    .controlHint(L("讀取共用版的 agent 都會改用這份內容"), wash: false)
            }
        }
        .buttonStyle(HoverTint(radius: 14, hPad: 10, height: 28))
        .font(.system(size: 12, weight: .semibold))
        .waitsWhile(model.isWriting || model.proposal != nil) { model.waitReason }
    }

    private func review(promote: Bool) {
        guard !sheet.isShared, !sheet.isLone, let base = sheets.first(where: \.isShared)?.copy else { return }
        let selected = sheet, skill = group
        model.propose { selected.plan(for: skill, shared: base, promote: promote, ops: $0) }
    }
}

// MARK: - Ticket stubs

private enum Stub {
    static let h: CGFloat = 32
    /// Stubs not chosen sit a little lower: torn loose.
    static let sink: CGFloat = 2
    /// The ticket punch: radius and distance from the right and top edges.
    static let hole: CGFloat = 2.8
    static let holeInset: CGFloat = 8.5
    static let pad: CGFloat = 34
}

/// Each copy is a ticket stub along the receipt's top edge, with tear lines
/// between them. The chosen one is part of the receipt and has a punched
/// hole; the others are faint until the pointer rests on them.
struct StubStack<Doc: View>: View {
    @EnvironmentObject private var model: AppModel
    let sheets: [VersionSheet]
    let front: VersionSheet
    let width: CGFloat
    let choose: (VersionSheet) -> Void
    @ViewBuilder let document: (ReceiptEdge) -> Doc
    @State private var hovered: String?
    @State private var punches = 0

    var body: some View {
        let specs = model.sheetSpecs(sheets, front: front.id, width: width, inset: 0, gap: 0, pad: Stub.pad)
        let end = sheets.compactMap { specs[$0.id].map { $0.x + $0.width } }.max() ?? 0
        let sel = specs[front.id]
        let hidden = sheets.filter { specs[$0.id] == nil }
        ZStack(alignment: .topLeading) {
            ForEach(sheets.filter { $0.id != front.id }) { sheet in
                if let spec = specs[sheet.id] {
                    LooseStub(stray: sheet.isStray, awake: hovered == sheet.id)
                        .frame(width: spec.width, height: Stub.h - Stub.sink)
                        .offset(x: spec.x, y: Stub.sink)
                }
            }
            document(.stub(x: sel?.x ?? 0, width: sel?.width ?? 0, height: Stub.h, plainUntil: end))
                .padding(.top, Stub.h)
            if !hidden.isEmpty {
                MoreSheets(hidden: hidden, choose: choose)
                    .offset(x: end + 4, y: 2)
            }
            TearLines(sheets: sheets, specs: specs, front: front.id)
                .allowsHitTesting(false)
            if let sel {
                ZStack {
                    PunchHole().id(front.id)
                        .transition(Theme.reduceMotion ? .opacity : .scale(scale: 0.2).combined(with: .opacity))
                    if punches > 0, !Theme.reduceMotion { PunchChip().id(punches) }
                }
                .frame(width: Stub.hole * 2, height: Stub.hole * 2)
                .offset(x: sel.x + sel.width - Stub.holeInset - Stub.hole, y: Stub.holeInset - Stub.hole)
                .allowsHitTesting(false)
                .animation(Theme.reduceMotion ? nil : .tackroomSpring(duration: 0.24, bounce: 0.4), value: front.id)
            }
            ForEach(sheets) { sheet in
                if let spec = specs[sheet.id] {
                    let on = sheet.id == front.id
                    Button { choose(sheet) } label: {
                        SheetLabel(sheet: sheet, mode: spec.mode, on: on, faded: !on && hovered != sheet.id)
                            // The punch sits at the right: the name gives way a little to look centred.
                            .offset(x: -1.5)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .padding(.top, 1)
                            .contentShape(Rectangle())
                            .animation(.easeOut(duration: on ? 0.2 : 0.32), value: hovered == sheet.id)
                    }
                    .buttonStyle(.plain)
                    .onHover { inside in withAnimation(Theme.hoverFade) { hovered = inside ? sheet.id : (hovered == sheet.id ? nil : hovered) } }
                    .controlHint(model.sheetHint(sheet), wash: false)
                    .frame(width: spec.width, height: on ? Stub.h : Stub.h - Stub.sink)
                    .offset(x: spec.x, y: on ? 0 : Stub.sink)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
        .frame(width: width, alignment: .topLeading)
        .whenChanged(of: front.id) { punches += 1 }
    }
}

/// A stub not yet torn off: a little paper with notched upper corners.
private struct LooseStub: View {
    let stray: Bool
    let awake: Bool

    var body: some View {
        let shape = NotchedStub(r: 5)
        shape.fill(stray ? Theme.dynamic(0xF7EEDC, 0x352F26) : Theme.dynamic(0xFBFBF8, 0x2A2A29))
            .overlay(PaperGrain().opacity(0.6).clipShape(shape))
            .overlay(shape.fill(Theme.dynamicA(0x3A3226, 0.02, 0x000000, 0.05).opacity(awake ? 0 : 1)))
            .overlay { if stray { shape.stroke(Theme.dynamicA(0x8A5200, 0.45, 0xE9AD5E, 0.45).opacity(0.5), lineWidth: 0.7) } }
            .shadow(color: .black.opacity(0.035), radius: 1, y: 0.5)
            .animation(Theme.hoverFade, value: awake)
    }
}

/// The ticket punch: shows the desk through it, with a little shadow at its upper rim.
private struct PunchHole: View {
    var body: some View {
        Circle()
            .fill(Theme.pane.shadow(.inner(color: .black.opacity(0.22), radius: 0.7, y: 0.6)))
            .overlay(Circle().stroke(Theme.dynamicA(0x3A3226, 0.16, 0x000000, 0.55).opacity(0.35), lineWidth: 0.5))
    }
}

/// The punched-out disc: drops a little, shrinks and fades, only at the moment of switching.
private struct PunchChip: View {
    @State private var gone = false

    var body: some View {
        Circle()
            .fill(Theme.paper)
            .overlay(Circle().stroke(Theme.dynamicA(0x3A3226, 0.16, 0x000000, 0.55).opacity(0.5), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.12), radius: 0.6, y: 0.4)
            .scaleEffect(gone ? 0.6 : 1)
            .rotationEffect(.degrees(gone ? 50 : 0))
            .offset(x: gone ? 2.5 : 0, y: gone ? 9 : 0)
            .opacity(gone ? 0 : 1)
            .onAppear { withAnimation(.easeIn(duration: 0.36)) { gone = true } }
    }
}

/// Tear lines between stubs, and along the foot of each stub not chosen.
private struct TearLines: View {
    let sheets: [VersionSheet]
    let specs: [String: SheetSpec]
    let front: String

    var body: some View {
        Canvas { ctx, _ in
            var p = Path()
            for s in sheets {
                guard let spec = specs[s.id] else { continue }
                if spec.x > 0.5 {
                    p.move(to: CGPoint(x: spec.x, y: Stub.sink + 5))
                    p.addLine(to: CGPoint(x: spec.x, y: Stub.h - 1))
                }
                if s.id != front {
                    p.move(to: CGPoint(x: spec.x + 1, y: Stub.h))
                    p.addLine(to: CGPoint(x: spec.x + spec.width - 1, y: Stub.h))
                }
            }
            ctx.stroke(p, with: .color(Theme.ink3.opacity(0.45)),
                       style: StrokeStyle(lineWidth: 0.8, lineCap: .round, dash: [0.1, 3.2]))
        }
        .frame(height: Stub.h + 1)
    }
}

/// A ticket stub: its two upper corners notched with small half circles.
private struct NotchedStub: Shape {
    var r: CGFloat
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + r))
        p.addArc(center: CGPoint(x: rect.minX, y: rect.minY), radius: r, startAngle: .degrees(90), endAngle: .degrees(0), clockwise: true)
        p.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY))
        p.addArc(center: CGPoint(x: rect.maxX, y: rect.minY), radius: r, startAngle: .degrees(180), endAngle: .degrees(90), clockwise: true)
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}

// MARK: - Adding machine

private enum Machine {
    /// How much of the paper roll shows behind the machine's top edge.
    static let rollPeek: CGFloat = 7
    /// The slot (the tear bar's lower edge), from the top: the receipt comes out here.
    static let slotY: CGFloat = 62
    /// The receipt is narrower than the machine by this much each side.
    static let margin: CGFloat = 16
    /// How far a new receipt is fed out when switching.
    static let feed: CGFloat = 150
    static let lamp = Color(red: 0.97, green: 0.62, blue: 0.20)

    static let body = Theme.dynamic(0xEDE6D6, 0x353331)
    static let bodyTop = Theme.dynamic(0xF6F1E6, 0x403D3A)
    static let cap = Theme.dynamic(0xFBF8F1, 0x4C4945)
    static let capSide = Theme.dynamic(0xCFC6B2, 0x242220)
    static let capEdge = Theme.dynamicA(0xFFFFFF, 0.6, 0xFFFFFF, 0.08)
    static let capOn = Theme.dynamic(0xB4553A, 0xB9593D)
    static let capOnSide = Theme.dynamic(0x7E3622, 0x6E2F1E)
    static let metal = Theme.dynamic(0xC9C6BF, 0x77736D)
    static let metalDark = Theme.dynamic(0x8E8A82, 0x4A4744)
    static let edge = Theme.dynamicA(0x3A3226, 0.16, 0x000000, 0.55)
}

/// Lays out a view's parts as one before it moves, so a part added mid-move
/// doesn't fly in on its own (macOS 14 and later).
private struct GeometryGroup: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 14, *) { content.geometryGroup() } else { content }
    }
}

private struct Feed: ViewModifier {
    let y: CGFloat
    func body(content: Content) -> some View { content.offset(y: y) }
}

/// An ivory 1970s adding machine: a row of latching keys, a glass lamp, and a
/// serrated tear bar the chosen receipt is fed out from under.
struct MachineStack<Doc: View>: View {
    @EnvironmentObject private var model: AppModel
    let sheets: [VersionSheet]
    let front: VersionSheet
    let width: CGFloat
    /// Why the lamp is lit; empty when it is dark.
    let faults: [String]
    let choose: (VersionSheet) -> Void
    @ViewBuilder let document: (ReceiptEdge) -> Doc
    @State private var feeds = 0

    var body: some View {
        let paperW = max(24, width - Machine.margin * 2)
        ZStack(alignment: .topLeading) {
            PaperRoll(turns: feeds)
                .frame(width: paperW - 24, height: Machine.rollPeek + 6)
                .offset(x: Machine.margin + 12)
            MachineBody(sheets: sheets, front: front, width: width, faults: faults, choose: choose)
                .offset(y: Machine.rollPeek)
            // Only the part below the slot shows.
            ZStack(alignment: .top) {
                document(.flat)
                    .id(front.id)
                    .modifier(GeometryGroup())
                    // A new receipt is fed out of the slot (its top still inside); the old one fades beneath it.
                    .transition(.asymmetric(
                        insertion: Theme.reduceMotion ? .opacity : AnyTransition.modifier(active: Feed(y: -Machine.feed), identity: Feed(y: 0))
                            .animation(.timingCurve(0.25, 0.6, 0.3, 1, duration: 0.42)),
                        removal: AnyTransition.opacity.animation(.easeIn(duration: 0.12))))
            }
            .frame(width: paperW, alignment: .top)
            .mask(Rectangle().padding(EdgeInsets(top: 0, leading: -24, bottom: -60, trailing: -24)))
            .offset(x: Machine.margin, y: Machine.slotY)
            TearBar()
                .frame(width: paperW + 12, height: 11, alignment: .top)
                .offset(x: Machine.margin - 6, y: Machine.slotY - 7)
                .allowsHitTesting(false)
        }
        .frame(width: width, alignment: .topLeading)
        .whenChanged(of: front.id) {
            if !Theme.reduceMotion { withAnimation(.easeOut(duration: 0.42)) { feeds += 1 } }
        }
    }
}

/// A short length of the paper roll behind the machine; its lines move up a little as it turns.
private struct PaperRoll: View {
    let turns: Int

    var body: some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: 6, topTrailingRadius: 6, style: .continuous)
        ZStack(alignment: .top) {
            shape.fill(Theme.paper)
                .overlay(shape.fill(LinearGradient(colors: [.black.opacity(0.10), .clear, .black.opacity(0.04)], startPoint: .top, endPoint: .bottom)))
                .overlay(shape.strokeBorder(Machine.edge.opacity(0.5), lineWidth: 0.5))
            VStack(spacing: 3) {
                ForEach(0..<6, id: \.self) { _ in Rectangle().fill(Machine.edge.opacity(0.22)).frame(height: 0.5) }
            }
            .offset(y: 0.25 - CGFloat(turns % 2) * 1.75)
            .padding(.horizontal, 6)
        }
        .clipped()
    }
}

private struct MachineBody: View {
    @EnvironmentObject private var model: AppModel
    let sheets: [VersionSheet]
    let front: VersionSheet
    let width: CGFloat
    let faults: [String]
    let choose: (VersionSheet) -> Void

    var body: some View {
        let specs = model.sheetSpecs(sheets, front: front.id, width: width - 44, inset: 12, gap: 6, pad: 24)
        let shell = UnevenRoundedRectangle(topLeadingRadius: 16, bottomLeadingRadius: 9, bottomTrailingRadius: 9, topTrailingRadius: 16, style: .continuous)
        ZStack(alignment: .topLeading) {
            shell
                .fill(LinearGradient(colors: [Machine.bodyTop, Machine.body], startPoint: .top, endPoint: .bottom))
                .overlay(shell.strokeBorder(Machine.edge.opacity(0.55), lineWidth: 0.6))
                // A bright rim along the top, like a moulded case's chamfer.
                .overlay(alignment: .top) {
                    shell.stroke(Theme.dynamicA(0xFFFFFF, 0.55, 0xFFFFFF, 0.12), lineWidth: 1).mask(alignment: .top) { Rectangle().frame(height: 3) }
                }
                .overlay(PaperGrain().opacity(0.35).clipShape(shell))
                .shadow(color: .black.opacity(0.10), radius: 4, y: 2)
                .frame(width: width, height: Machine.slotY - Machine.rollPeek + 9)
            HStack(spacing: 6) {
                ForEach(sheets) { sheet in
                    if let spec = specs[sheet.id] {
                        MachineKey(sheet: sheet, mode: spec.mode, on: sheet.id == front.id) { choose(sheet) }
                            .controlHint(model.sheetHint(sheet), wash: false)
                    }
                }
                if specs.count < sheets.count {
                    MoreSheets(hidden: sheets.filter { specs[$0.id] == nil }, choose: choose)
                }
                Spacer(minLength: 8)
                GlassLamp(on: !faults.isEmpty)
                    .controlHint(faults.isEmpty ? L("沒有問題") : faults.joined(separator: "\n"), id: "machineLamp", wash: false)
                    .padding(.trailing, 16)
            }
            .padding(.leading, 12)
            .frame(width: width, height: 40)
            .padding(.top, 6)
        }
    }
}

/// A latching key: up, its cap floats over its base; down, it stays down with a brick-red cap.
private struct MachineKey: View {
    let sheet: VersionSheet
    let mode: SheetLabelMode
    let on: Bool
    let press: () -> Void
    @State private var hovered = false

    var body: some View {
        let travel: CGFloat = on ? 0.5 : hovered && !Theme.reduceMotion ? 2.4 : 3
        let cap = RoundedRectangle(cornerRadius: 6, style: .continuous)
        Button(action: press) {
            SheetLabel(sheet: sheet, mode: mode, on: on, faded: !on && !hovered, onBrick: on)
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background {
                    cap.fill(LinearGradient(colors: on ? [Machine.capOn.opacity(0.92), Machine.capOn] : [Machine.cap, Machine.cap.opacity(0.94)],
                                            startPoint: .top, endPoint: .bottom))
                        .overlay(cap.strokeBorder(on ? Color.white.opacity(0.12) : Machine.capEdge, lineWidth: 0.6))
                }
                .offset(y: -travel)
                // The key's side shows under its cap: the higher the key, the more of it.
                .background(alignment: .bottom) {
                    cap.fill(on ? Machine.capOnSide : Machine.capSide)
                        .frame(height: 26)
                        .shadow(color: .black.opacity(on ? 0.08 : 0.16), radius: on ? 0.5 : 1.2, y: on ? 0.3 : 1)
                }
                .padding(.top, 3)
                .contentShape(Rectangle())
                .animation(Theme.reduceMotion ? nil : (on ? .easeOut(duration: 0.08) : .tackroomSpring(duration: 0.26, bounce: 0.45)), value: on)
                .animation(Theme.hoverFade, value: hovered)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// A glass bead in a metal ring: amber and glowing when something needs fixing,
/// dark otherwise. When it lights, and when its page opens lit, it blinks twice
/// and then stays on, like a warning lamp at start-up. Reduce Motion: no blink.
private struct GlassLamp: View {
    let on: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var blinkOff = false

    var body: some View {
        let on = self.on && (reduceMotion || !blinkOff)
        ZStack {
            Circle().fill(LinearGradient(colors: [Machine.metalDark, Machine.metal], startPoint: .top, endPoint: .bottom))
                .frame(width: 13, height: 13)
            Circle()
                .fill(RadialGradient(colors: on ? [Color(red: 1, green: 0.86, blue: 0.55), Machine.lamp]
                                          : [Theme.dynamic(0x9A8F80, 0x5B5650), Theme.dynamic(0x6E655A, 0x3A3734)],
                                     center: UnitPoint(x: 0.4, y: 0.35), startRadius: 0.5, endRadius: 5))
                .frame(width: 9, height: 9)
                .shadow(color: on ? Machine.lamp.opacity(0.75) : .clear, radius: 4)
            Circle().fill(.white.opacity(0.55)).frame(width: 2.6, height: 2.6).offset(x: -1.4, y: -1.6)
        }
        .frame(width: 20, height: 20)
        .contentShape(Rectangle())
        .animation(blinkOff ? .easeIn(duration: 0.06) : .easeOut(duration: 0.1), value: on)
        .task(id: self.on && !reduceMotion) {
            blinkOff = false
            guard self.on, !reduceMotion else { return }
            defer { blinkOff = false }
            do {
                for _ in 0..<2 {
                    try await Task.sleep(for: .milliseconds(140))
                    blinkOff = true
                    try await Task.sleep(for: .milliseconds(120))
                    blinkOff = false
                }
            } catch { return }
        }
    }
}

/// The serrated tear bar over the slot.
private struct TearBar: View {
    var body: some View {
        ZStack(alignment: .top) {
            Capsule().fill(Color.black.opacity(0.55)).frame(height: 3).padding(.horizontal, 2)
            Serrated(tooth: 4, depth: 2.2)
                .fill(LinearGradient(colors: [Machine.metal, Machine.metalDark], startPoint: .top, endPoint: .bottom))
                .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.5)).frame(height: 0.6).padding(.horizontal, 3) }
                .shadow(color: .black.opacity(0.18), radius: 0.8, y: 0.8)
                .frame(height: 9)
                .offset(y: 1)
        }
    }
}

/// A bar with a row of teeth along its lower edge.
private struct Serrated: Shape {
    var tooth: CGFloat
    var depth: CGFloat
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let base = rect.maxY - depth
        p.move(to: CGPoint(x: rect.minX + 2, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX - 2, y: rect.minY))
        p.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY + 2), control: CGPoint(x: rect.maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: base))
        var x = rect.maxX
        while x - tooth >= rect.minX - 0.01 {
            p.addLine(to: CGPoint(x: x - tooth / 2, y: rect.maxY))
            p.addLine(to: CGPoint(x: x - tooth, y: base))
            x -= tooth
        }
        p.addLine(to: CGPoint(x: rect.minX, y: base))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + 2))
        p.addQuadCurve(to: CGPoint(x: rect.minX + 2, y: rect.minY), control: CGPoint(x: rect.minX, y: rect.minY))
        p.closeSubpath()
        return p
    }
}

// MARK: - Settings

/// 版本切換：票根 or 加算機.
struct VersionSwitcherPicker: View {
    @AppStorage("versionSwitcher") private var switcher = VersionSwitcher.stubs.rawValue

    var body: some View {
        Picker(L("版本切換"), selection: $switcher) {
            ForEach(VersionSwitcher.allCases) { Text($0.title).tag($0.rawValue) }
        }
    }
}
