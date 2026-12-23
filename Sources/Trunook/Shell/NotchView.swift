import SwiftUI
import TrunookXPC

final class NotchState: ObservableObject {
    @Published var isHovered = false
    /// Нажатие фиксирует панель раскрытой, пока курсор не ушёл.
    @Published var isPinnedOpen = false
    @Published var swipe: SwipeDirection?
    /// Свайп идёт прямо сейчас: куда ведут пальцы и насколько далеко увели,
    /// от нуля до единицы. Значок перелистывания проявляется по этой доле,
    /// а сам трек переключается только когда она дошла до единицы.
    @Published var pendingSwipe: SwipeDirection?
    @Published var swipeProgress: Double = 0
    /// Свайп идёт над плашкой новой песни, а не над наведённой чёлкой:
    /// остров всё равно расходится полосой со стрелкой.
    @Published var swipeOverPlashka = false
    /// Насколько раскрытую панель тянут вниз двумя пальцами сверх раскрытия,
    /// уже с «резиновым» затуханием. Ноль — не тянут; отпустили — пружина
    /// возвращает к нулю.
    @Published var overPull: CGFloat = 0
    /// Момент наведения — точка отсчёта для бегущей строки в мини-виде.
    @Published var hoverStartedAt = Date()
    /// Что выбрано вкладкой в мини-виде. `nil` — первое по
    /// важности; каждое новое наведение начинает с него.
    @Published var previewSelection: PreviewItem?
    /// Какая панель уже показана — ставится на кадр позже смены состояния.
    /// По нему проявляются каскадом плитки главного экрана и миниатюры
    /// в крыльях: первый кадр новой панели рисуется с ними спрятанными,
    /// следующий — запускает их пружины по очереди (`NotchMotion.Cascade`).
    @Published var revealed: NotchPresentation?
    /// Встреча, до которой показывается обратный отсчёт. Решение о том,
    /// показывать ли его, принимает контроллер — вёрстка только рисует.
    @Published var chipItem: CalendarItem?
    /// Что вызвано поверх выреза клавишей. Одновременно — только одно:
    /// разговор с моделью и история буфера занимают одно и то же место.
    @Published var overlay: Overlay?
    /// Экран главного окна острова. Окна на остальных экранах рисуют полоску
    /// или отсчёт и о смене узнают отсюда.
    @Published var activeDisplay: CGDirectDisplayID?

    enum Overlay: Equatable, CaseIterable {
        case clipboard
        case assistant
        case shelf
        case timer
        case monitor
        case privacy
        case teleprompter
        case caffeine
        case keyboardLock
        /// Сколько воды выпито — ползунок.
        case water
        case notes
        case calendar
        case eventEditor
        case feeds
        /// Раскладки окна, которое донесли до чёлки.
        case windowSnap
        /// Превью письма из плашки Trudaybook — кнопкой «Показать превью».
        case letter
        /// Переключатель окон и вкладок — пока держат ⌘Tab.
        case windowSwitcher

        /// Закрывается ли накладка тем, что курсор ушёл за её границы.
        ///
        /// Полка, панель модели, телесуфлер и список заметок — нет, и по одной
        /// причине: с ними работают руками. С полки тащат файлы наружу,
        /// у модели читают длинный ответ и набирают вопрос, в телесуфлер
        /// набирают речь, в списке заметок печатают в поиск, — курсор при этом
        /// заведомо уходит, и закрытие по уходу отнимало бы панель ровно
        /// в тот момент, ради которого она открыта.
        var closesOnCursorExit: Bool {
            switch self {
            case .clipboard, .timer, .monitor, .caffeine, .privacy: return true
            // Календарь и правка события — руками: по месяцу водят, в поля
            // печатают, время щёлкают стрелками. Курсор при этом заведомо
            // уходит за края.
            // Сводку читают и листают, по новостям уходят в браузер — курсор
            // уходит за края, а панель должна дождаться возвращения.
            // Блокировка — по той же причине: пока клавиатура мертва,
            // панель с отсчётом и кнопкой снятия должна дождаться курсора.
            // Вода — руками: ползунок тянут, и рука выходит за края панели
            // раньше, чем доводит его до края шкалы.
            case .shelf, .assistant, .teleprompter, .notes,
                 .calendar, .eventEditor, .feeds, .keyboardLock, .water: return false
            // Письмо читают: курсор уходит, пока глаза идут по строкам.
            case .letter: return false
            // Раскладки окна закрывает контроллер: плитки — на экране под
            // чёлкой, и курсор уходит к ним за края выреза.
            case .windowSnap: return false
            // Переключатель зовут клавишей, курсор в это время где угодно,
            // а закрывает его отпущенный ⌘.
            case .windowSwitcher: return false
            }
        }

        /// Закрывается ли накладка нажатием мимо неё.
        ///
        /// Все закрываются — кроме телесуфлера. По нему читают вслух, глядя
        /// в камеру и работая в чужом окне: нажатие мимо там не «я закончил»,
        /// а обычная работа. Убрать телесуфлер можно только кнопкой «Закрыть»
        /// или той же клавишей, что его открыла, — набранную речь нельзя
        /// терять от случайного щелчка.
        var closesOnClickOutside: Bool {
            self != .teleprompter
        }
    }

    var isClipboardOpen: Bool { overlay == .clipboard }
    var isAssistantOpen: Bool { overlay == .assistant }
    var isShelfOpen: Bool { overlay == .shelf }
    var isTimerOpen: Bool { overlay == .timer }
    var isMonitorOpen: Bool { overlay == .monitor }
    var isTeleprompterOpen: Bool { overlay == .teleprompter }
    var isNotesOpen: Bool { overlay == .notes }
    var isCaffeineOpen: Bool { overlay == .caffeine }

    /// Файлы ведут над зоной приёма прямо сейчас. Держится отдельно
    /// от `overlay`: полка бывает открыта и без перетаскивания, а подсветка
    /// нужна только пока над ней что-то держат.
    @Published var isShelfDropTarget = false
    /// Раздел полки под перетаскиваемыми файлами.
    @Published var shelfDropZone: ShelfDropZone = .shelf
    /// Тащат одни архивы — раздел сжатия распаковывает.
    @Published var shelfDropUnpacks = false
    @Published var shelfDropCanConvert = false
    @Published var shelfConversion: ShelfConversionPanelState?

    /// С полки тащат файл наружу. Пока это так, накладку закрывать нельзя:
    /// вытащить файл — это и значит увести курсор за её границы.
    @Published var isDraggingOut = false

    /// Чёлку гладят — она мурчит и подрагивает.
    @Published var isPurring = false

    /// Смещение острова при мурчании.
    ///
    /// Считается таймером в контроллере, а не `TimelineView` в самой вёрстке.
    /// Ветвление «мурчит — не мурчит» внутри тела вида меняло его тождество,
    /// и в момент, когда курсор уходил, SwiftUI пересобирал поддерево вместо
    /// того чтобы доиграть схлопывание: остров будто отрывался от кромки.
    /// Смещение, которое всегда на месте и просто равно нулю, тождества
    /// не трогает.
    @Published var tremble: CGSize = .zero
}

