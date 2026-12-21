import SwiftUI
import AppKit
import TackroomKit

/// The skill's own text, printed on a receipt: the skill's particulars in
/// dotted rows at the head, its contents, then the text itself in the reading
/// serif. SKILL.md shows first; any other file in the folder is one click
/// away in the file tabs. Long files open folded.
struct SkillDocument: View {
    @EnvironmentObject private var model: AppModel
    let copyPath: String?
    /// The skill folder (resolved), or nil for a single-file skill.
    let folder: String?
    /// The instruction file (SKILL.md or the single file).
    let entryFile: String?
    var revision: String?
    struct ReadKey: Equatable {
        let path: String?
        let revision: String?
    }
    /// 「共 3 個檔案 · 0 個程式」: the start of the receipt's foot.
    var fileSummary: String = ""
    /// Scrolls the detail pane to a line id ("L12").
    var scrollTo: (String) -> Void = { _ in }
    /// The skill's particulars, at the head of the receipt.
    var header: AnyView = AnyView(EmptyView())
    /// The note under the particulars; told whether the pointer is on the head.
    var margin: ((Bool) -> AnyView)?
    /// Pressed into the paper across the double rule (the source seal of a skill from the web).
    var sourceStamp: AnyView?
    /// How worn the receipt is, 0…1 (see `ReceiptAge`), and what varies its folds.
    var wear: Double = 0
    var wearSeed: String = ""
    /// The receipt's top edge: perforated, joined to a stub above it, or cut flat by a tear bar.
    var edge: ReceiptEdge = .perforated

    struct OpenFile {
        let copyPath: String?
        let path: String

        func path(in copy: String?) -> String? { copyPath == copy ? path : nil }
    }

    @State private var openFile: OpenFile?
    @State private var expanded = false
    @State private var pendingHeading: String?
    @State private var showAllFiles = false
    @State private var headHovered = false
    /// Read off the main thread, so picking a skill never waits on the disk.
    @State private var files: [String] = []
    @State private var loaded: (key: ReadKey, doc: Doc)?

    nonisolated private static let foldAt = 60

    func documentPath(openFile: OpenFile?) -> String? { openFile?.path(in: copyPath) ?? entryFile }

