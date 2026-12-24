import SwiftUI

enum OverlayPhase: Equatable {
    /// handsFree — запис без утримання клавіші
    case hidden, recording, handsFree, transcribing, editing, done, failed
}

final class OverlayModel: ObservableObject {
    @Published private(set) var phase: OverlayPhase = .hidden
    private(set) var previousPhase: OverlayPhase = .hidden
    private(set) var phaseChangedAt: TimeInterval = 0

    // Рівень гучності не @Published: його щокадру читає Canvas, перемальовувати весь SwiftUI не треба
    private var peak = 0.0
    private var peakAt: TimeInterval = 0

    func set(_ newPhase: OverlayPhase, at time: TimeInterval = Date.timeIntervalSinceReferenceDate) {
        guard newPhase != phase else { return }
        previousPhase = phase
        phaseChangedAt = time
        phase = newPhase
        // Вставлено: усе стягується в кульку з галочкою
        if newPhase == .done { collapse.move(to: 1, at: time, stiffness: Self.collapseStiffness) }
        wake()
    }

    // MARK: - Редагування перед вставкою

    /// Поле, у якому правлять текст просто в капсулі; лишається й після вставки, доки капсула не сховається
    @Published private(set) var editor: InlineEditor?
    private(set) var editorShownAt: TimeInterval = 0
    /// Рядок швидких дій під текстом: плавно виростає, а після вставки згортається
    private(set) var actionsHeight = Eased()
    /// Ширина капсули. З текстом вона повна від самої появи й росте лише вгору; розсувається тільки пігулка,
    /// коли відкривають правку
    private(set) var cardWidth = Eased(Double(OverlayPill.width))
    /// 0 — капсула чи пігулка, 1 — кулька з галочкою
    private(set) var collapse = Eased()
    /// Стягування швидше за решту рухів: текст уже вставлено, і капсулі нічого стояти на екрані
    private static let collapseStiffness = 12.0
    /// ⌥ натиснуто під час запису: після нього відкриється правка. Точка стає олівцем, а контур — блакитним
    private(set) var armed = Eased()
    /// 0 — розмір пігулки, 1 — капсули: коли текст під час диктування вимкнено, пігулка розгортається
    private(set) var expansion = Eased(1)
    /// Під час редагування все вже стоїть на місцях — перемальовувати 60 разів на секунду нічого
    @Published private(set) var resting = true
    private var rest: DispatchWorkItem?

    func beginEditing(_ editor: InlineEditor, at time: TimeInterval = Date.timeIntervalSinceReferenceDate) {
        if phase == .hidden || !liveMode { clearLiveText() }
        // Після попередньої вставки капсула лишилася кулькою
        if phase == .hidden { collapse = Eased() } else { collapse.move(to: 0, at: time) }
        if phase == .hidden {
            // Капсула з'являється одразу готовою (правка останнього диктування)
            liveHeight = Eased(Double(editor.height))
            actionsHeight = Eased(Double(LiveTextCard.actionsHeight))
            cardWidth = Eased(Double(LiveTextCard.maxWidth))
            expansion = Eased(1)
            editorShownAt = -.infinity
        } else {
            if !liveMode {
                liveHeight = Eased(Double(LiveTextCard.lineHeight))
                expansion = Eased(0)
                cardWidth = Eased(Double(OverlayPill.width))
                expansion.move(to: 1, at: time)
            }
            liveHeight.move(to: Double(editor.height), at: time)
            actionsHeight.move(to: Double(LiveTextCard.actionsHeight), at: time)
            cardWidth.move(to: Double(LiveTextCard.maxWidth), at: time)
            editorShownAt = time
        }
        liveMode = true
        self.editor = editor
        editor.onLayout = { [weak self, weak editor] in
            guard let self, let editor, self.editor === editor else { return }
            self.liveHeight.move(to: Double(editor.height), at: Date.timeIntervalSinceReferenceDate)
            self.wake()
        }
        set(.editing, at: time)
    }

    /// Текст вставлено: дії згортаються, а він ще мить лишається на місці
    func finishEditing(at time: TimeInterval = Date.timeIntervalSinceReferenceDate) {
        editor?.finish()
        actionsHeight.move(to: 0, at: time, stiffness: Self.collapseStiffness)
        wake()
    }

    /// Після запису відкриється правка (тримають ⌥)
    func arm(_ on: Bool, at time: TimeInterval = Date.timeIntervalSinceReferenceDate) {
        guard editor == nil else { return }
        armed.move(to: on ? 1 : 0, at: time)
    }

    /// 0…1: наскільки капсула вже «на правку». Правка починається з того самого вигляду, тож нічого не блимає
    func editing(at time: TimeInterval) -> Double {
        func value(_ phase: OverlayPhase) -> Double {
            switch phase {
            case .editing: return 1
            case .recording, .handsFree, .transcribing: return min(1, max(0, armed.value(at: time)))
            case .hidden, .done, .failed: return 0
            }
        }
        return blend(value, at: time)
    }

    /// Значення, що плавно переходить між попередньою й поточною фазою
    func blend(_ value: (OverlayPhase) -> Double, at time: TimeInterval) -> Double {
        let from = value(previousPhase), to = value(phase)
        return from + (to - from) * smoothstep((time - phaseChangedAt) / Motion.duration)
    }

    /// Капсула сховалася
    func endEditing() {
        guard editor != nil else { return }
        beginRecording(liveMode: false)
    }

