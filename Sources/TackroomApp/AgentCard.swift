import SwiftUI
import AppKit
import CoreImage
import TackroomKit

// A skill's agents on its detail page: the ones that read it sit as a small
// stack at the right end of the particulars line; a click drops a paper card
// with every agent's switch over the page. Nothing below moves when it opens.
// Each change still goes through the usual preview and confirmation.

/// The agents that read the skill, as a small stack. At most four faces; more
/// show three and 「+N」. None reads it: an empty dashed slot. Under the pointer
/// the faces part a little; a click opens or closes the card.
struct AgentStack: View {
    let marks: [AgentMark]
    @Binding var open: Bool
    @State private var hovering = false

    /// Screen check in a stand-in home only: `-mockStackHover YES` draws the stack under the pointer.
    private static let demoHover = Paths.standInHome() != nil && UserDefaults.standard.bool(forKey: "mockStackHover")

    var body: some View {
        let shown = marks.count > 4 ? Array(marks.prefix(3)) : marks
        let more = marks.count - shown.count
        let spread = (hovering || open) && !Theme.reduceMotion
        Button {
            withAnimation(Theme.reduceMotion ? .easeOut(duration: 0.15) : .tackroomSpring(duration: 0.26, bounce: 0.18)) { open.toggle() }
        } label: {
            HStack(spacing: 5) {
                if marks.isEmpty {
                    RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                        .strokeBorder(Theme.ink3.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                        .frame(width: 18, height: 18)
                        .overlay(Image(systemName: "plus").font(.system(size: 8, weight: .semibold)).foregroundStyle(Theme.ink3))
                } else {
                    HStack(spacing: spread ? 3 : -4) {
                        ForEach(Array(shown.enumerated()), id: \.element.id) { i, mark in
                            face(mark).zIndex(Double(shown.count - i)).popsInPlace()
                        }
                    }
                    if more > 0 {
                        Text("+\(more)").font(.system(size: 11, weight: .semibold).monospacedDigit()).foregroundStyle(Theme.ink2)
                    }
                }
                Image(systemName: "chevron.down").font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(open ? Theme.ink2 : Theme.ink3)
                    .rotationEffect(.degrees(open ? 180 : 0))
            }
            .padding(.leading, 4).padding(.trailing, 6).frame(height: 26)
            .background(Capsule().fill(open ? Theme.soft : Theme.hover).opacity(open || hovering ? 1 : 0))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { h in withAnimation(Theme.hoverFade) { hovering = h } }
        .onAppear { if Self.demoHover { hovering = true } }
        .controlHint(open ? nil : marks.isEmpty ? L("沒有 agent 讀取這個 skill")
                     : L("讀取中：\(marks.map(\.adapter.name).joined(separator: L("、")))"), wash: false)
        .animation(Theme.reduceMotion ? nil : .tackroomSpring(duration: 0.3, bounce: 0.2), value: spread)
        .accessibilityLabel(L("agent 開關"))
        .accessibilityValue(marks.isEmpty ? L("沒有 agent 讀取這個 skill")
                            : L("讀取中：\(marks.map(\.adapter.name).joined(separator: L("、")))"))
        .accessibilityHint(open ? L("收起") : L("顯示全部 agent"))
    }

    private func face(_ mark: AgentMark) -> some View {
        AgentLogo(adapter: mark.adapter, size: 18, hinted: false)
            .opacity(mark.half ? 0.78 : 1)
            .padding(1.5)
            .background(RoundedRectangle(cornerRadius: 6.5, style: .continuous).fill(Theme.pane))
            .overlay(alignment: .topTrailing) {
                if mark.warning {
                    Circle().fill(Theme.amber).frame(width: 6, height: 6)
                        .overlay(Circle().stroke(Theme.pane, lineWidth: 1.2))
                        .offset(x: 1, y: -1)
                }
            }
    }
}

/// The card the stack drops: paper with a notch pointing at the stack, every
/// agent in the usual order, five to a line. A badge at an icon's corner says
/// how it reads the skill: a tick when on, a link when through another
/// folder, 「!」 when it needs a look, a lock when Tackroom only shows it.
/// A click outside, or Esc, puts it away.
struct AgentCard: View {
    let subject: String
    let marks: [AgentMark]
    var busy = false
    /// Where the stack is, in window coordinates: a click there is the stack's own.
    let anchor: CGRect
    let close: () -> Void
    /// Switches the agent; returns why not when it can't.
    let tap: (AgentMark) -> String?

    @State private var frame: CGRect = .zero
    @State private var kept = OutsideClicks()
    @State private var shaking: String?
    @State private var shakeCount: CGFloat = 0
    /// Why the clicked agent can't be switched here, at the card's foot for a moment.
    @State private var reason: String?
    @State private var reasonID = 0

    static let perLine = 5

    var body: some View {
        let rows = stride(from: 0, to: marks.count, by: Self.perLine).map { Array(marks[$0..<min($0 + Self.perLine, marks.count)]) }
        let shape = NotchedCard(notchX: 24, radius: 12)
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 4) {
                    ForEach(row) { mark in
                        AgentCardIcon(mark: mark, busy: busy, shake: shaking == mark.id ? shakeCount : 0) { click(mark) }
                    }
                }
            }
            if let reason {
                Text(reason)
                    .font(Typeface.aux).foregroundStyle(Theme.amber)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: CGFloat(min(marks.count, Self.perLine)) * 42 - 4, alignment: .leading)
                    .padding(.horizontal, 4).padding(.top, 4)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 8).padding(.top, 14).padding(.bottom, 8)
        .background(shape.fill(Theme.paper))
        .overlay(PaperGrain().opacity(0.5).clipShape(shape).allowsHitTesting(false))
        .overlay(shape.stroke(Theme.dynamicA(0x3A3226, 0.16, 0x000000, 0.55), lineWidth: 0.6))
        .compositingGroup()
        .shadow(color: .black.opacity(0.10), radius: 14, y: 8)
        .shadow(color: .black.opacity(0.05), radius: 1.5, y: 1)
        .fixedSize()
        .animation(Theme.hoverFade, value: reason)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { kept.card = $0 }
        .background(CardWindow(clicks: kept))
        .onAppear {
            kept.anchor = anchor
            kept.start(close: close)
        }
        .whenChanged(of: anchor) { kept.anchor = anchor }
        .task(id: reasonID) {
            guard reason != nil else { return }
            do { try await Task.sleep(for: .seconds(1.6)) } catch { return }
            shaking = nil
            reason = nil
        }
        .onDisappear { kept.stop() }
        .whenChanged(of: subject) { close() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("全部 agent"))
    }

    private func click(_ mark: AgentMark) {
        guard let why = tap(mark) else { return }
        shaking = mark.id
        reason = why
        // Reduce Motion: the reason at the foot says it without the shake.
        if !Theme.reduceMotion { withAnimation(.easeInOut(duration: 0.3)) { shakeCount += 1 } }
        reasonID &+= 1
    }
}