    var body: some View {
        let current = documentPath(openFile: openFile) ?? files.first
        let key = ReadKey(path: current, revision: revision)
        let doc = loaded.flatMap { $0.key == key ? $0.doc : nil } ?? Doc(lines: [])
        let lines = doc.lines
        let long = lines.count > Self.foldAt
        let shown = expanded || !long ? lines : Array(lines.prefix(Self.foldAt))
        let isMarkdown = doc.markdown != nil

        // 票根與出紙口都以文件頂端定位。分頁換行時只能把內文往下推。
        let attached = edge != .perforated
        VStack(alignment: .leading, spacing: attached ? 0 : 10) {
            if !files.isEmpty {
                fileTabs(current: current, original: doc.original)
                    .padding(attached ? EdgeInsets(top: 16, leading: 26, bottom: 0, trailing: 26) : EdgeInsets())
            }

            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    header
                        // An old receipt's printed values fade a little; the names beside them keep their ink.
                        .environment(\.receiptFade, ReceiptAge.fade(wear))
                    if let margin { margin(headHovered) }
                }
                .onHover { headHovered = $0 }
                let toc = isMarkdown ? doc.headings : []
                if toc.count >= 3 {
                    ReceiptRule()
                    LeaderColumns(rows: toc.map { h in
                        LeaderItem(key: h.text, value: "L\(h.line + doc.bodyStart + 1)") {
                            jump(to: "L\(h.line)", folded: !expanded && h.line >= Self.foldAt)
                        }
                    })
                }
                // The rule runs up to the source seal and stops short of it.
                ReceiptRule(double: true, seal: sourceStamp == nil ? 0 : Postmark.size)
                    .overlay(alignment: .trailing) { sourceStamp?.padding(.trailing, 2) }
                let extra = Self.extraFrontmatter(doc.frontmatter)
                if !extra.isEmpty {
                    Text(extra.joined(separator: "\n"))
                        .font(Typeface.data(11)).foregroundStyle(Theme.ink3)
                        .lineSpacing(3).textSelection(.enabled)
                        .padding(.bottom, 14)
                }
                // One text to select across, ⌘A and ⌘F in; folded text opens first.
                ReadingText(lines: shown, offset: doc.bodyStart, file: current, plain: !isMarkdown, numbered: true,
                            markdown: doc.markdown,
                            unfold: long && !expanded ? { withAnimation(Theme.ease) { expanded = true } } : nil,
                            openable: Set(files),
                            open: { f in
                                withAnimation(Theme.ease) {
                                    openFile = OpenFile(copyPath: copyPath, path: f)
                                    expanded = false
                                }
                            },
                            scrollTo: { id in
                                let line = Int(id.dropFirst()) ?? 0
                                jump(to: id, folded: !expanded && line >= Self.foldAt)
                            }, anchorsChanged: { anchors in
                                if let id = pendingHeading, anchors.contains(where: { $0.id == id }) {
                                    jump(to: id, folded: false)
                                }
                            })
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .overlay(alignment: .bottom) {
                    if long && !expanded {
                        ZStack(alignment: .bottom) {
                            LinearGradient(stops: [.init(color: Theme.paper.opacity(0), location: 0),
                                                   .init(color: Theme.paper, location: 0.72)],
                                           startPoint: .top, endPoint: .bottom)
                                .frame(height: 120).allowsHitTesting(false)
                            PillButton(title: L("展開全文（共 \(lines.count) 行）")) { withAnimation(Theme.ease) { expanded = true } }
                                .padding(.bottom, 4)
                        }
                    }
                }
                if case .tooBig(let size) = doc.state {
                    Text("檔案太大（\(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))），僅顯示開頭部分。")
                        .font(Typeface.aux).foregroundStyle(Theme.ink3).padding(.top, 10)
                }
                if case .binary = doc.state {
                    Text("非文字檔，請在 Finder 中開啟。").font(Typeface.body).foregroundStyle(Theme.ink2)
                }
                if case .missingFile = doc.state {
                    Text("找不到這個檔案。").font(Typeface.body).foregroundStyle(Theme.ink2)
                }
                if long && expanded {
                    Button("收合") { withAnimation(Theme.ease) { expanded = false } }
                        .buttonStyle(HoverTint(radius: 14, hPad: 14, height: 28)).font(Typeface.aux).foregroundStyle(Theme.ink2)
                        .frame(maxWidth: .infinity).padding(.top, 8)
                }
                if doc.hasReadingStats {
                    ReceiptRule()
                    footer(doc)
                }
            }
            .id(current)
            .transition(.opacity)
            // A slow read shows on the receipt itself, never in the floating box.
            .overlay(alignment: .topLeading) {
                if loaded?.key != key {
                    WorkLine(progress: model.progress, place: WorkPlace.skillText, title: L("正在讀取技能內容…"))
                }
            }
            .padding(EdgeInsets(top: attached && !files.isEmpty ? 14 : 28, leading: 30, bottom: 34, trailing: 30))
            // Held to the top: while a long text's height is a guess, centred print
            // slid on its paper each time the guess changed.
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background { if !attached { paper } }
        }
        .background { if attached { paper } }
        .task(id: [folder, entryFile, revision]) {
            let (folder, entry) = (folder, entryFile)
            let list = await model.tracked(L("正在讀取技能內容…"), priority: .utility, at: WorkPlace.skillText) { Self.files(in: folder, entry: entry) }.value
            guard !Task.isCancelled else { return }
            files = list
            if let tab = openFile?.path(in: copyPath), !list.contains(tab) {
                openFile = nil
                expanded = false
            }
        }
        .task(id: key) {
            pendingHeading = nil
            let path = current
            let doc = await model.tracked(L("正在讀取技能內容…"), priority: .utility, at: WorkPlace.skillText) { path.map(Self.load) ?? .missing }.value
            guard !Task.isCancelled else { return }
            withAnimation(loaded == nil ? nil : .easeOut(duration: 0.15)) { loaded = (key, doc) }
        }
    }

    private func jump(to id: String, folded: Bool) {
        pendingHeading = folded ? id : nil
        if folded { expanded = true }
        else { withAnimation(Theme.ease) { scrollTo(id) } }
    }

    private var paper: some View {
        ZStack {
            LiftedCorners()
            ReceiptShape(edge: edge).fill(Theme.paper)
                .shadow(color: .black.opacity(0.05), radius: 1, y: 1)
                .shadow(color: .black.opacity(0.06), radius: 14, y: 6)
                .overlay { ReceiptWear(wear: wear, seed: wearSeed, edge: edge) }
        }
    }

    /// The folder's files as plain names in the data face; the one shown is
    /// underlined in ink. 「拷貝全文」 at the end copies the file shown, as written.
    private func fileTabs(current: String?, original: String?) -> some View {
        let cap = 9
        let shownFiles = showAllFiles || files.count <= cap + 1 ? files : Array(files.prefix(cap))
        return FlowRow(spacing: 2, trailingControl: original != nil && current != nil) {
            if let original, let current {
                CopyFeedbackButton(title: L("拷貝全文")) {
                    NSPasteboard.general.clearContents()
                    return NSPasteboard.general.setString(original, forType: .string)
                }
                .id(current)
                .fixedSize()
                .controlHint(L("拷貝 \(relative(current)) 的原文"), wash: false)
                .padding(.top, 1)
            }
            ForEach(shownFiles, id: \.self) { f in
                let on = f == current
                Button {
                    withAnimation(Theme.ease) {
                        openFile = OpenFile(copyPath: copyPath, path: f)
                        expanded = false
                    }
                } label: {
                    Text(relative(f))
                        .font(Typeface.data())
                        .foregroundStyle(on ? Theme.ink : Theme.ink3)
                        .lineLimit(1).truncationMode(.middle)
                        .padding(.bottom, 3)
                        .overlay(alignment: .bottom) { if on { Theme.ink.frame(height: 1.5) } }
                        .padding(.horizontal, 6).frame(height: 26)
                }
                .buttonStyle(HoverTint(radius: 6))
                .controlHint(relative(f), wash: false)
            }
            if files.count > shownFiles.count || showAllFiles && files.count > cap + 1 {
                Button {
                    withAnimation(Theme.ease) { showAllFiles.toggle() }
                } label: {
                    Text(showAllFiles ? L("收合") : L("另外 \(files.count - shownFiles.count) 個"))
                        .font(Typeface.aux).foregroundStyle(Theme.ink2)
                }
                .buttonStyle(HoverTint(radius: 6, hPad: 6, height: 26))
            }
        }
        .padding(.leading, -2)
    }

    /// 「共 3 個檔案 · 0 個程式 · 1,204 字 · 約 5 分鐘」.
    private func footer(_ doc: Doc) -> some View {
        let count = (latin: doc.latin, cjk: doc.cjk)
        let minutes = max(1, Int((Double(count.latin) / 230 + Double(count.cjk) / 400).rounded()))
        let words = [fileSummary.isEmpty ? nil : fileSummary, L("\((count.latin + count.cjk).formatted()) 字"), L("約 \(minutes) 分鐘")]
            .compactMap { $0 }.joined(separator: " · ")
        // One line: a count never splits from its unit (「約 1 / 分鐘」).
        return Text(words).lineLimit(1).minimumScaleFactor(0.8)
        .font(Typeface.data(10.5)).monospacedDigit().foregroundStyle(Theme.ink3)
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
    }

    private func relative(_ path: String) -> String {
        guard let folder, path.hasPrefix(folder + "/") else { return (path as NSString).lastPathComponent }
        return String(path.dropFirst(folder.count + 1))
    }

    /// Latin words and Chinese or Japanese characters, counted apart (they read at different speeds).
    nonisolated static func wordCount(_ lines: [String]) -> (latin: Int, cjk: Int) {
        var latin = 0, cjk = 0, inWord = false
        for line in lines {
            for s in line.unicodeScalars {
                if (0x3400...0x9FFF).contains(s.value) || (0x3040...0x30FF).contains(s.value) || (0xF900...0xFAFF).contains(s.value) {
                    cjk += 1; inWord = false
                } else if CharacterSet.alphanumerics.contains(s) {
                    if !inWord { latin += 1; inWord = true }
                } else {
                    inWord = false
                }
            }
            inWord = false
        }
        return (latin, cjk)
    }

    // MARK: Loading

    enum LoadState: Equatable, Sendable { case ok, tooBig(Int), binary, missingFile }

    struct Doc: Sendable {
        var lines: [String]
        var frontmatter: [String] = []
        var bodyStart = 0
        // 只允許複製當前預覽已完整讀取的原文，保留前言與原始換行。
        var original: String?
        var markdown: ReadingMarkdown?
        var state: LoadState = .ok
        // Worked out once when the file is read, off the main thread.
        var latin = 0, cjk = 0
        var hasReadingStats: Bool { state == .ok && (latin > 0 || cjk > 0) }
        var headings: [(line: Int, text: String)] = []
        static let missing = Doc(lines: [], state: .missingFile)
    }

    nonisolated static func load(_ path: String) -> Doc {
        let limit = 400_000
        guard let handle = FileHandle(forReadingAtPath: path) else { return .missing }
        defer { try? handle.close() }
        let bytes: Data
        do { bytes = try handle.read(upToCount: limit + 1) ?? Data() }
        catch { return .missing }
        let data = bytes.prefix(limit)
        if data.contains(0) { return Doc(lines: [], state: .binary) }
        let complete = bytes.count <= limit
        let size = complete ? bytes.count : Int((try? handle.seekToEnd()) ?? UInt64(bytes.count))
        var doc = Doc(lines: [], original: complete ? String(data: data, encoding: .utf8) : nil,
                      state: complete ? .ok : .tooBig(size))
        let text = (doc.original ?? String(decoding: data, as: UTF8.self)).replacingOccurrences(of: "\r\n", with: "\n")
        var lines = text.components(separatedBy: "\n")
        let markdown = ["md", "markdown", "txt", ""].contains((path as NSString).pathExtension.lowercased())
        if !markdown {
            doc.lines = lines
            (doc.latin, doc.cjk) = wordCount(lines)
            return doc
        }
        // Frontmatter shows small and grey above the body.
        if lines.first?.trimmingCharacters(in: .whitespaces) == "---",
           let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) {
            doc.frontmatter = Array(lines[0...end])
            lines = Array(lines[(end + 1)...])
            doc.bodyStart = end + 1
        }
        let first = lines.firstIndex { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? lines.count
        lines.removeFirst(first)
        doc.bodyStart += first
        doc.lines = lines
        (doc.latin, doc.cjk) = wordCount(lines)
        let source = ReadingMarkdown(lines: lines)
        doc.markdown = source
        doc.headings = source.blocks.compactMap { block in
            guard case .heading(let level) = block.kind, level <= 2 else { return nil }
            return (block.start, block.text)
        }
        return doc
    }

    /// Extensions that are build leftovers or not readable as text.
    nonisolated static let skippedExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "pdf", "zip", "ico", "icns",
                                                 "woff", "woff2", "ttf", "otf", "pyc", "pyo", "class", "o", "so", "dylib"]

    /// Text files in the folder, the instruction file first. Skips hidden
    /// files, tool leftovers (__pycache__, node_modules, .pyc…) and stops at 200 files.
    nonisolated static func files(in folder: String?, entry: String?) -> [String] {
        var out: [String] = []
        if let entry { out.append(entry) }
        guard let folder, let e = FileManager.default.enumerator(at: URL(fileURLWithPath: folder),
              includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey], options: [.skipsHiddenFiles]) else { return out }
        for case let url as URL in e {
            if out.count >= 200 { break }
            if Scanner.isIgnored(url.lastPathComponent) || url.lastPathComponent.hasSuffix(".egg-info") {
                e.skipDescendants(); continue
            }
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            let p = url.path
            if p == entry || skippedExtensions.contains(url.pathExtension.lowercased()) { continue }
            out.append(p)
        }
        return [out.first].compactMap { $0 } + out.dropFirst().sorted()
    }

    /// Frontmatter lines other than the fences, name and description, which
    /// the header above already shows.
    static func extraFrontmatter(_ lines: [String]) -> [String] {
        var out: [String] = []
        var skipping = false
        for l in lines {
            if l.trimmingCharacters(in: .whitespaces) == "---" { continue }
            let indented = l.first == " " || l.first == "\t"
            if !indented { skipping = l.hasPrefix("name:") || l.hasPrefix("description:") }
            if !skipping { out.append(l) }
        }
        return out
    }
}

