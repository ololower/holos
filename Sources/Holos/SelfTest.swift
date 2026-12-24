import AppKit
import AVFoundation
import SwiftUI

/// Перевірка розпізнавання з файлу без інтерфейсу й мікрофона.
/// Аудіо проходить через той самий конвертер, що й запис із мікрофона.
enum SelfTest {
    /// Аудіофайл → 16 кГц моно тим самим конвертером, що й запис із мікрофона; nil — не відкрився
    static func samples(from file: String) -> [Float]? {
        guard let audioFile = try? AVAudioFile(forReading: URL(fileURLWithPath: file)) else { return nil }
        let format = audioFile.processingFormat
        guard let converter = AVAudioConverter(from: format, to: AudioRecorder.targetFormat),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096) else { return nil }
        converter.downmix = true
        var samples: [Float] = []
        while audioFile.framePosition < audioFile.length {
            do { try audioFile.read(into: buffer) } catch { break }
            if buffer.frameLength == 0 { break }
            samples += AudioRecorder.convert(buffer, with: converter)
        }
        return samples
    }

    /// Багато файлів однією моделлю — для замірів на журналі диктувань. `list` — шляхи до аудіо, по одному
    /// на рядок. На кожен файл — рядок JSON {"file", "text", "seconds"} у stdout.
    static func batch(list: String, engine type: SpeechEngine.Type, modelPath: String, language: String,
                      options: EngineOptions, tuning: ParakeetEngine.Tuning) -> Int32 {
        guard let content = try? String(contentsOfFile: list, encoding: .utf8) else {
            FileHandle.standardError.write("Не вдалося прочитати список \(list)\n".data(using: .utf8)!)
            return 1
        }
        let files = content.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.isEmpty }
        let engine = type.init()
        (engine as? ParakeetEngine)?.tuning = tuning
        do {
            try engine.load(path: modelPath)
        } catch {
            FileHandle.standardError.write("\(error.localizedDescription)\n".data(using: .utf8)!)
            return 1
        }
        engine.warmUp()
        for file in files {
            var text = ""
            var seconds = 0.0
            if let samples = samples(from: file), !samples.isEmpty {
                let start = Date()
                text = engine.transcribe(samples, language: language, options: options)
                seconds = Date().timeIntervalSince(start)
            }
            let row: [String: Any] = ["file": file, "text": text, "seconds": (seconds * 1000).rounded() / 1000]
            if let data = try? JSONSerialization.data(withJSONObject: row, options: [.sortedKeys, .withoutEscapingSlashes]),
               let line = String(data: data, encoding: .utf8) {
                print(line)
                fflush(stdout)
            }
        }
        return 0
    }

    /// Текст під час запису на готовому файлі: чернетка щоразу, коли «записано» ще `step` с, як у застосунку.
    /// Друкує час кожної чернетки й наприкінці — фінальний текст з усього запису
    static func previewSimulation(file: String, engine type: SpeechEngine.Type, modelPath: String, language: String, step: Double) -> Int32 {
        guard let samples = samples(from: file), !samples.isEmpty else {
            print("Не вдалося прочитати \(file)")
            return 1
        }
        guard let engine = type.init() as? LivePreviewEngine else {
            print("Рушій \(type.id) не показує текст під час диктування")
            return 1
        }
        do {
            try engine.load(path: modelPath)
        } catch {
            print(error.localizedDescription)
            return 1
        }
        engine.warmUp()
        engine.resetPreview()
        let stepSamples = Int(step * AudioRecorder.sampleRate)
        var times: [Double] = []
        for end in stride(from: stepSamples, through: samples.count, by: stepSamples) {
            let start = Date()
            let text = engine.preview(Array(samples[..<end]), language: language, options: EngineOptions()) { false }
            let seconds = Date().timeIntervalSince(start)
            times.append(seconds)
            print(String(format: "%6.1f с  %4.0f мс  %@", Double(end) / AudioRecorder.sampleRate, seconds * 1000, text))
        }
        let start = Date()
        let final = engine.transcribe(samples, language: language, options: EngineOptions())
        let finalSeconds = Date().timeIntervalSince(start)
        let sorted = times.sorted()
        print(String(format: "Чернеток: %d, середня %.0f мс, найдовша %.0f мс", times.count,
                     times.reduce(0, +) / Double(max(times.count, 1)) * 1000, (sorted.last ?? 0) * 1000))
        print(String(format: "Фінал за %.0f мс: %@", finalSeconds * 1000, final))
        return 0
    }

    static func run(file: String, engine type: SpeechEngine.Type, modelPath: String, language: String,
                    options: EngineOptions, warmUp: Bool = false) -> Int32 {
        let audioFile: AVAudioFile
        do {
            audioFile = try AVAudioFile(forReading: URL(fileURLWithPath: file))
        } catch {
            print("Не вдалося відкрити \(file): \(error.localizedDescription)")
            return 1
        }
        let format = audioFile.processingFormat
        guard let converter = AVAudioConverter(from: format, to: AudioRecorder.targetFormat),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096)
        else {
            print("Не вдалося налаштувати конвертер для \(format)")
            return 1
        }
        converter.downmix = true

        var samples: [Float] = []
        while audioFile.framePosition < audioFile.length {
            do { try audioFile.read(into: buffer) } catch { break }
            if buffer.frameLength == 0 { break }
            samples += AudioRecorder.convert(buffer, with: converter)
        }
        let seconds = Double(samples.count) / AudioRecorder.sampleRate
        print(String(format: "Аудіо: %.1f с (%.0f Гц → 16000 Гц)", seconds, format.sampleRate))

        let engine = type.init()
        let loadStart = Date()
        do {
            try engine.load(path: modelPath)
        } catch {
            print(error.localizedDescription)
            return 1
        }
        print(String(format: "Модель (%@) завантажено за %.2f с", type.id, Date().timeIntervalSince(loadStart)))
        if warmUp {
            let warmStart = Date()
            engine.warmUp()
            print(String(format: "Прогріто за %.2f с", Date().timeIntervalSince(warmStart)))
        }

        let whisper = engine as? Transcriber
        let prompt = options.text(Transcriber.prompt)
        if let whisper, !prompt.isEmpty {
            print("Підказка: \(whisper.tokenCount(prompt)) токенів з \(Transcriber.maxPromptTokens)")
        }
        let start = Date()
        let text = engine.transcribe(samples, language: language, options: options)
        let detected = whisper != nil && language == DictationLanguage.auto ? ", визначено: \(whisper?.lastLanguage ?? "?")" : ""
        print(String(format: "Розпізнано за %.2f с (мова: %@%@):", Date().timeIntervalSince(start), language, detected))
        print(text)
        let replaced = PluginManager.shared.textProcessor(text)
        if replaced != text {
            print("Після замін:")
            print(replaced)
        }
        return text.isEmpty ? 2 : 0
    }

    /// Те, що відбувається з текстом після whisper: заміни й пробіли за символами навколо курсора.
    /// `before`/`after` — символ перед і після курсора; «край» — початок чи кінець поля; без них — поле,
    /// яке не віддає цього через Accessibility.
    static func postprocess(_ text: String, replacements: Replacements, before: String?, after: String?) -> Int32 {
        print("Правил: \(replacements.rules.count)")
        let replaced = replacements.apply(to: text)
        print("Після замін: «\(replaced)»")
        func character(_ value: String?) -> Character? { value == "край" ? nil : value?.first }
        let around = before == nil && after == nil
            ? nil
            : TextInserter.Surroundings(before: character(before.map { $0 == "край" ? $0 : String($0.suffix(1)) } ?? "край"),
                                        after: character(after ?? "край"),
                                        window: before == "край" ? "" : String((before ?? "").suffix(12)))
        print("Вставиться: «\(TextInserter.prepared(replaced, around: around, names: replacements.names))»")
        return 0
    }

    /// Завантажує мовний пакет TinyASR без інтерфейсу — тим самим кодом, що й кнопка в налаштуваннях
    static func downloadTinyASR(_ id: String, to directory: URL) -> Int32 {
        guard let pack = TinyASRPack.all.first(where: { $0.id == id }) else {
            print("Немає пакета «\(id)». Доступні: \(TinyASRPack.all.map(\.id).joined(separator: ", "))")
            return 1
        }
        print("Завантажую \(pack.title) (\(pack.bytes / 1_000_000) МБ)…")
        var code: Int32?
        Task {
            do {
                try await TinyASRDownloader.install(pack, in: directory) { _ in }
                print("✓ \(directory.appendingPathComponent(pack.fileName).path)")
                code = 0
            } catch {
                print("Не вдалося: \(error.localizedDescription)")
                code = 1
            }
        }
        while code == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        return code ?? 1
    }

    /// Запис із мікрофона без інтерфейсу — тим самим AudioRecorder, що й під час диктування.
    /// Мікрофон береться з налаштувань Holos, якщо не вказано інший.
    static func record(seconds: TimeInterval, deviceUID: String) -> Int32 {
        let recorder = AudioRecorder()
        var failure: String?
        recorder.onFailure = { failure = $0 }
        let device = AudioDevices.resolve(preferredUID: deviceUID)
        let mode = deviceUID.isEmpty ? "автоматично" : (device?.uid == deviceUID ? "вибраний" : "вибраний від'єднаний, замість нього")
        print("Мікрофон (\(mode)): \(device?.name ?? "немає")")
        recorder.start(deviceUID: deviceUID, gains: Settings.shared.microphoneGains)
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))

        var samples: [Float]?
        recorder.stop { samples = $0 }
        while samples == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }

        if let failure {
            print("Помилка: \(failure)")
            return 1
        }
        let recorded = samples ?? []
        print(String(format: "Записано: %.2f с з %.1f с, RMS %.4f",
                     Double(recorded.count) / AudioRecorder.sampleRate, seconds, AudioRecorder.rms(recorded)))
        return recorded.isEmpty ? 2 : 0
    }

    /// Знімки кожного розділу вікна налаштувань у PNG (вікно на мить з'являється за межами екрана)
    @MainActor
    static func renderSettings(to directory: String) -> Int32 {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        // Темна тема: --render-settings <тека> -AppleInterfaceStyle Dark
        let dark = UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        // Звичайний стан після встановлення: дозволи надано (у тестового процесу їх немає)
        AppStatus.shared.microphoneAllowed = true
        AppStatus.shared.accessibilityAllowed = true
        let controller = SettingsWindowController()
        guard let window = controller.window else { return 1 }
        for (i, tab) in (SettingsWindowController.Tab.builtIn + SettingsWindowController.Tab.added(by: .shared)).enumerated() {
            controller.select(tab)
            guard snapshot(window, to: directory, name: "settings-\(i)") else { return 1 }
        }
        // Прокручений вміст не має налізати на назву розділу
        controller.select(.general)
        guard snapshot(window, to: directory, name: "settings-0-scrolled", scrolledBy: 330) else { return 1 }
        // Рядок сполучення: звичайний, змінений, вимкнений, зайнятий іншою програмою і під час запису
        let recorder = ShortcutRecorder()
        recorder.start { _ in }
        let failing = ShortcutRecorder()
        failing.start { _ in }
        if let copy = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0, context: nil,
                                       characters: "c", charactersIgnoringModifiers: "c", isARepeat: false, keyCode: 8) { failing.handle(copy) }
        let changed = Shortcut(keyCode: 14, flags: [.control, .shift])
        let rows = NSWindow(contentViewController: NSHostingController(rootView: Form {
            ShortcutRow(title: "Звичайне", shortcut: .constant(.editLast), standard: .editLast, taken: false)
            ShortcutRow(title: "Змінене", shortcut: .constant(changed), standard: .editLast, taken: false)
            ShortcutRow(title: "Вимкнене", shortcut: .constant(nil), standard: .editLast, taken: false)
            ShortcutRow(title: "Зайняте", shortcut: .constant(changed), standard: .editLast, taken: true)
            ShortcutRow(title: "Запис", shortcut: .constant(.editLast), standard: .editLast, taken: false, recorder: recorder)
            ShortcutRow(title: "Не годиться", shortcut: .constant(.editLast), standard: .editLast, taken: false, recorder: failing)
        }.formStyle(.grouped).frame(width: 500, height: 380)))
        let saved = snapshot(rows, to: directory, name: "shortcut-rows")
        recorder.stop()
        failing.stop()
        guard saved else { return 1 }
        // Справжнє вікно «Параметри моделі» — для вибраної моделі
        guard let active = ModelSettingsWindowController.shared.window,
              snapshot(active, to: directory, name: "model-window") else { return 1 }
        // Вікно моделі — для кожного рушія, і каталог, якщо він є
        for engine in SpeechEngines.available {
            let model = NSWindow(contentViewController: NSHostingController(rootView: ModelSettingsView(engine: engine)))
            model.title = engine.name
            guard snapshot(model, to: directory, name: "model-\(engine.id)") else { return 1 }
            guard let catalog = engine.catalog else { continue }
            let window = NSWindow(contentViewController: NSHostingController(rootView: catalog.view {}))
            guard snapshot(window, to: directory, name: "model-\(engine.id)-catalog") else { return 1 }
        }
        return 0
    }

    /// Правка останнього тексту після звичайної вставки: капсула вже стягнулася в кульку й має розгорнутися.
    /// Вона справді на екрані, тож на кілька секунд забирає клавіатуру
    @MainActor
    static func checkLastEdit() -> Int32 {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        NSApp.finishLaunching()
        var failed = false
        func wait(_ seconds: TimeInterval) {
            let end = Date().addingTimeInterval(seconds)
            while let event = NSApp.nextEvent(matching: .any, until: end, inMode: .default, dequeue: true) { NSApp.sendEvent(event) }
        }
        /// Ширина непрозорого на екрані, у пунктах
        func width(_ window: NSWindow) -> CGFloat {
            guard let view = window.contentView, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return 0 }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let columns = (0..<bitmap.pixelsWide).filter { x in
                stride(from: 0, to: bitmap.pixelsHigh, by: 2).contains { (bitmap.colorAt(x: x, y: $0)?.alphaComponent ?? 0) > 0.9 }
            }
            guard let first = columns.first, let last = columns.last else { return 0 }
            return CGFloat(last - first + 1) * view.bounds.width / CGFloat(bitmap.pixelsWide)
        }
        for live in [true, false] {
            // Кулька вже зникла; ще на екрані; зникла після попередньої правки
            for (name, pause, editedBefore) in [("після вставки", 1.6, false), ("поки видно кульку", 0.5, false), ("після правки", 1.6, true)] {
                let overlay = OverlayController()
                let known = Set(NSApp.windows.map(\.windowNumber))
                overlay.model.beginRecording(liveMode: live)
                overlay.show(.recording)
                if live { overlay.model.setLiveText("Треба перевірити", final: true) }
                wait(0.3)
                if editedBefore {
                    overlay.edit("Треба перевірити") { _ in }
                    wait(0.3)
                    overlay.model.editor?.onInsert?()
                }
                overlay.show(.done)
                overlay.hide(after: OverlayController.doneDuration)
                wait(pause)
                overlay.edit("Треба перевірити оплату") { _ in }
                wait(1)
                let window = NSApp.windows.first { $0.level == .statusBar && !known.contains($0.windowNumber) }
                let shown = window.map(width) ?? 0
                let ok = abs(shown - LiveTextCard.maxWidth) < 4 && window?.isKeyWindow == true
                print(ok ? "✓" : "✗", "\(live ? "текст" : "пігулка"), \(name): ширина \(Int(shown))")
                failed = failed || !ok
                overlay.model.editor?.onCancel?()
                overlay.hide()
                wait(0.5)
            }
        }
        return failed ? 1 : 0
    }

    /// Контракт дій у капсулі й плагінів. Без вікна, тож клавіатури не забирає
    @MainActor
    static func checkActions() -> Int32 {
        _ = NSApplication.shared
        var failed = false
        func check(_ name: String, _ ok: Bool) {
            print(ok ? "✓" : "✗", name)
            failed = failed || !ok
        }
        /// Дія, яка відповідає, коли скаже тест
        final class Probe: EditorAction {
            static let id = "probe"
            let help = ""
            var inputs: [ActionInput] = []
            var host: ActionHost?
            var enabled = true
            func offer(for input: ActionInput) -> ActionOffer { ActionOffer(title: "Проба", isEnabled: enabled) }
            func run(_ input: ActionInput, items: [ActionItem], host: ActionHost) {
                inputs.append(input)
                self.host = host
            }
        }
        func view(_ editor: InlineEditor) -> NSTextView { editor.scrollView.documentView as! NSTextView }
        func type(_ text: String, in editor: InlineEditor) {
            view(editor).insertText(text, replacementRange: NSRange(location: 0, length: (editor.text as NSString).length))
            editor.refreshOffers()
        }

        let probe = Probe()
        let editor = InlineEditor("один два три", actions: [probe], language: "uk")
        view(editor).setSelectedRange(NSRange(location: 5, length: 3))
        editor.run(probe)
        check("вхід: текст, виділення, оригінал, мова", probe.inputs == [ActionInput(
            text: "один два три", selectedRange: NSRange(location: 5, length: 3), original: "один два три", language: "uk")]
            && probe.inputs[0].selection == "два")
        check("поки працює — видно назву", editor.status == .running("Проба"))
        editor.run(probe)
        check("друга дія чекає на першу", probe.inputs.count == 1)
        check("заміна виділеного", probe.host?.replace(with: "двадцять два") == true && editor.text == "один двадцять два три")
        check("далі — заміна вже нового", probe.host?.replace(with: "2") == true && editor.text == "один 2 три")
        check("виділення", probe.host?.select(NSRange(location: 0, length: 4)) == true && view(editor).selectedRange() == NSRange(location: 0, length: 4))
        check("за межами тексту — ні", probe.host?.select(NSRange(location: 5, length: 50)) == false
            && probe.host?.replace(NSRange(location: 50, length: 1), with: "x") == false && editor.text == "один 2 три")
        probe.host?.finish()
        check("кінець без повідомлення", editor.status == nil)
        check("після кінця функції не діють", probe.host?.replace(with: "ще раз") == false && editor.text == "один 2 три")
        view(editor).setSelectedRange(NSRange(location: 0, length: 0))
        let first = probe.host
        editor.run(probe)
        first?.finish("Ще раз")
        check("запізніла відповідь не завершує наступної дії", editor.status == .running("Проба"))
        check("без виділення — nil, оригінал лишається", probe.inputs.last?.selection == nil && probe.inputs.last?.original == "один два три")
        check("заміна всього тексту", probe.host?.replace(with: "усе нове") == true && editor.text == "усе нове")
        type("правлю далі", in: editor)
        check("текст змінили тим часом — не затираємо", probe.host?.replace(with: "старе") == false
            && editor.text == "правлю далі" && editor.status == .failed("Текст уже змінено"))
        editor.run(probe)
        probe.host?.fail("Немає мережі")
        check("помилку видно", editor.status == .failed("Немає мережі"))
        probe.enabled = false
        let count = probe.inputs.count
        editor.run(probe)
        check("недоступна дія не запускається", probe.inputs.count == count)
        probe.enabled = true
        editor.run(probe)
        editor.finish()
        check("після вставки функції не діють", probe.host?.replace(with: "пізно") == false && editor.text == "правлю далі")

        // Дві дії разом: пропозиція однієї не ховає результату іншої
        var stored: [ReplacementRule] = []
        let save = SaveReplacementsAction(existing: { stored }, save: { stored += $0 })
        let both = InlineEditor("Треба перевірити страйп і філамент", actions: [probe, save])
        type("Треба перевірити Stripe і Filament", in: both)
        check("видно пропозицію другої дії", both.highlighted?.action === save && both.highlighted?.offer.items.count == 2)
        both.run(probe)
        probe.host?.finish("Готово")
        check("результат видно попри пропозицію", both.status == .done("Готово"))
        let menu = both.menu.menu(for: both)
        check("меню: обидві дії, частини, «Скасувати»", menu.items.map(\.title)
            == ["Проба", "Зберегти заміни", "страйп → Stripe", "філамент → Filament", "", "Скасувати"])
        menu.performActionForItem(at: 3)
        check("меню: зберігає лише вибране", stored.map(\.to) == ["Filament"])
        check("після однієї з двох видно другу", both.status == nil && both.highlighted?.offer.items.map(\.title) == ["страйп → Stripe"])
        both.run(save)
        check("потім «Збережено»", stored.map(\.to) == ["Filament", "Stripe"] && both.status == .done("Збережено"))
        both.run(save)
        check("більше нічого зберігати", stored.count == 2)

        // Плагіни — у власному сховищі, справжніх налаштувань тест не чіпає
        let suite = "\(Identity.id).check-actions"
        guard let defaults = UserDefaults(suiteName: suite) else { return 1 }
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let old = try? JSONEncoder().encode([ReplacementRule(from: "страйп", to: "Stripe")])
        defaults.set(old, forKey: "replacementRules")
        let plugins = PluginManager(PluginManager.all, defaults: defaults)
        let ids = plugins.infos.map(\.id), actions = plugins.actions, shortcuts = actions.compactMap(\.shortcut)
        check("плагіни: назви не повторюються", Set(ids).count == ids.count && Set(actions.map(\.id)).count == actions.count)
        check("плагіни: сполучення вільні й не повторюються", shortcuts.allSatisfy { s in
            !EditorShortcuts.reserved.contains(s) && shortcuts.filter { $0 == s }.count == 1
        })
        let tab = SettingsWindowController.Tab.plugin("replacements")
        func works(_ plugins: PluginManager) -> [Bool] {
            [plugins.textProcessor("це страйп") == "це Stripe", plugins.names == ["Stripe"], plugins.actions.contains { $0 is SaveReplacementsAction },
             SettingsWindowController.Tab.added(by: plugins).contains(tab)]
        }
        check("плагін увімкнено типово, старі заміни на місці", works(plugins) == [true, true, true, true])
        check("старі заміни лише прочитано", defaults.data(forKey: "plugin.replacements.rules") == nil && defaults.data(forKey: "replacementRules") == old)
        let process = plugins.textProcessor
        plugins.setEnabled(false, "replacements")
        check("вимкнули — зникло все: обробка, назви, дія, розділ", works(plugins) == [false, false, false, false])
        check("розпочате диктування закінчується, як почалося", process("це страйп") == "це Stripe")
        let without = InlineEditor("страйп", actions: plugins.actions)
        type("Stripe", in: without)
        check("вимкнули — у капсулі лише «Скасувати»", without.highlighted == nil && without.menu.menu(for: without).items.map(\.title) == ["Скасувати"])
        let restarted = PluginManager(PluginManager.all, defaults: defaults)
        check("після перезапуску так і вимкнено", works(restarted) == [false, false, false, false])
        restarted.setEnabled(true, "replacements")
        check("увімкнули — повернулося з даними", works(restarted) == [true, true, true, true])
        restarted.plugin(ReplacementsPlugin.self)?.rules.append(ReplacementRule(from: "кубер", to: "Kubernetes"))
        let saved = PluginManager(PluginManager.all, defaults: defaults)
        check("нове зберігається у власному місці", saved.textProcessor("страйп і кубер") == "Stripe і Kubernetes" && defaults.data(forKey: "replacementRules") == old)

        // Перехід на новий ідентифікатор
        let before: [String: Any] = ["language": "uk", "handsFree": false, "replacementRules": old ?? Data(), "watchdogBuild": "1"]
        func fresh() { defaults.removePersistentDomain(forName: suite) }
        fresh()
        defaults.set("en", forKey: "language")
        Identity.migrate(from: before, to: defaults, domain: suite, persist: true)
        let moved = defaults.persistentDomain(forName: suite) ?? [:]
        check("перенесено налаштування, нові значення важливіші", moved["language"] as? String == "en" && moved["handsFree"] as? Bool == false
            && moved["replacementRules"] as? Data == old && moved["watchdogBuild"] == nil)
        defaults.removeObject(forKey: "handsFree")
        Identity.migrate(from: before, to: defaults, domain: suite, persist: true)
        check("переносимо лише раз", defaults.persistentDomain(forName: suite)?["handsFree"] == nil)

        // Оновлення не перериває диктування
        let updater = Updater()
        var busy = true, installs = 0
        updater.isBusy = { busy }
        check("під час диктування оновлення чекає", updater.postpone { installs += 1 })
        updater.resumePostponed()
        check("і далі чекає, поки диктування триває", installs == 0)
        busy = false
        updater.resumePostponed()
        updater.resumePostponed()
        check("після диктування ставиться, один раз", installs == 1)
        check("без диктування — одразу", !updater.postpone { installs += 1 } && installs == 1)
        return failed ? 1 : 0
    }

    /// Запис сполучення й справжнє спрацювання системної гарячої клавіші
    @MainActor
    static func checkShortcuts() -> Int32 {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        var failed = false
        func check(_ name: String, _ ok: Bool) {
            print(ok ? "✓" : "✗", name)
            failed = failed || !ok
        }
        func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags, _ type: NSEvent.EventType = .keyDown) -> NSEvent {
            NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                             characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!
        }
        check("назва ⌃⌥H", Shortcut.editLast.title == "⌃⌥H")
        check("назва ⌃⇧⌘Пробіл", Shortcut(keyCode: 49, flags: [.command, .shift, .control, .capsLock]).title == "⌃⇧⌘Пробіл")
        check("⌘C забрати не можна", Shortcut(keyCode: 8, flags: .command).problem != nil)
        check("⇧⌘4 зайняте системою", Shortcut(keyCode: 21, flags: [.command, .shift]).problem?.contains("macOS") == true)
        check("F19 без модифікаторів можна", Shortcut(keyCode: 80, flags: []).problem == nil)
        let data = try? JSONEncoder().encode(Shortcut?.none)
        check("вимкнене зберігається", data.flatMap { try? JSONDecoder().decode(Shortcut?.self, from: $0) } == .some(nil))

        let recorder = ShortcutRecorder()
        var changes: [Shortcut?] = []
        recorder.start { changes.append($0) }
        check("запис зупиняє клавіші Holos", AppStatus.shared.recordingShortcut)
        recorder.handle(key(59, [.control], .flagsChanged))
        check("видно, що тримають", Shortcut.symbols(recorder.held) == "⌃")
        recorder.handle(key(8, .command))
        check("погане — пояснення, запис триває", recorder.problem != nil && recorder.recording && changes.isEmpty)
        recorder.handle(key(14, [.control, .option]))
        check("нове сполучення", changes == [Shortcut(keyCode: 14, flags: [.control, .option])] && !recorder.recording)
        check("клавіші Holos знову діють", !AppStatus.shared.recordingShortcut)
        recorder.start { changes.append($0) }
        recorder.handle(key(53, []))
        check("Esc лишає як було", changes.count == 1 && !recorder.recording)
        recorder.start { changes.append($0) }
        recorder.handle(key(51, []))
        check("⌫ вимикає", changes.count == 2 && changes.last == .some(nil))

        // Натискання ⌃⌥⇧F19 від імені системи: такого сполучення ніхто не використовує
        let hotKey = GlobalHotKey()
        var pressed = 0
        hotKey.onPress = { pressed += 1 }
        func wait(_ seconds: Double) {
            let end = Date().addingTimeInterval(seconds)
            while let event = NSApp.nextEvent(matching: .any, until: end, inMode: .default, dequeue: true) { NSApp.sendEvent(event) }
        }
        func press() {
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: nil, virtualKey: 80, keyDown: down)
                // F-клавіші завжди приходять з ознакою fn; без неї система сполучення не впізнає
                event?.flags = [.maskControl, .maskAlternate, .maskShift, .maskSecondaryFn]
                event?.post(tap: .cghidEventTap)
                wait(0.05)
            }
            wait(0.5)
        }
        check("реєструється", hotKey.register(Shortcut(keyCode: 80, flags: [.control, .option, .shift])))
        press()
        check("спрацьовує один раз", pressed == 1)
        hotKey.unregister()
        press()
        check("після вимкнення не спрацьовує", pressed == 1)
        return failed ? 1 : 0
    }

    /// Таблиця замін: «+», введення, «−», ⌘Z — справжніми подіями миші у вікні. Змінює налаштування, тому
    /// працює лише в копії застосунку з іншим CFBundleIdentifier
    @MainActor
    static func checkReplacements() -> Int32 {
        guard !Identity.isOfficial else {
            print("Запускайте в копії Holos.app з іншим CFBundleIdentifier")
            return 1
        }
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        guard let plugin = PluginManager.shared.plugin(ReplacementsPlugin.self) else { return 1 }
        plugin.rules = (1...30).map { ReplacementRule(from: "слово\($0)", to: "Назва\($0)") }
        let controller = SettingsWindowController()
        guard let window = controller.window else { return 1 }
        controller.select(.plugin("replacements"))
        window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        window.orderFrontRegardless()
        func wait(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        func click(_ x: CGFloat, _ y: CGFloat) {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let event = NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: window.frame.height - y), modifierFlags: [],
                                                  timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                  context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                    NSApp.postEvent(event, atStart: false)
                }
            }
            let end = Date().addingTimeInterval(0.4)
            while Date() < end, let event = NSApp.nextEvent(matching: .any, until: end, inMode: .default, dequeue: true) {
                NSApp.sendEvent(event)
            }
        }
        var failed = false
        func check(_ name: String, _ ok: Bool) {
            print(ok ? "✓" : "✗", name)
            failed = failed || !ok
        }
        wait(1)
        click(251, 458)
        wait(1)
        check("«+» додає рядок", plugin.rules.count == 31)
        let field = window.firstResponder as? NSTextView
        check("одразу можна писати", field != nil)
        field?.insertText("кубер", replacementRange: NSRange(location: NSNotFound, length: 0))
        wait(0.3)
        check("текст у новому рядку", plugin.rules.last?.from == "кубер")
        window.makeFirstResponder(nil)
        click(278, 458)
        wait(0.5)
        check("«−» видаляє вибраний", plugin.rules.count == 30)
        window.undoManager?.undo()
        wait(0.3)
        check("⌘Z повертає його", plugin.rules.count == 31 && plugin.rules.last?.from == "кубер")
        window.undoManager?.redo()
        wait(0.3)
        check("⇧⌘Z видаляє знову", plugin.rules.count == 30)
        window.orderOut(nil)
        return failed ? 1 : 0
    }

    /// Власне вікно таким, як його бачить користувач: cacheDisplay не малює скла й інших матеріалів системи.
    /// CGWindowListCreateImage в SDK позначено недоступною, але для власних вікон вона працює і без дозволу
    @MainActor
    private static func screenImage(of window: NSWindow) -> NSBitmapImageRep? {
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        if let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"),
           // 8 — лише це вікно, 1 — без тіні
           let image = unsafeBitCast(symbol, to: Capture.self)(.null, 8, UInt32(window.windowNumber), 1)?.takeRetainedValue(),
           image.width > 1 {
            return NSBitmapImageRep(cgImage: image)
        }
        guard let view = window.contentView?.superview, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap
    }

    /// Знімок вікна разом із заголовком; вікно на мить з'являється за межами екрана
    @MainActor
    private static func snapshot(_ window: NSWindow, to directory: String, name: String, scrolledBy offset: CGFloat = 0) -> Bool {
        window.isReleasedWhenClosed = false
        window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        window.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        defer { window.orderOut(nil) }
        if offset > 0 {
            func scrollViews(_ view: NSView) -> [NSScrollView] { (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews) }
            guard let scroll = window.contentView.map(scrollViews)?.max(by: { $0.frame.width < $1.frame.width }) else { return false }
            scroll.contentView.scroll(to: NSPoint(x: 0, y: scroll.contentView.bounds.minY + offset))
            scroll.reflectScrolledClipView(scroll.contentView)
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        }
        guard let bitmap = screenImage(of: window) else { return false }
        let path = (directory as NSString).appendingPathComponent("\(name).png")
        guard let png = bitmap.representation(using: .png, properties: [:]),
              (try? png.write(to: URL(fileURLWithPath: path))) != nil else { return false }
        print("Збережено: \(path) (\(Int(window.frame.width))×\(Int(window.frame.height)))")
        return true
    }

    /// Анімація тексту під час диктування покадрово, 60 кадрів на секунду: PNG у `directory`, щоб зібрати
    /// відео. `drafts` — файл, який друкує --preview-simulation: «секунда  час  текст» і фінал
    @MainActor
    static func renderLiveText(drafts: String, to directory: String) -> Int32 {
        guard let content = try? String(contentsOfFile: drafts, encoding: .utf8) else { return 1 }
        var steps: [(time: TimeInterval, text: String, final: Bool)] = []
        for line in content.split(separator: "\n") {
            if let match = line.firstMatch(of: #/^\s*([\d.]+) с\s+\d+ мс\s+(.*)$/#), let time = Double(match.1) {
                steps.append((time, String(match.2), false))
            } else if let match = line.firstMatch(of: #/^Фінал за \d+ мс: (.*)$/#) {
                steps.append(((steps.last?.time ?? 0) + 0.8, String(match.1), true))
            }
        }
        guard let end = steps.last?.time else { return 1 }
        let model = OverlayModel()
        model.beginRecording(liveMode: true)
        model.set(.recording, at: 0)
        var next = 0
        for frame in 0..<Int((end + 1.1) * 60) {
            let time = Double(frame) / 60
            while next < steps.count, steps[next].time <= time {
                let step = steps[next]
                if step.final { model.set(.done, at: time) }
                if !step.text.isEmpty { model.setLiveText(step.text, final: step.final, at: time) }
                next += 1
            }
            if let last = steps.dropLast().last, model.phase == .recording, time > last.time + 0.4 { model.set(.transcribing, at: time) }
            model.push(rms: 0.05, at: time)
            let ok = autoreleasepool { () -> Bool in
                let renderer = ImageRenderer(content: LiveTextCard(model: model, time: time)
                    .frame(width: 500, height: 200, alignment: .bottom).padding(10).background(Color(white: 0.88)))
                renderer.scale = 2
                guard let image = renderer.cgImage,
                      let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return false }
                let path = (directory as NSString).appendingPathComponent(String(format: "%05d.png", frame))
                return (try? png.write(to: URL(fileURLWithPath: path))) != nil
            }
            guard ok else { return 1 }
        }
        return 0
    }

    /// Правка перед вставкою на справжній панелі: кадри розгортання в `directory`, клавіші й повернення
    /// клавіатури активній програмі. Кілька секунд клавіатура належить панелі.
    @MainActor
    static func checkEditing(to directory: String) -> Int32 {
        let short = "Привіт, це перевірка правки перед вставкою"
        let long = "Напиши там ще на сторінці коротку інструкцію і також зроби, щоб дизайн був в якомусь мінімалістичному стилі тієї адмінки, але типу гарний. Крім того, я би хотів ще додати три світлодіоди."
        var failures = 0
        func check(_ name: String, _ ok: Bool) {
            print((ok ? "✓ " : "✗ ") + name)
            if !ok { failures += 1 }
        }
        func wait(_ seconds: TimeInterval) {
            // Події роздає NSApp, тож просто крутити RunLoop не досить
            let end = Date().addingTimeInterval(seconds)
            while let event = NSApp.nextEvent(matching: .any, until: end, inMode: .default, dequeue: true) {
                // Клавіші тест надсилає сам, повз чергу; у черзі — лише справжня клавіатура, і вона псувала б перевірку
                if [.keyDown, .keyUp, .flagsChanged].contains(event.type) { continue }
                NSApp.sendEvent(event)
            }
        }
        func front() -> pid_t? { NSWorkspace.shared.frontmostApplication?.processIdentifier }
        func key(_ window: NSWindow, _ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = []) {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                                               characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
            else { return }
            NSApp.sendEvent(event)
        }
        func snapshot(_ window: NSWindow, _ name: String) {
            guard let view = window.contentView, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try? bitmap.representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: (directory as NSString).appendingPathComponent(name + ".png")))
        }

        NSApp.finishLaunching()
        for (name, live, text) in [("text", true, long), ("scroll", true, long + " " + long + " " + long), ("pill", false, short), ("hidden", false, short)] {
            let overlay = OverlayController()
            let known = Set(NSApp.windows.map(\.windowNumber))
            overlay.model.beginRecording(liveMode: live)
            if name != "hidden" {
                overlay.show(.recording)
                if live { overlay.model.setLiveText(String(text.dropLast(12))) }
                wait(1)
                overlay.show(.transcribing)
                wait(0.6)
            }
            let before = front()
            var result: String??
            overlay.edit(text) { result = .some($0) }
            guard let window = NSApp.windows.first(where: { $0.isVisible && $0.level == .statusBar && ($0.isKeyWindow || !known.contains($0.windowNumber)) })
            else { print("✗ \(name): панелі немає"); return 1 }
            for frame in 0..<6 {
                snapshot(window, "\(name)-\(frame)")
                wait(0.07)
            }
            wait(1.8)
            snapshot(window, "\(name)-ready")
            if name == "scroll", let editor = overlay.model.editor {
                check("\(name): видно кінець тексту", editor.hidden.above > 0 && editor.hidden.below < 1)
                key(window, 126, "\u{F700}", [.command, .numericPad, .function])
                wait(0.4)
                snapshot(window, "\(name)-top")
                check("\(name): ⌘↑ прокручує на початок", editor.hidden.above < 1 && editor.hidden.below > 0)
                key(window, 125, "\u{F701}", [.command, .numericPad, .function])
                wait(2)
            }
            check("\(name): клавіатура в панелі", window.isKeyWindow)
            check("\(name): активна програма та сама", front() == before)
            check("\(name): після появи не перемальовується", overlay.model.resting)
            key(window, 7, "!")
            key(window, 36, "\r", .option)
            key(window, 7, "я")
            check("\(name): набір і ⌥↵", overlay.model.editor?.text == text + "!\nя")
            wait(0.8)
            snapshot(window, "\(name)-typed")
            if name == "hidden" {
                key(window, 0, "a", .command)
                key(window, 7, "к")
                check("\(name): ⌘A працює", overlay.model.editor?.text == "к")
                key(window, 53, "\u{1b}")
                check("\(name): esc скасовує", result == .some(nil))
                overlay.hide()
            } else {
                key(window, 36, "\r")
                check("\(name): ↵ вставляє виправлене", result == .some(text + "!\nя"))
                overlay.show(.done)
                overlay.hide(after: 0.8)
            }
            check("\(name): клавіатуру повернуто", !window.isKeyWindow && front() == before)
            wait(0.5)
            snapshot(window, "\(name)-after")
            wait(1.2)
            check("\(name): капсула сховалася", !window.isVisible && overlay.model.editor == nil)
        }
        for (name, old, new, expected) in [
            ("одне слово двома способами", "якусь меделю, а медель ця нова", "якусь меделю, а меделю ця нова", "медель → меделю"),
            ("однакові правки — одна заміна", "відкрий кубер і знову кубер", "відкрий Kubernetes і знову Kubernetes", "кубер → Kubernetes"),
            ("дві помилки поруч", "це клевіатурні сенбокси тут", "це клавіатурні сендбокси тут", "клевіатурні → клавіатурні; сенбокси → сендбокси"),
            ("інше закінчення справжнього слова", "новий сторінка", "нова сторінка", ""),
            ("інше справжнє слово", "ваза тут і там", "база тут і там", ""),
        ] {
            let rules = ReplacementSuggestions.make(from: old, to: new, existing: []).map { "\($0.from) → \($0.to)" }
            check("пропозиції: \(name)", rules.joined(separator: "; ") == expected)
        }
        // Виправили назву — капсула пропонує заміну; ⌘S зберігає й лишає капсулу відкритою, ↵ вставляє
        let wrong = "Треба перевірити страйп і філамент"
        for (name, right, expected) in [("save", "Треба перевірити Stripe і філамент", ["страйп → Stripe"]),
                                        ("several", "Треба перевірити Stripe і Filament", ["страйп → Stripe", "філамент → Filament"]),
                                        ("rephrase", "Треба перевірити банк і філамент", [])] {
            let overlay = OverlayController()
            let known = Set(NSApp.windows.map(\.windowNumber))
            var result: String??
            var stored: [ReplacementRule] = []
            overlay.edit(wrong, actions: [SaveReplacementsAction(existing: { stored }, save: { stored += $0 })]) { result = .some($0) }
            guard let window = NSApp.windows.first(where: { $0.isVisible && $0.level == .statusBar && !known.contains($0.windowNumber) }),
                  let editor = overlay.model.editor else { print("✗ \(name): панелі немає"); return 1 }
            func titles(_ rules: [ReplacementRule]) -> [String] { rules.map { "\($0.from) → \($0.to)" } }
            wait(0.5)
            key(window, 0, "a", .command)
            right.forEach { key(window, 7, String($0)) }
            wait(0.8)
            snapshot(window, "\(name)-suggested")
            check("\(name): пропозиції \(expected)", (editor.highlighted?.offer.items.map(\.title) ?? []) == expected)
            let anchor = MenuAnchor()
            let items = anchor.menu(for: editor).items
            check("\(name): меню", items.first?.isEnabled == !expected.isEmpty && items.last?.title == "Скасувати"
                && items.first?.title == (expected.count == 1 ? "Зберегти заміну" : "Зберегти заміни")
                && items.first?.keyEquivalent == "s" && items.first?.keyEquivalentModifierMask == .command
                && (expected.count < 2 || items[1...expected.count].map(\.title) == expected)
                && items.count == (expected.count > 1 ? 3 + expected.count : 3))
            if name == "several" {
                editor.showsHint = true
                wait(0.3)
                snapshot(window, "\(name)-hint")
                editor.showsHint = false
                // Стрілка справді відкриває меню над капсулою; воно на мить з'являється на екрані
                var opened: NSRect?
                let observer = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
                    let menu = note.object as? NSMenu
                    let timer = Timer(timeInterval: 0.3, repeats: false) { _ in
                        opened = NSApp.windows.first { $0.isVisible && $0.level == .popUpMenu }?.frame
                        menu?.cancelTracking()
                    }
                    RunLoop.main.add(timer, forMode: .common)
                }
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    NSEvent.mouseEvent(with: type, location: NSPoint(x: 527, y: 42), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
                        .map { NSApp.postEvent($0, atStart: false) }
                }
                wait(1)
                let clicked = opened
                // ⌘K відкриває те саме меню на тому самому місці; «л» — та сама клавіша в українській розкладці
                opened = nil
                key(window, 40, "л", .command)
                wait(0.3)
                check("\(name): ⌘K відкриває те саме меню", opened != nil && opened == clicked)
                check("\(name): ⌘K не змінює тексту", editor.text == right)
                opened = clicked
                NotificationCenter.default.removeObserver(observer)
                print("меню:", opened.map { "\($0)" } ?? "немає", "панель:", window.frame, "екран:", window.screen?.visibleFrame ?? .zero)
                check("\(name): стрілка відкриває меню", opened.map { menu in
                    // Кнопка лишається видною: меню вище за неї
                    menu.minY >= window.frame.minY + 54 && window.screen?.frame.contains(menu) == true
                } ?? false)
                check("\(name): після меню клавіатура в капсулі", window.isKeyWindow && result == nil)
            }
            // «і» — та сама клавіша в українській розкладці
            key(window, 1, "і", .command)
            wait(0.4)
            snapshot(window, "\(name)-saved")
            check("\(name): ⌘S зберігає й не вставляє", titles(stored) == expected && result == nil && editor.text == right)
            check("\(name): після збереження", editor.status == (expected.isEmpty ? nil : .done("Збережено")) && editor.highlighted == nil)
            key(window, 1, "і", .command)
            check("\(name): повторне ⌘S не дублює", stored.count == expected.count)
            key(window, 36, "\r")
            check("\(name): ↵ вставляє", result == .some(right))
            overlay.hide()
            wait(0.6)
        }
        return failures == 0 ? 0 : 1
    }

    /// Два диктування від появи капсули до зникнення: слова, ⌥ передумали, ⌥ вдруге, розпізнавання, правка, вставка.
    /// Кадри й list.txt для ffmpeg (concat) — у `directory`. Правка на мить забирає клавіатуру
    @MainActor
    static func renderMotion(to directory: String, live: Bool) -> Int32 {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        NSApp.finishLaunching()
        let overlay = OverlayController()
        let model = overlay.model
        let text = "Треба перевірити оплату через Stripe і потім написати коротку інструкцію для всієї команди"
        var steps: [(TimeInterval, () -> Void)] = [
            (0.2, { model.beginRecording(liveMode: live); overlay.show(.recording) }),
            (2.2, { model.arm(true) }),
            (3.2, { model.arm(false) }),
            (5.2, { model.arm(true) }),
            (6.2, { overlay.show(.transcribing) }),
            (6.7, { overlay.edit(text) { _ in } }),
            (8.7, { model.editor?.onInsert?(); overlay.show(.done); overlay.hide(after: OverlayController.doneDuration) }),
            // Новий запис, поки кулька ще на екрані, і вставка без правки
            (9.3, { model.beginRecording(liveMode: live); overlay.show(.recording) }),
            (11, { overlay.show(.transcribing) }),
            (11.4, { overlay.show(.done); overlay.hide(after: OverlayController.doneDuration) }),
        ]
        if live {
            for (at, draft) in [(0.9, "Треба перевірити"), (1.5, "Треба перевірити оплату через"), (3.4, "Треба перевірити оплату через Stripe і потім"),
                                (4.0, "Треба перевірити оплату через Stripe і потім написати коротку"), (4.6, text), (9.9, "Надішли"), (10.3, "Надішли це команді сьогодні")] {
                steps.append((at, { model.setLiveText(draft, final: true) }))
            }
        }
        steps.sort { $0.0 < $1.0 }
        let start = Date()
        var frames: [(TimeInterval, NSBitmapImageRep)] = []
        while Date().timeIntervalSince(start) < 12.8 {
            let now = Date().timeIntervalSince(start)
            while let step = steps.first, step.0 <= now { steps.removeFirst().1() }
            if now < 6 || now > 9.3 { model.push(rms: Float(0.03 + 0.05 * abs(sin(now * 5)))) }
            let end = Date().addingTimeInterval(0.02)
            while let event = NSApp.nextEvent(matching: .any, until: end, inMode: .default, dequeue: true) { NSApp.sendEvent(event) }
            guard let view = NSApp.windows.first(where: { $0.level == .statusBar })?.contentView,
                  let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            frames.append((Date().timeIntervalSince(start), bitmap))
        }
        var list = ""
        for (i, frame) in frames.enumerated() {
            let name = String(format: "%04d.png", i)
            try? frame.1.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: directory).appendingPathComponent(name))
            list += "file '\(name)'\nduration \(i + 1 < frames.count ? frames[i + 1].0 - frame.0 : 0.05)\n"
        }
        try? list.write(toFile: directory + "/list.txt", atomically: true, encoding: .utf8)
        print("Кадрів: \(frames.count)")
        return frames.isEmpty ? 1 : 0
    }

    /// Аркуш із ключовими кадрами пігулки: (підпис, фази, коли змінилася остання, гучність, момент кадру)
    @MainActor
    static func renderOverlay(to path: String) -> Int32 {
        let frames: [(String, [OverlayPhase], TimeInterval, Float?, TimeInterval)] = [
            ("Запис — тиша", [.recording], -10, 0.0005, 0),
            ("Запис — говорите", [.recording], -10, 0.08, 0.02),
            ("Запис — інший момент", [.recording], -10, 0.08, 0.09),
            ("Запис без утримання", [.recording, .handsFree], -10, 0.08, 0.02),
            ("Запис — після нього правка", [.recording], -10, 0.08, 0.02),
            ("Перехід у розпізнавання", [.recording, .transcribing], 0, 0.08, 0.17),
            ("Розпізнавання", [.recording, .transcribing], -10, nil, 0.3),
            ("Розпізнавання +0,25 с", [.recording, .transcribing], -10, nil, 0.55),
            ("Готово", [.transcribing, .done], -10, nil, 0),
            ("Помилка запису", [.recording, .failed], -10, nil, 0),
        ]
        let rows = frames.map { label, phases, changedAt, rms, time -> (String, OverlayModel, TimeInterval) in
            let model = OverlayModel()
            phases.forEach { model.set($0, at: changedAt) }
            if label.contains("правка") { model.arm(true, at: -10) }
            if let rms { model.push(rms: rms, at: 0) }
            return (label, model, time)
        }
        // Текст під час диктування: (підпис, фази, чернетки з моментом появи, момент кадру)
        let short = "Привіт, це перевірка"
        let long = "Напиши там ще на сторінці коротку інструкцію і також зроби, щоб дизайн був в якомусь мінімалістичному стилі тієї адмінки, але типу гарний. Крім того, я би хотів ще додати до плати три інформаційних світлодіоди. Підкажи, як мені саме їх підключити"
        let texts: [(String, [OverlayPhase], [(String, TimeInterval)], TimeInterval)] = [
            ("Текст — ще нічого не почуто", [.recording], [], 1),
            ("Текст — перші слова", [.recording], [("Привіт,", 0), (short, 0.9)], 1.15),
            ("Текст — усталився", [.recording], [(short, 0)], 3),
            ("Текст — довгий", [.recording, .handsFree], [(String(long.dropLast(30)), 0), (long, 2.6)], 2.8),
            ("Текст — довгий +0,7 с", [.recording, .handsFree], [(String(long.dropLast(30)), 0), (long, 2.6)], 3.4),
            ("Текст — новий рядок, мить", [.recording], [("Напиши там ще на сторінці коротку інструкцію і також зроби, щоб", 0), ("Напиши там ще на сторінці коротку інструкцію і також зроби, щоб дизайн був", 2)], 2.2),
            ("Текст — понад 8 рядків", [.recording], [(long + ". " + long + ". " + long, 0)], 3),
            ("Текст — розпізнавання", [.recording, .transcribing], [(long, 0)], 3.3),
            ("Текст — розпізнавання, коротко", [.recording, .transcribing], [(short, 0)], 3.3),
            ("Текст — заміна слова, мить", [.recording], [("Привіт, це перевірка нового режиму", 0), ("Привіт, це перевірка мого режиму тексту", 2)], 2.2),
            ("Текст — помилка запису", [.recording, .failed], [("Мікрофон не передає звук", 0)], 1),
            ("Текст — після запису правка", [.recording], [(short, 0)], 3),
            ("Текст — готово", [.transcribing, .done], [(long, 0), (long.replacingOccurrences(of: "типу гарний", with: "типу гарно"), 3)], 3.2),
        ]
        let textRows = texts.map { label, phases, drafts, time -> (String, OverlayModel, TimeInterval) in
            let model = OverlayModel()
            model.beginRecording(liveMode: true)
            phases.forEach { model.set($0, at: -10) }
            model.push(rms: 0.06, at: time)
            drafts.forEach { model.setLiveText($0.0, final: true, at: $0.1) }
            if label.contains("правка") { model.arm(true, at: 0) }
            return (label, model, time)
        }
        let sheet = VStack(alignment: .leading, spacing: 14) {
            ForEach(rows.indices, id: \.self) { i in
                HStack(spacing: 16) {
                    Text(rows[i].0).frame(width: 190, alignment: .leading)
                    OverlayPill(model: rows[i].1, time: rows[i].2)
                }
            }
            ForEach(textRows.indices, id: \.self) { i in
                HStack(alignment: .bottom, spacing: 16) {
                    Text(textRows[i].0).frame(width: 190, alignment: .leading)
                    LiveTextCard(model: textRows[i].1, time: textRows[i].2)
                }
            }
        }
        .padding(24)
        .background(Color(white: 0.88))

        let renderer = ImageRenderer(content: sheet)
        renderer.scale = 2
        guard let image = renderer.cgImage,
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]),
              (try? png.write(to: URL(fileURLWithPath: path))) != nil
        else { return 1 }
        print("Збережено: \(path)")
        return 0
    }
}
