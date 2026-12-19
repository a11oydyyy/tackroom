import SwiftUI

/// 按壓優先於懸停。減少動態效果時只改明暗，按鈕與文字留在原位。
enum ControlFeedback: String {
    case idle, hover, pressed

    static func resolve(enabled: Bool, hovering: Bool, pressed: Bool) -> Self {
        guard enabled else { return .idle }
        return pressed ? .pressed : hovering ? .hover : .idle
    }

    func depth(reduceMotion: Bool) -> CGFloat {
        self == .pressed && !reduceMotion ? 1 : 0
    }

    var animation: Animation {
        self == .pressed ? .easeOut(duration: 0.07) : .easeOut(duration: 0.16)
    }
}

private enum PreviewFeedback: EnvironmentKey {
    static let defaultValue: ControlFeedback? = nil
}

extension EnvironmentValues {
    var previewFeedback: ControlFeedback? {
        get { self[PreviewFeedback.self] }
        set { self[PreviewFeedback.self] = newValue }
    }
}

struct CapsuleButtonStyle: ButtonStyle {
    var primary = false
    var destructive = false
    var selected = false

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, style: self)
    }

    private struct Face: View {
        let configuration: ButtonStyleConfiguration
        let style: CapsuleButtonStyle
        @Environment(\.isEnabled) private var enabled
        @Environment(\.workingHere) private var working
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.previewFeedback) private var preview
        @Environment(\.colorScheme) private var scheme
        @State private var hovering = false

        private var fill: Color {
            if style.primary { return style.destructive ? Theme.danger : Theme.solid }
            return style.selected ? Theme.brand.opacity(0.12) : Theme.soft
        }

        var body: some View {
            let sample = style.primary ? preview : nil
            let state = ControlFeedback.resolve(enabled: enabled, hovering: sample == .hover || hovering,
                                                pressed: sample == .pressed || configuration.isPressed)
            let down = state == .pressed
            let light = style.primary ? !style.destructive && scheme == .dark : scheme == .light
            let wash = light ? Color.black : Color.white
            let rim = LinearGradient(colors: [.white.opacity(light ? 0.65 : 0.22), .clear, .black.opacity(0.13)],
                                     startPoint: .top, endPoint: .bottom)
            configuration.label
                .background {
                    Capsule().fill(fill)
                        .overlay(Capsule().fill(wash.opacity(down ? 0.13 : state == .hover ? 0.065 : 0)))
                        .overlay(Capsule().strokeBorder(rim, lineWidth: 0.75).opacity(down ? 0 : 1))
                        .overlay(Capsule().strokeBorder(Theme.brand, lineWidth: 1).opacity(style.selected ? 1 : 0))
                        .compositingGroup()
                        .shadow(color: .black.opacity(down || !(enabled || working) ? 0 : 0.14), radius: 0.65, y: 1)
                }
                .opacity(enabled || working ? 1 : (scheme == .dark ? 0.66 : 0.62))
                .offset(y: state.depth(reduceMotion: reduceMotion))
                .contentShape(Capsule())
                .onHover { hovering = $0 }
                .animation(reduceMotion ? nil : Theme.ease, value: style.selected)
                .animation(enabled ? state.animation : nil, value: state)
        }
    }
}
