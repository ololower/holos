import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Сполучення клавіш, яке можна змінити в налаштуваннях
struct Shortcut: Codable, Equatable {
    var keyCode: UInt16
    /// NSEvent.ModifierFlags, лише ⌃⌥⇧⌘
    var modifiers: UInt

    static let editLast = Shortcut(keyCode: UInt16(kVK_ANSI_H), flags: [.control, .option])
    private static let allowed: NSEvent.ModifierFlags = [.control, .option, .shift, .command]

    init(keyCode: UInt16, flags: NSEvent.ModifierFlags) {
        self.keyCode = keyCode
        modifiers = flags.intersection(Self.allowed).rawValue
    }

    var flags: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: modifiers) }

    var carbonModifiers: UInt32 {
        var result = 0
        if flags.contains(.control) { result |= controlKey }
        if flags.contains(.option) { result |= optionKey }
        if flags.contains(.shift) { result |= shiftKey }
        if flags.contains(.command) { result |= cmdKey }
        return UInt32(result)
    }

    /// «⌃⌥H»: модифікатори в тому порядку, що й у меню macOS
    var title: String { Self.symbols(flags) + Self.keyName(keyCode) }

    /// Клавіша для пункту меню
    var menuKey: String { Self.keyName(keyCode).lowercased() }

    static func symbols(_ flags: NSEvent.ModifierFlags) -> String {
        [(NSEvent.ModifierFlags.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
            .filter { flags.contains($0.0) }.map(\.1).joined()
    }

    /// Чому це сполучення не годиться; nil — годиться. Воно діє в усіх програмах, тож ⌘C чи ⌃C забирати не можна
    var problem: String? {
        if Self.functionKeys[Int(keyCode)] == nil && Self.symbols(flags).count < 2 {
            return "Потрібні дві клавіші з ⌃ ⌥ ⇧ ⌘ і ще одна"
        }
        return isUsedBySystem ? "\(title) уже використовує macOS" : nil
    }

    private var isUsedBySystem: Bool {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr, let keys = list?.takeRetainedValue() as? [[String: Any]] else { return false }
        return keys.contains {
            $0[kHISymbolicHotKeyEnabled as String] as? Bool == true
                && $0[kHISymbolicHotKeyCode as String] as? Int == Int(keyCode)
                && $0[kHISymbolicHotKeyModifiers as String] as? Int == Int(carbonModifiers)
        }
    }

    // MARK: - Назва клавіші

    private static let functionKeys: [Int: String] = [
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8",
        kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15",
        kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20",
    ]
    private static let specialKeys: [Int: String] = [
        kVK_Space: "Пробіл", kVK_Return: "↩", kVK_ANSI_KeypadEnter: "⌅", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟", kVK_Escape: "⎋",
    ]

    /// Латинська літера навіть в українській розкладці — як у меню macOS
    private static func keyName(_ code: UInt16) -> String {
        if let name = functionKeys[Int(code)] ?? specialKeys[Int(code)] { return name }
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return "№\(code)" }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        var dead: UInt32 = 0, length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        let status = data.withUnsafeBytes {
            UCKeyTranslate($0.bindMemory(to: UCKeyboardLayout.self).baseAddress!, code, UInt16(kUCKeyActionDisplay), 0,
                           UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, characters.count, &length, &characters)
        }
        let name = String(utf16CodeUnits: characters, count: length).uppercased()
        return status == noErr && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? name : "№\(code)"
    }
}

/// Сполучення, яке діє в усіх програмах. Активна програма його не отримує
final class GlobalHotKey {
    var onPress: (() -> Void)?
    private var reference: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private static let signature: OSType = 0x484F_4C53 // HOLS

