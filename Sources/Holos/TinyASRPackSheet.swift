import SwiftUI

/// Другий крок після вибору TinyASR: який мовний пакет завантажити. Поки він завантажується,
/// працює попередня модель; готовий пакет вибирається сам.
struct TinyASRPackSheet: View {
    let close: () -> Void
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var downloader = TinyASRDownloader.shared
    @State private var search = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Мовний пакет TinyASR").font(.headline)
                Text("Кожен пакет — окрема модель для кількох мов. Завантажиться лише той, який виберете.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                TextField("Пошук", text: $search, prompt: Text("Знайти мову"))
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
            }
            .padding([.horizontal, .top], 20)
            .padding(.bottom, 12)
            Divider()
            List {
                if !recommended.isEmpty {
                    Section(settings.language == DictationLanguage.auto
                            ? "Для ваших мов" : "Для мови «\(DictationLanguage.name(for: settings.language))»") {
                        ForEach(recommended, content: row)
                    }
                }
                if !others.isEmpty {
                    Section("Інші мови") { ForEach(others, content: row) }
                }
            }
            // Інакше список заходить під поле пошуку
            .clipped()
            .overlay {
                if recommended.isEmpty && others.isEmpty {
                    Text("Такої мови в TinyASR немає").foregroundStyle(.secondary)
                }
            }
            HStack {
                if let failure = downloader.failure {
                    Label(failure, systemImage: "xmark.octagon.fill").foregroundStyle(.red).lineLimit(2)
                } else {
                    Text("Завантажується з huggingface.co").font(.footnote).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Закрити", action: close).keyboardShortcut(.cancelAction)
            }
            .padding(16)
        }
        .frame(width: 480, height: 460)
    }

    private var recommended: [TinyASRPack] { TinyASRPack.recommended(for: settings.language).filter(matches) }

    private var others: [TinyASRPack] {
        let first = Set(TinyASRPack.recommended(for: settings.language))
        return TinyASRPack.all.filter { !first.contains($0) && matches($0) }
    }

    private func matches(_ pack: TinyASRPack) -> Bool {
        let query = search.trimmingCharacters(in: .whitespaces)
        return query.isEmpty || pack.languageNames.contains { $0.localizedCaseInsensitiveContains(query) }
    }

    private func row(_ pack: TinyASRPack) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(pack.languageNames.joined(separator: ", ")).fixedSize(horizontal: false, vertical: true)
                Text("\(pack.bytes / 1_000_000) МБ").font(.footnote).foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            if downloader.active == pack {
                ProgressView(value: downloader.progress).frame(width: 90)
                Button("Скасувати") { downloader.cancel() }
            } else if settings.engine == TinyASREngine.self && settings.activeModelPath == pack.path && pack.isInstalled {
                Label("Вибрано", systemImage: "checkmark").foregroundStyle(.secondary)
            } else if pack.isInstalled {
                Button("Вибрати") { select(pack) }
            } else {
                Button("Завантажити") { downloader.start(pack) { select(pack) } }
                    .disabled(downloader.active != nil)
            }
        }
        .padding(.vertical, 3)
    }

    private func select(_ pack: TinyASRPack) {
        settings.use(pack.path, engine: TinyASREngine.self)
        close()
    }
}
