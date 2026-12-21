import AppKit
import CoreImage
import SwiftUI

struct ConfirmationLabel {
    let title: String
    let destructive: Bool
}

extension EnvironmentValues {
    @Entry var confirmationLabel: ConfirmationLabel? = nil
}

/// A confirmed pill keeps its SwiftUI button and its existing phase driver.
/// Hand the two swaps and the spinning arc to the compositor in one transaction
/// per phase. A scan can then update the inspector without driving the ring.
struct ConfirmationGlyph: NSViewRepresentable {
    let label: ConfirmationLabel
    let phase: WorkPhase

    func makeNSView(context: Context) -> ConfirmationGlyphView { ConfirmationGlyphView() }

    func updateNSView(_ view: ConfirmationGlyphView, context: Context) {
        view.show(phase, title: label.title, ink: label.destructive ? .white : NSColor(Theme.onSolid))
    }
}

final class ConfirmationGlyphView: NSView {
    private static let titleFont = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
    private static let titleHeight = ceil(NSLayoutManager().defaultLineHeight(for: titleFont))
    private let titleLayer = CATextLayer()
    private let ring = CALayer()
    private let track = CAShapeLayer()
    let arc = CAShapeLayer()
    let check = CAShapeLayer()
    private var shown: WorkPhase = .idle

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setAccessibilityElement(false)
        let box = CGRect(x: 0, y: 0, width: 14, height: 14)
        ring.bounds = box
        for stroke in [track, arc, check] {
            stroke.bounds = box
            stroke.fillColor = nil
            stroke.lineWidth = 1.5
            stroke.lineCap = .round
        }
        for circle in [track, arc] {
            circle.frame = box
            circle.path = CGPath(ellipseIn: box.insetBy(dx: 0.75, dy: 0.75), transform: nil)
            ring.addSublayer(circle)
        }
        track.opacity = 0.2
        check.lineWidth = 1.6
        check.lineJoin = .round
        check.path = WorkCheck.CheckShape().path(in: box).cgPath
        titleLayer.alignmentMode = .center
        for item in [titleLayer, ring, check] {
            item.opacity = 0
            layer?.addSublayer(item)
        }
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let height = Self.titleHeight
        titleLayer.bounds = CGRect(x: 0, y: 0, width: bounds.width, height: height)
        titleLayer.position = center
        ring.position = center
        check.position = center
    }

    func show(_ phase: WorkPhase, title: String, ink: NSColor) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            for stroke in [track, arc, check] { stroke.strokeColor = ink.cgColor }
        }
        guard phase != shown else { return }
        let previous = shown
        shown = phase
        if case .working(let fraction) = phase {
            if previous == .idle {
                titleLayer.contentsScale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
                titleLayer.string = NSAttributedString(string: title, attributes: [
                    .font: Self.titleFont, .foregroundColor: ink
                ])
                swap(titleLayer, to: 0, scale: 0.7)
            }
            if previous.kind != phase.kind { swap(ring, to: 0.8) }
            if let fraction {
                arc.removeAnimation(forKey: "turn")
                arc.setAffineTransform(CGAffineTransform(rotationAngle: -.pi / 2))
                arc.strokeEnd = max(0.03, min(fraction, 1))
            } else {
                arc.strokeEnd = 0.28
                let turn = CABasicAnimation(keyPath: "transform.rotation")
                turn.fromValue = 0
                turn.toValue = 2 * Double.pi
                turn.duration = 1.1
                turn.repeatCount = .infinity
                arc.add(turn, forKey: "turn")
            }
        } else {
            arc.removeAnimation(forKey: "turn")
            swap(ring, to: 0)
        }
        if phase == .done || previous == .done { swap(check, to: phase == .done ? 1 : 0) }
        if phase == .done {
            let draw = CABasicAnimation(keyPath: "strokeEnd")
            draw.fromValue = 0
            draw.toValue = 1
            draw.duration = 0.24
            check.add(draw, forKey: "draw")
        }
    }

    private func swap(_ item: CALayer, to opacity: Float, scale: Double = 0.5) {
        let entering = opacity != 0
        let old = item === titleLayer ? Float(1) : item.opacity
        item.opacity = opacity
        func change(_ path: String, _ start: Double, _ end: Double) -> CABasicAnimation {
            let animation = CABasicAnimation(keyPath: path)
            animation.fromValue = start
            animation.toValue = end
            animation.duration = 0.3
            return animation
        }
        let group = CAAnimationGroup()
        group.duration = 0.3
        group.timingFunction = CAMediaTimingFunction(controlPoints: 0.25, 0.7, 0.25, 1)
        group.animations = [change("opacity", Double(old), Double(opacity)),
                            change("transform.scale", entering ? scale : 1, entering ? 1 : scale)]
        if let blur = CIFilter(name: "CIGaussianBlur", parameters: [kCIInputRadiusKey: 0]) {
            blur.name = "soften"
            item.filters = [blur]
            group.animations?.append(change("filters.soften.inputRadius", entering ? 3 : 0, entering ? 0 : 3))
        }
        item.add(group, forKey: "swap")
    }
}