struct NotchView: View {
    @ObservedObject var state: NotchState
    @ObservedObject var activities: ActivityCenter
    @ObservedObject var music: MusicClient
    /// Календарь наблюдается, хотя вёрстка к нему и не обращается: встречи
    /// приходят готовыми в снимке состояния, но перерисоваться от их смены
    /// вёрстка обязана сама — снимок берётся лениво и сам о себе не сообщает.
    @ObservedObject var calendar: CalendarService
    @ObservedObject var planner: CalendarPlanner
    @ObservedObject var ring: QuickRing
    @ObservedObject var things: ThingsService
    @ObservedObject var privacy: PrivacyMonitor
    /// Подпись значка под курсором. Общий на всё приложение объект, как
    /// и `HoverTracker`: значок под курсором в вырезе всегда один.
    @ObservedObject private var hint = NotchHintTracker.shared
    /// Настройки доступности наблюдаются здесь, в корне.
    ///
    /// Ступени прозрачности и плотности заливок в `NotchStyle` вычисляются
    /// из «Уменьшить прозрачность», а стили кнопок — из «Уменьшить движение».
    /// Ни то ни другое подписаться само не может: `NotchStyle` — набор чисел,
    /// `ButtonStyle` — не `View`. Подписка в корне перерисовывает всё
    /// поддерево разом, и они читают новые значения.
    @ObservedObject private var motion = MotionPreference.shared
    @ObservedObject private var power = PowerPreference.shared
    @ObservedObject var clipboard: ClipboardService
    @ObservedObject var assistant: AssistantSession
    /// Диктовка: по ней оживает значок микрофона в поле вопроса.
    @ObservedObject var dictation: Dictation
    /// Установленные модели Ollama — для правой части строки команды.
    /// Общий объект с настройками: список один на приложение, и опрашивать
    /// Ollama дважды незачем.
    @ObservedObject private var models = ModelList.shared
    @ObservedObject var weather: WeatherService
    /// Батарея — для плитки главного экрана.
    @ObservedObject var battery: BatteryMonitor
    @ObservedObject var shelf: ShelfStore
    @ObservedObject var timer: TimerService
    @ObservedObject var monitor: MonitorService
    /// Телесуфлер: текст, оформление и автопрокрутка.
    @ObservedObject var teleprompter: TeleprompterStore
    /// Заметки: список, поиск и их число.
    @ObservedObject var notes: NotesService
    /// Набранное в панели модели — вопрос ей или будущая заметка.
    @ObservedObject var draft: NoteDraft
    /// Голосовой заход: фаза, громкость и чем его оборвать.
    @ObservedObject var voice: VoiceSession
    /// Аудиозаметка: полоска записи и кнопка в панели заметки.
    @ObservedObject var recorder: RecorderService
    /// Проигрыватель записей — им живёт кнопка в строке списка заметок.
    @ObservedObject var player: RecordingPlayer
    /// Короткое подтверждение внутри панели: обычные плашки из-под накладки
    /// не видны вовсе.
    @ObservedObject var flash: PanelFlash
    /// Держим ли экран от гашения. Наблюдается: подложка под чашкой —
    /// единственное, чем это состояние показано.
    @ObservedObject var wake: WakeGuard
    /// Блокировка клавиатуры для чистки: подложка под значком и отсчёт.
    @ObservedObject var keyboardLock: KeyboardLock
    /// Журнал воды: им живут ползунок и плитка «Вода».
    @ObservedObject var water: WaterLog
    /// Письмо, открытое превью из плашки.
    @ObservedObject var letter: LetterPreviewModel
    /// Кот, изредка оживляющий свёрнутый вырез.
    let critter: NotchCritter
    /// Погодная сценка при смене погоды.
    let weatherScenes: WeatherScenePlayer
    /// Сводки новостей и слежка за сайтами: панель и метка в чёлке.
    @ObservedObject var digest: DigestService
    @ObservedObject var sites: SiteWatchService
    @ObservedObject var feedsPanel: FeedsPanelState
    /// Настройки наблюдаются, а не передаются снимком: слоты команд правятся
    /// в окне настроек, и без наблюдения вырез показывал бы набор, каким тот
    /// был на момент запуска.
    @ObservedObject var settings: Settings

    let metrics: NotchMetrics
    /// Экран, на котором стоит это окно.
    let displayID: CGDirectDisplayID
    /// Окно не главное: показывает то же, что вырез сам, и не откликается
    /// на руку. Кольцо, свечение голоса, дрожь и подписи кнопок берутся
    /// вёрсткой прямо у служб, мимо снимка, — у неглавного их нет.
    private var isMirror: Bool { state.activeDisplay != displayID }
    /// Что вырез показывает прямо сейчас — готовым, из одних рук.
    ///
    /// Вёрстка не собирает состояние сама и про `NotchInputs` не знает вовсе.
    /// Собирала — и список полей разошёлся со списком контроллера: вёрстка
    /// передавала долю свайпа, контроллер нет, а доля участвует в решении.
    /// Выходило, что во время жеста рисуется одно, а зона нажатий считается
    /// по другому, — ровно тот дефект, ради которого расчёт и сводили в один
    /// тип. Свести в тип оказалось мало: тип не мешает построить его дважды.
    /// Сведено в одно **место вызова** — `NotchController.notchSnapshot`.
    let snapshot: () -> NotchSnapshot
    let onTap: () -> Void
    let onOpenPrivacy: () -> Void
    let onOpenPrivacyOwner: (PrivacyOwner) -> Void
    let onOpenPrivacySettings: (PrivacyKind) -> Void
    let onShowSystemPrivacy: () -> Void
    let onOpenSettings: () -> Void
    let onJoin: (URL) -> Void
    /// Поставить скачанное обновление. Приложение при этом выйдет: дальше
    /// работает подменщик.
    let onInstallUpdate: () -> Void
    /// Открыть описание выпуска — страницу окна знакомства.
    let onOpenReleaseNotes: () -> Void
    /// Запустить команду из списка под полем вопроса.
    let onRunCommand: (QuickCommand) -> Void
    /// Убрать захваченный текст с плашки.
    let onClearCapture: () -> Void
    /// Раскрыть или свернуть плашку захваченного текста.
    let onToggleCapture: () -> Void
    /// Выбор модели для команды: открыть список, выбрать, вернуться.
    let onBeginChoosingModel: (QuickCommand) -> Void
    let onChooseModel: (String?) -> Void
    let onCancelChoosingModel: () -> Void
    /// Клавиатура в поле вопроса. Каждое отвечает, забрало ли оно нажатие:
    /// без списка команд стрелки и Tab принадлежат тексту.
    let onMoveHighlight: (Int) -> Bool
    /// ← и → ведут подсветку по действиям с готовым ответом.
    let onCycleModel: () -> Bool
    let onEscapeHighlight: () -> Bool
    /// Человек согласился с тем, что предложил помощник, — или отказался.
    let onConfirmAction: () -> Void
    let onCancelAction: () -> Void
    let onCopyLink: (URL) -> Void
    let onOpenItem: (CalendarItem) -> Void
    /// Закрыть любую накладку — крестиком в её шапке.
    let onCloseOverlay: () -> Void
    let onOpenClipboard: () -> Void
    let onUseClipboard: (ClipboardEntry) -> Void
    /// Отложить скопированное в заметки — из списка истории или прямо
    /// с плашки о копировании.
    let onSaveClipboardToNotes: (ClipboardEntry) -> Void
    /// Оборвать голосовой заход — кнопкой в мини-виде или в панели.
    let onStopVoice: () -> Void
    /// Позвать голос из меню функций — тем же, чем его зовёт жест.
    let onStartVoice: () -> Void
    /// Надиктовать заметку.
    let onDictateNote: () -> Void
    /// Надиктовать вопрос в поле команды.
    let onDictateQuestion: () -> Void
    /// Остановить запись — нажатием по полоске в вырезе.
    let onStopRecording: () -> Void
    /// Начать или закончить аудиозаметку — кнопкой в панели заметки.
    let onToggleRecording: () -> Void
    /// Пустить или остановить запись заметки.
    let onPlayRecording: (Note) -> Void
    let onDeleteClipboard: (ClipboardEntry) -> Void
    let onClearClipboard: () -> Void
    let onCopyAnswer: () -> Void
    let onPasteAnswer: () -> Void
    /// Отправить набранное модели.
    let onSendDraft: () -> Void
    /// Оборвать ответ модели на полуслове — той же кнопкой, что и отправка.
    let onStopAnswer: () -> Void
    /// Сохранить набранное заметкой — или переписать ту, что открыта на правку.
    let onSaveDraft: () -> Void
    /// Переключить режим панели: разговор или заметка.
    let onSelectMode: (NotePanelMode) -> Void
    /// Начать новую заметку — из списка.
    let onNewNote: (String) -> Void
    /// Сохранить заметкой ответ модели.
    let onSaveAnswer: () -> Void
    /// Переключить поиск по заметкам.
    let onToggleNotesSearch: () -> Void
    /// Выбрали запись из списка «@».
    let onPickMention: (Mention) -> Void
    /// Выбрали группу инструментов из списка по «/».
    let onPickSlash: (SlashTool) -> Void

