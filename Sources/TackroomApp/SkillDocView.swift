import SwiftUI
import AppKit
import TackroomKit

/// The skill's own text, printed on a receipt: the skill's particulars in
/// dotted rows at the head, its contents, then the text itself in the reading
/// serif. SKILL.md shows first; any other file in the folder is one click
/// away above the receipt. Long files open folded.
struct SkillDocument: View {
    @EnvironmentObject private var model: AppModel
    let copyPath: String?
    /// The skill folder (resolved), or nil for a single-file skill.
    let folder: String?
    /// The instruction file (SKILL.md or the single file).
    let entryFile: String?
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

    struct OpenFile {
        let copyPath: String?
        let path: String

        func path(in copy: String?) -> String? { copyPath == copy ? path : nil }
    }

    @State private var openFile: OpenFile?
    @State private var expanded = false
    @State private var showAllFiles = false
    @State private var headHovered = false
    /// Read off the main thread, so picking a skill never waits on the disk.
    @State private var files: [String] = []
    @State private var loaded: (path: String?, doc: Doc)?

    private static let foldAt = 60

    func documentPath(openFile: OpenFile?) -> String? { openFile?.path(in: copyPath) ?? entryFile }

    var body: some View {
        let current = documentPath(openFile: openFile) ?? files.first
        let doc = loaded.flatMap { $0.path == current ? $0.doc : nil } ?? Doc(lines: [])
        let lines = doc.lines
        let long = lines.count > Self.foldAt
        let shown = expanded || !long ? lines : Array(lines.prefix(Self.foldAt))
        let isMarkdown = current.map { ["md", "markdown", "txt", ""].contains(($0 as NSString).pathExtension.lowercased()) } ?? true

        VStack(alignment: .leading, spacing: 10) {
            if files.count > 1 { fileTabs(current: current) }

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
                            if h.line >= Self.foldAt { expanded = true }
                            DispatchQueue.main.async { withAnimation(Theme.ease) { scrollTo("L\(h.line)") } }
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
                Group {
                    if isMarkdown {
                        MarkdownLines(lines: shown, offset: doc.bodyStart, numbered: true)
                    } else {
                        Text(shown.joined(separator: "\n"))
                            .font(Typeface.data(11.5)).foregroundStyle(Theme.ink)
                            .lineSpacing(4).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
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
                ReceiptRule()
                footer(doc)
            }
            .id(current)
            .transition(.opacity)
            .padding(EdgeInsets(top: 28, leading: 30, bottom: 34, trailing: 30))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                LiftedCorners()
                ReceiptShape().fill(Theme.paper)
                    .shadow(color: .black.opacity(0.05), radius: 1, y: 1)
                    .shadow(color: .black.opacity(0.06), radius: 14, y: 6)
                    .overlay { ReceiptWear(wear: wear, seed: wearSeed) }
            }
        }
        .task(id: (folder ?? "") + "|" + (entryFile ?? "")) {
            let (folder, entry) = (folder, entryFile)
            let list = await model.tracked(L("正在讀取技能內容…"), priority: .utility) { Self.files(in: folder, entry: entry) }.value
            if !Task.isCancelled { files = list }
        }
        .task(id: current ?? "") {
            let path = current
            let doc = await model.tracked(L("正在讀取技能內容…"), priority: .utility) { path.map(Self.load) ?? .missing }.value
            guard !Task.isCancelled else { return }
            withAnimation(loaded == nil ? nil : .easeOut(duration: 0.15)) { loaded = (path, doc) }
        }
    }