// MARK: - Receipt

/// How a receipt's top edge is cut.
enum ReceiptEdge: Equatable {
    /// Perforated, like a till receipt.
    case perforated
    /// Joined to the chosen stub of a stub row: a ticket stub rises from the
    /// top edge at `x`, `width` wide and `height` tall, with its two upper
    /// corners notched. Left of `plainUntil` the edge is a tear line, not holes.
    case stub(x: CGFloat, width: CGFloat, height: CGFloat, plainUntil: CGFloat)
    /// Cut straight by a tear bar.
    case flat
}

/// Paper with a perforated top and bottom edge, like a till receipt.
struct ReceiptShape: Shape {
    var edge: ReceiptEdge = .perforated
    var radius: CGFloat = 4.5
    var period: CGFloat = 11

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { if case .stub(let x, let w, _, _) = edge { AnimatablePair(x, w) } else { AnimatablePair(0, 0) } }
        set { if case .stub(_, _, let h, let until) = edge { edge = .stub(x: newValue.first, width: newValue.second, height: h, plainUntil: until) } }
    }

    func path(in rect: CGRect) -> Path {
        // Traced as one outline with half-circle bites along the top and bottom
        // (no boolean operations, which cost a lot on every layout).
        let count = max(Int(rect.width / period), 1)
        let start = rect.minX + (rect.width - CGFloat(count) * period) / 2 + period / 2
        let centers = (0..<count).map { start + CGFloat($0) * period }
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        switch edge {
        case .perforated:
            for x in centers {
                p.addLine(to: CGPoint(x: x - radius, y: rect.minY))
                p.addArc(center: CGPoint(x: x, y: rect.minY), radius: radius, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: true)
            }
        case .flat:
            break
        case .stub(let x, let width, let height, let plainUntil):
            // The stub: up the left side, notched corners, down the right side.
            let l = rect.minX + x, r = l + width, top = rect.minY - height, notch: CGFloat = 5
            p.addLine(to: CGPoint(x: l, y: rect.minY))
            p.addLine(to: CGPoint(x: l, y: top + notch))
            p.addArc(center: CGPoint(x: l, y: top), radius: notch, startAngle: .degrees(90), endAngle: .degrees(0), clockwise: true)
            p.addLine(to: CGPoint(x: r - notch, y: top))
            p.addArc(center: CGPoint(x: r, y: top), radius: notch, startAngle: .degrees(180), endAngle: .degrees(90), clockwise: true)
            p.addLine(to: CGPoint(x: r, y: rect.minY))
            for c in centers where c - radius > rect.minX + max(plainUntil, r) + 2 {
                p.addLine(to: CGPoint(x: c - radius, y: rect.minY))
                p.addArc(center: CGPoint(x: c, y: rect.minY), radius: radius, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: true)
            }
        }
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        for x in centers.reversed() {
            p.addLine(to: CGPoint(x: x + radius, y: rect.maxY))
            p.addArc(center: CGPoint(x: x, y: rect.maxY), radius: radius, startAngle: .degrees(0), endAngle: .degrees(180), clockwise: true)
        }
        p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}

