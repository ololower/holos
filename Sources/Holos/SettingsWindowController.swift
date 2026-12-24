import AppKit
import SwiftUI

/// Вікно налаштувань у стилі Системних параметрів: розділи в бічній панелі, вміст прокручується праворуч.
/// Розмір вікна не залежить від розділу
final class SettingsWindowController: NSWindowController {
    enum Tab: Hashable, Identifiable {
        case general, microphone, recognition, plugins
        /// Розділ увімкненого плагіна, за його id
        case plugin(String)

        static let builtIn: [Tab] = [.general, .microphone, .recognition, .plugins]

        /// Розділи плагінів, які зараз увімкнено
        static func added(by plugins: PluginManager) -> [Tab] {
            plugins.active.filter { $0.settings != nil }.map { .plugin($0.info.id) }
        }

        var id: Self { self }

        private var look: (title: String, symbol: String, color: Color) {
            switch self {
            case .general: ("Загальні", "gearshape.fill", .gray)
            case .microphone: ("Мікрофон", "mic.fill", .red)
            case .recognition: ("Розпізнавання", "waveform", .indigo)
            case .plugins: ("Плагіни", "puzzlepiece.extension.fill", .teal)
            case .plugin(let id):
                PluginManager.shared.infos.first { $0.id == id }.map { ($0.name, $0.symbol, $0.color) } ?? ("", "", .gray)
            }
        }

        var title: String { look.title }
        var symbol: String { look.symbol }
        var color: Color { look.color }
    }

    private let selection = SettingsSelection()

    init() {
        let sidebar = NSSplitViewItem(sidebarWithViewController: Self.host(SettingsSidebar(selection: selection)))
        sidebar.minimumThickness = 215
        sidebar.maximumThickness = 215
        sidebar.canCollapse = false
        let content = NSSplitViewItem(viewController: Self.host(SettingsContent(selection: selection)))
        content.minimumThickness = 500
        content.titlebarSeparatorStyle = .none
        let split = NSSplitViewController()
        split.addSplitViewItem(sidebar)
        split.addSplitViewItem(content)

        let window = NSWindow(contentViewController: split)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        // Порожня панель інструментів: з нею бічна панель сягає верху вікна, а назва розділу стоїть над вмістом
        window.toolbar = NSToolbar(identifier: "settings")
        window.toolbarStyle = .unified
        window.titlebarAppearsTransparent = true
        window.collectionBehavior = .fullScreenNone
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 700, height: 520)
        window.setContentSize(NSSize(width: 740, height: 620))
        super.init(window: window)
        select(.general)
        selection.onChange = { [weak window] in window?.title = $0.title }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Без sizingOptions: інакше довга таблиця замін розтягує вікно на всю свою висоту
    private static func host(_ view: some View) -> NSViewController {
        let controller = NSHostingController(rootView: view)
        controller.sizingOptions = []
        return controller
    }

    func select(_ tab: Tab) {
        selection.tab = tab
        window?.title = tab.title
    }

    /// Показує вікно по центру екрана, на якому зараз курсор
    func show(_ tab: Tab? = nil) {
        guard let window else { return }
        if let tab { select(tab) }
        if !window.isVisible {
            window.centerOnMouseScreen()
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}

private final class SettingsSelection: ObservableObject {
    @Published var tab = SettingsWindowController.Tab.general {
        didSet { onChange?(tab) }
    }
    var onChange: ((SettingsWindowController.Tab) -> Void)?
}

private struct SettingsSidebar: View {
    @ObservedObject var selection: SettingsSelection
    @ObservedObject private var plugins = PluginManager.shared

    var body: some View {
        // Optional: клік повз рядки знімав би вибір, а розділ має бути вибраний завжди
        List(selection: Binding<SettingsWindowController.Tab?>(get: { selection.tab }, set: { if let tab = $0 { selection.tab = tab } })) {
            rows(SettingsWindowController.Tab.builtIn)
            // Під «Плагінами» — те, що додали ввімкнені
            Section { rows(SettingsWindowController.Tab.added(by: plugins)) }
        }
        .listStyle(.sidebar)
        .environment(\.defaultMinListRowHeight, 32)
    }

    private func rows(_ tabs: [SettingsWindowController.Tab]) -> some View {
        ForEach(tabs) { tab in
            Label { Text(tab.title).fontWeight(.regular) } icon: { SidebarIcon(symbol: tab.symbol, color: tab.color) }
                .tag(tab)
        }
    }
}

/// Білий значок на кольоровій плитці, як у Системних параметрах
struct SidebarIcon: View {
    let symbol: String
    let color: Color

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.white)
            .frame(width: 22, height: 22)
            .background(color.gradient, in: .rect(cornerRadius: 6))
    }
}

private struct SettingsContent: View {
    @ObservedObject var selection: SettingsSelection
    @ObservedObject private var plugins = PluginManager.shared

    var body: some View {
        Group {
            switch selection.tab {
            case .general: GeneralPane()
            case .microphone: MicrophonePane()
            case .recognition: RecognitionPane()
            case .plugins: PluginsPane()
            case .plugin(let id): plugins.plugin(id)?.settings
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Одне тло і для вмісту, і для смуги вгорі: у темній темі тло форми трохи іншого відтінку
        .scrollContentBackground(.hidden)
        .background(Color(nsColor: .textBackgroundColor))
        // Заголовок вікна прозорий — закриваємо смугу під назвою розділу, щоб прокручений вміст на неї не налізав
        .overlay(alignment: .top) {
            Color.clear.frame(height: 0).background(Color(nsColor: .textBackgroundColor), ignoresSafeAreaEdges: .top)
        }
    }
}

extension NSWindow {
    /// По центру екрана, на якому зараз курсор. Стандартний center() ставить вікно вище середини
    func centerOnMouseScreen() {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main else { return }
        let area = screen.visibleFrame
        setFrameOrigin(NSPoint(x: (area.midX - frame.width / 2).rounded(), y: (area.midY - frame.height / 2).rounded()))
    }

    func fitContent() { fit(contentViewController) }

    /// Підганяє вікно під вміст; верхній край лишається на місці, як у системних налаштуваннях
    func fit(_ controller: NSViewController?) {
        guard let size = controller?.preferredContentSize, size != .zero else { return }
        let content = frameRect(forContentRect: NSRect(origin: .zero, size: size))
        guard content.size != frame.size else { return }
        var target = frame
        target.origin.y += target.height - content.height
        target.size = content.size
        setFrame(target, display: true, animate: isVisible)
    }
}
