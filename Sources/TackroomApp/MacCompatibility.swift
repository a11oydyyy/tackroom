import SwiftUI

extension EnvironmentValues {
    var tackroomSettings: @MainActor () -> Void {
        if #available(macOS 14, *) {
            let action = openSettings
            return { action() }
        }
        return { NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil) }
    }
}

extension Animation {
    static func tackroomSmooth(duration: Double) -> Animation {
        if #available(macOS 14, *) { return .smooth(duration: duration) }
        return .easeInOut(duration: duration)
    }

    static func tackroomSpring(duration: Double, bounce: Double) -> Animation {
        if #available(macOS 14, *) { return .spring(duration: duration, bounce: bounce) }
        return .spring(response: duration, dampingFraction: 1 - bounce)
    }
}

enum KeyResponse { case handled, ignored }

extension View {
    @ViewBuilder func hideFocusEffect() -> some View {
        if #available(macOS 14, *) { focusEffectDisabled() } else { self }
    }

    @ViewBuilder func whenChanged<V: Equatable>(of value: V, initial: Bool = false,
                                               _ action: @escaping (V, V) -> Void) -> some View {
        if #available(macOS 14, *) {
            onChange(of: value, initial: initial, action)
        } else {
            onChange(of: value) { [value] new in action(value, new) }
                .onAppear { if initial { action(value, value) } }
        }
    }

    func whenChanged<V: Equatable>(of value: V, initial: Bool = false, _ action: @escaping () -> Void) -> some View {
        whenChanged(of: value, initial: initial) { _, _ in action() }
    }

    func whenPressed(_ key: KeyEquivalent, action: @escaping () -> KeyResponse) -> some View {
        modifier(KeyPressHandler(key: key, action: action))
    }
}

// Keep the compatibility branches inside the modifier. Otherwise each shortcut
// repeats the entire preceding view type in every branch when the list opens.
private struct KeyPressHandler: ViewModifier {
    let key: KeyEquivalent
    let action: () -> KeyResponse

    func body(content: Content) -> some View {
        if #available(macOS 14, *) {
            content.onKeyPress(key) { action() == .handled ? .handled : .ignored }
        } else {
            switch key.character {
            case KeyEquivalent.escape.character: content.onExitCommand { _ = action() }
            case KeyEquivalent.delete.character: content.onDeleteCommand { _ = action() }
            case KeyEquivalent.return.character: content.onSubmit { _ = action() }
            case KeyEquivalent.upArrow.character: content.onCommand(#selector(NSResponder.moveUp(_:))) { _ = action() }
            case KeyEquivalent.downArrow.character: content.onCommand(#selector(NSResponder.moveDown(_:))) { _ = action() }
            case KeyEquivalent.space.character: content.modifier(QuickLookShortcut(action: action))
            default: content
            }
        }
    }
}

private struct QuickLookShortcut: ViewModifier {
    @FocusState private var focused: Bool
    let action: () -> KeyResponse

    func body(content: Content) -> some View {
        content.focused($focused).background {
            if focused {
                Button { _ = action() } label: { EmptyView() }
                    .keyboardShortcut(.space, modifiers: [])
                    .hidden()
            }
        }
    }
}