/// A dashed rule across the receipt, or a double one before the text itself.
struct ReceiptRule: View {
    var double = false
    /// Room for the source seal at the end of the rule, where the rule stops:
    /// as wide and as tall as the seal, so it never sits on the print around it.
    var seal: CGFloat = 0

    var body: some View {
        VStack(spacing: 2) {
            line
            if double { line }
        }
        .padding(.trailing, seal == 0 ? 0 : seal + 8)
        .padding(.vertical, 16)
        .frame(minHeight: seal + 4)
        .accessibilityHidden(true)
    }

    private var line: some View {
        Rectangle().fill(.clear).frame(height: 1)
            .overlay(RuleLine().stroke(Theme.selStroke, style: StrokeStyle(lineWidth: 1, dash: double ? [] : [3, 3])))
    }
}

/// One dotted data row: 「來源 ……… example/skills」.
struct LeaderItem: Identifiable {
    var key: String
    var value: String
    var tone: Color = Theme.ink
    var keepsValue = false
    /// The whole row is a button (a contents entry).
    var action: (() -> Void)? = nil
    /// A small brown link after the value, such as 「恢復」.
    var link: (title: String, run: () -> Void)? = nil
    /// The whole value for the hint, when the row shows a shorter one.
    var full: String? = nil
    var id: String { key }
}

