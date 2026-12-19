import SwiftUI
import AppKit
import TackroomKit

/// Markdown set for reading, as one text: a selection runs across paragraphs,
/// ⌘A selects all of it, ⌘F finds in it, and a copy is plain text. Headings,
/// lists, task boxes, quotes, tables and code blocks are drawn on the page;
/// lines a writer wrapped by hand are joined back into their paragraph.
struct ReadingText: View {
    let lines: [String]
    /// The source line of `lines[0]`, counted from 0 (after the frontmatter).
    var offset = 0
    /// The file the lines come from: named by 「拷貝位置」, and where relative links start.
    var file: String?
    /// Plain text (a script): every line in the data face, nothing parsed.
    var plain = false
    /// Line numbers in the left margin, shown while the pointer is on that block.
    var numbered = false
    var markdown: ReadingMarkdown?
    /// Set while more of the file is folded away: ⌘A and ⌘F open it first.
    var unfold: (() -> Void)?
    /// Files a relative link opens in place (the folder's tabs), and how.
    var openable: Set<String> = []
    var open: (String) -> Void = { _ in }
    /// Scrolls the page to an anchor id ("L12"), for `#heading` links.
    var scrollTo: (String) -> Void = { _ in }
    var anchorsChanged: ([ReadingAnchor]) -> Void = { _ in }

    /// The longest line: about 38 Chinese characters, or 72 letters, at 15 pt.
    static let measure: CGFloat = 580
    /// Room left of the text for its line numbers.
    static let gutter: CGFloat = 30

    @State private var anchors: [ReadingAnchor] = []

