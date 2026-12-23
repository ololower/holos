import AppKit
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

// Вкладки вікна налаштувань (див. SettingsWindowController). Кожна — звичайна згрупована форма,
// як у Системних параметрах: пояснення — у підписах під розділами й під перемикачами.
// Показуємо лише те, що стосується вибраного: дозволи — коли їх бракує, налаштування whisper — коли вибрано whisper.

private let paneWidth: CGFloat = 520

/// Перемикач із поясненням під назвою — як у Системних параметрах
private struct DescribedToggle: View {
    let title: String
    let description: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            Text(title)
            Text(description)
        }
        .toggleStyle(.switch)
    }
}

/// Підпис під розділом — дрібний сірий текст ліворуч, як у Системних параметрах
/// (стандартний footer у згрупованій формі на macOS вирівнюється праворуч)
private struct Footnote: View {
    let text: String
    var warning = false

    init(_ text: String, warning: Bool = false) {
        self.text = text
        self.warning = warning
    }

    var body: some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(warning ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Багаторядкове поле з підказкою, коли порожнє. TextEditor, а не TextField з axis: .vertical —
/// той у згрупованій формі малює текст жирним.
private struct TextArea: View {
    @Binding var text: String
    let placeholder: String
    let height: CGFloat

    var body: some View {
        TextEditor(text: $text)
            .font(.body)
            .scrollContentBackground(.hidden)
            .frame(height: height)
            .overlay(alignment: .topLeading) {
                if text.isEmpty {
                    Text(placeholder)
                        .font(.body)
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                }
            }
    }
}

/// Індикатор рівня мікрофона, як у Системних параметрах → Звук
private struct LevelMeter: View {
    /// 0…1, де 1 — 0 дБ
    let level: Double

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.1))
                Capsule()
                    .fill(color)
                    .frame(width: max(0, geometry.size.width * level))
            }
        }
        .frame(height: 6)
        .animation(.linear(duration: 0.08), value: level)
    }

    /// Мовлення зазвичай −30…−15 дБ — зелена зона; ближче до 0 — ризик перевантаження
    private var color: Color {
        level > 0.9 ? .red : level > 0.8 ? .yellow : .green
    }
}

// MARK: - Загальні

struct GeneralPane: View {
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var status = AppStatus.shared
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        Form {
            if needsPermissions {
                Section {
                    permissionRow("Мікрофон", allowed: status.microphoneAllowed) {
                        Permissions.requestMicrophone { _ in }
                    }
                    permissionRow("Універсальний доступ", allowed: status.accessibilityAllowed) {
                        Permissions.requestAccessibility()
                        Permissions.openSettings("Privacy_Accessibility")
                    }
                } header: {
                    Text("Потрібні дозволи")
                } footer: {
                    Footnote("Універсальний доступ — щоб чути клавішу в будь-якій програмі й вставляти текст.")
                }
            }

            Section {
                Picker("Клавіша", selection: $settings.triggerKey) {
                    ForEach(TriggerKey.allCases) { Text($0.title).tag($0) }
                }
                DescribedToggle(title: "Запис без утримання",
                                description: "Двічі натисніть клавішу й говоріть; ще раз — вставити, Esc — скасувати.",
                                isOn: $settings.handsFree)
                Picker("Мова", selection: $settings.language) {
                    Text("Автовизначення").tag(DictationLanguage.auto)
                    Divider()
                    ForEach(DictationLanguage.pinned) { Text($0.name).tag($0.code) }
                    Divider()
                    ForEach(DictationLanguage.others) { Text($0.name).tag($0.code) }
                }
                Toggle("Звук на початку й у кінці запису", isOn: $settings.playSounds)
                    .toggleStyle(.switch)
            } header: {
                Text("Диктування")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    if settings.triggerKey == .fn {
                        Footnote("Для fn у Системних параметрах → Клавіатура встановіть «Натискання 🌐» на «Нічого не робити».", warning: true)
                    }
                    if settings.language == DictationLanguage.auto {
                        Footnote("На коротких фразах автовизначення може сплутати українську з російською — краще вибрати мову явно.", warning: true)
                    }
                }
            }

