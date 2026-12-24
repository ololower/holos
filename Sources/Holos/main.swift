import AppKit

// Агент launchd перевіряє, чи Holos не впав (див. Watchdog). Перш за все інше: цей процес
// ні за яких умов не повинен стати другою копією застосунку.
if Watchdog.isWatchdogProcess {
    exit(Watchdog.check())
}

// До першого звернення до налаштувань
Identity.migrate()

// Режим перевірки без інтерфейсу:
// Holos --transcribe <аудіофайл> [--engine tinyasr|parakeet|whisper] [--model <шлях>] [--prompt <підказка>]
//       [--language <код|auto>] [--warmup] [--no-fallback]
if let i = CommandLine.arguments.firstIndex(of: "--transcribe"), i + 1 < CommandLine.arguments.count {
    func option(_ name: String) -> String? {
        guard let j = CommandLine.arguments.firstIndex(of: name), j + 1 < CommandLine.arguments.count else { return nil }
        return CommandLine.arguments[j + 1]
    }
    let flags = Set(CommandLine.arguments)
    let engine = SpeechEngines.named(option("--engine")) ?? SpeechEngines.standard
    exit(SelfTest.run(file: CommandLine.arguments[i + 1],
                      engine: engine,
                      modelPath: option("--model") ?? engine.defaultModelPath,
                      language: option("--language") ?? DictationLanguage.defaultCode,
                      options: EngineOptions(toggles: [Transcriber.noFallback.id: flags.contains("--no-fallback")],
                                             texts: ["prompt": option("--prompt") ?? ""]),
                      warmUp: flags.contains("--warmup")))
}

// Багато файлів однією моделлю — для замірів на журналі (scripts/journal/evaluate.py):
// Holos --transcribe-batch <список шляхів> [--engine tinyasr|parakeet|whisper] [--model <шлях>] [--prompt <підказка>]
//       [--language <код|auto>] [--no-fallback] [--tune "blankPenalty=1,padSeconds=0.3"]
// --tune — параметри Parakeet (ParakeetEngine.Tuning); у застосунку завжди типові.
if let i = CommandLine.arguments.firstIndex(of: "--transcribe-batch"), i + 1 < CommandLine.arguments.count {
    func option(_ name: String) -> String? {
        guard let j = CommandLine.arguments.firstIndex(of: name), j + 1 < CommandLine.arguments.count else { return nil }
        return CommandLine.arguments[j + 1]
    }
    let engine = SpeechEngines.named(option("--engine")) ?? SpeechEngines.standard
    var tuning = ParakeetEngine.Tuning()
    if let text = option("--tune") {
        guard let parsed = ParakeetEngine.Tuning.parse(text) else {
            FileHandle.standardError.write("Невідомий параметр у --tune: \(text)\n".data(using: .utf8)!)
            exit(1)
        }
        tuning = parsed
    }
    exit(SelfTest.batch(list: CommandLine.arguments[i + 1],
                        engine: engine,
                        modelPath: option("--model") ?? engine.defaultModelPath,
                        language: option("--language") ?? DictationLanguage.defaultCode,
                        options: EngineOptions(toggles: [Transcriber.noFallback.id: CommandLine.arguments.contains("--no-fallback")],
                                             texts: ["prompt": option("--prompt") ?? ""]),
                        tuning: tuning))
}

// Текст під час запису на готовому файлі : Holos --preview-simulation <аудіофайл>
//       [--engine parakeet|tinyasr] [--model <шлях>] [--language <код>] [--step <секунди>]
if let i = CommandLine.arguments.firstIndex(of: "--preview-simulation"), i + 1 < CommandLine.arguments.count {
    func option(_ name: String) -> String? {
        guard let j = CommandLine.arguments.firstIndex(of: name), j + 1 < CommandLine.arguments.count else { return nil }
        return CommandLine.arguments[j + 1]
    }
    let engine = SpeechEngines.named(option("--engine")) ?? ParakeetEngine.self
    exit(SelfTest.previewSimulation(file: CommandLine.arguments[i + 1],
                                    engine: engine,
                                    modelPath: option("--model") ?? engine.defaultModelPath,
                                    language: option("--language") ?? DictationLanguage.defaultCode,
                                    step: option("--step").flatMap(Double.init) ?? 0.5))
}

// Заміни й пробіли навколо тексту без розпізнавання:
// Holos --postprocess <текст> [--rules "що > на що"…] [--before <символ>] [--after <символ>]
// Без --rules — заміни з налаштувань.
if let i = CommandLine.arguments.firstIndex(of: "--postprocess"), i + 1 < CommandLine.arguments.count {
    func option(_ name: String) -> String? {
        guard let j = CommandLine.arguments.firstIndex(of: name), j + 1 < CommandLine.arguments.count else { return nil }
        return CommandLine.arguments[j + 1]
    }
    let replacements = option("--rules").map { Replacements(Replacements.parse($0)) }
        ?? PluginManager.shared.plugin(ReplacementsPlugin.self)?.replacements ?? Replacements([])
    exit(SelfTest.postprocess(CommandLine.arguments[i + 1], replacements: replacements,
                              before: option("--before"), after: option("--after")))
}

// Мовний пакет TinyASR без інтерфейсу: Holos --download-tinyasr <пакет> [--to <тека>]
if let i = CommandLine.arguments.firstIndex(of: "--download-tinyasr"), i + 1 < CommandLine.arguments.count {
    let j = CommandLine.arguments.firstIndex(of: "--to")
    let directory = j.flatMap { $0 + 1 < CommandLine.arguments.count ? CommandLine.arguments[$0 + 1] : nil }
    exit(SelfTest.downloadTinyASR(CommandLine.arguments[i + 1],
                                  to: directory.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? TinyASRPack.directory))
}