    var body: some View {
        let gutter = numbered ? Self.gutter : 0
        ReadingTextRepresentable(content: ReadingContent(lines: lines, offset: offset, file: file, plain: plain, markdown: markdown),
                                 gutter: gutter, unfold: unfold, openable: openable, open: open, scrollTo: scrollTo,
                                 anchors: $anchors)
            // Headings' places, for the contents to scroll to.
            .overlay(alignment: .topLeading) {
                // Stacked, so each mark's own frame sits at its heading.
                VStack(alignment: .leading, spacing: 0) {
                    // Reserve the heading ID for the mark alone. Giving it to
                    // the entire row also targets the gap above the heading.
                    ForEach(Array(anchors.enumerated()), id: \.offset) { n, a in
                        Color.clear.frame(width: 1, height: max(0, a.y - (n == 0 ? 0 : anchors[n - 1].y + 1)))
                        Color.clear.frame(width: 1, height: 1).id(a.id)
                    }
                }
                .offset(y: -52) // Leave headings below the floating controls.
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .whenChanged(of: anchors) { anchorsChanged(anchors) }
            .frame(maxWidth: Self.measure + gutter, alignment: .leading)
            .padding(.leading, -gutter)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ReadingAnchor: Identifiable, Equatable {
    let id: String
    let y: CGFloat
}

/// 在讀檔時解析完整正文，折疊只影響顯示，不截斷拷貝範圍或目錄。
struct ReadingMarkdown: Equatable, Sendable {
    let lines: [String]
    let blocks: [MarkdownBlock]

    init(lines: [String]) {
        self.lines = lines
        self.blocks = MarkdownBlocks.parse(lines)
    }
}

struct ReadingContent: Equatable {
    var lines: [String]
    var offset: Int
    var file: String?
    var plain: Bool
    var markdown: ReadingMarkdown?

    func source(for region: ReadingRegion) -> String {
        let lines = markdown?.lines ?? self.lines
        guard lines.indices.contains(region.start), lines.indices.contains(region.end) else { return "" }
        return lines[region.start...region.end].joined(separator: "\n")
    }
}

private struct ReadingTextRepresentable: NSViewRepresentable {
    let content: ReadingContent
    let gutter: CGFloat
    let unfold: (() -> Void)?
    let openable: Set<String>
    let open: (String) -> Void
    let scrollTo: (String) -> Void
    @Binding var anchors: [ReadingAnchor]

    func makeNSView(context: Context) -> ReadingTextView { ReadingTextView.make() }

    func updateNSView(_ view: ReadingTextView, context: Context) {
        view.unfold = unfold
        view.openable = openable
        view.open = open
        view.scrollToAnchor = scrollTo
        view.gutter = gutter
        view.reportAnchors = { new in if anchors != new { anchors = new } }
        view.show(content)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: ReadingTextView, context: Context) -> CGSize? {
        let width = proposal.width.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? ReadingText.measure + gutter
        let height = view.height(forWidth: width)
        // A probe at another width must not leave the text set at that width.
        view.refit()
        return CGSize(width: width, height: height)
    }

    static func dismantleNSView(_ view: ReadingTextView, coordinator: ()) { view.tearDown() }
}

// MARK: - The text view

/// A part of the text drawn or picked as one: a paragraph, an item, a table…
struct ReadingRegion {
    enum Kind: Equatable { case heading, paragraph, item, quote, code, table, rule, line }
    var kind: Kind
    var range: NSRange
    /// Source lines, counted from 0 in the lines shown.
    var start: Int
    var end: Int
    var language = ""
    /// A code block's code, as a copy gives it.
    var code = ""
    /// A table's rows, header first.
    var rows: [NSRange] = []
}

extension NSAttributedString.Key {
    /// What a copy puts on the clipboard in place of the text it covers
    /// (「☐」 for a task box, a tab between table cells).
    static let readingPlain = NSAttributedString.Key("tackroom.readingPlain")
}

final class ReadingTextView: NSTextView {
    var unfold: (() -> Void)?
    var openable: Set<String> = []
    var open: (String) -> Void = { _ in }
    var scrollToAnchor: (String) -> Void = { _ in }
    var reportAnchors: ([ReadingAnchor]) -> Void = { _ in }
    var gutter: CGFloat = 0 {
        didSet { if gutter != oldValue { fitContainer(to: frame.width); needsDisplay = true } }
    }

    private(set) var content = ReadingContent(lines: [], offset: 0, file: nil, plain: false)
    private(set) var regions: [ReadingRegion] = []
    /// Regions' rectangles in this view, worked out for `rectsWidth`.
    private var rects: [NSRect] = []
    private var rectsWidth: CGFloat = -1
    private var hovered: Int?
    private var headings: [String: (line: Int, title: String)] = [:]
    private var pendingSelectAll = false
    private var pendingFind = false

    private let lineNumber = NSTextField(labelWithString: "")
    private var copyButton: NSHostingView<CopyFeedbackButton>?
    private var copyFor: Int?
    /// While a copy button shows its check, it stays even if the pointer leaves.
    private var copyHolds = false
    private let linkAnchor = HintAnchorView()
    private var linkCovered = false
    private var keyMonitor: Any?
    private var findBar: NSHostingView<ReadingFindBar>?
    private let finder = ReadingFind()
    private var watchingScroll = false

    static func make() -> ReadingTextView {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 400, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = false
        container.heightTracksTextView = false
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        return ReadingTextView(frame: .zero, textContainer: container)
    }

    override init(frame: NSRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        isEditable = false
        isSelectable = true
        isRichText = true
        importsGraphics = false
        drawsBackground = false
        textContainerInset = .zero
        isVerticallyResizable = false
        isHorizontallyResizable = false
        autoresizingMask = []
        usesFindBar = false
        isIncrementalSearchingEnabled = false
        isAutomaticLinkDetectionEnabled = false
        displaysLinkToolTips = false
        layoutManager?.allowsNonContiguousLayout = false
        linkTextAttributes = [
            .foregroundColor: NSColor(Theme.ink),
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .underlineColor: NSColor(Theme.brandSoft),
            .cursor: NSCursor.pointingHand,
        ]
        selectedTextAttributes = [.backgroundColor: ReadingStyle.selection]

        lineNumber.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
        lineNumber.textColor = NSColor(Theme.ink3)
        lineNumber.alignment = .right
        lineNumber.alphaValue = 0
        lineNumber.setAccessibilityHidden(true)
        addSubview(lineNumber)
        linkAnchor.frame = .zero
        addSubview(linkAnchor)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }

    /// The text starts right of the line numbers.
    private var findInset: CGFloat { findBar == nil ? 0 : 48 }
    override var textContainerOrigin: NSPoint { NSPoint(x: gutter, y: findInset) }

    override func setFrameSize(_ newSize: NSSize) {
        let resized = frame.width != newSize.width
        super.setFrameSize(newSize)
        fitContainer(to: newSize.width)
        if resized, newSize.width > 0, !regions.isEmpty {
            updateRects()
            reportCurrentAnchors()
        }
    }

    func refit() {
        if frame.width > 0 { fitContainer(to: frame.width) }
    }

    private func fitContainer(to width: CGFloat) {
        let w = max(1, width - gutter)
        guard let container = textContainer, container.size.width != w else { return }
        container.size = NSSize(width: w, height: CGFloat.greatestFiniteMagnitude)
        rectsWidth = -1
    }

    // MARK: Content

    func show(_ new: ReadingContent) {
        guard new != content else {
            performPending()
            return
        }
        let sameFile = new.file == content.file && new.offset == content.offset
        content = new
        let built = ReadingBuilder.build(new)
        regions = built.regions
        rectsWidth = -1
        hovered = nil
        lineNumber.alphaValue = 0
        hideCopyButton()
        if linkCovered { linkAnchor.uncover(); linkCovered = false }
        // Unfolding keeps the selection; another file starts with none.
        let keep = sameFile ? selectedRanges : nil
        textStorage?.setAttributedString(built.text)
        headings.removeAll(keepingCapacity: true)
        var duplicates: [String: Int] = [:]
        func addHeading(_ title: String, line: Int) {
            let base = MarkdownBlocks.slug(title)
            var key = base
            while headings[key] != nil {
                duplicates[base, default: 0] += 1
                key = base + "-" + String(duplicates[base]!)
            }
            headings[key] = (line, title)
        }
        for r in regions where r.kind == .heading { addHeading(headingText(r), line: r.start) }
        if let source = new.markdown, new.lines.count < source.lines.count {
            for block in source.blocks where block.start >= new.lines.count {
                guard case .heading = block.kind else { continue }
                let title = (try? AttributedString(markdown: block.text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
                    .map { String($0.characters) } ?? block.text
                addHeading(title, line: block.start)
            }
        }
        if let keep {
            let length = textStorage?.length ?? 0
            let valid = keep.map(\.rangeValue).filter { NSMaxRange($0) <= length }
            if !valid.isEmpty { selectedRanges = valid.map { NSValue(range: $0) } }
            else { setSelectedRange(NSRange(location: 0, length: 0)) }
        } else {
            setSelectedRange(NSRange(location: 0, length: 0))
            closeFind()
        }
        if findBar != nil { finder.search(in: string, query: finder.query); highlightMatches() }
        invalidateIntrinsicContentSize()
        needsDisplay = true
        performPending()
        // Screen checks in a stand-in home: `-mockReading select:2-4,find:<words>,copied,line:3`.
        if !mocked, Paths.standInHome() != nil, let mock = UserDefaults.standard.string(forKey: "mockReading"), !new.lines.isEmpty {
            mocked = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.applyMock(mock) }
        }
    }

    private var mocked = false

    private func applyMock(_ mock: String) {
        updateRects()
        for part in mock.split(separator: ",").map(String.init) {
            let kv = part.split(separator: ":", maxSplits: 1).map(String.init)
            guard let key = kv.first else { continue }
            switch key {
            case "selectAll":
                super.selectAll(nil)
            case "select" where kv.count == 2:
                let ends = kv[1].split(separator: "-").compactMap { Int($0) }
                if ends.count == 2, ends[0] <= ends[1], regions.indices.contains(ends[1]) {
                    let a = regions[ends[0]].range, b = regions[ends[1]].range
                    if NSMaxRange(b) > a.location + 3 {
                        setSelectedRange(NSRange(location: a.location + 2, length: NSMaxRange(b) - a.location - 3))
                    }
                }
            case "find" where kv.count == 2:
                finder.query = kv[1]
                openFind()
            case "copied":
                if let i = regions.firstIndex(where: { $0.kind == .code }) {
                    showCopyButton(for: i)
                    copyButton?.rootView = CopyFeedbackButton(title: L("拷貝"), action: { true }, copied: true)
                    copyHolds = true
                }
            case "line" where kv.count == 2:
                if let n = Int(kv[1]), regions.indices.contains(n) { setHovered(n) }
            default:
                break
            }
        }
    }

    private func performPending() {
        guard unfold == nil else { return }
        if pendingSelectAll {
            pendingSelectAll = false
            super.selectAll(nil)
        }
        if pendingFind {
            pendingFind = false
            openFind()
        }
    }

    /// The text's height when laid out `width` wide (with the margin for numbers).
    func height(forWidth width: CGFloat) -> CGFloat {
        guard let layoutManager, let textContainer else { return 0 }
        let w = max(1, width - gutter)
        if textContainer.size.width != w {
            textContainer.size = NSSize(width: w, height: CGFloat.greatestFiniteMagnitude)
            rectsWidth = -1
        }
        layoutManager.ensureLayout(for: textContainer)
        var height = layoutManager.usedRect(for: textContainer).maxY
        if regions.last?.kind == .code { height += ReadingStyle.codePad }
        height += findInset
        updateRects()
        if frame.width == 0 || abs(frame.width - width) <= 0.5 { reportCurrentAnchors() }
        return ceil(height)
    }

    private func reportCurrentAnchors() {
        let found = anchors()
        DispatchQueue.main.async { [weak self] in self?.reportAnchors(found) }
    }

    private func anchors() -> [ReadingAnchor] {
        regions.indices.compactMap { i in
            regions[i].kind == .heading && i < rects.count ? ReadingAnchor(id: "L\(regions[i].start)", y: max(0, rects[i].minY - 6)) : nil
        }
    }

    /// The page scrolls itself (the contents, a find); setting new text or a
    /// selection never pulls it to the text's start.
    override func scrollRangeToVisible(_ range: NSRange) {}

    // MARK: Geometry

    private func updateRects() {
        guard let layoutManager, let textContainer else { return }
        let width = textContainer.size.width
        guard rectsWidth != width || rects.count != regions.count else { return }
        layoutManager.ensureLayout(for: textContainer)
        rects = regions.map { rect(of: $0.range) }
        rectsWidth = width
    }

    /// The lines a range is set on, in this view's coordinates.
    private func rect(of range: NSRange) -> NSRect {
        guard let layoutManager, let textContainer, range.length > 0 else { return .zero }
        let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        var r = NSRect.null
        layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { _, used, _, _, _ in r = r.union(used) }
        if r.isNull { r = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer) }
        return r.offsetBy(dx: gutter, dy: findInset)
    }

    /// A table cell's box (its padding included), in this view's coordinates.
    private func cellBox(_ range: NSRange) -> NSRect {
        guard let layoutManager, let storage = textStorage, range.length > 0,
              let style = storage.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle,
              let block = style.textBlocks.last else { return rect(of: range) }
        let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        return layoutManager.boundsRect(for: block, glyphRange: glyphs).offsetBy(dx: gutter, dy: findInset)
    }

    private func codeBox(_ i: Int) -> NSRect {
        let r = rects[i]
        let top = regions[i].language.isEmpty ? ReadingStyle.codePad : ReadingStyle.codePad + ReadingStyle.codeLabel
        return NSRect(x: gutter, y: r.minY - top, width: textContainer?.size.width ?? r.width,
                      height: r.height + top + ReadingStyle.codePad - ReadingStyle.codeLineSpacing)
    }

    private func region(at point: NSPoint) -> Int? {
        updateRects()
        for (i, r) in rects.enumerated() {
            let box = regions[i].kind == .code ? codeBox(i) : r.insetBy(dx: 0, dy: -4)
            if point.y >= box.minY && point.y <= box.maxY { return i }
        }
        return nil
    }

    // MARK: Drawing

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        updateRects()
        for (i, region) in regions.enumerated() where i < rects.count {
            switch region.kind {
            case .code:
                let box = codeBox(i)
                guard box.intersects(rect) else { continue }
                NSColor(Theme.pillBg).setFill()
                NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6).fill()
                if !region.language.isEmpty {
                    (region.language as NSString).draw(at: NSPoint(x: box.minX + 12, y: box.minY + 8),
                                                      withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular),
                                                                       .foregroundColor: NSColor(Theme.ink3)])
                }
            case .quote:
                let r = rects[i]
                guard r.intersects(rect.insetBy(dx: 0, dy: -4)) else { continue }
                NSColor(Theme.selStroke).setFill()
                NSRect(x: gutter, y: r.minY + 3, width: 2, height: max(0, r.height - ReadingStyle.leading - 2)).fill()
            case .rule:
                let r = rects[i]
                dash(from: NSPoint(x: gutter, y: r.midY), to: NSPoint(x: gutter + (textContainer?.size.width ?? 0), y: r.midY), dashed: true)
            case .table:
                guard rects[i].intersects(rect.insetBy(dx: 0, dy: -16)) else { continue }
                for (n, row) in region.rows.enumerated() {
                    let bottom = tableRowBottom(row)
                    guard let bottom else { continue }
                    let width = textContainer?.size.width ?? 0
                    dash(from: NSPoint(x: gutter, y: bottom), to: NSPoint(x: gutter + width, y: bottom), dashed: n > 0)
                }
            default:
                break
            }
        }
    }

    private func tableRowBottom(_ row: NSRange) -> CGFloat? {
        guard let storage = textStorage else { return nil }
        var bottom: CGFloat?
        (storage.string as NSString).enumerateSubstrings(in: row, options: [.byParagraphs, .substringNotRequired]) { _, _, enclosing, _ in
            let b = self.cellBox(enclosing).maxY
            bottom = max(bottom ?? b, b)
        }
        return bottom.map { floor($0) + 0.5 }
    }

    private func dash(from a: NSPoint, to b: NSPoint, dashed: Bool) {
        let path = NSBezierPath()
        path.move(to: NSPoint(x: a.x, y: floor(a.y) + 0.5))
        path.line(to: NSPoint(x: b.x, y: floor(b.y) + 0.5))
        path.lineWidth = 1
        if dashed { path.setLineDash([3, 3], count: 2, phase: 0) }
        NSColor(Theme.selStroke).setStroke()
        path.stroke()
    }

    // MARK: Pointer

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self && area.userInfo?["reading"] != nil { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: ["reading": true]))
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        // Over the copy button or the find bar: an arrow, not the text's I-beam.
        if [copyButton as NSView?, findBar as NSView?].contains(where: { $0?.frame.contains(point) == true }) {
            NSCursor.arrow.set()
            return
        }
        super.mouseMoved(with: event)
        pointer(at: point)
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        pointer(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        setHovered(nil)
        if linkCovered { linkAnchor.uncover(); linkCovered = false }
    }

    private func pointer(at point: NSPoint) {
        setHovered(region(at: point))
        coverLink(at: point)
    }

    private func setHovered(_ i: Int?) {
        guard i != hovered else { return }
        hovered = i
        if let i, gutter > 0, i < rects.count, regions[i].kind != .rule {
            let first = firstLine(of: regions[i])
            lineNumber.stringValue = "\(regions[i].start + content.offset + 1)"
            lineNumber.frame = NSRect(x: 0, y: first.baseline - 11, width: gutter - 8, height: 14)
            NSAnimationContext.runAnimationGroup { $0.duration = 0.14; lineNumber.animator().alphaValue = 1 }
        } else {
            NSAnimationContext.runAnimationGroup { $0.duration = 0.14; lineNumber.animator().alphaValue = 0 }
        }
        if let i, regions[i].kind == .code { showCopyButton(for: i) } else if !copyHolds { hideCopyButton() }
    }

    /// The first line of a region: where its number sits.
    private func firstLine(of region: ReadingRegion) -> (top: CGFloat, baseline: CGFloat) {
        guard let layoutManager, let storage = textStorage, region.range.length > 0 else { return (0, 12) }
        let index = min(region.range.location, max(0, storage.length - 1))
        let glyph = layoutManager.glyphIndexForCharacter(at: index)
        let line = layoutManager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
        let baseline = line.minY + layoutManager.location(forGlyphAt: glyph).y
        return (line.minY + findInset, baseline + findInset)
    }

    private func showCopyButton(for i: Int) {
        if copyFor == i, copyButton != nil { return }
        hideCopyButton()
        let text = regions[i].code
        let host = NSHostingView(rootView: CopyFeedbackButton(title: L("拷貝")) { [weak self] in
            NSPasteboard.general.clearContents()
            guard NSPasteboard.general.setString(text, forType: .string) else { return false }
            self?.holdCopyButton(i)
            return true
        })
        host.translatesAutoresizingMaskIntoConstraints = true
        let size = host.fittingSize
        let box = codeBox(i)
        host.frame = NSRect(x: box.maxX - size.width - 4, y: box.minY + 3, width: size.width, height: size.height)
        addSubview(host)
        copyButton = host
        copyFor = i
    }

    private func hideCopyButton() {
        copyHolds = false
        copyButton?.removeFromSuperview()
        copyButton = nil
        copyFor = nil
    }

    /// Keeps the button through its check, then lets it go if the pointer has left the block.
    private func holdCopyButton(_ i: Int) {
        copyHolds = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in
            guard let self else { return }
            self.copyHolds = false
            if self.hovered != i, self.copyFor == i { self.hideCopyButton() }
        }
    }

    // MARK: Links

    private func coverLink(at point: NSPoint) {
        guard let layoutManager, let textContainer, let storage = textStorage, storage.length > 0 else { return }
        let inContainer = NSPoint(x: point.x - gutter, y: point.y - findInset)
        var fraction: CGFloat = 0
        let glyph = layoutManager.glyphIndex(for: inContainer, in: textContainer, fractionOfDistanceThroughGlyph: &fraction)
        guard glyph < layoutManager.numberOfGlyphs else { return }
        let glyphRect = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer)
        let index = layoutManager.characterIndexForGlyph(at: glyph)
        var effective = NSRange()
        if glyphRect.contains(inContainer), index < storage.length,
           let link = storage.attribute(.link, at: index, longestEffectiveRange: &effective, in: NSRange(location: 0, length: storage.length)) {
            let hint = linkHint(link)
            let box = rect(of: effective)
            // The part of the link's lines under the pointer.
            let lineBox = layoutManager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil).offsetBy(dx: gutter, dy: findInset)
            let target = box.intersection(lineBox).isEmpty ? glyphRect.offsetBy(dx: gutter, dy: findInset) : box.intersection(lineBox)
            linkAnchor.cover(target, text: hint)
            linkCovered = true
        } else if linkCovered {
            linkAnchor.uncover()
            linkCovered = false
        }
    }

    private enum LinkTarget {
        case web(URL), file(String), elsewhere(String), heading(String, title: String), none
    }

    private func target(_ link: Any) -> LinkTarget {
        let url: URL? = (link as? URL) ?? (link as? String).flatMap { URL(string: $0) }
        guard let url else { return .none }
        if let scheme = url.scheme?.lowercased() {
            if scheme == "file" { return fileTarget(url.path) }
            return ["http", "https", "mailto"].contains(scheme) ? .web(url) : .none
        }
        let raw = url.absoluteString
        if raw.hasPrefix("#") {
            let slug = String(raw.dropFirst()).removingPercentEncoding ?? String(raw.dropFirst())
            if let h = headings[slug.lowercased()] {
                return .heading("L\(h.line)", title: h.title)
            }
            return .none
        }
        let path = url.path
        guard !path.isEmpty else { return .none }
        return fileTarget(path)
    }

    private func fileTarget(_ path: String) -> LinkTarget {
        let base = content.file.map { ($0 as NSString).deletingLastPathComponent } ?? ""
        let full = path.hasPrefix("/") ? path : URL(fileURLWithPath: base).appendingPathComponent(path).standardizedFileURL.path
        if openable.contains(full) { return .file(full) }
        return .elsewhere(full)
    }

    private func headingText(_ r: ReadingRegion) -> String {
        guard let storage = textStorage, NSMaxRange(r.range) <= storage.length else { return "" }
        return (storage.string as NSString).substring(with: r.range).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func relative(_ path: String) -> String {
        guard let folder = content.file.map({ ($0 as NSString).deletingLastPathComponent }), path.hasPrefix(folder + "/") else {
            return (path as NSString).lastPathComponent
        }
        return String(path.dropFirst(folder.count + 1))
    }

    private func linkHint(_ link: Any) -> String {
        switch target(link) {
        case .web(let url): return url.absoluteString
        case .file(let path): return L("在這裡打開 \(relative(path))")
        case .elsewhere(let path): return L("在 Finder 顯示 \(relative(path))")
        case .heading(_, let title): return L("跳到「\(title)」")
        case .none: return (link as? URL)?.absoluteString ?? "\(link)"
        }
    }

    override func clicked(onLink link: Any, at charIndex: Int) {
        switch target(link) {
        case .web(let url): NSWorkspace.shared.open(url)
        case .file(let path): open(path)
        case .elsewhere(let path):
            guard FileManager.default.fileExists(atPath: path) else { NSSound.beep(); return }
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        case .heading(let id, _): scrollToAnchor(id)
        case .none: NSSound.beep()
        }
    }

    // MARK: Copying

    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }

    override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        let text = selectedRanges.map(\.rangeValue).filter { $0.length > 0 }.map(plain).joined(separator: "\n")
        guard !text.isEmpty else { return false }
        pboard.declareTypes([.string], owner: nil)
        return pboard.setString(text, forType: .string)
    }

    override func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        writeSelection(to: pboard, types: [type])
    }

    /// The text as plain text: task boxes as ☐ ☑, table cells split by tabs.
    func plain(_ range: NSRange) -> String {
        guard let storage = textStorage else { return "" }
        var out = ""
        let ns = storage.string as NSString
        storage.enumerateAttribute(.readingPlain, in: range) { value, r, _ in
            if let v = value as? String { out += v } else { out += ns.substring(with: r) }
        }
        return out.replacingOccurrences(of: "\u{2028}", with: "\n")
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let menu = NSMenu()
        if selectedRange().length > 0 {
            let copy = NSMenuItem(title: L("拷貝"), action: #selector(copy(_:)), keyEquivalent: "")
            copy.target = self
            menu.addItem(copy)
        }
        if let i = region(at: point) {
            let r = regions[i]
            let copyPart = NSMenuItem(title: L("拷貝這段"), action: #selector(copySource(_:)), keyEquivalent: "")
            copyPart.target = self
            copyPart.representedObject = i
            menu.addItem(copyPart)
            if let file = content.file {
                let name = (file as NSString).lastPathComponent
                let where_ = NSMenuItem(title: L("拷貝位置（\(name) 第 \(r.start + content.offset + 1) 行）"),
                                        action: #selector(copyPlace(_:)), keyEquivalent: "")
                where_.target = self
                where_.representedObject = i
                menu.addItem(where_)
            }
        }
        if !content.lines.isEmpty {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            let all = NSMenuItem(title: L("全選"), action: #selector(selectAll(_:)), keyEquivalent: "")
            all.target = self
            menu.addItem(all)
            let find = NSMenuItem(title: L("在正文中尋找…"), action: #selector(findFromMenu(_:)), keyEquivalent: "")
            find.target = self
            menu.addItem(find)
        }
        return menu
    }

    /// The block's own Markdown, as written in the file.
    @objc private func copySource(_ item: NSMenuItem) {
        guard let i = item.representedObject as? Int, i < regions.count else { return }
        let r = regions[i]
        let source = content.source(for: r)
        guard !source.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(source, forType: .string)
    }

    /// 「/path/to/SKILL.md:31」, the form agents and editors read.
    @objc private func copyPlace(_ item: NSMenuItem) {
        guard let i = item.representedObject as? Int, i < regions.count, let file = content.file else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("\(file):\(regions[i].start + content.offset + 1)", forType: .string)
    }

    @objc private func findFromMenu(_ sender: Any?) { requestFind() }

    override func selectAll(_ sender: Any?) {
        if let unfold {
            pendingSelectAll = true
            unfold()
            return
        }
        super.selectAll(sender)
    }

    // MARK: Finding

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor); self.keyMonitor = nil }
        guard window != nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let window = self.window, event.window === window, self.ownsFocus(window.firstResponder) else { return event }
            let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
            let key = event.charactersIgnoringModifiers?.lowercased()
            if flags == .command, key == "f" { self.requestFind(); return nil }
            if self.findBar != nil {
                if flags == .command, key == "g" { self.step(1); return nil }
                if flags == [.command, .shift], key == "g" { self.step(-1); return nil }
                if event.keyCode == 53 { self.closeFind(keepMatch: true); return nil }
            }
            return event
        }
    }

    func tearDown() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor); self.keyMonitor = nil }
        stopWatchingScroll()
        if linkCovered { linkAnchor.uncover(); linkCovered = false }
    }

    private func stopWatchingScroll() {
        if watchingScroll { NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: nil) }
        watchingScroll = false
    }

    private func ownsFocus(_ responder: NSResponder?) -> Bool {
        if responder === self { return true }
        if let view = responder as? NSView, let findBar, view.isDescendant(of: findBar) { return true }
        return false
    }

    private func requestFind() {
        if let unfold {
            pendingFind = true
            unfold()
            return
        }
        openFind()
    }

    private func openFind() {
        if findBar == nil {
            finder.query = selectedRange().length > 0 && selectedRange().length < 80
                ? (string as NSString).substring(with: selectedRange()) : finder.query
            let bar = ReadingFindBar(find: finder,
                                     changed: { [weak self] in self?.searchChanged() },
                                     step: { [weak self] in self?.step($0) },
                                     close: { [weak self] in self?.closeFind(keepMatch: true) })
            let host = NSHostingView(rootView: bar)
            host.translatesAutoresizingMaskIntoConstraints = true
            addSubview(host)
            findBar = host
            findBarVisibilityChanged()
            if let clip = enclosingScrollView?.contentView {
                clip.postsBoundsChangedNotifications = true
                NotificationCenter.default.addObserver(self, selector: #selector(clipScrolled(_:)), name: NSView.boundsDidChangeNotification, object: clip)
                watchingScroll = true
            }
            searchChanged()
        }
        finder.focus += 1
        placeFindBar()
    }

    private func findBarVisibilityChanged() {
        rectsWidth = -1
        updateRects()
        reportCurrentAnchors()
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    @objc private func clipScrolled(_ note: Notification) { placeFindBar() }

    private func placeFindBar() {
        guard let findBar else { return }
        let size = NSSize(width: min(332, bounds.width), height: 40)
        var top: CGFloat = 0
        if let clip = enclosingScrollView?.contentView {
            let visibleTop = clip.isFlipped ? clip.bounds.minY : clip.bounds.maxY
            top = convert(NSPoint(x: 0, y: visibleTop), from: clip).y
        }
        // Below the pane's floating buttons, and never past the end of the text.
        var y = min(max(4, top + 56), max(4, bounds.height - size.height - 4))
        if finder.matches.indices.contains(finder.current) {
            let match = rect(of: finder.matches[finder.current])
            if match.maxY > y && match.minY < y + size.height { y = min(match.maxY + 4, max(4, bounds.height - size.height)) }
        }
        findBar.frame = NSRect(x: bounds.width - size.width, y: y, width: size.width, height: size.height)
    }

    private func searchChanged() {
        finder.search(in: string, query: finder.query)
        highlightMatches()
        revealCurrent()
    }

    private func step(_ by: Int) {
        guard !finder.matches.isEmpty else { NSSound.beep(); return }
        finder.current = (finder.current + by + finder.matches.count) % finder.matches.count
        highlightMatches()
        revealCurrent()
    }

    private func highlightMatches() {
        guard let layoutManager, let storage = textStorage else { return }
        let all = NSRange(location: 0, length: storage.length)
        layoutManager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: all)
        // Keep every result navigable without styling thousands of runs on each step.
        let indices = finder.matches.count > 2_000 ? finder.current..<(finder.current + 1) : finder.matches.indices
        for n in indices where finder.matches.indices.contains(n) {
            let m = finder.matches[n]
            guard NSMaxRange(m) <= storage.length else { continue }
            layoutManager.addTemporaryAttribute(.backgroundColor, value: n == finder.current ? ReadingStyle.currentMatch : ReadingStyle.match,
                                                forCharacterRange: m)
        }
    }

    private func revealCurrent() {
        guard finder.current < finder.matches.count else { return }
        let r = rect(of: finder.matches[finder.current])
        // Clear of the find bar and the pane's buttons above it.
        scrollToVisible(r.insetBy(dx: 0, dy: -90))
        placeFindBar()
    }

    private func closeFind(keepMatch: Bool = false) {
        guard let findBar else { return }
        if keepMatch, finder.current < finder.matches.count {
            setSelectedRange(finder.matches[finder.current])
        }
        findBar.removeFromSuperview()
        self.findBar = nil
        findBarVisibilityChanged()
        stopWatchingScroll()
        if let layoutManager, let storage = textStorage {
            layoutManager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: NSRange(location: 0, length: storage.length))
        }
        finder.matches = []
        if keepMatch { window?.makeFirstResponder(self) }
    }

    override func layout() {
        super.layout()
        if findBar != nil { placeFindBar() }
        if let i = copyFor, let copyButton, i < rects.count {
            let box = codeBox(i)
            let size = copyButton.frame.size
            copyButton.frame.origin = NSPoint(x: box.maxX - size.width - 4, y: box.minY + 3)
        }
    }
}

