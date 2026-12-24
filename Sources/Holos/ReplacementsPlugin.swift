import SwiftUI

/// Плагін «Заміни»: виправляє слова, які модель пише не так, має свою таблицю в налаштуваннях і пропонує
/// запам'ятати виправлене в капсулі. Самі правила — в Replacements, пропозиції — в ReplacementSuggestions
final class ReplacementsPlugin: ObservableObject, Plugin {
    static let info = PluginInfo(id: "replacements", name: "Заміни",
                                 summary: "Виправляє слова, які модель пише не так, і запам'ятовує нові з капсули.",
                                 symbol: "character.cursor.ibeam", color: .blue)

    @Published var rules: [ReplacementRule] {
        didSet { storage.save(rules, "rules") }
    }
    private let storage: PluginStorage

    init(storage: PluginStorage) {
        self.storage = storage
        // До плагінів заміни лежали в спільних налаштуваннях: спершу текстом, потім списком. Лише читаємо їх,
        // а пишемо вже у своє місце й після першої зміни — стара копія лишається
        rules = storage.load([ReplacementRule].self, "rules")
            ?? storage.defaults.data(forKey: "replacementRules").flatMap { try? JSONDecoder().decode([ReplacementRule].self, from: $0) }
            ?? Replacements.parse(storage.defaults.string(forKey: "replacements") ?? "")
    }

    var replacements: Replacements { Replacements(rules) }
    var names: [String] { replacements.names }
    var settings: AnyView? { AnyView(ReplacementsPane(plugin: self)) }

    var textProcessor: ((String) -> String)? {
        let replacements = replacements
        return { replacements.apply(to: $0) }
    }

    private(set) lazy var actions: [EditorAction] = [
        SaveReplacementsAction(existing: { [unowned self] in rules }, save: { [unowned self] new in
            // Наприкінці: заміни діють згори вниз, а виправляли текст уже після всіх попередніх
            rules += new
            Log.dictation.info("Збережено замін: \(new.count)")
        }),
    ]
}

/// Запам'ятати виправлені слова в «Замінах»
final class SaveReplacementsAction: EditorAction {
    static let id = "save-replacements"
    let shortcut: Shortcut? = Shortcut(keyCode: 1, flags: .command)
    let help = "зберегти заміну для виправленого слова"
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

    func run(_ input: ActionInput, items: [ActionItem], host: ActionHost) {
        let chosen = Set(items.map(\.id))
        save(rules(for: input).filter { chosen.isEmpty || chosen.contains(Self.item($0).id) })
        host.finish("Збережено")
    }

    private func rules(for input: ActionInput) -> [ReplacementRule] {
        ReplacementSuggestions.make(from: input.original, to: input.text, existing: existing())
    }

    private static func item(_ rule: ReplacementRule) -> ActionItem {
        ActionItem(id: rule.from + "\n" + rule.to, lead: rule.from + " → ", main: rule.to, spoken: "\(rule.from) на \(rule.to)")
    }
}

// MARK: - Заміни

/// Таблиця замін, як «Заміна тексту» в налаштуваннях клавіатури macOS
private struct ReplacementsPane: View {
    @ObservedObject var plugin: ReplacementsPlugin
    @State private var selection = Set<ReplacementRule.ID>()
    @State private var filter = ""
    @FocusState private var editedRule: ReplacementRule.ID?
    @Environment(\.undoManager) private var undoManager
    @State private var sample = ""
    /// Сортування за колонкою (клік по заголовку). Заміни діють зверху вниз, тож воно змінює й порядок застосування.
    @State private var sortOrder: [KeyPathComparator<ReplacementRule>] = []

