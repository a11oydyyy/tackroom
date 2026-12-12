import SwiftUI

// Icons are still. One plays its motion once (0.3–0.6 s, a point or two of
// travel) only when something is added: a new update or request arrives, a
// skill joins a tag, a skill comes under management. Never on hover, never
// in a loop. With 「減少動態效果」 on they stay still.

/// The sidebar's drawn icons, in parts so one part can move.
enum Glyph: Equatable {
    case overview, updates, proposals, activity, docs, mcp
    /// A tag's own path: the whole tag swings on its hole.
    case tag(String)

    var duration: Double {
        switch self {
        case .overview: 0.42
        case .updates: 0.42
        case .proposals: 0.45
        case .activity: 0.62
        case .docs: 0.44
        case .mcp: 0.4
        case .tag: 0.55
        }
    }
}

/// A glyph that plays its motion once each time `play` changes.
struct GlyphIcon: View {
    let glyph: Glyph
    var size: CGFloat = 15
    var lineWidth: CGFloat = 1.4
    let play: Int

    var body: some View {
        // t runs 0 → 1 once per play; at rest it stays at 1, where every part is home.
        let (glyph, size, lineWidth) = (glyph, size, lineWidth)
        if #available(macOS 14, *) {
            Color.clear
                .frame(width: size, height: size)
                .keyframeAnimator(initialValue: 1.0, trigger: play) { content, t in
                    content.overlay { GlyphParts(glyph: glyph, size: size, lineWidth: lineWidth, t: t) }
                } keyframes: { _ in
                    KeyframeTrack {
                        MoveKeyframe(0)
                        LinearKeyframe(1, duration: glyph.duration)
                    }
                }
                .accessibilityHidden(true)
        } else {
            GlyphParts(glyph: glyph, size: size, lineWidth: lineWidth, t: 1)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        }
    }
}

/// A glyph's parts at moment `t` of its motion (1 is at rest).
private struct GlyphParts: View {
    let glyph: Glyph
    let size: CGFloat
    let lineWidth: CGFloat
    let t: Double

    var body: some View { parts(t) }

    private var unit: CGFloat { size / 16 }

    private func stroke(_ d: String, box: CGFloat = 16) -> some View {
        SVGPath(d: d, box: box)
            .stroke(style: StrokeStyle(lineWidth: lineWidth * size / box, lineCap: .round, lineJoin: .round))
            .frame(width: size, height: size)
    }

    @ViewBuilder
    private func parts(_ t: Double) -> some View {
        switch glyph {
        case .overview:
            // Four tiles come up one after another.
            ZStack {
                ForEach(0..<4, id: \.self) { i in
                    let x: CGFloat = i % 2 == 0 ? 2 : 9, y: CGFloat = i < 2 ? 2 : 9
                    let local = Self.clamp((t * 0.42 - Double(i) * 0.04) / 0.28)
                    stroke("M\(x) \(y)h5v5H\(x)z")
                        .scaleEffect(0.55 + 0.45 * Self.easeOut(local),
                                     anchor: UnitPoint(x: (x + 2.5) / 16, y: (y + 2.5) / 16))
                }
            }
        case .updates:
            // The arrow dips once.
            ZStack {
                stroke("M8 2a6 6 0 1 0 .01 0")
                stroke("M8 5v6M5.5 8.5 8 11l2.5-2.5").offset(y: 1.7 * unit * Self.bump(t))
            }
        case .proposals:
            // A sheet drops into the tray.
            ZStack {
                stroke("M2.7 9 4 4.7h1M11 4.7h1.3l1.3 4.3v3.7H2.7V9")
                stroke("M2.7 9h3a2.3 2.3 0 0 0 4.6 0h3")
                stroke("M6 2v4.3h4V2")
                    .offset(y: -4 * unit * (1 - Self.easeOut(t)))
                    .opacity(Self.easeOut(t))
            }
        case .activity:
            // The minute hand goes round once.
            ZStack {
                stroke("M8 2a6 6 0 1 0 .01 0M8 8V5.3")
                stroke("M8 8l2.1 1.3").rotationEffect(.degrees(360 * Self.easeInOut(t)))
            }
        case .docs:
            // The text lines write themselves in, one by one.
            ZStack {
                stroke("M4 1.8h5.5L12.5 5v9.2H4zM9.5 1.8V5h3")
                ForEach(0..<2, id: \.self) { k in
                    SVGPath(d: k == 0 ? "M6 8h4.5" : "M6 10.5h4.5", box: 16)
                        .trim(from: 0, to: Self.easeOut(Self.clamp((t * 0.44 - Double(k) * 0.07) / 0.3)))
                        .stroke(style: StrokeStyle(lineWidth: lineWidth * unit, lineCap: .round))
                        .frame(width: size, height: size)
                }
            }
        case .mcp:
            // The plug pushes up once.
            ZStack {
                stroke("M5 2v4M11 2v4M3.5 6h9v2.5a4.5 4.5 0 0 1-9 0z").offset(y: -1.6 * unit * Self.bump(t, peak: 0.4))
                stroke("M8 13v1.5")
            }
        case .tag(let d):
            // Swings on its hole and settles.
            stroke(d, box: 20).rotationEffect(.degrees(Self.swing(t)), anchor: UnitPoint(x: 0.36, y: 0.36))
        }
    }

    static func clamp(_ x: Double) -> Double { min(max(x, 0), 1) }
    static func easeOut(_ x: Double) -> Double { 1 - pow(1 - clamp(x), 3) }
    static func easeInOut(_ x: Double) -> Double {
        let x = clamp(x)
        return x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2
    }
    /// 0 → 1 → 0, peaking at `peak`.
    static func bump(_ t: Double, peak: Double = 0.45) -> Double {
        t < peak ? easeOut(t / peak) : 1 - easeInOut((t - peak) / (1 - peak))
    }
    /// 0° → −12° → 5° → 0°.
    static func swing(_ t: Double) -> Double {
        if t < 0.3 { return -12 * easeOut(t / 0.3) }
        if t < 0.65 { return -12 + 17 * easeInOut((t - 0.3) / 0.35) }
        return 5 * (1 - easeInOut((t - 0.65) / 0.35))
    }
}

/// Hands `content` a number that goes up each time `count` does, so an icon
/// plays once when something new arrives and is otherwise still.
struct PlayOnRise<Content: View>: View {
    var count: Int
    @ViewBuilder var content: (Int) -> Content
    @State private var plays = 0

    var body: some View {
        content(plays)
            .whenChanged(of: count) { old, new in if new > old && !Theme.reduceMotion { plays += 1 } }
    }
}