    /// The folder's files as plain names in the data face; the one shown is
    /// underlined in ink.
    private func fileTabs(current: String?) -> some View {
        let cap = 9
        let shownFiles = showAllFiles || files.count <= cap + 1 ? files : Array(files.prefix(cap))
        return FlowRow(spacing: 2) {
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
        var state: LoadState = .ok
        // Worked out once when the file is read, off the main thread.
        var latin = 0, cjk = 0
        var headings: [(line: Int, text: String)] = []
        static let missing = Doc(lines: [], state: .missingFile)
    }

    nonisolated static func load(_ path: String) -> Doc {
        let limit = 400_000
        guard let handle = FileHandle(forReadingAtPath: path) else { return .missing }
        defer { try? handle.close() }
        let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0
        let data = (try? handle.read(upToCount: limit)) ?? Data()
        if data.prefix(4096).contains(0) { return Doc(lines: [], state: .binary) }
        let text = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n")
        var lines = text.components(separatedBy: "\n")
        var doc = Doc(lines: [], state: size > limit ? .tooBig(size) : .ok)
        // Frontmatter shows small and grey above the body.
        if lines.first?.trimmingCharacters(in: .whitespaces) == "---",
           let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) {
            doc.frontmatter = Array(lines[0...end])
            lines = Array(lines[(end + 1)...])
            doc.bodyStart = end + 1
        }
        while lines.first?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeFirst(); doc.bodyStart += 1 }
        doc.lines = lines
        (doc.latin, doc.cjk) = wordCount(lines)
        doc.headings = headings(lines)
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

    nonisolated static func headings(_ lines: [String]) -> [(line: Int, text: String)] {
        var out: [(Int, String)] = []
        var inCode = false
        for (i, l) in lines.enumerated() {
            if l.hasPrefix("```") { inCode.toggle(); continue }
            if !inCode, l.hasPrefix("## ") || l.hasPrefix("# ") {
                out.append((i, l.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)))
            }
        }
        return out
    }
}

/// A light Markdown renderer for reading: headings, lists, quotes, code
/// blocks and inline styles, set in the reading serif at 15 (1.7 line
/// height). Commands in backticks are the page's one touch of leather brown.
struct MarkdownLines: View {
    let lines: [String]
    let offset: Int
    /// Line numbers in the left margin, shown only while the pointer is on that block.
    var numbered = false
    private let blocks: [Block]

    init(lines: [String], offset: Int, numbered: Bool = false) {
        self.lines = lines
        self.offset = offset
        self.numbered = numbered
        blocks = Self.blocks(lines)
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(blocks, id: \.start) { b in
                Group {
                    if numbered, b.kind.isNumbered {
                        NumberedBlock(number: b.start + offset + 1) { view(for: b) }
                    } else {
                        view(for: b)
                    }
                }
                .id("L\(b.start)")
            }
        }
    }

    enum Kind {
        case heading(Int), code, bullet(String), quote, paragraph, blank
        var isNumbered: Bool { if case .blank = self { return false } else { return true } }
    }
    struct Block { var start: Int; var kind: Kind; var text: String }

    private static let size: CGFloat = 15
    /// 15 pt at 1.7: the font's own line height is about 18.
    private static let leading: CGFloat = 7.5

    private static func blocks(_ lines: [String]) -> [Block] {
        var out: [Block] = []
        var i = 0
        while i < lines.count {
            let l = lines[i]
            let t = l.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") {
                var code: [String] = []
                let s = i; i += 1
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") { code.append(lines[i]); i += 1 }
                out.append(Block(start: s, kind: .code, text: code.joined(separator: "\n"))); i += 1; continue
            }
            if t.isEmpty { out.append(Block(start: i, kind: .blank, text: "")) }
            else if t.hasPrefix("#") {
                let level = t.prefix(while: { $0 == "#" }).count
                out.append(Block(start: i, kind: .heading(level), text: t.dropFirst(level).trimmingCharacters(in: .whitespaces)))
            } else if let m = t.firstMatch(of: /^([-*+]|\d+\.)\s+(.*)$/) {
                let marker = m.1.first == "-" || m.1.first == "*" || m.1.first == "+" ? "•" : String(m.1)
                let indent = l.prefix(while: { $0 == " " }).count / 2
                out.append(Block(start: i, kind: .bullet(String(repeating: "    ", count: indent) + marker), text: String(m.2)))
            } else if t.hasPrefix(">") {
                out.append(Block(start: i, kind: .quote, text: t.dropFirst().trimmingCharacters(in: .whitespaces)))
            } else {
                out.append(Block(start: i, kind: .paragraph, text: t))
            }
            i += 1
        }
        return out
    }

    /// Inline Markdown; code spans in the data face, a little smaller, in brown.
    private func inline(_ s: String, size: CGFloat = Self.size) -> Text {
        var a = (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
        for run in a.runs where run.inlinePresentationIntent?.contains(.code) == true {
            a[run.range].font = Typeface.data((size * 0.82).rounded())
            a[run.range].foregroundColor = Theme.brand
        }
        return Text(a)
    }

    @ViewBuilder
    private func view(for b: Block) -> some View {
        switch b.kind {
        case .blank:
            Color.clear.frame(height: 6)
        case .heading(let level):
            inline(b.text, size: level == 1 ? 24 : level == 2 ? 18 : 16)
                .font(level == 1 ? Typeface.reading(24, weight: .semibold)
                      : level == 2 ? Typeface.reading(18, weight: .semibold) : Typeface.reading(16, italic: true))
                .foregroundStyle(Theme.ink)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, level == 1 ? 2 : 14).padding(.bottom, 4)
                .textSelection(.enabled)
        case .code:
            ScrollView(.horizontal, showsIndicators: false) {
                Text(b.text).font(Typeface.data(12)).foregroundStyle(Theme.ink).lineSpacing(4)
                    .textSelection(.enabled).padding(12)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 6).fill(Theme.pillBg))
            .padding(.vertical, 6)
        case .bullet(let marker):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(marker).font(.system(size: 12.5).monospacedDigit()).foregroundStyle(Theme.ink3)
                inline(b.text).font(Typeface.reading(Self.size)).foregroundStyle(Theme.ink)
                    .lineSpacing(Self.leading).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 2).textSelection(.enabled)
        case .quote:
            inline(b.text).font(Typeface.reading(Self.size)).foregroundStyle(Theme.ink2).lineSpacing(Self.leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 12)
                .overlay(alignment: .leading) { Theme.selStroke.frame(width: 2) }
                .padding(.vertical, 3)
        case .paragraph:
            inline(b.text).font(Typeface.reading(Self.size)).foregroundStyle(Theme.ink).lineSpacing(Self.leading)
                .fixedSize(horizontal: false, vertical: true).padding(.vertical, 2).textSelection(.enabled)
        }
    }
}