    private func wake() {
        if resting { resting = false }
        rest?.cancel()
        // Поки капсула зникає, рух ще триває — інакше вона завмерла б посеред нього
        guard phase == .editing || phase == .hidden else { return }
        let work = DispatchWorkItem { [weak self] in self?.resting = true }
        rest = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (phase == .hidden ? 0.6 : 1.5), execute: work)
    }

    /// Текст під час диктування (Settings.livePreview). Його ніби пише невидиме перо: літери проступають
    /// одна за одною, а те, що лишилося з попередньої чернетки, стоїть спокійно
    @Published private(set) var liveWords: [LiveWord] = []
    /// Запис з текстом: замість пігулки — одна капсула з індикатором ліворуч і текстом
    @Published private(set) var liveMode = false
    /// Літери, яких у новій чернетці вже немає: папір вбирає їх на тому самому місці
    private(set) var fadingWords: [FadingWord] = []
    /// Висота тексту: плавно наздоганяє справжню — капсула росте вгору без ривків
    private(set) var liveHeight = Eased()
    /// Коли з'явився перший текст — тоді гасне підказка «Слухаю…»
    private(set) var firstTextAt: TimeInterval?
    /// Попередня чернетка повністю — щоб упізнати слово, яке модель уже підтвердила
    private var lastDraft: [String] = []

    /// Перед показом нового запису: текст попереднього стирається одразу, без анімації зникнення
    func beginRecording(liveMode: Bool, at time: TimeInterval = Date.timeIntervalSinceReferenceDate) {
        clearLiveText()
        editor = nil
        actionsHeight = Eased()
        expansion = Eased(1)
        cardWidth = Eased(Double(liveMode ? LiveTextCard.maxWidth : OverlayPill.width))
        // Новий запис, поки кулька ще на екрані: вона розгортається назад, а не стрибає
        if phase == .hidden { collapse = Eased() } else { collapse.move(to: 0, at: time) }
        armed = Eased()
        self.liveMode = liveMode
    }

    private func clearLiveText() {
        liveWords = []
        fadingWords = []
        liveHeight = Eased()
        firstTextAt = nil
        lastDraft = []
    }

    /// За скільки перо дописує нові літери: чернетку — приблизно до наступної (вони йдуть раз на 0,5 с),
    /// тож пише майже без зупинок; остаточний текст — швидше, бо капсула скоро сховається
    private static let draftWriting = 0.55
    private static let finalWriting = 0.35
    /// Повільніше за це на літеру перо не пише, хоч би як мало їх було
    private static let slowestLetter = 0.05
    /// Нове пишеться, коли старе на цьому місці (чи «Слухаю…») вже майже зникло
    private static let rewriteDelay = 0.14

    /// `final` — вставлений текст чи помилка: показується весь. Чернетка — без останнього слова, поки
    /// наступна його не підтвердить: саме його модель найчастіше переписує.
    func setLiveText(_ text: String, final: Bool = false, at time: TimeInterval = Date.timeIntervalSinceReferenceDate) {
        var words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        if !final { words = settled(words) }
        guard !words.isEmpty else {
            if text.isEmpty { clearLiveText() }
            return
        }
        if firstTextAt == nil { firstTextAt = time }

        let sources = LiveWord.sources(liveWords.map(\.text), words)
        let space = LiveTextCard.width(of: " ")
        let lineWidth = Double(LiveTextCard.textWidth)
        var fading = fadingWords.filter { time - $0.removedAt < FadingWord.duration }
        var kept = Set<Int>()
        var result: [LiveWord] = []
        var x = 0.0
        var line = 0
        for (j, text) in words.enumerated() {
            let offsets = LiveTextCard.letterOffsets(of: text)
            let width = offsets.last ?? 0
            if x > 0 && x + width > lineWidth {
                line += 1
                x = 0
            }
            var word = LiveWord(text: text, offsets: offsets, position: Eased(x), line: line)
            // Слово на своєму рядку плавно доїжджає на нове місце, а перо переписує лише змінені літери.
            // Те, що перейшло на інший рядок, вбирається там і пишеться тут, а не летить навскіс
            if let i = sources[j], liveWords[i].line == line {
                let old = liveWords[i]
                kept.insert(i)
                word.position = old.position
                word.position.move(to: x, at: time)
                let common = LiveWord.commonPrefix(old.text, text)
                for k in 0..<common where old.writtenAt[k] <= time { word.writtenAt[k] = old.writtenAt[k] }
                fading += FadingWord(old, from: common, at: time)
            }
            result.append(word)
            x += width + space
        }
        for i in liveWords.indices where !kept.contains(i) { fading += FadingWord(liveWords[i], from: 0, at: time) }

        // Ненаписане — у чергу до пера, зліва направо
        let pending = result.reduce(0) { $0 + $1.writtenAt.filter { $0 == .infinity }.count }
        if pending > 0 {
            let pace = min(Self.slowestLetter, (final ? Self.finalWriting : Self.draftWriting) / Double(pending))
            var next = time + (firstTextAt == time || fading.contains { $0.removedAt == time } ? Self.rewriteDelay : 0)
            for j in result.indices {
                for k in result[j].writtenAt.indices where result[j].writtenAt[k] == .infinity {
                    result[j].writtenAt[k] = next
                    next += pace
                }
            }
        }
        fadingWords = fading
        liveWords = result
        liveHeight.move(to: Double(line + 1) * Double(LiveTextCard.lineHeight), at: time)
    }

    /// Чернетка без того, що модель, найімовірніше, ще змінить: без розділових знаків у самому кінці
    /// й без останнього слова, якщо його не було в попередній чернетці й на його місці ще нічого не написано
    private func settled(_ draft: [String]) -> [String] {
        defer { lastDraft = draft }
        guard let last = draft.last else { return [] }
        var words = draft
        let confirmed = LiveWord.matches(lastDraft, draft)[draft.count - 1] != nil
        let bare = String(last.reversed().drop { $0.isPunctuation }.reversed())
        if bare.isEmpty || (!confirmed && liveWords.count < draft.count) {
            words.removeLast()
        } else {
            words[words.count - 1] = bare
        }
        return words
    }

    func push(rms: Float, at time: TimeInterval = Date.timeIntervalSinceReferenceDate) {
        let decibels = 20 * log10(max(Double(rms), 1e-6))
        let normalized = min(1, max(0, (decibels + 52) / 40))
        peak = max(normalized, level(at: time))
        peakAt = time
    }

    /// Миттєва атака й плавне згасання — смужки не смикаються між порціями аудіо
    func level(at time: TimeInterval) -> Double {
        peak * exp(-max(0, time - peakAt) * 6)
    }
}

