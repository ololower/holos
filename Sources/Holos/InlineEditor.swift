import AppKit
import SwiftUI

/// Редагований текст просто в капсулі: той самий шрифт, ширина й висота рядка, що й у тексту під час
/// диктування (LiveTextCard). ↵ — вставити, ⌥↵ чи ⇧↵ — новий рядок, esc — скасувати.
final class InlineEditor: NSObject, NSTextViewDelegate {
    let scrollView = NSScrollView()
    private let textView: EditorTextView
    var onInsert: (() -> Void)? { didSet { textView.onInsert = onInsert } }
    var onCancel: (() -> Void)? { didSet { textView.onCancel = onCancel } }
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
        onInsert = nil
        onCancel = nil
    }

    func textDidChange(_ notification: Notification) { onLayout?() }

    @objc private func scrolled() { onLayout?() }
}

private final class EditorTextView: NSTextView {
    var onInsert: (() -> Void)?
    var onCancel: (() -> Void)?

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

/// Швидкі дії під текстом: скасувати й вставити, з клавішами
struct EditorActions: View {
    let editor: InlineEditor

    var body: some View {
        HStack(spacing: 6) {
            Spacer(minLength: 0)
            ActionButton(title: "Скасувати", key: "esc", primary: false) { editor.onCancel?() }
            ActionButton(title: "Вставити", key: "↵", primary: true) { editor.onInsert?() }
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
