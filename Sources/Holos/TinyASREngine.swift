import SwiftUI
#if TINYASR
import CTinyASR
#endif

enum TinyASRError: LocalizedError {
    case notBuilt
    case missingFile(String)
    case load(String)

    var errorDescription: String? {
        switch self {
        case .notBuilt: return "Holos зібрано без TinyASR — встановіть Rust, запустіть scripts/fetch-deps.sh і зберіть знову"
        case .missingFile(let name): return "Немає \(name) — завантажте пакет TinyASR у налаштуваннях"
        case .load(let message): return "TinyASR: \(message)"
        }
    }
}

/// Рушій TinyASR (Telegram): мовні пакети по 30–40 МБ (див. TinyASRPack), працює на процесорі.
/// Бібліотека й пакети — GPL-3.0-or-later, тому підключається за бажанням: scripts/fetch-deps.sh збирає
/// її, лише якщо є Rust, а Package.swift тоді вмикає TINYASR.
///
/// На журналі диктувань помиляється частіше за Parakeet ultra (11,6 проти 8,5 % слів), здебільшого
/// пропускаючи вставні слова («ну», «типу», «там»), зате на тиші не вигадує нічого.
final class TinyASREngine: LivePreviewEngine {
    static var isAvailable: Bool {
        #if TINYASR
        return true
        #else
        return false
        #endif
    }

    /// Пакет і детектор мовлення поруч із ним
    static func isModel(_ path: String) -> Bool {
        (path as NSString).pathExtension == TinyASRPack.fileExtension
            && FileManager.default.fileExists(atPath: path)
            && FileManager.default.fileExists(atPath: vadPath(for: path))
    }

    private static func vadPath(for path: String) -> String {
        ((path as NSString).deletingLastPathComponent as NSString).appendingPathComponent(TinyASRPack.vadFileName)
    }

    /// Мови пакета, які передати бібліотеці. Різновиди мають коди «zh-Hans», «no-Bokmål», «sr_latn»;
    /// перший у пакеті — основний. Мова не з пакета чи «auto» — усі мови, по одному різновиду:
    /// модель проганяє запис кожною й бере найпевнішу, тож це довше й помітно менш точно.
    static func codes(for language: String, in available: [String]) -> [String] {
        func base(_ code: String) -> String {
            String(code.prefix { $0 != "-" && $0 != "_" }).lowercased()
        }
        if language == "nn", let nynorsk = available.first(where: { $0.lowercased().hasPrefix("no-nynorsk") }) {
            return [nynorsk]
        }
        if let code = available.first(where: { base($0) == language }) { return [code] }
        var seen = Set<String>()
        return available.filter { seen.insert(base($0)).inserted }
    }

    /// Слова з відповіді бібліотеки → текст. `join` — слово продовжує попереднє без пробілу
    static func text(from pieces: [String]) -> String {
        text(from: pieces.flatMap { (try? JSONDecoder().decode([Word].self, from: Data($0.utf8))) ?? [] })
    }

    private static func text(from words: [Word]) -> String {
        words.reduce(into: "") { result, word in
            if !result.isEmpty && word.join != true { result += " " }
            result += word.text
        }
    }

    private struct Word: Decodable {
        let text: String
        let join: Bool?
    }

    /// Подія потокового режиму: commit — остаточні слова (додаються), partial — ще не остаточні
    /// (замінюють попередні); інші (мова, кінець репліки) для показу не потрібні
    private struct Event: Decodable {
        let type: String
        let words: [Word]?
        let open: [Word]?
        let tail: [Word]?
    }

    #if TINYASR
    private var models: OpaquePointer?
    private var languages: [String] = []
    /// Потоковий режим поточного запису (див. preview)
    private var session: OpaquePointer?
    private var sessionSamples = 0
    private var committed: [Word] = []
    private var pending: [Word] = []

    deinit { unload() }

    func load(path: String) throws {
        unload()
        let vad = Self.vadPath(for: path)
        for file in [path, vad] where !FileManager.default.fileExists(atPath: file) {
            throw TinyASRError.missingFile((file as NSString).lastPathComponent)
        }
        var message = [CChar](repeating: 0, count: 256)
        guard let loaded = tinyasr_load_file(path, vad, &message, message.count) else {
            throw TinyASRError.load(String(cString: message))
        }
        tinyasr_set_threads(loaded, Self.threads)
        languages = (0..<tinyasr_lang_count(loaded)).compactMap { tinyasr_lang(loaded, $0).map { String(cString: $0) } }
        models = loaded
    }

    func unload() {
        // Сесія посилається на модель, тож звільняється першою
        resetPreview()
        tinyasr_free(models)
        models = nil
        languages = []
    }

    func warmUp() {
        _ = transcribe([Float](repeating: 0, count: Int(AudioRecorder.sampleRate)), language: "auto", options: EngineOptions())
    }

