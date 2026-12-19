import AppKit
import SwiftUI
import TackroomKit

// Changes shown where they happen (docs/operation-progress.md, "Where a change
// shows"): text that changes swaps in place with the same shrink-and-blur as a
// working control, and a small edit confirms itself on the thing it changed.

/// Text that swaps in place when it changes: the old words shrink, blur and
/// fade while the new ones grow out of a blur, 0.3 s. Nothing moves on first
/// appearance. With Reduce Motion on it is a plain crossfade.
struct SwapText: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Swaps(on: text) { Text(text) }
    }
}

/// Any content that swaps in place when `value` changes.
struct Swaps<Value: Hashable, Content: View>: View {
    let value: Value
    @ViewBuilder let content: Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(on value: Value, @ViewBuilder content: () -> Content) {
        self.value = value
        self.content = content()
    }

    var body: some View {
        ZStack {
            content
                .id(value)
                .transition(.workSwap(reduceMotion: reduceMotion))
        }
        .animation(WorkMotion.swap(reduceMotion: reduceMotion), value: value)
    }
}

/// A small mark (a pin, a tag) that grows out of a blur when it appears and
/// shrinks into one when it goes. Use it inside an `if`.
extension View {
    func popsInPlace() -> some View { modifier(PopsInPlace()) }
}

private struct PopsInPlace: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content.transition(.workSwap(reduceMotion: reduceMotion))
    }
}

extension AppModel {
    /// The control that starts the preview `id` turns while it is made.
    func previewWork(_ id: String) -> WorkSource { .place(progress, WorkPlace.preview(id)) }
}

/// A pane's line for work of `place` that comes and goes while the pane stays:
/// nothing while idle, the line while the work runs. The pane keeps that work
/// out of the floating box all the while.
struct PlaceLine: View {
    @ObservedObject var progress: OperationProgress
    let place: String
    let title: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(width: 0, height: 0)
            if let entry = progress.placed[place] {
                ProgressLine(title: title, completed: entry.completed, total: entry.total)
            }
        }
        .hostsWork(progress, place)
    }
}

// MARK: Saying why, beside the control

/// A short reason beside the control it is about: amber words on paper just
/// above it, fading in with a 2 pt rise. Use it in an overlay.
struct ReasonBubble: View {
    let message: String

    var body: some View {
        Text(message)
            .font(.system(size: 11.5)).foregroundStyle(Theme.amber)
            .lineLimit(2).multilineTextAlignment(.center)
            .frame(maxWidth: 240)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 9).padding(.vertical, 5)
            .background(Capsule().fill(Theme.paper))
            .overlay(Capsule().strokeBorder(Theme.line, lineWidth: 0.5))
            .shadow(color: .black.opacity(0.08), radius: 6, y: 2)
            .fixedSize()
            .accessibilityAddTraits(.isStaticText)
    }
}

extension View {
    /// Shows `message` just above this view, centred, and nudges the view sideways
    /// once each time `nudge` changes (none with Reduce Motion: the words say it).
    func saysWhy(_ message: String?, nudge: Int) -> some View {
        modifier(SaysWhy(message: message, nudge: nudge))
    }

    /// While `busy`, the control keeps its full look; a click on it nudges it and
    /// says why instead of acting. `reason` is read when clicked.
    func waitsWhile(_ busy: Bool, _ reason: @escaping () -> String) -> some View {
        modifier(WaitsWhile(busy: busy, reason: reason))
    }
}

private struct SaysWhy: ViewModifier {
    let message: String?
    let nudge: Int
    @State private var shake: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .modifier(Nudge(amount: shake))
            .overlay(alignment: .top) {
                ZStack {
                    if let message {
                        ReasonBubble(message: message)
                            .transition(.opacity.combined(with: .offset(y: reduceMotion ? 0 : 2)))
                    }
                }
                .alignmentGuide(.top) { $0[.bottom] + 6 }
                .allowsHitTesting(false)
                .animation(.tackroomSmooth(duration: 0.2), value: message)
            }
            .zIndex(message == nil ? 0 : 1)
            .whenChanged(of: nudge) {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.3)) { shake += 1 }
            }
            .whenChanged(of: message) { _, new in
                if let new { NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                                                  userInfo: [.announcement: new, .priority: NSAccessibilityPriorityLevel.high.rawValue]) }
            }
    }
}

private struct WaitsWhile: ViewModifier {
    let busy: Bool
    let reason: () -> String
    @State private var message: String?
    @State private var nudge = 0
    @Environment(\.workingHere) private var working

    func body(content: Content) -> some View {
        content
            .disabled(busy)
            // Busy for a moment: the control keeps its look rather than the whole window greying.
            .environment(\.workingHere, working || busy)
            .overlay {
                if busy {
                    Color.clear.contentShape(Rectangle()).onTapGesture {
                        let why = reason()
                        message = why
                        nudge += 1
                    }
                }
            }
            .task(id: nudge) {
                guard message != nil else { return }
                do { try await Task.sleep(for: .seconds(1.8)) } catch { return }
                message = nil
            }
            .saysWhy(message, nudge: nudge)
            .whenChanged(of: busy) { if !busy { message = nil } }
    }
}

/// A sideways nudge, 3 pt, twice across, eased.
struct Nudge: GeometryEffect {
    var amount: CGFloat
    var animatableData: CGFloat {
        get { amount }
        set { amount = newValue }
    }
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 3 * sin(amount * .pi * 4), y: 0))
    }
}

/// The reason a control cannot act now because other work holds it.
extension AppModel {
    var waitReason: String {
        isWriting || previewID != nil ? L("等目前的變更完成") : L("先確認或取消目前的預覽")
    }
}

extension AppModel {
    /// 短提示跟著操作按鈕，較長的原因留在頁面，沒有可顯示的頁面才使用對話框。
    func fail(_ message: String, at place: String? = nil) {
        if let place = place ?? progress.pressed, progress.isHosted(place),
           message.count <= 60, !message.contains("\n") {
            progress.problem(message, at: place)
        } else if feedback.isHosted(.page(resultPage)) {
            reportFailure(message, on: .page(resultPage), title: L("無法完成"))
        } else {
            errorMessage = message
        }
    }
}