    /// Подсказка в пустом поле вопроса: чем ещё оно умеет пользоваться.
    ///
    /// Обещаем только то, что сейчас и правда работает: без помощника
    /// «/» не сделает ничего, а без календаря и заметок «@» некого звать.
    ///
    /// Словом «запись» звать это нельзя: записью в приложении зовётся звук
    /// разговора, а «@» достаёт событие календаря или заметку.
    ///
    /// Названо одно, а не всё доступное: подсказка стоит в строке поля,
    /// где справа уже висит имя модели, и «@ — событие или заметка» на него
    /// наезжало — поймано снимком. Подсказка здесь приглашает попробовать,
    /// а полный список человек увидит, как только наберёт «@».
    static func pickerHint(_ settings: Settings) -> String? {
        var parts: [String] = []
        if settings.agentEnabled && !SlashCatalogue.all(for: settings).isEmpty {
            parts.append(t("/ — инструмент"))
        }
        switch (settings.calendarEnabled, settings.notesEnabled) {
        case (true, _): parts.append(t("@ — событие"))
        case (false, true): parts.append(t("@ — заметка"))
        case (false, false): break
        }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
    let onCloseAssistant: () -> Void
    let onOpenNotes: () -> Void
    /// Мини-календарь: месяц и дела выбранного дня.
    let onOpenCalendar: () -> Void
    /// Завести событие на выбранный день — «плюс» в календаре.
    let onComposeEvent: () -> Void
    /// Правка события: шаг дня, шаг начала, растяжение, «весь день».
    let onEditEventTitle: (String) -> Void
    let onEditEventLocation: (String) -> Void
    let onEditEventNotes: (String) -> Void
    /// В какой календарь положить событие.
    let onChooseEventCalendar: (String) -> Void
    let onCycleEventCalendar: () -> Void
    /// Правится одно вхождение повторяющегося события или весь ряд.
    let onChooseEventSeries: (Bool) -> Void
    /// Вернуться в календарь, не закрывая вырез.
    let onBackToCalendar: () -> Void
    let onMoveEventDay: (Int) -> Void
    let onMoveEventStart: (Int) -> Void
    let onStretchEvent: (Int) -> Void
    let onToggleEventAllDay: () -> Void
    let onSaveEvent: () -> Void
    let onDeleteEvent: () -> Void
    let onOpenNote: (Note) -> Void
    /// Закрепление, запись, Obsidian — всё, что делают с одной заметкой.
    let noteActions: NoteActions
    let onDeleteNote: (Note) -> Void
    let isNoteInVault: (Note) -> Bool
    let onOpenNoteInObsidian: (Note) -> Void
    let onExportNotes: () -> Void
    let onRemoveFromShelf: (ShelfItem) -> Void
    let onOpenShelfItem: (ShelfItem) -> Void
    let onRevealShelfItem: (ShelfItem) -> Void
    let onClearShelf: () -> Void
    let onChooseShelfConversion: ([URL]) -> Void
    let onConvertShelf: (ConvertOption) -> Void
    let onDismissShelfConversion: () -> Void
    let onBeginShelfDragOut: () -> Void
    let onEndShelfDragOut: () -> Void
    let onOpenShelf: () -> Void
    let onOpenTimer: () -> Void
    let onOpenMonitor: () -> Void
    let onOpenActivityMonitor: () -> Void
    let onDismissActivity: (Activity) -> Void
    /// Ответ на напоминание о перерыве: «готово» или «пропустить».
    /// Ответ на плашку, которая его ждёт: перерыв, предложение модели,
    /// напоминание, таймер, звонок, присланный вопрос.
    let onAnswer: (Activity.Kind, Bool) -> Void
    let onOpenHub: () -> Void
    /// Телесуфлер живёт в своём окне, а не накладкой в вырезе: в него печатают
    /// и смотрят подолгу, а вырез фокуса не отбирает и прибит к кромке.
    let onOpenTeleprompter: () -> Void
    /// Плитка обратного отсчёта: событие правят в настройках главного экрана.
    let onEditCountdown: () -> Void
    /// Команда с плитки главного экрана. Отдельно от `onRunCommand`: у той
    /// выделение уже захвачено и показано плашкой, а здесь оно ещё живёт
    /// в чужом окне, и прочитать его надо на месте.
    let onRunCommandFromHome: (QuickCommand) -> Void
    /// Пустая плитка команд: выбирают их в настройках главного экрана.
    let onChooseCommands: () -> Void
    /// Раскрыть главную панель. Плитки в меню у этого больше нет — возврат
    /// туда и так делается крестиком, — но нажатие по полоске отсчёта ведёт
    /// именно сюда.
    let onOpenExpanded: () -> Void
    let onAskAssistant: () -> Void
    /// Вопрос из плитки «Вопрос к ИИ»: открыть команды и отправить.
    let onAskQuestion: (String) -> Void
    /// Щелчок в поле плитки: окну выреза — клавиатуру.
    let onTakeKeyboard: () -> Void
    /// Чашка кофе в левом крыле открывает выбор срока.
    ///
    /// Раньше нажатие переключало удержание вслепую: включалось оно на срок
    /// из настроек, и узнать, на какой именно, из выреза было нельзя.
    let onOpenAwake: () -> Void
    /// Выбран срок в панели бодрости. Ноль — без ограничения.
    let onChooseAwakeLimit: (Int) -> Void
    let onDisableAwake: () -> Void
    let onOpenKeyboardLock: () -> Void
    /// Выбран срок блокировки в секундах.
    let onLockKeyboard: (Int) -> Void
    let onUnlockKeyboard: () -> Void
    /// Ползунок воды: открыть, записать выставленное, отменить последнее.
    let onOpenWater: () -> Void
    let onRecordWater: () -> Void
    let onUndoWater: () -> Void
    /// Кнопка под превью письма — «Открыть в Trudaybook».
    let onLetterAction: (ExternalNotice, ExternalNotice.Action) -> Void
    let onOpenFeeds: () -> Void
    let onOpenFeedsTab: (FeedsPanelState.Mode) -> Void
    let onOpenFeedsSettings: () -> Void
    let onSaveDigest: (Digest) -> Void
    let onExportDigest: (Digest) -> Void
    let onVerifySite: (SiteWatch) -> Void

    /// Команды для списка под полем вопроса: только настроенные и только
    /// при включённых командах.
    ///
    /// Ненастроенные не показываются вовсе — в отличие от прежнего меню, где
    /// пустой слот рисовался пунктиром как место под команду. Там это было
    /// нужно: меню держало шесть мест, и пропавшее место означало бы съехавшую
    /// раскладку. Здесь мест нет, список ровно из того, что есть, и пустая
    /// строка в нём была бы просто мусором.
    private var commands: [QuickCommand] {
        QuickCommands.visible(
            in: settings.quickCommands,
            enabled: settings.quickCommandsEnabled,
            modelEnabled: settings.ollamaEnabled
        )
    }

    /// Кружки кольца: состав задаёт `HubEntry`, выключенного в нём нет.
    /// Что открывает кружок, решает контроллер — кольцо выбирает
    /// по положению руки, а не нажатием кнопки.
    private var ringItems: [QuickRingItem] {
        HubEntry.ringCases(settings).map { entry in
            QuickRingItem(
                id: entry.id,
                title: entry.title,
                symbol: entry.symbol,
                tint: entry.tint,
                entry: entry
            )
        }
    }

    /// Кольцо быстрого доступа. Слой стоит всегда и гаснет прозрачностью,
    /// а не появляется по `if`: ветвление в теле вида меняет его тождество,
    /// и SwiftUI пересобирает поддерево вместо того чтобы доиграть переход.
    private var quickRing: some View {
        QuickRingView(
            items: ringItems,
            highlighted: ring.highlighted,
            progress: ring.isOpen && !isMirror ? 1 : 0,
            notchHeight: metrics.notchHeight
        )
        .allowsHitTesting(false)
        .animation(NotchMotion.ring(opening: ring.isOpen), value: ring.isOpen)
    }

    private var content: NotchContent { snapshot().content }
    private var presentation: NotchPresentation { snapshot().presentation }

    private var size: CGSize { snapshot().size(metrics: metrics) }

    /// Встречи берутся из снимка, а не из календаря напрямую: панель обязана
    /// показывать ровно тот список, по которому посчитана её высота.
    private var events: [CalendarItem] { content.events }

    private var isOpen: Bool { presentation != .collapsed }

    /// Полоса воспроизведения нужна там, где виден сам трек, — в мини-виде.
    /// На главном экране её целиком закрывает панель, а в перелёте капли,
    /// когда форма на миг выходит за край панели, полоса проступала белой
    /// чертой по левому и нижнему краю.
    private var showsProgress: Bool {
        presentation == .preview
    }

    private var shape: NotchShape {
        NotchShape(
            topRadius: isOpen ? NotchStyle.shoulderInset : 8,
            bottomRadius: {
                switch presentation {
                case .expanded, .clipboard, .assistant, .shelf, .timer,
                     .monitor, .privacy, .teleprompter, .caffeine, .keyboardLock, .water, .notes,
                     .calendar, .eventEditor, .feeds, .letter, .windowSwitcher:
                    return NotchStyle.panelRadius
                case .preview, .activity: return 20
                case .swiping: return 14
                // Голосовая полоса высотой с чёлку — той же формы, что
                // и обратный отсчёт: это одна и та же полоса, разного
                // содержания.
                // Кольцо той же формы, что и свёрнутая чёлка: кружки лежат
                // снаружи неё, а сама она не меняется вовсе.
                case .voice, .chip, .collapsed, .quickRing: return 12
                }
            }()
        )
    }

    /// Форма ведёт, содержимое догоняет. При закрытии наоборот: сначала
    /// втягивается содержимое, потом схлопывается форма. Пружины и переходы —
    /// в `NotchMotion`.
    private var shapeAnimation: Animation { NotchMotion.shape(to: presentation) }

    /// Натяжение — только у раскрытого главного экрана.
    private var stretch: CGFloat {
        presentation == .expanded && !isMirror ? state.overPull : 0
    }

    /// Рисовать ли стекло в вырезе.
    ///
    /// Спрашивается у `Surface`, а не у настроек напрямую: условий три —
    /// система умеет, человек не отказался, съёмка не идёт, — и держать их
    /// врозь значит однажды забыть одно.
    ///
    /// Пятое условие своё: стекла не получает только свёрнутый вырез —
    /// он и есть силуэт аппаратной вырезки. Почему остальные получают,
    /// включая полоски, — у `NotchPresentation.usesGlass`.
    ///
    /// На экране без чёлки стекло достаётся и свёрнутому: там это полоска
    /// на чужом мониторе, и без стекла, при погашенной черноте, её не было бы
    /// видно вовсе.
    private var glassInNotch: Bool { Surface.inNotch && wantsGlass }

    /// Растворять ли черноту железа в панели.
    ///
    /// Отдельно от `glassInNotch`: растворение — обычный градиент, и режим
    /// плоской съёмки его не касается. Иначе на снимке вырез сплошь чёрный,
    /// и длину перехода приходится подбирать вслепую.
    private var translucentNotch: Bool {
        Surface.notchIsTranslucent && wantsGlass
    }

    private var wantsGlass: Bool { presentation.usesGlass || !metrics.hasNotch }

    /// Сила черноты железа.
    ///
    /// Чернота нужна, чтобы остров было не отличить от аппаратной вырезки.
    /// На экране без чёлки прятать нечего, и тёмная планка над панелью
    /// читалась бы пятном — там остров стеклянный целиком. Множитель,
    /// а не ветка: слои те же, меняется одно число. При сплошном вырезе
    /// в настройках чернота остаётся везде — это выбор человека.
    private var ironStrength: Double {
        translucentNotch && !metrics.hasNotch ? 0 : 1
    }

    /// Подложка острова: стекло на всю форму, поверх него — чернота железа.
    ///
    /// Полоса высотой с аппаратную вырезку остаётся непрозрачно чёрной
    /// всегда. Там остров неотличим от самой вырезки — в этом весь его вид, —
    /// и стекло на этом месте показывало бы обои сквозь железо. Ниже
    /// начинается панель, и она стеклянная: остров не всплывает поверх
    /// экрана, он вытекает из железа.
    ///
    /// Свёрнутый вырез остаётся чёрным сам собой, без отдельной ветки: его
    /// высота равна высоте чёлки, и чёрная полоса покрывает его целиком.
    private var background: some View {
        ZStack(alignment: .top) {
            lens
            Color.clear.panelGlass(in: shape, glass: glassInNotch)
            // Общее затемнение под стеклом. Панель несёт текст и без всякой
            // плитки под ним — заголовок в крыле, подпись под чёлкой, —
            // а лестница прозрачностей считалась под чёрное. Затемнение
            // возвращает ей это основание, не отнимая прозрачности.
            shape.fill(.black.opacity(glassInNotch ? Surface.panelScrim : 0))
            // Подмена стекла на время съёмки: стекло попадает в снимок
            // мусором, а без него панель осталась бы дырой в рабочий стол.
            // В обычной работе — ноль, то есть ничего.
            shape.fill(.black.opacity(standInFill))
            // Чернота растворяется в обе стороны сразу: вниз — от чёлки
            // к низу панели, вбок — от чёлки к крыльям. Маска перемножает
            // прозрачности, и вместе они дают спад от самой вырезки во все
            // стороны: остров вытекает из железа, а не выпадает из-под
            // чёрной планки во всю ширину.
            //
            // Пересчитывается **на каждом кадре** по промежуточному размеру
            // (`AnimatedBackdrop`): доли от конечного размера прыгали сразу
            // в конец, пока форма ещё росла, — фон мини-вида и раскрытой
            // панели сменялся рывком (поймал пользователь). Уголки крепления
            // гаснут и проявляются той же пружиной (`attach` 0…1).
            AnimatedBackdrop(width: size.width, height: size.height + stretch,
                             attach: presentation.keepsAttachCorners ? 1 : 0) { current, attach in
                LinearGradient(stops: ironStops(height: current.height), startPoint: .top, endPoint: .bottom)
                    .mask(ironMaskAcross(size: current, attach: attach))
            }
        }
    }

    /// Прозрачное стекло с линзой — под матовым, проступает по ползунку
    /// прозрачности (`LensGlass`).
    ///
    /// По телу панели: без вогнутых плеч, а верх уходит за кромку экрана
    /// на радиус — окно его срезает, и верхних скруглений не видно.
    /// Панель и так упирается в кромку, а линза по ней читалась бы швом.
    @ViewBuilder private var lens: some View {
        if #available(macOS 26.0, *), glassInNotch, Surface.frost < 1 {
            LensGlass(cornerRadius: shape.bottomRadius)
                .padding(.horizontal, shape.topRadius)
                .padding(.top, -shape.bottomRadius)
                .allowsHitTesting(false)
            // Полоса шапки: там за стеклом строка меню, и линза без
            // размытия показывала её значки прямо под кнопками шапки —
            // «‹‹» и чужой значок рядом с шестерёнкой (снято снимком).
            AnimatedBackdrop(width: size.width, height: size.height + stretch, attach: 0) { current, _ in
                LinearGradient(stops: [
                    .init(color: .black.opacity(0.62), location: 0),
                    .init(color: .black.opacity(0.62), location: min(1, metrics.notchHeight / max(1, current.height))),
                    .init(color: .clear, location: min(1, (metrics.notchHeight + 18) / max(1, current.height))),
                ], startPoint: .top, endPoint: .bottom)
            }
            .allowsHitTesting(false)
            lensEdgeCover
                .allowsHitTesting(false)
        }
    }