    /// Підказка тут — справжнє підсилення: рідкісні слова з неї модель вибирає охочіше
    func transcribe(_ input: [Float], language: String, options: EngineOptions) -> String {
        guard let models, !input.isEmpty else { return "" }
        let codes = Self.codes(for: language, in: languages).joined(separator: ",")
        // 0 — типова ширина пошуку
        guard let file = tinyasr_file_new(models, codes, 0) else { return "" }
        defer { tinyasr_file_free(file) }
        let prompt = options.text(Self.prompt)
        if !prompt.isEmpty { tinyasr_file_set_context(file, prompt, nil, nil, 0) }
        tinyasr_file_push(file, input, input.count)
        tinyasr_file_finish(file)
        var pieces: [String] = []
        // Рядок належить бібліотеці й живе до наступного виклику — копіюємо
        while let piece = tinyasr_file_next(file) { pieces.append(String(cString: piece)) }
        return Transcriber.clean(Self.text(from: pieces))
    }

    // MARK: - Текст під час запису

    func resetPreview() {
        tinyasr_session_free(session)
        session = nil
        sessionSamples = 0
        committed = []
        pending = []
    }

    /// Сесія пам'ятає попередній звук, тож отримує лише новий — порціями, щоб скасування спрацьовувало швидко.
    /// Вставляється не цей текст, а transcribe з усього запису
    func preview(_ samples: [Float], language: String, options: EngineOptions, cancelled: @escaping () -> Bool) -> String {
        guard let models else { return "" }
        if session == nil {
            session = tinyasr_session_new(models, Self.codes(for: language, in: languages).joined(separator: ","), nil, nil, 0, 0)
            let prompt = options.text(Self.prompt)
            if !prompt.isEmpty { tinyasr_session_set_context(session, prompt, nil, nil, 0) }
        }
        guard let session else { return "" }
        let step = Int(AudioRecorder.sampleRate / 10)
        while sessionSamples < samples.count {
            if cancelled() { return "" }
            let end = min(sessionSamples + step, samples.count)
            let events = samples[sessionSamples..<end].withUnsafeBufferPointer {
                tinyasr_session_push(session, $0.baseAddress, $0.count).map { String(cString: $0) }
            }
            sessionSamples = end
            if let events { apply(events) }
        }
        return Transcriber.clean(Self.text(from: committed + pending))
    }

    private func apply(_ events: String) {
        for event in (try? JSONDecoder().decode([Event].self, from: Data(events.utf8))) ?? [] {
            switch event.type {
            case "commit":
                committed += event.words ?? []
                pending = []
            case "partial":
                pending = (event.open ?? []) + (event.tail ?? [])
            default:
                break
            }
        }
    }

    /// Швидкі ядра, але не більше одного кластера: між кластерами кроки чекають одне на одного
    private static let threads: UInt32 = {
        var count: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("hw.perflevel0.physicalcpu", &count, &size, nil, 0) == 0 else { return 1 }
        return UInt32(min(max(count, 1), 4))
    }()
    #else
    func load(path: String) throws { throw TinyASRError.notBuilt }
    func unload() {}
    func warmUp() {}
    func transcribe(_ input: [Float], language: String, options: EngineOptions) -> String { "" }
    func resetPreview() {}
    func preview(_ samples: [Float], language: String, options: EngineOptions, cancelled: @escaping () -> Bool) -> String { "" }
    #endif
}

// MARK: - Опис рушія

extension TinyASREngine {
    static let id = "tinyasr"
    static let name = "TinyASR"
    static let summary = "Найлегший: 30–40 МБ. Часто пропускає вставні слова («ну», «типу»). Мову краще вибрати, а не лишати автовизначення."
    static let options: [EngineOption] = [prompt, .warmUp]

    static let prompt = EngineOption(
        id: "prompt", title: "Підказка",
        note: "Назви, імена й терміни, які модель пише не так. Перелічіть їх через кому в правильному написанні: почувши щось схоже, модель охочіше вибере слово звідси. Якщо не допомогло, додайте слово в «Заміни».",
        control: .text(placeholder: "Наприклад: Stripe, GitHub, Claude Code, Олена Коваль"), legacyKey: "prompt")

    static let modelPathKey = "tinyASRModelPath"

    /// Пакет із мовою за замовчуванням
    static var defaultModelPath: String {
        (TinyASRPack.recommended(for: DictationLanguage.defaultCode).first ?? TinyASRPack.all[0]).path
    }

    static func installedModels() -> [String] { TinyASRPack.all.filter(\.isInstalled).map(\.path) }

    static func title(forModel path: String) -> String {
        TinyASRPack.pack(at: path)?.title ?? (path as NSString).lastPathComponent
    }

    /// Незнайомий пакет міг бути для будь-яких мов
    static func languages(model path: String) -> [String] {
        TinyASRPack.pack(at: path)?.dictationLanguages ?? catalogLanguages
    }

    static var catalogLanguages: [String] {
        TinyASRPack.all.flatMap(\.dictationLanguages)
    }

    static func installedModel(for language: String) -> String? {
        TinyASRPack.recommended(for: language).first(where: \.isInstalled)?.path
    }

    static let catalog: ModelCatalog? = ModelCatalog(title: "Мовний пакет") { AnyView(TinyASRPackSheet(close: $0)) }
}
