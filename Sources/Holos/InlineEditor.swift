import AppKit
import SwiftUI

/// Редагований текст просто в капсулі: той самий шрифт, ширина й висота рядка, що й у тексту під час
/// диктування (LiveTextCard). ↵ — вставити, ⌘K — меню дій (EditorAction), ⌘S — зберегти заміни, ⌥↵ чи ⇧↵ — новий рядок, esc — скасувати.
final class InlineEditor: NSObject, NSTextViewDelegate, ObservableObject {
    let scrollView = NSScrollView()
    private let textView: EditorTextView
    var onInsert: (() -> Void)? { didSet { textView.onInsert = onInsert } }
    var onCancel: (() -> Void)? { didSet { textView.onCancel = onCancel } }
    /// Меню за стрілкою біля «Вставити»; відкривається й з клавіатури
    let menu = MenuAnchor()
    /// Дії з меню, у порядку показу; після кожної правка триває
    let actions: [EditorAction]
    private let original: String
    private let language: String
    /// Що дії пропонують для тексту, який у капсулі просто зараз; порядок той самий, що в `actions`
    @Published private(set) var offers: [ActionOffer] = []
    @Published private(set) var status: ActionStatus?
    private var finished = false
    /// Номер запуску: відповідь попередньої дії не сплутати з відповіддю нинішньої
    private var runs = 0
    /// Курсор над пропозицією — замість неї видно, як її виконати
    @Published var showsHint = false
    private var pendingSuggest: DispatchWorkItem?
    /// Змінилася висота тексту або прокрутка
    var onLayout: (() -> Void)?

    var text: String { textView.string }