// MARK: - Find

final class ReadingFind: ObservableObject {
    @Published var query = ""
    @Published var matches: [NSRange] = []
    @Published var current = 0
    /// Bumped to put the cursor back in the field (⌘F again).
    @Published var focus = 0

    func search(in text: String, query: String) {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { matches = []; current = 0; return }
        let ns = text as NSString
        var found: [NSRange] = []
        var from = 0
        while from < ns.length {
            let r = ns.range(of: q, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                             range: NSRange(location: from, length: ns.length - from))
            if r.location == NSNotFound || r.length == 0 { break }
            found.append(r)
            from = NSMaxRange(r)
        }
        matches = found
        current = min(current, max(0, found.count - 1))
        if found.isEmpty { current = 0 }
    }
}

/// Find in the text, on the paper by the place being read.
struct ReadingFindBar: View {
    @ObservedObject var find: ReadingFind
    let changed: () -> Void
    let step: (Int) -> Void
    let close: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(Theme.ink3)
                .padding(.leading, 4)
            TextField(L("在正文中尋找"), text: $find.query)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .frame(minWidth: 44, idealWidth: 150, maxWidth: 150)
                .focused($focused)
                .onSubmit { step(1) }
                .whenChanged(of: find.query) { find.current = 0; changed() }
            Text(count)
                .font(Typeface.data(10.5)).monospacedDigit()
                .foregroundStyle(Theme.ink3)
                .frame(minWidth: 44, alignment: .trailing)
            Button { step(-1) } label: { Image(systemName: "chevron.up").frame(width: 22, height: 22) }
                .buttonStyle(HoverTint(radius: 5)).controlHint(L("上一個"), wash: false)
            Button { step(1) } label: { Image(systemName: "chevron.down").frame(width: 22, height: 22) }
                .buttonStyle(HoverTint(radius: 5)).controlHint(L("下一個"), wash: false)
            Button { close() } label: { Image(systemName: "xmark").frame(width: 22, height: 22) }
                .buttonStyle(HoverTint(radius: 5)).controlHint(L("結束尋找"), wash: false)
        }
        .font(.system(size: 10.5, weight: .semibold))
        .foregroundStyle(Theme.ink2)
        .padding(.horizontal, 6)
        .frame(height: 32)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.card)
            .shadow(color: .black.opacity(0.12), radius: 6, y: 2))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.hair, lineWidth: 0.5))
        .padding(4)
        .onAppear { focused = true }
        .whenChanged(of: find.focus) { focused = true }
    }

    private var count: String {
        if find.query.trimmingCharacters(in: .whitespaces).isEmpty { return "" }
        if find.matches.isEmpty { return L("沒有找到") }
        return "\(find.current + 1)/\(find.matches.count)"
    }
}