struct LiveWord {
    let text: String
    /// Лівий край кожної літери від початку слова й ширина всього слова наприкінці
    let offsets: [Double]
    /// Коли перо торкається кожної літери; `.infinity` — ще не в черзі
    var writtenAt: [TimeInterval]
    /// Лівий край слова в рядку
    var position: Eased
    /// Номер рядка, з нуля згори
    let line: Int

    /// Скільки проступає одна літера
    static let inkDuration = 0.3
    /// Скільки свіже чорнило ще трохи світиться
    static let glowDuration = 0.7

    init(text: String, offsets: [Double], position: Eased, line: Int) {
        self.text = text
        self.offsets = offsets
        writtenAt = [TimeInterval](repeating: .infinity, count: offsets.count - 1)
        self.position = position
        self.line = line
    }

    /// Наскільки проступила літера, 0…1
    func ink(_ letter: Int, at time: TimeInterval) -> Double {
        smoothstep((time - writtenAt[letter]) / Self.inkDuration)
    }

    /// Світіння свіжого чорнила: спалахує разом із літерою й повільно висихає
    func glow(_ letter: Int, at time: TimeInterval) -> Double {
        ink(letter, at: time) * (1 - smoothstep((time - writtenAt[letter]) / Self.glowDuration))
    }

    /// Усе слово написано й висохло — його можна малювати цілим
    func isDry(at time: TimeInterval) -> Bool {
        writtenAt.allSatisfy { time - $0 >= Self.glowDuration }
    }

    /// Скільки перших літер збігаються; регістр не важить — «слово» → «Слово» не переписується
    static func commonPrefix(_ a: String, _ b: String) -> Int {
        zip(a, b).prefix { $0.lowercased() == $1.lowercased() }.count
    }

    /// Для кожного нового слова — старе, з якого воно вийшло: те саме (matches) або те, що стояло на цьому
    /// місці між збігами й починається так само («залишатися» → «залишитись»)
    static func sources(_ old: [String], _ new: [String]) -> [Int?] {
        var result = matches(old, new)
        var next = [Int](repeating: old.count, count: new.count)
        for j in stride(from: new.count - 2, through: 0, by: -1) { next[j] = result[j + 1] ?? next[j + 1] }
        var previous = -1
        for j in new.indices {
            if let i = result[j] {
                previous = i
            } else if previous + 1 < next[j] {
                // Місце зайняте цим словом, навіть якщо воно зовсім інше
                previous += 1
                if commonPrefix(old[previous], new[j]) >= 2 { result[j] = previous }
            }
        }
        return result
    }

    /// Для кожного слова нової чернетки — номер того самого слова в попередній (найдовша спільна
    /// підпослідовність) або nil, якщо слово нове. Розділові знаки й регістр не враховуються —
    /// «слово» → «Слово,» не мерехтить
    static func matches(_ old: [String], _ new: [String]) -> [Int?] {
        func key(_ word: String) -> String { word.lowercased().trimmingCharacters(in: .punctuationCharacters) }
        let a = old.map(key), b = new.map(key)
        var result = [Int?](repeating: nil, count: b.count)
        guard !a.isEmpty, !b.isEmpty else { return result }
        var table = [[Int]](repeating: [Int](repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                table[i][j] = a[i] == b[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
            }
        }
        var i = 0, j = 0
        while i < a.count && j < b.count {
            if a[i] == b[j] {
                result[j] = i
                i += 1; j += 1
            } else if table[i + 1][j] >= table[i][j + 1] {
                i += 1
            } else {
                j += 1
            }
        }
        return result
    }
}

/// Літери, які зникли з чернетки: суцільний шматок слова, що вбирається в папір
struct FadingWord {
    let text: String
    let offsets: [Double]
    let letters: Range<Int>
    let x: Double
    let line: Int
    /// Наскільки кожна літера встигла проступити
    let ink: [Double]
    let removedAt: TimeInterval

    static let duration = 0.3

    /// Літери слова від `first` і далі; nil — жодної з них ще не видно
    init?(_ word: LiveWord, from first: Int, at time: TimeInterval) {
        letters = first..<word.writtenAt.count
        ink = letters.map { word.ink($0, at: time) }
        guard ink.contains(where: { $0 > 0 }) else { return nil }
        text = word.text
        offsets = word.offsets
        x = word.position.value(at: time)
        line = word.line
        removedAt = time
    }

    func fade(at time: TimeInterval) -> Double {
        smoothstep((time - removedAt) / Self.duration)
    }
}

private func += (words: inout [FadingWord], word: FadingWord?) {
    if let word { words.append(word) }
}

/// Спільна тривалість усіх переходів капсули: індикатор, рамка, поява поля й кнопок ідуть разом
enum Motion {
    static let duration = 0.4
}

func mix(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }

func smoothstep(_ value: Double) -> Double {
    let t = min(1, max(0, value))
    return t * t * (3 - 2 * t)
}

/// Пігулка, що анімується в часі; у режимі тексту — капсула з текстом
struct OverlayView: View {
    @ObservedObject var model: OverlayModel

