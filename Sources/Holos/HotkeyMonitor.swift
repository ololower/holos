import AppKit

/// Клавіша-модифікатор для диктування.
/// - Тримати — запис; відпустити — вставити текст.
/// - Двічі коротко натиснути — запис без утримання; ще одне натискання — вставити, Esc — скасувати.
///
/// Під час утримання будь-яка інша клавіша скасовує запис — так не заважаємо звичайним комбінаціям
/// із цим модифікатором і даємо змогу скасувати через Esc. Без утримання інші клавіші не заважають:
/// руки вільні, можна перемикатися між вікнами.
final class HotkeyMonitor {
    var key: TriggerKey = .rightOption {
        didSet { reset(notify: true) }
    }
    /// Чи вмикати запис без утримання подвійним натисканням
    var handsFreeEnabled = true

    var onStart: (() -> Void)?
    var onFinish: (() -> Void)?
    var onCancel: (() -> Void)?
    /// ⌥ зараз натиснутий (не клавіша диктування): за ним вирішуємо, чи давати поправити текст
    private(set) var optionHeld = false {
        didSet { if optionHeld != oldValue { onOptionChange?() } }
    }
    var onOptionChange: (() -> Void)?
    var onHandsFree: (() -> Void)?
    /// Поправити останнє диктування (Settings.editShortcut)
    var onEditLast: (() -> Void)?
    private let editHotKey = GlobalHotKey()

    /// Коротше — це натискання, а не утримання (можливо, перше з подвійного)
    static let tapDuration = 0.3
    /// Скільки чекати на друге натискання
    static let doubleTapWindow = 0.35
    private static let escapeKeyCode: UInt16 = 53

    private enum State {
        case idle
        case holding(since: Date)
        /// Коротко натиснули й відпустили: запис іще йде, чекаємо на друге натискання
        case tapped
        case handsFree
        /// Натиснули, щоб завершити запис без утримання; чекаємо, доки відпустять
        case finishing
    }

    private var state = State.idle
    private var keyIsDown = false
    private var tapTimer: Timer?
    private var monitors: [Any] = []

    /// false — сполучення вже зайняла інша програма
    func setEditShortcut(_ shortcut: Shortcut?) -> Bool {
        editHotKey.onPress = { [weak self] in
            guard let self else { return }
            // Клавіша диктування може бути частиною сполучення (правий ⌃ чи ⌥): вона вже почала запис — він не потрібен
            switch self.state {
            case .holding, .tapped: self.cancel()
            default: break
            }
            self.onEditLast?()
        }
        return editHotKey.register(shortcut)
    }

    /// Глобальні монітори працюють лише з дозволом Accessibility; після його надання їх треба перевстановити
    func start() {
        stop()
        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] in self?.handle($0) }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] in self?.handle($0); return $0 }) {
            monitors.append(local)
        }
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
    }

    /// Запис закінчився не через клавішу (помилка, обмеження тривалості)
    func reset() {
        reset(notify: false)
    }

    private func reset(notify: Bool) {
        let wasActive: Bool
        if case .idle = state { wasActive = false } else { wasActive = true }
        tapTimer?.invalidate()
        state = .idle
        if notify && wasActive { onCancel?() }
    }

    private func handle(_ event: NSEvent) {
        if event.type == .keyDown {
            switch state {
            case .holding, .tapped:
                cancel()
            case .handsFree where event.keyCode == Self.escapeKeyCode:
                cancel()
            default:
                break
            }
            return
        }
        // ⌥ — «поправити текст перед вставкою»: запису не скасовує (правий — якщо не він клавіша диктування)
        if event.keyCode == 58 || (event.keyCode == 61 && key != .rightOption) {
            // Біти окремих клавіш: спільний .option лишається, поки тримають другий ⌥ — клавішу диктування
            let bits: UInt = key == .rightOption ? 0x20 : 0x60
            optionHeld = event.modifierFlags.rawValue & bits != 0
            return
        }
        guard event.keyCode == key.keyCode else {
            // Інший модифікатор під час утримання — це комбінація, а не диктування
            switch state {
            case .holding, .tapped: cancel()
            default: break
            }
            return
        }

        let pressed = key.isPressed(event.modifierFlags)
        if pressed && !keyIsDown {
            keyIsDown = true
            keyPressed()
        } else if !pressed && keyIsDown {
            keyIsDown = false
            keyReleased()
        }
    }

    private func keyPressed() {
        switch state {
        case .idle:
            state = .holding(since: Date())
            onStart?()
        case .tapped:
            tapTimer?.invalidate()
            state = .handsFree
            onHandsFree?()
        case .handsFree:
            state = .finishing
            onFinish?()
        case .holding, .finishing:
            break
        }
    }

    private func keyReleased() {
        switch state {
        case .holding(let since):
            if handsFreeEnabled && Date().timeIntervalSince(since) < Self.tapDuration {
                state = .tapped
                tapTimer = Timer.scheduledTimer(withTimeInterval: Self.doubleTapWindow, repeats: false) { [weak self] _ in
                    guard let self, case .tapped = self.state else { return }
                    self.cancel()
                }
            } else {
                state = .idle
                onFinish?()
            }
        case .finishing:
            state = .idle
        case .idle, .tapped, .handsFree:
            break
        }
    }

    private func cancel() {
        tapTimer?.invalidate()
        state = .idle
        onCancel?()
    }
}
