import SwiftUI
import TackroomKit

// A control that starts work shows it in its own place. Its label gives way
// to a working glyph, the glyph to a checkmark when the work succeeded, and
// the checkmark back to the label. Each change is one swap: the outgoing part
// shrinks, blurs and fades while the incoming part grows out of a blur, both
// at once, 0.3 s, no bounce. Reduced motion keeps only the fade.
//
// States: idle → (work still running after 0.2 s) working → (stopped, shown
// at least 0.45 s, no next stage within 0.15 s) done if it succeeded, else
// idle → (0.65 s) idle. Work that ends within 0.2 s shows nothing.

enum WorkPhase: Equatable {
    case idle
    case working(Double?)
    case done

    var kind: Int {
        switch self {
        case .idle: 0
        case .working: 1
        case .done: 2
        }
    }
}

/// Where a control learns of its work.
enum WorkSource {
    /// Work tracked at a place (`WorkPlace`); the control also keeps it out of the floating box.
    case place(OperationProgress, String)
    /// Work the view tracks itself. It returns without a checkmark.
    case active(Bool)
}

enum WorkMotion {
    static let appearDelay: Duration = .milliseconds(200)
    static let nextStage: Duration = .milliseconds(150)
    static let minimumShown: TimeInterval = 0.45
    static let checkHold: Duration = .milliseconds(650)

    static func swap(reduceMotion: Bool) -> Animation {
        // 模糊和縮放在 0.3 秒內一同結束，不讓彈簧的尾段在畫面靜止後繼續更新。
        reduceMotion ? .easeInOut(duration: 0.12) : .timingCurve(0.25, 0.7, 0.25, 1, duration: 0.3)
    }
}

/// A button label that swaps for its work. `label` receives the phase, for a
/// round icon that turns itself (`spins`) instead of giving way to the glyph.
struct WorkLabel<Label: View>: View {
    let source: WorkSource
    var spins = false
    let label: (WorkPhase) -> Label

    init(_ source: WorkSource, @ViewBuilder label: @escaping () -> Label) {
        self.source = source
        self.label = { _ in label() }
    }

    init(_ source: WorkSource, spins: Bool, @ViewBuilder label: @escaping (WorkPhase) -> Label) {
        self.source = source
        self.spins = spins
        self.label = label
    }

    var body: some View {
        switch source {
        case .place(let progress, let place):
            PlacedWork(progress: progress, place: place, spins: spins, label: label)
        case .active(let running):
            WorkDriver(running: running, fraction: nil, succeeded: { false }, spins: spins, label: label)
        }
    }
}

private struct PlacedWork<Label: View>: View {
    @ObservedObject var progress: OperationProgress
    let place: String
    let spins: Bool
    let label: (WorkPhase) -> Label

    var body: some View {
        let entry = progress.placed[place]
        WorkDriver(running: entry != nil, fraction: entry?.fraction,
                   succeeded: { [progress, place] in progress.finished[place]?.succeeded ?? true },
                   spins: spins, label: label)
            .hostsWork(progress, place)
            .saysWhy(progress.problems[place]?.message, nudge: progress.problems[place]?.id.hashValue ?? 0)
    }
}

extension EnvironmentValues {
    @Entry var deletePhase: WorkPhase? = nil
    var tackroomReduceMotion: Bool { accessibilityReduceMotion || Theme.verifyReducedMotion }
}

private struct WorkDriver<Label: View>: View {
    @Environment(\.deletePhase) private var deletePhase
    let running: Bool
    let fraction: Double?
    let succeeded: () -> Bool
    let spins: Bool
    let label: (WorkPhase) -> Label
    @State private var phase = WorkPhase.idle
    @State private var shownAt: Date?
    @Environment(\.workSettling) private var settling
    @Environment(\.confirmationLabel) private var confirmationLabel
    @Environment(\.tackroomReduceMotion) private var reduceMotion

