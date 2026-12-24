import AppKit

/// Які заміни варто запам'ятати після правки тексту в капсулі: порівнюємо, що було, з тим, що стало.
/// Пропонуємо лише те, що схоже на помилку розпізнавання («страйп» → Stripe). Звичайну редактуру — інше
/// закінчення, інше слово, розділові знаки — ні: така заміна псувала б наступні диктування.
enum ReplacementSuggestions {
    private static let maxWords = 4

    static func make(from old: String, to new: String, existing: [ReplacementRule]) -> [ReplacementRule] {
        let a = words(old), b = words(new)
        guard !a.isEmpty, !b.isEmpty else { return [] }
        let matches = LiveWord.matches(a, b)
        // Лишилося менше половини слів — текст переписали, а не виправили
        guard a.count <= maxWords || matches.compactMap({ $0 }).count * 2 >= min(a.count, b.count) else { return [] }

        var edits: [(from: Range<Int>, to: Range<Int>)] = []
        func add(_ from: Range<Int>, _ to: Range<Int>) {
            // Поруч виправлено кілька звичайних слів — це окремі заміни, а не одна фраза
            if from.count > 1, from.count == to.count, !b[to].contains(where: { isLatin($0) || bare($0).contains(where: \.isUppercase) }) {
                edits += zip(from, to).map { ($0..<($0 + 1), $1..<($1 + 1)) }
            } else {
                edits.append((from, to))
            }
        }

        var i = 0, j = 0
        while j <= b.count {
            // Від попереднього збігу до наступного — виправлене місце
            var next = j
            while next < b.count, matches[next] == nil { next += 1 }
            let end = next < b.count ? matches[next]! : a.count
            if i < end && j < next { add(i..<end, j..<next) }
            guard next < b.count else { break }
            // Саме слово те саме, змінився лише регістр: github → GitHub
            if bare(a[end]) != bare(b[next]) { add(end..<(end + 1), next..<(next + 1)) }
            i = end + 1
            j = next + 1
        }

        func change(_ edit: (from: Range<Int>, to: Range<Int>)) -> String {
            phrase(a[edit.from]).lowercased() + "\n" + phrase(b[edit.to]).lowercased()
        }
        let counts = Dictionary(edits.map { (change($0), 1) }, uniquingKeysWith: +)
        var known = Set(existing.map { key($0.from) })
        return edits.compactMap { edit in
            guard let rule = rule(a, edit.from, b, edit.to, repeated: counts[change(edit)]! > 1),
                  known.insert(key(rule.from)).inserted else { return nil }
            return rule
        }
    }

    private static func rule(_ a: [String], _ from: Range<Int>, _ b: [String], _ to: Range<Int>,
                             repeated: Bool) -> ReplacementRule? {
        var from = from, to = to
        guard from.count <= maxWords, to.count <= maxWords else { return nil }
        // «Claude код» → «Claude Code»: саме «код» → Code псувало б звичайне слово, тож беремо назву цілком
        if to.contains(where: { isName(b, $0) }) {
            if from.lowerBound > 0, to.lowerBound > 0, bare(a[from.lowerBound - 1]) == bare(b[to.lowerBound - 1]),
               isLatin(bare(b[to.lowerBound - 1])), !endsPhrase(b[to.lowerBound - 1]) {
                from = (from.lowerBound - 1)..<from.upperBound
                to = (to.lowerBound - 1)..<to.upperBound
            }
        }
        let source = phrase(a[from]), start = startsSentence(b, to.lowerBound)
        var target = phrase(b[to])
        guard !source.isEmpty, !target.isEmpty, source != target, !source.contains("*"),
              source.contains(where: \.isLetter), from.count <= maxWords,
              // Правка через межу речення чи коми — не одна назва
              !a[from].dropLast().contains(where: endsPhrase), !b[to].dropLast().contains(where: endsPhrase) else { return nil }

        let sameLetters = source.lowercased() == target.lowercased()
        if start, !isLatin(target), target.dropFirst().allSatisfy({ !$0.isUppercase }) {
            // Велика літера тут — від початку речення, а не від назви
            if sameLetters { return nil }
            target = target.prefix(1).lowercased() + target.dropFirst()
        }
        if sameLetters {
            // «клієнти» → «Клієнти» — не назва, а github → GitHub — назва
            guard target.contains(where: \.isUppercase), isLatin(target) || !isWord(source) else { return nil }
        } else if !target.contains(where: { $0.isUppercase }) && !isLatin(target) {
            // Звичайні слова. Неіснуюче («клевіатурні») замінювати безпечно, хоч би на що: виправлене може бути й
            // сленгом, якого в словнику немає. Справжнє — лише коли його так само виправили кілька разів
            guard from.count == 1, to.count == 1, source.count >= 4, similarity(source, target) >= 0.5,
                  !isWord(source) || (repeated && !differsInEnding(source.lowercased(), target.lowercased())) else { return nil }
        } else if from.count > 1 || isWord(source) {
            // Справжні слова замінюємо, лише якщо вони звучать як назва: «страйк» → Stripe, але не «хлопці» → Claude
            guard from.count > 1 || source.count >= 4, similarity(latin(source), latin(target)) >= 0.4 else { return nil }
        }
        return ReplacementRule(from: source.lowercased(), to: target)
    }

