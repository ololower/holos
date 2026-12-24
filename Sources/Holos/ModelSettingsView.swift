import AppKit
import SwiftUI

/// Вміст вікна «Параметри моделі». Нічого не знає про конкретні рушії: малює те, що рушій оголосив
/// у `options` і `catalog`
struct ModelSettingsView: View {
    let engine: SpeechEngine.Type
    @ObservedObject private var settings = Settings.shared
    @State private var choosing = false

    var body: some View {
        Form {
            Section {
                if let catalog = engine.catalog {
                    LabeledContent(catalog.title) {
                        Button("Вибрати…") { choosing = true }
                    }
                }
            } header: {
                Text(engine.title(forModel: settings.modelPath(for: engine)))
            } footer: {
                Footnote(engine.summary)
            }

            // Кожне поле — окремим розділом із підписом, перемикачі — разом
            ForEach(engine.options) { option in
                if case .text(let placeholder) = option.control {
                    Section {
                        TextArea(text: text(option), placeholder: placeholder, height: 54)
                    } header: {
                        Text(option.title)
                    } footer: {
                        Footnote(option.note)
                    }
                }
            }
            Section {
                ForEach(engine.options) { option in
                    if case .toggle = option.control {
                        DescribedToggle(title: option.title, description: option.note, isOn: toggle(option))
                    }
                }
            }
        }
        .formStyle(.grouped)
        .settingsBackground()
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
        .sheet(isPresented: $choosing) { engine.catalog?.view { choosing = false } }
    }

    private func toggle(_ option: EngineOption) -> Binding<Bool> {
        Binding(get: { settings.options(for: engine).isOn(option) }, set: { value in
            var options = settings.options(for: engine)
            options.toggles[option.id] = value
            settings.setOptions(options, for: engine)
        })
    }

    private func text(_ option: EngineOption) -> Binding<String> {
        Binding(get: { settings.options(for: engine).text(option) }, set: { value in
            var options = settings.options(for: engine)
            options.texts[option.id] = value
            settings.setOptions(options, for: engine)
        })
    }
}

/// Окреме вікно параметрів вибраної моделі. Вибрали іншу — вікно показує вже її
final class ModelSettingsWindowController: NSWindowController {
    static let shared = ModelSettingsWindowController()

    private struct Root: View {
        @ObservedObject private var settings = Settings.shared

        var body: some View {
            ModelSettingsView(engine: settings.engine).id(settings.engine.id)
                .navigationTitle("Параметри моделі")
        }
    }

    private init() {
        super.init(window: nil)
        let reporting = Root().onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { [weak self] _ in
            DispatchQueue.main.async { self?.window?.fitContent() }
        }
        let controller = NSHostingController(rootView: reporting)
        controller.sizingOptions = .preferredContentSize
        let window = NSWindow(contentViewController: controller)
        window.title = "Параметри моделі"
        window.styleMask = [.titled, .closable]
        // Заголовок того самого кольору, що й вміст
        window.titlebarAppearsTransparent = true
        window.backgroundColor = .textBackgroundColor
        window.isReleasedWhenClosed = false
        self.window = window
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func show() {
        guard let window else { return }
        if !window.isVisible { window.centerOnMouseScreen() }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}
