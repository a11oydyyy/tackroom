import AppKit
import SwiftUI

extension View {
    func noteHint(_ text: String, date: Date, id: String) -> some View {
        modifier(HintModifier(text: text, edge: .bottom, id: id, focused: false,
                              suppressed: false, wash: false, noteDate: date))
    }

    @ViewBuilder
    /// `wash: false` for areas that are not buttons (a column edge), so hovering
    /// them doesn't paint a gray band.
    func hint(_ text: String?, edge: VerticalEdge = .bottom, id: String? = nil,
              focused: Bool = false, suppressed: Bool = false, wash: Bool = true) -> some View {
        if let text, !text.isEmpty {
            modifier(HintModifier(text: text, edge: edge, id: id, focused: focused, suppressed: suppressed, wash: wash))
        } else {
            self
        }
    }

    /// `wash: false` for a control that already shows its own hover shape (a capsule
    /// or circle), so the hint's rounded-rectangle wash doesn't draw a second box.
    func controlHint(_ text: String?, edge: VerticalEdge = .bottom, id: String? = nil,
                     suppressed: Bool = false, wash: Bool = true) -> some View {
        modifier(ControlHint(text: text, edge: edge, id: id, suppressed: suppressed, wash: wash))
    }
}

extension View {
    /// A hint that is there only while `text` is set, shown once the pointer is
    /// (or comes) over the view. Nothing follows the pointer until then, and
    /// the view itself is never rebuilt as the text comes and goes.
    func momentHint(_ text: String?, edge: VerticalEdge = .bottom) -> some View {
        background {
            if let text { HintAnchor(text: text, edge: edge, id: nil, focused: false, suppressed: false, noteDate: nil) }
        }
    }
}

/// The hover wash, and the hint's anchor only while the pointer is over the
/// view (or it has keyboard focus): an AppKit view behind every hinted icon
/// made each frame walk hundreds of them, so they come and go with the pointer.
private struct HintModifier: ViewModifier {
    let text: String
    let edge: VerticalEdge
    let id: String?
    let focused: Bool
    let suppressed: Bool
    let wash: Bool
    var noteDate: Date? = nil
    @State private var hovering = false

    func body(content: Content) -> some View {
        // Suppressed, it adds nothing that follows the pointer.
        if suppressed && !focused {
            content.accessibilityHint(Text(verbatim: text))
        } else {
            hinted(content)
        }
    }

    private func hinted(_ content: Content) -> some View {
        content
            .overlay {
                if wash {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(hovering ? Theme.hover : .clear).allowsHitTesting(false)
                }
            }
            .background {
                if hovering || focused || HoverHints.keepsAnchors && id != nil {
                    HintAnchor(text: text, edge: edge, id: id, focused: focused, suppressed: suppressed, noteDate: noteDate)
                }
            }
            .onHover { h in withAnimation(Theme.hoverFade) { hovering = h } }
            .accessibilityHint(Text(verbatim: text))
    }
}

private struct ControlHint: ViewModifier {
    let text: String?
    let edge: VerticalEdge
    let id: String?
    let suppressed: Bool
    let wash: Bool
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content.focused($focused).hint(text, edge: edge, id: id, focused: focused, suppressed: suppressed, wash: wash)
    }
}

private struct HintAnchor: NSViewRepresentable {
    let text: String
    let edge: VerticalEdge
    let id: String?
    let focused: Bool
    let suppressed: Bool
    let noteDate: Date?

    func makeNSView(context: Context) -> HintAnchorView {
        let view = HintAnchorView()
        view.clipsToBounds = true
        return view
    }

    func updateNSView(_ view: HintAnchorView, context: Context) {
        guard view.text != text || view.edge != edge || view.hintID != id || view.noteDate != noteDate
            || view.isFocused != focused || view.isSuppressed != suppressed else { return }
        HoverHints.shared.leave(view)
        view.text = text
        view.noteDate = noteDate
        view.edge = edge
        view.hintID = id
        view.isFocused = focused
        view.isSuppressed = suppressed
        HoverHints.shared.register(view)
        HoverHints.shared.focus(view)
    }