private struct CardWindow: NSViewRepresentable {
    let clicks: OutsideClicks
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        clicks.anchorView = view
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {}
}

/// Closes the card on a click outside it and the stack, or on Esc. The
/// frames are in SwiftUI's window coordinates (origin at the top left).
@MainActor final class OutsideClicks {
    var card: CGRect = .zero
    var anchor: CGRect = .zero
    weak var anchorView: NSView?
    private var monitor: Any?

    isolated deinit { stop() }

    func start(close: @escaping () -> Void) {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            guard let self, let window = self.anchorView?.window, event.window === window else { return event }
            if event.type == .keyDown {
                guard event.keyCode == 53 else { return event }
                close()
                return nil
            }
            guard let content = event.window?.contentView else { return event }
            var point = content.convert(event.locationInWindow, from: nil)
            if !content.isFlipped { point.y = content.bounds.height - point.y }
            if !self.card.contains(point) && !self.anchor.contains(point) { close() }
            return event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

/// One agent on the card: its icon, lit or grey, with a badge at the corner.
/// Under the pointer it sits on a soft wash, and a grey one takes some of its
/// colour back, a preview of switching it on.
private struct AgentCardIcon: View {
    let mark: AgentMark
    var busy = false
    var shake: CGFloat = 0
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    var body: some View {
        let live = hovering && !mark.fixed && !busy
        // Grey reads lighter on the dark card: fainter there.
        let off: Double = scheme == .dark ? 0.24 : 0.32
        let lit = mark.isOn || mark.half
        Button(action: action) {
            Group {
                if lit || live {
                    AgentLogo(adapter: mark.adapter, size: 26, hinted: false).saturation(lit ? 1 : 0.6)
                } else {
                    GreyAgentLogo(adapter: mark.adapter, size: 26)
                }
            }
                .opacity(mark.isOn ? 1 : mark.half ? 0.78 : live ? 0.7 : off)
                // A confirmed switch turns the badge in place: the old one shrinks into a blur, the new one grows out.
                .overlay(alignment: .bottomTrailing) { Swaps(on: badgeKind) { badge }.offset(x: 4, y: 4) }
                .modifier(CardShake(amount: shake))
                .frame(width: 38, height: 38)
                .background {
                    RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.hover).opacity(hovering ? 1 : 0)
                }
                .contentShape(Rectangle())
                .animation(Theme.ease, value: mark.isOn)
        }
        .buttonStyle(CardPressStyle(active: !mark.fixed && !busy, hovering: hovering, reduceMotion: reduceMotion))
        .onHover { h in withAnimation(Theme.hoverFade) { hovering = h } }
        .disabled(busy)
        .hint(mark.hint, wash: false)
        .accessibilityLabel(mark.adapter.name)
        .accessibilityValue(mark.accessState ?? (mark.fixed ? (mark.isOn ? L("開啟，唯讀") : L("關閉，唯讀")) : (mark.isOn ? L("開啟") : L("關閉"))))
        .accessibilityHint(mark.hint)
        .cardToggleTrait()
    }

    private var badgeKind: Int {
        mark.warning ? 1 : mark.isOn ? 2 : mark.half ? 3 : mark.adapter.writeDir == nil ? 4 : 0
    }

    @ViewBuilder private var badge: some View {
        if mark.warning {
            seal(fill: Theme.amber, symbol: "exclamationmark", ink: .white)
        } else if mark.isOn {
            seal(fill: Theme.ink, symbol: "checkmark", ink: Theme.paper)
        } else if mark.half {
            seal(fill: Theme.paper, symbol: "link", ink: Theme.ink2, ring: true)
        } else if mark.adapter.writeDir == nil {
            // Tackroom only shows this agent's skills.
            seal(fill: Theme.paper, symbol: "lock.fill", ink: Theme.ink3, ring: true)
        }
    }

    private func seal(fill: Color, symbol: String, ink: Color, ring: Bool = false) -> some View {
        Circle().fill(fill).frame(width: 13, height: 13)
            .overlay(Image(systemName: symbol).font(.system(size: 6.5, weight: .semibold)).foregroundStyle(ink))
            .overlay { if ring { Circle().strokeBorder(Theme.ink3.opacity(0.55), lineWidth: 0.7) } }
            .overlay(Circle().stroke(Theme.paper, lineWidth: 1.5))
    }
}

/// A rounded card with a small notch on its top edge, `notchX` from the right.
struct NotchedCard: Shape {
    var notchX: CGFloat
    var radius: CGFloat