// Запис із мікрофона без інтерфейсу: Holos --record <секунди> [--microphone <UID>]
if let i = CommandLine.arguments.firstIndex(of: "--record"), i + 1 < CommandLine.arguments.count,
   let seconds = TimeInterval(CommandLine.arguments[i + 1]) {
    let j = CommandLine.arguments.firstIndex(of: "--microphone")
    let uid = j.flatMap { $0 + 1 < CommandLine.arguments.count ? CommandLine.arguments[$0 + 1] : nil }
    exit(SelfTest.record(seconds: seconds, deviceUID: uid ?? Settings.shared.microphoneUID))
}

// Мови вибраної моделі: Holos --languages [--engine tinyasr|parakeet|whisper]
if CommandLine.arguments.contains("--languages") {
    let i = CommandLine.arguments.firstIndex(of: "--engine")
    let name = i.flatMap { $0 + 1 < CommandLine.arguments.count ? CommandLine.arguments[$0 + 1] : nil }
    let engine = SpeechEngines.named(name) ?? Settings.shared.engine
    DictationLanguage.sorted(engine.languages(model: Settings.shared.modelPath(for: engine))).forEach { print("\($0.code)\t\($0.name)") }
    exit(0)
}

// Знімки вкладок налаштувань у PNG: Holos --render-settings <тека>
if let i = CommandLine.arguments.firstIndex(of: "--render-settings"), i + 1 < CommandLine.arguments.count {
    exit(MainActor.assumeIsolated { SelfTest.renderSettings(to: CommandLine.arguments[i + 1]) })
}

// Які заміни запропонує капсула після правки: рядки «було<Tab>стало» зі stdin, --suggest-replacements
if CommandLine.arguments.contains("--suggest-replacements") {
    while let line = readLine() {
        let parts = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2 else { continue }
        let rules = ReplacementSuggestions.make(from: parts[0], to: parts[1], existing: [])
        print(rules.map { "\($0.from) → \($0.to)" }.joined(separator: "; "))
    }
    exit(0)
}

// Правка останнього тексту після вставки: --check-last-edit
if CommandLine.arguments.contains("--check-last-edit") {
    exit(MainActor.assumeIsolated { SelfTest.checkLastEdit() })
}

// Контракт дій у капсулі: --check-actions
if CommandLine.arguments.contains("--check-actions") {
    exit(MainActor.assumeIsolated { SelfTest.checkActions() })
}

// Сполучення клавіш: --check-shortcuts
if CommandLine.arguments.contains("--check-shortcuts") {
    exit(MainActor.assumeIsolated { SelfTest.checkShortcuts() })
}

// Додавання, видалення й скасування замін: --check-replacements (лише в копії з іншим CFBundleIdentifier)
if CommandLine.arguments.contains("--check-replacements") {
    exit(MainActor.assumeIsolated { SelfTest.checkReplacements() })
}

// Рух капсули на справжній панелі, кадр за кадром: --render-motion <тека> [--pill]
if let i = CommandLine.arguments.firstIndex(of: "--render-motion"), i + 1 < CommandLine.arguments.count {
    exit(MainActor.assumeIsolated {
        SelfTest.renderMotion(to: CommandLine.arguments[i + 1], live: !CommandLine.arguments.contains("--pill"))
    })
}

// Кадри анімації в PNG для перевірки: Holos --render-overlay <файл.png>
if let i = CommandLine.arguments.firstIndex(of: "--render-overlay"), i + 1 < CommandLine.arguments.count {
    exit(MainActor.assumeIsolated { SelfTest.renderOverlay(to: CommandLine.arguments[i + 1]) })
}

// Анімація тексту під час диктування покадрово: Holos --render-live-text <вивід --preview-simulation> <тека>
if let i = CommandLine.arguments.firstIndex(of: "--render-live-text"), i + 2 < CommandLine.arguments.count {
    exit(MainActor.assumeIsolated {
        SelfTest.renderLiveText(drafts: CommandLine.arguments[i + 1], to: CommandLine.arguments[i + 2])
    })
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)

// Без рядка меню в застосунку немає меню «Правка», і ⌘C/⌘V/⌘X/⌘A/⌘Z у полях налаштувань не працюють
let mainMenu = NSMenu()
let editItem = NSMenuItem()
mainMenu.addItem(editItem)
let editMenu = NSMenu(title: "Правка")
editMenu.addItem(withTitle: "Скасувати", action: Selector(("undo:")), keyEquivalent: "z")
let redo = editMenu.addItem(withTitle: "Повернути", action: Selector(("redo:")), keyEquivalent: "z")
redo.keyEquivalentModifierMask = [.command, .shift]
editMenu.addItem(.separator())
editMenu.addItem(withTitle: "Вирізати", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
editMenu.addItem(withTitle: "Копіювати", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
editMenu.addItem(withTitle: "Вставити", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
editMenu.addItem(withTitle: "Вибрати все", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
editItem.submenu = editMenu
editMenu.addItem(.separator())
editMenu.addItem(withTitle: "Закрити вікно", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
app.mainMenu = mainMenu

// Правка тексту в капсулі на справжній панелі: Holos --check-editing <тека для кадрів>
if let i = CommandLine.arguments.firstIndex(of: "--check-editing"), i + 1 < CommandLine.arguments.count {
    app.delegate = nil
    exit(MainActor.assumeIsolated { SelfTest.checkEditing(to: CommandLine.arguments[i + 1]) })
}

app.run()
