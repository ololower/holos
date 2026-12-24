import AppKit
import SwiftUI

/// Редагований текст просто в капсулі: той самий шрифт, ширина й висота рядка, що й у тексту під час
/// диктування (LiveTextCard). ↵ — вставити, ⌘↵ — ще й запам'ятати заміни, ⌥↵ чи ⇧↵ — новий рядок, esc — скасувати.
final class InlineEditor: NSObject, NSTextViewDelegate, ObservableObject {
    let scrollView = NSScrollView()
    private let textView: EditorTextView
    var onInsert: (() -> Void)? { didSet { textView.onInsert = onInsert } }
    var onCancel: (() -> Void)? { didSet { textView.onCancel = onCancel } }
    var onRemember: (() -> Void)? { didSet { textView.onRemember = onRemember } }
    /// Заміни, які можна запам'ятати з цієї правки
    @Published private(set) var suggestions: [ReplacementRule] = []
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
        onRemember = nil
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
    }

    @objc private func scrolled() { onLayout?() }
}

private final class EditorTextView: NSTextView {
    var onInsert: (() -> Void)?
    var onCancel: (() -> Void)?
    var onRemember: (() -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
        scrollRangeToVisible(selectedRange())
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func keyDown(with event: NSEvent) {
        // Поки метод введення (діакритика, ієрогліфи) складає символ, ↵ і esc належать йому
        guard isEditable, !hasMarkedText() else { return super.keyDown(with: event) }
        switch event.keyCode {
        case 53:
            onCancel?()
        case 36, 76:
            if event.modifierFlags.isDisjoint(with: [.option, .shift]) {
                guard !event.isARepeat else { return }
                if event.modifierFlags.contains(.command) { onRemember?() } else { onInsert?() }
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

/// Швидкі дії під текстом: скасувати й вставити, з клавішами. Виправили слово — ліворуч з'являється
/// заміна, яку можна запам'ятати
struct EditorActions: View {
    @ObservedObject var editor: InlineEditor

    var body: some View {
        HStack(spacing: 6) {
            if !editor.suggestions.isEmpty {
                RememberButton(rules: editor.suggestions) { editor.onRemember?() }
                    .transition(.opacity)
            }
            Spacer(minLength: 0)
            ActionButton(title: "Скасувати", key: "esc", primary: false) { editor.onCancel?() }
                .layoutPriority(1)
            ActionButton(title: "Вставити", key: "↵", primary: true) { editor.onInsert?() }
                .layoutPriority(1)
        }
        .animation(.easeOut(duration: 0.2), value: editor.suggestions)
    }

    /// «страйп → Stripe ⌘↵»; кілька — «3 заміни ⌘↵», самі вони в підказці
    private struct RememberButton: View {
        let rules: [ReplacementRule]
        let action: () -> Void
        @State private var hovered = false

        var body: some View {
            Button(action: action) {
                HStack(spacing: 6) {
                    title.font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.middle)
                    Text("⌘↵").font(.system(size: 11, weight: .medium)).foregroundStyle(Color.white.opacity(0.45)).fixedSize()
                }
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(Capsule().fill(RGB.palette(0).color.opacity(hovered ? 0.28 : 0.16)))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .onHover { hovered = $0 }
            .help("Запам’ятати на майбутнє:\n" + rules.map { "\($0.from) → \($0.to)" }.joined(separator: "\n"))
            .accessibilityLabel("Запам’ятати заміну: " + rules.map { "\($0.from) на \($0.to)" }.joined(separator: ", "))
        }

        private var title: Text {
            if let rule = rules.first, rules.count == 1 {
                return Text(rule.from + " → ").foregroundStyle(Color.white.opacity(0.6))
                    + Text(rule.to).foregroundStyle(Color.white.opacity(0.95))
            }
            return Text("\(rules.count) \(rules.count < 5 ? "заміни" : "замін")").foregroundStyle(Color.white.opacity(0.95))
        }
    }

    private struct ActionButton: View {
        let title: String
        let key: String
        let primary: Bool
        let action: () -> Void
        @State private var hovered = false

        var body: some View {
            Button(action: action) {
                HStack(spacing: 6) {
                    Text(title).font(.system(size: 12, weight: .medium))
                        .fixedSize()
                        .foregroundStyle(Color.white.opacity(primary ? 0.95 : 0.7))
                    Text(key).font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.45))
                }
                .padding(.horizontal, 11)
                .frame(height: 24)
                .background(Capsule().fill(Color.white.opacity((primary ? 0.14 : 0) + (hovered ? 0.09 : 0))))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .onHover { hovered = $0 }
        }
    }
}
