import Foundation

/// Мовний пакет TinyASR: окрема модель на кілька мов. Завантажується лише вибраний.
struct TinyASRPack: Identifiable, Hashable {
    /// Ім'я файлу в репозиторії без розширення
    let id: String
    /// Коди мов, як у DictationLanguage
    let languages: [String]
    /// Розмір і контрольна сума стиснутого файлу (.tzf.gz)
    let bytes: Int
    let sha256: String

    static let directory = Settings.modelsDirectory.appendingPathComponent("tinyasr", isDirectory: true)
    static let fileExtension = "tzf"

    var fileName: String { "\(id).\(Self.fileExtension)" }
    var path: String { Self.directory.appendingPathComponent(fileName).path }

    /// Пакет на диску разом із детектором мовлення, без якого він не завантажиться
    var isInstalled: Bool { TinyASREngine.isModelFile(path) }

    func supports(_ language: String) -> Bool { languages.contains(Self.packCode(language)) }

    /// Нюношк у whisper — окрема мова, у TinyASR — різновид норвезької
    private static func packCode(_ language: String) -> String { language == "nn" ? "no" : language }

    /// Назви мов українською: «Англійська, Російська, Українська»
    var languageNames: [String] { languages.map(Self.name) }

    /// Коротка назва для списку моделей: у деяких пакетах сім мов
    var title: String {
        let names = languageNames
        let list = names.prefix(3).joined(separator: ", ") + (names.count > 3 ? " і ще \(names.count - 3)" : "")
        return "TinyASR · \(list)"
    }

    private static let locale = Locale(identifier: "uk_UA")

    /// Не DictationLanguage.name: киргизької, курдської й орія whisper не знає
    private static func name(_ code: String) -> String {
        let name = locale.localizedString(forLanguageCode: code) ?? code
        return name.prefix(1).uppercased() + name.dropFirst()
    }

    static func pack(at path: String) -> TinyASRPack? {
        let name = (path as NSString).lastPathComponent
        return all.first { $0.fileName == name }
    }

    /// Пакети з цією мовою, найкорисніший перший: той, де більше мов, якими користується власник Mac.
    /// Для «auto» — усі, де є хоч одна з мов системи.
    static func recommended(for language: String) -> [TinyASRPack] {
        let own = Set(Locale.preferredLanguages.compactMap { Locale(identifier: $0).language.languageCode?.identifier }
                      + DictationLanguage.pinnedCodes)
        func score(_ pack: TinyASRPack) -> Int { own.filter(pack.supports).count }
        let matching = all.filter { language == DictationLanguage.auto ? score($0) > 0 : $0.supports(language) }
        // За рівної кількості — порядок каталогу
        return matching.enumerated().sorted { (score($1.element), $0.offset) < (score($0.element), $1.offset) }.map(\.element)
    }

    // Репозиторій закріплено на коміті: файл за цим посиланням не зміниться
    static func url(_ file: String) -> URL {
        URL(string: "https://huggingface.co/TelegramMessenger/TinyASR/resolve/66eb28e9aa05ea81270ea0d4d65a4e1676df85b7/models/\(file)")!
    }

    /// Детектор мовлення Silero VAD, один на всі пакети
    static let vadFileName = "silero_vad.onnx"
    static let vadBytes = 1_936_861
    static let vadSHA256 = "4f4fd094f7d05a852d037c5c190c91fd2c0b87047f4f788da63ad7322e7fbc13"

