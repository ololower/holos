import AppKit
import Combine

enum TriggerKey: String, CaseIterable, Identifiable {
    /// Система сама щось робить після натискання 🌐 (емодзі, мова, диктовка). 0 — «Нічого не робити»
    static var globeKeyBusy: Bool {
        let domain = "com.apple.HIToolbox" as CFString
        CFPreferencesAppSynchronize(domain)
        return (CFPreferencesCopyAppValue("AppleFnUsageType" as CFString, domain) as? Int) != 0
    }

    case rightOption, rightCommand, rightControl, fn

    var id: String { rawValue }

    var title: String {
        switch self {
        case .rightOption: return "Правий ⌥ Option"
        case .rightCommand: return "Правий ⌘ Command"
        case .rightControl: return "Правий ⌃ Control"
        case .fn: return "fn / 🌐"
        }
    }

    var shortTitle: String {
        switch self {
        case .rightOption: return "правий ⌥"
        case .rightCommand: return "правий ⌘"
        case .rightControl: return "правий ⌃"
        case .fn: return "fn"
        }
    }

    var keyCode: UInt16 {
        switch self {
        case .rightOption: return 61
        case .rightCommand: return 54
        case .rightControl: return 62
        case .fn: return 63
        }
    }

    // Біти конкретної (правої) клавіші з IOKit: NX_DEVICERALTKEYMASK тощо
    func isPressed(_ flags: NSEvent.ModifierFlags) -> Bool {
        switch self {
        case .rightOption: return flags.rawValue & 0x40 != 0
        case .rightCommand: return flags.rawValue & 0x10 != 0
        case .rightControl: return flags.rawValue & 0x2000 != 0
        case .fn: return flags.contains(.function)
        }
    }
}

final class Settings: ObservableObject {
    static let shared = Settings()