    /// Уголки крепления над краями линзы.
    ///
    /// Линза стоит по телу панели, а вогнутые плечи формы шире тела:
    /// боковой край линзы проходит сквозь уголок, которым панель держится
    /// за кромку экрана, и в полосе шапки читался тонкой вертикальной
    /// чертой (поймал пользователь, справа виднее — там блик края тёмный).
    /// Растянуть линзу на всю ширину нельзя: край уходит за панель и тянет
    /// в шапку значки строки меню рядом с ней (снято снимком экрана).
    ///
    /// Поэтому в полосе шапки уголки сгущаются до черноты железа: сплошь —
    /// по плечу и чуть за краем линзы, дальше плавно к шапке. Вниз сходит
    /// тем же законом, что и сама шапка.
    private var lensEdgeCover: some View {
        AnimatedBackdrop(width: size.width, height: size.height + stretch, attach: 0) { current, _ in
            lensEdgeCover(size: current)
        }
    }

    private func lensEdgeCover(size: CGSize) -> some View {
        let width = max(1, size.width)
        let height = max(1, size.height)
        // Сплошь — плечо и две точки за краем линзы: блик края шириной
        // в точку, и сплошное, кончившееся ровно на нём, оставило бы его
        // половину.
        let solid = min(0.5, (shape.topRadius + 2) / width)
        let fade = min(0.5, (shape.topRadius + 14) / width)
        return LinearGradient(stops: [
            .init(color: .black, location: 0),
            .init(color: .black, location: solid),
            .init(color: .clear, location: fade),
            .init(color: .clear, location: 1 - fade),
            .init(color: .black, location: 1 - solid),
            .init(color: .black, location: 1),
        ], startPoint: .leading, endPoint: .trailing)
        .mask(LinearGradient(stops: [
            .init(color: .white, location: 0),
            .init(color: .white, location: min(1, metrics.notchHeight / height)),
            .init(color: .clear, location: min(1, (metrics.notchHeight + 18) / height)),
        ], startPoint: .top, endPoint: .bottom))
    }