    var body: some View {
        let hidden = model.phase == .hidden
        let live = model.liveMode
        let ball = model.collapse.target == 1
        TimelineView(.animation(minimumInterval: nil, paused: model.resting)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            if live {
                // Без переходу між ними: інакше в першу мить крізь капсулу проступала б пігулка
                LiveTextCard(model: model, time: time).transition(.identity)
            } else {
                OverlayPill(model: model, time: time).transition(.identity)
            }
        }
        // Анімуються лише масштаб і прозорість: розмір і місце капсула має одразу, інакше вона приїжджала б збоку
        .animation(.spring(response: Motion.duration, dampingFraction: 1)) { content in
            content
                .scaleEffect(hidden ? (ball ? 0.6 : live ? 0.94 : 0.8) : 1, anchor: ball ? .center : .bottom)
                .opacity(hidden ? 0 : 1)
        }
        .padding(.bottom, OverlayLayout.bottomInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }
}

enum OverlayLayout {
    /// Вікно з запасом під картку з текстом і тіні; мишу воно перехоплює лише під час редагування й лише над карткою
    static let panelSize = CGSize(width: 640, height: 280)
    /// Від низу вікна до пігулки — як було, коли вікно мало лише пігулку
    static let bottomInset: CGFloat = 22
}

/// Значення, що плавно переходить до нового: щокадру рахується від моменту зміни, без анімацій SwiftUI.
/// Пружина з критичним згасанням: рушає м'яко, не перелітає, а нова ціль посеред руху зберігає швидкість
struct Eased {
    private var from: Double = 0
    private var velocity: Double = 0
    private var to: Double = 0
    private var start: TimeInterval = 0
    private var stiffness = 9.0

    init(_ value: Double = 0) {
        from = value
        to = value
    }

    /// Куди рухається
    var target: Double { to }

    func value(at time: TimeInterval) -> Double {
        let t = max(0, time - start), distance = from - to
        return to + (distance + (velocity + stiffness * distance) * t) * exp(-stiffness * t)
    }

    private func velocity(at time: TimeInterval) -> Double {
        let t = max(0, time - start)
        return (velocity - stiffness * (velocity + stiffness * (from - to)) * t) * exp(-stiffness * t)
    }

    /// Більша `stiffness` — швидший рух
    mutating func move(to target: Double, at time: TimeInterval, stiffness: Double = 9) {
        guard target != to else { return }
        (from, velocity) = (value(at: time), velocity(at: time))
        to = target
        start = time
        self.stiffness = stiffness
    }
}

/// Капсула режиму тексту: ліворуч індикатор пігулки (точка запису, коло розпізнавання, галочка),
/// праворуч усе, що вже почуто, з перенесенням рядків. Ширина стала, а висота плавно росте вгору
/// з кожним новим рядком, до `maxLines`; далі старші рядки плавно піднімаються й згасають угорі.
/// Індикатор лишається на останньому рядку — там, де була пігулка. Літери проступають одна за
/// одною, як чорнило в чарівному щоденнику, змінені — вбираються, і перо пише нові. Під час розпізнавання контуром біжить градієнт пігулки.
struct LiveTextCard: View {
    let model: OverlayModel
    let time: TimeInterval

    static let font = NSFont.systemFont(ofSize: 14, weight: .regular)
    static let maxWidth: CGFloat = 460
    static let lineHeight: CGFloat = ceil(font.ascender - font.descender + font.leading) + 4
    static let maxLines: CGFloat = 8
    /// Один рядок — та сама висота, що в капсули з одним рядком
    private static let vertical: CGFloat = (ball - lineHeight) / 2
    /// Діаметр кульки з галочкою
    private static let ball: CGFloat = 38
    private static let leading: CGFloat = 14
    private static let trailing: CGFloat = 16
    private static let indicatorSize: CGFloat = 14
    private static let gap: CGFloat = 10
    private static let fade: CGFloat = 28
    /// Рядок швидких дій під час редагування
    static let actionsHeight: CGFloat = 32
    /// Усе, що в ширині капсули не текст
    static var chrome: CGFloat { leading + indicatorSize + gap + trailing }
    static var textWidth: CGFloat { maxWidth - chrome }
    /// Ширина тексту одним рядком
    static func width(of text: String) -> Double {
        NSAttributedString(string: text, attributes: [.font: font]).size().width
    }

    /// Лівий край кожної літери й ширина слова — з урахуванням кернінгу
    static func letterOffsets(of text: String) -> [Double] {
        let typeset = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        var index = 0
        var offsets = text.map { letter -> Double in
            defer { index += letter.utf16.count }
            return CTLineGetOffsetForStringIndex(typeset, index, nil)
        }
        offsets.append(width(of: text))
        return offsets
    }

