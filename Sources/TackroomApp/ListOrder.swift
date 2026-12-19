import SwiftUI
import TackroomKit

extension SkillSort {
    var title: String {
        switch self {
        case .smart: L("預設排序")
        case .name: L("名稱")
        case .installed: L("加入時間")
        case .modified: L("修改時間")
        case .usage: L("使用次數")
        }
    }

    /// The two directions, as the menu shows them: (normal, reversed).
    var directions: (String, String)? {
        switch self {
        case .smart: nil
        case .name: (L("A 至 Z"), L("Z 至 A"))
        case .installed, .modified: (L("由新至舊"), L("由舊至新"))
        case .usage: (L("由多至少"), L("由少至多"))
        }
    }
}

struct SpotlightInstallation {
    let projectID: UUID?
    let entry: LockEntry
    let copy: SkillCopy

    func matches(_ group: SkillGroup) -> Bool {
        guard group.projectOwner?.project.id == projectID, let current = group.managementEntry else { return false }
        return entry.installationID.map { $0 == current.installationID } ?? (entry == current)
    }
}

extension AppModel {
    /// The lock date is shared by every page showing this installation.
    func addedDate(of group: SkillGroup) -> Date? {
        guard let stamp = group.managementEntry?.installedAt else { return updatedDate(of: group) }
        if let cached = installedDates[stamp] { return cached }
        let date = installDateFormatter.date(from: stamp)
        installedDates[stamp] = .some(date)
        return date
    }

    var displayedSort: SkillSort { skillSort == .usage && !usageCounting ? .smart : skillSort }

    func orderedSkills(_ groups: [SkillGroup]) -> [SkillGroup] {
        let sort = displayedSort
        let pinIndices = Dictionary(pins.names.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
        return groups.map { group in
            (group, SkillOrder(name: group.name, pinIndex: pinIndices[group.name], usageCount: (sort == .smart || sort == .usage) ? knownUsage(of: group) : nil,
                               addedDate: sort == .installed ? addedDate(of: group) : nil,
                               modifiedDate: sort == .modified ? updatedDate(of: group) : nil))
        }.sorted { $0.1.precedes($1.1, sort: sort, reversed: sortReversed) }.map(\.0)
    }

    /// Wait out older scans before refreshing the completed write. Interactions
    /// since confirmation cancel only presentation, even if the write was still running.
    func refreshAfterInstalling(_ plans: [Plan], interaction: UInt64) async {
        let installs = plans.compactMap(\.installedSkills)
        guard !installs.isEmpty else { await refresh(); return }
        while isScanning {
            do { try await Task.sleep(for: .milliseconds(50)) }
            catch { return }
        }
        guard interactionStamp == interaction else { await refresh(); return }

        let targets = installs.compactMap(\.project)
        let project = targets.first { selection == .project($0.id) } ?? targets.first
        let temporaryProject = project.flatMap { target in
            projects.contains(where: { $0.id == target.id }) ? nil : target
        }
        if let temporaryProject { installSpotlightProject = temporaryProject }
        await refresh()
        if interactionStamp == interaction {
            let globalNames = Set(installs.filter { $0.project == nil }.flatMap(\.names))
            let projectNames = Set(installs.filter { $0.project != nil && $0.project?.id == project?.id }.flatMap(\.names))
            spotlightInstalled(globalNames, projectNames: projectNames, project: project?.id)
        }
        // An unregistered project is only kept while its temporary page is open.
        if let temporaryProject, selection != .project(temporaryProject.id), installSpotlightProject?.id == temporaryProject.id {
            installSpotlightProject = nil
            if !projects.contains(where: { $0.id == temporaryProject.id }) {
                projectScans[temporaryProject.id] = nil
            }
        }
    }

    func spotlightInstalled(_ globalNames: Set<String>, projectNames: Set<String>, project: UUID?) {
        let store = operations.store
        func present(on page: SidebarItem) -> [String: SpotlightInstallation] {
            var found: [String: SpotlightInstallation] = [:]
            for group in groups(for: page, search: false) where !group.isHarnessOwned {
                if let project, projectNames.contains(group.name),
                   let placement = group.placements.first(where: { self.projectReceipts.owner(of: $0)?.project.id == project }),
                   let owner = projectReceipts.owner(of: placement) {
                    found[group.name] = SpotlightInstallation(projectID: project, entry: owner.entry, copy: placement.copy)
                    continue
                }
                guard globalNames.contains(group.name), let entry = lock.skills[group.name],
                      let copy = storedCopies[group.name], !(page.isProject && (group.hasProjectCopy || group.projectOwner != nil)),
                      page == .overview || group.stored != nil
                        || group.placements.contains(where: { store.managesGlobalCopy($0, entry: entry) }) else { continue }
                found[group.name] = SpotlightInstallation(projectID: nil, entry: entry, copy: copy)
            }
            return found
        }

        let current = project.map(SidebarItem.project) ?? selection ?? .overview
        let shown = present(on: current)
        let page: SidebarItem = project == nil && Set(shown.keys) != globalNames ? .overview : current
        let installations = page == current ? shown : present(on: page)
        spotlight(Set(installations.keys), on: page, installations: installations)
    }

    func spotlight(_ visibleNames: Set<String>, on page: SidebarItem, installations: [String: SpotlightInstallation] = [:]) {
        guard !visibleNames.isEmpty else { return }

        searchText = ""
        listFilter = .all
        manageFilter = .all
        selectedSkills = []
        selectedDoc = nil
        if (selection ?? .overview) != page { selection = page }
        if page == .overview, welcomeShown { closeWelcome() }
        spotlightInstallations = installations
        let first = visibleGroups(in: page).first { visibleNames.contains($0.name) }?.name

        // Publish the set in its animation before signalling the scroll.
        withAnimation(.tackroomSmooth(duration: Spot.t(0.6))) { spotlight = visibleNames }
        spotlightID += 1
        let id = spotlightID
        let interaction = interactionStamp
        // Page and filter changes reset selection as the view updates.
        DispatchQueue.main.async { [page] in
            guard self.spotlightID == id, self.interactionStamp == interaction,
                  !self.spotlight.isEmpty, (self.selection ?? .overview) == page else { return }
            withAnimation(Theme.spring) { self.selectedSkill = first }
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(Spot.t(Theme.reduceMotion ? 1.6 : 2.8)))
            if spotlightID == id { endSpotlight() }
        }
    }