// MARK: - Copy buttons

/// A small 「拷貝」 that turns into 「已拷貝」 with a check for 1.2 seconds.
struct CopyFeedbackButton: View {
    let title: String
    let action: () -> Bool
    @State var copied = false
    @State private var reset: Task<Void, Never>?

    var body: some View {
        Button {
            guard action() else { NSSound.beep(); return }
            withAnimation(.easeOut(duration: 0.15)) { copied = true }
            reset?.cancel()
            reset = Task { @MainActor in
                try? await Task.sleep(for: .seconds(1.2))
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.2)) { copied = false }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 10.5, weight: .semibold))
                    .modifier(SymbolSwap())
                // As wide as its longest words, so the check never squeezes them.
                ZStack(alignment: .leading) {
                    Text(title).hidden()
                    Text(L("已拷貝")).hidden()
                    Text(copied ? L("已拷貝") : title)
                }
            }
            .font(Typeface.aux)
            .foregroundStyle(copied ? Theme.green : Theme.ink2)
        }
        .buttonStyle(HoverTint(radius: 6, hPad: 7, height: 24))
        .accessibilityLabel(copied ? L("已拷貝") : title)
    }
}

private struct SymbolSwap: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 14, *), !Theme.reduceMotion {
            content.contentTransition(.symbolEffect(.replace))
        } else {
            content
        }
    }
}

