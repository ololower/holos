import Foundation

/// Ідентифікатор застосунку й перехід зі старого. До 1.25 це був «local.holos»: він годився для власної збірки, а не
/// для поширення
enum Identity {
    static let id = "io.github.ololower.holos"
    static let legacy = "local.holos"
    static let migratedKey = "migratedFromLocalHolos"

    /// Копія для перевірок має інший CFBundleIdentifier і власні дані
    static var isOfficial: Bool { [nil, id].contains(Bundle.main.bundleIdentifier) }

    /// Налаштування лежать за ідентифікатором, тож після його зміни їх треба перенести. Викликати до першого
    /// звернення до них. Старі лишаються на місці.
    /// `persist` — false для команд без інтерфейсу: вони бачать старі значення, але переносить їх лише сам застосунок
    static func migrate(from old: [String: Any]?, to defaults: UserDefaults, domain: String, persist: Bool) {
        // Саме збережене: object(forKey:) бачить і типові значення
        let saved = defaults.persistentDomain(forName: domain) ?? [:]
        guard saved[migratedKey] == nil else { return }
        // Агент перезапуску в нового ідентифікатора свій
        let old = (old ?? [:]).filter { $0.key != "watchdogBuild" }
        guard persist else {
            defaults.register(defaults: old)
            return
        }
        for (key, value) in old where saved[key] == nil { defaults.set(value, forKey: key) }
        defaults.set(true, forKey: migratedKey)
    }

    static func migrate() {
        guard Bundle.main.bundleIdentifier == id else { return }
        let isCommand = CommandLine.arguments.dropFirst().contains { $0.hasPrefix("--") && $0 != Watchdog.afterCrashArgument }
        migrate(from: UserDefaults.standard.persistentDomain(forName: legacy), to: .standard, domain: id, persist: !isCommand)
    }
}
