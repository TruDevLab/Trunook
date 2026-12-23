import SwiftUI

/// Темы навигации одинаковы в настройках и в справочнике знакомства.
enum NavigationGroup: String, CaseIterable, Identifiable {
    case app, notifications, daily, ai, tools

    var id: String { rawValue }

    var title: String {
        switch self {
        case .app: return t("Приложение")
        case .notifications: return t("Уведомления")
        case .daily: return t("На каждый день")
        case .ai: return t("ИИ и автоматизация")
        case .tools: return t("Инструменты")
        }
    }

    var icon: String {
        switch self {
        case .app: return "gearshape"
        case .notifications: return "bell"
        case .daily: return "calendar"
        case .ai: return "sparkles"
        case .tools: return "wrench.and.screwdriver"
        }
    }

    var tabs: [SettingsSelection.Tab] {
        SettingsSelection.Tab.allCases.filter { $0.group == self }
    }
}

extension SettingsSelection {
    enum Tab: String, CaseIterable, Identifiable {
        case general, notch, home, hotkeys, permissions, info
        case notifications, systemEvents, privacy, meetingNotices, externalNotices
        case calendar, music, weather, notes, record, feeds, sites
        case model, assistantActions, agents, commands, voice
        case windows, clipboard, shelf, timer, breaks, caffeine, monitor, teleprompter

        var id: String { rawValue }

        var group: NavigationGroup {
            switch self {
            case .general, .notch, .home, .hotkeys, .permissions, .info: return .app
            case .notifications, .systemEvents, .privacy, .meetingNotices, .externalNotices: return .notifications
            case .calendar, .music, .weather, .notes, .record, .feeds, .sites: return .daily
            case .model, .assistantActions, .agents, .commands, .voice: return .ai
            case .windows, .clipboard, .shelf, .timer, .breaks, .caffeine, .monitor, .teleprompter: return .tools
            }
        }

        var title: String {
            switch self {
            case .general: return t("Основные")
            case .notch: return t("Вырез")
            case .home: return t("Главный экран")
            case .hotkeys: return t("Сочетания клавиш")
            case .permissions: return t("Доступы")
            case .info: return t("О приложении")
            case .notifications: return t("Плашки событий")
            case .systemEvents: return t("Системные события")
            case .privacy: return t("Активность устройств")
            case .meetingNotices: return t("Встречи и звонки")
            case .externalNotices: return t("Уведомления программ")
            case .calendar: return t("Календарь и задачи")
            case .music: return t("Музыка")
            case .weather: return t("Погода")
            case .notes: return t("Заметки")
            case .record: return t("Аудиозаметки")
            case .feeds: return t("Сводка новостей")
            case .sites: return t("Слежка за сайтами")
            case .model: return t("Модели ИИ")
            case .assistantActions: return t("Помощник и поручения")
            case .agents: return t("ИИ-агенты")
            case .commands: return t("Команды")
            case .voice: return t("Голос")
            case .windows: return t("Управление окнами")
            case .clipboard: return t("Буфер обмена")
            case .shelf: return t("Полка для файлов")
            case .timer: return t("Таймер и отсчёт")
            case .breaks: return t("Перерывы и вода")
            case .caffeine: return t("Чашка кофе")
            case .monitor: return t("Нагрузка на систему")
            case .teleprompter: return t("Телесуфлер")
            }
        }

