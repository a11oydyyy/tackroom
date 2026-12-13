import Foundation
import CoreServices
import TackroomKit

/// Watch an existing directory even when a requested root or file is missing.
/// Filter its events to the requested paths.
final class FolderWatcher {
    enum Change: Sendable { case files, history }

    struct Locations: Equatable {
        var history: String?
        var anchors = Set<String>()
        var targets = Set<String>()

        static func resolve(_ globalPaths: Set<String>, projectRoots: Set<String> = [], home: URL = Paths.home) -> Self {
            var locations = Self()
            let fm = FileManager.default
            let requestedHome = home.standardizedFileURL.path
            let homePath = Paths.realpath(requestedHome) ?? requestedHome
            let homePrefix = homePath == "/" ? "/" : homePath + "/"

            func insert(_ target: URL, in directory: String, global: Bool) {
                guard directory != "/" else { return }
                if global {
                    // Never the home folder or above: a file right in home (~/.claude.json, which
                    // Claude Code rewrites all the time) would stream every write in home.
                    let atOrAboveHome = directory == homePath || homePrefix.hasPrefix(directory + "/")
                    guard !atOrAboveHome else { return }
                }
                locations.anchors.insert(directory)
                locations.targets.insert(target.path)
            }

            func add(_ requested: URL, suffix: [String] = [], global: Bool) {
                var anchor = requested
                var missing = Array(suffix.reversed())
                var isDirectory: ObjCBool = false
                while anchor.path != "/", !fm.fileExists(atPath: anchor.path, isDirectory: &isDirectory) {
                    missing.append(anchor.lastPathComponent)
                    anchor.deleteLastPathComponent()
                }
                guard anchor.path != "/" else { return }
                let resolved = URL(fileURLWithPath: Paths.realpath(anchor.path) ?? anchor.path)
                let directory = isDirectory.boolValue ? resolved.path : resolved.deletingLastPathComponent().path
                if !global || missing.isEmpty || directory.hasPrefix(homePrefix) {
                    let target = missing.reversed().reduce(resolved) { $0.appendingPathComponent($1) }
                    insert(target, in: directory, global: global)
                }

                // Watch the links themselves so replacing an intermediate link triggers a rescan.
                var link = requested
                while link.path != "/" {
                    if global, link.path == requestedHome || link.path == homePath { break }
                    let parent = link.deletingLastPathComponent()
                    if (try? fm.destinationOfSymbolicLink(atPath: link.path)) != nil,
                       let linkParent = Paths.realpath(parent.path) {
                        let target = URL(fileURLWithPath: linkParent).appendingPathComponent(link.lastPathComponent)
                        insert(target, in: linkParent, global: global)
                    }
                    link = parent
                }
            }
            for path in globalPaths {
                let url = URL(fileURLWithPath: path).standardizedFileURL
                let components = url.pathComponents
                if let wildcard = components.firstIndex(of: "*") {
                    let prefix = URL(fileURLWithPath: NSString.path(withComponents: Array(components[..<wildcard])))
                    // Match future plugins too, while resolving today's matches for symlinks.
                    add(prefix, suffix: Array(components[wildcard...]), global: true)
                    for match in Paths.glob(url.path) { add(URL(fileURLWithPath: match), global: true) }
                } else {
                    add(url, global: true)
                }
            }
            for root in projectRoots { add(URL(fileURLWithPath: root).standardizedFileURL, global: false) }
            return locations
        }

        func matches(_ path: String, flags: UInt32) -> Bool {
            if flags & UInt32(kFSEventStreamEventFlagRootChanged | kFSEventStreamEventFlagMustScanSubDirs) != 0 {
                return true
            }
            let ancestorChanged = flags & UInt32(kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved
                | kFSEventStreamEventFlagItemRenamed) != 0
            return targets.contains { target in
                if !target.contains("*") {
                    return target == path || path.hasPrefix(target + "/") || (ancestorChanged && target.hasPrefix(path + "/"))
                }
                let pattern = target.split(separator: "/")
                let event = path.split(separator: "/")
                guard !event.isEmpty, event.count >= pattern.count || ancestorChanged else { return false }
                return zip(pattern, event).allSatisfy { $0 == $1 || ($0 == "*" && !$1.hasPrefix(".")) }
            }
        }
    }