    func endSpotlight(immediately: Bool = false) {
        guard !spotlight.isEmpty else { return }
        withAnimation(immediately ? nil : .tackroomSmooth(duration: Spot.t(0.9))) { spotlight = [] }
    }
}

/// The spotlight's timing; a screen check can slow it down to record it frame by frame.
enum Spot {
    @MainActor static var slow: Double = 1
    @MainActor static func t(_ seconds: Double) -> Double {
        ProcessInfo.processInfo.environment["TACKROOM_HOME"]?.isEmpty == false ? seconds * slow : seconds
    }
}

/// A new row stands forward; the rest of the list steps back.
struct SpotlightRow: ViewModifier {
    let lit: Bool
    let active: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        content
            .opacity(active && !lit ? 0.32 : 1)
            .saturation(active && !lit ? 0.15 : 1)
            .background {
                if lit && active {
                    shape.fill(Theme.brand.opacity(0.07))
                        .shadow(color: Theme.brand.opacity(0.16), radius: 14, y: 5)
                        .transition(.opacity)
                }
            }
            .overlay {
                // Over the selection card too, so every new row reads the same.
                if lit && active {
                    shape.fill(Theme.brand.opacity(0.05))
                        .overlay(shape.strokeBorder(Theme.brand.opacity(0.45), lineWidth: 1))
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .scaleEffect(lit && active && !Theme.reduceMotion ? 1.012 : 1)
    }
}

/// The list's order, beside the search field.
struct SortButton: View {
    @EnvironmentObject private var query: SkillQuery
    @EnvironmentObject private var model: AppModel
    var mockOpen = false

    var body: some View {
        let fixedOrder = query.listFilter == .attention
        let sort = model.displayedSort
        let custom = !fixedOrder && sort != .smart
        let choice = Binding(get: { model.displayedSort }, set: {
            if $0 != .usage || model.usageCounting { model.skillSort = $0 }
        }).animation(Theme.spring)
        Menu {
            Picker(L("排序方式"), selection: choice) {
                ForEach(SkillSort.allCases.filter { $0 != .usage || model.usageCounting }) {
                    Text($0.title).tag($0)
                }
            }
            .pickerStyle(.inline)
            if !model.usageCounting {
                Button(SkillSort.usage.title) {}.disabled(true)
            }
            if let d = model.displayedSort.directions {
                Picker(L("順序"), selection: $model.sortReversed.animation(Theme.spring)) {
                    Text(d.0).tag(false)
                    Text(d.1).tag(true)
                }
                .pickerStyle(.inline)
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down")
                .font(.system(size: 12.5))
                .foregroundStyle(custom ? Theme.brand : Theme.ink2)
                .frame(width: 32, height: 32)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(custom ? Theme.brand.opacity(0.10) : Theme.soft))
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .menuStyle(.button)
        .buttonStyle(MenuButton())
        .menuIndicator(.hidden)
        .fixedSize()
        .hoverWash(RoundedRectangle(cornerRadius: 10, style: .continuous), color: fixedOrder ? .clear : Theme.tint)
        .disabled(fixedOrder)
        .opacity(fixedOrder ? 0.45 : 1)
        .controlHint(fixedOrder ? L("需留意依處理優先順序排列。")
                     : L("排序方式：\(model.displayedSort.title)。已釘選的 skill 一律置於最上方。"), id: "list.sort", wash: false)
        .accessibilityLabel(L("排序方式"))
        .overlay(alignment: .topTrailing) { if mockOpen && !fixedOrder { MockSortMenu().offset(x: 0, y: 38).fixedSize() } }
        .zIndex(2)
    }
}

/// A still picture of the sort menu, since an open menu can't be captured off screen.
private struct MockSortMenu: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            heading(L("排序方式"))
            ForEach(SkillSort.allCases) { option in
                item(option.title, on: model.displayedSort == option)
                    .opacity(option == .usage && !model.usageCounting ? 0.45 : 1)
            }
            if let d = model.displayedSort.directions {
                Divider().padding(.vertical, 5).padding(.horizontal, 10)
                heading(L("順序"))
                item(d.0, on: !model.sortReversed)
                item(d.1, on: model.sortReversed)
            }
        }
        .padding(.vertical, 5)
        .frame(width: 168, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.regularMaterial)
            .shadow(color: .black.opacity(0.18), radius: 16, y: 8))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.hair, lineWidth: 0.5))
    }

    private func heading(_ t: String) -> some View {
        Text(t).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.ink3)
            .padding(.horizontal, 12).frame(height: 22, alignment: .leading)
    }

    private func item(_ t: String, on: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)).opacity(on ? 1 : 0)
            Text(t).font(.system(size: 13))
        }
        .foregroundStyle(Theme.ink)
        .padding(.horizontal, 10).frame(height: 24, alignment: .leading)
    }
}

