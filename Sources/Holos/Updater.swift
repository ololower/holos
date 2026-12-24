import Foundation
#if SPARKLE
import Sparkle
#endif

/// Оновлення готових збірок з GitHub Releases через Sparkle.
///
/// Адресу списку версій (SUFeedURL) додає лише scripts/release.sh. Збірка з коду її не має й сама не оновлюється:
/// інакше чужа збірка мовчки замінила б власну. Для неї є scripts/update.sh.
final class Updater: NSObject, ObservableObject {
    static let shared = Updater()

    /// Нова версія, про яку ще не сказали вікном: Holos живе в рядку меню, і вікно посеред роботи заважало б
    @Published private(set) var newVersion: String?
    /// Диктування триває — перезапускатися не можна
    var isBusy: () -> Bool = { false }
    /// Holos зараз замінять новою версією
    private(set) var isInstalling = false
    /// Перезапуск, відкладений до кінця диктування
    private var postponed: (() -> Void)?

    /// Копія для scripts/test-update.sh: не просить дозволів і ставить оновлення без запитань
    static let isTest = Bundle.main.object(forInfoDictionaryKey: "HolosUpdateTest") as? Bool ?? false

    /// true — перезапуск зачекає до resumePostponed
    func postpone(_ install: @escaping () -> Void) -> Bool {
        guard isBusy() else { return false }
        postponed = install
        return true
    }

    func resumePostponed() {
        guard let install = postponed, !isBusy() else { return }
        postponed = nil
        install()
    }

#if SPARKLE
    static let isAvailable = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil
    private lazy var controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: self)

    func start() {
        guard Self.isAvailable else { return }
        controller.startUpdater()
        if Self.isTest { controller.updater.checkForUpdatesInBackground() }
    }

    func check() { controller.checkForUpdates(nil) }

    var checksAutomatically: Bool {
        get { controller.updater.automaticallyChecksForUpdates }
        set {
            objectWillChange.send()
            controller.updater.automaticallyChecksForUpdates = newValue
        }
    }
#else
    static let isAvailable = false
    var checksAutomatically = false
    func start() {}
    func check() {}
#endif
}

#if SPARKLE
extension Updater: SPUUpdaterDelegate {
    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem, untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        postpone(installHandler)
    }

    func updaterWillRelaunchApplication(_ updater: SPUUpdater) { isInstalling = true }

    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem, immediateInstallationBlock: @escaping () -> Void) -> Bool {
        isInstalling = true
        guard Self.isTest else { return false }
        immediateInstallationBlock()
        return true
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        Log.app.notice("Є нова версія: \(item.displayVersionString, privacy: .public)")
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        isInstalling = false
        let error = error as NSError
        // «Нової версії немає» Sparkle теж вважає помилкою
        guard error.code != Int(SUError.noUpdateError.rawValue) else { return }
        Log.app.error("Оновлення: \(error.localizedDescription, privacy: .public) (\(error.code))")
    }
}

extension Updater: SPUStandardUserDriverDelegate {
    var supportsGentleScheduledUpdateReminders: Bool { true }

    /// Знайшлося саме — лише позначка й пункт у меню. Вікно відкриє користувач
    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool { false }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        if !handleShowingUpdate { newVersion = update.displayVersionString }
    }

    func standardUserDriverWillFinishUpdateSession() { newVersion = nil }
}
#endif