    private final class Subscription {
        let locations: Locations
        let onChange: @Sendable (Change) -> Void
        init(locations: Locations, onChange: @escaping @Sendable (Change) -> Void) {
            self.locations = locations
            self.onChange = onChange
        }
    }

    private var locations = Locations()
    /// After a `watch` that returned true: the subscription could not replay
    /// from `since` (none given, or a folder on a volume without event
    /// history), so the caller should look at the folders once itself.
    private(set) var needsCatchUp = false

    private static func lacksHistory(_ path: String) -> Bool {
        var info = stat()
        guard stat(path, &info) == 0 else { return true }
        return FSEventsCopyUUIDForDevice(info.st_dev) == nil
    }
    private var stream: FSEventStreamRef?
    private let onChange: @Sendable (Change) -> Void

    private let ignoreSelf: Bool

    init(onChange: @escaping @Sendable () -> Void) {
        ignoreSelf = false
        self.onChange = { _ in onChange() }
    }

    init(externalChanges: @escaping @Sendable (Change) -> Void) {
        ignoreSelf = true
        self.onChange = externalChanges
    }

    /// Returns true when the subscription changed.
    func watch(_ globalPaths: [String], projectRoots: Set<String>, home: URL = Paths.home) -> Bool {
        watch(Locations.resolve(Set(globalPaths), projectRoots: projectRoots, home: home))
    }

    /// The same, with locations already resolved (resolving reads the disk, so
    /// the app does it off the main thread). `since` replays what changed after
    /// that event (the start of the last scan), so a new subscription misses
    /// nothing and needs no catch-up scan of its own.
    func watch(_ next: Locations, since: FSEventStreamEventId? = nil) -> Bool {
        guard next != locations else { return false }
        stop()
        guard !next.anchors.isEmpty else { return false }
        let subscription = Subscription(locations: next, onChange: onChange)
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(subscription).toOpaque(),
            retain: { pointer in
                _ = Unmanaged<Subscription>.fromOpaque(pointer!).retain()
                return pointer
            },
            release: { pointer in Unmanaged<Subscription>.fromOpaque(pointer!).release() }, copyDescription: nil)
        let flags = kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents
            | kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagNoDefer
            | (ignoreSelf ? kFSEventStreamCreateFlagIgnoreSelf : 0)
        let startEvent = since ?? FSEventsGetCurrentEventId()
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let sub = Unmanaged<Subscription>.fromOpaque(info).takeUnretainedValue()
            let list = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as NSArray
            var historyChanged = false
            for index in 0..<count {
                // The marker that the replay is over, not a change: it used to set off a
                // full rescan each time the subscription moved (each skill shown).
                if flags[index] & UInt32(kFSEventStreamEventFlagHistoryDone) != 0 { continue }
                if let path = list[index] as? String, sub.locations.matches(path, flags: flags[index]) {
                    if let history = sub.locations.history, path.hasPrefix(history + "/"),
                       flags[index] & UInt32(kFSEventStreamEventFlagRootChanged | kFSEventStreamEventFlagMustScanSubDirs) == 0 {
                        historyChanged = true
                        continue
                    }
                    sub.onChange(.files)
                    return
                }
            }
            if historyChanged { sub.onChange(.history) }
        }
        let newStream = withExtendedLifetime(subscription) {
            FSEventStreamCreate(nil, callback, &context, Array(next.anchors) as CFArray, startEvent, 0.5,
                                FSEventStreamCreateFlags(flags))
        }
        guard let stream = newStream else { return false }
        FSEventStreamSetDispatchQueue(stream, DispatchQueue.main)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return false
        }
        self.stream = stream
        locations = next
        // A volume that keeps no event history can't replay what changed before now.
        needsCatchUp = since == nil || next.anchors.contains { Self.lacksHistory($0) }
        return true
    }

    private func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
        needsCatchUp = false
        locations = Locations()
    }

    deinit { stop() }
}