// MARK: - Setting the text

enum ReadingStyle {
    static let size: CGFloat = 15
    /// About 1.65 at 15 pt: the serif and Songti together stand about 19 tall.
    static let leading: CGFloat = 6
    static let codeLineSpacing: CGFloat = 4
    static let codePad: CGFloat = 12
    static let codeLabel: CGFloat = 16

    static var selection: NSColor { NSColor(Theme.dynamicA(0xA4502A, 0.18, 0xD9774F, 0.32)) }
    static var match: NSColor { NSColor(Theme.dynamicA(0xC9A227, 0.28, 0xE9C46A, 0.28)) }
    static var currentMatch: NSColor { NSColor(Theme.dynamicA(0xE0A800, 0.62, 0xE9AD5E, 0.6)) }
}

@MainActor enum ReadingBuilder {
    struct Built {
        var text: NSAttributedString
        var regions: [ReadingRegion]
    }

    static func build(_ content: ReadingContent) -> Built {
        if content.plain { return buildPlain(content.lines) }
        guard let source = content.markdown else { return buildMarkdown(MarkdownBlocks.parse(content.lines)) }
        if content.lines.count == source.lines.count { return buildMarkdown(source.blocks) }
        var preview = buildMarkdown(MarkdownBlocks.parse(content.lines))
        if let i = preview.regions.indices.last,
           let block = source.blocks.first(where: { $0.start == preview.regions[i].start }) {
            preview.regions[i].end = block.end
            if case .code = block.kind { preview.regions[i].code = block.text }
        }
        return preview
    }