enum SpotlightDemo {
    @MainActor private static var started: Set<ObjectIdentifier> = []
    @MainActor private static var recording = false

    /// Screen check in a stand-in home: `-mockSpotlight a,b` lights those skills
    /// after `-spotlightDelay` seconds; `-spotlightFrames <folder>` saves the
    /// window every 1/30 s to make a moving picture of it.
    @MainActor static func startIfAsked(_ model: AppModel) {
        let d = UserDefaults.standard
        guard ProcessInfo.processInfo.environment["TACKROOM_HOME"]?.isEmpty == false,
              let list = d.string(forKey: "mockSpotlight") else { return }
        guard started.insert(ObjectIdentifier(model)).inserted else { return }
        let names = list.split(separator: ",").map(String.init)
        Spot.slow = max(d.double(forKey: "spotlightSlow"), 1)
        let delay = max(d.double(forKey: "spotlightDelay"), 3)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            let candidates = Set(names)
            @MainActor func visible(on page: SidebarItem) -> Set<String> {
                Set(model.groups(for: page, search: false).filter { !$0.isHarnessOwned }.map(\.name)).intersection(candidates)
            }
            let page = model.selection ?? .overview
            let current = visible(on: page)
            if current == candidates { model.spotlight(current, on: page) }
            else { model.spotlight(visible(on: .overview), on: .overview) }
        }
        guard let dir = d.string(forKey: "spotlightFrames"), !recording else { return }
        recording = true
        // Animations only run on a screen: park the window behind the desktop
        // picture instead of off screen, out of sight and out of the pointer's way.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            for w in NSApp.windows where w.identifier?.rawValue.hasPrefix("main") == true {
                w.ignoresMouseEvents = true
                w.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
                if let screen = NSScreen.main { w.setFrameOrigin(NSPoint(x: screen.frame.minX + 40, y: screen.frame.minY + 40)) }
            }
        }
        var times: [String] = []
        var shots: [NSBitmapImageRep] = []
        let began = Date()
        // One shot, then a pause so SwiftUI can draw the next state; the real
        // time of each shot is written down for the moving picture's timing.
        func shoot() {
            guard let w = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true }),
                  let view = w.contentView?.superview ?? w.contentView else { return }
            let x = model.columns.sidebarWidth + 8
            let rect = NSRect(x: x, y: 0, width: min(model.columns.listWidth, view.bounds.width - x), height: view.bounds.height)
            let scale: CGFloat = 1.25
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(rect.width * scale), pixelsHigh: Int(rect.height * scale),
                                             bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
            rep.size = rect.size
            view.cacheDisplay(in: rect, to: rep)
            shots.append(rep)
            times.append(String(format: "%.3f", Date().timeIntervalSince(began)))
            if Date().timeIntervalSince(began) < delay + 4.6 * Spot.slow {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.012) { shoot() }
            } else {
                // Written only at the end, so saving doesn't slow the shots down.
                let url = URL(fileURLWithPath: dir)
                for (i, shot) in shots.enumerated() {
                    try? shot.representation(using: .png, properties: [:])?.write(to: url.appendingPathComponent(String(format: "f%04d.png", i)))
                }
                try? times.joined(separator: "\n").write(to: url.appendingPathComponent("times.txt"), atomically: true, encoding: .utf8)
                exit(0)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay - 0.6) { shoot() }
    }
}