    static var supportDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Holos", isDirectory: true)
    }

    static var modelsDirectory: URL {
        supportDirectory.appendingPathComponent("models", isDirectory: true)
    }

    private let defaults = UserDefaults.standard

    @Published var triggerKey: TriggerKey {
        didSet { defaults.set(triggerKey.rawValue, forKey: "triggerKey") }
    }

    /// Код мови whisper («uk», «en», …) або «auto»
    @Published var language: String {
        didSet { defaults.set(language, forKey: "language") }
    }

    /// UID мікрофона з CoreAudio; порожній рядок — «Автоматично» (див. AudioDevices.resolve)
    @Published var microphoneUID: String {
        didSet {
            defaults.set(microphoneUID, forKey: "microphoneUID")
            // Назву запам'ятовуємо, щоб показати, який саме мікрофон від'єднано
            if let device = AudioDevices.inputs().first(where: { $0.uid == microphoneUID }) { microphoneName = device.name }
        }
    }

    @Published var microphoneName: String {
        didSet { defaults.set(microphoneName, forKey: "microphoneName") }
    }

    /// Підсилення в Holos, дБ, окремо для кожного мікрофона (UID → дБ). Застосовується до вже записаного
    /// звуку, тож системна гучність мікрофона й інші програми не змінюються.
    @Published var microphoneGains: [String: Double] {
        didSet { defaults.set(microphoneGains, forKey: "microphoneGains") }
    }

    static let gainRange: ClosedRange<Double> = -12...24

    func gain(for uid: String) -> Double {
        microphoneGains[uid] ?? 0
    }

    /// Подвійне натискання клавіші — запис без утримання
    @Published var handsFree: Bool {
        didSet { defaults.set(handsFree, forKey: "handsFree") }
    }

    /// Поправити останнє диктування; nil — вимкнено
    @Published var editShortcut: Shortcut? {
        didSet { defaults.set(try? JSONEncoder().encode(editShortcut), forKey: "editShortcut") }
    }

    /// Показувати текст, поки триває запис. Діє з рушіями, які встигають (LivePreviewEngine)
    @Published var livePreview: Bool {
        didSet { defaults.set(livePreview, forKey: "livePreview") }
    }

    /// Заміни після розпізнавання (див. Replacements)
    @Published var replacementRules: [ReplacementRule] {
        didSet { defaults.set(try? JSONEncoder().encode(replacementRules), forKey: "replacementRules") }
    }

    var replacements: Replacements { Replacements(replacementRules) }

    /// Запускати Holos знову, якщо він аварійно завершився (див. Watchdog)
    @Published var restartAfterCrash: Bool {
        didSet { defaults.set(restartAfterCrash, forKey: "restartAfterCrash") }
    }

    /// Рушій вибирається разом із моделлю (див. use) — окремого перемикача немає
    @Published private(set) var engine: SpeechEngine.Type {
        didSet { defaults.set(engine.id, forKey: "engine") }
    }

    /// Вибрана модель кожного рушія: id рушія → шлях
    @Published private var modelPaths: [String: String]

    /// Опції кожного рушія: id рушія → значення
    @Published private var engineOptions: [String: EngineOptions]

    func modelPath(for engine: SpeechEngine.Type) -> String {
        modelPaths[engine.id] ?? engine.defaultModelPath
    }

    /// Модель рушія, який зараз вибрано
    var activeModelPath: String { modelPath(for: engine) }

    /// Змінився рушій або модель саме вибраного рушія. Не для кожної зміни налаштувань, а лише тоді,
    /// коли модель треба завантажити знову
    var activeModelChanges: AnyPublisher<Void, Never> {
        $engine.combineLatest($modelPaths)
            .map { engine, paths in "\(engine.id):\(paths[engine.id] ?? engine.defaultModelPath)" }
            .removeDuplicates()
            .dropFirst()
            .map { _ in }
            .eraseToAnyPublisher()
    }

    func options(for engine: SpeechEngine.Type) -> EngineOptions {
        engineOptions[engine.id] ?? EngineOptions()
    }

    func setOptions(_ options: EngineOptions, for engine: SpeechEngine.Type) {
        engineOptions[engine.id] = options
        options.save(for: engine, to: defaults)
    }

    var languageChoices: LanguageChoices {
        LanguageChoices(engine: engine, model: activeModelPath, selected: language)
    }

    /// Вибрана модель не знає мови диктування
    var modelLacksLanguage: Bool {
        language != DictationLanguage.auto && !engine.languages(model: activeModelPath).contains(language)
    }

    /// Мову змінили на ту, якої вибрана модель не знає, — беремо завантажену модель того самого рушія, де вона є
    func useModelForLanguage() {
        guard modelLacksLanguage, let path = engine.installedModel(for: language) else { return }
        use(path, engine: engine)
    }

    /// Вибір моделі сам перемикає рушій
    func use(_ path: String, engine: SpeechEngine.Type) {
        modelPaths[engine.id] = path
        defaults.set(path, forKey: engine.modelPathKey)
        self.engine = engine
    }

    /// Вибраної моделі на диску немає, а інша встановлена — беремо її: спершу того самого рушія.
    /// Так працює будь-яка завантажена модель, навіть коли за замовчуванням стоїть інша.
    /// Повертає модель, на яку перемкнулися.
    @discardableResult
    func useInstalledModelIfMissing() -> InstalledModel? {
        guard !(engine.isAvailable && engine.isModel(activeModelPath)) else { return nil }
        let installed = InstalledModel.scan()
        func best(_ engine: SpeechEngine.Type) -> InstalledModel? {
            let models = installed.filter { $0.engine == engine }
            return models.first { $0.path == engine.defaultModelPath } ?? models.first
        }
        guard let model = ([engine] + SpeechEngines.available).lazy.compactMap(best).first else { return nil }
        use(model.path, engine: model.engine)
        return model
    }

    @Published var playSounds: Bool {
        didSet { defaults.set(playSounds, forKey: "playSounds") }
    }

    /// Зберігати аудіо й текст кожного диктування на цьому Mac для аналізу помилок (див. Journal)
    @Published var keepJournal: Bool {
        didSet { defaults.set(keepJournal, forKey: "keepJournal") }
    }

    /// Тека журналу диктувань
    @Published var journalPath: String {
        didSet { defaults.set(journalPath, forKey: "journalPath") }
    }

    var journalDirectory: URL { URL(fileURLWithPath: journalPath, isDirectory: true) }

    private init() {
        triggerKey = TriggerKey(rawValue: defaults.string(forKey: "triggerKey") ?? "") ?? .rightOption
        language = defaults.string(forKey: "language") ?? DictationLanguage.defaultCode
        microphoneUID = defaults.string(forKey: "microphoneUID") ?? ""
        microphoneName = defaults.string(forKey: "microphoneName") ?? ""
        microphoneGains = defaults.dictionary(forKey: "microphoneGains") as? [String: Double] ?? [:]
        // До 1.13 типовим був Whisper, і вибір не записувався: у кого він стоїть, той на ньому й лишається
        engine = SpeechEngines.named(defaults.string(forKey: "engine"))
            ?? (Transcriber.isModel(defaults.string(forKey: Transcriber.modelPathKey) ?? Transcriber.defaultModelPath)
                ? Transcriber.self : SpeechEngines.standard)
        modelPaths = [:]
        engineOptions = [:]
        playSounds = defaults.object(forKey: "playSounds") as? Bool ?? true
        keepJournal = defaults.bool(forKey: "keepJournal")
        journalPath = defaults.string(forKey: "journalPath") ?? Journal.defaultDirectory.path
        // У 1.13 перемикач був окремий для кожного рушія, до того — під старим ключем
        livePreview = ["livePreview", "engine.\(defaults.string(forKey: "engine") ?? "").livePreview", "experimentalLivePreview"]
            .lazy.compactMap { [defaults] in defaults.object(forKey: $0) as? Bool }.first ?? false
        // Вимкнене зберігається як null — на відміну від ще не зміненого
        editShortcut = defaults.data(forKey: "editShortcut").flatMap { try? JSONDecoder().decode(Shortcut?.self, from: $0) } ?? .editLast
        handsFree = defaults.object(forKey: "handsFree") as? Bool ?? true
        // Налаштування, які прибрано
        for key in ["keepMicrophoneWarm", "experimentalFastLongPhrases", "correctionServer", "correctionModel",
                    "correctionEnabled", "correctionEndpoint"] {
            defaults.removeObject(forKey: key)
        }
        if let data = defaults.data(forKey: "replacementRules"),
           let rules = try? JSONDecoder().decode([ReplacementRule].self, from: data) {
            replacementRules = rules
        } else {
            // Раніше заміни були текстом «що → на що» по рядку
            let migrated = Replacements.parse(defaults.string(forKey: "replacements") ?? "")
            replacementRules = migrated
            defaults.set(try? JSONEncoder().encode(migrated), forKey: "replacementRules")
            defaults.removeObject(forKey: "replacements")
        }
        restartAfterCrash = defaults.object(forKey: "restartAfterCrash") as? Bool ?? true
        for engine in SpeechEngines.all {
            modelPaths[engine.id] = defaults.string(forKey: engine.modelPathKey)
            engineOptions[engine.id] = EngineOptions.load(for: engine, from: defaults)
        }
        // Для мікрофона, вибраного до появи microphoneName
        if microphoneName.isEmpty, !microphoneUID.isEmpty,
           let device = AudioDevices.inputs().first(where: { $0.uid == microphoneUID }) {
            microphoneName = device.name
        }
    }
}

enum ModelState: Equatable {
    case loading
    case ready(loadSeconds: Double)
    case failed(String)
}

/// Стан, який показує вікно налаштувань
final class AppStatus: ObservableObject {
    static let shared = AppStatus()

    @Published var model: ModelState = .loading
    @Published var microphoneAllowed = false
    @Published var accessibilityAllowed = false
    /// У налаштуваннях записують нове сполучення клавіш
    @Published var recordingShortcut = false
    /// Сполучення для останнього диктування вже зайняла інша програма
    @Published var editShortcutTaken = false
}