    var body: some View {
        let content = max(Self.lineHeight, CGFloat(model.liveHeight.value(at: time)))
        let maxHeight = Self.lineHeight * Self.maxLines
        let visible = min(content, maxHeight)
        let scroll = content - visible
        // Новий рядок, поки капсула до нього доростає, проявляється знизу, а не обрізаний навпіл
        let incoming = max(0, CGFloat(model.liveHeight.target) - content)
        let actions = CGFloat(model.actionsHeight.value(at: time))
        // Редактор проступає на місці тексту, який був під час диктування
        let reveal = model.editor == nil ? 0 : smoothstep((time - model.editorShownAt) / Motion.duration)
        let expansion = CGFloat(model.expansion.value(at: time))
        // Стягування в кульку: текст стоїть на місці й гасне на самому початку, а капсула змикається навколо нього
        let collapse = min(1, max(0, model.collapse.value(at: time)))
        let ink = 1 - smoothstep(collapse / 0.6)
        VStack(alignment: .leading, spacing: 0) {
        HStack(alignment: .bottom, spacing: Self.gap) {
            Canvas { context, _ in
                OverlayPill.drawIndicators(model: model, time: time,
                                           center: CGPoint(x: Self.indicatorSize / 2, y: Self.lineHeight / 2), in: context)
            }
            .frame(width: Self.indicatorSize, height: Self.lineHeight)
            ZStack(alignment: .bottomLeading) {
                Canvas { context, size in draw(context, size: size, scroll: scroll) }
                    .frame(width: Self.textWidth, height: visible)
                    .mask(Self.edges(above: scroll, below: incoming))
                    .opacity(1 - reveal)
                if let editor = model.editor {
                    let hidden = editor.hidden
                    let height = min(CGFloat(model.liveHeight.target), maxHeight)
                    InlineEditorView(editor: editor)
                        .frame(width: Self.textWidth, height: height)
                        .mask(Self.edges(above: hidden.above, below: hidden.below))
                        .frame(height: visible, alignment: .bottom)
                        .clipped()
                        .opacity(reveal)
                }
            }
            .opacity(ink)
        }
        .frame(height: mix(visible, Self.lineHeight, collapse), alignment: .bottom)
        .clipped()
            if let editor = model.editor {
                // Від кнопки до правого краю стільки ж, як до нижнього
                EditorActions(editor: editor)
                    .frame(width: Self.maxWidth - Self.leading - Self.vertical, height: Self.actionsHeight, alignment: .bottom)
                    .frame(height: max(0, actions), alignment: .top)
                    .clipped()
                    .opacity(reveal * min(1, Double(actions / Self.actionsHeight)) * ink)
            }
        }
        // У кульці індикатор стоїть рівно посередині
        .padding(.leading, mix(Self.leading, (Self.ball - Self.indicatorSize) / 2, collapse))
        .padding(.trailing, Self.trailing)
        // Пігулка на 2 пункти нижча за капсулу
        .padding(.vertical, Self.vertical - (1 - expansion))
        .frame(width: Self.maxWidth, alignment: .leading)
        .overlay(alignment: .bottomLeading) {
            // Смужки пігулки, з якої капсула розгортається, осідають і гаснуть
            let bars = Double(1 - expansion) * (1 - reveal)
            if bars > 0.01 { OverlayPill(model: model, time: time).bars.padding(.leading, Self.leading).padding(.bottom, 8 + max(0, actions)).opacity(bars) }
        }
        .frame(width: mix(model.cardWidth.value(at: time), Self.ball, collapse), alignment: .leading)
        .clipShape(RoundedRectangle(cornerRadius: 19, style: .continuous))
        .background(
            RoundedRectangle(cornerRadius: 19, style: .continuous)
                .fill(LinearGradient(colors: [Color(white: 0.17), Color(white: 0.07)], startPoint: .top, endPoint: .bottom))
        )
        .overlay(RoundedRectangle(cornerRadius: 19, style: .continuous).strokeBorder(Color.white.opacity(0.13), lineWidth: 0.5))
        .overlay(
            // Розпізнавання: градієнт пігулки повільно обходить контур
            RoundedRectangle(cornerRadius: 19, style: .continuous).strokeBorder(
                AngularGradient(colors: [RGB.palette(0).color, RGB.palette(1.0 / 3).color, RGB.palette(2.0 / 3).color, RGB.palette(0).color],
                                center: .center, angle: .degrees(time * 90)),
                lineWidth: 1)
            .opacity(0.45 * phaseValue { $0 == .transcribing ? 1 : 0 } * (1 - model.editing(at: time)))
        )
        .overlay(EditLight(model: model, time: time, cornerRadius: 19, bottom: 19 + max(0, actions)))
        .shadow(color: .black.opacity(0.24), radius: 10, y: 4)
    }