    init(_ text: String, actions: [EditorAction] = [], language: String = "auto") {
        self.actions = actions
        self.language = language
        original = text
        // TextKit 1: висота рахується одразу, ще до появи у вікні
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: LiveTextCard.textWidth, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        textView = EditorTextView(frame: NSRect(x: 0, y: 0, width: LiveTextCard.textWidth, height: LiveTextCard.lineHeight),
                                  textContainer: container)
        super.init()

        // Проміжок між рядками порівну зверху й знизу — літери стоять там само, де їх малює капсула
        let natural = layout.defaultLineHeight(for: LiveTextCard.font)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = LiveTextCard.lineHeight - natural
        let attributes: [NSAttributedString.Key: Any] = [
            .font: LiveTextCard.font, .paragraphStyle: paragraph, .foregroundColor: NSColor(white: 0.97, alpha: 0.92),
        ]
        textView.isRichText = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.appearance = NSAppearance(named: .darkAqua)
        textView.insertionPointColor = RGB.palette(0).nsColor
        textView.selectedTextAttributes = [.backgroundColor: RGB.palette(0).nsColor.withAlphaComponent(0.35)]
        textView.textContainerInset = NSSize(width: 0, height: (LiveTextCard.lineHeight - natural) / 2)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.minSize = NSSize(width: 0, height: LiveTextCard.lineHeight)
        textView.maxSize = NSSize(width: LiveTextCard.textWidth, height: .greatestFiniteMagnitude)
        textView.defaultParagraphStyle = paragraph
        textView.typingAttributes = attributes
        storage.setAttributedString(NSAttributedString(string: text, attributes: attributes))
        textView.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        textView.delegate = self
        textView.onShortcut = { [weak self] in self?.command(for: $0) }
        refreshOffers()
        textView.setAccessibilityLabel("Текст диктування")

        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = false
        scrollView.verticalScrollElasticity = .none
        scrollView.frame.size = textView.frame.size
        scrollView.documentView = textView
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification,
                                               object: scrollView.contentView)
    }

    /// Висота всього тексту
    var height: CGFloat {
        guard let layout = textView.layoutManager, let container = textView.textContainer else { return LiveTextCard.lineHeight }
        layout.ensureLayout(for: container)
        var lines = 0
        layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(for: container)) { _, _, _, _, _ in lines += 1 }
        // Порожній рядок наприкінці
        if layout.extraLineFragmentTextContainer != nil { lines += 1 }
        return CGFloat(max(1, lines)) * LiveTextCard.lineHeight
    }

    /// Скільки тексту сховано вище й нижче видимої частини
    var hidden: (above: CGFloat, below: CGFloat) {
        // У координатах тексту: сам він у вікні прокрутки може починатися не з нуля
        let visible = scrollView.documentVisibleRect
        return (max(0, visible.minY), max(0, height - visible.maxY))
    }

    /// Текст пішов на вставку: далі він лише показується, доки капсула не сховається
    func finish() {
        textView.setSelectedRange(NSRange(location: textView.selectedRange().upperBound, length: 0))
        textView.isEditable = false
        textView.isSelectable = false
        pendingSuggest?.cancel()
        finished = true
        onInsert = nil
        onCancel = nil
    }

    func textDidChange(_ notification: Notification) {
        onLayout?()
        // Не після кожної літери: недописане слово миготіло б у підказці
        pendingSuggest?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.refreshOffers() }
        pendingSuggest = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    // MARK: - Дії

    var input: ActionInput {
        let range = textView.selectedRange()
        return ActionInput(text: text, selection: range.length > 0 ? (text as NSString).substring(with: range) : nil,
                           original: original, language: language)
    }

    /// Перша дія, якій є що запропонувати: її видно ліворуч під текстом
    var highlighted: (action: EditorAction, offer: ActionOffer)? {
        zip(actions, offers).first { $0.1.isEnabled && !$0.1.items.isEmpty }.map { ($0.0, $0.1) }
    }

    func refreshOffers() {
        let input = input
        let new = actions.map { $0.offer(for: input) }
        if new != offers { offers = new }
        // З'явилася пропозиція — попередній результат уже прочитано
        if highlighted != nil, status?.isRunning == false { status = nil }
    }

    /// `items` — вибрані частини; порожньо — усе, що дія пропонує
    func run(_ action: EditorAction, items: [ActionItem] = []) {
        refreshOffers()
        guard !finished, status?.isRunning != true, let i = actions.firstIndex(where: { $0 === action }), offers[i].isEnabled else { return }
        let input = input, range = textView.selectedRange()
        status = .running(offers[i].title)
        runs += 1
        let number = runs
        action.run(input, items: items) { [weak self] result in
            guard let self, !self.finished, self.runs == number, self.status?.isRunning == true else { return }
            self.show(result, of: action, input: input, range: range)
        }
    }

    private func show(_ result: ActionResult, of action: EditorAction, input: ActionInput, range: NSRange) {
        switch result {
        case .message(let text):
            status = nil
            refreshOffers()
            // Збережено одну заміну з двох — видно другу, а не «Збережено»
            if highlighted?.action !== action { status = .done(text) }
        case .failure(let text):
            status = .failed(text)
        case .replace(let new):
            // Поки дія працювала, текст правили далі — чужої роботи не затираємо
            guard text == input.text else { return status = .failed("Текст уже змінено") }
            status = nil
            textView.insertText(new, replacementRange: input.selection == nil ? NSRange(location: 0, length: (text as NSString).length) : range)
            refreshOffers()
        }
    }

    /// Що робить сполучення клавіш; nil — нічого, хай обробляє саме поле
    private func command(for shortcut: Shortcut) -> (() -> Void)? {
        if shortcut == ActionCatalog.menuShortcut { return { [self] in menu.showMenu(for: self) } }
        return actions.first { $0.shortcut == shortcut }.map { action in { [self] in run(action) } }
    }

    @objc private func scrolled() { onLayout?() }
}

/// Що сталося з останньою дією
enum ActionStatus: Equatable {
    case running(String), done(String), failed(String)

    var isRunning: Bool { if case .running = self { true } else { false } }
}

private final class EditorTextView: NSTextView {
    var onInsert: (() -> Void)?
    var onCancel: (() -> Void)?
    var onShortcut: ((Shortcut) -> (() -> Void)?)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
        scrollRangeToVisible(selectedRange())
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // За кодом клавіші: в українській розкладці на S — «і», на K — «л»
        if isEditable, let command = onShortcut?(Shortcut(keyCode: event.keyCode, flags: event.modifierFlags)) {
            if !event.isARepeat { command() }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        // Поки метод введення (діакритика, ієрогліфи) складає символ, ↵ і esc належать йому
        guard isEditable, !hasMarkedText() else { return super.keyDown(with: event) }
        switch event.keyCode {
        case 53:
            onCancel?()
        case 36, 76:
            if event.modifierFlags.isDisjoint(with: [.option, .shift]) {
                if !event.isARepeat { onInsert?() }
            } else {
                insertText("\n", replacementRange: selectedRange())
            }
        default:
            super.keyDown(with: event)
        }
    }
}

