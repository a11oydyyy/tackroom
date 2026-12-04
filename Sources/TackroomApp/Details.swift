import SwiftUI
import AppKit
import TackroomKit

// Small things found only by looking closely: counts that turn like an
// odometer, a stamp on skills that came from the web, siblings that light
// up together, notes in the receipt's margin, and receipts that age with
// the skill. None of them asks for attention.

// MARK: - Odometer

/// A count whose changed digits turn one notch, like the wheels of a
/// mechanical counter: up when the number grows, down when it shrinks.
/// Digits that stay the same stay still. With 「減少動態效果」 on, the
/// new number fades in instead.
struct Odometer: View {
    let value: Int
    @State private var shown: Int
    @State private var previous: Int
    /// 0 when a turn starts, 1 at rest (a little past 1 while the wheel settles).
    @State private var phase: Double = 1

    init(_ value: Int) {
        self.value = value
        _shown = State(initialValue: value)
        _previous = State(initialValue: value)
    }

    var body: some View {
        OdometerFace(old: previous, new: shown, phase: phase)
            .monospacedDigit()
            .onChange(of: value) { _, new in
                guard new != shown else { return }
                if Theme.reduceMotion {
                    withAnimation(.easeInOut(duration: 0.15)) { previous = new; shown = new }
                    return
                }
                // Draw the old number in the window first, then turn: started in
                // the same update, the first frame could already show the new one.
                var still = Transaction()
                still.disablesAnimations = true
                withTransaction(still) { previous = shown; shown = new; phase = 0 }
                DispatchQueue.main.async {
                    // A short travel with a small settle, as a wheel clicks into place.
                    withAnimation(.spring(duration: 0.34, bounce: 0.22)) { phase = 1 }
                }
            }
            .accessibilityLabel(Text(verbatim: value.formatted()))
    }