    /// Текст, що не вміщається, згасає біля країв
    private static func edges(above: CGFloat, below: CGFloat) -> some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                .frame(height: min(fade, above))
            Color.black
            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: min(lineHeight * 0.6, below))
        }
    }

    /// Розмір капсули, коли все стало на місця, — щоб мишу перехоплювати лише над нею
    static func size(of model: OverlayModel) -> CGSize {
        CGSize(width: maxWidth, height: vertical * 2 + min(CGFloat(model.liveHeight.target), lineHeight * maxLines)
            + CGFloat(model.actionsHeight.target))
    }

    /// Значення, що плавно переходить між попередньою й поточною фазою, як анімація пігулки
    private func phaseValue(_ value: (OverlayPhase) -> Double) -> Double {
        model.blend(value, at: time)
    }

    private func draw(_ context: GraphicsContext, size: CGSize, scroll: CGFloat) {
        // Поки текст уточнюється після запису — трохи тьмяніший
        let base = phaseValue { $0 == .transcribing ? 0.6 : 0.92 }
        func label(_ text: String, white: Double = 0.97) -> Text {
            Text(text).font(Font(Self.font)).foregroundColor(Color(white: white))
        }
        /// Середина рядка; nil — рядка не видно
        func middle(_ line: Int) -> CGFloat? {
            let y = (CGFloat(line) + 0.5) * Self.lineHeight - scroll
            return y > -Self.lineHeight && y < size.height + Self.lineHeight ? y : nil
        }
        /// Одна літера слова: малюється все слово, обрізане по її краях, — тож вона стоїть точно там,
        /// де й у цілому слові, і не здригається, коли слово дописано
        func letter(_ text: Text, _ left: Double, _ right: Double, x: CGFloat, y: CGFloat, opacity: Double, blur: Double, glow: Double = 0) {
            guard opacity > 0.005 else { return }
            var ink = context
            ink.opacity = opacity
            if glow > 0.01 { ink.addFilter(.shadow(color: .white.opacity(0.55 * glow), radius: 4)) }
            if blur > 0.05 { ink.addFilter(.blur(radius: blur)) }
            ink.drawLayer { layer in
                layer.clip(to: Path(CGRect(x: x + left, y: y - Self.lineHeight, width: right - left, height: Self.lineHeight * 2)))
                layer.draw(text, at: CGPoint(x: x, y: y), anchor: .leading)
            }
        }

        // Поки нічого не почуто — тьмяна підказка
        let listening = phaseValue { $0 == .recording || $0 == .handsFree ? 1 : 0 }
        let hint = 0.4 * listening * (1 - smoothstep((time - (model.firstTextAt ?? .infinity)) / 0.2))
        if hint > 0.005, let y = middle(0) {
            var layer = context
            layer.opacity = hint
            layer.draw(label("Слухаю…", white: 0.8), at: CGPoint(x: 0, y: y), anchor: .leading)
        }
        for word in model.fadingWords {
            let fade = word.fade(at: time)
            guard fade < 1, let y = middle(word.line) else { continue }
            let text = label(word.text)
            for (ink, k) in zip(word.ink, word.letters) {
                letter(text, word.offsets[k], word.offsets[k + 1], x: CGFloat(word.x), y: y,
                       opacity: base * ink * (1 - fade), blur: 2.5 * fade)
            }
        }
        for word in model.liveWords {
            guard let y = middle(word.line) else { continue }
            let x = CGFloat(word.position.value(at: time))
            let text = label(word.text)
            if word.isDry(at: time) {
                var layer = context
                layer.opacity = base
                layer.draw(text, at: CGPoint(x: x, y: y), anchor: .leading)
                continue
            }
            for k in word.writtenAt.indices {
                let ink = word.ink(k, at: time)
                letter(text, word.offsets[k], word.offsets[k + 1], x: x, y: y,
                       opacity: base * ink, blur: 2.5 * (1 - ink), glow: word.glow(k, at: time))
            }
        }
    }
}

/// Один кадр пігулки в момент `time`. Без власного стану — тому її можна відрендерити й для перевірки.
struct OverlayPill: View {
    let model: OverlayModel
    let time: TimeInterval

    private static let barCount = 13
    private static let barWidth: CGFloat = 3
    private static let barSpacing: CGFloat = 3
    private static let height: CGFloat = 20
    private static let indicatorSize: CGFloat = 14
    private static let gap: CGFloat = 10
    /// Висота пігулки й діаметр кульки, у яку вона стягується
    private static let ball: CGFloat = 36

    private static var barsWidth: CGFloat {
        CGFloat(barCount) * barWidth + CGFloat(barCount - 1) * barSpacing
    }

    /// Ширина всієї пігулки
    static var width: CGFloat { indicatorSize + gap + barsWidth + 28 }

    /// Самі смужки, на своєму місці, але без пігулки й індикатора
    var bars: some View {
        Canvas { context, _ in drawBars(context) }
            .frame(width: Self.indicatorSize + Self.gap + Self.barsWidth, height: Self.height)
    }

    private var collapse: Double { min(1, max(0, model.collapse.value(at: time))) }