/// Поле редактора в капсулі
struct InlineEditorView: NSViewRepresentable {
    let editor: InlineEditor

    func makeNSView(context: Context) -> NSScrollView { editor.scrollView }
    func updateNSView(_ view: NSScrollView, context: Context) {}
}

/// Рядок під текстом. Головна дія одна — вставити; решта в меню за стрілкою. Ліворуч тихо з'являється те,
/// що дія пропонує («страйп → Stripe»), або її результат
struct EditorActions: View {
    @ObservedObject var editor: InlineEditor

    var body: some View {
        HStack(spacing: 12) {
            ActionLabel(editor: editor)
            Spacer(minLength: 0)
            InsertButton(editor: editor)
        }
        .animation(.easeOut(duration: 0.2), value: editor.offers)
        .animation(.easeOut(duration: 0.2), value: editor.status)
    }

    /// «страйп → Stripe»; під курсором — як зберегти; після ⌘S — «Збережено»
    private struct ActionLabel: View {
        @ObservedObject var editor: InlineEditor

        var body: some View {
            Group {
                switch editor.status {
                case .running(let title):
                    Text(title + "…")
                case .done(let text):
                    result(text, icon: "checkmark", color: RGB(0.34, 0.84, 0.5))
                case .failed(let text):
                    result(text, icon: "exclamationmark", color: RGB(1, 0.55, 0.45))
                case nil:
                    if let (action, offer) = editor.highlighted { proposal(offer, of: action) }
                }
            }
            .font(.system(size: 12))
            .foregroundStyle(Color.white.opacity(0.45))
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.leading, 24)
            .transition(.opacity)
        }

        private func proposal(_ offer: ActionOffer, of action: EditorAction) -> some View {
            // Під курсором змінюється лише напис: ширина та сама, тож нічого не стрибає
            ZStack(alignment: .leading) {
                HStack(spacing: 4) {
                    Text(offer.items[0].lead) + Text(offer.items[0].main).foregroundStyle(Color.white.opacity(0.8))
                    if offer.items.count > 1 { Text("і ще \(offer.items.count - 1)").fixedSize() }
                }
                .opacity(editor.showsHint ? 0 : 1)
                if editor.showsHint {
                    Text((action.shortcut.map { "Натисніть \($0.title), щоб " } ?? "Клацніть, щоб ") + offer.purpose)
                        .foregroundStyle(Color.white.opacity(0.8)).fixedSize()
                }
            }
            .frame(minWidth: 180, minHeight: 24, alignment: .leading)
            .contentShape(.rect)
            .onHover { editor.showsHint = $0 }
            .onTapGesture { editor.run(action) }
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(offer.title + ": " + offer.items.map(\.spoken).joined(separator: ", "))
            .accessibilityAction { editor.run(action) }
        }

