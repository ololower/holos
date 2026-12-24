import Foundation

/// Дія над текстом у капсулі: пункт меню за стрілкою біля «Вставити». Дія лише рахує й повертає результат,
/// а показує його завжди Holos, тож капсула виглядає однаково, хоч би скільки дій було.
///
/// Нова дія: клас із цим протоколом і рядок в `ActionCatalog.all`. Більше ніде дописувати не треба.
/// Усе викликається з головного потоку; `finish` теж чекають на ньому.
protocol EditorAction: AnyObject {
    /// Стала назва — не змінювати
    static var id: String { get }
    /// Працює, поки капсула відкрита. ⌘K та сполучення редагування (`ActionCatalog.reserved`) зайняті
    var shortcut: Shortcut? { get }
    /// Що дія може зробити з цим текстом просто зараз. Викликається після кожної паузи в наборі, тож має бути швидкою
    func offer(for input: ActionInput) -> ActionOffer
    /// `items` — вибрані з `offer`; порожньо — усі. `finish` викликати рівно один раз, одразу або згодом.
    /// Капсулу тим часом могли закрити: тоді результат ніхто не побачить
    func run(_ input: ActionInput, items: [ActionItem], finish: @escaping (ActionResult) -> Void)
}

extension EditorAction {
    var id: String { Self.id }
    var shortcut: Shortcut? { nil }
}

/// Лише значення, без посилань на вікно чи налаштування: згодом це саме можна буде передати скрипту
struct ActionInput: Equatable {
    /// Увесь текст, як він у капсулі зараз
    let text: String
    /// Виділене; nil — нічого не виділено
    let selection: String?
    /// Текст до правки
    let original: String
    /// Мова диктування: код або «auto»
    let language: String
}

struct ActionOffer: Equatable {
    /// Назва в меню
    let title: String
    var isEnabled = true
    /// Окремі частини, які дія пропонує зробити. Перша тихо з'являється ліворуч під текстом,
    /// а якщо їх кілька, у меню можна вибрати й одну
    var items: [ActionItem] = []
    /// Закінчення підказки «Натисніть ⌘S, щоб …»
    var purpose = ""
}

struct ActionItem: Equatable {
    /// За ним дія впізнає вибране
    let id: String
    /// Початок напису, тьмяніший, і головне в ньому: «страйп → » і «Stripe»
    var lead = ""
    let main: String
    /// Як це прочитає VoiceOver
    let spoken: String

    var title: String { lead + main }
}

enum ActionResult: Equatable {
    /// Вдалося: «✓ …» під текстом. Капсула лишається відкритою
    case message(String)
    /// Не вдалося, і чому
    case failure(String)
    /// Новий текст замість виділеного, а якщо нічого не виділяли — замість усього. Можна скасувати через ⌘Z
    case replace(String)
}

enum ActionCatalog {
    /// Порядок — як у меню
    static func all(settings: Settings) -> [EditorAction] {
        [
            SaveReplacementsAction(existing: { settings.replacementRules }, save: { rules in
                // Наприкінці: заміни діють згори вниз, а виправляли текст уже після всіх попередніх
                settings.replacementRules += rules
                Log.dictation.info("Збережено замін: \(rules.count)")
            }),
        ]
    }

    /// ⌘K — меню; решта — звичайна робота з текстом: A, C, V, X, Z, ⇧Z
    static let menuShortcut = Shortcut(keyCode: 40, flags: .command)
    static let reserved = [menuShortcut] + [0, 8, 9, 7, 6].map { Shortcut(keyCode: $0, flags: .command) }
        + [Shortcut(keyCode: 6, flags: [.command, .shift])]
}

/// Запам'ятати виправлені слова в «Замінах»
final class SaveReplacementsAction: EditorAction {
    static let id = "save-replacements"
    let shortcut: Shortcut? = Shortcut(keyCode: 1, flags: .command)
    private let existing: () -> [ReplacementRule]
    private let save: ([ReplacementRule]) -> Void

    init(existing: @escaping () -> [ReplacementRule], save: @escaping ([ReplacementRule]) -> Void) {
        self.existing = existing
        self.save = save
    }

    func offer(for input: ActionInput) -> ActionOffer {
        let rules = rules(for: input)
        return ActionOffer(title: rules.count == 1 ? "Зберегти заміну" : "Зберегти заміни", isEnabled: !rules.isEmpty,
                           items: rules.map(Self.item), purpose: "зберегти")
    }

    func run(_ input: ActionInput, items: [ActionItem], finish: @escaping (ActionResult) -> Void) {
        let chosen = Set(items.map(\.id))
        save(rules(for: input).filter { chosen.isEmpty || chosen.contains(Self.item($0).id) })
        finish(.message("Збережено"))
    }

    private func rules(for input: ActionInput) -> [ReplacementRule] {
        ReplacementSuggestions.make(from: input.original, to: input.text, existing: existing())
    }

    private static func item(_ rule: ReplacementRule) -> ActionItem {
        ActionItem(id: rule.from + "\n" + rule.to, lead: rule.from + " → ", main: rule.to, spoken: "\(rule.from) на \(rule.to)")
    }
}