    var body: some View {
        Canvas { context, _ in draw(context) }
            .frame(width: Self.indicatorSize + Self.gap + Self.barsWidth, height: Self.height)
            .padding(.leading, mix(14, (Self.ball - Self.indicatorSize) / 2, collapse))
            .frame(width: mix(Self.width, Self.ball, collapse), height: Self.ball, alignment: .leading)
            .clipShape(Capsule())
            .background(
                Capsule().fill(LinearGradient(colors: [Color(white: 0.17), Color(white: 0.07)], startPoint: .top, endPoint: .bottom))
            )
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.13), lineWidth: 0.5))
            .overlay(EditLight(model: model, time: time, cornerRadius: 18, bottom: 18))
            .shadow(color: .black.opacity(0.24), radius: 10, y: 4)
    }

    // MARK: - Малювання

    private func draw(_ context: GraphicsContext) {
        Self.drawIndicators(model: model, time: time, center: CGPoint(x: Self.indicatorSize / 2, y: Self.height / 2), in: context)
        var bars = context
        bars.opacity = 1 - smoothstep(collapse / 0.6)
        drawBars(bars)
    }

    private func drawBars(_ context: GraphicsContext) {
        let progress = min(1, max(0, (time - model.phaseChangedAt) / Motion.duration))
        let blend = progress * progress * (3 - 2 * progress) // smoothstep
        let level = model.level(at: time)
        let from = model.previousPhase
        let to = model.phase

        let midY = Self.height / 2
        let minHeight = Self.barWidth
        for i in 0..<Self.barCount {
            let value = mix(barHeight(from, i, level), barHeight(to, i, level), blend)
            let height = minHeight + CGFloat(value) * (Self.height - minHeight)
            let x = Self.indicatorSize + Self.gap + CGFloat(i) * (Self.barWidth + Self.barSpacing)
            let rect = CGRect(x: x, y: midY - height / 2, width: Self.barWidth, height: height)
            let color = barColor(from, i).mix(barColor(to, i), blend)
            context.fill(Path(roundedRect: rect, cornerRadius: Self.barWidth / 2), with: .color(color.color))
        }
    }

    /// Висота смужки 0…1
    private func barHeight(_ phase: OverlayPhase, _ i: Int, _ level: Double) -> Double {
        let x = Double(i) / Double(Self.barCount - 1)
        let profile = 0.4 + 0.6 * exp(-pow((x - 0.5) / 0.28, 2)) // у центрі вищі
        switch phase {
        case .hidden, .editing, .done, .failed:
            return 0
        case .recording, .handsFree:
            return min(1, pow(level, 0.8) * 1.15) * profile * (0.65 + 0.35 * sin(time * 10 + Double(i) * 1.9))
        case .transcribing:
            // Хвиля, що біжить зліва направо
            return (0.12 + 0.78 * pow(0.5 + 0.5 * sin(time * 6.5 - Double(i) * 0.62), 2)) * profile
        }
    }

    private func barColor(_ phase: OverlayPhase, _ i: Int) -> RGB {
        switch phase {
        case .hidden, .recording, .handsFree:
            return RGB(0.96, 0.96, 0.98)
        case .transcribing, .editing:
            return RGB.palette(Double(i) / Double(Self.barCount) * 0.9 - time * 0.45)
        case .done:
            return RGB(0.34, 0.84, 0.5)
        case .failed:
            return RGB(1, 0.36, 0.36)
        }
    }

    /// Індикатор фази з плавним переходом від попередньої — і в пігулці, і в капсулі режиму тексту
    static func drawIndicators(model: OverlayModel, time: TimeInterval, center: CGPoint, in context: GraphicsContext) {
        let progress = min(1, max(0, (time - model.phaseChangedAt) / Motion.duration))
        let blend = progress * progress * (3 - 2 * progress)
        let level = model.level(at: time)
        let editing = model.editing(at: time)
        for (phase, alpha) in [(model.previousPhase, 1 - blend), (model.phase, blend)] where alpha > 0.01 {
            // Точка стискається, а з неї виростає олівець
            let rest = phase == .done || phase == .failed ? 1 : 1 - editing
            guard rest > 0.01 else { continue }
            var layer = context
            layer.opacity = alpha * rest
            layer.translateBy(x: center.x, y: center.y)
            layer.scaleBy(x: 0.4 + 0.6 * rest, y: 0.4 + 0.6 * rest)
            drawIndicator(phase, level: level, time: time, since: phase == model.phase ? time - model.phaseChangedAt : .infinity,
                          center: .zero, in: layer)
        }
        guard editing > 0.01 else { return }
        var layer = context
        layer.opacity = editing
        layer.translateBy(x: center.x, y: center.y)
        // Запис триває: олівець дихає від голосу так само, як точка
        let recording = model.blend({ $0 == .recording || $0 == .handsFree ? 1 : 0 }, at: time)
        if recording > 0.01 {
            // Не ширше за поле індикатора, тому голос видно ще й з яскравості
            let halo = 5.8 + 1.2 * level
            layer.fill(Path(ellipseIn: CGRect(x: -halo, y: -halo, width: halo * 2, height: halo * 2)),
                       with: .color(EditLight.color.opacity((0.14 + 0.26 * level) * recording)))
        }
        // Розпізнавання: олівець ледь похитується, ніби пише
        let writing = model.blend({ $0 == .transcribing ? 1 : 0 }, at: time)
        layer.rotate(by: .degrees(-50 * (1 - editing) + 7 * sin(time * 9) * writing))
        let scale = 0.35 + 0.65 * editing + 0.08 * level * recording
        layer.scaleBy(x: scale, y: scale)
        Pencil.draw(in: layer)
    }

    /// `since` — скільки фаза вже триває
    private static func drawIndicator(_ phase: OverlayPhase, level: Double, time: TimeInterval, since: TimeInterval, center: CGPoint, in context: GraphicsContext) {
        switch phase {
        case .hidden:
            break
        case .recording:
            let red = RGB(1, 0.32, 0.32).color
            let halo = 4 + 3.5 * level
            context.fill(Path(ellipseIn: CGRect(x: center.x - halo, y: center.y - halo, width: halo * 2, height: halo * 2)),
                         with: .color(red.opacity(0.3)))
            context.fill(Path(ellipseIn: CGRect(x: center.x - 4, y: center.y - 4, width: 8, height: 8)), with: .color(red))
        case .handsFree:
            // Квадратик «стоп»: клавішу можна відпустити, наступне натискання завершить запис
            let red = RGB(1, 0.32, 0.32).color
            let halo = 4.5 + 3.5 * level
            context.fill(Path(roundedRect: CGRect(x: center.x - halo, y: center.y - halo, width: halo * 2, height: halo * 2),
                              cornerRadius: halo * 0.45), with: .color(red.opacity(0.3)))
            context.fill(Path(roundedRect: CGRect(x: center.x - 4, y: center.y - 4, width: 8, height: 8), cornerRadius: 2),
                         with: .color(red))
        case .transcribing:
            let start = Angle.degrees(time * 400)
            var arc = Path()
            arc.addArc(center: center, radius: 5.5, startAngle: start, endAngle: start + .degrees(250), clockwise: false)
            context.stroke(arc, with: .color(RGB.palette(-time * 0.45).color), style: StrokeStyle(lineWidth: 2, lineCap: .round))
        case .editing:
            break // Олівець малює drawIndicators: він з'являється ще під час запису
        case .done:
            var check = Path()
            check.move(to: CGPoint(x: center.x - 4, y: center.y + 0.2))
            check.addLine(to: CGPoint(x: center.x - 1.2, y: center.y + 3))
            check.addLine(to: CGPoint(x: center.x + 4, y: center.y - 2.8))
            // Галочка промальовується одним рухом, поки капсула змикається
            context.stroke(check.trimmedPath(from: 0, to: smoothstep((since - 0.12) / 0.35)), with: .color(RGB(0.34, 0.84, 0.5).color),
                           style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        case .failed:
            var cross = Path()
            cross.move(to: CGPoint(x: center.x - 3.5, y: center.y - 3.5))
            cross.addLine(to: CGPoint(x: center.x + 3.5, y: center.y + 3.5))
            cross.move(to: CGPoint(x: center.x + 3.5, y: center.y - 3.5))
            cross.addLine(to: CGPoint(x: center.x - 3.5, y: center.y + 3.5))
            context.stroke(cross, with: .color(RGB(1, 0.36, 0.36).color), style: StrokeStyle(lineWidth: 2, lineCap: .round))
        }
    }

}