    private static var ink: NSColor { NSColor(Theme.ink) }
    private static var ink2: NSColor { NSColor(Theme.ink2) }
    private static var ink3: NSColor { NSColor(Theme.ink3) }
    private static var brand: NSColor { NSColor(Theme.brand) }

    /// A script or other plain file: every line kept as it is, in the data face.
    private static func buildPlain(_ lines: [String]) -> Built {
        let out = NSMutableAttributedString()
        var regions: [ReadingRegion] = []
        let style = paragraph(lineSpacing: 4)
        let font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        for (i, line) in lines.enumerated() {
            let start = out.length
            out.append(NSAttributedString(string: line + (i == lines.count - 1 ? "" : "\n"),
                                          attributes: [.font: font, .foregroundColor: ink, .paragraphStyle: style]))
            regions.append(ReadingRegion(kind: .line, range: NSRange(location: start, length: max(0, out.length - start)), start: i, end: i))
        }
        return Built(text: out, regions: regions)
    }

    private static func buildMarkdown(_ blocks: [MarkdownBlock]) -> Built {
        let out = NSMutableAttributedString()
        var regions: [ReadingRegion] = []
        var previous: MarkdownBlock?
        for block in blocks {
            let gap = spacing(before: block, after: previous)
            let start = out.length
            var region = ReadingRegion(kind: .paragraph, range: NSRange(), start: block.start, end: block.end)
            switch block.kind {
            case .heading(let level):
                region.kind = .heading
                let size: CGFloat = level == 1 ? 24 : level == 2 ? 18 : level == 3 ? 16 : 15
                let s = inline(block.text, size: size, color: level >= 4 ? ink2 : ink) { _, italic in
                    Typeface.readingFont(size, weight: .semibold, italic: italic)
                }
                s.addAttribute(.paragraphStyle, value: paragraph(lineSpacing: 3, before: gap), range: NSRange(location: 0, length: s.length))
                out.append(s)
            case .paragraph:
                let s = reading(block.text)
                s.addAttribute(.paragraphStyle, value: paragraph(lineSpacing: ReadingStyle.leading, before: gap), range: NSRange(location: 0, length: s.length))
                out.append(s)
            case .quote:
                region.kind = .quote
                let s = reading(block.text, color: ink2)
                s.addAttribute(.paragraphStyle, value: paragraph(lineSpacing: ReadingStyle.leading, before: gap, head: 14), range: NSRange(location: 0, length: s.length))
                out.append(s)
            case .item(let depth, let marker):
                region.kind = .item
                out.append(item(block.text, depth: depth, marker: marker, before: gap))
            case .code(let language):
                region.kind = .code
                region.language = language
                region.code = block.text
                let top = ReadingStyle.codePad + (language.isEmpty ? 0 : ReadingStyle.codeLabel)
                let style = paragraph(lineSpacing: ReadingStyle.codeLineSpacing, before: gap + top, head: 12, tail: -12)
                // One paragraph, its lines split by line separators, so its spacing comes once.
                let body = block.text.isEmpty ? " " : block.text.replacingOccurrences(of: "\n", with: "\u{2028}")
                out.append(NSAttributedString(string: body, attributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), .foregroundColor: ink, .paragraphStyle: style,
                ]))
            case .table(let header, let alignments, let rows):
                region.kind = .table
                region.rows = table(header: header, alignments: alignments, rows: rows, before: gap, into: out)
            case .rule:
                region.kind = .rule
                let style = NSMutableParagraphStyle()
                style.paragraphSpacingBefore = gap + 8
                style.minimumLineHeight = 12
                style.maximumLineHeight = 12
                out.append(NSAttributedString(string: "\u{00A0}", attributes: [.font: NSFont.systemFont(ofSize: 4), .paragraphStyle: style,
                                                                                   .readingPlain: "———"]))
            }
            // A table's cells end their own paragraphs.
            if region.kind != .table {
                var attributes = out.length > start ? out.attributes(at: out.length - 1, effectiveRange: nil) : [:]
                attributes.removeValue(forKey: .readingPlain)
                attributes.removeValue(forKey: .link)
                out.append(NSAttributedString(string: "\n", attributes: attributes))
            }
            region.range = NSRange(location: start, length: out.length - start)
            regions.append(region)
            previous = block
        }
        // No empty line after the last block.
        if out.length > 0, (out.string as NSString).substring(from: out.length - 1) == "\n" {
            out.deleteCharacters(in: NSRange(location: out.length - 1, length: 1))
            if var last = regions.popLast() {
                last.range.length = min(last.range.length, out.length - last.range.location)
                if let lastRow = last.rows.indices.last {
                    last.rows[lastRow].length = min(last.rows[lastRow].length, out.length - last.rows[lastRow].location)
                }
                regions.append(last)
            }
        }
        return Built(text: out, regions: regions)
    }

    /// Space above a block, from the block before it.
    static func spacing(before block: MarkdownBlock, after previous: MarkdownBlock?) -> CGFloat {
        guard let previous else { return 0 }
        var gap: CGFloat
        switch (previous.kind, block.kind) {
        case (.heading, .heading): gap = 8
        case (.rule, _): gap = 0
        case (_, .heading(let level)): gap = level == 1 ? 14 : 22
        case (.heading, _): gap = 4
        case (.item, .item): gap = block.afterBlank ? 8 : 0
        default: gap = 8
        }
        switch previous.kind {
        case .code: gap += ReadingStyle.codePad + 4
        case .table: gap += 6
        case .rule: gap += 8
        default: break
        }
        if case .code = block.kind { gap += 4 }
        if case .table = block.kind { gap += 4 }
        return gap
    }

    static func paragraph(lineSpacing: CGFloat, before: CGFloat = 0, head: CGFloat = 0, first: CGFloat? = nil, tail: CGFloat = 0,
                          tab: CGFloat? = nil) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = lineSpacing
        p.paragraphSpacingBefore = before
        p.headIndent = head
        p.firstLineHeadIndent = first ?? head
        p.tailIndent = tail
        p.lineBreakMode = .byWordWrapping
        if let tab {
            p.tabStops = [NSTextTab(textAlignment: .left, location: tab)]
            p.defaultTabInterval = tab
        }
        return p
    }

    private static func reading(_ text: String, size: CGFloat = ReadingStyle.size, color: NSColor? = nil) -> NSMutableAttributedString {
        inline(text, size: size, color: color ?? ink) { bold, italic in
            Typeface.readingFont(size, weight: bold ? .semibold : .regular, italic: italic)
        }
    }

    private static func item(_ text: String, depth: Int, marker: MarkdownBlock.Marker, before: CGFloat) -> NSAttributedString {
        let base = CGFloat(depth) * 20
        let markerFont = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .regular)
        let out = NSMutableAttributedString()
        var width: CGFloat = 18
        switch marker {
        case .bullet:
            out.append(NSAttributedString(string: "•\t", attributes: [.font: markerFont, .foregroundColor: ink3, .readingPlain: "• "]))
        case .number(let n):
            width = max(18, ceil((n as NSString).size(withAttributes: [.font: markerFont]).width) + 7)
            out.append(NSAttributedString(string: n + "\t", attributes: [.font: markerFont, .foregroundColor: ink3, .readingPlain: n + " "]))
        case .task(let done):
            width = 22
            let attachment = NSTextAttachment()
            attachment.attachmentCell = TaskBoxCell(done: done)
            let box = NSMutableAttributedString(attributedString: NSAttributedString(attachment: attachment))
            box.addAttributes([.readingPlain: done ? "☑ " : "☐ ", .font: markerFont], range: NSRange(location: 0, length: box.length))
            out.append(box)
            out.append(NSAttributedString(string: "\t", attributes: [.font: markerFont, .readingPlain: ""]))
        case .none:
            break
        }
        let body = reading(text)
        out.append(body)
        let continuation: Bool
        if case .none = marker { continuation = true } else { continuation = false }
        let style = continuation
            ? paragraph(lineSpacing: ReadingStyle.leading, before: before, head: base + 18)
            : paragraph(lineSpacing: ReadingStyle.leading, before: before, head: base + width, first: base, tab: base + width)
        out.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: out.length))
        return out
    }

    /// Appends a table, one paragraph per cell; returns each row's range.
    private static func table(header: [String], alignments: [MarkdownBlock.Alignment], rows: [[String]], before: CGFloat,
                              into out: NSMutableAttributedString) -> [NSRange] {
        let columns = max(1, header.count)
        let table = NSTextTable()
        table.numberOfColumns = columns
        // Each column as wide as its longest cell asks, in proportion, none
        // squeezed below an eighth: a short 「是／否」 column stays short.
        let measureFont = Typeface.readingFont(14)
        let natural = (0..<columns).map { c -> CGFloat in
            ([header] + rows).map { row in
                c < row.count ? ceil((row[c] as NSString).size(withAttributes: [.font: measureFont]).width) : 0
            }.max() ?? 0
        }
        let total = max(1, natural.reduce(0, +))
        var shares = natural.map { max(12.5, 100 * $0 / total) }
        let over = shares.reduce(0, +) / 100
        shares = shares.map { $0 / over }
        table.layoutAlgorithm = .fixedLayoutAlgorithm
        table.collapsesBorders = true
        table.hidesEmptyCells = false
        table.setContentWidth(100, type: .percentageValueType)
        var ranges: [NSRange] = []
        for (r, row) in ([header] + rows).enumerated() {
            let rowStart = out.length
            for c in 0..<columns {
                let cell = c < row.count ? row[c] : ""
                let block = NSTextTableBlock(table: table, startingRow: r, rowSpan: 1, startingColumn: c, columnSpan: 1)
                block.setWidth(r == 0 ? 2 : 7, type: .absoluteValueType, for: .padding, edge: .minY)
                block.setWidth(r == 0 ? 6 : 7, type: .absoluteValueType, for: .padding, edge: .maxY)
                block.setWidth(c == columns - 1 ? 0 : 16, type: .absoluteValueType, for: .padding, edge: .maxX)
                if r == 0 { block.setWidth(before, type: .absoluteValueType, for: .margin, edge: .minY) }
                block.verticalAlignment = .topAlignment
                block.setContentWidth(shares[c], type: .percentageValueType)
                let style = NSMutableParagraphStyle()
                style.textBlocks = [block]
                style.lineSpacing = r == 0 ? 2 : 4
                switch c < alignments.count ? alignments[c] : .leading {
                case .leading: style.alignment = .natural
                case .center: style.alignment = .center
                case .trailing: style.alignment = .right
                }
                let s: NSMutableAttributedString
                if r == 0 {
                    s = inline(cell.isEmpty ? " " : cell, size: 12, color: ink2) { _, italic in
                        let f = NSFont.systemFont(ofSize: 12, weight: .semibold)
                        return italic ? NSFontManager.shared.convert(f, toHaveTrait: .italicFontMask) : f
                    }
                } else {
                    s = reading(cell.isEmpty ? " " : cell, size: 14)
                }
                s.append(NSAttributedString(string: "\n", attributes: [.font: s.length > 0 ? s.attribute(.font, at: 0, effectiveRange: nil) as Any : NSFont.systemFont(ofSize: 12),
                                                                       .readingPlain: c == columns - 1 ? "\n" : "\t"]))
                s.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: s.length))
                out.append(s)
            }
            ranges.append(NSRange(location: rowStart, length: out.length - rowStart))
        }
        return ranges
    }

    /// Inline Markdown: `code` in the data face in leather brown, **bold**,
    /// *italic*, ~~struck~~ and links.
    static func inline(_ s: String, size: CGFloat, color: NSColor, face: (_ bold: Bool, _ italic: Bool) -> NSFont) -> NSMutableAttributedString {
        let plainFont = face(false, false)
        guard s.contains(where: { "*_`~<[&\\!".contains($0) }) else {
            return NSMutableAttributedString(string: s, attributes: [.font: plainFont, .foregroundColor: color])
        }
        guard let parsed = try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else {
            return NSMutableAttributedString(string: s, attributes: [.font: plainFont, .foregroundColor: color])
        }
        let out = NSMutableAttributedString()
        let codeFont = NSFont.monospacedSystemFont(ofSize: (size * 0.82).rounded(), weight: .regular)
        for run in parsed.runs {
            let text = String(parsed[run.range].characters)
            let intent = run.inlinePresentationIntent ?? []
            var attrs: [NSAttributedString.Key: Any] = [.foregroundColor: color]
            if intent.contains(.code) {
                attrs[.font] = codeFont
                attrs[.foregroundColor] = brand
            } else {
                attrs[.font] = face(intent.contains(.stronglyEmphasized), intent.contains(.emphasized))
            }
            if intent.contains(.strikethrough) { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let link = run.link { attrs[.link] = link }
            if let image = run.imageURL {
                attrs[.link] = image
                attrs[.foregroundColor] = ink3
            }
            out.append(NSAttributedString(string: text, attributes: attrs))
        }
        return out
    }
}

