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

    /// Текст під час диктування (Settings.livePreview): слова з моментом, коли кожне з'явилося,
    /// щоб нове слово проявлялося, а те, що лишилося з попередньої чернетки, — ні
    @Published private(set) var liveWords: [LiveWord] = []

    func setLiveText(_ text: String, at time: TimeInterval = Date.timeIntervalSinceReferenceDate) {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        liveWords = LiveWord.carryOver(liveWords, to: words, at: time)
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

struct LiveWord: Equatable {
    let text: String
    let appearedAt: TimeInterval

    /// Слова нової чернетки, які є й у попередній (найдовша спільна підпослідовність), зберігають свій
    /// момент появи: дописане в кінці чи виправлене посередині проявляється, решта стоїть спокійно.
    /// Розділові знаки й регістр не враховуються — «слово» → «Слово,» не мерехтить
    static func carryOver(_ old: [LiveWord], to words: [String], at time: TimeInterval) -> [LiveWord] {
        func key(_ word: String) -> String { word.lowercased().trimmingCharacters(in: .punctuationCharacters) }
        let a = old.map { key($0.text) }, b = words.map(key)
        guard !a.isEmpty, !b.isEmpty else { return words.map { LiveWord(text: $0, appearedAt: time) } }
        var table = [[Int]](repeating: [Int](repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                table[i][j] = a[i] == b[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
            }
        }
        var result: [LiveWord] = []
        var i = 0, j = 0
        while j < b.count {
            if i < a.count && a[i] == b[j] {
                result.append(LiveWord(text: words[j], appearedAt: old[i].appearedAt))
                i += 1; j += 1
            } else if i < a.count && table[i + 1][j] >= table[i][j + 1] {
                i += 1
            } else {
                result.append(LiveWord(text: words[j], appearedAt: time))
                j += 1
            }
        }
        return result
    }
}

/// Пігулка, що анімується в часі, і над нею — текст під час диктування
struct OverlayView: View {
    @ObservedObject var model: OverlayModel

    var body: some View {
        let hidden = model.phase == .hidden
        let showText = !model.liveWords.isEmpty && model.phase != .failed
        TimelineView(.animation(minimumInterval: nil, paused: hidden)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            VStack(spacing: 8) {
                if showText {
                    LiveTextCard(words: model.liveWords, phase: model.phase, time: time)
                        .transition(.asymmetric(
                            insertion: .opacity.combined(with: .scale(scale: 0.92, anchor: .bottom)).combined(with: .offset(y: 8)),
                            removal: .opacity.combined(with: .scale(scale: 0.96, anchor: .bottom))))
                }
                OverlayPill(model: model, time: time)
            }
            .animation(.spring(response: 0.4, dampingFraction: 0.8), value: showText)
            .animation(.spring(response: 0.28, dampingFraction: 0.86), value: model.liveWords.count)
        }
        .scaleEffect(hidden ? 0.6 : 1, anchor: .bottom)
        .opacity(hidden ? 0 : 1)
        .animation(.spring(response: 0.32, dampingFraction: 0.72), value: hidden)
        .padding(.bottom, OverlayLayout.bottomInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }
}

enum OverlayLayout {
    /// Вікно з запасом під картку з текстом і тіні; мишу воно не перехоплює
    static let panelSize = CGSize(width: 640, height: 220)
    /// Від низу вікна до пігулки — як було, коли вікно мало лише пігулку
    static let bottomInset: CGFloat = 22
}

/// Картка з текстом, що розпізнається, над пігулкою. Нове слово проявляється в кольорах пігулки
/// й за секунду стає білим; видно три останні рядки, старші плавно зникають угорі.
struct LiveTextCard: View {
    let words: [LiveWord]
    let phase: OverlayPhase
    let time: TimeInterval

    @State private var textHeight: CGFloat = 0

    private static let font = NSFont.systemFont(ofSize: 15, weight: .medium)
    private static let lineSpacing: CGFloat = 3
    private static let lineHeight = ceil(font.ascender - font.descender + font.leading)
    static let maxLines: CGFloat = 3
    private static let maxTextHeight = lineHeight * maxLines + lineSpacing * (maxLines - 1)
    static let maxWidth: CGFloat = 540
    private static let fade: CGFloat = 16

    var body: some View {
        let overflowing = textHeight > Self.maxTextHeight + 1
        Text(attributed)
            .font(Font(Self.font))
            .lineSpacing(Self.lineSpacing)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { textHeight = $0 }
            .modifier(BottomCap(maxWidth: Self.maxWidth - 32, maxHeight: Self.maxTextHeight))
            .clipped()
            .mask(
                LinearGradient(stops: [.init(color: .clear, location: 0),
                                       .init(color: .black, location: overflowing ? Self.fade / Self.maxTextHeight : 0)],
                               startPoint: .top, endPoint: .bottom)
            )
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(LinearGradient(colors: [Color(white: 0.16), Color(white: 0.07)], startPoint: .top, endPoint: .bottom))
            )
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.white.opacity(0.13), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.3), radius: 10, y: 4)
    }

    private var attributed: AttributedString {
        let white = RGB(0.96, 0.96, 0.98)
        var result = AttributedString()
        for (index, word) in words.enumerated() {
            let age = max(0, time - word.appearedAt)
            let appear = smoothstep(age / 0.35)
            let settle = smoothstep(age / 1.1)
            var color = RGB.palette(Double(index) * 0.06 - time * 0.35).mix(white, settle)
            var alpha = appear
            switch phase {
            case .transcribing:
                // Та сама хвиля, що біжить смужками пігулки: текст уточнюється
                let wave = 0.5 + 0.5 * sin(time * 6.5 - Double(index) * 0.45)
                alpha *= 0.55 + 0.45 * wave
                color = color.mix(RGB.palette(Double(index) * 0.06 - time * 0.45), 0.35 * wave)
            case .done:
                break
            default:
                alpha *= 0.96
            }
            var piece = AttributedString(index == 0 ? word.text : " " + word.text)
            piece.foregroundColor = color.color.opacity(alpha)
            result += piece
        }
        if phase == .recording || phase == .handsFree {
            // Крапка-курсор: пульсує, поки слухаємо
            let pulse = 0.35 + 0.65 * (0.5 + 0.5 * sin(time * 5))
            var caret = AttributedString(" \u{25CF}")
            caret.foregroundColor = RGB.palette(-time * 0.35).color.opacity(pulse)
            caret.font = Font(NSFont.systemFont(ofSize: 9, weight: .bold))
            caret.baselineOffset = 2
            result += caret
        }
        return result
    }

    private func smoothstep(_ value: Double) -> Double {
        let t = min(1, max(0, value))
        return t * t * (3 - 2 * t)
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

        for (phase, alpha) in [(from, 1 - blend), (to, blend)] where alpha > 0.01 {
            var layer = context
            layer.opacity = alpha
            drawIndicator(phase, level: level, in: layer)
        }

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

    private func drawIndicator(_ phase: OverlayPhase, level: Double, in context: GraphicsContext) {
        let center = CGPoint(x: Self.indicatorSize / 2, y: Self.height / 2)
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

/// Облягає текст, але не ширше й не вище за межу; вищий текст притиснутий донизу — видно останні рядки.
/// (frame(maxWidth:) розтягнув би коротку фразу на всю ширину)
private struct BottomCap: ViewModifier {
    let maxWidth: CGFloat
    let maxHeight: CGFloat

    func body(content: Content) -> some View {
        CapLayout(maxWidth: maxWidth, maxHeight: maxHeight) { content }
    }

    private struct CapLayout: Layout {
        let maxWidth: CGFloat
        let maxHeight: CGFloat

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            guard let child = subviews.first else { return .zero }
            let size = child.sizeThatFits(childProposal(proposal))
            return CGSize(width: min(size.width, maxWidth), height: min(size.height, maxHeight))
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            guard let child = subviews.first else { return }
            let childProposal = childProposal(proposal)
            let size = child.sizeThatFits(childProposal)
            child.place(at: CGPoint(x: bounds.minX, y: bounds.maxY - size.height), anchor: .topLeading,
                        proposal: ProposedViewSize(width: size.width, height: size.height))
        }

        private func childProposal(_ proposal: ProposedViewSize) -> ProposedViewSize {
            ProposedViewSize(width: min(proposal.width ?? maxWidth, maxWidth), height: nil)
        }
    }
}
