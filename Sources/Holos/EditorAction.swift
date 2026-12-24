import Foundation

/// Дія над текстом у капсулі: пункт меню за стрілкою біля «Вставити». Дії належать плагінам (`Plugin.actions`).
/// Дія лише рахує, а все, що видно, робить Holos на її прохання (`ActionHost`), тож капсула виглядає однаково,
/// хоч би скільки дій було. Усе викликається з головного потоку, і до `ActionHost` звертатися теж із нього.
protocol EditorAction: AnyObject {
    /// Стала назва — не змінювати
    static var id: String { get }
    /// Працює, поки капсула відкрита. `EditorShortcuts.reserved` зайняті
    var shortcut: Shortcut? { get }
    /// Для налаштувань, після сполучення: «⌘S — …»
    var help: String { get }
    /// Що дія може зробити з цим текстом просто зараз. Викликається після кожної паузи в наборі, тож має бути швидкою
    func offer(for input: ActionInput) -> ActionOffer
    /// `items` — вибрані з `offer`; порожньо — усі. Наприкінці, одразу чи згодом, викликати `host.finish` або `host.fail`
    func run(_ input: ActionInput, items: [ActionItem], host: ActionHost)
}

extension EditorAction {
    var id: String { Self.id }
    var shortcut: Shortcut? { nil }
}

/// Лише значення, без посилань на вікно чи налаштування: згодом це саме можна буде передати скрипту
struct ActionInput: Equatable {
    /// Увесь текст, як він у капсулі зараз
    let text: String
    /// Виділене, як у NSString; порожнє — лише курсор
    let selectedRange: NSRange
    /// Текст до правки
    let original: String
    /// Мова диктування: код або «auto»
    let language: String

    /// nil — нічого не виділено
    var selection: String? { selectedRange.length > 0 ? (text as NSString).substring(with: selectedRange) : nil }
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

/// Що Holos робить на прохання дії. Діє від запуску до `finish` чи `fail`; далі, а також коли капсулу вже
/// закрито, виклики нічого не роблять і повертають false
final class ActionHost {
    private weak var editor: InlineEditor?
    /// Текст, який дія бачила чи сама змінила: якщо він уже інший, його правив користувач
    private var known: String
    private var range: NSRange

    init(editor: InlineEditor, input: ActionInput) {
        self.editor = editor
        known = input.text
        range = input.selectedRange
    }

    /// Новий текст замість `range`; nil — замість виділеного, а якщо нічого не виділено, замість усього.
    /// Скасовується через ⌘Z. Якщо текст тим часом правили, нічого не змінює й завершує дію
    @discardableResult
    func replace(_ range: NSRange? = nil, with new: String) -> Bool {
        guard let editor = untouched() else { return false }
        let whole = NSRange(location: 0, length: (known as NSString).length)
        let target = range ?? (self.range.length > 0 ? self.range : whole)
        guard target.upperBound <= whole.length, editor.replace(target, with: new) else { return false }
        known = editor.text
        self.range = NSRange(location: target.location, length: (new as NSString).length)
        return true
    }

    /// Виділити частину тексту
    @discardableResult
    func select(_ range: NSRange) -> Bool {
        guard let editor = untouched(), range.upperBound <= (known as NSString).length else { return false }
        editor.select(range)
        self.range = range
        return true
    }

    /// Готово; `message` — «✓ …» під текстом. Капсула лишається відкритою
    func finish(_ message: String? = nil) { end(message.map { .done($0) }) }

    /// Не вдалося, і чому
    func fail(_ message: String) { end(.failed(message)) }

    private func end(_ status: ActionStatus?) {
        editor?.end(self, status)
        editor = nil
    }

    private func untouched() -> InlineEditor? {
        guard let editor, editor.isRunning(self) else { return nil }
        guard editor.text == known else {
            fail("Текст уже змінено")
            return nil
        }
        return editor
    }
}

enum EditorShortcuts {
    static let menu = Shortcut(keyCode: 40, flags: .command)
    /// Меню і звичайна робота з текстом: A, C, V, X, Z, ⇧Z
    static let reserved = [menu] + [0, 8, 9, 7, 6].map { Shortcut(keyCode: $0, flags: .command) }
        + [Shortcut(keyCode: 6, flags: [.command, .shift])]
}