/// A task's box: an outline, or filled with a check when done. Drawn in the
/// current ink, so it follows light and dark.
private final class TaskBoxCell: NSTextAttachmentCell {
    let done: Bool

    init(done: Bool) {
        self.done = done
        super.init(textCell: "")
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func cellSize() -> NSSize { NSSize(width: 13, height: 13) }
    override func cellBaselineOffset() -> NSPoint { NSPoint(x: 0, y: -1.5) }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {
        let box = cellFrame.insetBy(dx: 0.75, dy: 0.75)
        let path = NSBezierPath(roundedRect: box, xRadius: 3, yRadius: 3)
        if done {
            NSColor(Theme.ink2).setFill()
            path.fill()
            let check = NSBezierPath()
            let flipped = controlView?.isFlipped ?? true
            func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
                NSPoint(x: box.minX + x * box.width, y: flipped ? box.minY + y * box.height : box.maxY - y * box.height)
            }
            check.move(to: p(0.24, 0.52))
            check.line(to: p(0.43, 0.71))
            check.line(to: p(0.77, 0.31))
            check.lineWidth = 1.6
            check.lineCapStyle = .round
            check.lineJoinStyle = .round
            NSColor(Theme.paper).setStroke()
            check.stroke()
        } else {
            path.lineWidth = 1.2
            NSColor(Theme.ink3).setStroke()
            path.stroke()
        }
    }
}