    func path(in rect: CGRect) -> Path {
        let r = radius
        let top = rect.minY + 6
        let cx = rect.maxX - notchX
        var p = Path()
        p.move(to: CGPoint(x: rect.minX + r, y: top))
        p.addLine(to: CGPoint(x: cx - 7, y: top))
        p.addQuadCurve(to: CGPoint(x: cx, y: rect.minY), control: CGPoint(x: cx - 3, y: top))
        p.addQuadCurve(to: CGPoint(x: cx + 7, y: top), control: CGPoint(x: cx + 3, y: top))
        p.addLine(to: CGPoint(x: rect.maxX - r, y: top))
        p.addArc(center: CGPoint(x: rect.maxX - r, y: top + r), radius: r, startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: false)
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
        p.addArc(center: CGPoint(x: rect.maxX - r, y: rect.maxY - r), radius: r, startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false)
        p.addLine(to: CGPoint(x: rect.minX + r, y: rect.maxY))
        p.addArc(center: CGPoint(x: rect.minX + r, y: rect.maxY - r), radius: r, startAngle: .degrees(90), endAngle: .degrees(180), clockwise: false)
        p.addLine(to: CGPoint(x: rect.minX, y: top + r))
        p.addArc(center: CGPoint(x: rect.minX + r, y: top + r), radius: r, startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
        p.closeSubpath()
        return p
    }
}

private struct CardShake: GeometryEffect {
    var amount: CGFloat
    var animatableData: CGFloat {
        get { amount }
        set { amount = newValue }
    }
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 3 * sin(amount * .pi * 4), y: 0))
    }
}

private struct CardPressStyle: ButtonStyle {
    let active: Bool
    let hovering: Bool
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        let state = ControlFeedback.resolve(enabled: active, hovering: hovering, pressed: configuration.isPressed)
        let lift = state == .hover && !reduceMotion
        configuration.label
            .scaleEffect(lift ? 1.035 : 1 - 0.035 * state.depth(reduceMotion: reduceMotion))
            .offset(y: lift ? -0.75 : state.depth(reduceMotion: reduceMotion))
            .opacity(state == .pressed ? 0.8 : 1)
            .contentShape(Rectangle())
            .animation(active ? state.animation : nil, value: state)
    }
}

/// An agent's icon drawn from a grey copy of its image, cached per agent: the
/// card has many grey icons, and a colour filter per icon also left them in
/// colour in window snapshots.
private struct GreyAgentLogo: View {
    let adapter: HarnessAdapter
    let size: CGFloat

    var body: some View {
        if let image = GreyIcons.image(for: adapter) {
            Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                .frame(width: size, height: size)
                .accessibilityLabel(adapter.name)
        } else {
            AgentLogo(adapter: adapter, size: size, hinted: false).saturation(0)
        }
    }
}

@MainActor private enum GreyIcons {
    private static var cache: [String: NSImage?] = [:]

    static func image(for adapter: HarnessAdapter) -> NSImage? {
        if let hit = cache[adapter.id] { return hit }
        var grey: NSImage?
        if adapter.id != SharedSkills.id, let source = AgentIcons.icon(for: adapter),
           let cg = source.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            let ci = CIImage(cgImage: cg).applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0])
            if let out = CIContext().createCGImage(ci, from: ci.extent) {
                grey = NSImage(cgImage: out, size: source.size)
            }
        }
        cache[adapter.id] = grey
        return grey
    }
}

private extension View {
    @ViewBuilder func cardToggleTrait() -> some View {
        if #available(macOS 14, *) { accessibilityAddTraits(.isToggle) } else { self }
    }
}