    /// Растворение вбок: непрозрачно над самой чёлкой, к краям панели сходит
    /// на нет.
    ///
    /// Той же кривой, что и вниз: два разных закона спада в одном пятне
    /// читались бы углом.
    private func ironMaskAcross(size: CGSize, attach: Double) -> some View {
        let width = max(1, size.width)
        // Половина ширины сплошной черноты — ровно половина вырезки, без
        // запаса. Запас нужен был по высоте, и туда он и ушёл: вбок чернота
        // и так расходилась верно.
        //
        // При непрозрачном вырезе половина — это вся панель: склоны уезжают
        // за края, и маска остаётся сплошной. Значение вместо ветки.
        let half = translucentNotch
            ? min(0.5, (metrics.notchWidth / 2) / width)
            : 0.5
        let span = translucentNotch ? min(0.5 - half, NotchStyle.ironFadeX / width) : 0

        let curve = NotchStyle.ironCurve
        let last = max(1, curve.count - 1)
        var stops: [Gradient.Stop] = []
        // Левый склон: снаружи прозрачно, у кромки чёлки непрозрачно.
        for (index, opacity) in curve.reversed().enumerated() {
            stops.append(Gradient.Stop(
                color: .white.opacity(opacity),
                location: 0.5 - half - span + span * CGFloat(index) / CGFloat(last)
            ))
        }
        // Правый — зеркально. Между склонами обе кромки непрозрачны,
        // и полоса над чёлкой остаётся сплошной.
        for (index, opacity) in curve.enumerated() {
            stops.append(Gradient.Stop(
                color: .white.opacity(opacity),
                location: 0.5 + half + span * CGFloat(index) / CGFloat(last)
            ))
        }
        return ZStack(alignment: .top) {
            LinearGradient(stops: stops, startPoint: .leading, endPoint: .trailing)
            // Полоса по верхней кромке боковому растворению не подчиняется:
            // ею остров держится за край экрана вогнутыми плечами формы.
            // Наложение поверх маски — значит объединение: где полоса
            // непрозрачна, там непрозрачна и маска, что бы ни говорил
            // боковой градиент.
            LinearGradient(stops: attachStops(height: max(1, size.height), attach: attach),
                           startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)
        }
    }

    /// Ступени полосы крепления: непрозрачно у самой кромки, дальше сходит
    /// на нет той же кривой, что и всё остальное растворение.
    private func attachStops(height: CGFloat, attach strength: Double) -> [Gradient.Stop] {
        guard translucentNotch else {
            return [Gradient.Stop(color: .white, location: 0),
                    Gradient.Stop(color: .white, location: 1)]
        }
        // Полоса достаётся одной плашке события — почему, у
        // `NotchPresentation.keepsAttachCorners`. Остальным ноль, и это
        // значение, а не ветка: нулевая полоса просто ничего не рисует.
        //
        // Привязана и к росту фигуры: четырнадцать точек сплошного плюс
        // растворение съели бы низкую плашку целиком. Растворение вдвое
        // длиннее сплошной части — полоса обязана удержать кромку,
        // а не заменить собой весь переход.
        //
        // Сплошная часть не короче вогнутого плеча формы: плечо и есть тот
        // уголок, которым остров держится за кромку. Полоса, оказавшаяся
        // короче него, оставила бы верх уголка на стекле — а именно он
        // и виден как место крепления.
        let attach = max(NotchStyle.shoulderInset,
                         min(NotchStyle.ironAttach, height * NotchStyle.ironAttachShare)) * strength
        // Потолок на полосу вместе с растворением под ней: на полоске
        // отсчёта, немногим более высокой, чем сама чёлка, они вдвоём
        // закрывали всё, и стекла у неё не оставалось вовсе.
        let ceiling = height * NotchStyle.ironAttachCeiling
        let solid = min(1, min(attach, ceiling) / height)
        let span = max(0, min(1 - solid, (ceiling - attach) / height))
        // Сила полосы — множитель, а не выключатель. Выключенная нулевой
        // высотой, она всё равно красила самую верхнюю строку: ступени
        // сходились в точку, а первая из них непрозрачна по построению.
        // Замер по снимку полоски таймера поймал там альфу 0,94 вместо нуля.
        // Здесь она — доля 0…1, проходящая пружиной вместе с формой.

        let curve = NotchStyle.ironCurve
        let last = max(1, curve.count - 1)
        return curve.enumerated().map { index, opacity in
            Gradient.Stop(
                color: .white.opacity(opacity * strength),
                location: solid + span * CGFloat(index) / CGFloat(last)
            )
        }
    }

    /// Чем закрыт низ панели, пока идёт плоская съёмка.
    ///
    /// Значение, а не ветка: в обычной работе просто ноль.
    private var standInFill: Double {
        translucentNotch && !glassInNotch ? Surface.snapshotStandIn : 0
    }

    /// Переход от черноты к стеклу.
    ///
    /// Отказ от стекла проведён **значением**, а не веткой: при выключенном
    /// стекле обе точки уезжают в единицу, и градиент становится сплошной
    /// чернотой — той самой заливкой, что была здесь раньше. Ветка `if`
    /// поменяла бы тождество вида, и SwiftUI пересобрал бы поддерево вместо
    /// перехода; на этом уже ловили отрыв острова от кромки при мурчании.
    private func ironStops(height rawHeight: CGFloat) -> [Gradient.Stop] {
        let height = max(1, rawHeight)
        // По `translucentNotch`, а не по `glassInNotch`: градиент рисуется
        // и на снимке — иначе его форму нечем проверить.
        //
        // Чернота держится на всю высоту вырезки и ещё на запас сверх неё:
        // растворение, начатое ровно на кромке железа, оставляло у самой
        // вырезки посветлевшую полосу, и тёмное выглядело у́же чёлки.
        // Подробности — у `NotchStyle.ironBleed`.
        let iron = translucentNotch
            ? min(height, metrics.notchHeight + NotchStyle.ironBleed)
            : height
        let solid = min(1, iron / height)
        let span = translucentNotch ? min(1 - solid, NotchStyle.ironFade / height) : 0

        // Кривая, а не две точки: линейный переход от чёрного к прозрачному
        // глаз видит полосой — яркость растёт равномерно, а воспринимается
        // нелинейно, и середина такого перехода читается краем.
        let curve = NotchStyle.ironCurve
        let last = max(1, curve.count - 1)
        return curve.enumerated().map { index, opacity in
            Gradient.Stop(
                color: .black.opacity(opacity * ironStrength),
                location: solid + span * CGFloat(index) / CGFloat(last)
            )
        }
    }

