import SwiftUI
import TackroomKit

/// One agent in an `AgentStrip`: how its icon looks and what its hint says.
struct AgentMark: Identifiable {
    let adapter: HarnessAdapter
    /// Full colour: switched on for this agent itself.
    var isOn = false
    /// Half-lit with a small ring: read through another folder, or only partly on.
    var half = false
    /// Needs a look: an entrance is missing, or something isn't managed yet.
    var warning = false
    /// A click can't change it; it shakes and says why instead.
    var fixed = false
    var accessState: String? = nil
    let hint: String
    var id: String { adapter.id }
}

/// One 28 pt icon per agent on one line, after 「使用的 agent」 for a pack. A
/// skill's strip has no words: lit icons are the agents that can load it, and
/// each icon's hint says how. Agents that are on (or half-lit, or need a
/// look) always show; the off ones fill what room
/// is left in the usual agent order, and the rest fold into a 「+N」 chip that
/// opens the full set in place. An icon clicked while this page is shown
/// keeps its place, so nothing slides away under the pointer.
struct AgentStrip: View {
    /// What the strip is about: a skill's name or a pack's id.
    let subject: String
    let marks: [AgentMark]
    /// 單個技能按讀取結果計數，只留圖示；技能包仍按整包開關計數並寫出標籤。
    var access: SkillAccess? = nil
    /// A change is being previewed or written; the icons wait.
    var busy = false
    /// The right-click menu of an icon, where a click alone can't say everything.
    var menu: ((AgentMark) -> AnyView)?
    /// Switches the agent; returns why not when it can't.
    let tap: (AgentMark) -> String?

    /// Remembered for every skill: someone who opened the full set keeps seeing it.
    @AppStorage("agentRowExpanded") private var expanded = false
    @State private var width = AgentStripMemory.width
    @State private var labelWidth = AgentStripMemory.label
    @State private var trailingWidth = AgentStripMemory.trailing
    @State private var chipWidth = AgentStripMemory.chip
    @State private var kept: Set<String> = []
    @State private var shaking: String?
    @State private var shakeCount: CGFloat = 0
    /// Why the clicked agent can't be switched here, beside the icons for a moment.
    @State private var reason: String?

    /// One icon and the gap before it.
    private static var slot: CGFloat { 30 + 6 }

    /// The room the label takes: a skill's strip has none.
    private var labelRoom: CGFloat { access == nil ? labelWidth : 0 }

    /// Whether every icon fits on the label's line (leaving out the count).
    private var allFit: Bool {
        width == 0 || labelRoom + CGFloat(marks.count) * Self.slot <= width
    }

    /// None is on by its own switch, yet some still read it: 「都未開啟」 would be
    /// wrong, so the half-lit icons and their hints say it alone.
    private var onlyHalf: Bool {
        !marks.contains { $0.isOn && $0.id != SharedSkills.id } && marks.contains(where: \.half)
    }

    /// The icons to draw, in agent order, the ones folded into the chip,
    /// and whether 「已開啟 N 個」 has room. Icons come first: the count is
    /// left out when the line is full, since lit and grey icons say the same.
    private var plan: (shown: [AgentMark], folded: [AgentMark], count: Bool) {
        let iconsWidth = labelRoom + CGFloat(marks.count) * Self.slot
        if allFit || expanded {
            return (marks, [], width == 0 || (expanded && !allFit) || iconsWidth + 6 + trailingWidth <= width)
        }
        let room = max(0, Int((width - labelRoom - (access == nil ? 6 : 0) - chipWidth) / Self.slot))
        let must = Set(marks.filter { $0.isOn || $0.half || $0.warning || kept.contains($0.id) }.map(\.id))
        var extra = Array(marks.filter { !must.contains($0.id) }.prefix(max(0, room - must.count)).map(\.id))
        var folded = marks.filter { !must.contains($0.id) && !extra.contains($0.id) }
        // A chip for a single agent says less than the icon itself: fold two or none.
        if folded.count == 1 {
            guard extra.popLast() != nil else { return (marks, [], false) }
            folded = marks.filter { !must.contains($0.id) && !extra.contains($0.id) }
        }
        return (marks.filter { must.contains($0.id) || extra.contains($0.id) }, folded, false)
    }

