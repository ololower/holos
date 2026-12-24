import AppKit
import ServiceManagement
import SwiftUI

// Розділи вікна налаштувань (див. SettingsWindowController). Кожна — звичайна згрупована форма,
// як у Системних параметрах: пояснення — у підписах під розділами й під перемикачами.
// Показуємо лише те, що стосується вибраного: дозволи — коли їх бракує.
// Усе, що належить моделі, — не тут, а в ModelSettingsView.

/// Перемикач із поясненням під назвою — як у Системних параметрах
struct DescribedToggle: View {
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
struct Footnote: View {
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
struct TextArea: View {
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

/// Вибрана модель не знає мови диктування. Якщо в рушія є каталог, іншу модель можна взяти просто звідси
private struct LanguageMismatchRow: View {
    @ObservedObject private var settings = Settings.shared
    @State private var choosing = false

    var body: some View {
        LabeledContent {
            if settings.engine.catalog != nil {
                Button("Завантажити…") { choosing = true }
            }
        } label: {
            Label("\(settings.engine.name): мови «\(DictationLanguage.name(for: settings.language))» у моделі немає",
                  systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        }
        .sheet(isPresented: $choosing) { settings.engine.catalog?.view { choosing = false } }
    }
}

// MARK: - Загальні

struct GeneralPane: View {
    @ObservedObject private var plugins = PluginManager.shared
    @ObservedObject private var updater = Updater.shared
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var status = AppStatus.shared
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var globeKeyBusy = TriggerKey.globeKeyBusy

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
                if settings.triggerKey == .fn && globeKeyBusy {
                    LabeledContent {
                        Button("Відкрити…") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
                        }
                    } label: {
                        Label {
                            Text("Клавіша 🌐 зайнята системою")
                            Text("У параметрах клавіатури виберіть для неї «Нічого не робити».")
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        }
                    }
                }
                DescribedToggle(title: "Запис без утримання",
                                description: "Двічі натисніть клавішу й говоріть; ще раз — вставити, Esc — скасувати.",
                                isOn: $settings.handsFree)
                Toggle("Звук на початку й у кінці запису", isOn: $settings.playSounds)
                    .toggleStyle(.switch)
            } header: {
                Text("Диктування")
            }

            Section {
                OverlayStylePicker(showsText: $settings.livePreview, textAvailable: showsLiveText)
            } header: {
                Text("Вигляд під час диктування")
            } footer: {
                if !showsLiveText {
                    Footnote("\(settings.engine.name) не встигає розпізнавати під час запису. Текст видно з іншими моделями.")
                }
            }

            Section {
                LabeledContent("Під час диктування") {
                    Text(settings.triggerKey == .rightOption
                         ? "тримайте лівий ⌥, поки відпускаєте правий ⌥"
                         : "тримайте ⌥, поки відпускаєте \(settings.triggerKey.shortTitle)")
                        .foregroundStyle(.secondary)
                }
                ShortcutRow(title: "Останній текст", shortcut: $settings.editShortcut, standard: .editLast,
                            taken: status.editShortcutTaken)
            } header: {
                Text("Поправити текст перед вставкою")
            } footer: {
                Footnote("Текст можна поправити просто в капсулі внизу екрана. " + (["↵ — вставити"]
                    + plugins.actions.compactMap { action in action.shortcut.map { "\($0.title) — \(action.help)" } }
                    + ["⌘K — інші дії", "⌥↵ — новий рядок", "esc — скасувати"]).joined(separator: ", ") + ".")
            }

            if Updater.isAvailable {
                Section {
                    Toggle("Перевіряти щодня", isOn: $updater.checksAutomatically)
                        .toggleStyle(.switch)
                    LabeledContent(updater.newVersion.map { "Є нова версія \($0)" } ?? "Нова версія") {
                        Button(updater.newVersion == nil ? "Перевірити зараз" : "Оновити…") { updater.check() }
                    }
                } header: {
                    Text("Оновлення")
                } footer: {
                    Footnote("Holos завантажує лише список версій з GitHub. Диктувань і налаштувань він не надсилає.")
                }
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
        // Повернулися із Системних параметрів — попередження зникає одразу
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            globeKeyBusy = TriggerKey.globeKeyBusy
        }
    }