    var body: some View {
        let displayed = confirmationLabel == nil ? phase : deletePhase ?? phase
        Group {
            if let confirmationLabel, (settling != nil || deletePhase != nil), !reduceMotion, displayed != .idle {
                // 保留原文字決定的版面與輔助使用標籤，圖層只負責顯示。
                label(displayed).hidden()
                    .overlay { ConfirmationGlyph(label: confirmationLabel, phase: displayed) }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(confirmationLabel.title))
                    .accessibilityValue(displayed == .done ? L("已完成") : L("進行中"))
            } else {
                WorkSwap(phase: displayed, spins: spins) { label(displayed) }
            }
        }
            .whenChanged(of: phase.kind) { settling?(phase) }
            .task(id: running) { if deletePhase == nil { await follow(running) } }
            .whenChanged(of: fraction) { _, value in
                if case .working = phase { phase = .working(value) }
            }
    }

    private func follow(_ running: Bool) async {
        if running {
            switch phase {
            case .working: return
            case .done: phase = .working(fraction); return
            case .idle:
                try? await Task.sleep(for: WorkMotion.appearDelay)
                guard !Task.isCancelled else { return }
                shownAt = Date()
                phase = .working(fraction)
            }
            return
        }
        guard phase != .idle, let shown = shownAt else { return }
        // The same place often runs a preview and then the change it confirms.
        try? await Task.sleep(for: WorkMotion.nextStage)
        guard !Task.isCancelled else { return }
        let left = WorkMotion.minimumShown - Date().timeIntervalSince(shown)
        if left > 0 {
            try? await Task.sleep(for: .seconds(left))
            guard !Task.isCancelled else { return }
        }
        if succeeded() {
            phase = .done
            try? await Task.sleep(for: WorkMotion.checkHold)
            guard !Task.isCancelled else { return }
            // 確認卡退場時保留勾號，避免按鈕標題在最後一幀重新出現。
            if let settling {
                settling(.idle)
                return
            }
        }
        phase = .idle
        shownAt = nil
    }
}

/// The swap itself: the label, the working glyph and the checkmark in one place.
/// The label keeps its size throughout, so nothing around the control moves.
struct WorkSwap<Label: View>: View {
    let phase: WorkPhase
    var spins = false
    @ViewBuilder let label: Label
    @Environment(\.tackroomReduceMotion) private var reduceMotion

    var body: some View {
        let labelShown = spins ? phase != .done : phase == .idle
        ZStack {
            label.modifier(SwapOut(shown: labelShown, scale: spins ? 0.5 : 0.7, reduceMotion: reduceMotion))
            if !spins, case .working(let fraction) = phase {
                WorkGlyph(fraction: fraction)
                    .frame(width: 14, height: 14)
                    .opacity(0.8)
                    .transition(.workSwap(reduceMotion: reduceMotion))
            }
            if phase == .done {
                WorkCheck()
                    .frame(width: 14, height: 14)
                    .transition(.workSwap(reduceMotion: reduceMotion))
            }
        }
        .animation(WorkMotion.swap(reduceMotion: reduceMotion), value: phase.kind)
        .accessibilityValue(phase == .idle ? "" : phase == .done ? L("已完成") : L("進行中"))
    }
}

struct SwapOut: ViewModifier {
    let shown: Bool
    var scale: CGFloat = 0.5
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .scaleEffect(shown || reduceMotion ? 1 : scale)
            .blur(radius: shown || reduceMotion ? 0 : 3)
    }
}

extension AnyTransition {
    static func workSwap(reduceMotion: Bool) -> AnyTransition {
        .modifier(active: SwapOut(shown: false, reduceMotion: reduceMotion),
                  identity: SwapOut(shown: true, reduceMotion: reduceMotion))
    }
}

/// A thin ring. Unknown progress: a short arc turns once every 1.1 s.
/// Known progress: the arc stands still and fills to its share.
struct WorkGlyph: View {
    var fraction: Double?
    var lineWidth: CGFloat = 1.5
    @Environment(\.tackroomReduceMotion) private var reduceMotion

    var body: some View {
        let stroke = StrokeStyle(lineWidth: lineWidth, lineCap: .round)
        ZStack {
            Circle().stroke(lineWidth: lineWidth).opacity(0.2)
            if let fraction {
                Circle().trim(from: 0, to: max(0.03, min(fraction, 1)))
                    .stroke(style: stroke)
                    .rotationEffect(.degrees(-90))
                    .animation(.easeOut(duration: 0.3), value: fraction)
            } else {
                TurningArc(stroke: stroke, reduceMotion: reduceMotion)
                    .id(reduceMotion)
            }
        }
        .padding(lineWidth / 2)
        .accessibilityHidden(true)
    }
}