    var body: some View {
        ZStack(alignment: .top) {
            background

            // Группы стеклянных поверхностей живут внутри самих панелей,
            // а не здесь. Обёртка `GlassEffectContainer` вокруг всей панели
            // ломает ей высоту: список команд, ограниченный четырьмя
            // строками, отрисовал все шесть, полоса действий наехала
            // на две последние, а лишнее ушло под обрезку. Причина —
            // ровно та, о которой предупреждает `DEVELOPMENT.md`:
            // содержимое не должно задавать размер панели, а контейнер
            // перестаёт передавать вниз предложенную высоту.
            //
            // Поэтому группы ставятся точечно — там, где состав ограничен
            // по построению: сетка меню функций, ряд показателей нагрузки.
            // Прокручиваемым спискам слияние и не нужно: строки в них
            // разделены нарочно.
            // Своя идентичность у каждого состояния: смена панели — уход
            // старой и приход новой переходом, а не подмена внутри
            // тянущейся формы. Тот же переход несёт и раскрытие
            // со сворачиванием (`NotchMotion.panelTransition`).
            panel
                .id(presentation)
                .transition(NotchMotion.panelTransition(for: presentation))
                // Уходящая панель обязана остаться **над** подложкой. Без
                // `zIndex` SwiftUI на время перехода уводит удаляемый вид
                // под соседей — панель оказывалась под стеклом и линзой
                // острова и в первый же миг сворачивания была видна сквозь
                // них сильно размытой (запись пользователя: «дёргается»).
                .zIndex(1)
                // Содержимое съезжает вниз вдвое меньше низа острова:
                // тянется сама панель, а не прибитая к ней картинка.
                .offset(y: stretch * 0.5)
        }
        // Натяжение раскрытой панели вниз (`overPull`): низ острова идёт
        // за пальцами, верх держится за чёлку.
        // **По верху**, а не по центру. Слой с содержимым растёт по нему:
        // уходящая панель главного экрана (≈324 pt) доигрывает переход,
        // а рамка уже свернулась до высоты чёлки, — по центру слой разом
        // подскакивал на полторы сотни точек, и содержимое на сворачивании
        // мелькало дважды в разных местах (запись пользователя). У мини-вида
        // тот же сдвиг уводил полосу трека на точку вниз.
        .frame(width: size.width, height: size.height + stretch, alignment: .top)
        // Полоса воспроизведения — наложением **ровно по рамке** острова,
        // а не слоем внутри `ZStack`: тот растёт по содержимому (у мини-вида
        // на 2 pt выше рамки) и центруется в ней, полоса уезжала на точку
        // вниз, и нижнюю её половину срезала обрезка — снизу она была вдвое
        // тоньше, чем сбоку (замер по пикселям: 1 pt против 2).
        .overlay(alignment: .top) {
            if showsProgress {
                NotchProgressRing(track: music.nowPlaying, shape: shape, tint: music.artworkTint)
                    .allowsHitTesting(false)
            }
        }
        // Вид стекла — всем поверхностям выреза разом (см. `Surface.GlassLook`).
        .environment(\.glassLook, .current)
        .overlay(alignment: swipeAlignment) {
            // Значок проявляется вместе с движением пальцев, а не вспыхивает
            // по факту переключения: так видно, что жест засчитывается,
            // и насколько ещё вести.
            if presentation == .swiping, let direction = effectiveSwipe {
                SwipeIndicator(direction: direction, committed: state.swipe != nil)
                    // Вогнутый уголок формы съедает крайние точки, поэтому
                    // отступаем на его радиус — иначе значок обрезается.
                    .padding(direction == .previous ? .leading : .trailing, 12)
                    .opacity(swipeVisibility)
                    // Подъезжает из-за края: одна лишь прозрачность читается
                    // как мигание, а смещение — как движение.
                    .offset(x: swipeSlide(direction))
            }
        }
        .animation(.easeOut(duration: 0.12), value: state.swipeProgress)
        // Обрезаем по той же форме: пока чёлка не раскрылась, содержимое
        // физически не может вылезти за её края.
        .clipShape(shape)
        .contentShape(shape)
        .onTapGesture(perform: onTap)
        // Подпись значка — под всей чёлкой, а не под самим значком: в крыле
        // на неё нет места, а здесь пусто в любом состоянии выреза.
        //
        // Оверлей навешивается **после** `clipShape` и `onTapGesture`:
        // до обрезки плашку срезало бы формой панели, а до жеста она отняла
        // бы у панели нажатия. Попаданий она не принимает и сама.
        .overlay(alignment: .bottom) {
            NotchHintBubble(text: isMirror ? nil : hint.text)
                .offset(y: NotchHintLayout.reserved)
                .allowsHitTesting(false)
        }
        // Свечение голосового захода — **поверх** обрезки: внутри неё оно
        // просто не вышло бы за края острова, а светить оно должно наружу.
        //
        // Слой стоит всегда и гаснет прозрачностью, а не появляется по `if`.
        // Ветвление в теле вида меняет его тождество, и SwiftUI пересобирает
        // поддерево вместо того чтобы доиграть переход: на этом уже ловили
        // отрыв острова от кромки при мурчании.
        .background(voiceGlow)
        // Кольцо — **поверх** обрезки и поверх подписи: кружки лежат снаружи
        // чёлки, а внутри неё они просто не поместились бы. Попаданий оно
        // не принимает: рука в это время держит кнопку, и куда она
        // показывает, приложение узнаёт опросом положения курсора.
        .overlay(alignment: .top) { quickRing }
        // Кот — тоже поверх обрезки: хвост свешивается ниже формы, котик
        // ходит по полосе меню сбоку от неё.
        .overlay(alignment: .top) {
            CritterView(critter: critter, metrics: metrics, isHidden: isMirror || !metrics.hasNotch)
        }
        // Погода — там же и так же: капли падают ниже формы.
        .overlay(alignment: .top) {
            WeatherSceneView(player: weatherScenes, metrics: metrics, isHidden: isMirror || !metrics.hasNotch)
        }
        // Панель сменилась или закрылась — подпись уходит с ней. Кнопка
        // исчезает вместе с панелью и об уходе курсора уже не сообщает,
        // так что сама плашка о своём устаревании не узнает.
        .onChange(of: presentation) { _, new in
            if !isMirror { hint.clear() }
            // Кадром позже: первый кадр новой панели уже нарисован
            // со спрятанным каскадом, теперь его можно запускать.
            DispatchQueue.main.async {
                if state.revealed != new { state.revealed = new }
            }
        }
        // Дрожь поверх обрезки: трясётся весь остров целиком, а не его
        // содержимое внутри неподвижной формы.
        .offset(x: isMirror ? 0 : state.tremble.width, y: isMirror ? 0 : state.tremble.height)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(shapeAnimation, value: presentation)
        // Размер меняется не только при смене состояния: панель модели
        // и панель заметки — одна и та же накладка `.assistant` разной
        // высоты, и переключение режима меняло её рывком, без всякого
        // перехода. Той же пружиной, что и смена состояния: два разных
        // движения в одном месте читались бы как сбой.
        //
        // Заодно перестал дёргаться и конец потока: панель, садящаяся
        // по содержимому после ответа, тоже меняла высоту скачком.
        .animation(shapeAnimation, value: size)
        // Пока тянут — короткая пружина, остров не отстаёт от пальцев;
        // отпустили — возврат с отскоком, как резинка.
        .animation(state.overPull == 0 ? NotchMotion.timed(.spring(duration: 0.42, bounce: 0.35))
                                       : .interactiveSpring(response: 0.18, dampingFraction: 0.86),
                   value: state.overPull)
        .animation(.easeOut(duration: 0.12), value: state.swipe)
    }

    /// Куда указывает значок: по свершившемуся переключению, а пока его нет —
    /// по направлению текущего жеста.
    private var effectiveSwipe: SwipeDirection? {
        state.swipe ?? (state.swipeProgress > 0.02 ? state.pendingSwipe : nil)
    }

    /// Свершившийся свайп показывается целиком, идущий — по своей доле,
    /// пересчитанной от порога раскрытия: к моменту, когда полоса открылась,
    /// значок уже должен начать проявляться, а не ждать своей очереди.
    private var swipeVisibility: Double {
        guard state.swipe == nil else { return 1 }
        let start = NotchInputs.swipingEnterProgress
        return min(1, max(0, (state.swipeProgress - start) / (1 - start)))
    }

    private func swipeSlide(_ direction: SwipeDirection) -> CGFloat {
        guard state.swipe == nil else { return 0 }
        let remaining = CGFloat(1 - min(1, state.swipeProgress))
        return (direction == .previous ? -1 : 1) * remaining * 10
    }

    private var swipeAlignment: Alignment {
        effectiveSwipe == .previous ? .leading : .trailing
    }


    /// Свечение вокруг острова, пока идёт голосовой заход.
    ///
    /// Две обводки одной и той же формы, размытые по-разному: узкая держит
    /// кромку, широкая уходит в стороны ореолом. Одной не хватает — одна
    /// либо режет край, либо расплывается в пятно без формы.
    ///
    /// Пульс считается из времени, а не хранится состоянием: `@State`
    /// в этом тулчейне недоступен, и это тот же приём, которым живёт
    /// бегущая строка.
    private var voiceGlow: some View {
        // Останавливается, когда захода нет, и это не мелочь: вырез открыт
        // всё время работы машины, и тридцать кадров в секунду ради
        // невидимого слоя человек оплачивал бы батареей круглые сутки.
        //
        // Останов — параметр, а не ветка `if`: ветвление меняет тождество
        // вида, и SwiftUI пересобирал бы поддерево вместо перехода.
        TimelineView(.animation(
            minimumInterval: 1 / 30,
            // В режиме энергосбережения свечение ровное, без дыхания (`ENERGY.md`, Р1).
            paused: motion.reduceMotion || power.saving || voice.phase == nil || isMirror
        )) { context in
            let strength = voiceGlowStrength(at: context.date)
            // Тени, наложенные одна на другую: каждая угасает наружу сама,
            // а вместе они складываются в плавный ореол. Размытые обводки
            // тут не годятся — они дают либо ничего, либо кольца; подробности
            // у `VoiceGlow.layers`.
            //
            // Тени выписаны подряд, а не собраны циклом: `ForEach` строит
            // соседние слои, а тень оборачивает предыдущий — свет от этого
            // и накапливается.
            shape
                .stroke(voiceGlowTint, lineWidth: VoiceGlow.edgeWidth)
                // Размытие до теней, а не после: резкая обводка видна сама
                // по себе, и вместо ореола выходит чёткий контур с бледным
                // свечением снаружи.
                .blur(radius: VoiceGlow.edgeBlur)
                .shadow(color: glowShade(0), radius: VoiceGlow.layers[0].radius)
                .shadow(color: glowShade(1), radius: VoiceGlow.layers[1].radius)
                .shadow(color: glowShade(2), radius: VoiceGlow.layers[2].radius)
                .shadow(color: glowShade(3), radius: VoiceGlow.layers[3].radius)
                .frame(width: size.width, height: size.height)
                .opacity(strength)
            // Свечение — украшение состояния, а не кнопка: попадания
            // по нему уходят тому, что под ним.
            .allowsHitTesting(false)
        }
    }