    var body: some View {
        let (shown, folded, count) = plan
        FlowRow(spacing: 6) {
            if access == nil {
                Text(L("使用的 agent")).foregroundStyle(Theme.ink3)
                    .font(Typeface.aux).frame(minHeight: 30).padding(.trailing, 4)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { labelWidth = $0; AgentStripMemory.label = $0 }
            }
            ForEach(shown) { mark in
                icon(mark)
                    .transition(Theme.reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.8)))
            }
            if !folded.isEmpty || (expanded && !allFit) {
                chip(folded)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
                        if !folded.isEmpty { chipWidth = $0; AgentStripMemory.chip = $0 }
                    }
            }
            // A reason the click did nothing always shows, on the next line if need be.
            if (access == nil && count && !onlyHalf) || reason != nil {
                trailing
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
                        if reason == nil { trailingWidth = $0; AgentStripMemory.trailing = $0 }
                    }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0; AgentStripMemory.width = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(access?.headline ?? L("使用的 agent"))
        .whenChanged(of: subject) { kept = []; shaking = nil; reason = nil }
    }

    @ViewBuilder
    private func icon(_ mark: AgentMark) -> some View {
        let button = AgentSwitchIcon(mark: mark, shake: shaking == mark.id ? shakeCount : 0, busy: busy) { click(mark) }
        if let menu { button.contextMenu { menu(mark) } } else { button }
    }

    private func click(_ mark: AgentMark) {
        kept.insert(mark.id)
        guard let why = tap(mark) else { return }
        shaking = mark.id
        reason = why
        // Reduce Motion: the reason beside the icons says it without the shake.
        if !Theme.reduceMotion { withAnimation(.easeInOut(duration: 0.3)) { shakeCount += 1 } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
            if shaking == mark.id, reason == why { shaking = nil; reason = nil }
        }
    }

    /// 「已開啟 N 個」, or for a moment why the clicked agent can't be switched.
    private var trailing: some View {
        // The shared folder is a place, not an agent.
        let on = marks.filter { $0.isOn && $0.id != SharedSkills.id }.count
        return Group {
            if let reason {
                Text(reason).foregroundStyle(Theme.amber)
            } else {
                Group {
                    if on == 0 { Text(L("都未開啟")) } else { Odometer.inline(L("已開啟 \(on) 個"), on) }
                }
                .foregroundStyle(Theme.ink2)
            }
        }
        .font(Typeface.aux).monospacedDigit()
        .frame(height: 30).padding(.leading, 6)
        .animation(Theme.hoverFade, value: reason)
        .animation(Theme.ease, value: on)
    }

    /// The folded agents Tackroom only shows, as a second line of the chip's hint.
    private func readOnlyLine(_ folded: [AgentMark]) -> String {
        let n = folded.filter { $0.adapter.writeDir == nil }.count
        return n == 0 ? "" : "\n" + L("其中 \(n) 個 agent 目前僅能檢視")
    }

    /// 「+N」 with the folded agents' faces, small and grey; 「收起」 once opened.
    private func chip(_ folded: [AgentMark]) -> some View {
        Button {
            withAnimation(Theme.reduceMotion ? nil : Theme.settle) { expanded.toggle() }
        } label: {
            HStack(spacing: 6) {
                if folded.isEmpty {
                    Image(systemName: "chevron.left").font(.system(size: 9.5, weight: .semibold))
                    Text(L("收起"))
                } else {
                    HStack(spacing: -6) {
                        ForEach(folded.prefix(3)) { mark in
                            AgentLogo(adapter: mark.adapter, size: 16, hinted: false)
                                .saturation(0).opacity(0.5)
                                .padding(1.5)
                                .background(RoundedRectangle(cornerRadius: 5.5, style: .continuous).fill(Theme.soft))
                        }
                    }
                    Text("+\(folded.count)").monospacedDigit()
                }
            }
            .font(Typeface.aux)
            .foregroundStyle(Theme.ink2)
            .padding(.horizontal, 9)
            .frame(height: 26)
            .background(Capsule().fill(Theme.soft))
            .frame(height: 30)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .controlHint(folded.isEmpty ? L("只顯示開啟中的 agent")
                     : L("其他未開啟的 agent：\(folded.map(\.adapter.name).joined(separator: L("、")))")
                        + readOnlyLine(folded), wash: false)
        .accessibilityLabel(folded.isEmpty ? L("收起") : L("另外 \(folded.count) 個 agent"))
    }
}