struct LeaderRow: View {
    let item: LeaderItem
    @State private var hovering = false
    @Environment(\.receiptFade) private var fade

    var body: some View {
        let row = HStack(alignment: .firstTextBaseline, spacing: item.keepsValue ? 6 : 8) {
            Text(item.key).foregroundStyle(item.action != nil && hovering ? Theme.ink : Theme.ink3)
                .lineLimit(1).truncationMode(.tail)
                // With keepsValue the value is fixed, so the key takes what the dotted leader leaves.
                .layoutPriority(item.keepsValue ? 1 : item.action == nil ? 2 : 0)
                .hint(item.keepsValue ? item.key : nil)
            RuleLine()
                .stroke(Theme.selStroke, style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [0.5, 3]))
                .frame(minWidth: item.keepsValue ? 6 : 10).frame(height: 1)
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 1 }
            Text(item.value).foregroundStyle(item.tone)
                // Only values in full ink fade, so every value stays well above 4.5:1.
                .opacity(item.tone == Theme.ink ? 1 - ReceiptAge.fade(fade, line: item.key) : 1)
                .lineLimit(1).truncationMode(.middle)
                .fixedSize(horizontal: item.keepsValue, vertical: false)
                .layoutPriority(1)
                .hint(item.full ?? item.value)
            if let link = item.link {
                Button(link.title, action: link.run).buttonStyle(.plain).foregroundStyle(Theme.brand).fixedSize()
            }
        }
        .font(Typeface.data()).monospacedDigit()
        .frame(minHeight: 22)
        .contentShape(Rectangle())

        if let action = item.action {
            Button(action: action) { row }
                .buttonStyle(.plain)
                .onHover { h in withAnimation(Theme.hoverFade) { hovering = h } }
        } else {
            row
        }
    }
}

