import SwiftUI

enum OverlayPhase: Equatable {
    /// handsFree — запис без утримання клавіші
    case hidden, recording, handsFree, transcribing, done, failed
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
    }

    /// Текст під час диктування (Settings.livePreview). Кожне слово має своє місце в рядку, яке плавно
    /// переїжджає, коли слова перед ним змінилися, і момент появи: нове проявляється, а те,
    /// що лишилося з попередньої чернетки, стоїть спокійно
    @Published private(set) var liveWords: [LiveWord] = []
    /// Запис з текстом: замість пігулки — одна капсула з індикатором ліворуч і текстом
    @Published private(set) var liveMode = false

    /// Перед показом нового запису: текст попереднього стирається одразу, без анімації зникнення
    func beginRecording(liveMode: Bool) {
        setLiveText("")
        self.liveMode = liveMode
    }
    /// Слова, яких у новій чернетці вже немає: тануть на своєму місці, поки там проявляється нове
    private(set) var fadingWords: [FadingWord] = []
    /// Висота тексту: плавно наздоганяє справжню — капсула росте вгору без ривків
    private(set) var liveHeight = Eased()

    /// Слова переносяться по рядках завширшки з капсулу. Слово, що лишилося на своєму рядку, плавно
    /// доїжджає на нове місце; що перейшло на інший рядок — тане там і проявляється тут, а не летить навскіс
    func setLiveText(_ text: String, at time: TimeInterval = Date.timeIntervalSinceReferenceDate) {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else {
            liveWords = []
            fadingWords = []
            liveHeight = Eased()
            return
        }
        let matches = LiveWord.matches(liveWords.map(\.text), words)
        let space = LiveTextCard.width(of: " ")
        let lineWidth = Double(LiveTextCard.textWidth)
        var kept = Set<Int>()
        var result: [LiveWord] = []
        var x = 0.0
        var line = 0
        for (j, word) in words.enumerated() {
            let width = LiveTextCard.width(of: word)
            if x > 0 && x + width > lineWidth {
                line += 1
                x = 0
            }
            if let i = matches[j], liveWords[i].line == line {
                var position = liveWords[i].position
                position.move(to: x, at: time)
                result.append(LiveWord(text: word, appearedAt: liveWords[i].appearedAt, position: position, line: line))
                kept.insert(i)
            } else {
                result.append(LiveWord(text: word, appearedAt: time, position: Eased(x), line: line))
            }
            x += width + space
        }
        fadingWords = fadingWords.filter { time - $0.removedAt < FadingWord.duration }
            + liveWords.indices.filter { !kept.contains($0) }.map {
                FadingWord(text: liveWords[$0].text, x: liveWords[$0].position.value(at: time), line: liveWords[$0].line,
                           opacity: liveWords[$0].opacity(at: time), removedAt: time)
            }
        liveWords = result
        liveHeight.move(to: Double(line + 1) * Double(LiveTextCard.lineHeight), at: time)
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
    let appearedAt: TimeInterval
    /// Лівий край слова в рядку
    var position: Eased
    /// Номер рядка, з нуля згори
    let line: Int

    static let appearDuration = 0.4
    static let appearDelay = 0.1

    func opacity(at time: TimeInterval) -> Double {
        // Невелика затримка: слово, що зникає на цьому місці, встигає майже розтанути
        smoothstep((time - appearedAt - Self.appearDelay) / Self.appearDuration)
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

/// Слово, яке зникло з чернетки
struct FadingWord {
    let text: String
    let x: Double
    let line: Int
    let opacity: Double
    let removedAt: TimeInterval

    static let duration = 0.25

    func opacity(at time: TimeInterval) -> Double {
        opacity * (1 - smoothstep((time - removedAt) / Self.duration))
    }
}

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
        TimelineView(.animation(minimumInterval: nil, paused: hidden)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            if live {
                LiveTextCard(model: model, time: time)
            } else {
                OverlayPill(model: model, time: time)
            }
        }
        .scaleEffect(hidden ? (live ? 0.9 : 0.6) : 1, anchor: .bottom)
        .opacity(hidden ? 0 : 1)
        .animation(live ? .spring(response: 0.38, dampingFraction: 0.86) : .spring(response: 0.32, dampingFraction: 0.72), value: hidden)
        .padding(.bottom, OverlayLayout.bottomInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }
}

enum OverlayLayout {
    /// Вікно з запасом під картку з текстом і тіні; мишу воно не перехоплює
    static let panelSize = CGSize(width: 640, height: 280)
    /// Від низу вікна до пігулки — як було, коли вікно мало лише пігулку
    static let bottomInset: CGFloat = 22
}

/// Значення, що плавно переходить до нового: щокадру рахується від моменту зміни, без анімацій SwiftUI
struct Eased {
    private var from: Double = 0
    private var to: Double = 0
    private var start: TimeInterval = 0
    static let duration = 0.7

    init(_ value: Double = 0) {
        from = value
        to = value
    }

    /// Куди рухається
    var target: Double { to }

    func value(at time: TimeInterval) -> Double {
        let t = min(1, max(0, (time - start) / Self.duration))
        let eased = 1 - pow(1 - t, 3) // швидкий початок, м'яке гальмування
        return from + (to - from) * eased
    }

    /// Рух починається з того місця, де значення зараз, — нова чернетка посеред руху не дає ривка
    mutating func move(to target: Double, at time: TimeInterval) {
        from = value(at: time)
        to = target
        start = time
    }
}

/// Капсула режиму тексту: ліворуч індикатор пігулки (точка запису, коло розпізнавання, галочка),
/// праворуч усе, що вже почуто, з перенесенням рядків. Ширина стала, а висота плавно росте вгору
/// з кожним новим рядком, до `maxLines`; далі старші рядки плавно піднімаються й згасають угорі.
/// Індикатор лишається на останньому рядку — там, де була пігулка. Нове слово проявляється на своєму
/// місці, змінене — тане й проявляється нове. Під час розпізнавання контуром біжить градієнт пігулки.
struct LiveTextCard: View {
    let model: OverlayModel
    let time: TimeInterval

    private static let font = NSFont.systemFont(ofSize: 14, weight: .regular)
    static let maxWidth: CGFloat = 460
    static let lineHeight: CGFloat = ceil(font.ascender - font.descender + font.leading) + 4
    static let maxLines: CGFloat = 8
    /// Один рядок — та сама висота, що в капсули з одним рядком
    private static let vertical: CGFloat = (38 - lineHeight) / 2
    private static let leading: CGFloat = 14
    private static let trailing: CGFloat = 18
    private static let indicatorSize: CGFloat = 14
    private static let gap: CGFloat = 10
    private static let fade: CGFloat = 28
    static var textWidth: CGFloat { maxWidth - leading - indicatorSize - gap - trailing }

    /// Ширина тексту одним рядком
    static func width(of text: String) -> Double {
        NSAttributedString(string: text, attributes: [.font: font]).size().width
    }

    var body: some View {
        let content = max(Self.lineHeight, CGFloat(model.liveHeight.value(at: time)))
        let maxHeight = Self.lineHeight * Self.maxLines
        let visible = min(content, maxHeight)
        let scroll = content - visible
        // Новий рядок, поки капсула до нього доростає, проявляється знизу, а не обрізаний навпіл
        let incoming = max(0, CGFloat(model.liveHeight.target) - content)
        HStack(alignment: .bottom, spacing: Self.gap) {
            Canvas { context, _ in
                OverlayPill.drawIndicators(model: model, time: time,
                                           center: CGPoint(x: Self.indicatorSize / 2, y: Self.lineHeight / 2), in: context)
            }
            .frame(width: Self.indicatorSize, height: Self.lineHeight)
            Canvas { context, size in draw(context, size: size, scroll: scroll) }
                .frame(width: Self.textWidth, height: visible)
                .mask(
                    VStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                            .frame(height: min(Self.fade, scroll))
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                            .frame(height: min(Self.lineHeight * 0.6, incoming))
                    }
                )
        }
        .padding(.leading, Self.leading)
        .padding(.trailing, Self.trailing)
        .padding(.vertical, Self.vertical)
        .background(
            RoundedRectangle(cornerRadius: 19, style: .continuous)
                .fill(LinearGradient(colors: [Color(white: 0.17), Color(white: 0.07)], startPoint: .top, endPoint: .bottom))
        )
        .overlay(RoundedRectangle(cornerRadius: 19, style: .continuous).strokeBorder(Color.white.opacity(0.13), lineWidth: 0.5))
        .overlay(
            // Розпізнавання: градієнт пігулки повільно обходить контур
            RoundedRectangle(cornerRadius: 19, style: .continuous).strokeBorder(
                AngularGradient(colors: [RGB.palette(0).color, RGB.palette(1.0 / 3).color, RGB.palette(2.0 / 3).color, RGB.palette(0).color],
                                center: .center, angle: .degrees(time * 120)),
                lineWidth: 1)
            .opacity(0.75 * phaseValue { $0 == .transcribing ? 1 : 0 })
        )
        .shadow(color: .black.opacity(0.3), radius: 8, y: 3)
    }

    /// Значення, що плавно переходить між попередньою й поточною фазою, як анімація пігулки
    private func phaseValue(_ value: (OverlayPhase) -> Double) -> Double {
        let blend = smoothstep((time - model.phaseChangedAt) / 0.5)
        let from = value(model.previousPhase), to = value(model.phase)
        return from + (to - from) * blend
    }

    private func draw(_ context: GraphicsContext, size: CGSize, scroll: CGFloat) {
        // Поки текст уточнюється після запису — трохи тьмяніший
        let base = phaseValue { $0 == .transcribing ? 0.6 : 0.92 }
        func word(_ text: String, x: CGFloat, line: Int, opacity: Double, white: Double = 0.97) {
            let y = (CGFloat(line) + 0.5) * Self.lineHeight - scroll
            guard opacity > 0.005, y > -Self.lineHeight, y < size.height + Self.lineHeight else { return }
            let label = Text(text).font(Font(Self.font)).foregroundColor(Color(white: white).opacity(opacity))
            context.draw(label, at: CGPoint(x: x, y: y), anchor: .leading)
        }
        // Поки нічого не почуто — тьмяна підказка; зникає, коли проявляється перше слово
        let shown = model.liveWords.first?.opacity(at: time) ?? 0
        let listening = phaseValue { $0 == .recording || $0 == .handsFree ? 1 : 0 }
        word("Слухаю…", x: 0, line: 0, opacity: 0.4 * listening * (1 - shown), white: 0.8)
        for fading in model.fadingWords {
            word(fading.text, x: CGFloat(fading.x), line: fading.line, opacity: base * fading.opacity(at: time))
        }
        for live in model.liveWords {
            word(live.text, x: CGFloat(live.position.value(at: time)), line: live.line, opacity: base * live.opacity(at: time))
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
    private static let morphDuration = 0.35

    private static var barsWidth: CGFloat {
        CGFloat(barCount) * barWidth + CGFloat(barCount - 1) * barSpacing
    }

    var body: some View {
        Canvas { context, _ in draw(context) }
            .frame(width: Self.indicatorSize + Self.gap + Self.barsWidth, height: Self.height)
            .padding(.horizontal, 14)
            .frame(height: 36)
            .background(
                Capsule().fill(LinearGradient(colors: [Color(white: 0.17), Color(white: 0.07)], startPoint: .top, endPoint: .bottom))
            )
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.13), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.3), radius: 8, y: 3)
    }

    // MARK: - Малювання

    private func draw(_ context: GraphicsContext) {
        let progress = min(1, max(0, (time - model.phaseChangedAt) / Self.morphDuration))
        let blend = progress * progress * (3 - 2 * progress) // smoothstep
        let level = model.level(at: time)
        let from = model.previousPhase
        let to = model.phase

        Self.drawIndicators(model: model, time: time, center: CGPoint(x: Self.indicatorSize / 2, y: Self.height / 2), in: context)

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
        case .hidden, .done, .failed:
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
        case .transcribing:
            return RGB.palette(Double(i) / Double(Self.barCount) * 0.9 - time * 0.45)
        case .done:
            return RGB(0.34, 0.84, 0.5)
        case .failed:
            return RGB(1, 0.36, 0.36)
        }
    }

    /// Індикатор фази з плавним переходом від попередньої — і в пігулці, і в капсулі режиму тексту
    static func drawIndicators(model: OverlayModel, time: TimeInterval, center: CGPoint, in context: GraphicsContext) {
        let progress = min(1, max(0, (time - model.phaseChangedAt) / morphDuration))
        let blend = progress * progress * (3 - 2 * progress)
        let level = model.level(at: time)
        for (phase, alpha) in [(model.previousPhase, 1 - blend), (model.phase, blend)] where alpha > 0.01 {
            var layer = context
            layer.opacity = alpha
            drawIndicator(phase, level: level, time: time, center: center, in: layer)
        }
    }

    private static func drawIndicator(_ phase: OverlayPhase, level: Double, time: TimeInterval, center: CGPoint, in context: GraphicsContext) {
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
        case .done:
            var check = Path()
            check.move(to: CGPoint(x: center.x - 4, y: center.y + 0.2))
            check.addLine(to: CGPoint(x: center.x - 1.2, y: center.y + 3))
            check.addLine(to: CGPoint(x: center.x + 4, y: center.y - 2.8))
            context.stroke(check, with: .color(RGB(0.34, 0.84, 0.5).color),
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

    private func mix(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
}

struct RGB {
    let r, g, b: Double

    init(_ r: Double, _ g: Double, _ b: Double) {
        self.r = r; self.g = g; self.b = b
    }

    var color: Color { Color(red: r, green: g, blue: b) }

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
