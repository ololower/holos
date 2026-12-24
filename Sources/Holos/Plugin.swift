import SwiftUI

/// Можливість, яку вмикають і вимикають цілою: дії в капсулі, обробка розпізнаного тексту, власний розділ
/// налаштувань. Увімкнули — з'являється все разом, вимкнули — усе разом зникає; дані лишаються.
///
/// Новий плагін: клас із цим протоколом і рядок у `PluginManager.all`. Більше ніде дописувати не треба.
protocol Plugin: AnyObject {
    static var info: PluginInfo { get }
    /// Викликається, коли плагін уперше вмикають. Вимкнений із самого початку не створюється
    init(storage: PluginStorage)
    /// Дії в меню капсули
    var actions: [EditorAction] { get }
    /// Обробка розпізнаного тексту, і чернетки під час запису теж. Беруть її на початку диктування, а викликають
    /// у фоні, тож замикання має тримати власну копію даних
    var textProcessor: ((String) -> String)? { get }
    /// Назви, які під час вставки лишаються з великої літери й посеред речення
    var names: [String] { get }
    /// Розділ у вікні налаштувань; nil — налаштовувати нічого
    var settings: AnyView? { get }
}

extension Plugin {
    var info: PluginInfo { Self.info }
    var actions: [EditorAction] { [] }
    var textProcessor: ((String) -> String)? { nil }
    var names: [String] { [] }
    var settings: AnyView? { nil }
}

struct PluginInfo {
    /// Стала назва для сховища — не змінювати
    let id: String
    let name: String
    /// Що робить, одним реченням
    let summary: String
    /// SF Symbol і колір плитки
    let symbol: String
    let color: Color
}

/// Власні дані плагіна. Вимкнення їх не чіпає
struct PluginStorage {
    let id: String
    let defaults: UserDefaults

    func load<Value: Decodable>(_ type: Value.Type, _ key: String) -> Value? {
        defaults.data(forKey: name(key)).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    func save(_ value: some Encodable, _ key: String) {
        defaults.set(try? JSONEncoder().encode(value), forKey: name(key))
    }

    private func name(_ key: String) -> String { "plugin.\(id).\(key)" }
}

/// Увімкнені плагіни. Решта Holos звертається лише сюди й не знає, які саме вони
final class PluginManager: ObservableObject {
    static let all: [Plugin.Type] = [ReplacementsPlugin.self]
    static let shared = PluginManager(all, defaults: .standard)

    let types: [Plugin.Type]
    /// Замикання, а не \.info: на шляху до статичної властивості протоколу падає компілятор Swift 6.4
    var infos: [PluginInfo] { types.map { $0.info } }
    /// У порядку `types`
    @Published private(set) var active: [Plugin] = []
    private let defaults: UserDefaults
    /// Створені раз лишаються: журнал скасування ⌘Z посилається на них
    private var created: [String: Plugin] = [:]
    /// Пишемо вимкнені, а не ввімкнені: новий плагін після оновлення діє одразу
    private static let disabledKey = "disabledPlugins"

    init(_ types: [Plugin.Type], defaults: UserDefaults) {
        self.types = types
        self.defaults = defaults
        refresh()
    }

    func isEnabled(_ id: String) -> Bool { !(defaults.stringArray(forKey: Self.disabledKey) ?? []).contains(id) }

    func setEnabled(_ enabled: Bool, _ id: String) {
        var disabled = Set(defaults.stringArray(forKey: Self.disabledKey) ?? [])
        if enabled { disabled.remove(id) } else { disabled.insert(id) }
        defaults.set(disabled.sorted(), forKey: Self.disabledKey)
        refresh()
    }

    private func refresh() {
        active = types.filter { isEnabled($0.info.id) }.map { type in
            if let plugin = created[type.info.id] { return plugin }
            let plugin = type.init(storage: PluginStorage(id: type.info.id, defaults: defaults))
            created[type.info.id] = plugin
            return plugin
        }
    }

    /// Увімкнений плагін цього типу
    func plugin<P: Plugin>(_ type: P.Type) -> P? { active.lazy.compactMap { $0 as? P }.first }
    func plugin(_ id: String) -> Plugin? { active.first { $0.info.id == id } }

    var actions: [EditorAction] { active.flatMap(\.actions) }
    var names: [String] { active.flatMap(\.names) }

    /// Обробка всіх увімкнених плагінів по черзі, зі станом на зараз
    var textProcessor: (String) -> String {
        let steps = active.compactMap { $0.textProcessor }
        return { text in steps.reduce(text) { $1($0) } }
    }
}

/// Розділ «Плагіни» в налаштуваннях
struct PluginsPane: View {
    @ObservedObject var plugins = PluginManager.shared

    var body: some View {
        Form {
            Section {
                ForEach(plugins.infos, id: \.id) { info in
                    Toggle(isOn: Binding(get: { plugins.isEnabled(info.id) }, set: { plugins.setEnabled($0, info.id) })) {
                        HStack(spacing: 10) {
                            SidebarIcon(symbol: info.symbol, color: info.color)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(info.name)
                                Text(info.summary).font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .toggleStyle(.switch)
                }
            } footer: {
                Footnote("Вимкнений плагін не діє, а його розділ і дії зникають. Дані лишаються і повернуться, коли ввімкнете знову.")
            }
        }
        .formStyle(.grouped)
    }
}