            Section {
                LabeledContent("Під час диктування") {
                    Text(settings.triggerKey == .rightOption
                         ? "тримайте лівий ⌥, поки відпускаєте правий ⌥"
                         : "тримайте ⌥, поки відпускаєте \(settings.triggerKey.shortTitle)")
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Останній текст") {
                    Text("⌃⌥H").foregroundStyle(.secondary)
                }
            } header: {
                Text("Поправити текст перед вставкою")
            } footer: {
                Footnote("Відкриється вікно з розпізнаним текстом і списком замін, що спрацюють. ↵ — вставити, ⌥↵ — новий рядок, esc — скасувати. Якщо змінено одне слово, його можна додати в заміни.")
            }

            Section {
                Toggle("Запускати під час входу в систему", isOn: $launchAtLogin)
                    .toggleStyle(.switch)
                    .onChange(of: launchAtLogin) { _, enabled in setLaunchAtLogin(enabled) }
                Toggle("Перезапускати після збою", isOn: $settings.restartAfterCrash)
                    .toggleStyle(.switch)
                    .onChange(of: settings.restartAfterCrash) { _, enabled in Watchdog.sync(enabled: enabled) }
            } header: {
                Text("Запуск")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    if settings.restartAfterCrash && !Watchdog.isInstalledCopy {
                        Footnote("Перезапуск працює лише для копії в /Applications.", warning: true)
                    }
                    Footnote(settings.keepJournal
                             ? "Holos \(AppDelegate.version) · працює офлайн: аудіо нікуди не надсилається, а диктування зберігаються на цьому Mac."
                             : "Holos \(AppDelegate.version) · працює офлайн: аудіо лише в пам’яті й нікуди не надсилається.")
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: paneWidth, height: needsPermissions ? 690 : 550)
    }

    private var needsPermissions: Bool {
        !status.microphoneAllowed || !status.accessibilityAllowed
    }

    private func permissionRow(_ title: String, allowed: Bool, request: @escaping () -> Void) -> some View {
        LabeledContent(title) {
            if allowed {
                Label("Надано", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Button("Надати…", action: request)
            }
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            Log.app.error("Автозапуск: \(error.localizedDescription, privacy: .public)")
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}

// MARK: - Мікрофон

struct MicrophonePane: View {
    @ObservedObject private var settings = Settings.shared
    @State private var microphones: [AudioInputDevice] = []
    @State private var automatic: AudioInputDevice?
    @State private var current: AudioInputDevice?
    @StateObject private var tester = MicrophoneTester()

    var body: some View {
        Form {
            Section {
                Picker("Мікрофон", selection: $settings.microphoneUID) {
                    Text(automatic.map { "Автоматично — \($0.name)" } ?? "Автоматично").tag("")
                    Divider()
                    ForEach(microphones) { Text($0.name).tag($0.uid) }
                    if !settings.microphoneUID.isEmpty && !microphones.contains(where: { $0.uid == settings.microphoneUID }) {
                        Text("\(settings.microphoneName.isEmpty ? "Вибраний мікрофон" : settings.microphoneName) (від’єднаний)")
                            .tag(settings.microphoneUID)
                    }
                }
            } footer: {
                Footnote("«Автоматично» і коли вибраний від’єднано: спершу дротовий мікрофон, Bluetooth — в останню чергу.")
            }

            Section {
                LabeledContent("Підсилення") {
                    HStack(spacing: 10) {
                        // Без step: інакше macOS малює 36 поділок; до цілих дБ округлює прив'язка
                        Slider(value: gain, in: Settings.gainRange)
                            .frame(width: 190)
                        Text(Self.format(decibels: gain.wrappedValue))
                            .monospacedDigit()
                            .frame(width: Self.trailingWidth, alignment: .trailing)
                    }
                    .disabled(current == nil)
                }
                LabeledContent("Рівень") {
                    HStack(spacing: 10) {
                        LevelMeter(level: tester.level)
                            .frame(width: 190)
                        Button(tester.isRunning ? "Зупинити" : "Перевірити", action: toggleTest)
                            .fixedSize()
                            .frame(width: Self.trailingWidth, alignment: .trailing)
                    }
                    .disabled(current == nil)
                }
                if tester.isRunning {
                    Label("Говоріть, як під час диктування…", systemImage: "waveform")
                        .foregroundStyle(.secondary)
                } else if let verdict = tester.verdict {
                    Label(verdict.text, systemImage: verdict.isProblem ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(verdict.isProblem ? .orange : .green)
                }
            } header: {
                Text("Гучність у Holos")
            } footer: {
                Footnote(gainFootnote)
            }
        }
        .formStyle(.grouped)
        .frame(width: paneWidth, height: 340)
        .onAppear(perform: refresh)
        .onDisappear { tester.stop() }
        .onChange(of: settings.microphoneUID) { _, _ in
            tester.stop()
            refresh()
        }
    }

    /// Підсилення для мікрофона, який зараз буде використано
    private var gain: Binding<Double> {
        Binding(
            get: { current.map { settings.gain(for: $0.uid) } ?? 0 },
            set: { raw in
                guard let uid = current?.uid else { return }
                let value = raw.rounded()
                guard value != settings.gain(for: uid) else { return }
                settings.microphoneGains[uid] = value == 0 ? nil : value
                tester.setGain(decibels: value)
            }
        )
    }

    private var gainFootnote: String {
        guard let device = current else { return "Мікрофона немає." }
        var text = "Лише для Holos і «\(device.name)»; системна гучність"
        if let volume = AudioDevices.inputVolume(of: device) {
            text += " (\(Int((volume * 100).rounded())) %)"
        }
        return text + " не змінюється."
    }

    private func toggleTest() {
        if tester.isRunning {
            tester.stop()
        } else {
            tester.start(deviceUID: settings.microphoneUID, gains: settings.microphoneGains)
        }
    }

    /// Однакова ширина праворуч від повзунка й індикатора, щоб вони були одної довжини
    private static let trailingWidth: CGFloat = 96

    static func format(decibels: Double) -> String {
        let value = Int(decibels.rounded())
        return value > 0 ? "+\(value) дБ" : value < 0 ? "−\(-value) дБ" : "0 дБ"
    }

    private func refresh() {
        microphones = AudioDevices.inputs()
        automatic = AudioDevices.resolve(preferredUID: "")
        current = AudioDevices.resolve(preferredUID: settings.microphoneUID)
    }
}

// MARK: - Розпізнавання

struct RecognitionPane: View {
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var status = AppStatus.shared
    @State private var models: [InstalledModel] = []
    @State private var journalCount = 0
    @State private var choosingPack = false

    /// Пункт списку моделей, який відкриває вибір пакета TinyASR
    private static let choosePackTag = "tinyasr:choose"
    /// Хмара, з якою синхронізується тека журналу; nil — лише цей Mac
    @State private var journalCloud: String?

    var body: some View {
        Form {
            Section {
                LabeledContent("Модель") {
                    HStack {
                        Picker("Модель", selection: modelSelection) {
                            Section("Whisper") {
                                ForEach(models.filter { $0.engine == .whisper }) { Text($0.title).tag($0.path) }
                            }
                            Section("Parakeet — експериментально") {
                                ForEach(models.filter { $0.engine == .parakeet }) { Text($0.title).tag($0.path) }
                            }
                            if TinyASREngine.isAvailable {
                                Section("TinyASR — експериментально") {
                                    ForEach(models.filter { $0.engine == .tinyasr }) { Text($0.title).tag($0.path) }
                                    Text(models.contains { $0.engine == .tinyasr } ? "TinyASR: інший пакет…" : "TinyASR: вибрати пакет…")
                                        .tag(Self.choosePackTag)
                                }
                            }
                            // Модель з іншого місця, вибрана через «Інша…»
                            if !models.contains(where: { $0.path == settings.activeModelPath }) {
                                Text(InstalledModel.title(for: (settings.activeModelPath as NSString).lastPathComponent)).tag(settings.activeModelPath)
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                        Button("Інша…", action: chooseModel)
                            .help("Файл ggml-*.bin (whisper) або тека моделі Parakeet з іншого місця")
                    }
                }
                LabeledContent("Стан") { modelStatus }
                if settings.tinyASRLacksLanguage {
                    LabeledContent {
                        Button("Вибрати пакет…") { choosingPack = true }
                    } label: {
                        Label("У пакеті немає мови «\(DictationLanguage.name(for: settings.language))»", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
            } footer: {
                Footnote(engineNote)
            }

            if settings.engine != .parakeet {
                Section {
                    TextArea(text: $settings.prompt, placeholder: "Імена й терміни, які треба писати саме так", height: 54)
                } header: {
                    Text("Підказка")
                } footer: {
                    Footnote(settings.engine == .tinyasr
                             ? "Рідкісні слова звідси модель упізнає охочіше."
                             : "Слова в потрібному написанні, з великої літери й крапкою в кінці — модель копіює і стиль.")
                }
            }

            Section {
                DescribedToggle(title: "Прогрівати модель після запуску",
                                description: "Перше диктування після оновлення чи перезавантаження Mac не чекає на підготовку моделі.",
                                isOn: $settings.warmUpModel)
                if settings.engine == .whisper {
                    DescribedToggle(title: "Без повторних спроб",
                                    description: "Відповідь завжди швидка, але на поганому звуці текст може бути гіршим.",
                                    isOn: $settings.noFallback)
                }
            } header: {
                Text("Швидкість")
            }

            if settings.engine.supportsLivePreview {
                Section {
                    DescribedToggle(title: "Текст під час диктування",
                                    description: "Над пігулкою видно слова, які модель уже почула. Вставляється все одно текст, розпізнаний з усього запису, тож точність та сама.",
                                    isOn: $settings.livePreview)
                } header: {
                    Text("Експериментально")
                }
            }

            Section {
                DescribedToggle(title: "Зберігати диктування на цьому Mac",
                                description: "Holos записує на диск аудіо й текст кожного диктування — до і після замін, щоб знайти, які слова розпізнаються не так.",
                                isOn: $settings.keepJournal)
                if settings.keepJournal {
                    LabeledContent("Тека") {
                        HStack {
                            Text((settings.journalPath as NSString).abbreviatingWithTildeInPath)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .foregroundStyle(.secondary)
                                .help(settings.journalPath)
                            Button("Змінити…", action: chooseJournalFolder)
                        }
                    }
                    LabeledContent("Записів: \(journalCount)") {
                        Button("Показати в Finder", action: showJournal)
                    }
                }
            } footer: {
                if showsCloudWarning, let journalCloud {
                    Footnote("Тека синхронізується з \(journalCloud): аудіо й тексти диктувань потраплять у хмару. Щоб вони лишалися лише на цьому Mac, виберіть іншу теку.", warning: true)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: paneWidth, height: height)
        .onAppear {
            models = InstalledModel.scan()
            refreshJournal()
        }
        .onChange(of: settings.activeModelPath) { _, _ in models = InstalledModel.scan() }
        .sheet(isPresented: $choosingPack) { TinyASRPackSheet { choosingPack = false } }
        .onChange(of: settings.journalPath) { _, _ in refreshJournal() }
    }

    private func refreshJournal() {
        journalCount = Journal.count(in: settings.journalDirectory)
        journalCloud = Journal.cloudService(for: settings.journalDirectory)
    }

    private var showsCloudWarning: Bool { settings.keepJournal && journalCloud != nil }

    private func chooseJournalFolder() {
        let panel = NSOpenPanel()
        panel.title = "Тека для журналу диктувань"
        panel.prompt = "Вибрати"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = settings.journalDirectory.deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        settings.journalPath = url.path
    }

    private func showJournal() {
        try? FileManager.default.createDirectory(at: settings.journalDirectory, withIntermediateDirectories: true,
                                                 attributes: Journal.ownerOnlyDirectory)
        NSWorkspace.shared.open(settings.journalDirectory)
    }

    private var engineNote: String {
        switch settings.engine {
        case .whisper: return "Ще моделі: scripts/download-model.sh turbo чи parakeet-ultra."
        case .parakeet: return "Parakeet — експериментальний: у ~10 разів швидший, мову визначає сам, підказок не використовує."
        case .tinyasr: return "TinyASR — експериментальний: малі мовні пакети, часто пропускає вставні слова («ну», «типу»). Мову краще вибрати, а не лишати автовизначення."
        }
    }

    /// Виміряно на зібраному вікні: менше — низ форми обрізано, більше — порожнеча внизу
    private var height: CGFloat {
        let base: CGFloat
        switch settings.engine {
        case .whisper: base = 560
        case .parakeet: base = 353
        case .tinyasr: base = 520 + (settings.tinyASRLacksLanguage ? 40 : 0)
        }
        // Розділ «Експериментально» з текстом під час диктування
        let preview: CGFloat = settings.engine.supportsLivePreview ? 120 : 0
        return base + preview + (settings.keepJournal ? 80 : 0) + (showsCloudWarning ? 50 : 0)
    }

    /// Вибір моделі сам перемикає рушій: окремого перемикача рушія немає
    private var modelSelection: Binding<String> {
        Binding(
            get: { settings.activeModelPath },
            set: { path in
                if path == Self.choosePackTag {
                    choosingPack = true
                    return
                }
                guard let model = models.first(where: { $0.path == path }) else { return }
                settings.use(model.path, engine: model.engine)
            }
        )
    }

    @ViewBuilder
    private var modelStatus: some View {
        switch status.model {
        case .loading:
            HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Завантажується…") }
        case .ready(let seconds):
            Label(String(format: "Готова (завантажено за %.1f с)", seconds), systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .failed(let message):
            Label(message, systemImage: "xmark.octagon.fill")
                .foregroundStyle(.red)
                .lineLimit(3)
        }
    }

    private func chooseModel() {
        let panel = NSOpenPanel()
        panel.title = "Виберіть файл ggml-*.bin (whisper) або теку моделі Parakeet"
        panel.directoryURL = Settings.modelsDirectory
        panel.allowsMultipleSelection = false
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowedContentTypes = [UTType(filenameExtension: "bin") ?? .data, .folder]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if ParakeetEngine.isModelDirectory(url.path) {
            settings.use(url.path, engine: .parakeet)
        } else if url.pathExtension == "bin" {
            settings.use(url.path, engine: .whisper)
        }
        models = InstalledModel.scan()
    }
}

// MARK: - Пакети TinyASR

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
            } else if settings.engine == .tinyasr && settings.tinyASRModelPath == pack.path && pack.isInstalled {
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
        settings.use(pack.path, engine: .tinyasr)
        close()
    }
}

// MARK: - Заміни

/// Таблиця замін, як «Заміна тексту» в налаштуваннях клавіатури macOS
struct ReplacementsPane: View {
    @ObservedObject private var settings = Settings.shared
    @State private var selection = Set<ReplacementRule.ID>()
    @State private var sample = ""
    /// Сортування за колонкою (клік по заголовку). Заміни діють зверху вниз, тож воно змінює й порядок застосування.
    @State private var sortOrder: [KeyPathComparator<ReplacementRule>] = []

    // Без Form: у згрупованій формі вкладений List чи Table не прокручується — SwiftUI вимикає йому
    // прокрутку, і колесо миші гортає саму форму. Тож таблиця — єдине, що тут прокручується.
    var body: some View {
        ScrollViewReader { proxy in
            VStack(alignment: .leading, spacing: 8) {
                Table(settings.replacementRules, selection: $selection, sortOrder: $sortOrder) {
                    TableColumn("Модель пише", value: \.from) { rule in
                        TextField("", text: binding(rule.id, \.from), prompt: Text("пі ейч пі шторм"))
                    }
                    TableColumn("Замінити на", value: \.to) { rule in
                        TextField("", text: binding(rule.id, \.to), prompt: Text("прибрати"))
                    }
                }
                .tableStyle(.bordered(alternatesRowBackgrounds: true))
                .onChange(of: sortOrder) { _, order in
                    settings.replacementRules.sort(using: order)
                }
                .frame(height: 240)
                .overlay {
                    if settings.replacementRules.isEmpty {
                        Text("Замін поки немає — натисніть +")
                            .foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: 12) {
                    Button { add(scrollingWith: proxy) } label: { Image(systemName: "plus") }
                        .help("Додати заміну")
                    Button(action: removeSelected) { Image(systemName: "minus") }
                        .help("Видалити вибрані")
                        .disabled(selection.isEmpty)
                    Spacer()
                }
                .buttonStyle(.borderless)
                if hasDuplicates {
                    HStack {
                        Footnote("Є повтори в колонці «Модель пише»: діє лише перша заміна з такою фразою.", warning: true)
                        Button("Прибрати повтори", action: removeDuplicates)
                    }
                }
                Footnote("Holos замінює ці фрази в уже розпізнаному тексті. Регістр не важить, лише цілі слова; «*» — будь-яке закінчення («страйп*» — і «страйпі», і «страйпом»); порожнє «Замінити на» прибирає фразу.")
                Footnote("Заміни діють згори вниз, і сортування за колонкою змінює цей порядок. Довші фрази ставте вище: «клод*-код» перед «клод*».")

                Divider().padding(.vertical, 6)

                // Рядок «Вставиться» є завжди, щоб вікно не стрибало з першою літерою
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 8) {
                    GridRow {
                        Text("Перевірити")
                        TextField("", text: $sample, prompt: Text("відкрий пі ейч пі шторм"))
                    }
                    GridRow {
                        Text("Вставиться")
                        // Не більше трьох рядків: інакше вікно росте з кожним рядком довгого тексту
                        Text(sample.isEmpty ? "—" : preview)
                            .lineLimit(3)
                            .truncationMode(.middle)
                            .help(preview)
                            .textSelection(.enabled)
                            .foregroundStyle(sample.isEmpty ? .secondary : .primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding(20)
            .frame(width: paneWidth)
        }
    }

    private var preview: String {
        let result = settings.replacements.apply(to: sample)
        return result.isEmpty ? "(нічого — усе прибрано)" : result
    }

    /// Нова заміна — внизу, і таблиця прокручується до неї. Одразу scrollTo не діє:
    /// рядка в таблиці ще немає, тож чекаємо, поки вона оновиться.
    private func add(scrollingWith proxy: ScrollViewProxy) {
        let rule = ReplacementRule(from: "", to: "")
        settings.replacementRules.append(rule)
        selection = [rule.id]
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            withAnimation { proxy.scrollTo(rule.id, anchor: .bottom) }
        }
    }

    private static func normalized(_ rule: ReplacementRule) -> String {
        rule.from.trimmingCharacters(in: .whitespaces).lowercased()
    }

    private var hasDuplicates: Bool {
        var seen = Set<String>()
        return settings.replacementRules.contains { rule in
            let key = Self.normalized(rule)
            return !key.isEmpty && !seen.insert(key).inserted
        }
    }

    /// Лишає першу заміну з кожної фрази
    private func removeDuplicates() {
        var seen = Set<String>()
        settings.replacementRules.removeAll { rule in
            let key = Self.normalized(rule)
            return !key.isEmpty && !seen.insert(key).inserted
        }
        selection = []
    }

    private func removeSelected() {
        settings.replacementRules.removeAll { selection.contains($0.id) }
        selection = []
    }

    /// Прив'язка до поля правила за id: Table віддає рядки за значенням
    private func binding(_ id: ReplacementRule.ID, _ field: WritableKeyPath<ReplacementRule, String>) -> Binding<String> {
        Binding(
            get: { settings.replacementRules.first { $0.id == id }?[keyPath: field] ?? "" },
            set: { value in
                guard let index = settings.replacementRules.firstIndex(where: { $0.id == id }) else { return }
                settings.replacementRules[index][keyPath: field] = value
            }
        )
    }
}
