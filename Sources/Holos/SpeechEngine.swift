import Foundation

/// Рушій розпізнавання. Не потокобезпечний: викликати з однієї послідовної черги.
protocol SpeechEngine: AnyObject {
    /// `path` — файл моделі (whisper) або тека з моделями Core ML (Parakeet), або мовний пакет (TinyASR)
    func load(path: String) throws
    func unload()
    /// Перше розпізнавання після завантаження повільніше — проганяємо секунду тиші заздалегідь
    func warmUp()
    /// `language` — код мови або «auto»; `prompt` і `options` кожен рушій використовує, наскільки вміє
    func transcribe(_ input: [Float], prompt: String, language: String, options: Transcriber.Options) -> String
}

/// Рушій вибирається разом із моделлю (InstalledModel) — окремого перемикача немає
enum SpeechEngineKind: String {
    case whisper, parakeet, tinyasr

    func makeEngine() -> SpeechEngine {
        switch self {
        case .whisper: return Transcriber()
        case .parakeet: return ParakeetEngine()
        case .tinyasr: return TinyASREngine()
        }
    }
}

/// Рушій, досить швидкий, щоб показувати текст, поки триває запис. Whisper — ні.
/// Викликати з тієї самої черги, що й SpeechEngine.
protocol LivePreviewEngine: SpeechEngine {
    /// Перед кожним новим записом
    func resetPreview()
    /// Чернетка всього записаного досі (`samples` — від початку запису). `cancelled` перевіряється
    /// якомога частіше: непотрібна чернетка не має затримувати фінальне розпізнавання в тій самій черзі
    func preview(_ samples: [Float], prompt: String, language: String, cancelled: @escaping () -> Bool) -> String
}

extension SpeechEngineKind {
    var supportsLivePreview: Bool { self != .whisper }
}

extension Transcriber: SpeechEngine {}