    /// Цвет слоя свечения по его номеру.
    private func glowShade(_ index: Int) -> Color {
        voiceGlowTint.opacity(VoiceGlow.layers[index].opacity)
    }

    private var voiceGlowTint: Color {
        voice.phase.map(VoiceGlow.tint(for:)) ?? .clear
    }

    /// Сила свечения прямо сейчас: своя для каждой фазы, с медленным
    /// дыханием поверх.
    ///
    /// Когда захода нет — ноль, и слой становится невидимым, не исчезая
    /// из дерева видов.
    private func voiceGlowStrength(at date: Date) -> Double {
        guard let phase = voice.phase, !isMirror else { return 0 }
        let base = VoiceGlow.strength(for: phase, level: voice.listener.level)
        guard !motion.reduceMotion else { return base }
        // Дыхание неглубокое: свечение должно жить, а не мигать. Мигающее
        // у самой кромки экрана поле зрения читает как неисправность.
        let breath = (sin(date.timeIntervalSinceReferenceDate * 2.2) + 1) / 2
        return base * (0.82 + 0.18 * breath)
    }

    /// Куда ведёт нажатие по плашке, по которой можно нажать.
    private func openInteractive(_ activity: Activity) {
        switch activity.kind {
        case .shelf: onOpenShelf()
        // Тело плашки — «расскажи подробнее», капсула — «ставь». Без этой
        // ветки `default` открывал бы по обновлению историю буфера.
        //
        // Подробнее — это описание выпуска, а не настройки: в настройках
        // человек видел ту же строку состояния, что и в плашке, и на этом
        // «подробнее» заканчивалось.
        case .update: onOpenReleaseNotes()
        case .digestReady: onOpenFeeds()
        // Тело плашки и капсула ведут в одно место: смотреть на изменение
        // можно только на самом сайте.
        case let .siteChanged(_, _, url): onJoin(url)
        // Тело плашки ничего не открывает: ответ — кнопками рядом.
        case .breakReminder, .countdownReached: break
        case let .external(notice):
            if let index = notice.actions.firstIndex(where: notice.isLocal) {
                onAnswer(activity.kind, index == 0)
            }
        case .systemNotice: onAnswer(activity.kind, true)
        case .caffeine: onOpenAwake()
        // Тело плашки — панель команд с выделенным, как по ⌃⌥C.
        case .writingHelp: WritingHelp.shared.open()
        default: onOpenClipboard()
        }
    }

    @ViewBuilder
    private var panel: some View {
        switch presentation {
        // Кольцо рисуется снаружи формы, поверх обрезки, — здесь ему нечего
        // показывать: сама чёлка при нём остаётся свёрнутой.
        case .collapsed, .swiping, .quickRing:
            EmptyView()
        case .assistant:
            AssistantPanel(
                session: assistant,
                draft: draft,
                flash: flash,
                recorder: recorder,
                metrics: metrics,
                modelEnabled: settings.ollamaEnabled,
                notesEnabled: settings.notesEnabled,
                agentSearchesNotes: AgentTool.searchNotes.isEnabled(settings),
                commands: commands,
                models: models.models,
                defaultModel: settings.defaultModel,
                onSend: onSendDraft,
                onStop: onStopAnswer,
                onRunCommand: onRunCommand,
                onClearCapture: onClearCapture,
                onToggleCapture: onToggleCapture,
                onBeginChoosingModel: onBeginChoosingModel,
                onChooseModel: onChooseModel,
                onCancelChoosingModel: onCancelChoosingModel,
                onMoveHighlight: onMoveHighlight,
                onCycleModel: onCycleModel,
                onEscapeHighlight: onEscapeHighlight,
                onDictateQuestion: onDictateQuestion,
                isDictating: dictation.isListening,
                voiceEnabled: settings.voiceEnabled,
                onConfirmAction: onConfirmAction,
                onCancelAction: onCancelAction,
                onSaveNote: onSaveDraft,
                onToggleRecording: onToggleRecording,
                onCopy: onCopyAnswer,
                onPaste: onPasteAnswer,
                onSaveAnswer: onSaveAnswer,
                onOpenNotes: onOpenNotes,
                onToggleNotesSearch: onToggleNotesSearch,
                onPickMention: onPickMention,
                onPickSlash: onPickSlash,
                pickerHint: Self.pickerHint(settings),
                onSelectMode: onSelectMode,
                onClose: onCloseAssistant,
                onStopVoice: onStopVoice,
                openNote: openNote,
                noteActions: noteActions,
                player: player,
                audioRetentionDays: settings.audioRetentionDays,
                pinsFull: notes.pinned.count >= Note.pinLimit,
                voicePhase: voice.phase
            )
        case .notes:
            NotesPanel(
                notes: notes,
                metrics: metrics,
                onOpen: onOpenNote,
                onDelete: onDeleteNote,
                isInVault: isNoteInVault,
                onOpenInObsidian: onOpenNoteInObsidian,
                onTogglePin: noteActions.togglePin,
                player: player,
                onPlayRecording: onPlayRecording,
                onExportAll: onExportNotes,
                onNewNote: onNewNote,
                onClose: onCloseOverlay
            )
        case .clipboard:
            ClipboardPanel(
                clipboard: clipboard,
                flash: flash,
                metrics: metrics,
                slotHint: settings.clipboardSlotModifiers.hint,
                notesEnabled: settings.notesEnabled,
                onUse: onUseClipboard,
                onSaveToNotes: onSaveClipboardToNotes,
                onDelete: onDeleteClipboard,
                onClear: onClearClipboard,
                onOpenSettings: onOpenSettings,
                onClose: onCloseOverlay
            )
        case .calendar:
            CalendarPanel(
                planner: planner,
                settings: settings,
                metrics: metrics,
                onOpenEvent: onOpenItem,
                onJoin: onJoin,
                onCompose: onComposeEvent,
                onClose: onCloseOverlay
            )
        case .eventEditor:
            // Черновика может не быть ровно один кадр — между закрытием
            // правки и сменой накладки. Пустая панель этой ширины лучше
            // падения: обе живут доли секунды, но одна из них не падает.
            EventEditorPanel(
                draft: planner.draft ?? EventDraft.blank(on: planner.day),
                metrics: metrics,
                canReturn: planner.returnsToCalendar,
                calendars: planner.calendars,
                onChooseCalendar: onChooseEventCalendar,
                onCycleCalendar: onCycleEventCalendar,
                onChangeTitle: onEditEventTitle,
                onChangeLocation: onEditEventLocation,
                onChangeNotes: onEditEventNotes,
                onChooseSeries: onChooseEventSeries,
                onBack: onBackToCalendar,
                onMoveDay: onMoveEventDay,
                onMoveStart: onMoveEventStart,
                onStretch: onStretchEvent,
                onToggleAllDay: onToggleEventAllDay,
                onOpenLink: onJoin,
                onSave: onSaveEvent,
                onDelete: onDeleteEvent,
                onClose: onCloseOverlay
            )
        case .timer:
            TimerPanel(timer: timer, metrics: metrics, onClose: onCloseOverlay)
        case .caffeine:
            CaffeinePanel(
                wake: wake,
                settings: settings,
                metrics: metrics,
                onChoose: onChooseAwakeLimit,
                onDisable: onDisableAwake,
                onClose: onCloseOverlay
            )
        case .keyboardLock:
            KeyboardLockPanel(
                lock: keyboardLock,
                metrics: metrics,
                onChoose: onLockKeyboard,
                onUnlock: onUnlockKeyboard,
                onClose: onCloseOverlay
            )
        case .windowSwitcher:
            WindowSwitcherPanel(
                switcher: .shared,
                metrics: metrics,
                onClose: { WindowSwitcher.shared.cancel() }
            )
        case .letter:
            LetterPreviewPanel(
                notice: letter.notice,
                metrics: metrics,
                onAction: onLetterAction,
                onClose: onCloseOverlay
            )
        case .water:
            WaterPanel(
                log: water,
                metrics: metrics,
                onRecord: onRecordWater,
                onUndo: onUndoWater,
                onClose: onCloseOverlay
            )
        case .teleprompter:
            TeleprompterPanel(
                store: teleprompter,
                metrics: metrics,
                onClose: onCloseOverlay
            )
        case .feeds:
            FeedsPanel(
                digest: digest,
                sites: sites,
                panel: feedsPanel,
                settings: settings,
                metrics: metrics,
                onOpenLink: onJoin,
                onSaveToNotes: onSaveDigest,
                onExport: onExportDigest,
                onVerify: onVerifySite,
                onOpenSettings: onOpenFeedsSettings,
                onClose: onCloseOverlay
            )
        case .privacy:
            PrivacyPanel(
                usages: content.privacy, metrics: metrics, systemApps: privacy.systemApps,
                onOpenOwner: onOpenPrivacyOwner,
                onOpenSettings: onOpenPrivacySettings,
                onShowSystemDetails: onShowSystemPrivacy,
                onClose: onCloseOverlay
            )
        case .monitor:
            MonitorPanel(
                monitor: monitor,
                metrics: metrics,
                onOpenActivityMonitor: onOpenActivityMonitor,
                onClose: onCloseOverlay
            )
        case .shelf:
            ShelfPanel(
                items: shelf.items,
                thumbnail: { shelf.thumbnails[$0.url] ?? shelf.icon(for: $0) },
                metrics: metrics,
                isDropTarget: state.isShelfDropTarget,
                dropZone: state.shelfDropZone,
                dropUnpacks: state.shelfDropUnpacks,
                dropCanConvert: state.shelfDropCanConvert,
                conversion: state.shelfConversion,
                onChooseConversion: onChooseShelfConversion,
                onConvert: onConvertShelf,
                onDismissConversion: onDismissShelfConversion,
                onRemove: onRemoveFromShelf,
                onOpen: onOpenShelfItem,
                onRevealInFinder: onRevealShelfItem,
                onClear: onClearShelf,
                onBeginDragOut: onBeginShelfDragOut,
                onEndDragOut: onEndShelfDragOut,
                onClose: onCloseOverlay
            )
        case .voice:
            if let phase = voice.phase {
                VoiceChipView(
                    phase: phase,
                    level: voice.listener.level,
                    metrics: metrics,
                    onStop: onStopVoice
                )
            }
        case .chip:
            // Точка занимает существующее левое крыло, сохраняя ширину полоски.
            let openPrivacy = content.privacy.isEmpty ? nil : onOpenPrivacy
            if recorder.phase.isBusy {
                RecorderChipView(recorder: recorder, metrics: metrics, onStop: onStopRecording, onOpenPrivacy: openPrivacy)
            } else if timer.isRunning {
                TimerChipView(timer: timer, metrics: metrics, onOpen: onOpenTimer, onOpenPrivacy: openPrivacy)
            } else if let chip = state.chipItem {
                ChipView(item: chip, metrics: metrics, onOpen: onOpenExpanded, onOpenPrivacy: openPrivacy)
            } else if wake.isOn {
                CaffeineChipView(wake: wake, metrics: metrics, onOpen: onOpenAwake, onOpenPrivacy: openPrivacy)
            } else if let feed = content.feedChip {
                FeedChipView(chip: feed, metrics: metrics, onOpen: onOpenFeeds, onOpenPrivacy: openPrivacy)
            } else if let openPrivacy {
                PrivacyChipView(metrics: metrics, onOpen: openPrivacy)
            }
        case .activity:
            if let activity = activities.current {
                let view = ActivityView(
                    activity: activity,
                    track: music.nowPlaying,
                    metrics: metrics,
                    onJoin: onJoin,
                    onInstallUpdate: onInstallUpdate,
                    onDismiss: onDismissActivity,
                    onAnswer: onAnswer,
                    onOpen: { openInteractive(activity) },
                    onSaveToNotes: onSaveClipboardToNotes,
                    notesEnabled: settings.notesEnabled,
                    revealed: state.revealed == .activity
                )
                .frame(
                    width: ActivityView
                        .layout(
                            for: activity.kind,
                            track: music.nowPlaying,
                            metrics: metrics,
                            notesEnabled: settings.notesEnabled
                        )
                        .panelWidth
                )
                // Нажатие обрабатывает сама плашка: у неё есть ещё крестик,
                // а кнопка, вложенная в кнопку, нажатий не получает.
                view
            }
        case .preview:
            PreviewPanel(
                track: music.nowPlaying,
                event: PreviewItem.featured(events),
                caffeine: wake.chip,
                caffeineEndsAt: wake.endsAt,
                selection: state.previewSelection,
                metrics: metrics,
                startDate: state.hoverStartedAt,
                onTogglePlayback: { music.send(.togglePlayPause) },
                onSkip: { music.skip(by: $0) },
                onJoin: onJoin,
                onSelect: { item in
                    state.previewSelection = item
                    state.hoverStartedAt = Date()
                },
                onOpenCaffeine: onOpenAwake,
                musicIdle: settings.musicEnabled,
                tabsShown: state.revealed == .preview,
                playerName: MusicPlayer.name(for: settings.musicPlayer),
                onStartPlayer: { MusicPlayer.start(settings.musicPlayer) }
            )
            .frame(width: PreviewPanel.layout(
                track: music.nowPlaying, event: PreviewItem.featured(events),
                caffeine: wake.chip, caffeineEndsAt: wake.endsAt,
                selection: state.previewSelection, musicIdle: settings.musicEnabled, metrics: metrics
            ).panelWidth)
        case .expanded:
            HomePanel(
                settings: settings,
                weather: weather,
                wake: wake,
                keyboardLock: keyboardLock,
                services: homeServices,
                events: events,
                metrics: metrics,
                actions: homeActions,
                revealed: state.revealed == .expanded
            )
            .frame(width: metrics.expanded(rows: content.homeRows).width, alignment: .leading)
        }
    }