/// A block of the text with its line number in the margin, shown on hover.
private struct NumberedBlock<Content: View>: View {
    let number: Int
    @ViewBuilder var content: Content
    @State private var hovering = false

    var body: some View {
        content
            .overlay(alignment: .topLeading) {
                Text("\(number)")
                    .font(Typeface.data(10)).foregroundStyle(Theme.ink3)
                    .frame(width: 22, alignment: .trailing)
                    .offset(x: -28, y: 6)
                    .opacity(hovering ? 1 : 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .onHover { h in withAnimation(Theme.hoverFade) { hovering = h } }
    }
}

// MARK: - Receipt

/// Paper with a perforated top and bottom edge, like a till receipt.
struct ReceiptShape: Shape {
    var radius: CGFloat = 4.5
    var period: CGFloat = 11

    func path(in rect: CGRect) -> Path {
        // Traced as one outline with half-circle bites along the top and bottom
        // (no boolean operations, which cost a lot on every layout).
        let count = max(Int(rect.width / period), 1)
        let start = rect.minX + (rect.width - CGFloat(count) * period) / 2 + period / 2
        let centers = (0..<count).map { start + CGFloat($0) * period }
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        for x in centers {
            p.addLine(to: CGPoint(x: x - radius, y: rect.minY))
            p.addArc(center: CGPoint(x: x, y: rect.minY), radius: radius, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: true)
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

/// Wraps chips onto as many rows as needed.
struct FlowRow: Layout {
    var spacing: CGFloat = 6

    /// Each chip's size for the last row width asked about: sizing and placing
    /// ask the same question, and every chip's text is measured only once.
    struct Cache {
        var width: CGFloat?
        var sizes: [CGSize] = []
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }
    func updateCache(_ cache: inout Cache, subviews: Subviews) { cache = Cache() }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let width = proposal.width ?? 400
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0
        for s in sizes(subviews, within: width, cache: &cache) {
            if x > 0, x + s.width > width { x = 0; y += row + spacing; row = 0 }
            x += s.width + spacing; row = max(row, s.height)
        }
        return CGSize(width: width, height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for (v, s) in zip(subviews, sizes(subviews, within: bounds.width, cache: &cache)) {
            if x > bounds.minX, x + s.width > bounds.maxX { x = bounds.minX; y += row + spacing; row = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing; row = max(row, s.height)
        }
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
