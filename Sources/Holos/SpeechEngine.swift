import SwiftUI

/// Рушій розпізнавання. Описує себе сам: назву, свої моделі й опції. Застосунок знає лише цей протокол,
/// а вікно «Параметри моделі» (ModelSettingsView) малюється з опису.
///
/// Новий рушій: клас із цим протоколом і рядок у `SpeechEngines.all`. Більше ніде дописувати не треба.
///
/// Не потокобезпечний: екземпляр викликати з однієї послідовної черги.
protocol SpeechEngine: AnyObject {
    // MARK: Опис

    /// Стала назва для налаштувань, журналу й командного рядка — не змінювати
    static var id: String { get }
    static var name: String { get }
    /// Чим рушій особливий — підпис у вікні моделі
    static var summary: String { get }
    /// false — Holos зібрано без цього рушія
    static var isAvailable: Bool { get }
    /// Опції, які має саме цей рушій, у порядку показу
    static var options: [EngineOption] { get }

    // MARK: Моделі на диску

    /// Модель, якщо в налаштуваннях не вибрано іншої
    static var defaultModelPath: String { get }
    /// Де в UserDefaults лежить шлях до вибраної моделі
    static var modelPathKey: String { get }
    /// Файл чи тека за цим шляхом — справна модель цього рушія
    static func isModel(_ path: String) -> Bool
    static func installedModels() -> [String]
    static func title(forModel path: String) -> String
    /// Модель розуміє мову (код як у DictationLanguage)
    static func supports(language: String, model path: String) -> Bool
    /// Завантажена модель із цією мовою; nil — немає або рушієві це байдуже
    static func installedModel(for language: String) -> String?
    /// Власний вибір моделі рушія, наприклад каталог із завантаженням
    static var catalog: ModelCatalog? { get }

    // MARK: Робота

    init()
    func load(path: String) throws
    func unload()
    /// Перше розпізнавання після завантаження повільніше — проганяємо секунду тиші заздалегідь
    func warmUp()
    /// `language` — код мови або «auto»; `options` — значення опцій, які рушій сам оголосив
    func transcribe(_ input: [Float], language: String, options: EngineOptions) -> String
}

extension SpeechEngine {
    static var isAvailable: Bool { true }
    static var modelPathKey: String { "engine.\(id).modelPath" }
    static var catalog: ModelCatalog? { nil }
    static func supports(language: String, model path: String) -> Bool { true }
    static func installedModel(for language: String) -> String? { nil }

    /// Усе в теці моделей, що рушій упізнає; недокачане (.part) пропускається
    static func installedModels() -> [String] {
        let directory = Settings.modelsDirectory
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.sorted().filter { !$0.hasSuffix(".part") }
            .map { directory.appendingPathComponent($0).path }.filter(isModel)
    }
}

/// Рушій, досить швидкий, щоб показувати текст, поки триває запис. Викликати з тієї самої черги.
/// Щоб це можна було ввімкнути, в `options` має бути `.livePreview`.
protocol LivePreviewEngine: SpeechEngine {
    /// Перед кожним новим записом
    func resetPreview()
    /// Чернетка всього записаного досі (`samples` — від початку запису). `cancelled` перевіряється
    /// якомога частіше: непотрібна чернетка не має затримувати фінальне розпізнавання в тій самій черзі
    func preview(_ samples: [Float], language: String, options: EngineOptions, cancelled: @escaping () -> Bool) -> String
}

/// Єдиний список рушіїв. Порядок — як у списку моделей; перший — типовий
enum SpeechEngines {
    static let all: [SpeechEngine.Type] = [TinyASREngine.self, ParakeetEngine.self, Transcriber.self]
    static var available: [SpeechEngine.Type] { all.filter { $0.isAvailable } }

    static var standard: SpeechEngine.Type { available[0] }

    static func named(_ id: String?) -> SpeechEngine.Type? { all.first { $0.id == id } }
}

/// Власне вікно рушія для вибору моделі. `view` отримує дію, яка його закриває
struct ModelCatalog {
    /// Підпис рядка у вікні моделі: «Мовний пакет»
    let title: String
    let view: (_ close: @escaping () -> Void) -> AnyView
}

// MARK: - Опції

/// Опція рушія. Значення в кожного рушія своє, навіть якщо опція спільна
struct EngineOption: Identifiable {
    enum Control {
        case toggle(default: Bool)
        /// Багаторядкове поле, типово порожнє
        case text(placeholder: String)
    }

    let id: String
    let title: String
    let note: String
    let control: Control
    /// Ключ UserDefaults, під яким опція була до 1.13: з нього береться значення, поки нового немає
    var legacyKey: String?
}

/// Опції, які виконує сам застосунок, а не рушій. Рушій лише оголошує, що вони для нього мають сенс
extension EngineOption {
    static let warmUp = EngineOption(
        id: "warmUp", title: "Прогрівати після запуску",
        note: "Перше диктування після оновлення чи перезавантаження Mac не чекає на підготовку моделі.",
        control: .toggle(default: false), legacyKey: "experimentalWarmUp")

    static let livePreview = EngineOption(
        id: "livePreview", title: "Текст під час диктування",
        note: "Видно слова, які модель уже почула. Вставляється текст, розпізнаний з усього запису, тож точність та сама.",
        control: .toggle(default: false), legacyKey: "experimentalLivePreview")
}

/// Значення опцій одного рушія. Чого тут немає — те типове
struct EngineOptions: Equatable {
    var toggles: [String: Bool] = [:]
    var texts: [String: String] = [:]

    func isOn(_ option: EngineOption) -> Bool {
        if let value = toggles[option.id] { return value }
        if case .toggle(let standard) = option.control { return standard }
        return false
    }

    func text(_ option: EngineOption) -> String { texts[option.id] ?? "" }

    static func load(for engine: SpeechEngine.Type, from defaults: UserDefaults) -> EngineOptions {
        var result = EngineOptions()
        for option in engine.options {
            let stored = defaults.object(forKey: key(option.id, engine)) ?? option.legacyKey.flatMap(defaults.object)
            switch option.control {
            case .toggle: result.toggles[option.id] = stored as? Bool
            case .text: result.texts[option.id] = stored as? String
            }
        }
        return result
    }

    func save(for engine: SpeechEngine.Type, to defaults: UserDefaults) {
        for (id, value) in toggles { defaults.set(value, forKey: Self.key(id, engine)) }
        for (id, value) in texts { defaults.set(value, forKey: Self.key(id, engine)) }
    }

    private static func key(_ option: String, _ engine: SpeechEngine.Type) -> String { "engine.\(engine.id).\(option)" }
}

// MARK: - Моделі

/// Модель розпізнавання на диску — для списку на вкладці «Розпізнавання»
struct InstalledModel: Identifiable {
    let path: String
    let engine: SpeechEngine.Type

    var id: String { path }
    var title: String { engine.title(forModel: path) }

    static func scan() -> [InstalledModel] {
        SpeechEngines.available.flatMap { engine in
            engine.installedModels().map { InstalledModel(path: $0, engine: engine) }
        }
    }
}