    private var homeServices: HomeServices {
        HomeServices(
            music: music,
            planner: planner,
            things: things,
            timer: timer,
            monitor: monitor,
            weather: weather,
            battery: battery,
            wake: wake,
            digest: digest,
            sites: sites,
            clipboard: clipboard,
            shelf: shelf,
            notes: notes,
            dictation: dictation,
            water: water
        )
    }

    /// Открытая на правку заметка — свежей, из базы: флаги записи
    /// и закрепления меняются, пока она открыта.
    private var openNote: Note? {
        draft.editingID.flatMap { id in notes.notes.first { $0.id == id } ?? notes.note(id: id) }
    }

    private var homeActions: HomeActions {
        HomeActions(
            openSettings: onOpenSettings,
            openHub: onOpenHub,
            openCalendar: onOpenCalendar,
            openItem: onOpenItem,
            join: onJoin,
            copyLink: onCopyLink,
            openTasks: { ThingsService.openToday() },
            // Панель модели открывается и без модели: заметки в ней
            // работают сами по себе. Пропадает вход только если
            // выключено и то и другое.
            ask: (settings.ollamaEnabled || settings.notesEnabled) ? onAskAssistant : nil,
            askQuestion: settings.ollamaEnabled ? onAskQuestion : nil,
            takeKeyboard: onTakeKeyboard,
            runCommand: onRunCommandFromHome,
            chooseCommands: onChooseCommands,
            dictateQuestion: onDictateQuestion,
            openTimer: onOpenTimer,
            openMonitor: onOpenMonitor,
            openAwake: onOpenAwake,
            chooseAwakeLimit: onChooseAwakeLimit,
            disableAwake: onDisableAwake,
            openKeyboardLock: onOpenKeyboardLock,
            openWater: onOpenWater,
            openFeeds: onOpenFeedsTab,
            openClipboard: onOpenClipboard,
            openShelf: onOpenShelf,
            openNotes: onOpenNotes,
            openNote: onOpenNote,
            newNote: { onNewNote("") },
            startVoice: onStartVoice,
            dictateNote: onDictateNote,
            openTeleprompter: onOpenTeleprompter,
            editCountdown: onEditCountdown,
            openTrudaybook: { TrudaybookFeed.openApp() }
        )
    }
}

/// Слой подложки, пересчитываемый на каждом кадре пружины.
///
/// Градиенты черноты заданы долями размера острова. Посчитанные от конечного
/// размера, они сразу вставали в конец, а форма ещё росла, — фон прыгал.
/// `Animatable` даёт телу промежуточные ширину и высоту (и долю уголков
/// крепления), и градиент едет вместе с формой.
struct AnimatedBackdrop<Content: View>: View, Animatable {
    var width: CGFloat
    var height: CGFloat
    var attach: Double
    let content: (CGSize, Double) -> Content

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, Double> {
        get { AnimatablePair(AnimatablePair(width, height), attach) }
        set {
            width = newValue.first.first
            height = newValue.first.second
            attach = newValue.second
        }
    }

    var body: some View {
        content(CGSize(width: width, height: height), attach)
    }
}
