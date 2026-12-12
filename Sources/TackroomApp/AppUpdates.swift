import Combine
import Sparkle
import Foundation
import TackroomKit

/// App 和 Skill 各自檢查更新。整個程序只持有一個 Sparkle 控制器。
@MainActor
final class AppUpdates: NSObject, ObservableObject, SPUUpdaterDelegate {
    private var controller: SPUStandardUpdaterController?
    private weak var model: AppModel?
    @Published private(set) var canCheck = false
    @Published private(set) var automatic = false
    var available: Bool { controller != nil }

    static func enabled(bundle: Bundle = .main, isolated: Bool, verifying: Bool) -> Bool {
        bundle.bundleURL.pathExtension == "app" && bundle.object(forInfoDictionaryKey: "SUFeedURL") != nil
            && (isolated ? verifying : bundle.bundleIdentifier == "local.tackroom.app")
    }

    func start(model: AppModel) {
        guard controller == nil, Self.enabled(isolated: Paths.standInHome() != nil,
            verifying: UserDefaults.standard.bool(forKey: "verifyAppUpdates")) else { return }
        self.model = model
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
        self.controller = controller
        controller.startUpdater()
        let updater = controller.updater
        updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheck)
        updater.publisher(for: \.automaticallyChecksForUpdates).assign(to: &$automatic)
    }

    func check() {
        guard let updater = controller?.updater, updater.canCheckForUpdates, model?.isWriting != true else { return }
        updater.checkForUpdates()
    }

    func setAutomatic(_ enabled: Bool) {
        controller?.updater.automaticallyChecksForUpdates = enabled
    }

    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
                 untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        Self.postponeIfWriting(model, installHandler)
    }

    static func postponeIfWriting(_ model: AppModel?, _ install: @escaping () -> Void) -> Bool {
        guard model?.isWriting == true else { return false }
        Task { @MainActor in
            while model?.isWriting == true {
                do { try await Task.sleep(for: .milliseconds(200)) }
                catch { return }
            }
            install()
        }
        return true
    }
}