    // MARK: - Слова

    private static func words(_ text: String) -> [String] { text.split(whereSeparator: \.isWhitespace).map(String.init) }

    private static func key(_ text: String) -> String { text.trimmingCharacters(in: .whitespaces).lowercased() }

    /// Слово без розділових знаків по краях
    private static func bare(_ word: String) -> String {
        word.trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.symbols))
    }

    private static func phrase(_ words: ArraySlice<String>) -> String { bare(words.joined(separator: " ")) }

    private static func isLatin(_ text: String) -> Bool { text.contains { $0.isASCII && $0.isLetter } }

    private static func isName(_ words: [String], _ index: Int) -> Bool {
        isLatin(words[index]) || (bare(words[index]).first?.isUppercase == true && !startsSentence(words, index))
    }

    private static func endsPhrase(_ word: String) -> Bool { word.last.map { ".,!?…:;".contains($0) } ?? false }

    private static func startsSentence(_ words: [String], _ index: Int) -> Bool {
        index == 0 || words[index - 1].last.map { ".!?…".contains($0) } ?? false
    }

    /// Спільний початок і різні короткі хвости: «новий» → «нова», «залишитися» → «залишитись»
    private static func differsInEnding(_ a: String, _ b: String) -> Bool {
        let common = LiveWord.commonPrefix(a, b)
        return common >= 2 && max(a.count, b.count) - common <= 3
    }

    /// Слово є в українському словнику macOS. Словника немає — вважаємо, що є: краще не запропонувати
    private static func isWord(_ word: String) -> Bool {
        guard !isLatin(word) else { return false }
        let checker = NSSpellChecker.shared
        guard let language = checker.availableLanguages.first(where: { $0.hasPrefix("uk") }) else { return true }
        return checker.checkSpelling(of: word, startingAt: 0, language: language, wrap: false, inSpellDocumentWithTag: 0,
                                     wordCount: nil).location == NSNotFound
    }

    /// Як слово звучить, латинкою й без пробілів
    private static func latin(_ text: String) -> String {
        (text.applyingTransform(.toLatin, reverse: false)?.applyingTransform(.stripDiacritics, reverse: false) ?? text)
            .lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// 1 — однакові, 0 — нічого спільного (відстань Левенштейна)
    private static func similarity(_ a: String, _ b: String) -> Double {
        let a = Array(a.lowercased()), b = Array(b.lowercased())
        var row = Array(0...b.count)
        for i in a.indices {
            var diagonal = row[0]
            row[0] = i + 1
            for j in b.indices {
                let cost = a[i] == b[j] ? diagonal : 1 + min(diagonal, row[j], row[j + 1])
                diagonal = row[j + 1]
                row[j + 1] = cost
            }
        }
        return 1 - Double(row[b.count]) / Double(max(a.count, b.count, 1))
    }
}