/// The agent strip's widths from the last page shown, so a new one lays out
/// right on its first frame.
@MainActor enum AgentStripMemory {
    static var width: CGFloat = 0
    static var label: CGFloat = 96
    static var trailing: CGFloat = 70
    static var chip: CGFloat = 80
}

/// One agent in the strip: its icon, lit or grey. Under the pointer it rises
/// a little on a soft wash, and a grey one takes some of its colour back, a
/// preview of switching it on; one Tackroom can't switch gets the wash only.
/// It gives one small pop when clicked.
private struct AgentSwitchIcon: View {
    let mark: AgentMark
    var shake: CGFloat = 0
    var busy = false
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    /// Screen check in a stand-in home only: `-mockStripHover <agent id>` draws that icon under the pointer.
    private static let demoHover: String? = ProcessInfo.processInfo.environment["TACKROOM_HOME"]?.isEmpty == false
        ? UserDefaults.standard.string(forKey: "mockStripHover") : nil

    var body: some View {
        // Only a switch that a click would change answers the pointer with more than the wash.
        let live = hovering && enabled && !mark.fixed && !busy
        let isOn = mark.isOn, half = mark.half
        Button(action: action) {
            AgentLogo(adapter: mark.adapter, size: 28, hinted: false)
                .saturation(isOn || half ? 1 : live ? 0.6 : 0)
                .opacity(isOn ? 1 : half ? 0.72 : live ? 0.7 : 0.38)
                .shadow(color: .black.opacity(live && isOn ? 0.12 : 0), radius: 3, y: 2)
                .overlay(alignment: .bottomTrailing) {
                    if half && mark.accessState != nil && !mark.warning {
                        Circle().fill(Theme.pane).frame(width: 15, height: 15)
                            .overlay(Image(systemName: "link").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.ink2))
                            .offset(x: 4, y: 3)
                    } else if half || mark.warning {
                        Circle().fill(Theme.pane).frame(width: 10, height: 10)
                            .overlay(Circle().strokeBorder(mark.warning ? Theme.amber : Theme.ink3, lineWidth: 1.5))
                            .offset(x: 3, y: 3)
                    } else if mark.adapter.writeDir == nil {
                        // Tackroom only shows this agent's skills.
                        Circle().fill(Theme.pane).frame(width: 12, height: 12)
                            .overlay(Image(systemName: "lock.fill").font(.system(size: 6.5, weight: .semibold)).foregroundStyle(Theme.ink3))
                            .offset(x: 3, y: 3)
                    }
                }
                .modifier(Shake(amount: shake))
                .frame(width: 30, height: 30)
                .background {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Theme.hover)
                        .frame(width: 36, height: 36)
                        .opacity(live ? 1 : 0)
                }
                .contentShape(Rectangle())
                .animation(Theme.ease, value: isOn)
        }
        .buttonStyle(AgentPressStyle(active: enabled && !mark.fixed && !busy, hovering: hovering, reduceMotion: reduceMotion))
        .onHover { h in withAnimation(Theme.hoverFade) { hovering = h } }
        .onAppear { if Self.demoHover == mark.id { hovering = true } }
        .disabled(busy)
        .hint(mark.hint, wash: false)
        .accessibilityLabel(mark.adapter.name)
        .accessibilityValue(mark.accessState ?? (mark.fixed ? (isOn ? L("開啟，唯讀") : L("關閉，唯讀")) : (isOn ? L("開啟") : L("關閉"))))
        .accessibilityHint(mark.hint)
        .agentToggleTrait()
    }
}

private extension View {
    @ViewBuilder func agentToggleTrait() -> some View {
        if #available(macOS 14, *) { accessibilityAddTraits(.isToggle) } else { self }
    }
}

private struct Shake: GeometryEffect {
    var amount: CGFloat
    var animatableData: CGFloat {
        get { amount }
        set { amount = newValue }
    }
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 3 * sin(amount * .pi * 4), y: 0))
    }
}

private struct AgentPressStyle: ButtonStyle {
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