    private var showsLiveText: Bool { settings.engine is LivePreviewEngine.Type }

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
                // Вибраного немає під рукою — видно, що записуватиме замість нього
                if let current, !settings.microphoneUID.isEmpty, current.uid != settings.microphoneUID {
                    LabeledContent("Зараз працює", value: current.name)
                }
            } footer: {
                Footnote("Якщо вибраний мікрофон від’єднано, Holos сам бере інший: спершу дротовий, Bluetooth — в останню чергу.")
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
        .onAppear(perform: refresh)
        .onDisappear { tester.stop() }
        .onReceive(AudioDevices.changes) { refresh() }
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

    /// Каталог моделей рушія, відкритий поверх розділу
    @State private var catalog: SpeechEngine.Type?

    /// Останній пункт списку моделей: вибрати файл деінде
    private static let otherTag = "other"
    /// Пункт рушія, у якого ще немає жодної моделі, зате є каталог
    private static func catalogTag(_ engine: SpeechEngine.Type) -> String { "catalog:\(engine.id)" }

    /// Хмара, з якою синхронізується тека журналу; nil — лише цей Mac
    @State private var journalCloud: String?

    var body: some View {
        Form {
            Section {
                LabeledContent("Модель") { modelPicker }
                LabeledContent {
                    if case .failed = status.model, settings.engine.catalog != nil {
                        Button("Завантажити…") { catalog = settings.engine }
                    } else {
                        Button("Параметри…") { ModelSettingsWindowController.shared.show() }
                    }
                } label: {
                    modelStatus
                }
                Picker("Мова", selection: $settings.language) {
                    Text("Автовизначення").tag(DictationLanguage.auto)
                    Divider()
                    ForEach(languages.top) { Text($0.name).tag($0.code) }
                    Divider()
                    ForEach(languages.others) { Text($0.name).tag($0.code) }
                    if !languages.downloadable.isEmpty {
                        Section("Потрібна інша модель") {
                            ForEach(languages.downloadable) { Text($0.name).tag($0.code) }
                        }
                    }
                }
                if settings.modelLacksLanguage { LanguageMismatchRow() }
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Footnote(settings.engine.summary)
                    if settings.language == DictationLanguage.auto {
                        Footnote("На коротких фразах автовизначення може сплутати українську з російською — краще вибрати мову явно.", warning: true)
                    }
                }
            }

            Section {
                DescribedToggle(title: "Зберігати диктування",
                                description: "Аудіо й текст лишаються на цьому Mac. За ними видно, які слова розпізнаються не так.",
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
                    LabeledContent("Записів: \(journalCount.formatted(.number.locale(Locale(identifier: "uk_UA"))))") {
                        Button("Показати в Finder", action: showJournal)
                    }
                }
            } header: {
                Text("Журнал")
            } footer: {
                if showsCloudWarning, let journalCloud {
                    Footnote("Тека синхронізується з \(journalCloud): аудіо й тексти диктувань потраплять у хмару. Щоб вони лишалися лише на цьому Mac, виберіть іншу теку.", warning: true)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            models = InstalledModel.scan()
            refreshJournal()
        }
        .onChange(of: settings.activeModelPath) { _, _ in models = InstalledModel.scan() }
        .sheet(isPresented: Binding(get: { catalog != nil }, set: { if !$0 { catalog = nil } })) {
            catalog?.catalog?.view { catalog = nil }
        }
        .onChange(of: settings.journalPath) { _, _ in refreshJournal() }
    }

    private var languages: LanguageChoices { settings.languageChoices }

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

    private var modelPicker: some View {
        Picker("Модель", selection: modelSelection) {
            // Перебираємо id, а не самі типи: на key path до метатипу компілятор падає
            ForEach(SpeechEngines.available.map { $0.id }, id: \.self) { id in
                if let engine = SpeechEngines.named(id) { modelSection(engine) }
            }
            // Модель з іншого місця, вибрана через «Інша…»
            if !models.contains(where: { $0.path == settings.activeModelPath }) {
                Text(settings.engine.title(forModel: settings.activeModelPath)).tag(settings.activeModelPath)
            }
            Divider()
            Text("Інша…").tag(Self.otherTag)
        }
        .labelsHidden()
        .fixedSize()
    }

    @ViewBuilder
    private func modelSection(_ engine: SpeechEngine.Type) -> some View {
        let installed = models.filter { $0.engine == engine }
        if !installed.isEmpty || engine.catalog != nil {
            Section(engine.name) {
                ForEach(installed) { Text($0.title).tag($0.path) }
                if installed.isEmpty { Text("\(engine.name): завантажити…").tag(Self.catalogTag(engine)) }
            }
        }
    }

    /// Вибір моделі сам перемикає рушій: окремого перемикача рушія немає
    private var modelSelection: Binding<String> {
        Binding(
            get: { settings.activeModelPath },
            set: { path in
                if path == Self.otherTag {
                    // Спершу дати меню закритися
                    DispatchQueue.main.async(execute: chooseModel)
                    return
                }
                if let engine = SpeechEngines.available.first(where: { Self.catalogTag($0) == path }) {
                    catalog = engine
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
        case .ready:
            Label { Text("Готова") } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
        case .failed(let message):
            Label(message, systemImage: "xmark.octagon.fill")
                .foregroundStyle(.red)
                .lineLimit(3)
        }
    }

    private func chooseModel() {
        let panel = NSOpenPanel()
        panel.title = "Виберіть файл або теку моделі"
        panel.directoryURL = Settings.modelsDirectory
        panel.allowsMultipleSelection = false
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let engine = SpeechEngines.available.first(where: { $0.isModel(url.path) }) else {
            let alert = NSAlert()
            alert.messageText = "Це не модель розпізнавання"
            alert.informativeText = "«\(url.lastPathComponent)» не підходить жодному з рушіїв: \(SpeechEngines.available.map { $0.name }.joined(separator: ", "))."
            alert.runModal()
            return
        }
        settings.use(url.path, engine: engine)
        models = InstalledModel.scan()
    }
}
