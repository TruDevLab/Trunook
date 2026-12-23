import TrunookXPC
import AppKit
import SwiftUI

/// Окно настроек.
///
/// Приложение — агент (`LSUIElement`), у него нет ни Dock, ни главного меню,
/// поэтому окно приходится создавать и показывать вручную.
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    /// Где окно стояло при закрытии: закрытое окно отдаёт содержимое
    /// (см. `release`), а новое должно открыться там же, куда его увели.
    private var lastFrame: NSRect?

    private let selection = SettingsSelection()
    private let models = ModelList.shared
    private let shortcuts = ShortcutsService()
    private let browsers = BrowserList()
    private let players = MusicPlayerList()
    /// Поиск города для погоды. Живёт здесь, а не в теле вида: `@State`
    /// в этом SDK недоступен, а набранному и найденному где-то держаться надо.
    private let placeSearch = WeatherPlaceSearch()

    /// Какой раздел показать при следующем открытии — например, из панели
    /// сводок сразу «Сводки».
    func select(_ tab: SettingsSelection.Tab) {
        selection.select(tab)
    }

    /// Доступы в настройках. Свой узел, а не общий со знакомством: окна
    /// открыты порознь, а состояние каждый узел берёт у системы, так что
    /// разойтись им не в чем.
    private var permissionCenter: PermissionCenter?

    private func permissions(calendar: CalendarService, weather: WeatherService) -> PermissionCenter {
        if let permissionCenter { return permissionCenter }
        let center = PermissionCenter(calendar: calendar, weather: weather)
        permissionCenter = center
        return center
    }

    func show(
        settings: Settings,
        launchAtLogin: LaunchAtLogin,
        calendar: CalendarService,
        clipboard: ClipboardService,
        weather: WeatherService,
        notes: NotesService,
        obsidian: ObsidianService,
        linker: NoteLinker,
        updates: UpdateService,
        digest: DigestService,
        siteWatch: SiteWatchService,
        onHotKeysChanged: @escaping () -> Void,
        onLayoutChanged: @escaping () -> Void,
        onOpenWelcome: @escaping () -> Void,
        onOpenReleaseNotes: @escaping () -> Void,
        onPreviewVoice: @escaping () -> Void,
        onPreviewNotch: @escaping (TimeInterval) -> Void,
        onPreviewNotice: @escaping () -> Void
    ) {
        // Всё, что приходит извне, перечитывается при каждом открытии, а не
        // только при первом: пользователь мог поменять автозапуск в Системных
        // настройках, завести календарь, добавить команду в «Команды» или
        // модель в Ollama — и ожидает увидеть их сразу.
        launchAtLogin.refresh()
        calendar.refreshSources()
        if settings.ollamaEnabled { models.refresh() }
        shortcuts.refresh()
        browsers.refresh()
        players.refresh(selected: settings.musicPlayer)

        // Отладочный вход: переключать разделы из сессии нечем, а снимать
        // нужно любой.
        //   defaults write com.trunook.Trunook debugSettingsTab commands
        if DebugLog.isEnabled,
           let name = UserDefaults.standard.string(forKey: "debugSettingsTab"),
           let tab = SettingsSelection.Tab.named(name) {
            selection.select(tab)
        }

        if let window {
            present(window)
            return
        }

        let view = SettingsView(
            settings: settings,
            launchAtLogin: launchAtLogin,
            calendar: calendar,
            selection: selection,
            models: models,
            shortcuts: shortcuts,
            browsers: browsers,
            players: players,
            clipboard: clipboard,
            weather: weather,
            notes: notes,
            obsidian: obsidian,
            linker: linker,
            updates: updates,
            digest: digest,
            siteWatch: siteWatch,
            permissions: permissions(calendar: calendar, weather: weather),
            placeSearch: placeSearch,
            onHotKeysChanged: onHotKeysChanged,
            onLayoutChanged: onLayoutChanged,
            onOpenWelcome: onOpenWelcome,
            onOpenReleaseNotes: onOpenReleaseNotes,
            onPreviewVoice: onPreviewVoice,
            onPreviewNotch: onPreviewNotch,
            onPreviewNotice: onPreviewNotice
        )
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: SettingsView.size),
            // `.resizable` — с тех пор, как окно растёт вместе с текстом.
            // На двухстах процентах оно упирается в кромку экрана, и прижатое
            // к ней содержимое нужно чем-то доставать.
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = t("Настройки Trunook")
        // Тёмное окно целиком, вместе с полосой заголовка: содержимое тёмное
        // всегда, и светлый заголовок над ним выглядел бы приклеенным
        // от другого приложения.
        window.appearance = NSAppearance(named: .darkAqua)
        window.titlebarAppearsTransparent = true
        // Подложка окна — основание того же фона, что рисует содержимое.
        //
        // Полоса заголовка лежит выше содержимого и его фоном не закрыта:
        // красит её сама подложка окна. Когда подложку сделали прозрачной —
        // из опасения, что она закроет плывущие пятна, — полоса стала
        // просвечивать до рабочего стола, и кнопка закрытия пропадала
        // на светлых обоях.
        //
        // Опасение было напрасным: подложка лежит **под** содержимым, а фон
        // рисует само содержимое и рисует непрозрачно. В области содержимого
        // подложки не видно вовсе; видно её ровно там, где она и нужна, —
        // в полосе заголовка.
        //
        // `Palette.windowBase`, а не системный серый: это тот же цвет, на
        // котором стоят пятна, и переход от полосы к содержимому не читается
        // вовсе.
        window.backgroundColor = NSColor(Palette.windowBase)
        window.isOpaque = true
        let hosting = NSHostingView(rootView: view)
        hosting.sizingOptions = []
        window.contentView = hosting
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            let size = SettingsView.size
            window.setContentSize(CGSize(width: min(size.width, visible.width), height: min(size.height, max(320, visible.height - 28))))
        }
        window.isReleasedWhenClosed = false
        window.delegate = self
        self.window = window
        if let lastFrame {
            window.setFrame(lastFrame, display: false)
        } else {
            centerOnActiveScreen(window)
        }
        present(window)
    }

    func windowWillClose(_ notification: Notification) {
        release()
    }

    /// Закрытое окно отдаёт содержимое, а не прячет его.
    ///
    /// Спрятанное окно продолжало жить: фон шёл тридцать кадров в секунду
    /// до перезапуска приложения — восемнадцать процентов процессора в покое
    /// после первого же открытия настроек. Следующий показ строит окно
    /// заново: раздел, поиск города и доступы живут в контроллере, а не в виде.
    ///
    /// Следующим оборотом цикла, а не прямо здесь: окно ещё закрывается,
    /// и отпускать его посреди собственного закрытия нельзя.
    private func release() {
        guard let window else { return }
        lastFrame = window.frame
        self.window = nil
        DispatchQueue.main.async {
            window.delegate = nil
            window.contentView = nil
        }
    }

    func snapshot() {
        WindowSnapshot.write(window, named: "settings", withTitlebar: true)
    }

    /// Закрыть окно. Для отладочного события: `performClose` из фона
    /// молча не срабатывает, а `close` проходит тот же `windowWillClose`.
    func close() {
        guard let window else { return }
        DebugLog.write("окно «\(window.title)» закрыто событием")
        window.close()
    }

    /// `NSWindow.center()` ориентируется на экран, где окно уже находится,
    /// а новое окно создаётся в начале координат — на конфигурации с внешними
    /// мониторами оно из-за этого открывается не там, куда смотрит пользователь.
    private func centerOnActiveScreen(_ window: NSWindow) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) }
            ?? NSScreen.main
        guard let visible = screen?.visibleFrame else {
            window.center()
            return
        }
        let size = window.frame.size
        window.setFrameOrigin(
            CGPoint(
                x: visible.midX - size.width / 2,
                y: visible.midY - size.height / 2
            )
        )
    }

    private func present(_ window: NSWindow) {
        // Агент не выходит на передний план сам — просим об этом явно,
        // иначе окно откроется под чужими окнами и без фокуса.
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}