/// Leader rows in two columns, or one when the receipt is narrow.
struct LeaderColumns: View {
    let rows: [LeaderItem]
    @State private var wide = true

    var body: some View {
        let columns = wide ? [GridItem(.flexible(), spacing: 22, alignment: .leading), GridItem(.flexible(), alignment: .leading)]
            : [GridItem(.flexible(), alignment: .leading)]
        LazyVGrid(columns: columns, alignment: .leading, spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in LeaderRow(item: row) }
        }
        .onGeometryChange(for: Bool.self) { $0.size.width >= 380 } action: { wide = $0 }
    }
}

/// A line through the middle of its frame, across or (vertical) down it.
struct RuleLine: Shape {
    var vertical = false

    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: vertical ? CGPoint(x: rect.midX, y: rect.minY) : CGPoint(x: rect.minX, y: rect.midY))
        p.addLine(to: vertical ? CGPoint(x: rect.midX, y: rect.maxY) : CGPoint(x: rect.maxX, y: rect.midY))
        return p
    }
}

/// 分隔符只有和下一項一起放得下才顯示，不佔下一行的開頭。
struct FlowSeparator: LayoutValueKey {
    static let defaultValue = false

    static func fits(x: CGFloat, width: CGFloat, spacing: CGFloat, next: CGFloat, available: CGFloat) -> Bool {
        x > 0 && x + width + spacing + next <= available
    }
}

