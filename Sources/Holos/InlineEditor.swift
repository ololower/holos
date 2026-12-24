import AppKit
import SwiftUI

/// Редагований текст просто в капсулі: той самий шрифт, ширина й висота рядка, що й у тексту під час
/// диктування (LiveTextCard). ↵ — вставити, ⌘S — зберегти заміни, ⌘K — меню дій, ⌥↵ чи ⇧↵ — новий рядок, esc — скасувати.
final class InlineEditor: NSObject, NSTextViewDelegate, ObservableObject {
    let scrollView = NSScrollView()
    private let textView: EditorTextView
    var onInsert: (() -> Void)? { didSet { textView.onInsert = onInsert } }
    var onCancel: (() -> Void)? { didSet { textView.onCancel = onCancel } }
    /// Меню за стрілкою біля «Вставити»; відкривається й з клавіатури
    let menu = MenuAnchor()
    /// Зберегти заміни; правка триває
    var onSave: (([ReplacementRule]) -> Void)?
    /// Заміни, які можна зберегти з цієї правки
    @Published private(set) var suggestions: [ReplacementRule] = []
    /// Щойно збережено, і нових пропозицій немає
    @Published private(set) var saved = false
    /// Курсор над пропозицією — замість неї видно, як зберегти
    @Published var showsHint = false
    /// Що запропонувати для виправленого тексту
    var suggest: ((String) -> [ReplacementRule])?
    private var pendingSuggest: DispatchWorkItem?
    /// Змінилася висота тексту або прокрутка
    var onLayout: (() -> Void)?

    var text: String { textView.string }

    init(_ text: String) {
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
        textView.onSave = { [weak self] in self?.save() }
        textView.onMenu = { [weak self] in self.map { $0.menu.showMenu(for: $0) } }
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
        onInsert = nil
        onSave = nil
        onCancel = nil
    }

    func textDidChange(_ notification: Notification) {
        onLayout?()
        // Не після кожної літери: недописане слово миготіло б у підказці
        pendingSuggest?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.updateSuggestions() }
        pendingSuggest = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    /// Пропозиції для тексту, який у капсулі просто зараз
    func updateSuggestions() {
        let new = suggest?(text) ?? []
        if new.map(\.from) != suggestions.map(\.from) || new.map(\.to) != suggestions.map(\.to) { suggestions = new }
        if !new.isEmpty { saved = false }
    }

    /// ⌘S: усі пропозиції для тексту, який у капсулі просто зараз; з меню можна зберегти й одну
    func save(_ rules: [ReplacementRule]? = nil) {
        updateSuggestions()
        let rules = rules ?? suggestions
        guard !rules.isEmpty, let onSave else { return }
        onSave(rules)
        updateSuggestions()
        saved = suggestions.isEmpty
    }

    @objc private func scrolled() { onLayout?() }
}

private final class EditorTextView: NSTextView {
    var onInsert: (() -> Void)?
    var onCancel: (() -> Void)?
    var onSave: (() -> Void)?
    var onMenu: (() -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
        scrollRangeToVisible(selectedRange())
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // За кодом клавіші: в українській розкладці на S — «і», на K — «л»
        if isEditable, event.modifierFlags.intersection([.command, .option, .shift, .control]) == .command,
           let action = [1: onSave, 40: onMenu][event.keyCode] {
            if !event.isARepeat { action?() }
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

/// Рядок під текстом. Головна дія одна — вставити; решта в меню за стрілкою. Виправили слово — ліворуч тихо
/// з'являється заміна, яку можна зберегти
struct EditorActions: View {
    @ObservedObject var editor: InlineEditor

    var body: some View {
        HStack(spacing: 12) {
            SuggestionLabel(editor: editor)
            Spacer(minLength: 0)
            InsertButton(editor: editor)
        }
        .animation(.easeOut(duration: 0.2), value: editor.suggestions)
        .animation(.easeOut(duration: 0.2), value: editor.saved)
    }

    /// «страйп → Stripe»; під курсором — як зберегти; після ⌘S — «Збережено»
    private struct SuggestionLabel: View {
        @ObservedObject var editor: InlineEditor

        var body: some View {
            Group {
                if let first = editor.suggestions.first {
                    let count = editor.suggestions.count
                    // Під курсором змінюється лише напис: ширина та сама, тож нічого не стрибає
                    ZStack(alignment: .leading) {
                        HStack(spacing: 4) {
                            Text(first.from + " → ") + Text(first.to).foregroundStyle(Color.white.opacity(0.8))
                            if count > 1 { Text("і ще \(count - 1)").fixedSize() }
                        }
                            .opacity(editor.showsHint ? 0 : 1)
                        if editor.showsHint {
                            Text("Натисніть ⌘S, щоб зберегти").foregroundStyle(Color.white.opacity(0.8)).fixedSize()
                        }
                    }
                    .frame(minWidth: 180, minHeight: 24, alignment: .leading)
                    .contentShape(.rect)
                    .onHover { editor.showsHint = $0 }
                    .onTapGesture { editor.save() }
                    .accessibilityElement(children: .ignore)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel("Зберегти заміну: " + editor.suggestions.map { "\($0.from) на \($0.to)" }.joined(separator: ", "))
                    .accessibilityAction { editor.save() }
                } else if editor.saved {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold))
                        Text("Збережено")
                    }
                        .foregroundStyle(RGB(0.34, 0.84, 0.5).color)
                }
            }
            .font(.system(size: 12))
            .foregroundStyle(Color.white.opacity(0.45))
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.leading, 24)
            .transition(.opacity)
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
    private weak var editor: InlineEditor?

    func menu(for editor: InlineEditor) -> NSMenu {
        self.editor = editor
        editor.updateSuggestions()
        let rules = editor.suggestions
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.appearance = NSAppearance(named: .darkAqua)
        let save = item(rules.count == 1 ? "Зберегти заміну" : "Зберегти заміни", #selector(saveAll), key: "s", .command)
        save.isEnabled = !rules.isEmpty
        menu.addItem(save)
        // Кілька замін — можна зберегти й одну
        if rules.count > 1 {
            for rule in rules {
                let single = item("\(rule.from) → \(rule.to)", #selector(saveOne), key: "", [])
                single.representedObject = rule
                single.indentationLevel = 1
                menu.addItem(single)
            }
        }
        menu.addItem(.separator())
        menu.addItem(item("Скасувати", #selector(cancel), key: "\u{1b}", []))
        return menu
    }

    func showMenu(for editor: InlineEditor) {
        // Угору від кнопки, по її правому краю: капсула стоїть біля низу екрана, і знизу меню не вміщається
        let menu = menu(for: editor)
        menu.popUp(positioning: nil, at: NSPoint(x: view.bounds.maxX - menu.size.width, y: view.bounds.maxY + 6 + menu.size.height), in: view)
    }

    private func item(_ title: String, _ action: Selector, key: String, _ modifiers: NSEvent.ModifierFlags) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.target = self
        return item
    }

    @objc private func saveAll() { editor?.save() }
    @objc private func saveOne(_ sender: NSMenuItem) { (sender.representedObject as? ReplacementRule).map { editor?.save([$0]) } }
    @objc private func cancel() { editor?.onCancel?() }
}

private struct MenuAnchorView: NSViewRepresentable {
    let anchor: MenuAnchor

    func makeNSView(context: Context) -> NSView { anchor.view }
    func updateNSView(_ view: NSView, context: Context) {}
}