    init() {
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetEventDispatcherTarget(), { _, _, context in
            Unmanaged<GlobalHotKey>.fromOpaque(context!).takeUnretainedValue().onPress?()
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    deinit {
        unregister()
        if let handler { RemoveEventHandler(handler) }
    }

    /// false — сполучення вже зайняла інша програма
    @discardableResult
    func register(_ shortcut: Shortcut?) -> Bool {
        unregister()
        guard let shortcut else { return true }
        return RegisterEventHotKey(UInt32(shortcut.keyCode), shortcut.carbonModifiers, EventHotKeyID(signature: Self.signature, id: 1),
                                   GetEventDispatcherTarget(), 0, &reference) == noErr
    }

    func unregister() {
        if let reference { UnregisterEventHotKey(reference) }
        reference = nil
    }
}

// MARK: - Поле в налаштуваннях

/// Запис нового сполучення: клік, а тоді самі клавіші. Esc — лишити як було, ⌫ — вимкнути
final class ShortcutRecorder: ObservableObject {
    @Published private(set) var recording = false
    /// Модифікатори, які вже тримають
    @Published private(set) var held: NSEvent.ModifierFlags = []
    @Published private(set) var problem: String?
    private var monitor: Any?
    private var onChange: ((Shortcut?) -> Void)?

    func start(_ onChange: @escaping (Shortcut?) -> Void) {
        guard !recording else { return stop() }
        self.onChange = onChange
        problem = nil
        recording = true
        // Поки записуємо, Holos на свої клавіші не реагує
        AppStatus.shared.recordingShortcut = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            self?.handle(event)
            return nil
        }
    }

    func stop() {
        guard recording else { return }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        held = []
        recording = false
        AppStatus.shared.recordingShortcut = false
    }

    func handle(_ event: NSEvent) {
        let flags = event.modifierFlags.intersection([.control, .option, .shift, .command])
        guard event.type == .keyDown else {
            held = flags
            return
        }
        guard !event.isARepeat else { return }
        if flags.isEmpty, Int(event.keyCode) == kVK_Escape { return stop() }
        if flags.isEmpty, Int(event.keyCode) == kVK_Delete {
            onChange?(nil)
            return stop()
        }
        let shortcut = Shortcut(keyCode: event.keyCode, flags: flags)
        problem = shortcut.problem
        guard problem == nil else { return }
        onChange?(shortcut)
        stop()
    }
}

/// Рядок налаштувань зі сполученням, яке можна змінити
struct ShortcutRow: View {
    let title: String
    @Binding var shortcut: Shortcut?
    let standard: Shortcut
    /// Зареєструвати не вдалося: сполучення зайняла інша програма
    let taken: Bool
    @StateObject var recorder = ShortcutRecorder()

    var body: some View {
        LabeledContent {
            HStack(spacing: 6) {
                if shortcut != standard && !recorder.recording {
                    Button { shortcut = standard } label: { Image(systemName: "arrow.counterclockwise") }
                        .buttonStyle(.borderless)
                        .help("Повернути \(standard.title)")
                        .accessibilityLabel("Повернути \(standard.title)")
                }
                Button { recorder.start { shortcut = $0 } } label: {
                    Text(label).frame(minWidth: 64)
                }
                .help("Натисніть, щоб змінити")
                .accessibilityLabel("\(title): \(label)")
            }
        } label: {
            Text(title)
            if let note { Text(note.text).foregroundStyle(note.warning ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary)) }
        }
        .onDisappear { recorder.stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in recorder.stop() }
    }

    private var label: String {
        guard recorder.recording else { return shortcut?.title ?? "Вимкнено" }
        return recorder.held.isEmpty ? "Натисніть клавіші…" : Shortcut.symbols(recorder.held) + "…"
    }

    private var note: (text: String, warning: Bool)? {
        if let problem = recorder.problem { return (problem, true) }
        if recorder.recording { return ("Esc — лишити як було, ⌫ — вимкнути.", false) }
        if taken, let shortcut { return ("\(shortcut.title) уже зайняла інша програма", true) }
        return nil
    }
}