    static func dismantleNSView(_ view: HintAnchorView, coordinator: ()) {
        HoverHints.shared.leave(view)
    }
}

final class HintAnchorView: NSView {
    var text = ""
    var noteDate: Date?
    var edge: VerticalEdge = .bottom
    var hintID: String?
    var isFocused = false
    var isSuppressed = false
    private var tracking: NSTrackingArea?
    var hoverRect: NSRect { bounds.intersection(visibleRect) }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { HoverHints.shared.hover(self, at: event.locationInWindow) }
    override func mouseMoved(with event: NSEvent) { HoverHints.shared.hover(self, at: event.locationInWindow) }
    override func mouseExited(with event: NSEvent) { HoverHints.shared.unhover(self) }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow !== window { HoverHints.shared.leave(self) }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        HoverHints.shared.focus(self)
        // Added because the pointer just came over it: no entering event will
        // follow, so start the wait here once SwiftUI has placed it.
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            let point = window.mouseLocationOutsideOfEventStream
            if self.hoverRect.contains(self.convert(point, from: nil)) { HoverHints.shared.hover(self, at: point) }
        }
    }
}

extension HintAnchorView {
    /// Laid over part of an AppKit view (a link in a text) and shown as if the
    /// pointer had just come over it: the same wait and the same panel as `.hint`.
    func cover(_ rect: NSRect, text: String) {
        if text != self.text || frame != rect {
            HoverHints.shared.leave(self)
            self.text = text
            frame = rect
        }
        guard let window else { return }
        HoverHints.shared.hover(self, at: window.mouseLocationOutsideOfEventStream)
    }

    func uncover() {
        HoverHints.shared.leave(self)
        frame = .zero
    }
}

@MainActor
final class HoverHints {
    static let shared = HoverHints()
    /// Screen checks (`-showHint <id>`) draw a hint without a pointer, so its anchor stays.
    static let keepsAnchors = ProcessInfo.processInfo.environment["TACKROOM_HOME"]?.isEmpty == false
        && UserDefaults.standard.string(forKey: "showHint") != nil
    private weak var anchor: HintAnchorView?
    private var pending: Task<Void, Never>?
    private var start = NSPoint.zero
    private var panel: HintPanel?
    private let snapshotAnchors = NSHashTable<HintAnchorView>.weakObjects()
    private var monitor: Any?

    private init() {}

    fileprivate func register(_ anchor: HintAnchorView) {
        if anchor.hintID != nil { snapshotAnchors.add(anchor) }
    }

    fileprivate func hover(_ view: HintAnchorView, at point: NSPoint) {
        guard anchor?.isFocused != true, !view.isSuppressed else { return }
        guard view.hoverRect.contains(view.convert(point, from: nil)) else { unhover(view); return }
        guard let window = view.window, window.isKeyWindow, NSEvent.pressedMouseButtons == 0 else { return }
        if anchor === view {
            if panel != nil || hypot(point.x - start.x, point.y - start.y) < 3 { return }
            pending?.cancel()
        } else {
            hide()
            anchor = view
            watchDismissal(in: window)
        }
        start = point
        pending = Task { [weak self, weak view] in
            do { try await Task.sleep(for: .seconds(0.45)) } catch { return }
            guard let self, let view, self.anchor === view, !Task.isCancelled else { return }
            guard let window = view.window, window.isKeyWindow, NSEvent.pressedMouseButtons == 0,
                  view.hoverRect.contains(view.convert(window.mouseLocationOutsideOfEventStream, from: nil)),
                  let screen = Self.screen(for: view, in: window) else {
                self.hide()
                return
            }
            self.pending = nil
            self.show(view, in: window, visibleFrame: screen.visibleFrame)
        }
    }

