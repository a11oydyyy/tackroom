import SwiftUI
import AppKit
import TackroomKit

/// Screen check in a stand-in home only: `-motionTour walk,collapse,palette,delete`
/// plays those moments one after another, and `-tourFrames <folder>` saves the
/// window about 30 times a second (with `times.txt`) to make a moving picture;
/// `-tourScale 2` and `-tourCrop x,y,w,h` set its sharpness and the part kept.
/// `-tourMeter YES` instead times every frame the screen draws and prints how
/// many came late, for checking that nothing stutters (`-tourTrace YES` also
/// lists each switch's late frames).
@MainActor enum MotionTour {
    private static var started = false
    /// Opens or closes the first pack in the list, for the `pack` step.
    static let togglePack = Notification.Name("tackroom.tour.pack")

    static var asked: Bool { Paths.standInHome() != nil && UserDefaults.standard.string(forKey: "motionTour") != nil }

    static func startIfAsked(_ model: AppModel) {
        let d = UserDefaults.standard
        guard ProcessInfo.processInfo.environment["TACKROOM_HOME"]?.isEmpty == false,
              let list = d.string(forKey: "motionTour"), !started else { return }
        started = true
        // `-tourDelay <seconds>` waits longer first, so start-up scans are over before timing.
        var at = d.object(forKey: "tourDelay") == nil ? 2.5 : d.double(forKey: "tourDelay")
        let start = at
        func later(_ wait: Double, _ work: @escaping @MainActor () -> Void) {
            at += wait
            DispatchQueue.main.asyncAfter(deadline: .now() + at) { work() }
        }
        var restoringDeletion = false
        for step in list.split(separator: ",") {
            switch step {
            case "walk":
                for _ in 0..<3 { later(0.75) { walk(model, by: 1) } }
                later(0.75) { walk(model, by: -3) }
                at += 0.6
            case "collapse":
                later(0.5) { model.toggleSidebarSection(.agents, all: false) }
                later(1.1) { model.toggleSidebarSection(.agents, all: false) }
                at += 0.8
            case "pack":
                // The first pack opening, then closing.
                for _ in 0..<2 {
                    later(0.9) {
                        if #available(macOS 14, *) { FrameMeter.shared.mark() }
                        NotificationCenter.default.post(name: togglePack, object: nil)
                    }
                }
                at += 0.7
            case "mouse":
                // Real clicks sent to the parked window: `-tourClicks "skill:420,402;page:100,450"` clicks
                // each point (from the top left); the name is only for the report. `-tourPace` sets the
                // seconds between clicks. Hover can't be sent this way: it follows the real pointer.
                let pace = d.object(forKey: "tourPace") == nil ? 0.6 : d.double(forKey: "tourPace")
                for part in (d.string(forKey: "tourClicks") ?? "").split(separator: ";") {
                    let pieces = part.split(separator: ":")
                    let xy = (pieces.last ?? "").split(separator: ",").compactMap { Double($0) }
                    guard pieces.count == 2, xy.count == 2 else { continue }
                    let kind = String(pieces[0]), point = CGPoint(x: xy[0], y: xy[1])
                    later(pace - 0.05) { pointer(.leftMouseDown, at: point) }
                    later(0.05) {
                        if #available(macOS 14, *) { FrameMeter.shared.mark(kind) }
                        pointer(.leftMouseUp, at: point)
                    }
                }
                at += 0.6
            case "palette":
                later(0.5) { model.paletteShown = true }
                later(1.3) { model.paletteShown = false }
                at += 0.6
            case "switch":
                // The shown skill's Codex switch, off and back on (managed skills only).
                later(0.5) { flip(model, on: false) }
                later(1.4) { flip(model, on: true) }
                at += 1.0
            case "scroll":
                // Each scrolling area down a long way and back, as a hand would.
                later(0.3) { scroll(by: 1400, over: 1.2) }
                at += 1.4
                later(0.3) { scroll(by: -1400, over: 1.2) }
                at += 1.4
            case "delete":
                later(0.5) {
                    let page = model.selection ?? .overview
                    if let name = model.shownSkill(in: page) { model.proposeDelete([name], in: page) }
                }
                later(1.6) {
                    if #available(macOS 14, *) { FrameMeter.shared.mark("delete") }
                    if let plan = model.proposal { model.confirmProposal(plan) }
                }
                at += 2.6
            case "undoDelete":
                later(0.3) {
                    guard Paths.isIsolatedStandInHome(model.home), model.toastUndoName == L("復原刪除") else { return }
                    restoringDeletion = true
                    model.performUndo()
                }
                later(1.2) {
                    guard restoringDeletion, Paths.isIsolatedStandInHome(model.home), let plan = model.proposal, plan.blocker == nil,
                          model.toastUndoName == nil else { return }
                    if case .undo = plan.op { model.confirmProposal(plan) }
                    else if model.undoBatchReview?.confirmation == plan { model.confirmProposal(plan) }
                }
                at += 2.6
            case "agentjump":
                // What clicking the shown skill's Codex icon in its row does.
                later(0.3) {
                    let page = model.selection ?? .overview
                    if let name = model.shownSkill(in: page) { RowAgentStack.open(DefaultAdapters.codex.id, skill: name, model: model) }
                }
            case "note":
                // The shown skill's note opening on its receipt, then written.
                later(0.4) {
                    let page = model.selection ?? .overview
                    if let name = model.shownSkill(in: page) { model.writeNote(for: name) }
                }
                later(1.2) {
                    let page = model.selection ?? .overview
                    if let name = model.shownSkill(in: page) {
                        model.noteDraft = d.string(forKey: "tourNote") ?? "配 figma-to-code 一起用"
                        model.finishNote(for: name)
                    }
                }
                at += 1.2
            case "dismiss":
                // The shown skill's first reminder set aside and back: the 需留意 count turns down, then up.
                for on in [true, false] {
                    later(1.0) {
                        let page = model.selection ?? .overview
                        guard let name = model.shownSkill(in: page), let group = model.singleGroup(named: name, in: page),
                              let issue = group.issues.first else { return }
                        model.setDismissed(group, issue, on)
                    }
                }
                at += 1.0
            case "spread":
                // The shown skill's row icons fanning out and closing, as when the pointer comes near.
                // `-tourMark open|close` times the frames after that half only.
                let mark = d.string(forKey: "tourMark")
                later(0.5) {
                    let page = model.selection ?? .overview
                    if #available(macOS 14, *), mark == "open" { FrameMeter.shared.mark() }
                    RowAgentDemo.shared.row = model.shownSkill(in: page)
                }
                later(1.0) {
                    if #available(macOS 14, *), mark == "close" { FrameMeter.shared.mark() }
                    RowAgentDemo.shared.row = nil
                }
                at += 1.2
            case "rest":
                // Holds still a few seconds, for capturing the parked window from outside.
                at += 4
            default: break
            }
        }
        if d.bool(forKey: "tourMeter") {
            guard #available(macOS 14, *) else {
                print("Frame timing requires macOS 14 or later.")
                exit(1)
            }
            FrameMeter.shared.run(from: start - 0.3, until: at + 0.5)
        }
        else if let dir = d.string(forKey: "tourFrames") { record(model, into: dir, until: at + 0.5) }
        else { DispatchQueue.main.asyncAfter(deadline: .now() + at + 1) { exit(0) } }
    }

    private static func flip(_ model: AppModel, on: Bool) {
        guard Paths.isIsolatedStandInHome(model.home) else { return }
        let page = model.selection ?? .overview
        guard let name = model.shownSkill(in: page), model.isManaged(name) else { return }
        let codex = DefaultAdapters.codex.id
        model.toggle(name, harness: codex, on: on, in: page)
        Task {
            while model.pendingToggle != nil { try? await Task.sleep(for: .milliseconds(20)) }
            guard let plan = model.proposal, plan.blocker == nil,
                  case .toggle(name, codex, on) = plan.op else { return }
            model.confirmProposal(plan)
        }
    }

    private static func pointer(_ type: NSEvent.EventType, at point: CGPoint) {
        guard let window = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true }),
              let event = NSEvent.mouseEvent(with: type, location: NSPoint(x: point.x, y: window.frame.height - point.y), modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                                             eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) else { return }
        window.sendEvent(event)
    }

    private static func walk(_ model: AppModel, by step: Int) {
        let page = model.selection ?? .overview
        let order = model.visibleGroups(in: page).filter { !$0.isHarnessOwned }.map(\.name)
        guard !order.isEmpty else { return }
        let current = model.shownSkill(in: page).flatMap { order.firstIndex(of: $0) } ?? 0
        if #available(macOS 14, *) { FrameMeter.shared.mark() }
        withAnimation(Theme.spring) { model.selectedSkill = order[min(max(current + step, 0), order.count - 1)] }
    }

    /// Moves every tall scrolling area by `distance` points, a little each frame.
    private static func scroll(by distance: CGFloat, over seconds: Double) {
        guard let root = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true })?.contentView else { return }
        var views: [NSScrollView] = []
        // `-tourScrollOnly list|detail` moves just the skill list or just the page beside it.
        let only = UserDefaults.standard.string(forKey: "tourScrollOnly")
        func collect(_ v: NSView) {
            if let s = v as? NSScrollView, let doc = s.documentView, doc.frame.height > s.contentSize.height + 200 {
                let x = s.convert(s.bounds, to: nil).midX
                let isList = x < root.bounds.width * 0.45
                if only == nil || (only == "list") == isList { views.append(s) }
            }
            v.subviews.forEach(collect)
        }
        collect(root)
        let steps = Int(seconds * 60)
        for i in 1...steps {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) / 60) {
                for s in views {
                    let clip = s.contentView
                    let maxY = max((s.documentView?.frame.height ?? 0) - clip.bounds.height, 0)
                    var origin = clip.bounds.origin
                    origin.y = min(max(origin.y + distance / CGFloat(steps), 0), maxY)
                    clip.scroll(to: origin)
                    s.reflectScrolledClipView(clip)
                }
            }
        }
    }

    private static func park() {
        for w in NSApp.windows where w.identifier?.rawValue.hasPrefix("main") == true {
            w.ignoresMouseEvents = true
            w.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
            if let screen = NSScreen.main { w.setFrameOrigin(NSPoint(x: screen.frame.minX + 40, y: screen.frame.minY + 40)) }
        }
    }

    /// Times each frame the window's screen draws; prints a summary and quits.
    @available(macOS 14, *)
    @MainActor final class FrameMeter: NSObject {
        static let shared = FrameMeter()
        private var link: CADisplayLink?
        private var last: CFTimeInterval = 0
        private var gaps: [Double] = []
        private var stamps: [CFTimeInterval] = []
        private var marks: [CFTimeInterval] = []
        /// What each mark was, and the main thread's work (ms) so far when it was made.
        private var kinds: [(kind: String, work: Double)] = []

        private static var work: Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e6 }

        /// Notes the moment of a switch, to report the slowest frame after each.
        func mark(_ kind: String = "switch") {
            guard link != nil else { return }
            marks.append(CACurrentMediaTime())
            kinds.append((kind, Self.work))
        }

        func run(from begin: Double, until end: Double) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { MotionTour.park() }
            DispatchQueue.main.asyncAfter(deadline: .now() + begin) {
                guard let view = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true })?.contentView else { return }
                let link = view.displayLink(target: self, selector: #selector(self.tick(_:)))
                link.add(to: .main, forMode: .common)
                self.link = link
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + end) { self.report() }
        }

        @objc private func tick(_ link: CADisplayLink) {
            if last > 0 { gaps.append((link.timestamp - last) * 1000); stamps.append(link.timestamp) }
            last = link.timestamp
        }

        private func report() {
            link?.invalidate()
            if let root = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true })?.contentView?.superview {
                // AppKit views in the window: each one adds to every frame's layout pass.
                var kinds: [String: Int] = [:]
                func walk(_ v: NSView) { kinds[String(describing: type(of: v)), default: 0] += 1; v.subviews.forEach(walk) }
                walk(root)
                print("appkit views", kinds.values.reduce(0, +))
            }
            let frame = 1000 / Double(NSScreen.main?.maximumFramesPerSecond ?? 60)
            let late = gaps.filter { $0 > frame * 1.5 }
            let dropped = late.reduce(0) { $0 + Int(($1 / frame).rounded()) - 1 }
            let sorted = gaps.sorted()
            func pct(_ p: Double) -> Double { sorted.isEmpty ? 0 : sorted[min(Int(Double(sorted.count) * p), sorted.count - 1)] }
            print(String(format: "frames %d  late %d  dropped %d  p50 %.1f ms  p95 %.1f ms  worst %.1f ms  (frame %.1f ms)",
                         gaps.count, late.count, dropped, pct(0.5), pct(0.95), sorted.last ?? 0, frame))
            if UserDefaults.standard.bool(forKey: "tourTrace") {
                // Each switch's late frames: when after it, and how long.
                for (i, m) in marks.enumerated() {
                    let next = i + 1 < marks.count ? marks[i + 1] : m + 1
                    let slow = zip(stamps, gaps).filter { $0.0 > m && $0.0 < next && $0.1 > frame * 1.5 }
                    print(kinds[i].kind, slow.map { String(format: "+%.0f:%.0f", ($0.0 - m) * 1000, $0.1) }.joined(separator: " "))
                }
            }
            if !marks.isEmpty {
                // The longest frame within half a second of each switch.
                let worst = marks.map { m in zip(stamps, gaps).filter { $0.0 > m && $0.0 < m + 0.5 }.map(\.1).max() ?? 0 }.sorted()
                print(String(format: "switches %d  slowest frame after a switch: median %.1f ms  mean %.1f ms",
                             worst.count, worst[worst.count / 2], worst.reduce(0, +) / Double(worst.count)))
                print(String(format: "main thread work from the first click: %.0f ms", Self.work - (kinds.first?.work ?? 0)))
                // By kind of click: the slowest frame, and the main thread's work until the next click.
                let ends = kinds.dropFirst().map(\.work) + [Self.work]
                for kind in Set(kinds.map(\.kind)).sorted() {
                    let of = kinds.indices.filter { kinds[$0].kind == kind }
                    let slow = of.map { i in zip(stamps, gaps).filter { $0.0 > marks[i] && $0.0 < marks[i] + 0.5 }.map(\.1).max() ?? 0 }.sorted()
                    let work = of.map { ends[$0] - kinds[$0].work }.sorted()
                    print(String(format: "  %@ ×%d  slowest frame: median %.1f ms  worst %.1f ms  work per click: median %.0f ms", kind, of.count,
                                 slow[slow.count / 2], slow.last ?? 0, work[work.count / 2]))
                }
            }
            fflush(stdout)
            exit(0)
        }
    }

    private static func record(_ model: AppModel, into dir: String, until end: Double) {
        // Animations only run on a screen: park the window behind the desktop picture.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { park() }
        var shots: [NSBitmapImageRep] = []
        var times: [String] = []
        let began = Date()
        func shoot() {
            guard let w = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true }),
                  let view = w.contentView?.superview ?? w.contentView else { return }
            // Fewer pixels than points keeps each shot quick enough for a smooth picture.
            // `-tourCrop x,y,w,h` (points from the top left) keeps only that part, so each shot is quicker.
            let d = UserDefaults.standard
            let scale = d.object(forKey: "tourScale") == nil ? 0.75 : d.double(forKey: "tourScale")
            var area = view.bounds
            if let crop = d.string(forKey: "tourCrop")?.split(separator: ",").compactMap({ Double($0) }), crop.count == 4 {
                area = CGRect(x: crop[0], y: view.isFlipped ? crop[1] : view.bounds.height - crop[1] - crop[3], width: crop[2], height: crop[3])
            }
            let size = area.size
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                             bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
            rep.size = size
            view.cacheDisplay(in: area, to: rep)
            shots.append(rep)
            times.append(String(format: "%.3f", Date().timeIntervalSince(began)))
            // Frames are kept raw until the end (encoding would slow the shots), so at most 600.
            if Date().timeIntervalSince(began) < end, shots.count < 600 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.015) { shoot() }
            } else {
                let url = URL(fileURLWithPath: dir)
                for (i, shot) in shots.enumerated() {
                    try? shot.representation(using: .png, properties: [:])?.write(to: url.appendingPathComponent(String(format: "f%04d.png", i)))
                }
                try? times.joined(separator: "\n").write(to: url.appendingPathComponent("times.txt"), atomically: true, encoding: .utf8)
                exit(0)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { shoot() }
    }
}
