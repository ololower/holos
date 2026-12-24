import Foundation

/// Мова диктування. Які мови є, каже вибрана модель (SpeechEngine.languages); назви — українською з локалізації macOS
struct DictationLanguage: Identifiable, Hashable {
    let code: String
    var name: String { Self.name(for: code) }

    var id: String { code }

    static let auto = "auto"
    static let defaultCode = "uk"
    /// Показуються вгорі списку
    static let pinnedCodes = ["uk", "en"]

    private static let locale = Locale(identifier: "uk_UA")

    static func name(for code: String) -> String {
        if code == auto { return "Автовизначення" }
        // Яванську whisper позначає застарілим кодом, якого macOS не знає
        let name = locale.localizedString(forLanguageCode: code == "jw" ? "jv" : code) ?? code
        return name.prefix(1).uppercased() + name.dropFirst()
    }

    static func sorted(_ codes: some Sequence<String>) -> [DictationLanguage] {
        Set(codes).map(DictationLanguage.init).sorted { $0.name.compare($1.name, locale: locale) == .orderedAscending }
    }
}

/// Мови для списку в налаштуваннях і в меню
struct LanguageChoices {
    /// Головні й вибрана — навіть якщо модель її не знає: інакше не було б видно, що вибрано
    let top: [DictationLanguage]
    /// Решта мов моделі
    let others: [DictationLanguage]
    /// Мови, для яких треба завантажити іншу модель того самого рушія
    let downloadable: [DictationLanguage]

    init(engine: SpeechEngine.Type, model: String, selected: String) {
        let known = Set(engine.languages(model: model))
        var codes = DictationLanguage.pinnedCodes.filter(known.contains)
        if selected != DictationLanguage.auto && !codes.contains(selected) { codes.append(selected) }
        top = codes.map(DictationLanguage.init)
        others = DictationLanguage.sorted(known.subtracting(codes))
        downloadable = DictationLanguage.sorted(Set(engine.catalogLanguages).subtracting(known).subtracting(codes))
    }
}
