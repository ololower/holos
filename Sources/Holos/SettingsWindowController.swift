import AppKit
import SwiftUI

/// Вікно налаштувань у стилі macOS: вкладки з іконками на панелі інструментів,
/// вікно підлаштовує висоту під вкладку
final class SettingsWindowController: NSWindowController {
    enum Tab: Int, CaseIterable {
        case general, microphone, recognition, replacements
    }

    private let tabs = SettingsTabViewController()

    init() {
        let window = NSWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable]
        window.toolbarStyle = .preference
        window.isReleasedWhenClosed = false
        super.init(window: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func select(_ tab: Tab) {
        tabs.selectedTabViewItemIndex = tab.rawValue
    }

    /// Показує вікно по центру екрана, на якому зараз курсор
    func show(_ tab: Tab? = nil) {
        guard let window else { return }
        if let tab { select(tab) }
        if !window.isVisible {
            window.centerOnMouseScreen()
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}

private final class SettingsTabViewController: NSTabViewController {
    init() {
        super.init(nibName: nil, bundle: nil)
        tabStyle = .toolbar
        addPane("Загальні", symbol: "gearshape", GeneralPane())
        addPane("Мікрофон", symbol: "mic", MicrophonePane())
        addPane("Розпізнавання", symbol: "waveform", RecognitionPane())
        addPane("Заміни", symbol: "arrow.triangle.swap", ReplacementsPane())
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private func addPane<Pane: View>(_ title: String, symbol: String, _ pane: Pane) {
        let index = tabViewItems.count
        // Вкладка змінила висоту без перемикання (перемикач показав чи сховав рядки, з'явилися дозволи,
        // вибрано інший рушій). NSHostingController про це не повідомляє: ні preferredContentSizeDidChange(for:),
        // ні KVO, а сама AppKit підганяла вікно під попередню висоту — увімкнули перемикач, і низ обрізано,
        // вимкнули — вміст з'їхав униз. Тож сигнал іде зі SwiftUI, а вікно підганяємо, коли оновлення закінчиться.
        let reporting = pane.onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { [weak self] _ in
            DispatchQueue.main.async { self?.fitWindowIfSelected(index) }
        }
        let controller = NSHostingController(rootView: reporting)
        controller.sizingOptions = .preferredContentSize
        controller.title = title
        let item = NSTabViewItem(viewController: controller)
        item.label = title
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        addTabViewItem(item)
    }

    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        fitWindow(to: tabViewItem?.viewController)
    }

    private func fitWindowIfSelected(_ index: Int) {
        guard index == selectedTabViewItemIndex else { return }
        fitWindow(to: tabViewItems[index].viewController)
    }

    private func fitWindow(to controller: NSViewController?) {
        view.window?.fit(controller)
    }
}

extension NSWindow {
    /// По центру екрана, на якому зараз курсор. Стандартний center() ставить вікно вище середини
    func centerOnMouseScreen() {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main else { return }
        let area = screen.visibleFrame
        setFrameOrigin(NSPoint(x: (area.midX - frame.width / 2).rounded(), y: (area.midY - frame.height / 2).rounded()))
    }

    func fitContent() { fit(contentViewController) }

    /// Підганяє вікно під вміст; верхній край лишається на місці, як у системних налаштуваннях
    func fit(_ controller: NSViewController?) {
        guard let size = controller?.preferredContentSize, size != .zero else { return }
        let content = frameRect(forContentRect: NSRect(origin: .zero, size: size))
        guard content.size != frame.size else { return }
        var target = frame
        target.origin.y += target.height - content.height
        target.size = content.size
        setFrame(target, display: true, animate: isVisible)
    }
}