/// Олівець вістрям униз ліворуч, із центром у нулі: гумка, корпус із гранню, світле дерево й грифель.
/// Свій, а не SF Symbol: той у такому розмірі — просто риска
enum Pencil {
    private static let length: CGFloat = 15
    private static let width: CGFloat = 4.8

    static func draw(in context: GraphicsContext) {
        var layer = context
        // Малюємо вздовж осі x, вістря ліворуч
        layer.rotate(by: .degrees(-45))
        let left = -length / 2, half = width / 2
        let wood = left + 4.4, eraser = length / 2 - 2.6
        func rect(_ from: CGFloat, _ to: CGFloat, _ top: CGFloat = -half, _ bottom: CGFloat = half) -> CGRect {
            CGRect(x: from, y: top, width: to - from, height: bottom - top)
        }

        var tip = Path()
        tip.move(to: CGPoint(x: wood, y: -half))
        tip.addLine(to: CGPoint(x: left + 0.7, y: -0.45))
        tip.addQuadCurve(to: CGPoint(x: left + 0.7, y: 0.45), control: CGPoint(x: left, y: 0))
        tip.addLine(to: CGPoint(x: wood, y: half))
        tip.closeSubpath()
        layer.fill(tip, with: .color(RGB(0.93, 0.97, 1).color))
        var lead = layer
        lead.clip(to: Path(rect(left, left + 1.9)))
        lead.fill(tip, with: .color(RGB(0.35, 0.78, 1).color))

        let body = Path(rect(wood, eraser - 0.8))
        layer.fill(body, with: .linearGradient(Gradient(colors: [RGB(0.55, 0.87, 1).color, RGB(0.22, 0.6, 0.98).color]),
                                               startPoint: CGPoint(x: 0, y: -half), endPoint: CGPoint(x: 0, y: half)))
        // Грань корпусу
        layer.fill(Path(rect(wood, eraser - 0.8, -half + 1.1, -half + 1.9)), with: .color(.white.opacity(0.35)))

        let end = Path(roundedRect: rect(eraser, length / 2), cornerRadii: .init(topLeading: 0.3, bottomLeading: 0.3, bottomTrailing: 1.5, topTrailing: 1.5))
        layer.fill(end, with: .color(RGB(0.78, 0.72, 1).color))
    }
}

/// Блакитне світло по контуру: розходиться від олівця, поки тримають ⌥, стікає назад, якщо відпустили,
/// і тихішає, коли правка вже відкрита
private struct EditLight: View {
    let model: OverlayModel
    let time: TimeInterval
    let cornerRadius: CGFloat
    /// Від низу капсули до середини індикатора
    let bottom: CGFloat

    static let color = RGB(0.35, 0.78, 1).color
    private static let margin: CGFloat = 20

    var body: some View {
        let amount = model.editing(at: time)
        if amount > 0.005 {
            let strength = model.blend({ $0 == .editing ? 0.5 : $0 == .transcribing ? 0.8 + 0.2 * sin(time * 5) : 1 }, at: time)
            // Полотно ширше за капсулу: світло виходить і назовні
            Canvas { context, size in
                let card = CGRect(origin: .zero, size: size).insetBy(dx: Self.margin, dy: Self.margin)
                let reach = CGFloat(amount) * (card.width + 60)
                let light = GraphicsContext.Shading.radialGradient(
                    Gradient(colors: [Self.color, Self.color.opacity(0)]), center: CGPoint(x: card.minX + 21, y: card.maxY - bottom),
                    startRadius: max(0, reach - 60), endRadius: max(1, reach))
                func outline(_ inset: CGFloat) -> Path {
                    Path(roundedRect: card.insetBy(dx: inset, dy: inset), cornerRadius: cornerRadius - inset, style: .continuous)
                }
                var glow = context
                glow.opacity = 0.55 * strength
                glow.addFilter(.blur(radius: 5))
                glow.stroke(outline(0), with: light, lineWidth: 3)
                var line = context
                line.opacity = 0.9 * strength
                line.stroke(outline(0.6), with: light, lineWidth: 1.2)
            }
            .padding(-Self.margin)
            .allowsHitTesting(false)
        }
    }
}

struct RGB {
    let r, g, b: Double

    init(_ r: Double, _ g: Double, _ b: Double) {
        self.r = r; self.g = g; self.b = b
    }

    var color: Color { Color(red: r, green: g, blue: b) }
    var nsColor: NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: 1) }

    func mix(_ other: RGB, _ t: Double) -> RGB {
        RGB(r + (other.r - r) * t, g + (other.g - g) * t, b + (other.b - b) * t)
    }

    /// Циклічний градієнт блакитний → фіолетовий → рожевий → блакитний
    static func palette(_ position: Double) -> RGB {
        let stops = [RGB(0.35, 0.78, 1.0), RGB(0.62, 0.47, 1.0), RGB(1.0, 0.46, 0.76)]
        let p = position - floor(position)
        let scaled = p * Double(stops.count)
        let index = Int(scaled) % stops.count
        return stops[index].mix(stops[(index + 1) % stops.count], scaled - floor(scaled))
    }
}