    fileprivate func focus(_ view: HintAnchorView) {
        guard view.isFocused, !view.isSuppressed, let window = view.window, anchor !== view else { return }
        hide()
        anchor = view
        watchDismissal(in: window)
        // Let SwiftUI lay out the anchor before positioning the panel.
        DispatchQueue.main.async { [weak self] in self?.refreshFocusedHint() }
    }

    fileprivate func unhover(_ view: HintAnchorView) {
        if !view.isFocused { leave(view) }
    }

    fileprivate func leave(_ view: HintAnchorView) {
        if anchor === view { hide() }
    }

    private func watchDismissal(in window: NSWindow) {
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown,
                                                             .scrollWheel]) { [weak self] event in
            if self?.anchor?.isFocused == true {
                if event.type == .scrollWheel {
                    DispatchQueue.main.async { [weak self] in self?.refreshFocusedHint() }
                }
            } else {
                self?.hide()
            }
            return event
        }
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                     NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(windowChanged(_:)), name: name, object: window)
        }
    }

    @objc private func windowChanged(_ notification: Notification) {
        if anchor?.isFocused == true { refreshFocusedHint() } else { hide() }
    }

    private func refreshFocusedHint() {
        guard let view = anchor, view.isFocused else { return }
        guard let window = view.window, window.isKeyWindow, !view.hoverRect.isEmpty,
              let screen = Self.screen(for: view, in: window) else {
            closePanel()
            return
        }
        if let panel {
            let rect = window.convertToScreen(view.convert(view.hoverRect, to: nil))
            panel.setFrame(Self.frame(size: panel.frame.size, below: view.edge == .bottom, anchor: rect, visible: screen.visibleFrame),
                           display: true)
        } else {
            show(view, in: window, visibleFrame: screen.visibleFrame)
        }
    }

    private func hide() {
        pending?.cancel()
        pending = nil
        anchor = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        NotificationCenter.default.removeObserver(self)
        closePanel()
    }

    private func closePanel() {
        if let panel {
            panel.parent?.removeChildWindow(panel)
            panel.close()
        }
        panel = nil
    }

    private func show(_ view: HintAnchorView, in window: NSWindow, visibleFrame: NSRect) {
        let panel = makePanel(for: view, in: window, visibleFrame: visibleFrame)
        self.panel = panel
        let target = panel.frame
        panel.alphaValue = 0
        if !Theme.reduceMotion {
            let shift: CGFloat = target.midY < window.convertToScreen(view.convert(view.bounds, to: nil)).midY ? 3 : -3
            panel.setFrameOrigin(NSPoint(x: target.minX, y: target.minY + shift))
        }
        window.addChildWindow(panel, ordered: .above)
        panel.orderFront(nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            panel.animator().alphaValue = 1
            if !Theme.reduceMotion { panel.animator().setFrame(target, display: true) }
        }
    }

    private static func screen(for view: HintAnchorView, in window: NSWindow) -> NSScreen? {
        let anchor = window.convertToScreen(view.convert(view.hoverRect, to: nil))
        let centre = NSPoint(x: anchor.midX, y: anchor.midY)
        return NSScreen.screens.first { $0.frame.contains(centre) } ?? window.screen
    }

    private func makePanel(for view: HintAnchorView, in window: NSWindow, visibleFrame: NSRect) -> HintPanel {
        let panel = HintPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                              backing: .buffered, defer: true)
        panel.appearance = window.effectiveAppearance
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.hasShadow = false  // Drawn in the content so snapshots include it, too.
        let content = NSHostingView(rootView: HintBubble(text: view.text, availableSize: visibleFrame.size,
                                                        noteDate: view.noteDate))
        panel.contentView = content
        let size = content.fittingSize
        let anchor = window.convertToScreen(view.convert(view.hoverRect, to: nil))
        panel.setFrame(Self.frame(size: size, below: view.edge == .bottom, anchor: anchor, visible: visibleFrame),
                       display: false)
        content.layoutSubtreeIfNeeded()
        return panel
    }

    private static func frame(size: NSSize, below: Bool, anchor: NSRect, visible: NSRect) -> NSRect {
        // The panel includes the shadow's transparent margin. The gap is measured from the bubble.
        let gap: CGFloat = 6 - HintBubble.shadowInset
        let bottom = anchor.minY - gap - size.height
        let top = anchor.maxY + gap
        let fitsBelow = bottom >= visible.minY
        let fitsAbove = top + size.height <= visible.maxY
        let y = below ? (fitsBelow || !fitsAbove ? bottom : top) : (fitsAbove || !fitsBelow ? top : bottom)
        return NSRect(x: min(max(anchor.midX - size.width / 2, visible.minX), visible.maxX - size.width),
                      y: min(max(y, visible.minY), visible.maxY - size.height),
                      width: size.width, height: size.height)
    }

    /// Render the same panel at its final position, using the capture as its visible frame.
    /// This keeps it in the image even when the real window is offscreen.
    func compositeSnapshot(id: String, in window: NSWindow, view: NSView, onto bitmap: NSBitmapImageRep) -> Bool {
        guard let anchor = snapshotAnchors.allObjects.first(where: {
            $0.hintID == id && $0.window === window && !$0.hoverRect.isEmpty
        }) else { return false }
        let capture = window.convertToScreen(view.convert(view.bounds, to: nil))
        let panel = makePanel(for: anchor, in: window, visibleFrame: capture)
        defer { panel.close() }
        guard let content = panel.contentView,
              let overlay = content.bitmapImageRepForCachingDisplay(in: content.bounds),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return false }
        content.cacheDisplay(in: content.bounds, to: overlay)
        guard let image = overlay.cgImage else { return false }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        // The context already maps the bitmap's point size to its pixels; only
        // scale what is left over (a capture whose point size differs).
        context.cgContext.scaleBy(x: bitmap.size.width / capture.width, y: bitmap.size.height / capture.height)
        let destination = panel.frame.offsetBy(dx: -capture.minX, dy: -capture.minY)
        NSImage(cgImage: image, size: destination.size).draw(in: destination)
        NSGraphicsContext.restoreGraphicsState()
        return true
    }
}