    // Без Form: у згрупованій формі вкладений List чи Table не прокручується — SwiftUI вимикає йому
    // прокрутку, і колесо миші гортає саму форму. Тож таблиця — єдине, що тут прокручується.
    var body: some View {
        ScrollViewReader { proxy in
            VStack(alignment: .leading, spacing: 8) {
                VStack(spacing: 0) {
                    Table(shownRules, selection: $selection, sortOrder: $sortOrder) {
                        TableColumn("Модель пише", value: \.from) { rule in
                            TextField("", text: binding(rule.id, \.from), prompt: Text("пі ейч пі шторм"))
                                .focused($editedRule, equals: rule.id)
                        }
                        TableColumn("Замінити на", value: \.to) { rule in
                            TextField("", text: binding(rule.id, \.to), prompt: Text("прибрати"))
                        }
                    }
                    .tableStyle(.inset(alternatesRowBackgrounds: false))
                    .onChange(of: sortOrder) { _, order in
                        change("Сортування") { plugin.rules.sort(using: order) }
                    }
                    .onDeleteCommand(perform: removeSelected)
                    .frame(minHeight: 120, maxHeight: .infinity)
                    .overlay {
                        if plugin.rules.isEmpty {
                            ContentUnavailableView("Замін поки немає", systemImage: "character.cursor.ibeam",
                                                   description: Text("Натисніть +, щоб додати слово, яке модель пише не так."))
                        } else if shownRules.isEmpty {
                            ContentUnavailableView.search(text: filter)
                        }
                    }
                    Divider()
                    HStack(spacing: 12) {
                        Button { add(scrollingWith: proxy) } label: { Image(systemName: "plus") }
                            .help("Додати заміну")
                        Button(action: removeSelected) { Image(systemName: "minus") }
                            .help("Видалити вибрані")
                            .disabled(selection.isEmpty)
                        Spacer()
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("Знайти заміну", text: $filter)
                            .textFieldStyle(.plain)
                            .frame(width: 150)
                    }
                    .buttonStyle(.borderless)
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                }
                // Кнопки під таблицею в тій самій картці, як у списках Системних параметрів
                .background(.quinary)
                .clipShape(.rect(cornerRadius: 10))
                .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.separator).allowsHitTesting(false) }
                if hasDuplicates {
                    HStack {
                        Footnote("Є повтори в колонці «Модель пише»: діє лише перша заміна з такою фразою.", warning: true)
                        Button("Прибрати повтори", action: removeDuplicates)
                    }
                }
                Footnote("Діє на цілі слова, регістр не важить. Зірочка — будь-яке закінчення: «страйп*» замінить і «страйпом». Порожня права колонка прибирає слово. Заміни діють згори вниз, тож довші фрази ставте вище.")

                Divider().padding(.vertical, 6)

                // Рядок «Вставиться» є завжди, щоб вікно не стрибало з першою літерою
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 8) {
                    GridRow {
                        Text("Перевірити")
                        TextField("", text: $sample, prompt: Text("відкрий пі ейч пі шторм"))
                            .textFieldStyle(.roundedBorder)
                    }
                    GridRow {
                        Text("Вставиться")
                        // Не більше трьох рядків: інакше вікно росте з кожним рядком довгого тексту
                        Text(sample.isEmpty ? "—" : preview)
                            .lineLimit(3)
                            .truncationMode(.middle)
                            .help(preview)
                            .textSelection(.enabled)
                            .foregroundStyle(sample.isEmpty ? .secondary : .primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    private var preview: String {
        let result = plugin.replacements.apply(to: sample)
        return result.isEmpty ? "(нічого — усе прибрано)" : result
    }

    /// Нова заміна — внизу, і таблиця прокручується до неї. Одразу scrollTo не діє:
    /// рядка в таблиці ще немає, тож чекаємо, поки вона оновиться.
    private func add(scrollingWith proxy: ScrollViewProxy) {
        let rule = ReplacementRule(from: "", to: "")
        filter = ""
        change("Додавання") { plugin.rules.append(rule) }
        selection = [rule.id]
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            withAnimation { proxy.scrollTo(rule.id, anchor: .bottom) }
            // Рядок уже видно — одразу можна писати
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { editedRule = rule.id }
        }
    }

    private static func normalized(_ rule: ReplacementRule) -> String {
        rule.from.trimmingCharacters(in: .whitespaces).lowercased()
    }

    private var hasDuplicates: Bool {
        var seen = Set<String>()
        return plugin.rules.contains { rule in
            let key = Self.normalized(rule)
            return !key.isEmpty && !seen.insert(key).inserted
        }
    }

    /// Лишає першу заміну з кожної фрази
    private func removeDuplicates() {
        var seen = Set<String>()
        change("Видалення") {
            plugin.rules.removeAll { rule in
                let key = Self.normalized(rule)
                return !key.isEmpty && !seen.insert(key).inserted
            }
        }
        selection = []
    }

    private func removeSelected() {
        guard !selection.isEmpty else { return }
        change("Видалення") { plugin.rules.removeAll { selection.contains($0.id) } }
        selection = []
    }

    private var shownRules: [ReplacementRule] {
        guard !filter.isEmpty else { return plugin.rules }
        return plugin.rules.filter {
            $0.from.localizedCaseInsensitiveContains(filter) || $0.to.localizedCaseInsensitiveContains(filter)
        }
    }

    /// Зміна таблиці, яку можна скасувати через ⌘Z
    private func change(_ name: String, _ body: () -> Void) {
        let before = plugin.rules
        body()
        Self.registerUndo(of: plugin, to: before, name: name, in: undoManager)
    }

    private static func registerUndo(of plugin: ReplacementsPlugin, to rules: [ReplacementRule], name: String, in manager: UndoManager?) {
        manager?.registerUndo(withTarget: plugin) { [weak manager] plugin in
            // Плагін вимкнули — ⌘Z в іншому розділі не має тихо міняти сховану таблицю
            guard PluginManager.shared.isEnabled(plugin.info.id) else { return }
            let current = plugin.rules
            plugin.rules = rules
            registerUndo(of: plugin, to: current, name: name, in: manager)
        }
        manager?.setActionName(name)
    }

    /// Прив'язка до поля правила за id: Table віддає рядки за значенням
    private func binding(_ id: ReplacementRule.ID, _ field: WritableKeyPath<ReplacementRule, String>) -> Binding<String> {
        Binding(
            get: { plugin.rules.first { $0.id == id }?[keyPath: field] ?? "" },
            set: { value in
                guard let index = plugin.rules.firstIndex(where: { $0.id == id }) else { return }
                plugin.rules[index][keyPath: field] = value
            }
        )
    }
}