/// Wraps chips onto as many rows as needed.
struct FlowRow: Layout {
    var spacing: CGFloat = 6
    /// Pin the first subview to the right of row one. Wrapped file names
    /// still have the full paper width available to them.
    var trailingControl = false

    /// Each chip's size for the last row width asked about: sizing and placing
    /// ask the same question, and every chip's text is measured only once.
    struct Cache {
        var width: CGFloat?
        var sizes: [CGSize] = []
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }
    func updateCache(_ cache: inout Cache, subviews: Subviews) { cache = Cache() }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        arrange(width: proposal.width ?? 400, subviews: subviews, cache: &cache, origin: nil)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        _ = arrange(width: bounds.width, subviews: subviews, cache: &cache, origin: bounds.origin)
    }

    private func arrange(width: CGFloat, subviews: Subviews, cache: inout Cache, origin: CGPoint?) -> CGSize {
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, available = width
        let measured = sizes(subviews, within: width, cache: &cache)
        var parted = false
        for (i, size) in measured.enumerated() {
            if subviews[i][FlowSeparator.self],
               i + 1 == measured.count || !FlowSeparator.fits(x: x, width: size.width, spacing: spacing,
                                                             next: measured[i + 1].width, available: available) {
                if let origin { subviews[i].place(at: origin, proposal: .zero) }
                // Without its dot the next item starts a row, even if it alone would still fit.
                parted = x > 0
                continue
            }
            let pinned = trailingControl && i == 0
            if pinned {
                available = max(0, width - size.width - 8)
            } else if row > 0, parted || x + size.width > available {
                x = 0
                y += row + spacing
                row = 0
                available = width
            }
            if let origin {
                let point = CGPoint(x: origin.x + (pinned ? width - size.width : x), y: origin.y + y)
                subviews[i].place(at: point, proposal: ProposedViewSize(size))
            }
            parted = false
            if !pinned { x += size.width + spacing }
            row = max(row, size.height)
        }
        return CGSize(width: width, height: y + row)
    }

    /// Every chip's natural size, squeezed to the row width when it is longer.
    private func sizes(_ subviews: Subviews, within width: CGFloat, cache: inout Cache) -> [CGSize] {
        if cache.width == width, cache.sizes.count == subviews.count { return cache.sizes }
        let sizes = subviews.map { v in
            let ideal = v.sizeThatFits(.unspecified)
            return ideal.width <= width ? ideal : v.sizeThatFits(ProposedViewSize(width: width, height: nil))
        }
        cache = Cache(width: width, sizes: sizes)
        return sizes
    }
}