        private func result(_ text: String, icon: String, color: RGB) -> some View {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 10, weight: .semibold))
                Text(text)
            }
            .foregroundStyle(color.color)
        }
    }

    /// «Вставити ↵» і стрілка з рештою дій
    private struct InsertButton: View {
        let editor: InlineEditor
        @State private var hovered = false
        @State private var menuHovered = false

        var body: some View {
            HStack(spacing: 0) {
                Button { editor.onInsert?() } label: {
                    HStack(spacing: 7) {
                        Text("Вставити").font(.system(size: 12, weight: .medium)).foregroundStyle(Color.white.opacity(0.95))
                        icon(ReturnIcon(), width: 10, height: 8, opacity: hovered ? 0.8 : 0.55)
                    }
                    .padding(.leading, 12)
                    .padding(.trailing, 10)
                    .frame(height: 24)
                    .background(Color.white.opacity(hovered ? 0.09 : 0))
                    .contentShape(.rect)
                }
                .onHover { hovered = $0 }
                Rectangle().fill(Color.white.opacity(0.12)).frame(width: 1, height: 12)
                Button { editor.menu.showMenu(for: editor) } label: {
                    icon(ChevronIcon(), width: 8, height: 4, opacity: menuHovered ? 0.8 : 0.55)
                        .padding(.trailing, 2)
                        .frame(width: 28, height: 24)
                        .background(Color.white.opacity(menuHovered ? 0.09 : 0))
                        .contentShape(.rect)
                }
                .onHover { menuHovered = $0 }
                .accessibilityLabel("Інші дії")
            }
            .buttonStyle(.plain)
            .focusable(false)
            .fixedSize()
            .background(Color.white.opacity(0.14))
            .background(MenuAnchorView(anchor: editor.menu))
            .clipShape(Capsule())
            .animation(.easeOut(duration: 0.15), value: hovered)
            .animation(.easeOut(duration: 0.15), value: menuHovered)
        }

        /// Обидва значки — однією лінією, тож виглядають парою
        private func icon(_ shape: some Shape, width: CGFloat, height: CGFloat, opacity: Double) -> some View {
            shape.stroke(Color.white.opacity(opacity), style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
                .frame(width: width, height: height)
        }
    }

    /// ↵: згори вниз, із заокругленим кутом, і вліво до стрілки
    private struct ReturnIcon: Shape {
        func path(in rect: CGRect) -> Path {
            let y = rect.maxY - 3, head: CGFloat = 3
            var path = Path()
            path.move(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addArc(tangent1End: CGPoint(x: rect.maxX, y: y), tangent2End: CGPoint(x: rect.minX, y: y), radius: 2.5)
            path.addLine(to: CGPoint(x: rect.minX, y: y))
            path.move(to: CGPoint(x: rect.minX + head, y: y - head))
            path.addLine(to: CGPoint(x: rect.minX, y: y))
            path.addLine(to: CGPoint(x: rect.minX + head, y: y + head))
            return path
        }
    }

    /// Угору — туди ж, куди розкривається меню
    private struct ChevronIcon: Shape {
        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.midX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            return path
        }
    }
}

/// Меню дій. NSMenu, а не Menu: той малює власну кнопку й не дає розкрити меню від краю капсули
final class MenuAnchor: NSObject {
    let view = NSView()

    func menu(for editor: InlineEditor) -> NSMenu {
        editor.refreshOffers()
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.appearance = NSAppearance(named: .darkAqua)
        for (action, offer) in zip(editor.actions, editor.offers) {
            let main = item(offer.title, action.shortcut) { [weak editor] in editor?.run(action) }
            main.isEnabled = offer.isEnabled
            menu.addItem(main)
            // Кілька частин — можна виконати й одну
            guard offer.items.count > 1 else { continue }
            for part in offer.items {
                let single = item(part.title, nil) { [weak editor] in editor?.run(action, items: [part]) }
                single.indentationLevel = 1
                menu.addItem(single)
            }
        }
        if !editor.actions.isEmpty { menu.addItem(.separator()) }
        let cancel = item("Скасувати", nil) { [weak editor] in editor?.onCancel?() }
        cancel.keyEquivalent = "\u{1b}"
        cancel.keyEquivalentModifierMask = []
        menu.addItem(cancel)
        return menu
    }

    func showMenu(for editor: InlineEditor) {
        // Угору від кнопки, по її правому краю: капсула стоїть біля низу екрана, і знизу меню не вміщається
        let menu = menu(for: editor)
        menu.popUp(positioning: nil, at: NSPoint(x: view.bounds.maxX - menu.size.width, y: view.bounds.maxY + 6 + menu.size.height), in: view)
    }

    private func item(_ title: String, _ shortcut: Shortcut?, run: @escaping () -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(choose), keyEquivalent: shortcut?.menuKey ?? "")
        item.keyEquivalentModifierMask = shortcut?.flags ?? []
        item.representedObject = run
        item.target = self
        return item
    }

    @objc private func choose(_ sender: NSMenuItem) { (sender.representedObject as? () -> Void)?() }
}

private struct MenuAnchorView: NSViewRepresentable {
    let anchor: MenuAnchor

    func makeNSView(context: Context) -> NSView { anchor.view }
    func updateNSView(_ view: NSView, context: Context) {}
}
