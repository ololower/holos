import AppKit
import SwiftUI

/// Плаваюча пігулка внизу екрана або капсула з текстом. Не активується й не перехоплює фокус і мишу —
/// інакше ⌘V потрапив би не в те вікно. Виняток — редагування: панель приймає клавіатуру, але програма,
/// у яку піде текст, лишається активною.
final class OverlayController {
    let model = OverlayModel()
    /// Капсула стягується в кульку, і галочку встигаєш помітити
    static let doneDuration = 0.75
    private let panel: OverlayPanel
    private var editing: ((String?) -> Void)?
    private var mouseMonitors: [Any] = []
    private var pendingHide: DispatchWorkItem?

    init() {
        panel = OverlayPanel(contentRect: NSRect(origin: .zero, size: OverlayLayout.panelSize),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.animationBehavior = .none
        panel.contentView = OverlayHostingView(rootView: OverlayView(model: model))
    }

    func show(_ phase: OverlayPhase) {
        pendingHide?.cancel()
        if !panel.isVisible {
            moveToActiveScreen()
            panel.orderFrontRegardless()
        }
        model.set(phase)
    }

    func hide(after delay: TimeInterval = 0) {
        pendingHide?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.model.set(.hidden)
            // Даємо анімації зникнення завершитися
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                guard self.model.phase == .hidden else { return }
                self.panel.orderOut(nil)
                self.model.endEditing()
            }
        }
        pendingHide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Капсула стає полем для правки: та, що вже на екрані, пігулка, що розгортається, або нова.
    /// `completion` отримує виправлений текст або nil, якщо скасовано; клавіатура на той час уже в програми.
    /// `suggest` — які заміни запропонувати для виправленого тексту, `save` — зберегти їх (⌘S), правка триває.
    func edit(_ text: String, suggest: ((String) -> [ReplacementRule])? = nil, save: (([ReplacementRule]) -> Void)? = nil,
              completion: @escaping (String?) -> Void) {
        pendingHide?.cancel()
        endEditing(nil)
        editing = completion
        let editor = InlineEditor(text)
        editor.suggest = suggest
        editor.onSave = save
        editor.onInsert = { [weak self, weak editor] in self?.endEditing(editor?.text) }
        editor.onCancel = { [weak self] in self?.endEditing(nil) }
        if !panel.isVisible { moveToActiveScreen() }
        model.beginEditing(editor)
        panel.acceptsKeyboard = true
        panel.makeKeyAndOrderFront(nil)
        for monitor in [
            NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved, handler: { [weak self] _ in self?.updateMouse() }),
            NSEvent.addLocalMonitorForEvents(matching: .mouseMoved, handler: { [weak self] in self?.updateMouse(); return $0 }),
        ] {
            if let monitor { mouseMonitors.append(monitor) }
        }
        updateMouse()
    }

    private func endEditing(_ text: String?) {
        guard let completion = editing else { return }
        editing = nil
        mouseMonitors.forEach(NSEvent.removeMonitor)
        mouseMonitors.removeAll()
        panel.ignoresMouseEvents = true
        // Клавіатуру система повертає програмі, лише коли панель зникає, — тож ховаємо й одразу показуємо знову
        panel.acceptsKeyboard = false
        panel.orderOut(nil)
        panel.orderFrontRegardless()
        model.finishEditing()
        completion(text)
    }

    /// Прозорі краї вікна не мають забирати кліки в того, що під ними
    private func updateMouse() {
        let size = LiveTextCard.size(of: model)
        let card = NSRect(x: panel.frame.midX - size.width / 2, y: panel.frame.minY + OverlayLayout.bottomInset,
                          width: size.width, height: size.height)
        let ignores = !card.contains(NSEvent.mouseLocation)
        if panel.ignoresMouseEvents != ignores { panel.ignoresMouseEvents = ignores }
    }

    /// Екран, на якому зараз курсор миші, — над Dock, по центру
    private func moveToActiveScreen() {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main else { return }
        let area = screen.visibleFrame
        panel.setFrameOrigin(NSPoint(x: area.midX - panel.frame.width / 2, y: area.minY + 12))
    }
}

/// Приймає клавіатуру лише під час редагування
private final class OverlayPanel: NSPanel {
    var acceptsKeyboard = false
    override var canBecomeKey: Bool { acceptsKeyboard }
}

/// Кнопки спрацьовують з першого кліку, навіть якщо клавіатура вже в іншій програмі
private final class OverlayHostingView: NSHostingView<OverlayView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