// 只啟動一次旋轉或呼吸動畫，避免逐幀回到主執行緒重建轉圈圖形。
private struct TurningArc: View {
    let stroke: StrokeStyle
    let reduceMotion: Bool
    @State private var started = false

    var body: some View {
        Circle().trim(from: 0, to: 0.28).stroke(style: stroke)
            .rotationEffect(.degrees(reduceMotion ? -90 : started ? 360 : 0))
            .opacity(reduceMotion && started ? 0.1 : 1)
            .onAppear {
                let motion = reduceMotion ? Animation.easeInOut(duration: 0.8) : .linear(duration: 1.1)
                withAnimation(motion.repeatForever(autoreverses: reduceMotion)) { started = true }
            }
    }
}

struct WorkCheck: View {
    var body: some View {
        CheckShape()
            .stroke(style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
            .accessibilityHidden(true)
    }

    struct CheckShape: Shape {
        func path(in rect: CGRect) -> Path {
            let s = min(rect.width, rect.height) / 16
            var p = Path()
            p.move(to: CGPoint(x: rect.minX + 3.6 * s, y: rect.minY + 8.4 * s))
            p.addLine(to: CGPoint(x: rect.minX + 6.4 * s, y: rect.minY + 11.2 * s))
            p.addLine(to: CGPoint(x: rect.minX + 12.4 * s, y: rect.minY + 5 * s))
            return p
        }
    }
}

/// The refresh arrow, which is already round: while its work runs the whole
/// arrow turns, slowly at first and steady after half a second, and its head
/// shrinks into the arc as it goes.
struct RefreshGlyph: View {
    let phase: WorkPhase
    var lineWidth: CGFloat = 1.5
    @State private var startedAt: Date?
    @Environment(\.tackroomReduceMotion) private var reduceMotion

    private var turning: Bool { phase != .idle }

    var body: some View {
        TimelineView(.animation(paused: !turning || reduceMotion)) { context in
            let t = startedAt.map { context.date.timeIntervalSince($0) } ?? 0
            // Speeds up evenly to one turn a second, then holds that speed.
            let degrees = t < 0.5 ? 360 * t * t : 90 + 360 * (t - 0.5)
            ZStack {
                RefreshArc().stroke(style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                RefreshHead()
                    .stroke(style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
                    .scaleEffect(turning && !reduceMotion ? 0.2 : 1, anchor: UnitPoint(x: 13 / 16, y: 5.7 / 16))
                    .blur(radius: turning && !reduceMotion ? 1 : 0)
                    .opacity(turning ? 0 : 1)
                    .animation(.easeOut(duration: 0.36), value: turning)
            }
            .rotationEffect(.degrees(turning && !reduceMotion ? degrees : 0))
            // Starting and stopping never animate the angle: it only follows the clock.
            .animation(nil, value: turning)
            .opacity(turning && reduceMotion ? 0.85 : 1)
        }
        .whenChanged(of: turning, initial: true) { _, now in startedAt = now ? Date() : nil }
        .accessibilityHidden(true)
    }

    private struct RefreshArc: Shape {
        func path(in rect: CGRect) -> Path {
            let s = min(rect.width, rect.height) / 16
            var p = Path()
            // From the right, clockwise most of the way round to the top right.
            p.addArc(center: CGPoint(x: rect.minX + 8 * s, y: rect.minY + 8 * s), radius: 5 * s,
                     startAngle: .degrees(0), endAngle: .degrees(-47), clockwise: false)
            return p
        }
    }

    private struct RefreshHead: Shape {
        func path(in rect: CGRect) -> Path {
            let s = min(rect.width, rect.height) / 16
            var p = Path()
            p.move(to: CGPoint(x: rect.minX + 13 * s, y: rect.minY + 2.8 * s))
            p.addLine(to: CGPoint(x: rect.minX + 13 * s, y: rect.minY + 5.7 * s))
            p.addLine(to: CGPoint(x: rect.minX + 10.1 * s, y: rect.minY + 5.7 * s))
            return p
        }
    }
}

private struct WorkSettlingKey: EnvironmentKey {
    static let defaultValue: (@MainActor (WorkPhase) -> Void)? = nil
}

extension EnvironmentValues {
    /// Told each time a working control inside changes phase (a parting card closes on `.idle`).
    var workSettling: (@MainActor (WorkPhase) -> Void)? {
        get { self[WorkSettlingKey.self] }
        set { self[WorkSettlingKey.self] = newValue }
    }
}