private final class HintPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private struct HintBubble: View {
    let text: String
    let availableSize: NSSize
    let noteDate: Date?
    static let shadowInset: CGFloat = 10

    @ViewBuilder
    var body: some View {
        if let noteDate {
            HStack(alignment: .top, spacing: 10) {
                Capsule().fill(Theme.brand.opacity(0.5)).frame(width: 1.5)
                NoteInscription(text: text, date: noteDate, preview: true)
            }
            .frame(maxWidth: min(256, max(1, availableSize.width - 48)), alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(14)
            .background {
                let paper = RoundedRectangle(cornerRadius: 4, style: .continuous)
                paper.fill(Theme.paper)
                    .overlay(paper.strokeBorder(Theme.increaseContrast ? Theme.line : Theme.hair, lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.16), radius: 5, y: 3)
            }
            .padding(Self.shadowInset)
        } else {
            standard
        }
    }

    private var standard: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let font = NSFont.systemFont(ofSize: 12)
        let longestLine = text.components(separatedBy: .newlines)
            .map { ($0 as NSString).size(withAttributes: [.font: font]).width }
            .max() ?? 0
        let textWidth = max(1, min(ceil(longestLine), 256, availableSize.width - 44))
        return Text(verbatim: text)
            .font(.system(size: 12))
            .foregroundStyle(Theme.ink)
            .lineSpacing(3)
            .frame(width: textWidth, alignment: .leading)
            .frame(maxHeight: max(0, availableSize.height - 40), alignment: .top)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(shape.fill(Theme.card).shadow(color: .black.opacity(0.19), radius: 5, y: 2))
            .overlay(shape.strokeBorder(Theme.increaseContrast ? Theme.line : Theme.hair,
                                        lineWidth: Theme.increaseContrast ? 1 : 0.5))
            .padding(Self.shadowInset)
    }
}