    static let all: [TinyASRPack] = [
        TinyASRPack(id: "en-ru-uk", languages: ["en", "ru", "uk"], bytes: 33400935,
                    sha256: "5215d4e6c90b9c119f1267862d83833ba5b6ea9c28c5df4ebefe4265e26f2f53"),
        TinyASRPack(id: "be", languages: ["be"], bytes: 36771925,
                    sha256: "550c75a2e67f7d9a8f9a294a30d174ea3d4e6823035ce7905581f034c406f744"),
        TinyASRPack(id: "pl-cs-sk", languages: ["pl", "cs", "sk"], bytes: 31813763,
                    sha256: "66ecf9a7b787e9dc77e8b1eb56357e38f309101ea8c531825b34961f8da891fd"),
        TinyASRPack(id: "en-es-it-pt", languages: ["en", "es", "it", "pt"], bytes: 32201841,
                    sha256: "7f2dcfcf16abd076769291aff538afa48ae08697c1ec69b90c7b9896f28b2e20"),
        TinyASRPack(id: "fr-de", languages: ["fr", "de"], bytes: 32274593,
                    sha256: "bad824503ae2250abab9004e36e863746e540209e01200a2294314e185a6b226"),
        TinyASRPack(id: "nl-sv-no-da-is-af", languages: ["nl", "sv", "no", "da", "is", "af"], bytes: 38278216,
                    sha256: "f3953e13b986071c11fc333ae6d9ca973fc0a67e9364fb5203e4ac7082e8d234"),
        TinyASRPack(id: "ro-sq", languages: ["ro", "sq"], bytes: 36809390,
                    sha256: "3ded1e7a2330cf38ebabbf1521d90f91ab6f3c32fbf01be009910fc190546d91"),
        TinyASRPack(id: "bg-sr-hr-bs-sl-mk", languages: ["bg", "sr", "hr", "bs", "sl", "mk"], bytes: 36792910,
                    sha256: "5a0818f88129b4ca15a6e5684901329a056661d9b8b8025d69ac8bb242d9d189"),
        TinyASRPack(id: "hu-fi-et", languages: ["hu", "fi", "et"], bytes: 37774766,
                    sha256: "1a9748a89206e1dd0d34111d36e9c26e6ce81118da9258287601adcaaebca353"),
        TinyASRPack(id: "lt-lv", languages: ["lt", "lv"], bytes: 36807639,
                    sha256: "908d833e27a77289c20ff114b9567e45836d33eb7b79af037df649906b7d6991"),
        TinyASRPack(id: "el", languages: ["el"], bytes: 35845004,
                    sha256: "d3f8672c1908d2bcc34c92ee33b32ea89deea0c0e94559b923d5b4a7f3cc2361"),
        TinyASRPack(id: "tr-az", languages: ["tr", "az"], bytes: 31313496,
                    sha256: "8c24de3262e4615cb0734a32be7ebf9e48eaddf60d9a9bfd4f95d16bb0691a78"),
        TinyASRPack(id: "ka-hy", languages: ["ka", "hy"], bytes: 36813389,
                    sha256: "28977ea8f4dae34968e1bc8f717dc8c34773fdbad97e5991c4fa369e22e5d73b"),
        TinyASRPack(id: "kk-ky", languages: ["kk", "ky"], bytes: 37766858,
                    sha256: "9af0bc3bb49824d7c5e02a9f81118b19d5d8984af75479a8ab18e8e0ccc7bd12"),
        TinyASRPack(id: "uz", languages: ["uz", "en"], bytes: 34192838,
                    sha256: "28593eb4d94907077162a508c3953913e25ee1ae7e1c49888812e86e4a955546"),
        TinyASRPack(id: "tg", languages: ["tg"], bytes: 36742394,
                    sha256: "362f72d70df36b7c7dfeb78b440165d2c3035468dcb39eed0997aa371ebe2f69"),
        TinyASRPack(id: "tk", languages: ["tk"], bytes: 36778359,
                    sha256: "17c8a03f92f6a80f3d20536fea81b685b8fe801f7b2226c767cf0f27fb27c967"),
        TinyASRPack(id: "tt-ba", languages: ["tt", "ba"], bytes: 37754681,
                    sha256: "3417ec872ce7cd9fff0935534a01d788d05b66d5c3e1b6c84f2b46d020442052"),
        TinyASRPack(id: "mn", languages: ["mn"], bytes: 36715471,
                    sha256: "4ad0c074a4996f2e7de27a96504b5967fb53dc218b1c701c7c7b34d87f50f295"),
        TinyASRPack(id: "he", languages: ["he"], bytes: 37799563,
                    sha256: "dcda824d137c690816796803af6dfccaab82beb3a1d9387e446803b12aa2d365"),
        TinyASRPack(id: "am", languages: ["am"], bytes: 36730123,
                    sha256: "51a75b6df8bdc1b1d220015c5a9849499dfe63b8e1c59b7e9d4fa5777f6bb827"),
        TinyASRPack(id: "ar", languages: ["ar"], bytes: 31288180,
                    sha256: "ab77dcb6a17fd2b4b0d0ecf1534f6b1147ab28dbabcd6e5a4c4340bdd5eeb4e3"),
        TinyASRPack(id: "ku", languages: ["ku"], bytes: 36787158,
                    sha256: "142e1985f19571e75761fecd7d40d27d67f6c21090e4245cdebbb28205b08ae8"),
        TinyASRPack(id: "fa", languages: ["fa"], bytes: 35815690,
                    sha256: "88dce8f9af55e337f325834222808017fe5764a35e5a8ac52375b4779808e71f"),
        TinyASRPack(id: "en-fa", languages: ["en", "fa"], bytes: 30111631,
                    sha256: "026ec5da9f9eede7619f2c18e1fe2766a389dd6368f998572d2edc7cb9e36411"),
        TinyASRPack(id: "hi-mr-ur", languages: ["hi", "mr", "ur"], bytes: 31845582,
                    sha256: "e3e961db0dfb0fc7508b70015280a1e7aae97d5a458840ca08b7d475e59a94ed"),
        TinyASRPack(id: "bn", languages: ["bn"], bytes: 35834382,
                    sha256: "acf676cdf33b97072f83224a5af7af105f1a4d86d7e448b6a4afc5d387cba791"),
        TinyASRPack(id: "gu-bn-pa-si-or-as", languages: ["gu", "bn", "pa", "si", "or", "as"], bytes: 38290793,
                    sha256: "5199fb8981ed019731d7baa1b078043607814b9c10ee76f0ef741a4583d9c83d"),
        TinyASRPack(id: "ta-te-kn-ml", languages: ["ta", "te", "kn", "ml"], bytes: 38749394,
                    sha256: "650a602c38c3472f0edc7aed79419fa059dc1b8887dc2e49e2333503add04853"),
        TinyASRPack(id: "id-ms", languages: ["id", "ms"], bytes: 31307736,
                    sha256: "5f4dc3a9a59b4ffbac3dfcef3cbd487c1859cb3967f38c1400e7a85230ae7eac"),
        TinyASRPack(id: "vi", languages: ["vi"], bytes: 36794068,
                    sha256: "57435cb0ccc03aabd571b15fe550dcb5474f7abc75d4e7f541aaa7d5cf6d25fe"),
        TinyASRPack(id: "th-lo", languages: ["th", "lo"], bytes: 36804870,
                    sha256: "0293cfe94a3a344c308365e348570427d6436f7bcc737da961d69eedc4c2b7d8"),
        TinyASRPack(id: "my", languages: ["my"], bytes: 35838550,
                    sha256: "d0deec7b8c745e5f66424c3b98e745d300b0c5f881372a040216dfcbdffda7ce"),
        TinyASRPack(id: "en-km", languages: ["en", "km"], bytes: 30127841,
                    sha256: "3c967ecf85208ef859f8610084df306b844f01a82f072aeda1413f960774d590"),
        TinyASRPack(id: "zh", languages: ["zh"], bytes: 37248428,
                    sha256: "533cd1ccf30fc6f4e0308dfa81f80f0323bacc51a927c1850a24e7a8e176bb59"),
        TinyASRPack(id: "yue", languages: ["yue"], bytes: 39728127,
                    sha256: "8e7cce5aed5c546930259bb7f0eb5073b72194c2a403775b5b30e00c32fec29e"),
        TinyASRPack(id: "ja", languages: ["ja"], bytes: 38764152,
                    sha256: "a45ae9ceefd835f445129186d305162ee40a2c7603b2c8bd762e4a51cbb303d7"),
        TinyASRPack(id: "ko", languages: ["ko"], bytes: 37771646,
                    sha256: "90628502ceb88b0d06f7d47a0d01f2a2c5be7ff5df940050c8a58837396a24f0"),
    ]
}