        var icon: String {
            switch self {
            case .general: return "gearshape.fill"
            case .notch: return "macbook.gen2"
            case .home: return "square.grid.3x2.fill"
            case .hotkeys: return "keyboard.fill"
            case .permissions: return "lock.shield.fill"
            case .info: return "info"
            case .notifications: return "bell.badge.fill"
            case .systemEvents: return "switch.2"
            case .privacy: return "video.fill"
            case .meetingNotices: return "phone.fill"
            case .externalNotices: return "bubble.left.and.bubble.right.fill"
            case .calendar: return "calendar"
            case .music: return "music.note"
            case .weather: return "cloud.sun.fill"
            case .notes: return "list.bullet.rectangle"
            case .record: return "waveform.circle.fill"
            case .feeds: return "newspaper.fill"
            case .sites: return "binoculars.fill"
            case .model: return "cpu"
            case .assistantActions: return "wand.and.stars"
            case .agents: return "sparkles"
            case .commands: return "square.grid.2x2.fill"
            case .voice: return "waveform"
            case .windows: return "macwindow.on.rectangle"
            case .clipboard: return "doc.on.clipboard.fill"
            case .shelf: return "tray.full.fill"
            case .timer: return "timer"
            case .breaks: return "figure.cooldown"
            case .caffeine: return "cup.and.saucer.fill"
            case .monitor: return "gauge.with.dots.needle.67percent"
            case .teleprompter: return "text.alignleft"
            }
        }

        var tint: Color {
            switch self {
            case .general, .hotkeys, .info: return Palette.neutral
            case .permissions, .privacy: return Palette.negative
            case .notch, .clipboard: return Palette.clipboard
            case .home: return Palette.welcome
            case .notifications, .systemEvents: return Palette.warning
            case .meetingNotices, .calendar: return Palette.calendar
            case .externalNotices, .assistantActions, .agents, .model: return Palette.assistant
            case .music, .voice, .record: return Palette.voice
            case .weather: return Palette.weather
            case .notes: return Palette.notes
            case .feeds, .sites: return Palette.feeds
            case .commands: return Palette.commands
            case .windows, .shelf: return Palette.shelf
            case .timer: return Palette.timer
            case .breaks: return Palette.blue
            case .caffeine: return Palette.caffeine
            case .monitor, .teleprompter: return Palette.cyan
            }
        }

        /// Термины с карточек и названия внешних продуктов, которых нет в заголовке.
        private var extraSearchTerms: String {
            switch self {
            case .systemEvents: return t("наушники микрофон звук Bluetooth VPN диск Finder заряд")
            case .privacy: return t("камера микрофон запись экрана индикатор точка захват")
            case .agents: return "Codex Claude Cursor OpenCode Ollama Kimi DeskPet" + " " + t("хуки работа агента завершение автоматический кофе")
            case .model: return "Ollama OpenAI Claude Gemini DeepSeek API" + " " + t("ключ провайдер модель каталог")
            case .shelf: return t("конвертация конвертировать файлы архив ZIP фото видео формат")
            case .timer: return t("секундомер помодоро обратный отсчёт событие дата")
            case .permissions: return t("универсальный доступ автоматизация разрешения")
            case .notifications: return t("уведомления свайп закрыть плашку заряд батарея длительность")
            case .caffeine: return t("кофе бодрость сон экран крышка ИИ")
            case .info: return t("знакомство справка описание жесты")
            default: return ""
            }
        }

        func matches(_ query: String, topics: [HelpTopic]) -> Bool {
            let words = query.split(whereSeparator: \.isWhitespace)
            guard !words.isEmpty else { return true }
            let matchingTopics = topics.filter { $0.tab == self }
            let searchable = ([title, group.title, rawValue, extraSearchTerms] + matchingTopics.flatMap { [$0.title, $0.keywords] })
                .joined(separator: " ")
            return words.allSatisfy { searchable.localizedStandardContains(String($0)) }
        }

        /// Старые имена отладочных входов в объединённые разделы.
        static func named(_ name: String) -> Tab? {
            switch name {
            case "inNotch": return .music
            case "tools": return .windows
            default: return Tab(rawValue: name)
            }
        }
    }

    func matchingTabs(in group: NavigationGroup) -> [Tab] {
        guard !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return group.tabs }
        let topics = HelpBook.topics
        return group.tabs.filter { $0.matches(search, topics: topics) }
    }

    func select(_ tab: Tab) {
        search = ""
        expandedGroups = [tab.group]
        self.tab = tab
    }
}