    /// 「已開啟 3 個」 with only the number turning: the text around it is the
    /// localized sentence, split where the number sits.
    static func inline(_ sentence: String, _ value: Int) -> some View {
        let digits = "\(value)"
        let parts = sentence.range(of: digits).map { (String(sentence[..<$0.lowerBound]), String(sentence[$0.upperBound...])) }
        return HStack(spacing: 0) {
            if let parts {
                Text(parts.0)
                Odometer(value)
                Text(parts.1)
            } else {
                Text(sentence)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(sentence)
    }
}

/// The digits at one moment of a turn.
private struct OdometerFace: View, Animatable {
    let old: Int
    let new: Int
    var phase: Double

    nonisolated var animatableData: Double {
        get { phase }
        set { phase = newValue }
    }

    var body: some View {
        let a = Array(String(old)), b = Array(String(new))
        let width = max(a.count, b.count)
        // Right-aligned, so the ones turn under the ones.
        let from = Array(repeating: Character(" "), count: width - a.count) + a
        let to = Array(repeating: Character(" "), count: width - b.count) + b
        let up = new >= old
        HStack(spacing: 0) {
            ForEach(0..<width, id: \.self) { i in
                // At rest every digit is plain text; only a turning one gets a window.
                if from[i] == to[i] || phase == 1 {
                    if to[i] != " " { Text(String(to[i])) }
                } else {
                    Wheel(from: from[i], to: to[i], progress: phase, up: up)
                }
            }
        }
    }
}

/// One digit's window: the old digit leaves as the new one comes in.
private struct Wheel: View {
    let from: Character
    let to: Character
    let progress: Double
    let up: Bool

    var body: some View {
        let sign: CGFloat = up ? -1 : 1
        // The window is as wide as the digit it ends on; a digit that is going
        // away (10 → 9) keeps its room until the turn is over.
        Text(String(to == " " ? from : to))
            .opacity(0)
            .overlay {
                GeometryReader { box in
                    let h = box.size.height
                    ZStack {
                        if from != " " { Text(String(from)).offset(y: sign * CGFloat(progress) * h) }
                        if to != " " { Text(String(to)).offset(y: sign * CGFloat(progress - 1) * h) }
                    }
                    .frame(width: box.size.width, height: h)
                }
            }
            .clipped()
    }
}

// MARK: - Depth

/// The install button as a small key: lit from above, rounded towards the
/// edge, sitting on a soft shadow of its own colour.
struct BrandKey: View {
    var body: some View {
        Circle()
            .fill(Theme.brandFill)
            .overlay(Circle().fill(LinearGradient(colors: [.white.opacity(0.2), .clear, .black.opacity(0.14)],
                                                  startPoint: .top, endPoint: .bottom)))
            .overlay(Circle().strokeBorder(LinearGradient(colors: [.white.opacity(0.4), .white.opacity(0)],
                                                          startPoint: .top, endPoint: .center), lineWidth: 0.75))
            .shadow(color: Theme.brandFill.opacity(0.4), radius: 3, y: 1.5)
    }
}

/// Under a receipt: the paper sits flat in the middle and its bottom
/// corners lift a little, so the shadow under them reaches further.
struct LiftedCorners: View {
    var body: some View {
        GeometryReader { box in
            let w = box.size.width * 0.42
            ZStack(alignment: .bottom) {
                ForEach([-1.0, 1.0], id: \.self) { side in
                    Rectangle()
                        .fill(.black)
                        .frame(width: w, height: 18)
                        .shadow(color: .black.opacity(0.9), radius: 6, y: 7)
                        .rotationEffect(.degrees(side * 3), anchor: side < 0 ? .trailing : .leading)
                        // Lifted clear of the bottom edge and its bites however wide the receipt, so
                        // only the soft shadow shows: the tilt drops the outer end by w·sin 3°.
                        .offset(x: side * ((box.size.width - w) / 2 - 6), y: -(16 + w * sin(3 * .pi / 180)))
                        .opacity(0.22)
                }
            }
            .frame(width: box.size.width, height: box.size.height, alignment: .bottom)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Source seal

/// A seal pressed into the receipt for a skill installed from the web, as
/// letterpress is: the grooves cut a little into the paper, in shade along
/// their upper left and lit along their lower right, blind or lined with a
/// quiet foil. Where it came from and the day it arrived run round the rim
/// in the data face, a parcel sits in the middle. The receipt leaves it a
/// place of its own at the end of the double rule. Printed, not a control.
struct Postmark: View {
    let site: String
    let date: Date
    /// Turns the seal a little, the same for the same skill every time.
    let seed: String

    static let size: CGFloat = 68

    /// Blind (paper only), or pressed through a foil.
    enum Finish: String {
        case blind, bronze, oxblood, graphite

        /// The foil lining the grooves, as a quiet metal: a soft sheen across, nothing bright.
        func foil(center c: CGPoint, radius r: CGFloat) -> GraphicsContext.Shading? {
            let hexes: [String]
            switch self {
            case .blind: return nil
            case .bronze: hexes = ["#5A4330", "#86684A", "#A88C66", "#735638", "#4C3826"]
            case .oxblood: hexes = ["#47201B", "#713229", "#8E463A", "#622A22", "#3F1B17"]
            case .graphite: hexes = ["#2F3032", "#545659", "#76797D", "#47494C", "#2A2B2D"]
            }
            let stops = zip(hexes, [0, 0.36, 0.5, 0.66, 1.0]).map { Gradient.Stop(color: Color(hex: $0), location: $1) }
            return .linearGradient(Gradient(stops: stops), startPoint: CGPoint(x: c.x - r, y: c.y - r),
                                   endPoint: CGPoint(x: c.x + r, y: c.y + r))
        }
    }

    /// Each skill's seal is blind, bronze or graphite, drawn by lot from its name: the same every time.
    nonisolated static func finish(for seed: String) -> Finish {
        [Finish.blind, .bronze, .graphite][min(2, Int(unit(seed, 7) * 3))]
    }

    /// Screen check in a stand-in home: `-sealFinish blind|bronze|oxblood|graphite` gives every seal that finish.
    private static let forcedFinish: Finish? = ProcessInfo.processInfo.environment["TACKROOM_HOME"]?.isEmpty == false
        ? UserDefaults.standard.string(forKey: "sealFinish").flatMap(Finish.init) : nil

    /// The site a source came from, as pressed on the seal, or nil when it didn't come from the web.
    nonisolated static func site(of source: String) -> String? {
        if source.hasPrefix("github:") { return "github.com" }
        guard source.hasPrefix("git:") else { return nil }
        var s = String(source.dropFirst(4))
        if let scheme = s.range(of: "://") { s = String(s[scheme.upperBound...]) }
        if let at = s.firstIndex(of: "@"), !s[..<at].contains("/") { s = String(s[s.index(after: at)...]) }
        let host = s.split(whereSeparator: { $0 == "/" || $0 == ":" }).first.map(String.init) ?? ""
        // A file:// remote or a bare path has no site to press.
        guard host.contains(".") else { return nil }
        return (host.hasPrefix("www.") ? String(host.dropFirst(4)) : host).lowercased()
    }

    /// 「2026-11-20」: the local day, as the receipt prints its dates, the same in every language.
    nonisolated static func day(_ date: Date) -> String {
        let d = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", d.year ?? 0, d.month ?? 0, d.day ?? 0)
    }

    /// What runs round the rim: 「github.com · 2026-11-20 · 」.
    nonisolated static func rim(site: String, date: Date) -> (site: [Character], rest: [Character]) {
        (Array(site.prefix(28)), Array(" · \(day(date)) · "))
    }

    @Environment(\.colorSchemeContrast) private var contrast

    /// The rim's letters, resolved at one size, and where each sits (degrees from twelve o'clock).
    /// Each takes its own width plus a little air; past `around`, the size shrinks to 5 pt, then
    /// the site (never the day) loses letters from its end, ending in 「…」, until the rim fits.
    nonisolated static func lay<R: Measured>(_ rim: (site: [Character], rest: [Character]), around: CGFloat,
                                             resolve: (Character, CGFloat) -> R) -> ([R], [Double]) {
        let air: CGFloat = 1.2
        var site = rim.site
        var size: CGFloat = 6.5
        var resolved: [R] = []
        while true {
            resolved = (site + rim.rest).map { resolve($0, size) }
            let need = resolved.reduce(0) { $0 + $1.width + air }
            if need <= around { break }
            if size > 5 { size = max(5, size * around / need); continue }
            guard site.count > 2 else { break }
            site = Array(site.dropLast(site.last == "…" ? 2 : 1)) + ["…"]
        }
        let widths = resolved.map { $0.width + air }
        let total = widths.reduce(0, +)
        // Spread the slack evenly, so the rim closes on itself.
        let slack = (around - total) / CGFloat(max(widths.count, 1))
        var at: CGFloat = 0
        let angles = widths.map { w -> Double in
            defer { at += w + slack }
            return Double((at + (w + slack) / 2) / around * 360)
        }
        return (resolved, angles)
    }

    var body: some View {
        let rim = Self.rim(site: site, date: date)
        // Read from the environment, so turning 「增加對比」 on redraws an open receipt at once.
        let plain = contrast == .increased
        let finish = Self.forcedFinish ?? Self.finish(for: seed)
        Canvas { context, size in
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            let outer = Self.size / 2 - 2, inner = outer - 12
            // Letters take the room they really need (a Chinese domain's are twice as wide),
            // smaller for a long rim, and a rim too long even then gives up the end of the site.
            let around = 2 * .pi * (outer - 6)
            let (letters, angles) = Self.lay(rim, around: around) { ch, size in
                context.resolve(Text(String(ch)).font(.system(size: size, weight: .semibold, design: .monospaced)))
            }
            let parcel = context.resolve(Text(Image(systemName: "shippingbox")).font(.system(size: 15, weight: .regular)))

            // The seal's shapes, in one ink: the plateau's edge, the inner ring, the rim letters, the parcel.
            func press(_ g: inout GraphicsContext, _ color: GraphicsContext.Shading) {
                g.stroke(Path(ellipseIn: CGRect(x: c.x - outer, y: c.y - outer, width: outer * 2, height: outer * 2)),
                         with: color, lineWidth: 1.4)
                g.stroke(Path(ellipseIn: CGRect(x: c.x - inner, y: c.y - inner, width: inner * 2, height: inner * 2)),
                         with: color, lineWidth: 0.9)
                let r = outer - 6
                for (i, letter) in letters.enumerated() {
                    let angle = Angle.degrees(-90 + angles[i])
                    var l = g
                    l.translateBy(x: c.x + r * cos(angle.radians), y: c.y + r * sin(angle.radians))
                    l.rotate(by: angle + .degrees(90))
                    var ink = letter
                    ink.shading = color
                    l.draw(ink, at: .zero)
                }
                var mark = parcel
                mark.shading = color
                g.draw(mark, at: c)
            }

            if plain {
                // 「增加對比」: a plain impression in the second ink.
                var g = context
                press(&g, .color(Theme.ink2))
                return
            }
            // The seal is pushed into the paper: the whole disc dips a breath, in shade at the top
            // left where the light can't reach and lit at the bottom right.
            context.fill(Path(ellipseIn: CGRect(x: c.x - outer - 1, y: c.y - outer - 1, width: outer * 2 + 2, height: outer * 2 + 2)),
                         with: .linearGradient(Gradient(colors: [Theme.embossShade.opacity(0.12), .clear, Theme.embossLight.opacity(0.4)]),
                                               startPoint: CGPoint(x: c.x - outer, y: c.y - outer),
                                               endPoint: CGPoint(x: c.x + outer, y: c.y + outer)))
            // A foil lines the bottom of each groove.
            let foil = finish.foil(center: c, radius: outer)
            if let foil {
                // Drawn as one shape, then the foil laid over it once in the seal's own frame,
                // so its sheen runs straight across the letters as across the rings.
                context.drawLayer { layer in
                    var shape = layer
                    press(&shape, .color(.black))
                    layer.blendMode = .sourceIn
                    layer.fill(Path(CGRect(origin: .zero, size: size)), with: foil)
                }
            }
            // Inside each groove: the near wall throws shade over its top left edge, the far wall
            // catches the light along its bottom right. Kept inside the groove, so it reads as cut in.
            let strength = foil == nil ? 1.0 : 1.4
            for (color, d, blur) in [(Theme.embossShade, 0.8, 0.3), (Theme.embossLight, -0.7, 0.0)] {
                context.drawLayer { layer in
                    if blur > 0 { layer.addFilter(.blur(radius: blur)) }
                    layer.opacity = strength
                    var groove = layer
                    press(&groove, .color(color))
                    var cut = layer
                    cut.translateBy(x: d, y: d)
                    cut.blendMode = .destinationOut
                    press(&cut, .color(.black))
                }
            }
        }
        .frame(width: Self.size, height: Self.size)
        .rotationEffect(.degrees(Self.tilt(seed)))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Between −24° and 24°: a seal is pressed at any turn.
    nonisolated static func tilt(_ seed: String) -> Double { -24 + 48 * unit(seed, 0) }

    /// A number in 0…1 from the seed and an index, stable across launches.
    nonisolated static func unit(_ seed: String, _ index: Int) -> Double {
        var h: UInt64 = 1469598103934665603
        for b in (seed + "#\(index)").utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
        return Double(h % 1000) / 999
    }
}

/// Anything whose drawn width is known: a resolved letter, or a stand-in in tests.
protocol Measured { var width: CGFloat { get } }

extension GraphicsContext.ResolvedText: Measured {
    var width: CGFloat { measure(in: CGSize(width: 100, height: 100)).width }
}

// MARK: - Wear

/// How worn a skill's receipt looks, from the day it was printed: the day
/// the skill arrived or last changed, whichever is later. A new receipt is
/// crisp; with the months its paper shows a grain, it picks up a fold or two,
/// and its printed values fade unevenly, as thermal print does. No colour
/// changes. A skill that changes gets a fresh receipt; 「增加對比」 keeps
/// every receipt new.
enum ReceiptAge {
    /// 0 for the first week, rising evenly to 1 at a year.
    nonisolated static func wear(days: Double) -> Double { min(1, max(0, (days - 7) / 358)) }

    /// The folds a receipt has: none in its first month, one, then a second after half a year.
    nonisolated static func folds(_ wear: Double) -> Int { wear >= 0.45 ? 2 : wear >= 0.06 ? 1 : 0 }

    /// How much lighter the printed values at the head have gone, at most.
    nonisolated static func fade(_ wear: Double) -> Double { 0.26 * wear }

    /// One value's share of the fade: thermal print never fades evenly, so
    /// each line has gone a little more or less than its neighbours.
    nonisolated static func fade(_ fade: Double, line: String) -> Double {
        fade * (0.45 + 0.55 * Postmark.unit(line, 0))
    }

    @MainActor static func wear(since printed: Date?, now: Date = Date()) -> Double {
        // Screen check in a stand-in home: `-receiptAge 200` shows every receipt at 200 days.
        if screenCheck, UserDefaults.standard.object(forKey: "receiptAge") != nil {
            return wear(days: UserDefaults.standard.double(forKey: "receiptAge"))
        }
        guard let printed, !Theme.increaseContrast else { return 0 }
        return wear(days: now.timeIntervalSince(printed) / 86_400)
    }

    private static let screenCheck = ProcessInfo.processInfo.environment["TACKROOM_HOME"]?.isEmpty == false
}

extension EnvironmentValues {
    /// How much an old receipt's printed values have faded (see `ReceiptAge.fade`).
    @Entry var receiptFade: Double = 0
}

/// Over the receipt's paper, under its print: the grain and the folds.
/// A tiled texture and plain gradients, cheap on a receipt of any length.
struct ReceiptWear: View {
    let wear: Double
    let seed: String

    var body: some View {
        if wear > 0 {
            ZStack(alignment: .top) {
                Rectangle()
                    .fill(ImagePaint(image: PaperGrain.image, scale: 0.5))
                    .opacity(0.3 + 0.55 * wear)
                let folds = ReceiptAge.folds(wear)
                // Folded in three for a wallet: the first a little under the head, the next a hand lower.
                let first = 150 + 90 * Postmark.unit(seed, 2)
                ForEach(0..<folds, id: \.self) { k in
                    Fold(strength: 0.6 + 0.4 * wear, valley: k == 1)
                        .rotationEffect(.degrees(0.35 - 0.7 * Postmark.unit(seed, 3 + k)))
                        .offset(y: k == 0 ? first : first + 260 + 80 * Postmark.unit(seed, 5))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .clipShape(ReceiptShape())
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    /// One fold, flattened again: the panel on one side tilts a little from
    /// the light, a fine crease where it bent, and the other panel catches
    /// the light just past it. Folded in three, the second fold bends the
    /// other way, so its light and shade swap sides.
    private struct Fold: View {
        let strength: Double
        let valley: Bool

        var body: some View {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, valley ? Theme.foldLight : Theme.foldShade], startPoint: .top, endPoint: .bottom)
                    .frame(height: 34)
                Theme.foldLine.frame(height: 0.5)
                LinearGradient(colors: [valley ? Theme.foldShade : Theme.foldLight, .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 14)
            }
            .padding(.horizontal, -12)
            .opacity(strength)
        }
    }
}

/// Paper fibre: a small tile of faint specks, light and dark, made once.
enum PaperGrain {
    static let image: Image = {
        let side = 128
        // Core Graphics owns the pixels, so they live as long as the context that draws them.
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data else { return Image(nsImage: NSImage()) }
        let pixels = data.bindMemory(to: UInt8.self, capacity: context.bytesPerRow * side)
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        func next() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double(state >> 33) / Double(1 << 31)
        }
        for y in 0..<side {
            for x in 0..<side {
                let p = y * context.bytesPerRow + x * 4
                pixels[p] = 0; pixels[p + 1] = 0; pixels[p + 2] = 0; pixels[p + 3] = 0
                let roll = next()
                guard roll < 0.16 else { continue }
                // Mostly dark fibre, now and then a lighter fleck; premultiplied alpha.
                let light = roll < 0.03
                let alpha = UInt8(light ? 10 + 14 * next() : 6 + 12 * next())
                let value: UInt8 = light ? alpha : 0
                pixels[p] = value; pixels[p + 1] = value; pixels[p + 2] = value; pixels[p + 3] = alpha
            }
        }
        guard let cg = context.makeImage() else { return Image(nsImage: NSImage()) }
        return Image(decorative: cg, scale: 1)
    }()
}

// MARK: - Family

/// Which family the pointer is resting on in one list. A row that keeps the
/// pointer for a moment lights its siblings (same repository or plugin); a
/// quick pass over the list lights nothing.
@MainActor @Observable final class FamilyGlow {
    /// The family lit now, and the row the pointer rests on.
    private(set) var family: String?
    private(set) var source: String?
    @ObservationIgnored private var over: String?
    @ObservationIgnored private var pending: Task<Void, Never>?

    static let delay = Duration.milliseconds(450)
    /// Screen check in a stand-in home only: a tour step rests the pointer on a row.
    static let tourHover = Notification.Name("TackroomTourFamilyHover")

    func hover(_ name: String, family: String?, _ inside: Bool) {
        if inside {
            over = name
            pending?.cancel()
            // Within the lit family, follow the pointer at once.
            if let family, family == self.family { source = name; return }
            clear()
            guard let family else { return }
            pending = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: Self.delay) } catch { return }
                guard let self, self.over == name else { return }
                withAnimation(.easeOut(duration: 0.28)) { self.family = family; self.source = name }
            }
        } else if over == name {
            over = nil
            pending?.cancel()
            // A short grace, so crossing the gap between two siblings doesn't flicker.
            pending = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
                guard let self, self.over == nil else { return }
                self.clear()
            }
        }
    }

    private func clear() {
        guard family != nil else { return }
        withAnimation(Theme.hoverFade) { family = nil; source = nil }
    }
}

/// Behind a row: a faint warm wash while one of its siblings has the pointer.
/// Its own small view, so only these redraw when the lit family changes.
struct FamilyWash: View {
    let glow: FamilyGlow
    let name: String
    let family: String?

    var body: some View {
        let lit = family != nil && glow.family == family && glow.source != name
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Theme.familyWash)
            .opacity(lit ? 1 : 0)
            .allowsHitTesting(false)
    }
}

// MARK: - Margin notes

/// A skill's note, set under its particulars like an editor's note in a
/// margin: a thin terracotta rule, the words in the reading serif's italic,
/// and the day under them. A click on it writes over it; with no note, the
/// same rule stands faint beside 「寫一則備註」, like a blank line on a form.
struct MarginNote: View {
    @Environment(AppModel.self) private var model
    let skill: String
    /// The pointer is on the receipt's head.
    let headHovered: Bool
    @State private var overPencil = false
    @FocusState private var focused: Bool

    static let face = Typeface.reading(14, italic: true)

    var body: some View {
        Group {
            if model.noteEditing == skill {
                editor
            } else if let note = model.note(of: skill) {
                written(note)
            } else {
                invitation
            }
        }
        .frame(maxWidth: 340, alignment: .leading)
    }

    private func written(_ note: SkillNotes.Note) -> some View {
        Button { model.writeNote(for: skill) } label: {
            ruled(Theme.brand.opacity(0.5)) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(note.text)
                        .font(Self.face)
                        .foregroundStyle(Theme.ink2)
                        .lineSpacing(3)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(Postmark.day(note.date))
                        .font(Typeface.data(9.5))
                        .foregroundStyle(Theme.ink3)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L("備註：\(note.text)"))
        .accessibilityHint(L("改寫備註"))
        .transition(.opacity)
    }

    private var editor: some View {
        @Bindable var model = model
        return ruled(Theme.brand) {
            TextField(L("寫點什麼…"), text: $model.noteDraft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(Self.face)
                .foregroundStyle(Theme.ink)
                .lineSpacing(3)
                .lineLimit(1...6)
                .multilineTextAlignment(.leading)
                .focused($focused)
                .onSubmit { model.finishNote(for: skill) }
                .onExitCommand { model.cancelNote() }
                .onChange(of: focused) { _, now in if !now { model.finishNote(for: skill) } }
                .onChange(of: model.noteDraft) { _, now in
                    let limit = SkillNotes.limit(for: model.noteOriginal)
                    if now.count > limit { model.noteDraft = String(now.prefix(limit)) }
                }
        }
        .onAppear { DispatchQueue.main.async { focused = true } }
        // Leaving for another skill keeps what was written.
        .onDisappear { model.finishNote(for: skill) }
        .transition(.opacity)
    }

    /// The note's frame: a thin rule down its left, as long as the words.
    private func ruled(_ rule: Color, @ViewBuilder _ content: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 11) {
            Capsule().fill(rule).frame(width: 1.5)
            content()
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, 16)
    }

    /// The way in when there is no note yet: the note's own rule and face,
    /// faint, always there to be found; it darkens under the pointer.
    private var invitation: some View {
        Button { model.writeNote(for: skill) } label: {
            ruled(Theme.ink3.opacity(overPencil ? 0.8 : headHovered ? 0.45 : 0.3)) {
                HStack(spacing: 5) {
                    Image(systemName: "pencil.line").font(.system(size: 11))
                    Text(L("寫一則備註")).font(Self.face)
                }
                .foregroundStyle(overPencil ? Theme.ink2 : Theme.ink3)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { overPencil = $0 }
        .animation(Theme.hoverFade, value: headHovered)
        .animation(Theme.hoverFade, value: overPencil)
        .accessibilityLabel(L("寫備註"))
        .transition(.opacity)
    }
}
