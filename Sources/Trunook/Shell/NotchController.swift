import TrunookXPC
import AppKit
import SwiftUI
import Combine

/// Связывает источники событий с представлением.
///
/// Сам он ни за окном, ни за жестами, ни за накладками уже не следит:
/// окно держит `NotchWindowHost`, руку слушает `NotchInput`, порядок накладок
/// хранит `OverlayRouter`. Здесь остаётся то, ради чего эти трое существуют, —
/// службы и решения о том, что показать.
final class NotchController {
    let music = MusicClient()
    let activities = ActivityCenter(settings: .shared)
    let battery = BatteryMonitor()
    let systemEvents = SystemEventMonitor()
    let agentWork = AgentWorkMonitor()
    let calendar = CalendarService()
    /// Состояние мини-календаря: листаемый месяц, выбранный день и событие
    /// на правке. Заводится здесь же, потому что читает ту же службу.
    private(set) lazy var planner = CalendarPlanner(service: calendar)
    /// Кольцо быстрого доступа: открыто ли и куда метит рука.
    let ring = QuickRing()
    let things = ThingsService()
    let commands = CommandRunner()
    let privacy = PrivacyMonitor()
    let clipboard = ClipboardService()
    let assistant = AssistantSession()
    let weather = WeatherService()
    let shelf = ShelfStore()
    let timer = TimerService()
    let monitor = MonitorService()
    let updates = UpdateService()
    /// Уведомления, присланные снаружи — скриптами и хуками.
    let inbox = NotifyInbox()
    /// Входящие звонки чужих телефонов.
    let calls = CallService()
    /// «Фокус до…» для соседей: пока идёт рабочая фаза таймера.
    private lazy var focusBeacon = FocusBeacon(timer: timer)
    /// Заметка дня, общая с Trudaybook.
    private lazy var dayNotes = DayNoteSync(notes: notes)
    /// Пересказ писем и метки для Trudaybook — местной моделью.
    /// Прогноз недели для Trudaybook.
    private lazy var weekForecast = WeekForecastExport()
    /// Надиктовать текст в поле — своим слушателем, не тем, которым
    /// слушает голосовой заход: диктовать в заметку и спрашивать голосом
    /// одновременно нельзя, но гасить друг друга они не должны.
    let dictation = Dictation()

    /// Исполнитель того, о чём просит модель.
    ///
    /// Лениво: службы выше по списку к этому мигу уже созданы, а сам
    /// помощник у большинства выключен — заводить его всем подряд незачем.
    /// Чем ответить кругу, когда человек нажмёт на карточке.
    ///
    /// Держится здесь, а не в карточке: карточка — значение, она ничего
    /// не исполняет, и замыкание в ней сделало бы её несравнимой,
    /// а по сравнению вырез решает, менялось ли что-нибудь.
    private var pendingAnswer: ((AgentToolResult) -> Void)?

    private(set) lazy var agent = AgentRunner(
        calendar: calendar,
        timer: timer,
        notes: notes,
        weather: weather,
        settings: settings
    )
    /// Текст телесуфлера. У контроллера, а не у окна: телесуфлер живёт
    /// накладкой в вырезе — у самой камеры, — и своего окна у него нет.
    let teleprompter = TeleprompterStore()
    let notes = NotesService()
    /// Сводка новостей по расписанию. Без включённой настройки тикает
    /// вхолостую: расписание спрашивается, но ничего не собирается.
    let digest = DigestService()
    /// Слежка за сайтами. Так же молчит, пока её не включили.
    let siteWatch = SiteWatchService()
    /// Вкладка и номер сводки в панели — переживают закрытие накладки.
    let feedsPanel = FeedsPanelState()

    /// Представление дня, стоявшее до отладочного показа шкалы.
    private var viewBeforeTimeline: CalendarDayView?
    /// Синхронизация заметок с хранилищем Obsidian. По умолчанию выключена
    /// и в этом состоянии не заводит ни таймера, ни слежения за папкой.
    let obsidian = ObsidianService()
    /// Смысловые связи между заметками. Работают только при включённой
    /// настройке и доступной модели.
    let linker = NoteLinker()
    /// Отбор заметок под вопрос по смыслу. Живёт рядом со связями: обе
    /// работы стоят на одних и тех же векторах.
    let retriever = NotesRetriever()
    /// Набранное в панели модели. Живёт у контроллера, а не в панели:
    /// панель исчезает вместе с накладкой, а черновик переживать её обязан.
    let draft = NoteDraft()
    /// Подтверждение внутри панели. Обычные плашки событий из-под накладки
    /// не видны: накладка важнее плашки по расчёту состояния.
    let flash = PanelFlash()
    /// Голосовой заход. Разговор берёт существующий: спросить голосом
    /// и дописать текстом — это одна переписка, а не две.
    lazy var voice = VoiceSession(assistant: assistant, notes: notes)
    /// Жест вызова: модификатор, нажатый дважды. Мимо Carbon — тот умеет
    /// только сочетания с обычной клавишей.
    private let voiceHotKey = VoiceHotKey()
    /// Запись разговора с расшифровкой в заметку. Берёт готовые заметки
    /// и хранилище: результат её работы — обычная заметка, и заводить
    /// ей свой путь в базу незачем.
    lazy var recorder = RecorderService(notes: notes, obsidian: obsidian)
    /// Проигрыватель записей. Отдельно от записи: слушают потом и независимо
    /// от того, идёт ли новая запись.
    let player = RecordingPlayer()
    /// Удержание экрана от гашения — чашка кофе в раскрытой панели.
    let wake: WakeGuard
    /// Блокировка клавиатуры для чистки.
    let keyboardLock = KeyboardLock()
    /// Журнал воды: общий с плиткой главного экрана.
    let water = WaterLog.shared
    /// Письмо, открытое превью из плашки Trudaybook.
    let letter = LetterPreviewModel()

    private let alerts = EventAlertScheduler()
    /// Отдельное окно приёма файлов: сам вырез принимать их не может,
    /// он живёт выше уровня перетаскивания. Устройство — в `ShelfDropWindow`.
    private let shelfDrop = ShelfDropWindow()
    private var shelfConversionTask: ConvertTask?

    /// Вызывается кнопкой настроек в раскрытой панели.
    var onOpenSettings: (() -> Void)?
    /// Открыть настройки сразу на нужном разделе.
    var onOpenSettingsTab: ((SettingsSelection.Tab) -> Void)?
    /// Залп конфетти из чёлки. Окном залпа владеет `AppDelegate`.
    var onCelebrate: (() -> Void)?
    /// Показать описание выпуска. Окном знакомства владеет `AppDelegate` —
    /// контроллер выреза о нём не знает и знать не должен.
    var onOpenReleaseNotes: (() -> Void)?

    private let settings: Settings
    private let state = NotchState()

    private let host = NotchWindowHost()
    /// Кот в чёлке: изредка разыгрывает сценку, пока вырезу нечего показывать.
    let critter = NotchCritter()
    /// Погодные сценки под чёлкой при смене погоды.
    let weatherScenes = WeatherScenePlayer()
    /// Напоминания о перерыве, воде и разминке.
    private lazy var breaks = BreakReminders(settings: settings)
    /// Какой экран у острова и где стоят отражения.
    private let screens = NotchScreens()
    private let router: OverlayRouter
    private let input: NotchInput
    private let purr: PurrEffects
    private let chime = ChimePlayer()

    private var swipeResetTimer: Timer?
    /// Когда человек переключал трек свайпом. Плашка новой песни после этого
    /// не нужна: полоса со стрелкой уже показала, что переключилось.
    /// Медиаклавиши сюда нарочно не входят — после ⏮ ⏭ на клавиатуре
    /// плашка нужна (просьба пользователя): чёлка в это время ничего не показала.
    private var lastManualSkipAt = Date.distantPast
    /// Раз в несколько часов записи сверяются со сроком хранения.
    private var retentionTimer: Timer?
    private var retentionObservation: AnyCancellable?
    /// Выключатели входящих и звонков — чтобы службы включались
    /// из настроек сразу, а не со следующего запуска приложения.
    private var sourcesObservation: AnyCancellable?
    private var inboxWasEnabled = false
    private var callsWereEnabled = false
    /// Срок, по которому чистили последний раз: настройки меняются часто,
    /// а чистить по каждой смене незачем.
    private var lastRetentionDays: Int?
    private var calendarObservation: AnyCancellable?
    private var plashkaSwipeObservation: AnyCancellable?
    private var thingsObservation: AnyCancellable?
    /// Открыт ли главный экран с плиткой нагрузки — от этого зависит опрос.
    private var monitorObservation: AnyCancellable?
    /// Следит за набором вопроса: подсветка действий гаснет с первой буквой.
    private var questionObservation: AnyCancellable?
    /// Метка сводок меняет размер свёрнутой чёлки — окно обязано узнать.
    private var feedsObservation: AnyCancellable?
    /// Ход обновления — для проверки, запущенной из меню.
    private var updateObservation: AnyCancellable?
    /// Проверку запустил человек из меню: каждый её шаг показывается в чёлке.
    /// Фоновые проверки остаются тихими — сообщает только готовое обновление.
    private var isReportingUpdate = false

    /// Плашку полки убрали крестиком. Держится до следующего файла:
    /// человек уже знает, что на полке лежит.
    private var shelfChipDismissed = false

    /// На сколько точек зона приёма спускается ниже чёлки.
    ///
    /// Не запас на промах, а обход системного жеста: курсор, задержанный
    /// у верхней кромки во время перетаскивания, открывает Mission Control.
    /// Отменить жест нечем, поэтому файл принимается заметно ниже кромки —
    /// вести к самому краю не нужно вовсе.
    ///
    /// Раньше за эту полосу платили нажатиями: окно, принимающее файлы,
    /// не может быть прозрачным для мыши, и 185×128 точек под чёлкой
    /// не нажимались никогда. Теперь окно оживает только на время
    /// перетаскивания, и платы больше нет.
    private static let dropStripReach: CGFloat = 96

    init(settings: Settings = .shared) {
        self.settings = settings
        wake = WakeGuard(settings: settings)
        router = OverlayRouter(state: state, host: host)
        input = NotchInput(state: state, settings: settings, host: host)
        purr = PurrEffects(state: state)
    }

    func start() {
        notes.start()
        installShelf()
        installHost()
        installInput()
        // Окно строится после того, как хост узнал, из чего собирать вёрстку.
        placeScreens(force: true)
        connectSources()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        installDormancy()
        installPowerSaving()
    }

    func stop() {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
        input.stop()
        swipeResetTimer?.invalidate()
        swipeResetTimer = nil
        retentionTimer?.invalidate()
        retentionTimer = nil
        critter.stop()
        breaks.stop()
        weatherScenes.stop()
        purr.shutdown()
        chime.shutdown()
        TimerDialGrip.shared.shutdown()
        voiceHotKey.stop()
        voice.shutdown()
        // Экран отпускаем явно: система сделала бы это и сама вместе
        // с процессом, но полагаться на это, когда выключение штатное,
        // незачем.
        agentWork.stop()
        wake.releaseLidNow()
        wake.disable()
        keyboardLock.unlock()
        HotKeyCenter.shared.stop()
        battery.stop()
        systemEvents.stop()
        music.stop()
        calendar.stop()
        things.stop()
        privacy.stop()
        clipboard.stop()
        weather.stop()
        timer.stop()
        monitor.stop()
        updates.stop()
        digest.stop()
        siteWatch.stop()
        alerts.stop()
        calendarObservation = nil
        thingsObservation = nil
        shelfConversionTask?.cancel()
        shelfDrop.hide()
        host.hide()
    }

    @objc private func screensChanged() {
        // Пока экран заблокирован, система отдаёт экраны экрана блокировки:
        // по ним остров встал бы не на место и так и остался бы там
        // после входа. Расставим заново при разблокировке.
        guard !screenLocked else { return }
        placeScreens(force: true)
    }

    // MARK: - Энергосбережение

    private var powerObservation: AnyCancellable?
    /// Плашка о включении показана в этом сеансе: второй раз она уже
    /// не новость, а назойливость — режим от аккумулятора включается
    /// с каждым выдернутым проводом.
    private var powerNoticeShown = false

    /// Вход в энергосбережение виден плашкой: иначе замерший кот
    /// и отложенная сводка выглядели бы поломкой. Выход — отложенное
    /// (сводка, слежка, связи заметок) идёт сразу, а не ждёт следующего
    /// тика (`ENERGY.md`, раздел 2).
    private func installPowerSaving() {
        powerObservation = PowerPreference.shared.$saving
            .dropFirst()
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] saving in
                guard let self else { return }
                if saving {
                    guard !powerNoticeShown else { return }
                    powerNoticeShown = true
                    activities.present(.command(text: t("Включено энергосбережение"), state: .done))
                } else {
                    digest.tick()
                    siteWatch.tick()
                    linker.resume()
                }
            }
    }

    // MARK: - Сон экранов и неактивный сеанс

    /// Экраны спят или сеанс ушёл другому пользователю: вырез никто
    /// не видит, и опросы, которые служат только глазу и руке, стоят
    /// (`ENERGY.md`, О7). Напоминания, таймер, звонки и перерывы не трогаем —
    /// их срок идёт и во сне.
    private var screensAsleep = false
    private var sessionInactive = false
    /// Экран заблокирован. Остров либо над экраном блокировки
    /// (`lockScreenShown`), либо убран.
    private var screenLocked = false
    /// Вырез показан над экраном блокировки: погода, заряд, музыка.
    private var lockScreenShown = false
    private var isDormant = false
    private var isInputPaused = false

    private func installDormancy() {
        let center = NSWorkspace.shared.notificationCenter
        let names: [(Notification.Name, Selector)] = [
            (NSWorkspace.screensDidSleepNotification, #selector(screensSlept)),
            (NSWorkspace.screensDidWakeNotification, #selector(screensWoke)),
            (NSWorkspace.sessionDidResignActiveNotification, #selector(sessionResigned)),
            (NSWorkspace.sessionDidBecomeActiveNotification, #selector(sessionReturned)),
        ]
        for (name, selector) in names {
            center.addObserver(self, selector: selector, name: name, object: nil)
        }
        // Блокировка экрана не усыпляет его и не отдаёт сеанс: о ней
        // говорят только эти два общесистемных уведомления.
        let distributed = DistributedNotificationCenter.default()
        distributed.addObserver(self, selector: #selector(screenDidLock),
                                name: .init("com.apple.screenIsLocked"), object: nil)
        distributed.addObserver(self, selector: #selector(screenDidUnlock),
                                name: .init("com.apple.screenIsUnlocked"), object: nil)
    }

    @objc private func screenDidLock() {
        guard !screenLocked else { return }
        screenLocked = true
        if state.isHovered { setHovered(false) }
        collapsePanel()
        critter.cancel()
        lockScreenShown = settings.lockScreenEnabled && host.attachToLockScreen()
        if !lockScreenShown { host.orderOutAll() }
        DebugLog.write(lockScreenShown
            ? "экран заблокирован: остров над экраном блокировки"
            : "экран заблокирован: остров убран")
        updateDormancy()
    }

    @objc private func screenDidUnlock() {
        guard screenLocked else { return }
        screenLocked = false
        // Из пространства экрана блокировки окно обратно не вернуть —
        // собираем заново.
        if lockScreenShown { host.hide() }
        lockScreenShown = false
        DebugLog.write("экран разблокирован: остров на место")
        updateDormancy()
        // Заново и по свежим экранам: за время блокировки они могли
        // смениться, а уведомление об этом было пропущено нарочно.
        placeScreens(force: true)
    }

    /// Отладка: блокировка без блокировки — снять её из сессии нельзя.
    func debugScreenLock(_ locked: Bool) {
        locked ? screenDidLock() : screenDidUnlock()
    }

    @objc private func screensSlept() { screensAsleep = true; updateDormancy() }
    @objc private func screensWoke() { screensAsleep = false; updateDormancy() }
    @objc private func sessionResigned() { sessionInactive = true; updateDormancy() }
    @objc private func sessionReturned() { sessionInactive = false; updateDormancy() }

    /// Отладка: сон экранов без того, чтобы гасить их по-настоящему.
    func debugScreensSleep(_ asleep: Bool) {
        asleep ? screensSlept() : screensWoke()
    }

    private func updateDormancy() {
        let dormant = screensAsleep || sessionInactive || screenLocked
        // Над экраном блокировки мышь нужна: музыкой управляют наведением.
        let inputPaused = screensAsleep || sessionInactive || (screenLocked && !lockScreenShown)
        if inputPaused != isInputPaused {
            isInputPaused = inputPaused
            inputPaused ? input.pausePolling() : input.resumePolling()
        }
        guard dormant != isDormant else { return }
        isDormant = dormant
        if dormant {
            clipboard.pause()
            privacy.stop()
            systemEvents.stop()
            activities.removeSystemNotices { _ in true }
        } else {
            clipboard.resume()
            privacy.start()
            systemEvents.start()
        }
        DebugLog.write(dormant ? "сон: опросы остановлены" : "сон: опросы возобновлены")
    }

    /// Поставить остров на нужный экран — по режиму из настроек.
    ///
    /// Режим читается на каждом тике: смену в настройках `NotchScreens`
    /// замечает сам и пересобирает окна, отдельной подписки не нужно.
    private func placeScreens(force: Bool = false) {
        guard !screenLocked else { return }
        screens.place(
            mode: settings.notchScreenMode,
            preferred: settings.notchHomeScreen,
            host: host,
            isBusy: state.overlay != nil || state.isPinnedOpen || state.isHovered
                || ring.isOpen || voice.phase != nil || state.isDraggingOut,
            force: force
        )
    }

    /// Экран, на котором сейчас стоит остров.
    var notchScreen: NSScreen? { host.geometry?.screen }

    // MARK: - Сборка узлов

    private func installHost() {
        host.makeRoot = { [weak self] metrics, id in self?.makeRootView(metrics: metrics, displayID: id) }
        host.contentSize = { [weak self] metrics, id in self?.snapshot(for: id).size(metrics: metrics) ?? .zero }
        host.onActivate = { [weak self] id in self?.state.activeDisplay = id }
        host.onRightClick = { [weak self] in self?.openRingMenu() }
        host.onRebuild = { [weak self] geometry, metrics in
            self?.rebuildShelfDrop(geometry: geometry, metrics: metrics)
        }
        router.onChange = { [weak self] overlay in self?.applyOverlay(overlay) }
        router.onCursorExit = { [weak self] in self?.collapseAfterOverlay() }
    }

    private func installInput() {
        input.onHoverChanged = { [weak self] hovered in self?.setHovered(hovered) }
        input.onExpand = { [weak self] in self?.expandPanel() }
        input.onCollapse = { [weak self] in self?.collapsePanel() }
        input.onSwipe = { [weak self] direction in self?.performSwipe(direction) }
        input.allowsTrackSwipeWithoutHover = { [weak self] in
            guard let self else { return false }
            // Жест, начатый над плашкой, доводится до конца: с первой трети
            // плашку сменяет полоса у чёлки, и курсор оказывается не над ней.
            if self.state.swipeOverPlashka { return true }
            guard case .trackChanged? = self.activities.current?.kind else { return false }
            return self.notchSnapshot.presentation == .activity && self.host.visibleRectContainsCursor
        }
        input.activityForDismissal = { [weak self] in
            guard let self, self.activities.current != nil else { return nil }
            let snapshot = self.notchSnapshot
            guard snapshot.presentation == .activity, self.host.visibleRectContainsCursor else { return nil }
            return snapshot.content.activity?.id
        }
        input.onDismissActivity = { [weak self] id in
            guard let self, let activity = self.activities.current, activity.id == id else { return }
            self.dismissActivity(activity)
        }
        input.onOverlayHover = { [weak self] location in self?.router.updateHover(at: location) }
        input.onDismissOverlay = { [weak self] cause in self?.dismissOverlay(cause) }
        input.onOverlayKey = { [weak self] event in self?.handleOverlayKey(event) ?? false }
        // Прозрачность окна пересчитывается на каждом движении курсора,
        // а не только в тике опроса: между тиками десятая доля секунды,
        // и быстрый бросок к полоске с нажатием в неё не уложился бы.
        input.onCursorMoved = { [weak self] in
            // Сеанс перетаскивания заводится чуть позже, чем курсор тронулся:
            // зона приёма ждёт его на каждом движении.
            if let self, self.input.isDragging { self.shelfDrop.isArmed = self.input.isDraggingData }
            self?.withFrozenSnapshot {
                self?.updateWindowInteractivity()
                self?.holdActivityUnderCursor()
            }
            self?.updateCritterGaze()
            self?.updateWindowSlot()
        }
        // Зона приёма файлов оживает только пока что-то тащат: в покое она
        // прозрачна для мыши и не ест нажатия по тому, что под чёлкой.
        // Оживает только когда тащат данные, а не окно и не выделение: см.
        // `NotchInput.isDraggingData`. Гаснет — вместе с перетаскиванием.
        input.onDragChanged = { [weak self] dragging in
            guard let self else { return }
            self.shelfDrop.isArmed = dragging && self.input.isDraggingData
        }
        input.onPrimaryDown = { [weak self] point in self?.beginWindowDrag(at: point) }
        input.onPrimaryUp = { [weak self] point in self?.finishWindowSnap(at: point) }
        input.onPrimaryDrag = { [weak self] point in
            self?.updateWindowSnap(at: point)
        }
        // То, что пересчитывается по времени, а не по событию.
        input.onTick = { [weak self] in
            self?.updateWindowSnap()
            self?.keepWaitingActivities()
            self?.checkCountdownReached()
            self?.placeScreens()
            self?.interruptCritterIfBusy()
            self?.updateWeatherScene()
            self?.updateCountdown()
            // Обе проверки только читают снимок — после всех правок
            // состояния выше, поэтому один снимок на двоих.
            self?.withFrozenSnapshot {
                self?.host.updateInteractiveRect()
                // Проверка нажатий тоже пересчитывается по времени: таймер
                // запускают из панели, а гаснет он сам, и ловить оба края
                // отдельными вызовами — верный способ однажды забыть.
                self?.updateWindowInteractivity()
            }
        }
        input.onPettingStart = { [weak self] in
            DebugLog.write("вырез гладят — мурчим")
            self?.purr.start()
        }
        input.onPettingStop = { [weak self] in
            DebugLog.write("гладить перестали")
            self?.purr.stop()
        }
        input.onQuickRingOpen = { [weak self] in self?.openQuickRing() }
        input.onQuickRingMove = { [weak self] point in
            guard let self, !self.debugRingFrozen else { return }
            let count = HubEntry.ringCases(self.settings).count
            // Удержание выбирает направлением руки, щелчок — попаданием:
            // см. `QuickRingLayout.circleIndex`.
            let picked = self.ring.isSticky
                ? QuickRingLayout.circleIndex(at: point, count: count)
                : QuickRingLayout.index(at: point, count: count)
            // Толчок трекпада на каждом новом кружке: рука ведёт кольцо,
            // не глядя прямо на него, и подтверждение нужно ей, а не глазу.
            if picked != nil, picked != self.ring.highlighted { Haptics.tap(.alignment) }
            self.ring.move(to: picked)
            // Над кружком окно ловит мышь, мимо — пропускает насквозь.
            // Пересчёт здесь, а не по движению курсора: то приходит раньше,
            // чем подсветка успела смениться.
            if self.ring.isSticky { self.updateWindowInteractivity() }
        }
        input.onQuickRingClose = { [weak self] in self?.closeQuickRing() }
        input.start()
    }

    // MARK: - Источники событий

    private func connectSources() {
        battery.onEvent = { [weak self] kind in
            self?.activities.present(kind)
        }
        battery.start()
        systemEvents.onEvent = { [weak self] notice in self?.activities.present(.systemNotice(notice)) }
        systemEvents.onVolumeUnmount = { [weak self] url in
            self?.activities.removeSystemNotices { notice in
                guard case let .disk(volume) = notice else { return false }
                return volume.url.standardizedFileURL == url.standardizedFileURL
            }
        }
        systemEvents.start()
        agentWork.onWorking = { [weak self] working in
            guard let self else { return }
            self.wake.setAutomaticWork(working && self.settings.caffeineEnabled && self.settings.autoCaffeineForAI)
        }
        agentWork.onNotice = { [weak self] notice in
            guard let self, self.settings.agentWorkNotices else { return }
            self.activities.present(.systemNotice(.agent(notice)))
        }
        syncAgentWork()

        music.onTrackChanged = { [weak self] track in
            guard let self, self.settings.showTrackChanges else { return }
            // Плашки нет, если трек переключили свайпом (полоса со стрелкой
            // уже показала) или в самом плеере на переднем плане (его и видно).
            // Сам сменившийся трек и клавиши ⏮ ⏭ — с плашкой.
            if Self.isManualTrackChange(
                lastSkipAt: self.lastManualSkipAt,
                player: track.bundleIdentifier,
                frontmost: NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            ) {
                DebugLog.write("музыка: трек переключили вручную — без плашки")
                return
            }
            self.activities.present(.trackChanged)
        }

        if settings.musicEnabled {
            music.start()
        }
        TrackLike.shared.start(music: music)

        commands.onOutcome = { [weak self] outcome in
            switch outcome {
            case let .running(title):
                self?.activities.present(.command(text: title + "…", state: .running))
            case let .done(text):
                self?.activities.present(.command(text: text, state: .done))
            case let .failed(text):
                self?.activities.present(.command(text: text, state: .failed))
            }
        }
        commands.onAssistantPrompt = { [weak self] title, prompt, model in
            self?.openAssistant(title: title, prompt: prompt, model: model)
        }
        commands.onSaveToNotes = { [weak self] text in
            self?.saveTextToNotes(text, origin: .selection, done: t("Записано в заметки"))
        }
        installWritingHelp()
        installWindowSwitcher()
        installHotKeys()
        installVoice()

        alerts.onAlert = { [weak self] item, minutes in
            // Напоминание и встреча приходят одной дорогой, а плашки у них
            // разные: у напоминания есть «готово» и «через 15 минут», а
            // у встречи — «подключиться». Отмечать выполненной встречу
            // нечем, откладывать её — тем более.
            //
            // Отвечать можно только напоминаниям из «Напоминаний»: дела
            // Things приходят из их базы и правятся только в самом Things.
            if item.source == .reminder {
                self?.activities.present(.reminderDue(item: item))
            } else {
                self?.activities.present(.meeting(item: item, minutesBefore: minutes))
            }
        }
        alerts.start()

        // Планировщик и обратный отсчёт питаются одним и тем же списком.
        plashkaSwipeObservation = state.$swipeOverPlashka.removeDuplicates().sink { [weak self] _ in
            DispatchQueue.main.async { self?.updateWindowInteractivity() }
        }
        calendarObservation = calendar.$upcoming.sink { [weak self] items in
            self?.refreshSchedule(calendarItems: items)
            self?.updateCountdown(from: items)
        }
        // Задачи Things с назначенным временем тоже должны предупреждать.
        thingsObservation = things.$tasks.sink { [weak self] _ in
            self?.refreshSchedule()
        }
        // Нагрузку опрашивают и панель, и плитка главного экрана. Решение
        // одно на обоих — иначе закрытие одной гасило бы опрос у другой.
        // Значения берутся из самих публикаций: `@Published` сообщает до того,
        // как свойство поменялось, и чтение из `state` дало бы прежнее.
        monitorObservation = state.$overlay
            .combineLatest(state.$isPinnedOpen, settings.objectWillChange.map { _ in () }.prepend(()))
            .receive(on: RunLoop.main)
            .sink { [weak self] overlay, isPinnedOpen, _ in
                self?.updateMonitorPolling(overlay: overlay, isPinnedOpen: isPinnedOpen)
            }
        // Начали печатать — подсветка с действий снимается. Её ставит само
        // приложение, когда ответ дописан, и оставлять её поверх набранного
        // значит обещать Enter не тому: обведённой стоит «Скопировать»,
        // а уйдёт вопрос. Enter и так отдаётся вопросу, но обещание на экране
        // должно совпадать с делом.
        questionObservation = draft.$question.sink { [weak self] text in
            guard let self else { return }
            // Список «@» — про то, что набирают прямо сейчас, поэтому он
            // пересобирается на каждое изменение, включая опустевшее поле.
            self.refreshMentions(for: text)
            // Список инструментов — там же и по тому же поводу. Одновременно
            // им не бывать: «/» ловится только в начале вопроса, а «@» —
            // в его хвосте.
            self.refreshSlash(for: text)
            guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            guard self.assistant.highlightedAnswerAction != nil else { return }
            self.assistant.highlightedAnswerAction = nil
            NotchHintTracker.shared.focus(nil)
        }
        clipboard.onCopy = { [weak self] entry in
            guard let self, self.settings.clipboardShowsChip else { return }
            // Пока история открыта, плашка не нужна: список и так обновился
            // на глазах, а всплыла бы она уже после закрытия панели.
            guard self.state.overlay == nil else { return }
            self.activities.present(.clipboard(entry: entry))
            self.updateWindowInteractivity()
        }

        timer.onFinished = { [weak self] phase in
            guard let self else { return }
            // Виброотклик тут не украшение: вырез мог быть свёрнут, а звука
            // у приложения нет — толчок единственное, что заметно, если
            // человек смотрит в другое окно.
            Haptics.tap(.levelChange)
            if self.settings.timerSoundEnabled { self.chime.play() }
            // Сколько минут отзвонило — запоминаем **здесь**: следом служба
            // сама переведёт таймер в следующую фазу помидора, и к моменту
            // нажатия «Повторить» прежней длительности уже не узнать.
            self.finishedTimerMinutes = max(1, Int(self.timer.duration / 60))
            self.activities.present(.timer(
                text: phase == .rest ? t("Перерыв окончен") : t("Время вышло")
            ))
            self.updateWindowInteractivity()
        }

        // Плашка смены трека данных не несёт — читает их живьём. Диктору
        // текст нужен ровно тогда же, поэтому и он берётся отсюда.
        activities.nowPlaying = { [weak self] in self?.music.nowPlaying }

        // Срок удержания экрана вышел — говорим об этом плашкой. Молча
        // отпустить экран значило бы оставить человека гадать, почему тот
        // вдруг снова гаснет.
        wake.onLidRefused = { [weak self] in
            self?.activities.present(.command(text: t("Без пароля Mac уснёт при закрытой крышке"), state: .failed))
        }
        LidSleep.recoverIfNeeded()
        wake.onExpired = { [weak self] in
            self?.activities.present(.caffeine(change: .expired))
        }

        // Срок блокировки вышел — панель с отсчётом больше не нужна.
        keyboardLock.onExpired = { [weak self] in
            guard let self else { return }
            if self.state.overlay == .keyboardLock { self.router.close() }
            Haptics.tap(.levelChange)
        }

        weather.onAlert = { [weak self] text, symbol in
            self?.activities.present(.weather(text: text, symbol: symbol))
        }
        // Сценка встаёт в очередь и на ближайшем тике играет вместе
        // с плашкой о погоде, капая из-под её края.
        weather.onSceneChange = { [weak self] scene in
            guard let self, self.settings.weatherScenesEnabled else { return }
            self.weatherScenes.queue(scene)
            // Спросить на ближайшем тике, а не через две секунды: плашка
            // уже раскрывается, и сценке надо начаться вместе с ней.
            self.weatherSceneCheckedAt = .distantPast
        }
        // Прогноз недели — только соседу, и только если он есть.
        if TrudaybookFeed.isInstalled {
            weather.onCoordinates = { [weak self] latitude, longitude in
                self?.weekForecast.coordinatesChanged(latitude: latitude, longitude: longitude)
            }
        }
        weather.start()

        // Присланное снаружи и входящий звонок — два новых источника плашек,
        // и оба выключены по умолчанию: один пускает в вырез чужое
        // содержимое, второму нужен Универсальный доступ.
        inbox.onNotice = { [weak self] notice in self?.present(notice) }
        inbox.start()

        // Соседство с Trudaybook: его сводка для плитки «Почта» и шкалы дня,
        // наш фокус — для его тишины. Без Trudaybook сводку не ждём вовсе.
        if TrudaybookFeed.isInstalled {
            TrudaybookFeed.shared.start()
            dayNotes.start()
        }
        focusBeacon.start()

        calls.onCall = { [weak self] invite in
            self?.activities.present(.incomingCall(invite))
        }
        calls.onEnded = { [weak self] in
            guard case .incomingCall? = self?.activities.current?.kind else { return }
            self?.activities.dismiss()
        }
        calls.start()
        inboxWasEnabled = settings.inboxEnabled
        callsWereEnabled = settings.callsEnabled
        // Службы запускаются при старте, а выключатель в настройках без этой
        // подписки не делал ничего до перезапуска приложения. Поймано на
        // живом звонке: человек позвонил себе — плашка не вышла, потому что
        // «Входящие звонки» включались уже после запуска.
        //
        // Сравнение с прошлым значением, а не с состоянием службы: без
        // Универсального доступа звонки не стартуют, и на каждую правку
        // любой настройки служба пыталась бы снова и писала бы отказ в журнал.
        sourcesObservation = settings.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.syncSources() }

        // Плашка показывается один раз за запуск и только на готовом
        // к установке: загрузка тихая по замыслу, а отказы человек увидит
        // в настройках, когда сам туда придёт.
        updates.onReady = { [weak self] release in
            self?.activities.present(.update(version: release.version.text))
        }
        updates.start()
        updateObservation = updates.$state
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in self?.reportManualUpdate(state) }

        digest.onReady = { [weak self] ready in
            self?.activities.present(.digestReady(entries: ready.entryCount))
        }
        siteWatch.onChange = { [weak self] watch, change in
            guard let self, let url = watch.pageURL else { return }
            Haptics.tap(.levelChange)
            self.activities.present(.siteChanged(name: watch.displayName, text: change.text, url: url))
        }
        feedsObservation = digest.$hasUnseen.map { _ in () }
            .merge(with: siteWatch.$states.map { _ in () })
            .receive(on: RunLoop.main)
            .sink { [weak self] in
                self?.updateWindowInteractivity()
                self?.host.updateInteractiveRect()
            }
        digest.start()
        siteWatch.start()

        calendar.start()
        things.start()
        privacy.localMicrophoneActive = { [weak self] in
            guard let self else { return false }
            return self.recorder.phase.isRecording || self.voice.listener.isListening || self.dictation.isListening
        }
        privacy.start()
        clipboard.start()

        obsidian.onNotesChanged = { [weak self] in
            self?.notes.refresh()
            // Сверка могла привезти правки из хранилища — у изменившихся
            // заметок вектор смысла устарел.
            self?.linker.refreshAll()
        }
        obsidian.start()

        notes.onSaved = { [weak self] id in self?.linker.enqueue(id: id) }
        installAudioRetention()
        critter.onDue = { [weak self] in self?.critterDue() }
        critter.frequency = { [weak self] in self?.settings.critterFrequency ?? .normal }
        critter.start()
        breaks.onDue = { [weak self] kind in self?.remindBreak(kind) ?? false }
        breaks.start()

        // Заметка из записи готова — показать её так же, как показывают
        // сохранённое выделение: плашкой, если панель закрыта, и вспышкой
        // внутри панели, если открыта.
        recorder.onNote = { [weak self] note, warning in
            self?.announceRecording(note, warning: warning)
        }
        recorder.onFailure = { [weak self] reason in
            self?.announce(reason)
        }
        linker.writeToVault = { [weak self] id, rows in
            self?.obsidian.writeLinks(NoteLinker.vaultLines(rows), forNote: id)
        }
    }

    /// Планировщик получает и встречи, и задачи Things: для него это
    /// однородный список записей со временем.
    private func refreshSchedule(calendarItems: [CalendarItem]? = nil) {
        let items = (calendarItems ?? calendar.upcoming) + things.reminders
        alerts.update(items: items)
    }

    /// Обратный отсчёт показываем, пока встреча близко, но ещё не началась.
    private func updateCountdown(from items: [CalendarItem]? = nil) {
        let source = items ?? calendar.upcoming
        guard settings.showCountdown, settings.calendarEnabled else {
            if state.chipItem != nil { state.chipItem = nil }
            return
        }

        let window = settings.countdownWindowMinutes
        let now = Date()
        let candidate = source.first { item in
            guard !item.isAllDay else { return false }
            let minutes = item.minutesUntilStart(from: now)
            return minutes <= window && minutes >= 0
        }
        guard candidate != state.chipItem else { return }
        state.chipItem = candidate
    }

    // MARK: - Быстрые команды

    /// Сочетания задаются пользователем, поэтому набор пересобирается после
    /// каждой правки настроек. Включённость всё равно проверяется в момент
    /// нажатия — так галка действует сразу, без перерегистрации.
    func installHotKeys() {
        HotKeyCenter.shared.unregisterAll()
        // Жест голоса — тоже вызов, и настраивают его в том же окне.
        // Пересобирать его отдельно значило бы однажды забыть.
        installVoiceHotKey()

        // Единственный вход в разговор с моделью: захватить выделенное
        // и открыть панель. Не переключателем, как накладки: нажатие при
        // открытой панели означает «я выделил другое», и захват обязан
        // обновиться, а не свернуть панель вместе с уже набранным вопросом.
        if let capture = settings.assistantHotKey {
            HotKeyCenter.shared.register(capture, name: "захват выделенного") { [weak self] in
                self?.captureAndAsk()
            }
        }

        if settings.clipboardEnabled, let clipboardKey = settings.clipboardHotKey {
            HotKeyCenter.shared.register(clipboardKey, name: "история буфера") { [weak self] in
                self?.toggleClipboard()
            }
        }

        if settings.monitorEnabled, let monitorKey = settings.monitorHotKey {
            HotKeyCenter.shared.register(monitorKey, name: "нагрузка") { [weak self] in
                self?.toggleMonitor()
            }
        }

        if settings.digestEnabled || settings.siteWatchEnabled, let feedsKey = settings.feedsHotKey {
            HotKeyCenter.shared.register(feedsKey, name: "сводки") { [weak self] in
                self?.toggleFeeds()
            }
        }

        if settings.calendarEnabled, let calendarKey = settings.calendarHotKey {
            HotKeyCenter.shared.register(calendarKey, name: "календарь") { [weak self] in
                self?.toggleCalendar()
            }
        }

        if settings.timerEnabled, let timerKey = settings.timerHotKey {
            HotKeyCenter.shared.register(timerKey, name: "таймер") { [weak self] in
                self?.toggleTimer()
            }
        }

        if settings.shelfEnabled, let shelfKey = settings.shelfHotKey {
            HotKeyCenter.shared.register(shelfKey, name: "полка") { [weak self] in
                self?.toggleShelf()
            }
        }

        // Основная панель. Переключателем, как и накладки: нажали при
        // раскрытой — свернулась.
        if let expandedKey = settings.expandedHotKey {
            HotKeyCenter.shared.register(expandedKey, name: "основная панель") { [weak self] in
                self?.toggleExpanded()
            }
        }

        // Создание заметки. Плитки в меню функций у заметок нет: они часть
        // разговора с моделью, и второй способ записать — клавиша.
        if settings.notesEnabled, let notesKey = settings.notesHotKey {
            HotKeyCenter.shared.register(notesKey, name: "новая заметка") { [weak self] in
                self?.toggleNoteComposer()
            }
        }

        // Выделенное — сразу в заметки, ничего не открывая. Отдельно
        // от предыдущего: там открывают пустое поле, чтобы набрать, здесь
        // записывают уже написанное и остаются в своём окне.
        if settings.notesEnabled, let selectionKey = settings.noteSelectionHotKey {
            HotKeyCenter.shared.register(selectionKey, name: "выделенное в заметки") { [weak self] in
                self?.saveSelectionToNotes()
            }
        }

        // Голос сочетанием — только если человек выбрал в списке «Своё
        // сочетание». Иначе вызов идёт жестом, и занимать ещё и букву
        // за человека нельзя.
        if settings.voiceEnabled, settings.voiceTrigger == .hotKey,
           let voiceKey = settings.voiceHotKey {
            HotKeyCenter.shared.register(voiceKey, name: "голос") { [weak self] in
                self?.toggleVoice()
            }
        }

        // Аудиозаметка. Одна клавиша на начать и закончить: пока идёт
        // запись, других дел у неё нет, а искать вторую клавишу ради
        // остановки — лишняя работа памяти.
        if settings.notesEnabled, settings.recordEnabled, let recordKey = settings.recordHotKey {
            HotKeyCenter.shared.register(recordKey, name: "аудиозаметка") { [weak self] in
                self?.recorder.toggleNote()
            }
        }

        // У телесуфлера выключателя нет: он ничего не делает, пока окно
        // закрыто, и выключать в нём нечего.
        if let teleprompterKey = settings.teleprompterHotKey {
            HotKeyCenter.shared.register(teleprompterKey, name: "телесуфлер") { [weak self] in
                self?.toggleTeleprompter()
            }
        }

        // Номерные строки истории. Клавиша работает и когда панель закрыта:
        // смысл в том и есть — вставить позавчерашнее, не открывая ничего.
        if settings.clipboardEnabled, let mask = settings.clipboardSlotModifiers.carbonMask {
            for index in 0..<ClipboardService.hotSlotCount {
                guard let spec = HotKeySpec.clipboardSlot(index, modifiers: mask) else { continue }
                HotKeyCenter.shared.register(spec, name: "буфер \(index + 1)") { [weak self] in
                    guard let self, let entry = self.clipboard.entry(atSlot: index) else { return }
                    self.useClipboard(entry)
                }
            }
        }

        for command in settings.quickCommands {
            guard let shortcut = command.hotKey else { continue }
            let id = command.id
            HotKeyCenter.shared.register(shortcut, name: "слот \(id + 1)") { [weak self] in
                guard let self else { return }
                // Открытая история буфера забирает цифры себе.
                if self.pasteFromOpenClipboard(key: shortcut.keyCode) { return }
                guard self.settings.quickCommandsEnabled else { return }
                guard let current = self.settings.quickCommands.first(where: { $0.id == id })
                else { return }
                // При открытой панели команда берёт захваченное, а не читает
                // выделение заново: фокус уже у выреза, и в чужом окне
                // выделения больше нет. Клавиша и строка списка обязаны
                // делать одно и то же — иначе одна и та же команда работала
                // бы по-разному в зависимости от того, чем её позвали.
                if self.state.overlay == .assistant {
                    self.runCommandFromPanel(current)
                } else {
                    self.run(current)
                }
            }
        }

        // Цифры своего семейства, никем не занятые. Пока история открыта,
        // они тоже её строки: иначе ⌃⌥7 молчал бы там, где ⌃⌥1 вставляет,
        // и правило «цифра — это строка списка» перестало бы быть правилом.
        if settings.clipboardEnabled {
            let taken = Set(settings.quickCommands.compactMap(\.hotKey))
            for index in 0..<ClipboardService.hotSlotCount {
                guard let spec = HotKeySpec.ownDigit(index),
                      !taken.contains(spec),
                      spec.modifiers != settings.clipboardSlotModifiers.carbonMask
                else { continue }
                HotKeyCenter.shared.register(spec, name: "буфер \(index + 1) в панели") { [weak self] in
                    self?.pasteFromOpenClipboard(key: spec.keyCode)
                }
            }
        }
    }

    /// Вставка строки истории цифрой, пока список истории на экране.
    /// Возвращает, забрала ли история это нажатие себе.
    ///
    /// Ряд ⌃⌥1 … ⌃⌥9 поделен между слотами быстрых команд и строками буфера,
    /// и развести их по разным сочетаниям некуда: ⌃⌥ — единственная пара,
    /// которую не занимает ни система, ни привычные приложения. Разводит их
    /// состояние экрана: пока список открыт, человек считает строки глазами,
    /// и цифра означает строку списка, а не слот команды. Раньше здесь молча
    /// срабатывала команда — история закрывалась, и вместо вставки уходил
    /// запрос к модели.
    @discardableResult
    private func pasteFromOpenClipboard(key keyCode: UInt32) -> Bool {
        guard state.overlay == .clipboard,
              settings.clipboardEnabled,
              let index = HotKeySpec.digitIndex(keyCode),
              let entry = clipboard.entry(atSlot: index)
        else { return false }
        useClipboard(entry)
        return true
    }

    /// Проверка кодировки на коротком запросе: логируем и то, что отправили,
    /// и то, что вернулось, побайтово.
    func debugOllamaEcho() {
        let prompt = "Повтори дословно: Привет, мир"
        DebugLog.write("ollama: шлём «\(prompt)», байт \(prompt.utf8.count)")
        ModelClient().generate(prompt: prompt) { result in
            switch result {
            case let .success(answer):
                DebugLog.write("ollama: ответ «\(answer)»")
                DebugLog.write("ollama: байт \(answer.utf8.count), символов \(answer.count)")
            case let .failure(error):
                DebugLog.write("ollama: ошибка \(error.localizedDescription)")
            }
        }
    }

    func debugRunSlot(_ index: Int) {
        guard let command = settings.quickCommands.first(where: { $0.id == index }) else { return }
        // Через ту же развилку, что и настоящее нажатие: открытая история
        // буфера забирает цифры себе. Иначе этот вход проверял бы не то,
        // что происходит на клавише, — синтетические нажатия до Carbon
        // не доходят, и другого способа увидеть развилку из сессии нет.
        if let key = command.hotKey?.keyCode, pasteFromOpenClipboard(key: key) { return }
        run(command)
    }

    /// Команда по своей горячей клавише — из чужого окна, минуя панель.
    ///
    /// Выделение читается здесь же: панель ещё не открыта, фокус чужой,
    /// и это последний момент, когда выделенное вообще можно взять.
    private func run(_ command: QuickCommand) {
        SelectionReader.read { [weak self] selection in
            self?.commands.run(command, selection: selection ?? "")
        }
    }

    /// Команда из списка в открытой панели.
    ///
    /// Выделение не читается: оно уже захвачено, показано плашкой, и человек
    /// мог его убрать. Спрашивать систему заново значило бы взять не то, что
    /// он видит на экране, — фокус давно у панели, и выделения в чужом окне
    /// больше нет.
    private func runCommandFromPanel(_ command: QuickCommand) {
        assistant.choosingModelFor = nil
        commands.run(command, selection: assistant.captured)
    }

    /// Команда с плитки главного экрана.
    ///
    /// Тем же путём, что и по горячей клавише, а не как из панели: главный
    /// экран фокус не отбирает, передним стоит чужое приложение, и выделение
    /// в нём ещё живо — это последний момент, когда его можно взять.
    /// Захваченного текста у панели здесь нет вовсе: её не открывали.
    ///
    /// Панель с ответом откроется сама: запрос к модели уходит через
    /// `onAssistantPrompt`, и адресатом вставки запомнится то приложение,
    /// из которого текст и взят.
    private func runCommandFromHome(_ command: QuickCommand) {
        DebugLog.write("плитка команд: «\(command.title)»")
        run(command)
    }

    // MARK: - Накладки

    /// Мониторинг опрашивает систему только пока он на экране: иначе
    /// он сам стал бы той нагрузкой, которую показывает. На экране он
    /// двояко — панелью или плиткой открытого главного экрана.
    private func updateMonitorPolling(overlay: NotchState.Overlay?, isPinnedOpen: Bool) {
        let tileVisible = overlay == nil && isPinnedOpen
            && HomeGrid.place(settings.homeWidgets).placements.contains { $0.widget.kind == .monitor }
        overlay == .monitor || tileVisible ? monitor.start() : monitor.stop()
    }

    /// Побочные действия смены накладки. Само решение приняли в `OverlayRouter`,
    /// здесь — только то, что требует служб.
    private func applyOverlay(_ overlay: NotchState.Overlay?) {
        // Переключатель закрыли снаружи — щелчком мимо, другой панелью:
        // ⌘ ещё держат, но выбирать уже не из чего.
        if overlay != .windowSwitcher, WindowSwitcher.shared.isShown { WindowSwitcher.shared.cancel() }
        if overlay != nil {
            Haptics.tap()
            activities.dismiss()
        } else {
            // Панель ушла — напоминание о полке возвращается на её место.
            refreshShelfChip()
        }
        // Список моделей нужен панели разговора: по нему Tab перебирает
        // модель команды. Спрашивался он только из настроек и по нажатию
        // на имя модели — то есть у того, кто ни туда, ни туда не заходил,
        // Tab не делал ничего.
        if overlay == .assistant, settings.ollamaEnabled {
            ModelList.shared.refreshIfNeeded()
        }
        // Открытая панель сводок — и есть «прочитано»: метка в чёлке гаснет.
        if overlay == .feeds {
            digest.markSeen()
            siteWatch.markSeen()
        }
        // Пока полка на экране, зона приёма держится раскрытой: на открытую
        // полку докладывают файлы, и целиться в полоску по чёлке при этом
        // было бы издевательством.
        shelfDrop.isPinnedOpen = overlay == .shelf
        if overlay != .shelf, shelfConversionTask == nil { state.shelfConversion = nil }
        updateWindowInteractivity()
        host.updateInteractiveRect()
    }

    /// Окно ловит мышь, только когда на экране есть во что попадать —
    /// **и только пока курсор над этим находится**.
    ///
    /// Вторая половина правила куплена дорого. Окно, не прозрачное для мыши,
    /// съедает нажатия **во всей своей рамке**, а не только там, где что-то
    /// нарисовано: проверка попаданий в `NotchHostingView` решает лишь, какой
    /// вид внутри получит событие, но наружу, в чужое приложение, его уже
    /// не пустит. Рамка же размером с самую большую панель — 560×388.
    ///
    /// Пока условие было «есть отсчёт до встречи», окно становилось
    /// непрозрачным за полчаса до каждой встречи и оставалось таким всё это
    /// время: прямоугольник 560×388 под чёлкой переставал реагировать
    /// на нажатия целиком. Ровно та же беда, что была у полосы приёма файлов,
    /// и лечится она тем же — не геометрией, а временем.
    ///
    /// Накладка — исключение: она живёт минуты, а не полчаса, и нажатие мимо
    /// её закрывает, то есть съеденный клик там не пропадает зря.
    private func updateWindowInteractivity() {
        // Нарисованное берётся из того же снимка, что и зона нажатий:
        // разойтись им нельзя. Само правило — в `NotchMouseCatch`, оттуда же
        // его проверяет тест.
        host.ignoresMouseEvents = !NotchMouseCatch.catchesMouse(
            hasSomethingDrawn: notchSnapshot.presentation != .collapsed,
            cursorOverVisibleRect: host.visibleRectContainsCursor,
            isDraggingOut: state.isDraggingOut,
            cursorOverRingCircle: ring.isSticky && ring.highlighted != nil,
            isSwipingOverPlashka: state.swipeOverPlashka
        )
    }

    /// Полоска идущего таймера — или её отсутствие. Спрашивают и расчёт
    /// состояния, и проверка нажатий, и разойтись им нельзя.
    private var timerChip: TimerChip? {
        settings.timerEnabled ? timer.chip : nil
    }

    /// Метка сводок — по той же причине одним местом на оба спроса.
    private var feedChip: FeedChip? {
        let news = settings.digestEnabled && digest.hasUnseen
        let sites = settings.siteWatchEnabled && siteWatch.hasUnseen
        return news || sites ? FeedChip(digest: news, sites: sites) : nil
    }

    /// Единственное место, где состояние выреза собирается из служб.
    ///
    /// Спрашивают отсюда оба: и зона нажатий окна, и вёрстка, которой снимок
    /// отдаётся готовым. Раньше вёрстка собирала свой — и списки полей
    /// разошлись: она передавала долю свайпа, здесь её не было, а доля решает,
    /// расходится ли остров вширь. Полоску таймера они брали по-разному тоже:
    /// вёрстка у самой службы, контроллер — с оглядкой на настройку. Значит
    /// при выключенном таймере рисовалось одно, а мерилось другое.
    ///
    /// Урок записан в `NotchResolver`: свести расчёт в один **тип** мало,
    /// тип не мешает построить его дважды. Сводить надо в одно место вызова.
    private var notchSnapshot: NotchSnapshot { frozenSnapshot ?? notchInputs.resolve() }

    /// Снимок, закреплённый на время нескольких проверок подряд.
    ///
    /// Зона нажатий и прозрачность окна спрашивают снимок до четырёх раз
    /// за тик опроса мыши, и каждый раз он собирался заново из тридцати
    /// служб (`ENERGY.md`, О3). Между этими вопросами состояние не меняется —
    /// они только читают, — поэтому снимок считается один раз и раздаётся.
    /// Закрепляется строго на время `withFrozenSnapshot`: вне её любое
    /// изменение состояния видно сразу, как и раньше.
    private var frozenSnapshot: NotchSnapshot?

    private func withFrozenSnapshot(_ body: () -> Void) {
        guard frozenSnapshot == nil else { return body() }
        frozenSnapshot = notchInputs.resolve()
        defer { frozenSnapshot = nil }
        body()
    }

    private var notchInputs: NotchInputs {
        lockScreenShown ? allInputs.lockScreen() : allInputs
    }

    private var allInputs: NotchInputs {
        NotchInputs(
            overlay: state.overlay,
            swipe: state.swipe,
            pendingSwipe: state.pendingSwipe,
            swipeProgress: state.swipeProgress,
            swipeOverPlashka: state.swipeOverPlashka,
            isHovered: state.isHovered,
            isPinnedOpen: state.isPinnedOpen,
            chip: state.chipItem,
            recordingChip: recorder.chip,
            timerChip: timerChip,
            caffeineChip: wake.chip,
            feedChip: feedChip,
            activity: activities.current,
            track: music.nowPlaying,
            previewSelection: state.previewSelection,
            caffeineEndsAt: wake.endsAt,
            // Ближайшие встречи подряд, а не «ближайшее время и следующее»:
            // так было у прежней панели, и плитка высотой в два ряда показывала
            // две встречи при месте под три — третье время отбрасывалось.
            events: Array(calendar.upcoming.prefix(NotchMetrics.maxVisibleEvents)),
            taskCount: things.todayTitles.count,
            privacy: privacy.usages,
            clipboardRows: clipboard.entries.count,
            assistantTranscript: assistant.transcript,
            assistantIsStreaming: assistant.isStreaming,
            assistantQuestion: draft.question,
            assistantMode: draft.mode,
            assistantHasCapture: !assistant.captured.isEmpty,
            assistantCaptureExpanded: assistant.isCaptureExpanded,
            assistantCommandRows: visibleCommands.count,
            // Один слот на два списка — «@» и «/», — и высота у него одна.
            // Порядок тот же, что в вёрстке: открыт список инструментов —
            // считаем по нему.
            assistantMentionRows: assistant.isPickingSlash
                ? max(1, min(assistant.slashMatches.count, PickerRows<SlashTool>.visibleRows))
                : (assistant.isPickingMention
                    ? max(1, min(assistant.mentionMatches.count, PickerRows<Mention>.visibleRows))
                    : nil),
            assistantModelEnabled: settings.ollamaEnabled,
            assistantPending: assistant.pending != nil,
            assistantHasAnswer: !assistant.answer.isEmpty,
            // Пока держат файлы, полка во весь рост — ровно под окно приёма,
            // которое раздаётся под полную сетку: разделы узнаются по месту
            // курсора, и мишень не должна быть меньше панели.
            shelfCount: state.isShelfDropTarget || state.shelfConversion != nil
                ? ShelfPanel.columns * ShelfPanel.visibleRows
                : shelf.items.count,
            notesRows: NotesPanel.rows(count: notes.shown.count, layout: notes.layout),
            notesEnabled: settings.notesEnabled,
            musicEnabled: settings.musicEnabled,
            voicePhase: voice.phase,
            isQuickRingOpen: ring.isOpen,
            homeRows: HomeGrid.place(settings.homeWidgets).rows
        )
    }

    /// Что показывает окно на экране с этим номером.
    ///
    /// Главное окно — всё. Неглавное на главном экране в режиме «Все экраны» —
    /// полоски и плашки, без того, что заведено рукой: с островом работают
    /// на другом экране, а отсчёт до встречи пропадать не должен. Остальные —
    /// пустая полоска: события живут на главном экране, и повторять их
    /// на каждом значило бы показывать одно уведомление трижды.
    private func snapshot(for id: CGDirectDisplayID) -> NotchSnapshot {
        if id == state.activeDisplay { return notchSnapshot }
        if settings.notchScreenMode == .all, screens.isHome(id) {
            return notchInputs.passive().resolve()
        }
        return Self.handleSnapshot
    }

    private static let handleSnapshot = NotchSnapshot(presentation: .collapsed, content: NotchContent())

    // MARK: - Кольцо быстрого доступа

    private func openQuickRing() {
        ring.open()
        DebugLog.write("кольцо: раскрыто")
        Haptics.tap(.levelChange)
        // Форма сменилась на кольцо: окно обязано узнать об этом, иначе
        // зона нажатий останется от прежнего состояния.
        host.updateInteractiveRect()
    }

    /// Руку отпустили. Выбранное открывается, невыбранное — ничего.
    ///
    /// Отпустить, ничего не выбрав, — обычный способ передумать: рука
    /// возвращается к чёлке, и кольцо гаснет. Ради этого у него и есть
    /// мёртвая зона.
    private func closeQuickRing() {
        guard let picked = ring.close() else {
            DebugLog.write("кольцо: закрыто без выбора")
            host.updateInteractiveRect()
            return
        }
        let entries = HubEntry.ringCases(settings)
        guard picked < entries.count else { return }
        let entry = entries[picked]
        guard entry.isEnabled(settings) else {
            DebugLog.write("кольцо: «\(entry.title)» выключена в настройках")
            host.updateInteractiveRect()
            return
        }
        DebugLog.write("кольцо: выбрано «\(entry.title)»")
        Haptics.tap(.generic)
        openHubEntry(entry)
    }

    /// Что открывает плитка меню функций. Одна и та же дорога и для меню,
    /// и для кольца: разойдись они, кольцо однажды открывало бы не то.
    func openHubEntry(_ entry: HubEntry) {
        switch entry {
        case .assistant: askAssistant()
        case .notes: openNotes()
        case .calendar: openCalendar()
        case .clipboard: openClipboard()
        case .shelf: openShelf()
        case .timer: openTimer()
        case .monitor: openMonitor()
        case .teleprompter: openTeleprompter()
        case .caffeine: openAwake()
        case .keyboardLock: openKeyboardLock()
        case .news: openFeeds(tab: .news)
        case .sites: openFeeds(tab: .sites)
        case .voice: toggleVoice()
        case .dictation: dictateNote()
        }
    }

    // MARK: - Наведение и раскрытие

    /// Плашка под курсором не истекает.
    ///
    /// Под курсором — это и чёлка (там в это время мини-вид), и сама плашка:
    /// в её кнопку целятся, и пропасть на полпути она не должна.
    /// Курсор ушёл — отсчёт идёт дальше, но не меньше
    /// `ActivityCenter.graceAfterHover`.
    private func holdActivityUnderCursor() {
        guard activities.current != nil else { return }
        let overActivity = notchSnapshot.presentation == .activity && host.visibleRectContainsCursor
        activities.hold(state.isHovered || overActivity)
    }

    private func setHovered(_ hovered: Bool) {
        DebugLog.write("вырез \(hovered ? "показан мини-вид" : "свёрнут")")
        state.isHovered = hovered
        // Панель ловит мышь только когда видна пользователю. В остальных
        // состояниях окно прозрачно для нажатий.
        updateWindowInteractivity()

        if hovered {
            state.hoverStartedAt = Date()
            state.previewSelection = nil
            Haptics.tap()
            music.refresh()
            // Лайк могли поставить в самом плеере — сердечко должно это знать.
            TrackLike.shared.refresh()
            // Задачу заводят и тут же открывают вырез посмотреть, появилась ли
            // она: опроса раз в минуту для такого сценария мало.
            things.refresh()
            // Мини-вид важнее досматривания всплывшего события, но убирать
            // плашку наведение больше не смеет — только ставит на паузу.
            // Раньше обычная плашка пропадала от первого же касания чёлки,
            // а «нажимаемая» дотикивала свой срок под мини-видом: навёл
            // курсор, чуть промахнулся краем — и её нет. Теперь, когда
            // курсор уйдёт, она вернётся и провисит ещё несколько секунд.
            holdActivityUnderCursor()
        } else {
            // Курсор ушёл — фиксация раскрытия снимается.
            state.isPinnedOpen = false
            state.overPull = 0
            state.swipe = nil
            holdActivityUnderCursor()
        }
        host.updateInteractiveRect()
    }

    /// Нажатие только раскрывает — свернуть можно уводом курсора.
    ///
    /// Переключение туда-обратно было бы опаснее: в раскрытом виде нажатие
    /// по кнопке перемотки рискует продублироваться нажатием по панели,
    /// и трек переключался бы вместе со схлопыванием.
    private func expandPanel() {
        // Пока идёт голосовой заход, нажатие по острову ведёт в разговор,
        // а не раскрывает главную панель: на острове в этот момент шкала
        // и кнопка «замолчать», и человек, нажимающий на него, хочет
        // увидеть разговор глазами, а не музыку с расписанием.
        if voice.isActive {
            openVoiceConversation()
            return
        }
        guard state.isHovered, !state.isPinnedOpen else { return }
        state.isPinnedOpen = true
        DebugLog.write("панель раскрыта полностью")
        Haptics.tap(.levelChange)
        host.updateInteractiveRect()
    }

    /// Накладку убрал ушедший курсор — сворачиваем вырез целиком.
    ///
    /// Без этого из-под закрывшейся накладки выныривало то, что было под ней:
    /// человек открывал «Всё сразу», из него нагрузку или команды, уводил
    /// курсор — и вместо того чтобы свернуться, вырез показывал главную
    /// панель. Держалась она потом до тех пор, пока курсор не покинет **всю
    /// рамку окна** 560×388, то есть несколько секунд.
    ///
    /// Причина в том, что фиксация раскрытия и накладка живут по разным
    /// правилам: накладка закрывается по уходу из своего прямоугольника,
    /// а фиксация снимается по уходу из рамки окна. Правило же должно быть
    /// одно: ушёл от накладки — ушёл от выреза. Прямоугольник накладки всегда
    /// накрывает саму чёлку, так что выйти из него, оставшись на вырезе,
    /// нельзя.
    private func collapseAfterOverlay() {
        state.isPinnedOpen = false
        if state.isHovered { setHovered(false) }
    }

    /// Свернуть раскрытую панель обратно в мини-вид, не уводя курсор.
    private func collapsePanel() {
        guard state.isPinnedOpen else { return }
        state.isPinnedOpen = false
        Haptics.tap(.levelChange)
        host.updateInteractiveRect()
    }

    /// Сколько после свайпа смена трека считается его следствием.
    static let manualSkipWindow: TimeInterval = 4

    /// Трек переключили так, что плашка не нужна: свайп только что
    /// или играющий плеер на переднем плане — там его и переключили.
    static func isManualTrackChange(lastSkipAt: Date, player: String?, frontmost: String?,
                                    now: Date = Date()) -> Bool {
        if now.timeIntervalSince(lastSkipAt) < manualSkipWindow { return true }
        if let player, !player.isEmpty, player == frontmost { return true }
        return false
    }

    /// Отладка: свайп, доведённый до конца, без жеста. Как и живой — при
    /// наведении: остров расходится, значок «щёлкает», новый трек
    /// переворачивается в мини-виде.
    func debugSwipe(_ direction: SwipeDirection) {
        debugHover()
        // Пальцы ведут значок десятью шагами, как живой жест, — иначе он
        // появлялся бы уже засчитанным и «щелчку» нечем было бы сработать.
        let start = 0.8 * NotchMotion.slowdown
        let step = 0.03 * NotchMotion.slowdown
        for index in 1...10 {
            DispatchQueue.main.asyncAfter(deadline: .now() + start + Double(index) * step) { [weak self] in
                self?.state.pendingSwipe = direction
                self?.state.swipeProgress = Double(index) / 10
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + start + 11 * step) { [weak self] in
            guard let self else { return }
            self.state.swipeProgress = 0
            self.state.pendingSwipe = nil
            self.performSwipe(direction)
        }
    }

    /// Свайп довели до порога: переключаем трек и показываем это в вырезе.
    private func performSwipe(_ direction: SwipeDirection) {
        DebugLog.write("свайп: \(direction == .next ? "следующий" : "предыдущий") трек")
        Haptics.tap(.levelChange)
        music.send(direction == .next ? .nextTrack : .previousTrack)
        NotchMotion.lastSkip = (direction == .next, Date())
        lastManualSkipAt = Date()

        state.swipe = direction
        swipeResetTimer?.invalidate()
        // Пауза подобрана под задержку MediaRemote: клиент перечитывает трек
        // через 0.3 с после команды, так что к моменту возврата в мини-вид
        // название уже новое, а не то, с которого свайпнули.
        let timer = Timer(timeInterval: 0.55, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.state.swipe = nil
            self.state.swipeOverPlashka = false
            // Заново отсчитываем бегущую строку — у нового трека своё название.
            self.state.hoverStartedAt = Date()
        }
        RunLoop.main.add(timer, forMode: .common)
        swipeResetTimer = timer
    }

    // MARK: - Ответ модели

    /// Показывает панель с ответом. Приложение, из которого позвали команду,
    /// запоминается заранее: именно туда потом уйдёт «вставить».
    func openAssistant(title: String, prompt: String, model: String? = nil) {
        // Приложение запоминается только если панель ещё закрыта: при запуске
        // команды из открытой панели передним стоит сам вырез, и запомнить
        // его значило бы потерять адрес, куда потом вставлять ответ.
        let target = state.overlay == .assistant
            ? assistant.target
            : NSWorkspace.shared.frontmostApplication
        armAgent()
        assistant.start(title: title, prompt: prompt, model: model, target: target)
        router.set(.assistant)
    }

    /// Отладочный вход: панель с образцом захваченного текста.
    ///
    /// Настоящее выделение из сессии не создать — чужому окну его негде
    /// взять, — а вёрстку плашки и списка команд надо на чём-то снимать.
    /// Образец нарочно длинный: короткий уместился бы в строку и не показал
    /// бы ни второй строки, ни обрезки.
    func debugCapture(expanded: Bool = false) {
        let sample = t("Захваченный текст показывается здесь целиком, насколько помещается в две строки, а дальше обрезается — по нему надо узнать кусок, а не перечитать его. Раскрытая плашка показывает его весь, до своего потолка, а дальше прокручивается: захват срабатывает на всё выделенное, и понять по обрезанной фразе, то ли взялось, нельзя.")
        draft.setMode(.model)
        assistant.ask(captured: sample, target: NSWorkspace.shared.frontmostApplication)
        assistant.isCaptureExpanded = expanded
        router.set(.assistant)
        takeKeyboard()
    }

    /// Панель с захваченным текстом и сразу запущенной командой из списка.
    ///
    /// Тем же путём, каким её запускает нажатие по строке
    /// (`runCommandFromPanel`), а не горячей клавишей: у клавиши свой путь,
    /// с чтением выделения из чужого окна, и беда с задвоенным абзацем
    /// в ленте живёт не там.
    func debugCaptureRun() {
        debugCapture()
        guard let command = settings.quickCommands.first(where: { $0.kind == .ollama }) else {
            DebugLog.write("команды: запроса к модели в списке нет")
            return
        }
        // С задержкой: подряд панель к этому мигу ещё не построена — та же
        // ловушка, что у подсветки.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            self?.runCommandFromPanel(command)
        }
    }

    /// То же, но с подсветкой, уведённой вниз на несколько шагов.
    ///
    /// Стрелки из сессии не послать — синтетические нажатия до Carbon
    /// не доходят, — а проверять надо именно то, что список едет
    /// за подсветкой. Ходим тем же путём, что и ↓: иначе проверялся бы не он.
    ///
    /// Шаги идут по одному и с задержкой, а не подряд в том же такте.
    /// Подряд они бессмысленны: панель к этому мигу ещё не построена,
    /// SwiftUI собирает её уже с готовой подсветкой — и `onChange`,
    /// на котором держится прокрутка, не срабатывает ни разу. Нажатия
    /// живьём приходят по одному в уже открытую панель, и проверять
    /// надо именно это.
    func debugCaptureHighlight(steps: Int) {
        debugCapture()
        debugStepHighlight(left: max(1, steps))
    }

    private func debugStepHighlight(left: Int) {
        guard left > 0 else {
            DebugLog.write(
                "отладка: подсветка на \(assistant.highlightedCommandID.map(String.init) ?? "нет")"
                    + ", команд \(visibleCommands.count)"
            )
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self else { return }
            _ = self.moveHighlight(1)
            self.debugStepHighlight(left: left - 1)
        }
    }

    /// ⌃⌥C: захватить выделенное и открыть разговор.
    ///
    /// Единственный вход в общение с моделью. Выделение читается тем же
    /// путём, что и для заметки: сперва напрямую через дерево доступности,
    /// а кто не отдаёт — имитацией ⌘C с возвратом прежнего буфера. Ответ
    /// приходит замыканием, потому что второй путь занимает до полусекунды.
    ///
    /// Приложение запоминается **до** чтения: имитация ⌘C сама по себе фокус
    /// не отбирает, но панель следом отберёт, а «вставить ответ» должно уйти
    /// туда, откуда текст взят.
    func captureAndAsk() {
        // Команды без модели — тоже повод открыть панель. Раньше проверялись
        // только модель и заметки, и с выключенной Ollama сочетание уводило
        // захваченное прямиком в заметки: список команд, половина которых
        // модели не требует, до человека не доходил вовсе.
        let hasCommands = !visibleCommands.isEmpty
        guard settings.ollamaEnabled || settings.notesEnabled || hasCommands else { return }
        let target = NSWorkspace.shared.frontmostApplication

        SelectionReader.read { [weak self] text in
            guard let self else { return }
            let captured = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            DebugLog.write("захват: \(captured.isEmpty ? "выделения нет" : "\(captured.count) симв.")")

            // Без модели разговаривать не с кем. Но уводить в заметку можно
            // только когда и делать больше нечего: с непустым списком команд
            // панель остаётся тем, чем её и звали, — местом, где выбирают,
            // что сделать с захваченным.
            if !self.settings.ollamaEnabled, self.visibleCommands.isEmpty {
                self.draft.setMode(.note)
            }
            self.armAgent()
            self.assistant.ask(captured: captured, target: target)
            self.router.set(.assistant)
            self.takeKeyboard()
        }
    }

    // MARK: - Диктовка

    /// Надиктовать заметку: панель открывается заметкой, речь ложится в поле.
    ///
    /// Не аудиозаметка: та пишет звук и потом расшифровывает его целиком,
    /// а здесь текст появляется по мере речи и правится руками тут же.
    /// Разные дела, и путать их нельзя — у записи разговора остаётся своё
    /// сочетание и своя кнопка.
    func dictateNote() {
        guard settings.voiceEnabled, settings.notesEnabled else { return }
        guard VoiceAccess.isReady else {
            requestVoiceAccess()
            return
        }
        if state.overlay != .assistant {
            draft.setMode(.note)
            router.set(.assistant)
            takeKeyboard()
        } else {
            draft.setMode(.note)
        }
        startDictation(into: .note)
    }

    /// Куда кладётся надиктованное.
    enum DictationTarget {
        /// В поле вопроса: надиктовать команду вместо набора.
        case question
        /// В заметку.
        case note
    }

    private func startDictation(into target: DictationTarget) {
        guard settings.voiceEnabled else { return }
        guard VoiceAccess.isReady else {
            requestVoiceAccess()
            return
        }
        // Договорить уже начатое — то же нажатие, что и начать.
        guard !dictation.isListening else {
            dictation.toggle()
            return
        }
        // Голос и диктовка слушают один микрофон: начатый заход обрывается,
        // иначе распознавание получало бы одну речь на двоих.
        voice.stop()

        // Набранное до диктовки не теряется: речь дописывается к нему.
        // Подменять набранное было бы молчаливой потерей — человек мог
        // начать печатать и перейти на голос на полуслове.
        let prefix: String
        switch target {
        case .question:
            prefix = draft.question.isEmpty ? "" : draft.question + " "
        case .note:
            prefix = ""
        }

        dictation.onText = { [weak self] text in
            guard let self else { return }
            switch target {
            case .question:
                self.draft.question = prefix + text
            case .note:
                self.draft.setDictated(text)
            }
            self.host.updateInteractiveRect()
        }
        dictation.onFinish = { [weak self] _ in
            guard let self else { return }
            if target == .note { self.draft.endDictation() }
            Haptics.tap(.generic)
        }
        dictation.onFailure = { [weak self] reason in
            self?.activities.present(.command(text: reason, state: .failed))
        }
        dictation.start()
        Haptics.tap(.levelChange)
    }

    /// Кнопка микрофона в поле вопроса.
    func toggleQuestionDictation() { startDictation(into: .question) }

    // MARK: - Помощник, который делает

    /// Подвесить помощника к разговору.
    ///
    /// Зовётся на каждое открытие панели, а не один раз при запуске:
    /// набор инструментов считается из настроек, а их правят на ходу —
    /// выключенный календарь обязан унести свой инструмент сразу, а не
    /// после перезапуска.
    ///
    /// Голос инструментов не получает вовсе. Спрошенное голосом панель
    /// не открывает, и карточка подтверждения всплыла бы там, где её
    /// некому увидеть и нечем нажать.
    ///
    /// Здесь же снимается ручной поиск по заметкам. Пока инструмент жив,
    /// переключателя в панели нет, и оставленное с прошлого раза «да»
    /// работало бы вслепую: заметки уходили бы модели простынёй, а нажать
    /// на это нечем.
    private func armAgent(spoken: Bool = false) {
        assistant.availableTools = { [weak self] in
            guard let self, !spoken else { return [] }
            // Модель, про которую известно, что инструменты она не умеет,
            // их и не получает: Ollama отвечает на такой запрос отказом,
            // и команда падает целиком — «Перевести» не переводит ничего
            // из-за помощника, которого о переводе не просили.
            //
            // Ответа три, и два были бы враньём: `/api/show` есть только
            // у Ollama, у облачного провайдера спросить нечего вовсе.
            // Умалчиваем только про заведомо неумеющую.
            guard self.modelHandlesTools else { return [] }
            // Выбранная через «/» группа сужает список до себя: человек
            // уже сказал, куда идти, и думать за него модели незачем.
            return self.agent.tools(only: self.assistant.toolFilter)
        }
        if AgentTool.searchNotes.isEnabled(settings) { assistant.usesNotes = false }
        assistant.runTool = { [weak self] call, done in
            self?.handleToolCall(call, done: done)
        }
    }

    /// Достанутся ли инструменты той модели, которая будет отвечать.
    ///
    /// Спрашивается в момент запроса, а не при снаряжении помощника: модель
    /// разговора назначается первым вопросом, и на снаряжении её ещё нет.
    ///
    /// Модель по умолчанию берётся из `defaultModel`, а не из `ollamaModel`:
    /// второй — ключ тех времён, когда провайдер был один, и с разъездом
    /// провайдеров он остался лежать со старым значением. Проверка читала
    /// именно его и отвечала про модель, к которой запрос давно не уходит:
    /// у пользователя там висела `gemma3:4b`, а разговор шёл с `qwen3:8b` —
    /// инструменты не уходили вовсе, и список «/» не показывался.
    private var modelHandlesTools: Bool {
        let stored = assistant.model ?? settings.defaultModel.stored
        guard let ref = ModelRef.parse(stored, fallback: settings.aiProvider) else { return true }
        return ModelList.shared.toolSupport(of: ref) != .no
    }

    /// Модель просит что-то сделать.
    private func handleToolCall(_ call: ToolCall, done: @escaping (AgentToolResult) -> Void) {
        switch agent.prepare(call) {
        case let .refuse(result):
            DebugLog.write("помощник: отказ — \(result.label)")
            done(result)

        case let .run(tool, call):
            agent.run(tool, call, completion: done)

        case let .confirm(action):
            // Ответ модели откладывается до нажатия: круг ждёт человека
            // ровно столько, сколько тот думает. Оборвать это можно только
            // закрытием панели.
            pendingAnswer = done
            assistant.propose(action)
            // Панель раскрывается только если она и так открыта: карточка
            // в ней — на своём месте. Спрошенное голосом или командой
            // раскрывать панель не имеет права — она отбирает клавиатуру
            // и закрывает чужую работу ради вопроса, на который отвечают
            // одним нажатием. Такому вопросу хватает плашки.
            if state.overlay != .assistant {
                activities.present(.agentConfirm(action))
                DebugLog.write("помощник: предложение показано плашкой")
            }
            // Панель подросла на карточку — окно обязано узнать, иначе
            // нажатия будут приниматься по прежней высоте.
            host.updateInteractiveRect()
        }
    }

    /// Человек нажал «Создать».
    func confirmPendingAction() {
        guard let action = assistant.pending, let done = pendingAnswer else { return }
        pendingAnswer = nil
        dismissConfirmActivity()
        assistant.clearPending()
        let result = agent.commit(action)
        DebugLog.write("помощник: \(result.label)")
        host.updateInteractiveRect()
        done(result)
    }

    /// Человек нажал «Отмена».
    ///
    /// Разговор при этом **продолжается**: модель узнаёт об отказе ответом
    /// инструмента и договаривает словами. Оборвать всё можно закрытием
    /// панели — и тогда не выполняется ничего.
    func declinePendingAction() {
        guard let action = assistant.pending, let done = pendingAnswer else { return }
        pendingAnswer = nil
        dismissConfirmActivity()
        assistant.clearPending()
        DebugLog.write("помощник: отменено человеком — \(action.tool.name)")
        host.updateInteractiveRect()
        done(agent.declined(action))
    }

    /// Отладочный вопрос голосом, минуя микрофон.
    ///
    /// Через контроллер, а не прямо в сессию: инструменты подвешивает он,
    /// и заход без них проверял бы не то, что идёт живьём.
    func debugAskByVoice(_ text: String) {
        armAgent()
        voice.debugAsk(text)
    }

    // MARK: - Модели: отладка

    /// Каталог предложений с числами этой машины — в журнал.
    ///
    /// Совет по ресурсам проверяется тестом на выдуманных числах, и это
    /// правильно. Но настоящая память и настоящее свободное место есть
    /// только здесь, а промах в единицах — гигабайты против байтов —
    /// на выдуманных числах не виден вовсе: тест сойдётся сам с собой.
    func debugModelOffers() {
        // Список установленного надо спросить, и он приходит по сети:
        // в свежем процессе он пуст, и без ожидания все строки выглядят
        // как «не скачано» — первая же проверка так и соврала.
        guard ModelList.shared.models.isEmpty else {
            printModelOffers()
            return
        }
        ModelList.shared.refreshIfNeeded()
        DebugLog.write("модели: список пуст, спрашиваю сервер")
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            self?.printModelOffers()
        }
    }

    private func printModelOffers() {
        let machine = MachineResources.current()
        let памяти = ByteCountFormatter.string(fromByteCount: machine.ram, countStyle: .file)
        let диска = ByteCountFormatter.string(fromByteCount: machine.freeDisk, countStyle: .file)
        DebugLog.write("модели: у машины памяти \(памяти), свободно \(диска)")
        DebugLog.write("модели: советуем \(ModelCatalogue.recommended(on: machine).tag)")

        let rows = ModelCatalogue.rows(
            on: machine,
            installed: ModelList.shared.models(of: .ollama),
            selected: settings.apiModel(for: .ollama),
            installing: ModelInstaller.shared.installing,
            share: 0,
            queued: []
        )
        for row in rows {
            let verdict: String
            switch ModelCatalogue.fit(row.offer, on: machine) {
            case .fits: verdict = "по силам"
            case .needsRAM: verdict = "не хватает памяти"
            case .needsDisk: verdict = "не хватает места"
            }
            DebugLog.write(
                "модели: \(row.offer.tag) — \(row.offer.title), \(row.offer.sizeText), "
                    + "\(verdict), пометка \(row.badge), кнопка \(row.action)"
            )
        }
    }

    /// Что движок думает о себе — в журнал.
    ///
    /// Главное, что здесь проверяется: уже работающая Ollama должна
    /// подхватываться, а не переставляться. На машине, где она стоит
    /// и работает, в журнале обязано быть «порт ответил», и ни слова
    /// про установку.
    func debugEngine() {
        let engine = OllamaEngine.shared
        let address = settings.apiURL(for: .ollama)
        DebugLog.write("движок: адрес \(address), местный — \(OllamaApp.isLocalAddress(address))")
        switch OllamaApp.installed() {
        case let .app(bundle): DebugLog.write("движок: найден бандл \(bundle.path)")
        case let .brew(cli): DebugLog.write("движок: найдена утилита \(cli.path), это Homebrew")
        case .foreign: DebugLog.write("движок: что-то есть, но не опознано")
        case nil: DebugLog.write("движок: на диске не найдено ничего")
        }

        engine.refresh()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            let line = engine.line
            DebugLog.write("движок: состояние \(engine.state)")
            DebugLog.write("движок: строка «\(line.text)», кнопка \(line.action)")
        }
    }

    /// Поднять движок и дождаться порта.
    func debugEngineStart() {
        let engine = OllamaEngine.shared
        engine.refresh()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            DebugLog.write("движок: запускаю из состояния \(engine.state)")
            engine.start()
            self?.reportEngineState(times: 20)
        }
    }

    /// Попросить приложение Ollama выйти.
    ///
    /// Просим, а не убиваем: `pkill` по чужому приложению — то же
    /// самоуправство, от которого держится в стороне установщик обновлений.
    ///
    /// **Случай «стоит, но молчит» этим не получить, и это находка.**
    /// Сервер `ollama serve` — отдельный процесс, поднятый её агентом
    /// `com.ollama.ollama`, и выход приложения из строки меню его не гасит:
    /// порт продолжает отвечать. Значит состояние `running` после такого
    /// выхода — верное, а не промах опознания: порт старше бандла.
    /// Настоящее «молчит» бывает после перезагрузки без автозапуска
    /// и после «Quit» в её собственном меню, где она гасит и сервер.
    func debugEngineQuit() {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: OllamaApp.bundleID)
        guard !running.isEmpty else {
            DebugLog.write("движок: приложение Ollama не запущено — просить выйти некого")
            return
        }
        for app in running { app.terminate() }
        DebugLog.write("движок: попросил приложение Ollama выйти — \(running.count) шт.")
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            OllamaEngine.shared.refresh()
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                let state = OllamaEngine.shared.state
                DebugLog.write("движок: после выхода приложения состояние \(state)")
                if state.isRunning {
                    DebugLog.write("движок: порт жив — сервер работает отдельно от приложения")
                }
            }
        }
    }

    /// Сверяет подпись у уже лежащего образа, ничего не устанавливая.
    ///
    /// Обязано идти **в процессе приложения**: скрипт под `swift` подписан
    /// Apple, и Security отвечает ему иначе — на этом уже обжигались
    /// с голосами. Сам по себе отказ здесь — самая вероятная поломка
    /// всей работы: у Ollama сменится владелец подписи, и установка встанет.
    func debugEngineVerify() {
        let image = OllamaDownload.imageFile
        guard FileManager.default.fileExists(atPath: image.path) else {
            DebugLog.write("движок: образа нет — \(image.path)")
            return
        }
        DebugLog.write("движок: требование — \(OllamaApp.requirement)")
        guard let volume = DiskImage.attach(image) else {
            DebugLog.write("движок: образ не смонтировался")
            return
        }
        defer { DiskImage.detach(volume) }

        guard let app = DiskImage.application(in: volume.mountPoint) else {
            DebugLog.write("движок: на образе не одно приложение")
            return
        }
        switch CodeSignatureCheck.matches(app, requirement: OllamaApp.requirement) {
        case .valid:
            DebugLog.write("движок: подпись сошлась — \(app.lastPathComponent)")
        case let .rejected(reason):
            DebugLog.write("движок: подпись отклонена — \(OllamaDownload.failure(for: reason))")
        }
    }

    /// Весь путь установки живьём: скачать, сверить, положить, запустить.
    ///
    /// Трогает «Программы», поэтому зовётся только руками и только
    /// осознанно — как `updateInstall`.
    func debugEngineInstall() {
        DebugLog.write("движок: ставлю Ollama с нуля")
        OllamaEngine.shared.install()
        reportEngineState(times: 90)
    }

    private func reportEngineState(times: Int) {
        guard times > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self else { return }
            let engine = OllamaEngine.shared
            DebugLog.write("движок: состояние \(engine.state)")
            guard engine.state.isBusy else { return }
            self.reportEngineState(times: times - 1)
        }
    }

    /// Качает одну векторную модель — самую дешёвую в каталоге.
    ///
    /// Полосу иначе не проверить: нажать «Скачать» из сессии нечем,
    /// а счёт доли по слоям виден только на живом ответе Ollama.
    func debugPullEmbed() {
        let offer = ModelCatalogue.embed
        DebugLog.write("модели: пробная загрузка \(offer.tag), \(offer.sizeText)")
        ModelInstaller.shared.enqueue([offer.tag])
        reportInstallerState(every: 2, times: 30)
    }

    /// Ставит рекомендованную пару — проверка очереди.
    ///
    /// На машине, где разговорная модель уже есть, очередь обязана её
    /// пропустить: повторная загрузка пяти гигабайт ни за чем — ровно то,
    /// от чего очередь и сделана.
    func debugPullPair() {
        let machine = MachineResources.current()
        let pair = ModelCatalogue.recommendedPair(on: machine)
        DebugLog.write("модели: пара к установке — \(pair.joined(separator: ", "))")
        ModelInstaller.shared.enqueue(pair)
        DebugLog.write("модели: в очереди — \(ModelInstaller.shared.waiting.joined(separator: ", "))")
        reportInstallerState(every: 2, times: 30)
    }

    /// Пишет состояние загрузки в журнал, пока она идёт.
    ///
    /// Загрузка живёт минутами и отчитывается замыканиями в вёрстку;
    /// из сессии вёрстки нет, и единственный способ увидеть ход — журнал.
    private func reportInstallerState(every seconds: Int, times: Int) {
        guard times > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(seconds)) { [weak self] in
            guard let self else { return }
            let installer = ModelInstaller.shared
            DebugLog.write(
                "модели: состояние \(installer.state), качается \(installer.installing ?? "—"),"
                    + " в очереди \(installer.waiting.count)"
            )
            guard installer.isBusy || !installer.waiting.isEmpty else { return }
            self.reportInstallerState(every: seconds, times: times - 1)
        }
    }

    // MARK: - Помощник: отладка

    /// Что уходит модели прямо сейчас — в журнал.
    ///
    /// Единственный способ увидеть провод, не поднимая сервера и не гадая
    /// по ответу: описания собираются из настроек, а настройки правят
    /// на ходу.
    func debugAgentTools() {
        let tools = AgentTool.allCases
        for tool in tools {
            let state = tool.blockedReason(settings) ?? "доступен"
            DebugLog.write("помощник: \(tool.name) — \(state)")
        }
        let wire = agent.tools()
        let json = (try? JSONSerialization.data(withJSONObject: wire, options: [.prettyPrinted, .sortedKeys]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "—"
        DebugLog.write("помощник: инструментов \(wire.count)\n\(json)")

        let model = settings.defaultModel
        let support: String
        switch ModelList.shared.toolSupport(of: model) {
        case .yes: support = "умеет"
        case .no: support = "НЕ умеет"
        case .unknown: support = "неизвестно (сервер не сообщает)"
        }
        DebugLog.write("помощник: модель \(model.stored) — инструменты \(support)")
        DebugLog.write("помощник: указание — \(AgentTool.instruction())")
    }

    /// Разбор образцов времени — на живой машине, с её поясом.
    ///
    /// Тесты идут с закреплённым поясом нарочно, и правильно; но промах
    /// на три часа случается именно от настоящего пояса, и увидеть это
    /// можно только здесь.
    func debugAgentTime() {
        let now = Date()
        DebugLog.write("помощник: сейчас — \(AgentTime.stamp(now: now))")
        for sample in [
            "2026-09-12 15:00", "2026-09-12T15:00", "2026-09-12T15:00Z",
            "2026-09-12", "15:00", "2024-09-12 15:00", "завтра в три",
        ] {
            guard let parsed = AgentTime.parse(sample, now: now) else {
                DebugLog.write("помощник: «\(sample)» — не разобрано")
                continue
            }
            let rolled = AgentTime.rollingForward(parsed, now: now)
            DebugLog.write(
                "помощник: «\(sample)» — "
                    + AgentTime.humanize(rolled.date, isDateOnly: rolled.isDateOnly)
                    + (rolled.yearRepaired ? " (год поправлен)" : "")
            )
        }
    }

    /// Лента со строками шагов, мимо модели.
    ///
    /// Снимок вёрстки не должен зависеть от того, что сегодня ответит
    /// модель: шаги приходят от неё, а рисовать их надо одинаково.
    /// Ответ на месте, подсветка уведена вниз по действиям.
    ///
    /// Проверяет ровно то, что сменилось: под полем теперь не список команд,
    /// а действия, и вести по ним должна та же пара клавиш. Нажатия
    /// из сессии не доходят, а шаги идут по одному и с задержкой — подряд
    /// они бессмысленны, панель к этому мигу ещё не построена.
    func debugAnswerHighlight(steps: Int) {
        debugAgentSteps()
        debugStepHighlight(left: max(1, steps))
    }

    /// Уточняющий вопрос поверх готового ответа.
    ///
    /// Воспроизводит беду целиком: ответ дописан, подсветка сама стоит
    /// на «Скопировать», человек печатает продолжение и отправляет. Панель
    /// при этом обязана **остаться открытой**, а вопрос — уйти модели;
    /// прежде Enter копировал прежний ответ, а `copyAnswer` закрывает панель.
    func debugFollowUp() {
        debugAgentSteps()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self else { return }
            self.draft.question = "а во сколько вторая?"
            self.sendDraft()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                DebugLog.write(
                    "отладка: после отправки панель "
                        + (self.state.overlay == .assistant ? "открыта" : "ЗАКРЫЛАСЬ")
                )
            }
        }
    }

    func debugAgentSteps() {
        armAgent()
        draft.setMode(.model)
        assistant.debugSteps([
            ("Посмотрел календарь на 12 сентября", AgentTool.dayAgenda.symbol),
            ("Таймер на 10 мин", AgentTool.startTimer.symbol),
        ], answer: "Таймер пошёл. Завтра у вас две встречи: планёрка в 10:00 и созвон в 15:00.")
        router.set(.assistant)
        takeKeyboard()
    }

    /// Карточка подтверждения на выдуманном предложении.
    ///
    /// Ждать живого ответа модели ради снимка нельзя, а форм у карточки
    /// три — у встречи, напоминания и заметки разные вторые строки
    /// и разные подписи кнопок.
    func debugAgentCard(kind: AgentTool) {
        armAgent()
        draft.setMode(.model)
        let call: ToolCall
        switch kind {
        case .createNote:
            call = ToolCall(
                id: "debug",
                name: kind.name,
                arguments: #"{"text":"Позвонить в сервис и спросить про сроки","title":"Сервис"}"#
            )
        default:
            let day = AgentTime.stamp(now: Date())
            DebugLog.write("помощник: карточка на образце, сегодня \(day)")
            call = ToolCall(
                id: "debug",
                name: AgentTool.createEvent.name,
                arguments: #"{"title":"Созвон с командой","start":"\#(Self.debugStart())","duration_minutes":60}"#
            )
        }
        guard case let .confirm(action) = agent.prepare(call) else {
            DebugLog.write("помощник: образец не собрался в карточку")
            return
        }
        pendingAnswer = { result in DebugLog.write("помощник: образец — \(result.label)") }
        assistant.debugSteps([], answer: "Готов завести — подтвердите.")
        assistant.propose(action)
        router.set(.assistant)
        takeKeyboard()
    }

    /// То же предложение, но плашкой: так оно приходит, когда панель закрыта.
    ///
    /// Отдельным заходом, а не «открыть и свернуть»: проверять надо ровно
    /// тот путь, которым предложение доходит до человека, занятого своей
    /// работой, — без раскрытия панели и без отнятой клавиатуры.
    func debugAgentPlashka() {
        armAgent()
        let call = ToolCall(
            id: "debug",
            name: AgentTool.createEvent.name,
            arguments: #"{"title":"Созвон с командой","start":"\#(Self.debugStart())","duration_minutes":60}"#
        )
        guard case let .confirm(action) = agent.prepare(call) else {
            DebugLog.write("помощник: образец не собрался в предложение")
            return
        }
        pendingAnswer = { result in DebugLog.write("помощник: образец — \(result.label)") }
        assistant.propose(action)
        activities.present(.agentConfirm(action))
    }

    /// Образец вопроса от программы — кнопка «Показать пример» в настройках.
    ///
    /// Без файла ответа: отвечать тут некому, а показать надо ровно то,
    /// что человек увидит, когда спросит настоящая программа.
    func previewExternalNotice() {
        present(ExternalNotice(
            id: "preview",
            source: t("Сборка"),
            title: t("Выкатить новую версию?"),
            symbol: "hammer.fill",
            actions: [.yes, .no]
        ))
    }

    /// Образец присланного снаружи вопроса — как от хука или сборки.
    func debugExternalNotice() {
        let reply = FileManager.default.temporaryDirectory
            .appendingPathComponent("trunook-notify-reply.txt")
        present(ExternalNotice(
            id: "debug",
            source: "Помощник",
            title: t("Записать файл в проект?"),
            symbol: "chevron.left.forwardslash.chevron.right",
            actions: [.yes, .no],
            replyPath: reply.path
        ))
        DebugLog.write("входящие: образец показан, ответ ляжет в \(reply.path)")
    }

    /// Образец нового письма — той же плашкой, какую шлёт Trudaybook,
    /// и через тот же разбор словаря, что у настоящих входящих. Подписи
    /// без перевода, как у прочих отладочных пунктов.
    /// Подсветка кружка держится, пока кольцо открыто отладочным `ringPick`:
    /// иначе опрос курсора сбросил бы её в тот же такт.
    private var debugRingFrozen = false

    /// Следующий кружок кольца — под снимок миниатюры: вести руку из сессии
    /// нечем. Повтор переходит к следующему, `ringMenu` закрывает.
    func debugRingPick() {
        if !ring.isOpen { openRingMenu() }
        debugRingFrozen = true
        let count = HubEntry.ringCases(settings).count
        guard count > 0 else { return }
        ring.move(to: ((ring.highlighted ?? -1) + 1) % count)
        DebugLog.write("кольцо: подсвечен \(ring.highlighted ?? -1) из \(count)")
    }

    func debugMailNotice() {
        guard let notice = Self.debugMailSample else { return }
        present(notice)
    }

    /// Превью письма сразу: нажать «Показать превью» на плашке из сессии нечем.
    func debugLetterPreview() {
        guard let notice = Self.debugMailSample else { return }
        activities.dismiss()
        openLetter(notice)
    }

    /// Превью приглашения с пересечением — под снимок шкалы.
    func debugInvitePreview() {
        let iso = ISO8601DateFormatter()
        let calendar = Calendar.current
        let base = calendar.date(bySettingHour: 15, minute: 0, second: 0, of: Date().addingTimeInterval(86_400)) ?? Date()
        func at(_ minutes: Int) -> String { iso.string(from: base.addingTimeInterval(TimeInterval(minutes * 60))) }
        guard let notice = ExternalNotice(json: [
            "source": "Приглашение",
            "title": "Иван Козлов — Разбор квартала",
            "icon": "calendar",
            "optional": true,
            "actions": [
                ["id": "open", "title": "Открыть в Trudaybook", "positive": true, "icon": "open", "opens": true],
                ["id": "preview", "title": "Показать превью", "icon": "eye"],
            ],
            "preview": [
                "from": "Иван Козлов <ivan@example.com>",
                "subject": "Разбор квартала",
                "date": "завтра, 15:00",
                "text": "Коллеги, обсудим итоги квартала и планы на следующий.",
                "meeting": [
                    "start": at(0), "end": at(60), "allDay": false, "location": "Переговорная 3",
                    "events": [
                        ["title": "Планёрка", "start": at(-60), "end": at(-30)],
                        ["title": "Созвон с подрядчиком", "start": at(30), "end": at(90)],
                        ["title": "Обед", "start": at(120), "end": at(150)],
                    ],
                ],
                "actions": [
                    ["id": "accept", "title": "Принять", "positive": true, "icon": "check"],
                    ["id": "decline", "title": "Отклонить", "icon": "cross"],
                ],
            ],
        ], id: "debug-invite") else { return }
        activities.dismiss()
        openLetter(notice)
    }

    /// Образец плашки нового письма — как её шлёт Trudaybook. Без файла
    /// ответа: нажатие из проверки не должно никуда писать.
    private static var debugMailSample: ExternalNotice? {
        ExternalNotice(json: [
            "source": "Почта",
            "title": "Анна Петрова: Бюджет на октябрь",
            "icon": "mail",
            "hold": 12,
            "optional": true,
            "actions": [
                ["id": "open", "title": "Открыть в Trudaybook", "positive": true, "icon": "open", "opens": true],
                ["id": "preview", "title": "Показать превью", "icon": "eye"],
            ],
            "preview": [
                "from": "Анна Петрова <anna@example.com>",
                "subject": "Бюджет на октябрь",
                "date": "сегодня, 10:42",
                "text": "Добрый день!\n\nПрисылаю черновик бюджета на октябрь. Посмотрите, пожалуйста, строки по подрядчикам и командировкам — там мы вышли за план.\n\nСможете ли вы согласовать его до пятницы? И нужен ли отдельный созвон с финансовым отделом?\n\nСпасибо!\nАнна",
                "actions": [
                    ["id": "replyAll", "title": "Ответить всем", "icon": "replyAll", "opens": true],
                    ["id": "archive", "title": "В архив", "icon": "archive"],
                    ["id": "forward", "title": "Переслать", "icon": "forward", "opens": true],
                    ["id": "snooze1h", "title": "Через 1 ч", "icon": "snooze"],
                ],
            ],
        ], id: "debug-mail")
    }

    /// Образец наступившего напоминания — с «готово» и «через 15 минут».
    func debugReminderDue() {
        let item = CalendarItem(
            id: "debug-reminder",
            title: t("Позвонить в сервис"),
            start: Date(),
            end: nil,
            isAllDay: false,
            source: .reminder,
            link: nil,
            colorComponents: nil
        )
        activities.present(.reminderDue(item: item))
    }

    /// Окна и кнопки знакомых телефонов — в журнал.
    func debugCallDump() { calls.dump() }

    /// Мини-вид с ближайшей встречей со ссылкой — как при наведении на чёлку.
    ///
    /// Наведение из сессии не сделать, а кнопка «Подключиться» в мини-виде
    /// видна только при нём. Держится восемь секунд — хватает на снимок.
    func debugHoverMeeting() {
        calendar.debugPrepend(CalendarItem(
            id: "debug-hover",
            title: "Разбор задач недели",
            start: Date().addingTimeInterval(3 * 60),
            end: Date().addingTimeInterval(33 * 60),
            isAllDay: false,
            source: .event,
            link: MeetingLink.extract(
                url: URL(string: "https://telemost.yandex.ru/j/12345678901234"),
                location: nil,
                notes: nil
            ),
            colorComponents: [0.35, 0.55, 1.0]
        ))
        // Опрос курсора идёт десять раз в секунду и снял бы наведение
        // на первом тике — как и у отладочного раскрытия, держим вопреки ему.
        input.hold(seconds: 8)
        setHovered(true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self, self.state.isHovered else { return }
            self.setHovered(false)
        }
    }

    /// Отладка: наведение как есть, без подставных встреч — что мини-вид
    /// покажет первым на живых данных.
    func debugHover() {
        input.hold(seconds: 8)
        setHovered(true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self, self.state.isHovered else { return }
            self.setHovered(false)
        }
    }

    func debugPrivacyDemo() {
        router.close()
        if state.isHovered { setHovered(false) }
        privacy.debugShow()
    }

    func debugPrivacyPanel() {
        router.toggle(.privacy)
    }

    /// Ответить на плашку, которая ждёт ответа, — без мыши.
    ///
    /// Нажатия из сессии проверяющего не сделать, а путь от кнопки
    /// до последствия — самое важное во всей затее: в нём пишется ответ
    /// чужому скрипту, отмечается напоминание, заводится встреча.
    func debugAnswerActivity(yes: Bool) {
        guard let kind = activities.current?.kind else {
            DebugLog.write("плашка: отвечать нечему — на экране пусто")
            return
        }
        DebugLog.write("плашка: отладочный ответ \(yes ? "да" : "нет")")
        answerActivity(kind, yes: yes)
    }

    /// Завтрашние три часа дня — строкой того вида, который просят у модели.
    private static func debugStart() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date()
        return formatter.string(from: tomorrow) + " 15:00"
    }

    /// Весь круг на живой модели: запрос с инструментами, вызов, ответ.
    ///
    /// Вопрос кладётся **с задержкой** после открытия панели, а не в том же
    /// такте. Подряд он бессмыслен: панель к этому мигу ещё не построена,
    /// и проверялся бы не тот путь, которым вопрос приходит от человека.
    /// Отладочный вход: список инструментов под полем.
    ///
    /// Нажать «/» из сессии нечем — синтетические клавиши до приложения
    /// не доходят, — а снять вёрстку списка надо.
    func debugSlashList() {
        askAssistant()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            self?.draft.question = "/"
        }
    }

    /// Весь круг живьём: выбранная группа и вопрос из задачи.
    func debugSlashAsk(_ question: String) {
        askAssistant()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self else { return }
            self.draft.question = question
            DebugLog.write("инструмент: отладочный вопрос — \(question)")
            self.sendDraft()
        }
    }

    /// Ответ, оборванный на полуслове: кнопку «Остановить» из сессии
    /// не нажать.
    func debugStopAfter(_ seconds: TimeInterval, question: String) {
        debugAgentAsk(question)
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            self?.stopAnswer()
        }
    }

    func debugAgentAsk(_ question: String) {
        askAssistant()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self else { return }
            self.draft.question = question
            DebugLog.write("помощник: отладочный вопрос — \(question)")
            self.sendDraft()
        }
    }

    /// Кнопка на главной панели. Открывает панель модели и заметок:
    /// пустое поле и курсор в нём.
    ///
    /// Работает и с выключенной Ollama — тогда это просто поле для заметки.
    /// Панель прячет у себя всё, что без модели не имеет смысла.
    /// Убрать плашку предложения, если она висит.
    ///
    /// Нужна в трёх местах: ответ с самой плашки, ответ из карточки в панели
    /// и открытие панели — в ней карточка покажет то же самое, и два
    /// одинаковых вопроса на экране читались бы как два разных.
    private func dismissConfirmActivity() {
        guard case .agentConfirm? = activities.current?.kind else { return }
        activities.dismiss()
    }

    func askAssistant(target: NSRunningApplication? = NSWorkspace.shared.frontmostApplication) {
        guard settings.ollamaEnabled || settings.notesEnabled else { return }
        dismissConfirmActivity()
        // Без модели разговаривать не с кем — панель открывается сразу
        // заметкой, иначе человек упёрся бы в пустую область ответа.
        if !settings.ollamaEnabled { draft.setMode(.note) }
        armAgent()
        assistant.ask(target: target)
        router.set(.assistant)
        takeKeyboard()
    }

    /// Вопрос, набранный в плитке главного экрана: панель команд открывается
    /// и сразу отправляет его — тем же путём, что Enter в её собственном
    /// поле, со всеми его правилами («/», «@», заметки). Отдельной дороги
    /// к модели у плитки нет: две дороги однажды разошлись бы.
    func askAssistant(question: String) {
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard settings.ollamaEnabled, !text.isEmpty else { return }
        // Цель вставки — приложение, из которого пришли к плитке, а не
        // нынешнее переднее: щелчок в поле уже сделал активным нас.
        askAssistant(target: homeFieldTarget)
        homeFieldTarget = nil
        draft.question = text
        DebugLog.write("модель: вопрос из плитки главного экрана")
        sendDraft()
    }

    // MARK: - Указания через «@»

    /// На сколько дней вперёд «@» показывает встречи.
    ///
    /// Две недели: дальше человек переносит и отменяет редко, а список,
    /// в котором сотня строк, ищет хуже, чем календарь.
    private static let mentionHorizon = 14

    /// Сколько заметок попадает в список. Свежие сверху — по ним и ищут.
    private static let mentionNotes = 60

    /// Сколько знаков заметки уходит модели. Дальше это уже не «покажи
    /// на заметку», а выгрузка архива в один вопрос.
    private static let mentionNoteLimit = 1200

    /// Всё, на что можно показать. Собирается один раз на открытие списка:
    /// чтение календаря — поход в EventKit, и делать его на каждую букву
    /// значило бы платить за него всё время, пока набирают имя.
    private var mentionPool: [Mention] = []

    /// Запрос, который человек закрыл клавишей Esc. Пока набранное
    /// не изменилось, список не всплывает снова.
    private var dismissedMention: String?

    /// Группы инструментов, доступные прямо сейчас. Собираются на открытие
    /// списка, а не на каждую букву: настройки между двумя нажатиями
    /// не меняются, а обход всех инструментов стоит заметно дороже разбора
    /// строки.
    private var slashPool: [SlashTool] = []

    /// Запрос, закрытый клавишей Esc, — как и у «@».
    private var dismissedSlash: String?

    /// Набранное изменилось: открыть, обновить или закрыть список
    /// инструментов.
    ///
    /// Отдельно от «@», хотя правила и похожи: «/» ловится только в начале
    /// вопроса, а список собирается из настроек, а не из календаря и заметок.
    private func refreshSlash(for text: String) {
        guard state.overlay == .assistant, draft.mode == .model,
              settings.ollamaEnabled, settings.agentEnabled
        else {
            assistant.hideSlash()
            return
        }
        guard let query = SlashQuery.query(in: text) else {
            dismissedSlash = nil
            slashPool = []
            assistant.hideSlash()
            return
        }
        guard dismissedSlash != query else { return }
        dismissedSlash = nil
        if slashPool.isEmpty { slashPool = SlashCatalogue.all(for: settings) }
        // Инструментов у модели нет вовсе — предлагать выбор нечего:
        // выбранная группа ничего не изменила бы. Причина пишется
        // в журнал: молча пропавший список — это «/ не работает»,
        // и разбираться в нём иначе не с чем.
        guard !slashPool.isEmpty, modelHandlesTools else {
            DebugLog.write("инструменты: список «/» не показан — "
                + (slashPool.isEmpty ? "нет доступных групп" : "модель не умеет инструменты"))
            assistant.hideSlash()
            return
        }
        assistant.showSlash(SlashQuery.matches(
            slashPool,
            query: query,
            limit: PickerRows<SlashTool>.visibleRows * 4
        ))
    }

    /// Выбрали группу — она встаёт в начало вопроса словом.
    ///
    /// Словом, а не невидимой пометкой: человек должен видеть, куда уйдёт
    /// вопрос, и уметь это стереть. Стёр — и выбора не было, разбор идёт
    /// по самому тексту.
    func pickSlash(_ tool: SlashTool) {
        draft.question = SlashQuery.insert(tool, into: draft.question)
        assistant.hideSlash()
        dismissedSlash = nil
        takeKeyboard()
        DebugLog.write("инструмент: выбран «\(tool.title)» — \(tool.tools.map(\.name).joined(separator: ", "))")
    }

    /// Набранное изменилось: открыть, обновить или закрыть список.
    private func refreshMentions(for text: String) {
        guard state.overlay == .assistant, draft.mode == .model, settings.ollamaEnabled else {
            assistant.hideMentions()
            return
        }
        guard let query = MentionQuery.query(in: text) else {
            dismissedMention = nil
            mentionPool = []
            assistant.hideMentions()
            return
        }
        guard dismissedMention != query else { return }
        dismissedMention = nil
        if mentionPool.isEmpty { mentionPool = buildMentionPool() }
        assistant.showMentions(MentionQuery.matches(
            mentionPool,
            query: query,
            limit: PickerRows<Mention>.visibleRows * 4
        ))
    }

    /// Встречи ближайших дней и свежие заметки — одним списком.
    ///
    /// Встречи первыми: «@» завели ради них, а заметку чаще открывают
    /// списком, чем зовут в вопрос. Выключенная в настройках функция своих
    /// записей не даёт — иначе человек показал бы на встречу, которой
    /// приложению нечем распорядиться.
    private func buildMentionPool() -> [Mention] {
        var pool: [Mention] = []
        let day = Calendar.current

        if settings.calendarEnabled {
            let now = Date()
            let until = day.date(byAdding: .day, value: Self.mentionHorizon, to: now) ?? now
            // Час назад, а не «сейчас»: идущую встречу тоже переносят
            // и отменяют, и чаще всего именно её.
            let events = calendar.events(from: now.addingTimeInterval(-3600), to: until)
            for (index, item) in events.enumerated() where !item.title.isEmpty {
                pool.append(Mention(
                    kind: .event,
                    handle: "e\(index + 1)",
                    target: item.id,
                    start: item.start,
                    title: item.title,
                    detail: AgentTime.humanize(item.start, isDateOnly: item.isAllDay, calendar: day)
                ))
            }
        }

        if settings.notesEnabled {
            for (index, note) in notes.notes.prefix(Self.mentionNotes).enumerated()
            where !note.title.isEmpty {
                pool.append(Mention(
                    kind: .note,
                    handle: "n\(index + 1)",
                    target: String(note.id),
                    start: nil,
                    title: note.title,
                    detail: AgentTime.humanize(note.updatedAt, isDateOnly: true, calendar: day)
                ))
            }
        }

        DebugLog.write("упоминания: собрано \(pool.count)")
        return pool
    }

    /// Выбрали запись — она встаёт в текст вопроса словом.
    ///
    /// Именно словом, а не невидимой пометкой: человек должен видеть
    /// в своём вопросе то, что уйдёт модели, и уметь это стереть.
    func pickMention(_ mention: Mention) {
        draft.question = MentionQuery.insert(mention, into: draft.question)
        assistant.remember(mention)
        assistant.hideMentions()
        dismissedMention = nil
        takeKeyboard()
        DebugLog.write("упоминание: выбрано \(mention.handle) «\(mention.title)»")
    }

    /// Что модель узнает о позванных записях.
    ///
    /// Ярлыком вперёд: им же она потом назовёт встречу инструменту переноса
    /// или отмены. Настоящий идентификатор EventKit сюда не попадает вовсе —
    /// маленькая модель, переписывая тридцать знаков в аргумент, ошибается
    /// чаще, чем попадает.
    private func mentionContext(for mentions: [Mention]) -> String? {
        guard !mentions.isEmpty else { return nil }
        var lines = [t("Человек показал в вопросе на эти записи. Работай с ними, заново их не ищи:")]
        for mention in mentions {
            switch mention.kind {
            case .event: lines.append(eventLine(mention))
            case .note: lines.append(noteLine(mention))
            }
        }
        if mentions.contains(where: { $0.kind == .event }) {
            lines.append(t("Перенести или отменить встречу можно инструментом, назвав её ярлыком — например «e1»."))
        }
        return lines.joined(separator: "\n")
    }

    private func eventLine(_ mention: Mention) -> String {
        var line = tf("Встреча %@ «%@» — %@", mention.handle, mention.title, mention.detail)
        if let start = mention.start,
           let draft = calendar.draft(eventID: mention.target, start: start) {
            if !draft.isAllDay { line += ", " + draft.durationLabel }
            if !draft.location.isEmpty { line += ", " + tf("место: %@", draft.location) }
        }
        return line + "."
    }

    private func noteLine(_ mention: Mention) -> String {
        let head = tf("Заметка %@ «%@» от %@", mention.handle, mention.title, mention.detail)
        guard let id = Int64(mention.target), let note = notes.note(id: id) else {
            return head + "."
        }
        let body = note.plain.prefix(Self.mentionNoteLimit)
        guard !body.isEmpty else { return head + "." }
        return head + ":\n" + body
    }

    // MARK: - Список команд в панели

    /// Команды, которые видно в панели прямо сейчас.
    ///
    /// Тем же расчётом, каким их отбирает вёрстка: стрелка обязана вести
    /// подсветку ровно по видимым строкам, а два списка порознь разошлись бы
    /// на первой же выключенной команде.
    private var visibleCommands: [QuickCommand] {
        QuickCommands.visible(
            in: settings.quickCommands,
            enabled: settings.quickCommandsEnabled,
            modelEnabled: settings.ollamaEnabled
        )
    }

    /// ↑ и ↓ ведут подсветку. Возвращает, забрала ли панель нажатие себе.
    /// Само правило шага — в `HighlightMove`: оно общее с историей буфера.
    /// ↑ и ↓ ведут подсветку по тому, что стоит под полем прямо сейчас.
    ///
    /// Слот там один на двоих: пока ответа нет — список команд, появился
    /// ответ — действия с ним. Клавиша обязана вести по тому, что человек
    /// видит, а не по тому, что лежало там до ответа: два списка под одной
    /// парой клавиш — это один список, который сменился.
    private func moveHighlight(_ offset: Int) -> Bool {
        // Пока выбирают модель, стрелки принадлежат этому выбору, а не списку
        // команд: увести подсветку из-под открытого выбора значило бы менять
        // модель не у той команды.
        guard assistant.choosingModelFor == nil else { return false }

        // Список «@» стоит в том же слоте и открыт ровно тогда, когда его
        // набрали: стрелки принадлежат ему, пока он на экране.
        if assistant.isPickingSlash {
            guard !assistant.slashMatches.isEmpty else { return false }
            let last = assistant.slashMatches.count - 1
            let current = assistant.highlightedSlash ?? 0
            assistant.highlightedSlash = min(max(0, current + offset), last)
            return true
        }
        if assistant.isPickingMention {
            guard !assistant.mentionMatches.isEmpty else { return false }
            let last = assistant.mentionMatches.count - 1
            let current = assistant.highlightedMention ?? 0
            assistant.highlightedMention = min(max(0, current + offset), last)
            return true
        }

        if !assistant.answer.isEmpty {
            return moveAnswerAction(offset)
        }

        let list = visibleCommands
        guard !list.isEmpty else { return false }
        // Двух подсветок разом быть не должно, иначе непонятно, чей Enter.
        assistant.highlightedAnswerAction = nil

        assistant.highlightedCommandID = HighlightMove.next(
            from: assistant.highlightedCommandID, in: list.map(\.id), offset: offset
        )
        showHintForHighlight()
        return true
    }

    /// Какие действия с ответом доступны прямо сейчас.
    ///
    /// Состав зависит от настроек — «в заметки» есть только при включённых
    /// заметках, — и считать его надо здесь: панель рисует ту же тройку,
    /// но о настройках знает лишь то, что ей передали.
    private var answerActions: [AssistantSession.AnswerAction] {
        settings.notesEnabled ? [.copy, .paste, .note] : [.copy, .paste]
    }

    /// ← и → ведут подсветку по действиям с ответом.
    ///
    /// Только пока подсветка есть: в остальное время стрелки принадлежат
    /// тексту в поле, и забирать их значило бы сломать обычную правку
    /// набранного вопроса.
    private func moveAnswerAction(_ offset: Int) -> Bool {
        let list = answerActions
        guard !list.isEmpty else { return false }
        // Подсветки ещё нет — первое нажатие ставит её на край, с которого
        // пришли: сверху вниз на первое действие, снизу вверх на последнее.
        guard let current = assistant.highlightedAnswerAction,
              let index = list.firstIndex(of: current)
        else {
            assistant.highlightedAnswerAction = offset >= 0 ? list.first : list.last
            assistant.highlightedCommandID = nil
            showHintForHighlight()
            return true
        }
        // По краям упирается, а не заворачивается: список короткий, и уехать
        // с последнего действия на первое человек не просил.
        let next = min(max(0, index + offset), list.count - 1)
        assistant.highlightedAnswerAction = list[next]
        showHintForHighlight()
        return true
    }

    /// Подпись подсвеченного — той же плашкой под чёлкой, что и при наведении.
    ///
    /// Кнопки в панели — одни значки без слов, и подпись у них всегда была
    /// одна: плашка под чёлкой. Но показывало её только наведение, и человек,
    /// ведущий подсветку стрелками, водил её по трём одинаковым кружкам,
    /// не зная, какой из них что делает.
    private func showHintForHighlight() {
        if let action = assistant.highlightedAnswerAction {
            NotchHintTracker.shared.focus(
                action.title(pasteTo: PasteApps.shortName(of: assistant.pasteDestination))
            )
            return
        }
        if let id = assistant.highlightedCommandID,
           let command = visibleCommands.first(where: { $0.id == id }) {
            // Сочетание в подписи — список заодно ему и учит: подсмотреть
            // его больше негде, кроме настроек.
            let shortcut = command.hotKey.map { " · " + $0.display } ?? ""
            NotchHintTracker.shared.focus(command.title + shortcut)
            return
        }
        NotchHintTracker.shared.focus(nil)
    }

    /// Следующее приложение для вставки.
    ///
    /// Перебор идёт по кругу и по именам: список чужой и длинный, упереться
    /// в его конец значило бы заставить человека считать нажатия, а случайный
    /// порядок `runningApplications` менял бы направление перебора между
    /// нажатиями.
    private func cyclePasteTarget() -> Bool {
        let list = PasteApps.candidates()
        guard !list.isEmpty else { return true }
        let next = PasteApps.next(after: assistant.pasteDestination, in: list)
        assistant.pasteTarget = next
        DebugLog.write("вставка: цель — \(next?.localizedName ?? "?")")
        showHintForHighlight()
        return true
    }

    /// Выполнить подсвеченное действие с ответом.
    private func runAnswerAction(_ action: AssistantSession.AnswerAction) {
        switch action {
        case .copy: copyAnswer()
        case .paste: pasteAnswer()
        case .note: saveAnswer()
        }
    }

    /// Tab меняет модель подсвеченной команды на следующую установленную.
    ///
    /// По кругу и через «как в настройках»: у команды это отдельное
    /// состояние, а не одна из моделей, и пропустить его перебором значило бы
    /// лишить человека возможности вернуть команду к общей модели, не заходя
    /// в настройки.
    private func cycleModel() -> Bool {
        // Подсветка стоит на вставке — Tab меняет не модель, а приложение,
        // в которое эта вставка уйдёт. Клавиша в панели всюду значит одно:
        // «поменять то, на чём стоит подсветка».
        if assistant.highlightedAnswerAction == .paste { return cyclePasteTarget() }
        guard let id = assistant.highlightedCommandID,
              var command = settings.quickCommands.first(where: { $0.id == id })
        else {
            // Подсветки нет — Tab принадлежит самому вопросу. Свободный
            // вопрос до сих пор уходил только моделью из настроек, хотя
            // у любой команды модель можно сменить одной клавишей:
            // менять её ради одного вопроса значило идти в настройки
            // и возвращать обратно.
            return cycleQuestionModel()
        }

        // Дальше Tab не уходит ни при каком исходе. Он уходил — и попадал
        // в поле вопроса отступом: список моделей ни разу не спрашивали,
        // он был пуст, обработчик отвечал «не моё», и `NSTextView` честно
        // вставлял табуляцию. Выглядело это как «Tab не работает», а на деле
        // работало всё, кроме одного: списка ещё не существовало.
        //
        // Пока подсветка стоит на команде, Tab принадлежит ей. Команде
        // без модели менять нечего — но и отступ в вопросе ей не нужен тем
        // более.
        guard command.kind.usesModel else { return true }

        let models = ModelList.shared.models
        guard !models.isEmpty else {
            // Спрашиваем сейчас же: к следующему нажатию список будет.
            ModelList.shared.refresh()
            return true
        }

        // Лестница начинается с «как в настройках»: к общей модели надо иметь
        // возможность вернуться, а руками её из списка не выбрать — там
        // только имена.
        let ladder: [String?] = [nil] + models.map { Optional($0.stored) }
        let index = ladder.firstIndex(of: command.model) ?? 0
        command.model = ladder[(index + 1) % ladder.count]
        settings.updateCommand(command)
        DebugLog.write("команда «\(command.title)»: модель — \(command.model ?? "как в настройках")")
        return true
    }

    /// Tab в поле вопроса меняет модель этого разговора.
    ///
    /// Разговора, а не настроек: выбранное держится до конца переписки
    /// и сбрасывается вместе с ней. Настройку правит настройка — здесь
    /// же спрашивают «а что скажет вот эта».
    ///
    /// По тому же кругу и через «как в настройках», что и у команды:
    /// два перебора одного и того же разошлись бы на первой правке.
    private func cycleQuestionModel() -> Bool {
        guard settings.ollamaEnabled else { return false }
        let models = ModelList.shared.models
        guard !models.isEmpty else {
            // Спрашиваем сейчас же: к следующему нажатию список будет.
            // Tab при этом не уходит дальше — иначе он вставил бы отступ
            // в вопрос, и выглядело бы это как «Tab не работает».
            ModelList.shared.refresh()
            return true
        }

        let ladder: [String?] = [nil] + models.map { Optional($0.stored) }
        let index = ladder.firstIndex(of: assistant.questionModel) ?? 0
        assistant.setQuestionModel(ladder[(index + 1) % ladder.count])
        DebugLog.write("вопрос: модель — \(assistant.questionModel ?? "как в настройках")")
        return true
    }

    /// Esc снимает подсветку и закрывает выбор модели.
    ///
    /// Возвращает `false`, когда снимать было нечего: тогда нажатие идёт
    /// дальше и панель закрывает `NotchInput`. Иначе Esc закрывал бы панель
    /// вместе с набранным вопросом за одно нажатие — а человек всего лишь
    /// передумал выбирать команду.
    private func escapeHighlight() -> Bool {
        // Esc на карточке — отказ от предложенного, а не закрытие панели:
        // разговор при этом продолжается, и модель об отказе узнаёт.
        if assistant.pending != nil {
            declinePendingAction()
            return true
        }
        if assistant.choosingModelFor != nil {
            assistant.choosingModelFor = nil
            return true
        }
        // Esc над списком инструментов — то же самое: закрывается список,
        // а не панель.
        if assistant.isPickingSlash {
            dismissedSlash = SlashQuery.query(in: draft.question)
            assistant.hideSlash()
            return true
        }
        // Esc над списком «@» закрывает список, а не панель. Набранное
        // остаётся как есть: человек передумал выбирать, а не передумал
        // писать. Снова список поднимется, когда он изменит запрос.
        if assistant.isPickingMention {
            dismissedMention = MentionQuery.query(in: draft.question)
            assistant.hideMentions()
            return true
        }
        if assistant.highlightedAnswerAction != nil {
            assistant.highlightedAnswerAction = nil
            NotchHintTracker.shared.focus(nil)
            return true
        }
        guard assistant.highlightedCommandID != nil else { return false }
        assistant.highlightedCommandID = nil
        NotchHintTracker.shared.focus(nil)
        return true
    }

    /// Выбор модели открывается на месте списка команд.
    private func beginChoosingModel(_ command: QuickCommand) {
        assistant.highlightedCommandID = command.id
        assistant.choosingModelFor = command.id
        // Список могли не запрашивать ни разу: настройки открывают не все,
        // а до этого момента моделей взять неоткуда.
        ModelList.shared.refresh()
    }

    private func chooseModel(_ model: String?) {
        defer { assistant.choosingModelFor = nil }
        guard let id = assistant.choosingModelFor,
              var command = settings.quickCommands.first(where: { $0.id == id })
        else { return }
        command.model = model
        settings.updateCommand(command)
        DebugLog.write("команда «\(command.title)»: модель — \(model ?? "как в настройках")")
    }

    /// Поле ввода требует клавиатуры, а вырез по умолчанию фокус не забирает:
    /// на этом держится «выделил текст, спросил у модели, вставил обратно».
    /// Забираем явно — и возвращаем при закрытии.
    /// Куда вставлять из истории: приложение, из которого её открыли.
    private var clipboardTarget: NSRunningApplication?

    private func takeKeyboard() {
        NSApp.activate(ignoringOtherApps: true)
        host.makeKey()
        // После того как окно стало ключевым: до этого первого отклика
        // назначать некому. Строка вопроса забирает фокус сама при появлении,
        // а полю заметки его надо отдать руками.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.draft.mode == .note else { return }
            self.draft.focusNote()
        }
    }

    /// Клавиатура — полю плитки главного экрана.
    ///
    /// Отдельно от `takeKeyboard`: тот вдобавок отдаёт фокус полю заметки,
    /// если панель стоит на заметке, — а здесь фокус уже у поля плитки,
    /// по нему и щёлкнули.
    private func takeKeyboardForHome() {
        // Запоминается до активации, как цель вставки у истории буфера:
        // после неё передним будет уже Trunook, и «Вставить» в ответе
        // ушла бы в нас же. Себя целью не берём — тогда вставка идёт туда,
        // где фокус окажется сам.
        let front = NSWorkspace.shared.frontmostApplication
        homeFieldTarget = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier
            ? nil
            : front
        NSApp.activate(ignoringOtherApps: true)
        host.makeKey()
    }

    /// Откуда пришли к полю плитки «Вопрос к ИИ» — туда уйдёт вставка ответа.
    private var homeFieldTarget: NSRunningApplication?

    /// Сменить режим панели.
    ///
    /// Фокус переезжает вместе с режимом: поле, в которое нельзя печатать
    /// сразу, — это лишний щелчок на каждое переключение.
    private func selectMode(_ mode: NotePanelMode) {
        draft.setMode(mode)
        flash.clear()
        takeKeyboard()
    }

    /// Набранное уходит модели.
    ///
    /// Заметки в контекст кладутся только при включённом переключателе
    /// и только в первую реплику разговора: дальше они уже в переписке.
    /// Оборвать ответ на полуслове — кнопкой «Остановить».
    ///
    /// Написанное до обрыва остаётся на экране: человек жмёт «стоп», когда
    /// нужное уже прочитал, и стирать это значило бы отнимать у него ответ
    /// вместо того чтобы прекратить его дописывать. Разговор при этом живой:
    /// следующий вопрос уходит той же перепиской.
    func stopAnswer() {
        guard assistant.isStreaming else { return }
        DebugLog.write("модель: ответ оборван человеком, \(assistant.answer.count) симв.")
        assistant.cancel()
        takeKeyboard()
    }

    func sendDraft() {
        // Подсвеченное забирает Enter себе — что бы это ни было. Человек
        // довёл до него стрелками и ждёт именно его: иначе клавиша делала бы
        // не то, на что показывает подсветка.
        //
        // Карточка помощника — раньше всего: она стоит поперёк разговора
        // и держит его. Пока на неё не ответили, любое другое толкование
        // Enter означало бы, что человек продолжает говорить в сторону,
        // а круг молча ждёт.
        if assistant.pending != nil {
            confirmPendingAction()
            return
        }
        // Список «/» забирает Enter себе по той же причине, что и «@»:
        // он открыт ровно тогда, когда человек набирает имя группы,
        // и отправлять недописанное «/наст» модели незачем.
        if assistant.isPickingSlash,
           let index = assistant.highlightedSlash,
           assistant.slashMatches.indices.contains(index) {
            pickSlash(assistant.slashMatches[index])
            return
        }
        // Список «@» забирает Enter себе: он открыт ровно тогда, когда
        // человек набирает имя записи, и отправлять недописанное «@пла»
        // модели незачем.
        if assistant.isPickingMention,
           let index = assistant.highlightedMention,
           assistant.mentionMatches.indices.contains(index) {
            pickMention(assistant.mentionMatches[index])
            return
        }
        // Набранный вопрос старше любой подсветки. Подсветку на «Скопировать»
        // ставит **само приложение**, как только ответ дописан, — человек её
        // не наводил. Пока она стояла первой, уточняющий вопрос уходил
        // не модели: Enter копировал прежний ответ, а `copyAnswer` закрывает
        // панель — вырез схлопывался прямо на полуслове.
        let typed = draft.question.trimmingCharacters(in: .whitespacesAndNewlines)

        // Действие с ответом идёт первым, только когда спрашивать нечего:
        // подсветка переезжает туда сама, и в этот момент она единственная
        // на весь экран.
        if typed.isEmpty, let action = assistant.highlightedAnswerAction {
            runAnswerAction(action)
            return
        }
        if typed.isEmpty, let id = assistant.highlightedCommandID,
           let command = visibleCommands.first(where: { $0.id == id }) {
            runCommandFromPanel(command)
            return
        }
        // Выбранная через «/» группа разбирается из самого набранного,
        // а не из памяти о нажатии: человек стирает ярлык, и уходить модели
        // должно ровно то, что написано. Ярлык из вопроса при этом убирается —
        // это указание приложению, а не часть вопроса.
        let chosen = SlashQuery.chosen(in: typed, from: SlashCatalogue.all(for: settings))
        assistant.toolFilter = chosen?.tool.tools
        let text = chosen?.question ?? typed
        // Вопрос из одного ярлыка — это не вопрос: человек выбрал группу
        // и не дописал. Отправлять пустоту незачем, а ярлык пусть стоит
        // в поле и ждёт.
        guard !text.isEmpty, settings.ollamaEnabled else { return }
        if let chosen {
            DebugLog.write("инструмент: вопрос уходит с «\(chosen.tool.title)» — "
                + chosen.tool.tools.map(\.name).joined(separator: ", "))
        }

        // Позванное через «@» сужается до того, что уцелело в наборе:
        // стёртое упоминание не должно оставаться в поле зрения помощника,
        // иначе он отменит встречу, о которой в вопросе уже ни слова.
        //
        // Уточняющий вопрос при этом ничего не теряет: «перенеси её на час
        // позже» упоминаний не содержит вовсе, и прежнее поле зрения
        // остаётся при нём.
        let alive = MentionQuery.surviving(assistant.mentions, in: text)
        if !alive.isEmpty || assistant.isFirstQuestion { assistant.keepMentions(alive) }
        agent.setMentions(assistant.mentions)
        // Указание про выбранную группу идёт тем же путём, что и указанные
        // через «@» записи: инструментов модель и так получит ровно столько,
        // сколько в группе, но с одним инструментом в списке маленькая
        // модель нет-нет да и отвечает из головы, не позвав его.
        let mentioned = [chosen.map { SlashQuery.instruction(for: $0.tool) },
                         mentionContext(for: assistant.mentions)]
            .compactMap { $0 }
            .joined(separator: "\n\n")
        let hints: String? = mentioned.isEmpty ? nil : mentioned

        guard assistant.usesNotes, settings.notesEnabled else {
            assistant.send(text, mentionContext: hints)
            draft.clearQuestion()
            return
        }

        // Поле очищаем сразу, не дожидаясь отбора: вопрос уже принят,
        // и оставленный в поле текст читается как несработавшая отправка.
        draft.clearQuestion()
        retriever.context(for: text) { [weak self] context in
            guard let self else { return }
            guard let context else {
                // Заметок нет вовсе или ни одна к вопросу не подошла —
                // сказать об этом честнее, чем задать вопрос по пустому
                // архиву и выдать общий ответ за найденный.
                activities.present(.command(text: t("В заметках такого нет"), state: .failed))
                return
            }
            assistant.send(text, mentionContext: hints, notesContext: context)
        }
    }

    /// Набранное уходит в заметки. Открытая на правку — переписывается,
    /// новая — заводится.
    private func saveNote() {
        guard settings.notesEnabled else { return }
        let wasEditing = draft.editingID != nil

        // Заметку открыли и не тронули — закрываем, а не переписываем.
        // Перезапись тем же текстом сдвинула бы время правки, а по нему
        // список и сортируется: заметка выпрыгнула бы наверх ни за что.
        if wasEditing, !draft.isNoteEdited {
            draft.clearNote()
            DebugLog.write("заметки: правка закрыта без изменений")
            return
        }

        guard let saved = notes.save(draft.attributed, origin: .typed, editing: draft.editingID)
        else { return }
        // Подтверждение внутри панели, а не плашкой в вырезе: плашку из-под
        // открытой накладки не видно, и сохранение выглядело как несработавшее.
        flash.show(wasEditing ? t("Заметка обновлена") : t("Записано в заметки"))
        DebugLog.write("заметки: сохранено из панели — \(saved.id)")
        draft.clearNote()
    }

    /// Ответ модели уходит в заметки — без разметки, тем же текстом,
    /// что виден на экране. Звёздочек человек не видел, и в заметке
    /// им взяться неоткуда.
    private func saveAnswer() {
        guard settings.notesEnabled else { return }
        let text = MarkdownRender.plain(assistant.answer)
        guard !text.isEmpty else { return }
        let attributed = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: Note.bodyFontSize),
            .foregroundColor: NSColor.white,
        ])
        guard notes.save(attributed, origin: .assistant) != nil else { return }
        flash.show(t("Ответ в заметках"))
    }

    private func toggleNotesSearch() {
        assistant.usesNotes.toggle()
        DebugLog.write("модель: поиск по заметкам — \(assistant.usesNotes)")
    }

    private func copyAnswer() {
        assistant.copyAnswer()
        activities.present(.command(text: t("Ответ в буфере"), state: .done))
        closeAssistant()
    }

    private func pasteAnswer() {
        assistant.pasteAnswer { [weak self] in
            self?.closeAssistant()
        }
    }

    func closeAssistant() {
        let target = assistant.target
        assistant.reset()
        // Набранное остаётся на диске и вернётся при следующем открытии,
        // а вот правка заметки — нет: сохранять вслепую в запись, про которую
        // уже забыли, что её открывали, нельзя.
        draft.saveNow()
        draft.endEditing()
        flash.clear()
        router.close()
        // Клавиатуру панель забирает всегда — значит и возвращать её надо
        // всегда, иначе человек остаётся без фокуса в чужом окне.
        if let target, !target.isActive {
            target.activate()
        }
    }

    // MARK: - Заметки

    func openNotes() {
        guard settings.notesEnabled else { return }
        router.set(.notes)
        takeKeyboard()
    }

    /// Клавиша ведёт к **созданию** заметки, а не к списку.
    ///
    /// Записывают чаще, чем перечитывают: мысль приходит сама, а за списком
    /// идут нарочно. Список открывается из этой же панели одной кнопкой,
    /// а вот запись на бегу должна быть в одно нажатие.
    private func toggleNoteComposer() {
        guard settings.notesEnabled else { return }
        if router.current == .assistant, draft.mode == .note {
            closeAssistant()
            return
        }
        openNoteComposer()
    }

    /// Новая заметка: панель в режиме заметки, привязка к правившейся записи
    /// сброшена.
    private func openNoteComposer(seededWith text: String = "") {
        guard settings.notesEnabled else { return }
        draft.startNewNote(seededWith: text)
        // Строку поиска снимаем: она своё дело сделала и уехала в заметку,
        // а оставшись, показала бы при следующем заходе пустой список
        // с непонятно откуда взявшимся запросом.
        if !text.isEmpty { notes.query = "" }
        assistant.ask(target: NSWorkspace.shared.frontmostApplication)
        router.set(.assistant)
        takeKeyboard()
    }

    /// Календарь и правка события — из сессии до них не добраться: и то
    /// и другое открывается нажатием, а нажатия сюда не доходят.
    /// Кольцо в раскрытом виде, с подсвеченным кружком.
    ///
    /// Иначе его не снять вовсе: оно живёт, только пока держат кнопку,
    /// а нажатия из сессии не доходят. Держится несколько секунд и гаснет
    /// само, ничего не открывая.
    func debugQuickRing(highlight: Int = 4, seconds: TimeInterval = 6) {
        ring.open()
        ring.move(to: highlight)
        host.updateInteractiveRect()
        // Наведение не трогаем: кольцо выше него в расчёте состояния,
        // и опрос курсора его не перебьёт.
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self else { return }
            _ = self.ring.close()
            self.host.updateInteractiveRect()
        }
        DebugLog.write("кольцо: показано на \(Int(seconds)) с")
    }

    func debugCalendar() {
        openCalendar()
    }

    /// Календарь со шкалой времени. Выбор представления — настройка
    /// человека, поэтому повторный вызов возвращает прежний: отладка
    /// не должна оставлять после себя чужой выбор.
    func debugCalendarTimeline() {
        if let saved = viewBeforeTimeline {
            settings.calendarDayView = saved
            viewBeforeTimeline = nil
            DebugLog.write("календарь: представление возвращено — \(saved.rawValue)")
            return
        }
        viewBeforeTimeline = settings.calendarDayView
        settings.calendarDayView = .timeline
        openCalendar()
        DebugLog.write("календарь: шкала времени, дел на день — \(planner.events.count)")
    }

    /// Правка первого события выбранного дня, а если день пуст — новое
    /// событие: снять надо оба вида, а какой достанется, зависит от того,
    /// что стоит у человека в календаре сегодня.
    func debugEditEvent() {
        openCalendar()
        guard let first = planner.events.first else {
            DebugLog.write("календарь: на сегодня пусто — открываю новое событие")
            composeEvent()
            return
        }
        openItem(first)
    }

    /// Правка первого повторяющегося события, какое найдётся впереди.
    ///
    /// Отдельным событием, потому что вид у панели тогда другой: заголовок
    /// предупреждает о повторе, а в ряду кнопок появляется выбор «только
    /// это / весь ряд». Наткнуться на такое событие среди сегодняшних —
    /// как повезёт, а проверять надо наверняка.
    func debugEditSeries() {
        openCalendar()
        let calendarForDays = Calendar.current
        for offset in 0..<60 {
            guard let day = calendarForDays.date(byAdding: .day, value: offset, to: Date()) else {
                continue
            }
            for item in calendar.events(on: day) {
                planner.edit(item, fromCalendar: true)
                guard planner.draft?.isRecurring == true else { continue }
                planner.select(day)
                planner.edit(item, fromCalendar: true)
                router.set(.eventEditor)
                takeKeyboard()
                DebugLog.write("календарь: повторяющееся «\(item.title)» найдено")
                return
            }
        }
        planner.cancelEditing()
        DebugLog.write("календарь: повторяющихся событий впереди на два месяца нет")
    }

    /// Правка первого события с длинным описанием.
    ///
    /// Отдельным событием, потому что именно на длинном тексте вылезла беда:
    /// поле росло по своему содержимому и накрывало кнопки панели. С пустым
    /// описанием этого не увидеть вовсе.
    func debugEditEventWithNotes() {
        openCalendar()
        let days = Calendar.current
        for offset in 0..<60 {
            guard let day = days.date(byAdding: .day, value: offset, to: Date()) else { continue }
            for item in calendar.events(on: day) {
                guard let found = calendar.draft(for: item), found.notes.count > 200 else { continue }
                planner.select(day)
                planner.edit(item, fromCalendar: true)
                router.set(.eventEditor)
                takeKeyboard()
                DebugLog.write("календарь: «\(item.title)» с описанием в \(found.notes.count) знаков")
                return
            }
        }
        DebugLog.write("календарь: событий с длинным описанием впереди нет")
    }

    func debugComposeEvent() {
        openCalendar()
        composeEvent()
    }

    func debugToggleNotes() {
        guard settings.notesEnabled else { return }
        router.toggle(.notes)
    }

    func debugNoteComposer() { toggleNoteComposer() }

    /// Черновик со списком с галочками — посмотреть их вёрстку.
    func debugChecklist() {
        draft.debugCompose(ObsidianMarkdown.attributed(
            from: "Покупки\n- [ ] Хлеб\n- [x] Молоко\n- [ ] Кофе в зёрнах\n  - [x] Вложенный пункт"
        ))
        router.set(.assistant)
        takeKeyboard()
    }

    func debugSaveNote() { saveNote() }

    /// Свежая заметка — на правку. Проверяет, что режим переключается сам:
    /// заметка, открытая в разговоре, показывалась бы поверх чужого ответа
    /// и с однострочным полем.
    func debugTogglePinNewestNote() {
        guard let note = notes.notes.first(where: { !$0.isReadOnly }) else { return }
        togglePin(note)
        DebugLog.write("заметки: булавка у \(note.id), закреплено \(notes.pinned.count)")
    }

    func debugEditNewestNote() {
        guard let note = notes.notes.first else {
            DebugLog.write("заметки: пусто, сперва notesFill")
            return
        }
        openNote(note)
        DebugLog.write("заметки: на правку \(note.id), режим \(draft.mode.rawValue)")
    }

    /// Заметка открывается на правку там же, где её набирали, — в панели
    /// модели. Отдельного окна правки нет: поле ввода уже есть.
    private func openNote(_ note: Note) {
        // Заметку хранилища в поле правки не открываем вовсе. Поле знает
        // заголовок, жирный, курсив и ссылку, а в чужой заметке бывают
        // таблицы, списки задач и вложения: сохранение потеряло бы их молча.
        guard !note.isReadOnly else {
            openInObsidian(note)
            return
        }
        draft.load(note)
        router.set(.assistant)
        takeKeyboard()
    }

    /// Уводит заметку хранилища в сам Obsidian.
    private func openInObsidian(_ note: Note) {
        guard let vault = obsidian.vault,
              let path = obsidianPath(of: note),
              let url = vault.openURL(for: path),
              ObsidianApp.isInstalled
        else {
            activities.present(.command(text: t("Эту заметку правят в Obsidian"), state: .failed))
            return
        }
        router.close()
        NSWorkspace.shared.open(url)
    }

    private func obsidianPath(of note: Note) -> String? {
        obsidian.path(ofNote: note.id)
    }

    private func exportNotes() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = t("Выгрузить")
        panel.message = t("Куда сложить заметки")

        // Панель выбора отбирает фокус у выреза, и накладка закрылась бы
        // щелчком мимо ещё до того, как человек увидит окно.
        router.close()
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let folder = panel.url else { return }

        let result = notes.exportAll(to: folder)
        activities.present(.command(
            text: result.failed == 0
                ? tf("Выгружено заметок: %d", result.written)
                : tf("Выгружено %d, не вышло %d", result.written, result.failed),
            state: result.failed == 0 ? .done : .failed
        ))
    }


    // MARK: - Голос

    /// Связывает голосовой заход с вырезом.
    ///
    /// Ставится один раз: сам заход переживает перестройку геометрии,
    /// меняются только настройки — их перечитывает `installVoiceHotKey`.
    private func installVoice() {
        voice.onStart = { [weak self] in
            guard let self else { return }
            // Вздрагивание — единственный отклик, который заметен, когда
            // на вырез не смотрят. Свечение появляется плавно и краем глаза
            // читается не сразу, а толчок виден движением.
            self.purr.jolt()
            Haptics.tap()
            // Плашка события уступила бы месту самому свечению: голос
            // важнее её по расчёту состояния, и она всё равно не показалась
            // бы. Убираем явно, чтобы не висела под островом.
            self.activities.dismiss()
        }
        voice.onFailure = { [weak self] reason in
            // Молчаливый отказ неотличим от сломанного микрофона: человек
            // позвал голосом и ждёт хоть чего-нибудь.
            self?.activities.present(.command(text: reason, state: .failed))
        }
        installVoiceHotKey()
    }

    private func installVoiceHotKey() {
        voiceHotKey.onTrigger = { [weak self] in
            self?.toggleVoice()
        }
        voiceHotKey.install(settings.voiceTrigger, isEnabled: settings.voiceEnabled)
    }

    /// Позвать голос — или оборвать начатое тем же жестом.
    func toggleVoice() {
        guard settings.voiceEnabled else {
            DebugLog.write("голос: выключен в настройках")
            return
        }
        guard VoiceAccess.isReady else {
            requestVoiceAccess()
            return
        }
        // Инструменты подвешиваются и голосу: заметки перестали быть
        // отдельным входом, и добраться до них модель может только так.
        armAgent()
        // Список скачанных нужен, чтобы выбрать модель голоса. Спрашивается
        // здесь, пока человек ещё говорит: к концу фразы он уже придёт.
        if settings.ollamaEnabled { ModelList.shared.refreshIfNeeded() }
        voice.toggle()
    }

    /// Просит недостающие доступы и, получив их, продолжает заход.
    ///
    /// Спрашиваем в тот момент, когда доступ понадобился, а не при запуске:
    /// два системных диалога на старте приложения, которым человек ещё
    /// не пользовался, — верный способ получить отказ.
    private func requestVoiceAccess() {
        // Уже отказали — диалога больше не будет, и повторный запрос молча
        // вернёт «нет». Ведём в настройки: иначе нажатие жеста выглядело бы
        // как сломанное.
        guard VoiceAccess.microphone != .denied, VoiceAccess.recognition != .denied else {
            DebugLog.write("голос: доступ закрыт, открываю настройки")
            activities.present(.command(
                text: t("Нужен доступ к микрофону и распознаванию речи"),
                state: .failed
            ))
            if VoiceAccess.microphone == .denied {
                VoiceAccess.openMicrophoneSettings()
            } else {
                VoiceAccess.openRecognitionSettings()
            }
            return
        }

        DebugLog.write("голос: спрашиваю доступ к микрофону и распознаванию")
        // Приложение — агент: без этого системный диалог всплывает позади
        // чужого окна, и человек его попросту не увидит.
        NSApp.activate(ignoringOtherApps: true)
        VoiceAccess.request { [weak self] granted in
            guard let self else { return }
            guard granted else {
                self.activities.present(.command(
                    text: t("Нужен доступ к микрофону и распознаванию речи"),
                    state: .failed
                ))
                return
            }
            self.voice.toggle()
        }
    }

    /// Раскрыть разговор глазами — нажатием по голосовой полосе.
    ///
    /// Заход при этом продолжается: панель показывает ту же переписку,
    /// в которую сейчас говорят, а не отдельный её снимок.
    func openVoiceConversation() {
        guard settings.ollamaEnabled || settings.notesEnabled else { return }
        draft.setMode(.model)
        router.set(.assistant)
        takeKeyboard()
    }

    func debugToggleVoice() { toggleVoice() }

    /// Прогоняет фазы свечения по очереди — по восемь секунд на каждую.
    ///
    /// Живой заход для съёмки не годится: он идёт своим ходом, микрофон
    /// в отладочной сессии не поговорит, а фазы сменяются быстрее, чем
    /// успеваешь снять. Здесь фаза держится ровно столько, чтобы `shotNotch`
    /// поймал каждую.
    func debugVoiceGlow() {
        let phases: [VoiceSession.Phase] = [.listening, .thinking, .speaking]
        purr.jolt()
        for (index, phase) in phases.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(index) * 8) { [weak self] in
                guard let self else { return }
                self.voice.debugShow(phase: phase)
                DebugLog.write("голос: показана фаза \(phase)")
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(phases.count) * 8) {
            [weak self] in
            self?.voice.stop()
        }
    }

    /// Полный путь ответа: фаза «отвечаю», чтение вслух и — главное —
    /// возврат в тишину. Полоса после ответа однажды осталась висеть,
    /// и поймать это можно только пройдя путь целиком.
    func debugVoiceAnswer() {
        // Без `t()`: строка отладочная, её слышит только разработчик —
        // как и записи журнала. Держать её в словарях незачем.
        voice.debugAnswer("Билеты до Владивостока уже куплены. Смета обсуждается завтра.")
    }

    /// Прочитать образец вслух — кнопкой «Прослушать» в настройках.
    ///
    /// Не отладочный вход, хотя начинался им: выбрать голос иначе нечем.
    /// Имена у них случайные — системный премиальный русский зовётся
    /// «Голос 2», — и разница между компактным и нейронным слышна только
    /// на слух.
    func speakVoiceSample() {
        let language = settings.voiceLanguage ?? Localization.shared.resolved
        voice.speaker.begin(
            language: language,
            rate: SpeechSpeaker.rate(forStep: settings.voiceRateStep),
            voiceIdentifier: settings.voiceIdentifier
        )
        voice.speaker.finishStream(answer: t("Проверка голоса. Так звучит ответ модели."))
        DebugLog.write("голос: читаю образец на \(language.rawValue)")
    }

    // MARK: - Буфер обмена

    func openClipboard() {
        guard settings.clipboardEnabled else { return }
        // Приложение запоминается **до** того, как панель заберёт фокус:
        // вставка обязана уйти туда, откуда пришли, а после `makeKey`
        // активным будем уже мы.
        //
        // Себя целью не берём. Историю открывают и из меню функций, а оно
        // к этому времени уже могло забрать фокус — цель вышла бы «Trunook»,
        // и вставка ушла бы в нас же. Без цели вставка идёт туда, где фокус
        // окажется сам, — как было до клавиатурной навигации.
        let front = NSWorkspace.shared.frontmostApplication
        clipboardTarget = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier
            ? nil
            : front
        clipboard.highlighted = nil
        router.set(.clipboard)
        // Клавиатура нужна ради стрелок и Enter. Панель обходилась без неё,
        // пока в ней было нечего нажимать, кроме мыши и цифр: цифры приходят
        // горячей клавишей и фокуса не требуют. Стрелки — требуют, и другого
        // способа получить их у панели без поля ввода нет.
        NSApp.activate(ignoringOtherApps: true)
        host.makeKey()
    }

    /// Клавишей историю и открывают, и убирают.
    func toggleClipboard() {
        if state.overlay == .clipboard {
            closeOverlay()
            return
        }
        openClipboard()
    }

    /// Нажатие мимо накладки или Esc. Не всякая накладка этому поддаётся —
    /// правило живёт в самой накладке, — но клавиатуру, если её забирали,
    /// возвращать надо и на этом пути тоже.
    private func dismissOverlay(_ cause: NotchInput.DismissCause) {
        // Панель команд закреплена, как телесуфлер: нажатие мимо её
        // не закрывает. С ней работают в чужом окне — читают ответ,
        // переключаются к письму, копируют оттуда кусок и возвращаются
        // дописать вопрос, — и каждое такое переключение унесло бы разговор.
        // Esc и крестик закрывают по-прежнему: это «я закончил», сказанное
        // прямо, а не побочный след работы.
        if cause == .clickOutside,
           state.overlay == .assistant,
           !settings.assistantClosesOnClickOutside {
            return
        }
        let wasClipboard = state.overlay == .clipboard
        router.dismiss()
        guard wasClipboard, state.overlay == nil else { return }
        clipboard.highlighted = nil
        returnKeyboardToClipboardTarget()
    }

    /// Закрыть накладку и вернуть клавиатуру тому, у кого её взяли.
    ///
    /// Одно место на все способы закрыть — крестик, Esc, нажатие мимо, та же
    /// клавиша второй раз. Возврат фокуса, разложенный по этим четырём путям,
    /// разошёлся бы при первой правке, и человек оставался бы без фокуса
    /// в чужом окне — по одному из путей из четырёх.
    func closeOverlay() {
        let wasClipboard = state.overlay == .clipboard
        router.close()
        guard wasClipboard else { return }
        clipboard.highlighted = nil
        returnKeyboardToClipboardTarget()
    }

    private func returnKeyboardToClipboardTarget() {
        defer { clipboardTarget = nil }
        guard let target = clipboardTarget, !target.isActive else { return }
        target.activate()
    }

    /// Клавиши, пока открыт список истории.
    ///
    /// Стрелки водят подсветку, Enter вставляет подсвеченное. Всё остальное
    /// уходит дальше нетронутым: панель забрала клавиатуру, и глотать чужие
    /// нажатия ей не за чем.
    private func handleOverlayKey(_ event: NSEvent) -> Bool {
        guard state.overlay == .clipboard, settings.clipboardEnabled else { return false }
        switch event.keyCode {
        case 126: return clipboard.moveHighlight(-1)
        case 125: return clipboard.moveHighlight(1)
        // 36 — Enter основной, 76 — на цифровой части.
        case 36, 76:
            guard let entry = clipboard.highlightedEntry else { return false }
            useClipboard(entry)
            return true
        default: return false
        }
    }

    /// Отложить скопированное в заметки — из списка истории или прямо
    /// с плашки о копировании.
    ///
    /// Ничего не открывает и не закрывает: это действие «попутно», его делают,
    /// не отрываясь от своего занятия. Список истории поэтому остаётся
    /// на экране — из него откладывают подряд несколько записей.
    private func saveClipboardToNotes(_ entry: ClipboardEntry) {
        guard let text = entry.notesText else { return }
        saveTextToNotes(text, origin: .clipboard, done: t("Записано в заметки"))
    }

    /// Выделенный в чужом окне текст — сразу заметкой, по клавише.
    ///
    /// Ничего не открывает: смысл в том и есть — выделил, нажал, продолжил
    /// читать. Панель, всплывшая поверх страницы, отняла бы у этого ровно то,
    /// ради чего сочетание и заводилось.
    ///
    /// Выделение читается тем же путём, что и для вопроса модели: сперва
    /// напрямую через дерево доступности, а кто не отдаёт — через имитацию
    /// ⌘C с возвратом прежнего буфера. Ответ приходит замыканием, потому что
    /// второй путь занимает до полусекунды.
    func saveSelectionToNotes() {
        guard settings.notesEnabled else { return }
        SelectionReader.read { [weak self] text in
            guard let self else { return }
            let trimmed = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                // Молчать нельзя: человек нажал клавиши и ждёт ответа.
                // Без слов это выглядит как несработавшее сочетание, и его
                // жмут снова — а причина в том, что выделять было нечего
                // или приложение выделение не отдало.
                self.activities.present(.command(text: t("Нечего сохранить"), state: .failed))
                DebugLog.write("заметки: выделения нет")
                return
            }
            self.saveTextToNotes(trimmed, origin: .selection, done: t("Выделенное в заметках"))
        }
    }

    /// Кладёт простой текст заметкой и говорит об этом там, где человек
    /// сейчас смотрит.
    ///
    /// Подтверждение двоякое не от лени, а потому что мест два: при открытой
    /// накладке плашка события не видна вовсе — накладка важнее плашки
    /// по расчёту состояния и просто занимает её место; при закрытой,
    /// наоборот, не видно панели.
    private func saveTextToNotes(_ text: String, origin: Note.Origin, done: String) {
        guard settings.notesEnabled else { return }
        // Оформление своё, а не чужое: скопированный чёрный текст на чёрной
        // панели попросту не виден, а поменять его в заметке нечем.
        let attributed = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: Note.bodyFontSize),
            .foregroundColor: NSColor.white,
        ])
        guard notes.save(attributed, origin: origin) != nil else { return }

        if state.overlay == nil {
            activities.present(.command(text: done, state: .done))
        } else {
            flash.show(done)
        }
    }

    // MARK: - Запись разговора

    /// Пускает запись заметки прямо в вырезе.
    ///
    /// Путь у заметки бывает двух видов, и превратить относительный
    /// в настоящий может только тот, кто знает, где хранилище, — поэтому
    /// разбор здесь, а не в проигрывателе.
    private func playRecording(_ note: Note) {
        guard let url = audioURL(of: note) else {
            flash.show(t("Записи нет на месте"))
            return
        }
        player.toggle(note: note, url: url)
    }

    /// Где лежит запись этой заметки. `nil` — файла не найти.
    private func audioURL(of note: Note) -> URL? {
        guard note.hasAudio else { return nil }
        let url = note.audio.hasPrefix("/")
            ? URL(fileURLWithPath: note.audio)
            : obsidian.vault?.fileURL(for: note.audio)
        guard let url, FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    /// Удаляет заметку вместе с её записью.
    ///
    /// Запись уносится в Корзину, а не стирается: удаление в этой части кода
    /// всегда обратимо — то же правило, что у сверки с хранилищем, и по той
    /// же причине. Час разговора не восстановить ничем, а нажатие «удалить»
    /// бывает и промахом.
    ///
    /// Не в `NotesService`: путь внутри хранилища относительный, и превратить
    /// его в настоящий может только тот, кто знает, где хранилище. Служба
    /// заметок этого не знает и знать не должна.
    private func deleteNote(_ note: Note) {
        if note.hasAudio { trashAudio(of: note) }
        notes.delete(note)
    }

    // MARK: - Действия с заметкой

    private var noteActions: NoteActions {
        NoteActions(
            open: { [weak self] note in self?.openNote(note) },
            togglePin: { [weak self] note in self?.togglePin(note) },
            toggleKeepAudio: { [weak self] note in self?.notes.setKeepAudio(note, keep: !note.keepAudio) },
            deleteAudio: { [weak self] note in self?.deleteAudio(of: note) },
            play: { [weak self] note in self?.playRecording(note) },
            openInObsidian: { [weak self] note in self?.openInObsidian(note) },
            isInVault: { [weak self] note in self?.obsidian.path(ofNote: note.id) != nil }
        )
    }

    private func togglePin(_ note: Note) {
        guard notes.togglePin(note) else {
            announce(t("Закрепить можно не больше трёх заметок"))
            return
        }
    }

    /// Запись — в Корзину, заметка остаётся. Руками удаляют обратимо:
    /// нажатие бывает промахом, а час разговора ничем не восстановить.
    private func deleteAudio(of note: Note) {
        trashAudio(of: note)
        notes.clearAudio(note)
        obsidian.sync(manual: false)
        flash.show(t("Запись удалена"))
    }

    // MARK: - Кот в чёлке

    private var critterGate: CritterGate {
        CritterGate(
            enabled: settings.critterEnabled,
            isIdle: notchSnapshot.presentation == .collapsed,
            hasNotch: host.metrics?.hasNotch == true,
            reduceMotion: MotionPreference.shared.reduceMotion,
            lowPower: PowerPreference.shared.saving,
            idleSeconds: CritterGate.secondsSinceInput,
            fullScreen: CritterGate.isFullScreen(on: host.geometry?.screen)
        )
    }

    private func critterDue() {
        // Погодная сценка идёт или ждёт своего мига — кот подождёт её.
        // Сценка напоминания уже идёт — тоже: котик в чёлке один.
        if weatherScenes.scene != nil || weatherScenes.pending != nil || critter.act != nil {
            critter.retrySoon()
            return
        }
        let gate = critterGate
        guard gate.canPlay else {
            DebugLog.write("кот: не вышел — \(gate.reason)")
            gate.enabled ? critter.retrySoon() : critter.start()
            return
        }
        critter.play()
        updateCritterGaze()
    }

    /// Сценку перебивает всё, что вырезу есть показать, и выключенная
    /// настройка. Проверка — две булевых, на каждом тике это даром.
    private func interruptCritterIfBusy() {
        guard critter.act != nil else {
            critterForced = false
            return
        }
        // Сценка напоминания идёт вместе со своей плашкой: перебивает её
        // только то, что заведено рукой.
        if critter.act?.isReminder == true {
            if state.overlay != nil || state.isHovered || state.isPinnedOpen || ring.isOpen {
                critter.cancel()
            }
            return
        }
        // Отладочную сценку полоски не перебивают: снимать её приходится
        // тогда, когда в чёлке висит отсчёт до встречи.
        let busy = lockScreenShown || (critterForced
            ? state.overlay != nil || state.isHovered || state.isPinnedOpen
            : !settings.critterEnabled || notchSnapshot.presentation != .collapsed)
        if busy { critter.cancel() }
    }

    /// Сценка вызвана отладочным событием.
    private var critterForced = false

    /// Глаза следят за курсором; подведёшь руку совсем близко — щурятся.
    private func updateCritterGaze() {
        guard critter.act?.followsCursor == true, let notch = host.geometry?.notchRect else { return }
        let cursor = NSEvent.mouseLocation
        let dx = cursor.x - notch.midX
        // Вверх по экрану — `y` растёт, а в рисунке вниз: знак меняется.
        let dy = notch.midY - cursor.y
        // Чувствительность — полэкрана MacBook: мордочка ползёт вслед за курсором
        // заметно, но у края чёлки упирается, а не прыгает.
        let reach: CGFloat = 400
        critter.gaze = CGPoint(x: max(-1, min(1, dx / reach)), y: max(-1, min(1, dy / reach)))
        // Для охоты — сам курсор в точках от верха выреза: `notch.maxY` —
        // верхняя кромка экрана.
        if critter.act == .hunt {
            critter.pointer = CGPoint(x: dx, y: notch.maxY - cursor.y)
        }
        // «Курсор совсем рядом» нужен двоим: мордочка от этого щурится,
        // а лежащий котик в слежке пробует достать его лапкой.
        critter.squints = (critter.act == .eyes || critter.act == .watch) && hypot(dx, dy) < 120
    }

    // MARK: - Проверка обновлений из меню

    /// «Проверить обновления» в меню. Раньше нажатие проходило молча: проверка
    /// шла, но итог «новее нет» не показывался нигде, а готовое обновление
    /// сообщает о себе один раз за запуск. Теперь чёлка ведёт от «проверяю»
    /// до итога.
    /// Текст последней «идущей» плашки ручной проверки — чтобы итог
    /// заменял именно её, а не любую команду на экране.
    private var updateReportText: String?

    /// Показать ход ручной проверки обновлений.
    ///
    /// Каждая следующая плашка заменяет предыдущую, **даже если та важнее**:
    /// «Проверяю…» — это команда с приоритетом 5, а готовое обновление —
    /// плашка с приоритетом 2, и обычное правило её отбрасывало. Человек
    /// нажимал «Проверить обновления» в строке меню и пять минут смотрел
    /// на «скачиваю…» над давно скачанной версией.
    private func reportUpdate(_ kind: Activity.Kind) {
        let previous = updateReportText
        if case let .command(text, .running) = kind {
            updateReportText = text
        } else {
            updateReportText = nil
        }
        activities.present(kind) { current in
            guard let previous, case let .command(text, .running) = current else { return false }
            return text == previous
        }
    }

    func checkForUpdatesManually() {
        switch updates.state {
        case let .ready(release, _):
            // Уже скачано — показываем плашку с кнопкой ещё раз.
            reportUpdate(.update(version: release.version.text))
            return
        case let .downloading(release, progress):
            isReportingUpdate = true
            reportUpdate(.command(
                text: tf("Скачиваю версию %@ — %d%%", release.version.text, Int(progress * 100)),
                state: .running
            ))
            return
        case .checking, .installing:
            isReportingUpdate = true
            reportUpdate(.command(text: t("Проверяю обновления…"), state: .running))
            return
        default:
            break
        }
        isReportingUpdate = true
        reportUpdate(.command(text: t("Проверяю обновления…"), state: .running))
        updates.check(manual: true)
    }

    private func reportManualUpdate(_ state: UpdateState) {
        guard isReportingUpdate else { return }
        switch state {
        case .idle, .checking, .installing:
            break
        case let .found(release):
            reportUpdate(.command(text: tf("Найдена версия %@", release.version.text), state: .running))
        case let .downloading(release, progress):
            // Плашка обновляется по каждому проценту незачем — хватит начала.
            guard progress == 0 else { return }
            reportUpdate(.command(text: tf("Найдена версия %@ — скачиваю…", release.version.text), state: .running))
        case let .ready(release, _):
            isReportingUpdate = false
            reportUpdate(.update(version: release.version.text))
        case .upToDate:
            isReportingUpdate = false
            reportUpdate(.command(text: tf("У вас последняя версия %@", AppInfo.shortVersion), state: .done))
        case let .failed(failure):
            isReportingUpdate = false
            reportUpdate(.command(text: failure.message, state: .failed))
        }
    }

    // MARK: - Помощь при письме

    /// Выделение, к которому уже предложены кнопки. Повторное отпускание
    /// мыши над тем же выделением плашку заново не зовёт; снятое выделение
    /// сбрасывает запомненное — выделили то же снова, плашка выйдет снова.
    private var offeredSelection: String?
    private let selectionWatcher = SelectionWatcher()

    private func installWritingHelp() {
        selectionWatcher.onChange = { [weak self] text in self?.selectionChanged(text) }
        selectionWatcher.isEnabled = { [weak self] in
            guard let self else { return false }
            return self.settings.writingHelpEnabled && self.settings.quickCommandsEnabled
        }
        selectionWatcher.start()
        WritingHelp.shared.onRun = { [weak self] id in self?.runWritingHelp(id) }
        WritingHelp.shared.onOpen = { [weak self] in self?.openWritingHelp() }
    }

    /// Выделение после отпускания мыши или клавиши.
    private func selectionChanged(_ text: String?) {
        let trimmed = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard WritingHelpRules.offers(trimmed) else {
            offeredSelection = nil
            // Выделение сняли — кнопки к нему больше не к чему.
            if case .writingHelp? = activities.current?.kind { activities.dismiss() }
            return
        }
        guard settings.writingHelpEnabled, settings.quickCommandsEnabled, trimmed != offeredSelection else { return }
        // Поверх открытой панели и рукой раскрытого выреза не предлагаем:
        // человек уже работает с вырезом, плашка встала бы поперёк.
        // Раскладку окна — тоже: отпускание после переноса окна не выделение.
        guard state.overlay == nil, !state.isPinnedOpen, !snapScreen.isShown else { return }
        let commands = WritingHelpRules.commands(from: settings.quickCommands, modelEnabled: settings.ollamaEnabled)
        guard !commands.isEmpty else { return }
        offeredSelection = trimmed
        DebugLog.write("помощь при письме: выделено \(trimmed.count) симв., кнопок \(commands.count)")
        activities.present(.writingHelp(WritingHelpRules.offer(text: trimmed, commands: commands)))
    }

    /// Кнопка команды на плашке: команда получает то выделение, к которому
    /// плашка вышла. Чужое приложение по-прежнему переднее — вырез фокуса
    /// не отбирает, — и вставка ответа уйдёт туда, откуда текст взят.
    private func runWritingHelp(_ id: Int) {
        guard case let .writingHelp(offer)? = activities.current?.kind,
              let command = settings.quickCommands.first(where: { $0.id == id }) else { return }
        activities.dismiss()
        DebugLog.write("помощь при письме: «\(command.title)»")
        commands.run(command, selection: offer.text)
    }

    /// Нажали саму плашку — панель команд с выделенным, как по ⌃⌥C.
    private func openWritingHelp() {
        guard case let .writingHelp(offer)? = activities.current?.kind else { return }
        activities.dismiss()
        armAgent()
        assistant.ask(captured: offer.text, target: NSWorkspace.shared.frontmostApplication)
        router.set(.assistant)
        takeKeyboard()
    }

    /// Плашка помощи к выдуманному выделению — проверить вёрстку из сессии.
    func debugWritingHelp() {
        offeredSelection = nil
        selectionChanged("Привет! Я хотел уточнить, успеваем ли мы к пятнице со сдачей отчёта.")
    }

    /// Сколько стоит один вопрос о выделении переднему приложению:
    /// пятьдесят подряд, среднее и худшее время — в журнал.
    func debugWritingHelpProbe() {
        let app = NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"
        var times: [Double] = []
        for _ in 0..<50 {
            let start = CFAbsoluteTimeGetCurrent()
            _ = SelectionReader.accessibilityText(timeout: 0.2)
            times.append((CFAbsoluteTimeGetCurrent() - start) * 1000)
        }
        let average = times.reduce(0, +) / Double(times.count)
        DebugLog.write(String(format: "помощь при письме: вопрос о выделении у «%@» — среднее %.2f мс, худшее %.2f мс",
                              app, average, times.max() ?? 0))
    }

    // MARK: - Переключатель окон

    private let switcherTap = SwitcherKeyTap()
    private var switcherSettingsObservation: AnyCancellable?
    private var switcherLockObservation: AnyCancellable?
    /// Перехватчик не встал — Универсального доступа ещё нет. Пробуем позже.
    private var switcherRetry: Timer?

    private func installWindowSwitcher() {
        let switcher = WindowSwitcher.shared
        switcherTap.onKey = { [weak self] action in self?.switcherKey(action) }
        switcher.onShow = { [weak self] in
            guard let self else { return }
            // Телесуфлер держат открытым, пока работают в чужих окнах:
            // переключатель его не сгоняет и работает без панели.
            guard self.state.overlay != .teleprompter else { return }
            self.router.set(.windowSwitcher)
        }
        switcher.onHide = { [weak self] in
            guard let self, self.state.overlay == .windowSwitcher else { return }
            self.router.close()
        }
        switcher.onEnd = { [weak self] in self?.switcherTap.isOpen = false }
        switcher.tabsEnabled = { [weak self] in self?.settings.windowSwitcherTabs ?? false }
        switcher.thumbnailsEnabled = { [weak self] in self?.settings.windowSwitcherThumbnails ?? false }
        // `objectWillChange` приходит до записи — читаем на следующем витке.
        switcherSettingsObservation = settings.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.updateSwitcherTap() }
        }
        // Пока клавиатуру чистят, ⌘Tab не значит ничего: перехватчик снят.
        switcherLockObservation = keyboardLock.$endsAt.sink { [weak self] _ in
            DispatchQueue.main.async { self?.updateSwitcherTap() }
        }
        updateSwitcherTap()
    }

    /// Перехватчик стоит, только пока переключатель включён и клавиатуру
    /// не чистят: на пути каждого нажатия в системе ему без дела не место.
    private func updateSwitcherTap() {
        switcherTap.trigger = settings.windowSwitcherTrigger
        let wanted = settings.windowSwitcherEnabled && !keyboardLock.isOn
        guard wanted else {
            switcherRetry?.invalidate()
            switcherRetry = nil
            if switcherTap.isRunning { switcherTap.stop() }
            WindowSwitcher.shared.cancel()
            return
        }
        guard !switcherTap.isRunning else { return }
        if switcherTap.start() {
            switcherRetry?.invalidate()
            switcherRetry = nil
        } else if switcherRetry == nil {
            // Доступ выдают руками в Системных настройках, сообщения об этом
            // нет — пробуем раз в десять секунд, пока не встанет.
            let timer = Timer(timeInterval: 10, repeats: true) { [weak self] _ in
                guard let self, AccessibilityAccess.isTrusted else { return }
                self.switcherRetry?.invalidate()
                self.switcherRetry = nil
                self.updateSwitcherTap()
            }
            timer.tolerance = 2
            RunLoop.main.add(timer, forMode: .common)
            switcherRetry = timer
        }
    }

    private func switcherKey(_ action: SwitcherKey) {
        let switcher = WindowSwitcher.shared
        switch action {
        case let .open(step):
            // Экран блокировки — не место списку окон: его видит любой.
            guard !lockScreenShown else {
                switcherTap.isOpen = false
                return
            }
            switcher.begin(step: step)
        case let .step(step): switcher.move(step)
        case let .tabs(down): switcher.enterTabs(down)
        case .commit: switcher.commit()
        case .cancel: switcher.cancel()
        case .swallow, .lost, .pass: break
        }
    }

    /// Переключатель без ⌘: открыть, листать и выбрать отладочными событиями.
    func debugSwitcher(_ action: SwitcherKey) {
        switcherKey(action)
    }

    /// Образцы вкладок у подсвеченного окна — для снимка ряда вкладок.
    func debugSwitcherDemoTabs() { WindowSwitcher.shared.debugDemoTabs() }

    /// Сколько стоит открытие: сбор окон и вкладки каждого браузера — в журнал.
    func debugSwitcherProbe() {
        DispatchQueue.global(qos: .userInitiated).async {
            let start = CFAbsoluteTimeGetCurrent()
            let items = SwitcherWindows.collect()
            let ms = (CFAbsoluteTimeGetCurrent() - start) * 1000
            let kinds = Dictionary(grouping: items, by: \.kind).mapValues(\.count)
            DebugLog.write("переключатель: «Запись экрана» \(WindowThumbnails.isAllowed ? "есть" : "нет") — миниатюры \(WindowThumbnails.isAllowed ? "снимаются" : "заменены значками")")
            DebugLog.write(String(format: "переключатель: сбор %.0f мс — окон %d, свёрнутых %d, приложений %d", ms,
                                  kinds[.window] ?? 0, kinds[.minimized] ?? 0, kinds[.app] ?? 0))
            // Кто из приложений отвечает Универсальному доступу дольше всех.
            for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
                let start = CFAbsoluteTimeGetCurrent()
                let count = DraggedWindow.windows(ofApp: app.processIdentifier).count
                DebugLog.write(String(format: "переключатель:   %@ — окон %d за %.1f мс", app.localizedName ?? "?",
                                      count, (CFAbsoluteTimeGetCurrent() - start) * 1000))
            }
            for bundleID in Set(items.compactMap(\.bundleID)) where BrowserTabs.family(of: bundleID) != nil {
                BrowserTabs.load(bundleID: bundleID) { result in
                    DebugLog.write("переключатель: \(bundleID) — \(result.summary)")
                }
            }
        }
    }

    // MARK: - Раскладка окон

    /// Окно, которое потащили, пока кнопка зажата. `nil` — ничего не тащат
    /// или тащат не окно.
    private var draggedWindow: DraggedWindow?
    /// Для этого нажатия окно уже искали: искать на каждом тике — дёргать
    /// чужое приложение десять раз в секунду.
    private var draggedWindowLooked = false
    private var draggedWindowElement: AXUIElement?
    private var resolvingDraggedWindow = false
    private var nextWindowProbe = Date.distantPast
    private var nextWindowResolve = Date.distantPast
    /// Быстро отпустили окно на чёлке, пока ждём Универсальный доступ.
    private var snapReleasePoint: CGPoint?
    private let windowResolveQueue = DispatchQueue(label: "com.trunook.window-snap", qos: .userInitiated)
    /// Окно, которое раскладываем: несомое или отпущенное над чёлкой.
    private var snapWindow: AXUIElement?
    /// Плитки раскладок по всему экрану и контур будущего окна — не в вырезе.
    private lazy var snapScreen: WindowSnapScreen = {
        let screen = WindowSnapScreen()
        screen.onChoose = { [weak self] target in self?.chooseWindowSnap(target) }
        screen.onCancel = { [weak self] in self?.closeWindowSnap() }
        return screen
    }()
    /// Выбор второго окна на остаток экрана.
    private let fillPicker = WindowFillPicker()
    /// Разметку листают отладочным событием: плитку выбирает шаг, а не курсор.
    private var snapSteppedByDebug = false

    /// На каждом тике: несут ли окно, не пора ли показать раскладки
    /// и не отпустили ли его над ними.
    private func updateWindowSnap(at cursor: CGPoint = NSEvent.mouseLocation) {
        // Накладку закрыли снаружи — щелчком мимо, другой панелью: разметка
        // уходит вместе с ней.
        if snapScreen.isShown, state.overlay != .windowSnap { closeWindowSnap() }
        // Окно отпустили над чёлкой — дальше ждём щелчка, нажатие ловит разметка.
        if snapScreen.model.clickMode {
            updateWindowSlot()
            return
        }
        guard input.isPrimaryPressed else {
            finishWindowSnap(at: cursor)
            return
        }
        guard settings.windowSnapEnabled, input.isDragging, !input.isDraggingData else { return }
        if !draggedWindowLooked {
            // Подстраховка, если глобальный монитор пропустил нажатие.
            beginWindowDrag(at: cursor)
        }
        guard let window = draggedWindow else { return }
        if !window.isMoving, Date() >= nextWindowProbe {
            nextWindowProbe = Date().addingTimeInterval(0.05)
            window.refresh()
        }
        guard window.isMoving else { return }

        resolveDraggedWindow(window)
        tryOpenWindowSnap(at: cursor)
        updateWindowSlot()
    }

    private func beginWindowDrag(at point: CGPoint) {
        resetWindowDrag()
        guard settings.windowSnapEnabled, !snapScreen.isShown else { return }
        draggedWindowLooked = true
        draggedWindow = DraggedWindow(pressedAt: point)
    }

    private func resetWindowDrag() {
        draggedWindow = nil
        draggedWindowLooked = false
        draggedWindowElement = nil
        resolvingDraggedWindow = false
        nextWindowProbe = .distantPast
        nextWindowResolve = .distantPast
        snapReleasePoint = nil
    }

    private func resolveDraggedWindow(_ window: DraggedWindow) {
        guard draggedWindowElement == nil, !resolvingDraggedWindow, Date() >= nextWindowResolve else { return }
        resolvingDraggedWindow = true
        windowResolveQueue.async { [weak self] in
            let element = window.resolve()
            DispatchQueue.main.async {
                guard let self, self.draggedWindow === window else { return }
                self.resolvingDraggedWindow = false
                self.nextWindowResolve = Date().addingTimeInterval(0.3)
                self.draggedWindowElement = element
                if let release = self.snapReleasePoint {
                    self.tryOpenWindowSnap(at: release)
                    if self.snapScreen.isShown { self.snapScreen.enterClickMode() }
                    self.resetWindowDrag()
                } else if self.input.isPrimaryPressed {
                    self.tryOpenWindowSnap(at: NSEvent.mouseLocation)
                }
            }
        }
    }

    private func tryOpenWindowSnap(at point: CGPoint) {
        // Поверх того, с чем работают руками, раскладки не открываем.
        guard settings.windowSnapEnabled, !input.isDraggingData, !snapScreen.isShown,
              state.overlay == nil, let element = draggedWindowElement,
              let geometry = host.geometryForWindowSnap(at: point) else { return }
        openWindowSnap(for: element, on: geometry)
    }

    private func openWindowSnap(for element: AXUIElement, on target: NotchGeometry? = nil) {
        guard let geometry = target ?? host.geometry else { return }
        fillPicker.close()
        snapWindow = element
        host.activate(geometry.displayID)
        // Накладка держит вырез занятым: мини-вид не раскроется под разметкой,
        // пока курсор над чёлкой. Сама она в вырезе ничего не рисует.
        router.set(.windowSnap)
        snapScreen.show(on: geometry.screen, notch: geometry.notchRect)
    }

    /// Плитка под курсором — по движению, а не только по тику: плитки
    /// мелкие, и подсветка, отстающая на десятую долю секунды, промахивается.
    private func updateWindowSlot() {
        guard snapScreen.isShown, !snapSteppedByDebug else { return }
        let cursor = NSEvent.mouseLocation
        if !snapScreen.model.clickMode, !snapScreen.contains(cursor) {
            // Окно унесли на другой экран — раскладывать здесь передумали.
            // Вернётся к чёлке — разметка откроется снова.
            DebugLog.write("окна: окно унесли с экрана — разметка закрыта")
            closeWindowSnap()
            return
        }
        let target = snapScreen.target(at: cursor)
        guard target != snapScreen.model.target else { return }
        snapScreen.model.target = target
        // Наведение на плашку экрана и есть выбор: дальше окно ведут к плитке,
        // и экран должен остаться выбранным, когда курсор с плашки ушёл.
        if case let .screen(index)? = target { chooseSnapScreen(index) }
        if target != nil { Haptics.tap(.alignment) }
    }

    private func chooseSnapScreen(_ index: Int) {
        guard snapScreen.model.screenIndex != index else { return }
        snapScreen.model.screenIndex = index
        let name = snapScreen.targetScreen?.localizedName ?? "?"
        DebugLog.write("окна: окно встанет на экран \(index) — \(name)")
    }

    /// Кнопку отпустили. Над плиткой — окно ложится по ней, над отменой —
    /// остаётся где было, над чёлкой — разметка ждёт щелчка.
    private func finishWindowSnap(at point: CGPoint) {
        // Нажатия не было — и заканчивать нечего. Иначе отпущенная кнопка
        // закрывала бы раскладки на каждом тике, кто бы их ни открыл.
        guard draggedWindowLooked, snapReleasePoint == nil else { return }
        if !snapScreen.isShown, let window = draggedWindow,
           settings.windowSnapEnabled, !input.isDraggingData,
           state.overlay == nil, host.geometryForWindowSnap(at: point) != nil {
            // Быстрый рывок и отпускание могли целиком уложиться между тиками.
            window.refresh()
            if window.isMoving {
                tryOpenWindowSnap(at: point)
                if !snapScreen.isShown {
                    resolveDraggedWindow(window)
                    if resolvingDraggedWindow {
                        snapReleasePoint = point
                        return
                    }
                }
            }
        }
        defer { resetWindowDrag() }
        guard snapScreen.isShown else { return }
        guard snapScreen.contains(point) else { closeWindowSnap(); return }
        switch snapScreen.target(at: point) {
        case let .slot(slot)?:
            applyWindowSnap(slot)
        case .cancel?:
            DebugLog.write("окна: отмена")
            closeWindowSnap()
        case let .screen(index)?:
            // Отпустили на плашке экрана — экран выбран, раскладку выбирают щелчком.
            chooseSnapScreen(index)
            snapScreen.model.target = nil
            snapScreen.enterClickMode()
        case nil:
            snapScreen.model.target = nil
            snapScreen.enterClickMode()
        }
    }

    /// Щелчок в режиме щелчка: мимо плиток — та же отмена.
    private func chooseWindowSnap(_ target: WindowSnapBoard.Target?) {
        // Щелчок по плашке экрана меняет экран и ждёт щелчка по плитке.
        if case let .screen(index)? = target {
            chooseSnapScreen(index)
            Haptics.tap(.alignment)
            return
        }
        guard case let .slot(slot)? = target else {
            DebugLog.write("окна: отмена щелчком")
            closeWindowSnap()
            return
        }
        applyWindowSnap(slot)
    }

    private func applyWindowSnap(_ slot: WindowSlot) {
        // Экран — выбранный плашкой: окно уезжает туда сразу по месту.
        guard let window = snapWindow, let screen = snapScreen.targetScreen else {
            closeWindowSnap()
            return
        }
        let frame = slot.frame(in: screen.visibleFrame)
        closeWindowSnap()
        DebugLog.write("окна: раскладка \(slot.rawValue) → \(NSStringFromRect(frame))")
        // С задержкой: система заканчивает перенос окна по отпусканию сама
        // и поставила бы его на место отпускания поверх нашей раскладки.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            DraggedWindow.place(window, in: frame, edges: slot.edges)
        }
        offerWindowFill(after: slot, placed: window, on: screen)
    }

    private func closeWindowSnap() {
        snapScreen.close()
        snapWindow = nil
        snapSteppedByDebug = false
        if state.overlay == .windowSnap { router.close() }
    }

    /// Окно легло на половину, треть, четверть или в угол — в свободных
    /// местах по очереди предложить другие окна. У угла мест три: после
    /// выбора на одно сразу спрашивается следующее. Esc или щелчок мимо
    /// обрывают цепочку.
    private func offerWindowFill(after slot: WindowSlot, placed: AXUIElement, on screen: NSScreen) {
        guard settings.windowFillEnabled, !slot.followUps.isEmpty else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            self?.offerNextFill(slot.followUps, placed: [placed], visible: screen.visibleFrame)
        }
    }

    /// Следующее место цепочки.
    ///
    /// Место ужимается по настоящим рамкам уже поставленных окон, а не по
    /// плану: приложение могло не дать окну ужаться. Читается дважды — при
    /// показе и при выборе: показ идёт, пока окно ещё дотягивается до своего
    /// минимума, а к щелчку оно уже стоит.
    private func offerNextFill(_ queue: [WindowSlot], placed: [AXUIElement], visible: CGRect) {
        guard let next = queue.first, !snapScreen.isShown else { return }
        let rest = Array(queue.dropFirst())
        let region = { WindowSlot.fit(next.frame(in: visible), avoiding: placed.compactMap(DraggedWindow.frame(of:))) }
        let frame = region()
        // Соседи не ужались и заняли место почти целиком — ставить некуда.
        guard frame.width >= 200, frame.height >= 150 else {
            DebugLog.write("окна: на \(next.rawValue) осталось \(Int(frame.width))×\(Int(frame.height)) — пропускаем")
            offerNextFill(rest, placed: placed, visible: visible)
            return
        }
        let candidates = WindowCandidates.list(excluding: placed)
        guard !candidates.isEmpty else {
            DebugLog.write("окна: на остаток ставить нечего")
            return
        }
        let total = placed.count + queue.count - 1
        let title = total > 1 ? tf("%@ · %d из %d", next.title, placed.count, total) : next.title
        fillPicker.show(candidates, in: frame, title: title) { [weak self] candidate in
            let target = region()
            DebugLog.write("окна: на \(next.rawValue) — \(candidate.appName) → \(NSStringFromRect(target))")
            DraggedWindow.place(candidate.element, in: target, edges: next.edges)
            DraggedWindow.raise(candidate.element)
            guard !rest.isEmpty else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                self?.offerNextFill(rest, placed: placed + [candidate.element], visible: visible)
            }
        }
    }

    /// Разметка без перетаскивания: первый вызов открывает её для переднего окна,
    /// каждый следующий подсвечивает следующую плитку, после последней —
    /// закрывает. На каждом шаге — снимок разметки.
    func debugStepWindowSlots() {
        let targets: [WindowSnapBoard.Target] = [.cancel] + WindowSnapBoard.cells.map { .slot($0.slot) }
        guard snapScreen.isShown else {
            guard let window = DraggedWindow.frontmost() else {
                DebugLog.write("окна: переднего окна нет")
                return
            }
            openWindowSnap(for: window)
            snapSteppedByDebug = true
            snapScreen.model.target = targets.first
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.snapScreen.snapshot() }
            return
        }
        guard let current = snapScreen.model.target, let index = targets.firstIndex(of: current),
              index + 1 < targets.count else {
            closeWindowSnap()
            return
        }
        snapScreen.model.target = targets[index + 1]
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.snapScreen.snapshot() }
    }

    /// Следующий экран в открытой разметке — проверить подсветку монитора
    /// без перетаскивания.
    func debugNextSnapScreen() {
        guard snapScreen.isShown, !snapScreen.screens.isEmpty else { return }
        chooseSnapScreen((snapScreen.model.screenIndex + 1) % snapScreen.screens.count)
    }

    /// Разметка для переднего окна сразу в режиме щелчка — как будто окно
    /// отпустили над чёлкой. Щёлкает человек.
    func debugWindowBoardClick() {
        guard let window = DraggedWindow.frontmost() else {
            DebugLog.write("окна: переднего окна нет")
            return
        }
        closeWindowSnap()
        openWindowSnap(for: window)
        snapScreen.enterClickMode()
    }

    /// Переднее окно — на левую половину, и предложение второго окна
    /// со снимком.
    func debugWindowFill() {
        guard let window = DraggedWindow.frontmost(), let screen = host.geometry?.screen else {
            DebugLog.write("окна: переднего окна нет")
            return
        }
        let frame = WindowSlot.leftHalf.frame(in: screen.visibleFrame)
        DraggedWindow.place(window, in: frame, edges: WindowSlot.leftHalf.edges)
        offerWindowFill(after: .leftHalf, placed: window, on: screen)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in self?.fillPicker.snapshot() }
    }

    /// Все раскладки по очереди на переднем окне — сверка в журнале,
    /// какие получились. В конце окно возвращается как было.
    func debugCycleWindowSlots() {
        guard let window = DraggedWindow.frontmost(), let screen = host.geometry?.screen,
              let original = DraggedWindow.frame(of: window) else {
            DebugLog.write("окна: переднего окна нет")
            return
        }
        for (index, slot) in WindowSlot.allCases.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(index) * 1.6) {
                let frame = slot.frame(in: screen.visibleFrame)
                DebugLog.write("окна: цикл \(slot.rawValue)")
                DraggedWindow.place(window, in: frame, edges: slot.edges)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(WindowSlot.allCases.count) * 1.6) {
            DraggedWindow.place(window, in: original)
        }
    }

    /// Разложить окно переднего приложения — проверка установки места
    /// и размера без рук.
    func debugApplyWindowSlot(_ slot: WindowSlot) {
        guard let window = DraggedWindow.frontmost(), let screen = host.geometry?.screen else {
            DebugLog.write("окна: переднего окна нет")
            return
        }
        let frame = slot.frame(in: screen.visibleFrame)
        DebugLog.write("окна: проба \(slot.rawValue) → \(NSStringFromRect(frame))")
        DraggedWindow.place(window, in: frame, edges: slot.edges)
    }

    // MARK: - Перерывы

    /// Пора напомнить о перерыве. Возврат — показано ли: вырез занят —
    /// напоминание подождёт следующего тика.
    ///
    /// Не поверх того, с чем работают руками, и не поверх другой плашки:
    /// напоминание — не срочность, оно подождёт полминуты. Окно на весь экран
    /// тоже ждёт: фильм и презентацию не прерываем.
    private func remindBreak(_ kind: BreakKind) -> Bool {
        let busy = state.overlay != nil || state.isHovered || state.isPinnedOpen || ring.isOpen
            || voice.phase != nil || activities.current != nil || weatherScenes.scene != nil
        if busy {
            DebugLog.write("перерывы: \(kind.rawValue) ждёт — вырез занят")
            return false
        }
        if CritterGate.isFullScreen(on: host.geometry?.screen) {
            DebugLog.write("перерывы: \(kind.rawValue) ждёт — окно на весь экран")
            return false
        }
        showBreak(kind)
        return true
    }

    /// Плашка и сценка кота разом.
    private func showBreak(_ kind: BreakKind) {
        critter.cancel()
        activities.present(.breakReminder(kind))
        Haptics.tap(.levelChange)
        // Котик — если у экрана есть чёлка, из-за которой выходить,
        // и человек не просил меньше движения.
        guard host.metrics?.hasNotch == true, !MotionPreference.shared.reduceMotion else { return }
        if let metrics = host.metrics {
            critter.islandWidth = notchSnapshot.size(metrics: metrics).width
        }
        // Как отладочная: штатный выход кота по расписанию она не переносит.
        critter.play(kind.act, debug: true)
    }

    /// Напоминание сразу, в обход счёта и занятости.
    func debugBreak(_ kind: BreakKind) {
        router.close()
        activities.dismiss()
        breaks.debugAwait(kind)
        showBreak(kind)
    }

    /// Подсветка на строке вставки, а следующий вызов — то же, что Tab.
    ///
    /// Нажать Tab из сессии нечем: синтетические нажатия до Carbon
    /// не доходят. Ходим тем же путём, что и клавиша, — иначе проверялся бы
    /// не он.
    func debugPasteRow() {
        guard state.overlay == .assistant else {
            DebugLog.write("вставка: панель разговора закрыта")
            return
        }
        if assistant.highlightedAnswerAction != .paste {
            assistant.highlightedCommandID = nil
            assistant.highlightedAnswerAction = .paste
            showHintForHighlight()
            DebugLog.write("вставка: подсветка на строке вставки")
            return
        }
        _ = cycleModel()
    }

    /// Куда попадёт вставка в переднем приложении — словами в журнал.
    func debugPasteProbe() {
        guard let app = NSWorkspace.shared.frontmostApplication else {
            DebugLog.write("вставка: переднего приложения нет")
            return
        }
        let name = app.localizedName ?? "?"
        let pid = app.processIdentifier
        DispatchQueue.global(qos: .userInitiated).async {
            DebugLog.write("вставка в \(name): \(PasteTarget.probe(pid: pid))")
        }
    }

    /// Ответ на напоминание кнопкой в плашке.
    ///
    /// У воды галочка значит не «отстань», а «попил» — и следом спрашивает
    /// сколько. Счёт до следующего напоминания при этом начинается сразу,
    /// не дожидаясь записи: человек воду выпил, даже если закроет ползунок
    /// не записав.
    private func answerBreak(_ kind: BreakKind, done: Bool) {
        breaks.answer(kind, done: done)
        if case .breakReminder? = activities.current?.kind { activities.dismiss() }
        Haptics.tap(.levelChange)
        guard kind == .water, done else { return }
        openWater()
    }

    /// Нажали кнопку ответа на плашке: `yes` — главное действие, иначе второе.
    ///
    /// Одной точкой на все ждущие плашки: вид события приходит из вёрстки,
    /// и разбирать его здесь дешевле, чем заводить по замыканию на случай —
    /// службы и так все под рукой именно тут.
    func answerActivity(_ kind: Activity.Kind, yes: Bool) {
        switch kind {
        case let .breakReminder(breakKind):
            answerBreak(breakKind, done: yes)
        case .agentConfirm:
            activities.dismiss()
            Haptics.tap(.levelChange)
            yes ? confirmPendingAction() : declinePendingAction()
        case let .reminderDue(item):
            answerReminder(item, done: yes)
        case .timer:
            answerTimer(more: yes)
        case let .incomingCall(invite):
            answerCall(invite, accept: yes)
        case let .external(notice):
            answerExternal(notice, yes: yes)
        case let .systemNotice(notice):
            answerSystemNotice(notice, primary: yes)
        case let .meeting(item, _):
            guard yes, let url = item.link?.url else { return }
            activities.dismiss()
            join(url)
        default:
            break
        }
    }

    private func answerSystemNotice(_ notice: SystemNotice, primary: Bool) {
        guard case let .systemNotice(current)? = activities.current?.kind, current == notice else { return }
        activities.dismiss()
        if case let .agent(work) = notice {
            if primary { work.open() }
            return
        }
        if let url = notice.settingsURL {
            if primary { NSWorkspace.shared.open(url) }
            return
        }
        guard case let .disk(volume) = notice else { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard volume.isMounted else {
                DispatchQueue.main.async { self?.activities.present(.command(text: t("Диск уже отключён"), state: .failed)) }
                return
            }
            if primary {
                DispatchQueue.main.async { NSWorkspace.shared.open(volume.url) }
                return
            }
            do {
                try NSWorkspace.shared.unmountAndEjectDevice(at: volume.url)
                DispatchQueue.main.async { self?.activities.present(.command(text: t("Диск извлечён"), state: .done)) }
            } catch {
                DebugLog.write("диск: извлечение не удалось: \(error.localizedDescription)")
                DispatchQueue.main.async { self?.activities.present(.command(text: t("Не удалось извлечь диск"), state: .failed)) }
            }
        }
    }

    /// «Готово» и «Через 15 минут» у наступившего напоминания.
    ///
    /// Отложенное переносится в самом хранилище, а не запоминается у нас:
    /// приложение живёт не круглые сутки, а напоминание, отложенное только
    /// в памяти выреза, исчезло бы вместе с перезапуском.
    private func answerReminder(_ item: CalendarItem, done: Bool) {
        activities.dismiss()
        Haptics.tap(.levelChange)
        let ok = done
            ? calendar.completeReminder(id: item.id)
            : calendar.snoozeReminder(id: item.id, byMinutes: 15)
        if ok {
            flash.show(done ? t("Напоминание выполнено") : t("Отложено на 15 минут"))
            calendar.refresh()
        } else {
            flash.show(t("Не вышло изменить напоминание"))
        }
    }

    /// Включить или выключить входящие и звонки вслед за настройками.
    private func syncAgentWork() {
        let auto = settings.caffeineEnabled && settings.autoCaffeineForAI
        if auto || settings.agentWorkNotices { agentWork.start() } else { agentWork.stop() }
        wake.setAutomaticWork(auto && agentWork.isWorking)
    }

    private func syncSources() {
        syncAgentWork()
        if !settings.agentWorkNotices {
            activities.removeSystemNotices { if case .agent = $0 { return true }; return false }
        }
        if settings.inboxEnabled != inboxWasEnabled {
            inboxWasEnabled = settings.inboxEnabled
            inboxWasEnabled ? inbox.start() : inbox.stop()
        }
        if settings.callsEnabled != callsWereEnabled {
            callsWereEnabled = settings.callsEnabled
            callsWereEnabled ? calls.start() : calls.stop()
        }
    }

    /// Показать присланное снаружи.
    ///
    /// Плашкой, а не системным баннером: у баннера свои кнопки, свой звук
    /// и своя очередь, а смысл затеи в том, чтобы вопрос стоял там же,
    /// где человек и так следит за временем и встречами.
    private func present(_ notice: ExternalNotice) {
        // Встречу, о которой Trunook напоминает сам, вторая плашка
        // не объявляет: Exchange бывает подключён и к macOS, и к Trudaybook.
        if !notice.waitsForAnswer, settings.calendarEnabled,
           let item = notice.sameMeeting(in: calendar.upcoming) {
            DebugLog.write("входящие: «\(item.title)» уже в своём календаре — вторая плашка не показана")
            return
        }
        if notice.waitsForAnswer { waitingNotice = notice }
        activities.present(.external(notice))
        // Залп по просьбе снаружи — не чаще раза в минуту: картинка
        // безобидна, но чужой скрипт в цикле не должен устроить салют.
        if notice.celebrates, Date().timeIntervalSince(externalCelebratedAt) > 60 {
            externalCelebratedAt = Date()
            onCelebrate?()
        }
    }

    /// Когда последний раз стреляли конфетти по присланному уведомлению.
    private var externalCelebratedAt = Date.distantPast

    /// Нажали кнопку присланного уведомления.
    ///
    /// Ответ уходит строкой в файл, который назвал приславший, — и это
    /// всё, что вырез делает по чужой указке. Ни ссылок, ни команд
    /// из уведомления он не исполняет: за кнопку нажимает человек,
    /// но содержимое кнопки пришло снаружи.
    private func answerExternal(_ notice: ExternalNotice, yes: Bool) {
        guard case let .external(current)? = activities.current?.kind, current.id == notice.id else { return }
        activities.dismiss()
        Haptics.tap(.levelChange)
        if waitingNotice?.id == notice.id { waitingNotice = nil }
        let action = yes ? notice.actions.first : notice.actions.dropFirst().first
        guard let action else { return }
        // «Показать превью» — письмо прямо здесь, а не ответ: решать,
        // что с ним делать, можно только прочитав.
        if notice.isLocal(action) {
            openLetter(notice)
            return
        }
        sendExternalAnswer(notice, action)
    }

    private func sendExternalAnswer(_ notice: ExternalNotice, _ action: ExternalNotice.Action) {
        let written = inbox.reply(to: notice, answer: action.id)
        flash.show(written ? tf("Ответ отправлен: %@", action.title) : action.title)
    }

    // MARK: - Превью письма

    /// Письмо из плашки — накладкой с текстом и кнопкой «Открыть в Trudaybook».
    func openLetter(_ notice: ExternalNotice) {
        letter.notice = notice
        DebugLog.write("превью письма: \(notice.source)")
        router.set(.letter)
    }

    /// Кнопка под превью: ответ уходит тем же путём, что с плашки.
    private func answerLetter(_ notice: ExternalNotice, _ action: ExternalNotice.Action) {
        router.close()
        Haptics.tap(.levelChange)
        sendExternalAnswer(notice, action)
        // Письмо открывается в Trudaybook — туда человек и идёт. Вперёд его
        // выводим мы: нажатие было у нас, и macOS отдаст фокус охотнее,
        // чем приложению, которое само себя поднимает из фона.
        if action.opensApp || action.id == "open",
           notice.replyPath?.contains("/Trudaybook/") == true,
           let app = NSRunningApplication.runningApplications(withBundleIdentifier: TrudaybookFeed.bundleID).first {
            app.activate()
        }
    }

    /// Нажали «Ответить» или «Отклонить» на входящем звонке.
    private func answerCall(_ invite: CallInvite, accept: Bool) {
        activities.dismiss()
        Haptics.tap(.levelChange)
        guard calls.answer(invite, accept: accept) else {
            flash.show(t("Не вышло нажать в приложении"))
            return
        }
        // Ответивший человек идёт разговаривать, а не смотреть в вырез:
        // само приложение выводим вперёд — трубку сняли в нём.
        if accept {
            NSRunningApplication.runningApplications(withBundleIdentifier: invite.app.bundleID)
                .first?.activate()
        }
    }

    /// Сколько минут было на таймере, который только что отзвонил.
    private var finishedTimerMinutes = 5

    /// «Ещё 5 минут» и «Повторить» у вышедшего времени.
    ///
    /// Оба завода идут через `select`, а не через `extend`: помидор после
    /// звонка сам готовит следующую фазу, и прибавка легла бы к ней —
    /// «ещё пять минут» после работы превращалось в десятиминутный
    /// перерыв. Поймано живьём на журнале: «таймер: продлён до 10 мин».
    private func answerTimer(more: Bool) {
        activities.dismiss()
        Haptics.tap(.levelChange)
        let minutes = more ? 5 : finishedTimerMinutes
        timer.select(minutes: minutes)
        timer.start()
        flash.show(more ? t("Ещё 5 минут") : tf("Таймер заново: %d мин", minutes))
    }

    /// Когда последний раз проверяли, на месте ли ждущая плашка.
    private var breakCheckedAt = Date.distantPast

    /// Вопрос, на который не ответили, возвращается, как только вырез
    /// освободится: его убирает любая открытая панель и перебивает важная
    /// плашка, а пропасть без ответа он не должен.
    ///
    /// Одна проверка на всех ждущих — перерыв, предложение модели,
    /// присланное снаружи. Вечных плашек ради этого не нужно: вечная
    /// занимает вырез насмерть и своим высоким приоритетом отбрасывает
    /// встречу и вышедшее время.
    private func keepWaitingActivities() {
        guard Date().timeIntervalSince(breakCheckedAt) >= 1 else { return }
        breakCheckedAt = Date()
        guard notchIsFree else { return }

        // Порядок — по тому, кто кого дольше ждёт. Предложение модели держит
        // разговор: пока на него не ответили, круг помощника стоит.
        // Присланное снаружи держит чужой скрипт. Перерыв не держит никого,
        // поэтому идёт последним.
        deferredWaitingActivities.removeAll { $0.until <= Date() }
        if let action = assistant.pending, pendingAnswer != nil, !isWaitingDeferred(.agentConfirm(action)) {
            activities.present(.agentConfirm(action))
        } else if let notice = waitingNotice, !isWaitingDeferred(.external(notice)) {
            activities.present(.external(notice))
        } else if let kind = breaks.awaiting {
            activities.present(.breakReminder(kind))
        }
    }

    /// Вырез ничем не занят и никому не мешает.
    private var notchIsFree: Bool {
        activities.current == nil && state.overlay == nil && !state.isHovered
            && !state.isPinnedOpen && !ring.isOpen && voice.phase == nil
    }

    /// Присланный вопрос, на который ещё не ответили.
    ///
    /// Держится здесь, а не в самой службе: служба читает папку и про
    /// показ ничего не знает, а вернуть вопрос на экран надо ровно тому,
    /// кто следит за тем, свободен ли вырез.
    private var waitingNotice: ExternalNotice?

    /// Смахнутый вопрос ещё ждёт ответа. Откладываем повторный показ на
    /// обычный срок плашки, чтобы она не возвращалась сразу под курсор.
    private var deferredWaitingActivities: [(kind: Activity.Kind, until: Date)] = []

    private func isWaitingDeferred(_ kind: Activity.Kind) -> Bool {
        deferredWaitingActivities.contains { $0.kind == kind && $0.until > Date() }
    }

    private func dismissActivity(_ activity: Activity) {
        guard activities.current?.id == activity.id else { return }
        switch activity.kind {
        case .shelf:
            dismissShelfChip()
        case let .breakReminder(kind):
            // Закрытый перерыв пропущен, следующий начнётся по расписанию.
            breaks.answer(kind, done: false)
            activities.dismiss()
        case .agentConfirm, .external:
            if activity.kind.waitsForDecision {
                deferredWaitingActivities.removeAll { $0.kind == activity.kind || $0.until <= Date() }
                deferredWaitingActivities.append((activity.kind, Date().addingTimeInterval(activity.duration)))
            }
            activities.dismiss()
        default:
            activities.dismiss()
        }
        Haptics.tap(.levelChange)
        host.updateInteractiveRect()
        updateWindowInteractivity()
    }

    func debugDismissActivity() {
        if let activity = activities.current { input.debugActivitySwipeUp(id: activity.id) }
    }

    // MARK: - Событие обратного отсчёта

    private var countdownCheckedAt = Date.distantPast

    /// Наступило событие отсчёта — плашка с его названием и залп конфетти,
    /// один раз на дату.
    ///
    /// Только пока плитка отсчёта стоит на главном экране: убранная плитка —
    /// значит, событие человеку больше не нужно. Наступившее больше суток
    /// назад не празднуется: приложение было выключено, и залп через три дня
    /// после отпуска — не праздник, а недоразумение.
    private func checkCountdownReached() {
        guard Date().timeIntervalSince(countdownCheckedAt) >= 1 else { return }
        countdownCheckedAt = Date()
        guard let date = settings.countdownEventDate, date <= Date(),
              settings.countdownCelebratedDate != date,
              settings.homeWidgets.contains(where: { $0.kind == .countdown })
        else { return }
        guard Date().timeIntervalSince(date) < 24 * 3600 else {
            settings.countdownCelebratedDate = date
            return
        }
        // Под открытой панелью плашку не видно — подождём, пока закроют.
        guard state.overlay == nil else { return }
        settings.countdownCelebratedDate = date
        celebrateCountdown()
    }

    private func celebrateCountdown() {
        router.close()
        activities.present(.countdownReached(title: settings.countdownEventTitle))
        Haptics.tap(.levelChange)
        onCelebrate?()
        DebugLog.write("отсчёт: событие наступило")
    }

    func debugCountdownReached() { celebrateCountdown() }

    // MARK: - Погодные сценки

    /// Можно ли сыграть погодную сценку. Те же условия, что у кота, плюс
    /// сам кот: двум сценкам в одной чёлке тесно.
    private var weatherSceneGate: CritterGate {
        CritterGate(
            enabled: settings.weatherScenesEnabled && settings.weatherEnabled,
            isIdle: Self.allowsWeatherScene(notchSnapshot) && critter.act == nil,
            hasNotch: host.metrics?.hasNotch == true,
            reduceMotion: MotionPreference.shared.reduceMotion,
            lowPower: PowerPreference.shared.saving,
            idleSeconds: weatherScenes.pendingIsDebug ? 0 : CritterGate.secondsSinceInput,
            fullScreen: CritterGate.isFullScreen(on: host.geometry?.screen)
        )
    }

    /// Когда последний раз спрашивали, можно ли сыграть отложенную сценку:
    /// проверка окна на весь экран обходит список окон, и на каждом тике
    /// её делать незачем.
    private var weatherSceneCheckedAt = Date.distantPast

    /// На каждом тике: перебить идущую сценку, если вырезу есть что
    /// показать, или сыграть отложенную, если стало можно.
    private func updateWeatherScene() {
        if weatherScenes.scene != nil {
            let snapshot = notchSnapshot
            let busy = !settings.weatherScenesEnabled || !Self.allowsWeatherScene(snapshot)
            if busy {
                weatherScenes.cancel()
            } else if let metrics = host.metrics {
                weatherScenes.noteIsland(snapshot.size(metrics: metrics))
            }
            return
        }
        guard weatherScenes.pending != nil,
              Date().timeIntervalSince(weatherSceneCheckedAt) >= 2,
              let scene = weatherScenes.due() else { return }
        weatherSceneCheckedAt = Date()
        // Дёшево отсеять занятый вырез до обхода окон.
        guard Self.allowsWeatherScene(notchSnapshot), critter.act == nil else { return }
        let gate = weatherSceneGate
        guard gate.canPlay else {
            DebugLog.write("погода: сценка ждёт — \(gate.reason)")
            return
        }
        weatherScenes.play(scene)
    }

    /// Сценке место — в свободной чёлке или под плашкой о самой погоде:
    /// при смене погоды вырез раскрывается ею, и сценка идёт вместе с ней,
    /// капая из-под её края, а не дожидается, пока она уйдёт.
    static func allowsWeatherScene(_ snapshot: NotchSnapshot) -> Bool {
        switch snapshot.presentation {
        case .collapsed: return true
        case .activity:
            if case .weather = snapshot.content.activity?.kind { return true }
            return false
        default: return false
        }
    }

    /// Смена погоды тем же путём, что и настоящая: плашка о погоде и сценка
    /// из очереди, со всеми условиями показа. В обход шла бы сценка без
    /// плашки — а у человека их всегда две вместе.
    func debugWeatherScene(_ scene: WeatherArt.Scene?) {
        let scene = scene ?? WeatherArt.Scene.allCases.randomElement() ?? .rain
        DebugLog.write("погода: проверка сценки — \(weatherSceneGate.reason)")
        critter.cancel()
        weatherScenes.queue(scene, force: true)
        weatherSceneCheckedAt = .distantPast
        let alert = weather.alert(for: scene)
        activities.present(.weather(text: alert.text, symbol: alert.symbol))
    }

    func debugCritter(_ act: NotchCritter.Act?) {
        DebugLog.write("кот: проверка — \(critterGate.reason)")
        critterForced = true
        critter.play(act, debug: true)
        updateCritterGaze()
    }

    // MARK: - Срок хранения записей

    private func installAudioRetention() {
        purgeExpiredAudio()
        retentionTimer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in
            self?.purgeExpiredAudio()
        }
        retentionTimer?.allowCoalescing()
        // `objectWillChange` приходит до записи значения — поэтому через
        // очередь главного потока: к этому мигу настройка уже новая.
        retentionObservation = settings.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, settings.audioRetentionDays != lastRetentionDays else { return }
                purgeExpiredAudio()
            }
    }

    /// Удаляет записи старше срока хранения. Текст заметок остаётся.
    ///
    /// По сроку удаляется **насовсем**, а не в Корзину: срок заводят, чтобы
    /// освободить место, а Корзина его не освобождает. Руками — в Корзину,
    /// см. `deleteAudio`.
    private func purgeExpiredAudio() {
        let days = settings.audioRetentionDays
        lastRetentionDays = days
        guard days > 0 else { return }
        var removed = 0
        for note in notes.expiredAudio(days: days) {
            // Хранилище не подключено — файл может лежать там, куда сейчас
            // не дотянуться. Путь не трогаем: следующая чистка его найдёт.
            if !note.audio.hasPrefix("/"), obsidian.vault?.isReachable != true { continue }
            if player.isPlaying(note.id) { player.stop() }
            if let url = audioURL(of: note) {
                do {
                    try FileManager.default.removeItem(at: url)
                } catch {
                    DebugLog.write("запись: файл заметки \(note.id) не удалился — \(error.localizedDescription)")
                    continue
                }
            }
            notes.clearAudio(note)
            removed += 1
        }
        guard removed > 0 else { return }
        DebugLog.write("запись: по сроку \(days) дн. удалено записей \(removed)")
        obsidian.sync(manual: false)
    }

    private func trashAudio(of note: Note) {
        guard let url = audioURL(of: note) else {
            // Файла на месте нет: хранилище отключено или запись убрали
            // руками. Молча — человек удаляет заметку, а не разбирается
            // с хранилищем.
            DebugLog.write("запись: файла \(note.audio) нет, удалять нечего")
            return
        }
        // Играющую запись сперва глушим: удалять то, что звучит, — верный
        // способ получить тишину без объяснений.
        if player.isPlaying(note.id) { player.stop() }
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            DebugLog.write("запись: файл заметки \(note.id) унесён в Корзину")
        } catch {
            DebugLog.write("запись: файл не унёсся — \(error.localizedDescription)")
        }
    }

    /// Заметка из записи готова.
    ///
    /// Показывается ровно так же, как сохранённое выделение, и по той же
    /// причине: мест два. При открытой накладке плашка события не видна
    /// вовсе — накладка важнее плашки по расчёту состояния; при закрытой,
    /// наоборот, не видно панели.
    private func announceRecording(_ note: Note, warning: String?) {
        // Предупреждение вместо имени заметки, а не вместе с ним: место
        // в плашке одно, и «почему нет текста» человеку нужнее, чем название,
        // которое он и так увидит в списке.
        announce(warning ?? tf("Заметка готова: %@", note.title))
    }

    private func announce(_ text: String) {
        if state.overlay == nil {
            activities.present(.command(text: text, state: .done))
        } else {
            flash.show(text)
        }
    }

    /// Свежую запись истории — в заметки. То же, что кнопка в строке списка
    /// и на плашке о копировании; нажать их из сессии нечем.
    func debugSaveNewestClipboardToNotes() {
        guard let entry = clipboard.entries.first else {
            DebugLog.write("буфер: пусто, сперва что-нибудь скопируйте")
            return
        }
        saveClipboardToNotes(entry)
    }

    func useClipboard(_ entry: ClipboardEntry) {
        // Панель закрывается до вставки: вставлять человек собирается в то,
        // что под ней. Цель берётся до закрытия — оно её и обнуляет.
        let destination = clipboardTarget
        closeOverlay()
        clipboard.use(entry, into: destination)
    }

    // MARK: - Полка

    /// Связывает зону приёма с вырезом. Ставится один раз: само окно приёма
    /// переживает перестройку геометрии, меняются только его размеры.
    private func installShelf() {
        shelfDrop.onEnter = { [weak self] urls in
            guard let self else { return }
            // Файлы ведут над чёлкой — раскрываем полку разделами, чтобы
            // человек видел, куда роняет и что с файлами станет.
            self.shelf.pruneMissing()
            self.state.shelfDropUnpacks = ShelfFileActions.unpacks(urls)
            ConvertTools.refresh()
            self.state.shelfDropCanConvert = self.shelfConversionTask == nil
                && !Converters.options(for: urls, available: ConvertTools.available).isEmpty
            self.state.shelfDropZone = .shelf
            self.state.isShelfDropTarget = true
            self.router.set(.shelf)
        }
        shelfDrop.onMove = { [weak self] point in
            guard let self, let zone = self.shelfZone(at: point), zone != self.state.shelfDropZone else { return }
            self.state.shelfDropZone = zone
            Haptics.tap(.alignment)
        }
        shelfDrop.onExit = { [weak self] in
            // Полку не закрываем: человек мог обвести файл мимо панели
            // и вести обратно. Закроется она как все накладки — по уходу
            // курсора за её границы.
            self?.state.isShelfDropTarget = false
        }
        shelfDrop.onDrop = { [weak self] urls, point in
            guard let self else { return false }
            self.state.isShelfDropTarget = false
            let zone = self.shelfZone(at: point) ?? .shelf
            DebugLog.write("полка: уронили в раздел \(zone)")
            guard zone == .shelf else {
                self.perform(zone, on: urls)
                return true
            }
            if self.shelfConversionTask == nil { self.state.shelfConversion = nil }
            let added = self.shelf.add(urls)
            if added > 0 {
                Haptics.tap()
                // Новый файл — снова есть о чём напомнить, даже если прошлое
                // напоминание человек убрал крестиком.
                self.shelfChipDismissed = false
            }
            self.router.set(.shelf)
            return added > 0
        }
    }

    /// Раздел полки под точкой экрана. Пока окно приёма не раздалось
    /// до панели — никакого: полоска по чёлке уже панели, и горизонталь
    /// в ней значила бы не то.
    private func shelfZone(at point: CGPoint) -> ShelfDropZone? {
        guard let geometry = host.geometry, let metrics = host.metrics else { return nil }
        let size = NotchSizing.size(
            presentation: .shelf,
            content: NotchContent(shelfCount: ShelfPanel.columns * ShelfPanel.visibleRows),
            metrics: metrics
        )
        let frame = geometry.windowFrame(contentSize: size)
        guard point.y >= frame.minY - 1 else { return nil }
        return ShelfDropZone.at(x: point.x - frame.minX, width: frame.width)
    }

    /// Файлы уронили не на полку, а в раздел действия.
    ///
    /// Полка закрывается сразу: итог сообщает плашка, а плашку накладка
    /// закрывает собой.
    private func perform(_ zone: ShelfDropZone, on urls: [URL]) {
        if zone == .convert {
            // Отмена выбора оставляет файлы доступными на полке.
            if shelf.add(urls) > 0 { shelfChipDismissed = false }
            chooseShelfConversion(urls)
            return
        }
        router.close()
        switch zone {
        case .shelf, .convert:
            break
        case .archive:
            let unpacks = ShelfFileActions.unpacks(urls)
            activities.present(.command(text: unpacks ? t("Распаковываю…") : t("Сжимаю…"), state: .running))
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                var made: [URL] = []
                var failed = false
                do {
                    if unpacks {
                        for archive in urls { made.append(try ShelfFileActions.unarchive(archive)) }
                    } else {
                        made.append(try ShelfFileActions.archive(urls))
                    }
                } catch {
                    failed = true
                }
                DispatchQueue.main.async {
                    guard let self else { return }
                    if failed {
                        self.activities.present(.command(
                            text: unpacks ? t("Не удалось распаковать") : t("Не удалось сжать"), state: .failed
                        ))
                        return
                    }
                    DebugLog.write("полка: готово — \(made.map(\.lastPathComponent))")
                    let text = made.count == 1
                        ? made[0].lastPathComponent
                        : tf("Распаковано архивов: %d", made.count)
                    self.activities.present(.command(text: text, state: .done))
                }
            }
        case .share:
            shareToCloud(urls)
        case .trash:
            ShelfFileActions.trash(urls) { [weak self] moved in
                guard let self else { return }
                self.shelf.pruneMissing()
                self.refreshShelfChip()
                guard moved > 0 else {
                    self.activities.present(.command(text: t("Не удалось переместить в Корзину"), state: .failed))
                    return
                }
                Haptics.tap()
                self.activities.present(.command(
                    text: urls.count == 1 ? tf("В Корзине: %@", urls[0].lastPathComponent) : tf("В Корзине: %d", moved),
                    state: .done
                ))
            }
        }
    }

    /// Ссылки iCloud на файлы — в буфер обмена, по строке на файл.
    ///
    /// Плашка «Загружаю в iCloud…» висит, пока файл едет на сервер: без неё
    /// минута ожидания выглядела бы как отказ.
    private func shareToCloud(_ urls: [URL]) {
        guard CloudShare.isAvailable else {
            activities.present(.command(text: t("iCloud Drive выключен"), state: .failed))
            return
        }
        activities.present(.command(text: t("Копирую в iCloud…"), state: .running))
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var links: [URL] = []
            var failure: CloudShare.Failure?
            for url in urls {
                do {
                    links.append(try CloudShare.publish(url, onUploading: {
                        DispatchQueue.main.async {
                            self?.activities.present(.command(text: t("Загружаю в iCloud…"), state: .running))
                        }
                    }, onQueued: {
                        // Плашка ожидания уходит через пять минут, а ждать
                        // бывает дольше: говорим прямо, что ссылка придёт сама.
                        DispatchQueue.main.async {
                            self?.activities.present(.command(
                                text: t("iCloud загружает файл — ссылка скопируется, когда будет готова"),
                                state: .running
                            ))
                        }
                    }))
                } catch {
                    failure = error as? CloudShare.Failure ?? .other(error.localizedDescription)
                    break
                }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                if let failure {
                    let text: String
                    switch failure {
                    case .noDrive: text = t("iCloud Drive выключен")
                    case .timedOut: text = t("iCloud за час так и не загрузил файл")
                    case .other: text = t("Не удалось получить ссылку")
                    }
                    // Ссылки, что успели, всё равно в буфере: терять их незачем.
                    if !links.isEmpty { self.copyLinks(links) }
                    self.activities.present(.command(text: text, state: .failed))
                    return
                }
                self.copyLinks(links)
                Haptics.tap()
                self.activities.present(.command(
                    text: links.count == 1 ? t("Ссылка скопирована") : tf("Ссылок скопировано: %d", links.count),
                    state: .done
                ))
            }
        }
    }

    private func copyLinks(_ links: [URL]) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(links.map(\.absoluteString).joined(separator: "\n"), forType: .string)
    }

    /// Разделы полки, как при перетаскивании: первый вызов открывает, каждый
    /// следующий подсвечивает следующий раздел, после последнего — закрывает.
    func debugStepShelfZones() {
        guard state.isShelfDropTarget else {
            state.shelfDropUnpacks = false
            state.shelfDropCanConvert = true
            state.shelfDropZone = .shelf
            state.isShelfDropTarget = true
            router.set(.shelf)
            return
        }
        guard let next = ShelfDropZone(rawValue: state.shelfDropZone.rawValue + 1) else {
            state.isShelfDropTarget = false
            router.close()
            return
        }
        state.shelfDropZone = next
    }

    /// Папка пробных файлов. В кэше, а не на рабочем столе: там iCloud
    /// и чужие файлы, а пробы должны трогать только своё.
    private static var debugShelfFolder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TrunookShelfProbe", isDirectory: true)
    }

    /// Действие раздела на пробных файлах — тем же путём, что и падение файла.
    func debugShelfAction(_ zone: ShelfDropZone, unpack: Bool) {
        let folder = Self.debugShelfFolder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if unpack {
            let archives = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
                .filter(ShelfFileActions.isArchive)
            guard !archives.isEmpty else {
                DebugLog.write("полка: проба — архивов нет, сначала shelfZip")
                return
            }
            perform(zone, on: archives)
            return
        }
        let stamp = Int(Date().timeIntervalSince1970)
        if zone == .convert {
            if case .choosing(let request) = state.shelfConversion,
               request.urls.allSatisfy({ $0.deletingLastPathComponent().path == folder.path }),
               let pdf = request.options.first(where: { $0.job == .format("pdf") }) {
                convertShelf(pdf)
                return
            }
            let url = folder.appendingPathComponent("конвертация-\(stamp).md")
            try? "# Проверка полки\n\n- Конвертация файлов".write(to: url, atomically: true, encoding: .utf8)
            perform(zone, on: [url])
            return
        }
        let files = ["заметка", "список"].map { name -> URL in
            let url = folder.appendingPathComponent("\(name)-\(stamp).txt")
            try? "проба полки \(stamp)\n".write(to: url, atomically: true, encoding: .utf8)
            return url
        }
        perform(zone, on: zone == .archive ? files : [files[0]])
    }

    /// Зона приёма: в покое — полоска ровно по чёлке, при перетаскивании
    /// раздаётся до размера панели полки.
    ///
    /// Полоска узкая не для красоты: окно, принимающее файлы, ест нажатия
    /// в своих границах, и позволить себе это можно только под самой чёлкой,
    /// где меню-бар пуст по устройству железа.
    private func rebuildShelfDrop(geometry: NotchGeometry, metrics: NotchMetrics) {
        guard settings.shelfEnabled else {
            shelfDrop.hide()
            return
        }
        // Растём сразу под полную полку, а не под нынешнее число файлов:
        // размер меняется посреди перетаскивания, и мишень не должна
        // съезжать под курсором.
        let grown = NotchSizing.size(
            presentation: .shelf,
            content: NotchContent(shelfCount: ShelfPanel.columns * ShelfPanel.visibleRows),
            metrics: metrics
        )
        // Полоска спускается ниже чёлки, и это не запас на промах.
        // Курсор, задержанный у самой верхней кромки во время перетаскивания,
        // система понимает как жест переключения пространств и открывает
        // Mission Control. Отменить жест нечем, поэтому файл надо перехватить
        // раньше, чем он дойдёт до кромки: заход в полоску немедленно
        // раскрывает зону приёма вниз, и вести к кромке уже незачем.
        let strip = geometry.notchRect.insetBy(dx: 0, dy: -Self.dropStripReach / 2)
            .offsetBy(dx: 0, dy: -Self.dropStripReach / 2)

        shelfDrop.update(
            collapsed: strip,
            grown: geometry.windowFrame(contentSize: grown)
        )
    }

    // MARK: - Таймер

    func openTimer() {
        guard settings.timerEnabled else { return }
        router.set(.timer)
    }

    private func toggleTimer() {
        guard settings.timerEnabled else { return }
        router.toggle(.timer)
    }

    /// Отладочные входы: сочетание из скрипта не нажать, а кнопку «Пуск»
    /// в панели — тем более.
    func debugToggleTimer() { toggleTimer() }

    /// Завести таймер на минуту и запустить: полоску в чёлке иначе не увидеть.
    func debugRunTimer() {
        router.close()
        timer.select(minutes: 1)
        timer.start()
    }

    /// Секундомер с уже набежавшим временем.
    ///
    /// Из сессии режим не переключить — он меняется нажатием, — а шкала
    /// у секундомера выглядит по-разному в начале и на ходу: пока прошло
    /// меньше четверти часа, левая половина полосы пуста, потому что времени
    /// до нуля не бывает. Проверять это надо на снимке, и добраться до него
    /// иначе нечем.
    func debugRunStopwatch() {
        timer.select(mode: .stopwatch)
        timer.start()
        router.set(.timer)
    }

    // MARK: - Сводки и сайты

    /// Открывает панель на том, что новое: пришло только изменение сайта —
    /// сразу на сайтах, пришла сводка — на свежей сводке.
    func openFeeds() {
        if digest.hasUnseen {
            feedsPanel.mode = .news
            feedsPanel.digestIndex = 0
        } else if siteWatch.hasUnseen {
            feedsPanel.mode = .sites
        }
        router.set(.feeds)
    }

    /// Плитка «Новости» или «Сайты»: вкладку выбрал человек, и то, что
    /// новое лежит на другой, его выбора не отменяет.
    func openFeeds(tab: FeedsPanelState.Mode) {
        feedsPanel.mode = tab
        if tab == .news { feedsPanel.digestIndex = 0 }
        router.set(.feeds)
    }

    private func toggleFeeds() {
        if state.overlay == .feeds {
            router.close()
        } else {
            openFeeds()
        }
    }

    private func saveDigestToNotes(_ shown: Digest) {
        guard settings.notesEnabled else {
            flash.show(t("Заметки выключены в настройках"))
            return
        }
        flash.show(digest.saveToNotes(shown, notes: notes) ? t("Сводка в заметках") : t("Не удалось сохранить"))
    }

    private func exportDigest(_ shown: Digest) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = DigestExport.fileName(for: shown)
        panel.canCreateDirectories = true
        panel.message = t("Куда сохранить сводку")
        // Окно сохранения отбирает фокус у выреза — как у выгрузки заметок.
        router.close()
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try DigestExport.markdown(for: shown).write(to: url, atomically: true, encoding: .utf8)
            activities.present(.command(text: t("Сводка сохранена"), state: .done))
        } catch {
            DebugLog.write("сводка: файл не записался — \(error.localizedDescription)")
            activities.present(.command(text: t("Не удалось сохранить"), state: .failed))
        }
    }

    private func verifySite(_ watch: SiteWatch) {
        router.close()
        siteWatch.openForVerification(watch)
    }

    func debugRunDigest() { digest.run(manual: true) }
    func debugDigestPill() { activities.present(.digestReady(entries: 7)) }
    func debugWatchPill() {
        activities.present(.siteChanged(
            name: "Наушники", text: "12 990 ₽ → 11 490 ₽", url: URL(string: "https://example.com")!
        ))
    }
    func debugWatchCheck() { siteWatch.checkAll() }
    func debugWatchProbe() { siteWatch.probe() }

    // MARK: - Нагрузка на систему

    func openMonitor() {
        guard settings.monitorEnabled else { return }
        router.set(.monitor)
    }

    private func toggleMonitor() {
        guard settings.monitorEnabled else { return }
        router.toggle(.monitor)
    }

    /// Отладочный вход: сочетание из скрипта не нажать.
    func debugToggleMonitor() { toggleMonitor() }

    /// Разбираться, кто именно ест ресурсы, идут в Мониторинг системы:
    /// панель показывает только сколько, а не кто.
    private func openActivityMonitor() {
        router.close()
        let url = URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app")
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            guard let error else { return }
            DebugLog.write("мониторинг: не открыть Мониторинг системы — \(error.localizedDescription)")
        }
    }

    // MARK: - Полка

    func openShelf() {
        shelf.pruneMissing()
        router.set(.shelf)
    }

    private func toggleShelf() {
        guard settings.shelfEnabled else { return }
        state.isShelfOpen ? router.close() : openShelf()
    }

    private func chooseShelfConversion(_ urls: [URL]) {
        guard shelfConversionTask == nil else {
            router.set(.shelf)
            return
        }
        var seen = Set<URL>()
        let unique = urls.map { $0.resolvingSymlinksInPath().standardizedFileURL }
            .filter { seen.insert($0).inserted }
        let existing = unique.filter { FileManager.default.fileExists(atPath: $0.path) }
        ConvertTools.refresh()
        let options = Converters.options(for: existing, available: ConvertTools.available)
        if existing.count != unique.count || existing.isEmpty {
            state.shelfConversion = .failed(t("Файлы или конвертер недоступны"))
        } else if options.isEmpty {
            let category = existing.first.flatMap(Converters.category)
            let message: String
            if existing.count > 1, !existing.allSatisfy({ Converters.category($0) == category }) {
                message = t("Для выбранных файлов нет общего формата. Выберите файлы одного типа.")
            } else {
                switch category {
                case .video, .audio: message = t("Для этого формата нужен ffmpeg.")
                case .presentation: message = t("Для этого формата нужен Keynote или LibreOffice.")
                case .spreadsheet: message = t("Для этого формата нужен Numbers или LibreOffice.")
                case .document, .markdown: message = t("Для этого формата нужен LibreOffice, Pages или pandoc.")
                default: message = t("Конвертация этого формата недоступна.")
                }
            }
            state.shelfConversion = .failed(message)
        } else {
            state.shelfConversion = .choosing(ShelfConversionRequest(urls: existing, options: options))
        }
        router.set(.shelf)
    }

    private func convertShelf(_ option: ConvertOption) {
        guard shelfConversionTask == nil,
              case .choosing(let request) = state.shelfConversion,
              request.options.contains(option) else { return }
        let reportsProgress = option.engine == .builtIn
            && [.videoHEVC, .videoH264, .audioM4A].contains(option.job)
        state.shelfConversion = .running(title: option.title, progress: reportsProgress ? 0 : nil, cancelling: false)
        shelfConversionTask = Converters.run(option, on: request.urls, progress: { [weak self] value in
            guard let self, case .running(let title, _, false) = self.state.shelfConversion else { return }
            self.state.shelfConversion = .running(title: title, progress: value, cancelling: false)
        }, done: { [weak self] result in
            guard let self else { return }
            let cancelled = self.shelfConversionTask?.isCancelled == true
            self.shelfConversionTask = nil
            if !result.urls.isEmpty {
                self.shelf.add(result.urls)
                self.shelfChipDismissed = false
            }
            if let error = result.error {
                DebugLog.write("полка: ошибка конвертации — \(error.localizedDescription)")
                if cancelled {
                    self.state.shelfConversion = nil
                    self.announce(t("Остановлено"))
                } else if self.state.isShelfOpen {
                    self.state.shelfConversion = .failed(error.localizedDescription)
                } else {
                    self.state.shelfConversion = nil
                    self.activities.present(.command(text: t("Не удалось конвертировать"), state: .failed))
                }
            } else {
                self.state.shelfConversion = nil
                Haptics.tap()
                DebugLog.write("полка: конвертация готова — \(result.urls.map(\.lastPathComponent))")
                let text = result.urls.count == 1
                    ? result.urls[0].lastPathComponent
                    : tf("Конвертировано файлов: %d", result.urls.count)
                self.announce(text)
            }
        })
    }

    private func dismissShelfConversion() {
        if let task = shelfConversionTask {
            if case .running(let title, let progress, _) = state.shelfConversion {
                state.shelfConversion = .running(title: title, progress: progress, cancelling: true)
            }
            task.cancel()
        } else {
            state.shelfConversion = nil
        }
    }

    func removeFromShelf(_ item: ShelfItem) {
        shelf.remove(item)
        // Опустевшая полка закрывается сама: пустая панель поверх чужого окна
        // висела бы просто так.
        if shelf.isEmpty { router.close() } else { refreshShelfChip() }
    }

    func openShelfItem(_ item: ShelfItem) {
        router.close()
        NSWorkspace.shared.open(item.url)
    }

    func revealShelfItem(_ item: ShelfItem) {
        router.close()
        NSWorkspace.shared.activateFileViewerSelecting([item.url])
    }

    func clearShelf() {
        shelf.clear()
        router.close()
    }

    /// Напоминание о непустой полке.
    ///
    /// Не событие, а состояние: висит, пока файлы лежат. Поэтому показывается
    /// заново каждый раз, когда панель освобождает место, — и снимается,
    /// когда полка опустела.
    private func refreshShelfChip() {
        guard settings.shelfEnabled, !shelf.isEmpty else {
            if case .shelf = activities.current?.kind { activities.dismiss() }
            return
        }
        guard !shelfChipDismissed, state.overlay == nil else { return }
        activities.present(.shelf(count: shelf.items.count))
    }

    /// Смахивание плашки убирает её до следующего файла: человек уже знает,
    /// что на полке лежит, и напоминать ему больше не о чем.
    private func dismissShelfChip() {
        shelfChipDismissed = true
        activities.dismiss()
    }

    /// Файл потащили с полки наружу. Зону приёма на это время убираем:
    /// она раскрыта во всю панель и стоит ровно на пути.
    private func beginShelfDragOut() {
        state.isDraggingOut = true
        shelfDrop.isPinnedOpen = false
    }

    /// Файл донесли или бросили. Полка остаётся открытой: закроет её щелчок
    /// мимо, как и всё остальное в ней.
    private func endShelfDragOut() {
        state.isDraggingOut = false
        shelfDrop.isPinnedOpen = state.isShelfOpen
    }

    // MARK: - Меню всех функций

    /// Кольцо, открытое нажатием: правой кнопкой по вырезу и кнопкой в крыле
    /// главного экрана.
    ///
    /// Прежде оба пути открывали панель «Всё сразу» — сетку плиток. От неё
    /// отказались в пользу кольца: одно меню всех функций вместо двух
    /// с разным составом. Повторное нажатие закрывает кольцо — как и любое
    /// нажатие мимо кружков.
    func openRingMenu() {
        guard !ring.isOpen else {
            debugRingFrozen = false
            _ = ring.close()
            updateWindowInteractivity()
            host.updateInteractiveRect()
            return
        }
        router.close()
        ring.open(sticky: true)
        input.openStickyRing()
        Haptics.tap(.levelChange)
        DebugLog.write("кольцо: раскрыто нажатием")
        host.updateInteractiveRect()
    }

    // MARK: - Бодрость

    /// Нажатие по чашке открывает выбор срока.
    ///
    /// Раньше оно переключало удержание вслепую: срок брался из настроек,
    /// и какой он, из выреза было не узнать. Чашку же включают под конкретное
    /// дело, и срок у каждого дела свой — ходить за ним в отдельное окно
    /// дороже самого дела.
    func openAwake() {
        if !wake.isOn { wake.resetDraft() }
        router.set(.caffeine)
    }

    /// Выбран срок. Ноль — без ограничения.
    ///
    /// Панель после выбора закрывается: выбор срока — это и есть всё, зачем
    /// её открывали, и оставлять её висеть значило бы требовать ещё одного
    /// нажатия по крестику.
    private func chooseAwakeLimit(minutes: Int) {
        let wasOn = wake.isOn
        wake.setLimit(minutes: minutes)
        router.close()
        Haptics.tap(.levelChange)
        // Плашку показываем только на включении. При перестановке срока
        // у горящей чашки её не нужно: панель была открыта, человек видел,
        // что нажал, — а плашка поверх только что закрытой панели читалась бы
        // как второе, отдельное событие.
        if !wasOn {
            activities.present(.caffeine(change: .on(minutes: minutes)))
        }
    }

    /// Выключить удержание.
    ///
    /// Плашка нужна: подложка под чашкой пропадает, но панель к этому моменту
    /// уже закрыта, и без плашки выключение выглядело бы не сработавшим.
    private func disableAwake() {
        wake.disable()
        router.close()
        Haptics.tap(.levelChange)
        activities.present(.caffeine(change: .off))
    }

    /// Панель блокировки клавиатуры.
    func openKeyboardLock() {
        router.set(.keyboardLock)
    }

    /// Выбран срок блокировки. Панель остаётся открытой: на ней отсчёт
    /// и кнопка досрочного снятия — клавиатурой их уже не позвать.
    func lockKeyboard(seconds: Int) {
        keyboardLock.lock(seconds: seconds)
        Haptics.tap(.levelChange)
    }

    private func unlockKeyboard() {
        keyboardLock.unlock()
        router.close()
        Haptics.tap(.levelChange)
    }

    /// Отладочный вход: ждать конца срока в сессии незачем.
    func debugExpireKeyboardLock() { keyboardLock.debugExpireNow() }

    // MARK: - Вода

    /// Ползунок воды. Открывается галочкой на напоминании и нажатием
    /// по плитке «Вода».
    func openWater() {
        water.refresh()
        router.set(.water)
    }

    /// Записать выставленное и сказать итог дня плашкой.
    ///
    /// Плашка, а не подтверждение внутри панели: панель закрывается тем же
    /// движением, и подтверждение в ней человек увидел бы долей секунды.
    /// Итог дня — то единственное, ради чего объём и спрашивали.
    private func recordWater() {
        let portion = water.record()
        router.close()
        Haptics.tap(.levelChange)
        activities.present(.waterLogged(portion: portion))
    }

    /// Ползунок сразу: нажать галочку на плашке из сессии нечем.
    func debugWater() {
        router.close()
        activities.dismiss()
        openWater()
    }

    /// Следующая посуда на ползунке — под снимок: протянуть его из сессии
    /// нечем. Журнал не трогает, двигается только черновик.
    func debugWaterVessel() {
        if state.overlay != .water { openWater() }
        // Следующая за той, что стоит сейчас, а не за самим объёмом:
        // середина полосы посуды меньше её границы, и счёт по объёму
        // топтался бы на месте.
        let current = WaterVessel.of(water.draft)
        let next = WaterVessel.allCases.first { $0.upperBound > current.upperBound }
            ?? WaterVessel.allCases[0]
        // Середина между границами, а не сама граница: на границе значок
        // ещё прежний, и снимок показал бы не ту посуду.
        let lower = WaterVessel.allCases.last { $0.upperBound < next.upperBound }?.upperBound
            ?? WaterVolume.minimum - WaterVolume.step
        water.setDraft((lower + next.upperBound) / 2)
        DebugLog.write("вода: \(water.draft) мл — \(next.title)")
    }

    /// Плашка с итогом дня на выдуманном заходе — под снимок. Журнал
    /// не трогает: записанное человеком не наше.
    func debugWaterPill() {
        activities.present(.waterLogged(portion: WaterVolume.standard))
    }

    private func undoWater() {
        water.undoLast()
        Haptics.tap(.levelChange)
    }

    /// Телесуфлер. Клавишей — переключателем, как и остальные накладки.
    ///
    /// Фокус забирается сразу и явно: в телесуфлер печатают, а вырез по
    /// устройству фокуса не отбирает — без этого поле не приняло бы ни одной
    /// буквы. Тем же приёмом пользуется поле встречного вопроса к модели.
    func toggleTeleprompter() {
        let wasOpen = state.isTeleprompterOpen
        router.toggle(.teleprompter)
        guard !wasOpen else { return }
        NSApp.activate(ignoringOtherApps: true)
        host.makeKey()
    }

    /// Плиткой меню — открытием, а не переключателем: в меню за «закрыть»
    /// не ходят, туда идут открывать.
    private func openTeleprompter() {
        guard !state.isTeleprompterOpen else { return }
        toggleTeleprompter()
    }

    /// Раскрыть главную панель без наведения на чёлку: из меню всех функций
    /// и по нажатию на полоску обратного отсчёта.
    ///
    /// Наведение выставляется вместе с фиксацией, хотя курсор в зону чёлки
    /// и не заходил. Без него панель осталась бы раскрытой навсегда: снимает
    /// фиксацию уход курсора, а уход считается только после захода — и то,
    /// и другое меряется по узкой полосе самой чёлки, мимо которой курсор
    /// в обоих случаях прошёл стороной. С наведением уход считается уже
    /// по всей раскрытой панели, и она схлопывается там, где человек
    /// её оставил.
    private func openExpanded() {
        router.close()
        if !state.isHovered { setHovered(true) }
        state.isPinnedOpen = true
        host.updateInteractiveRect()
    }

    /// Пересобрать окно: размеры панелей изменились.
    ///
    /// Тот же путь, что при смене экрана, — окно там пересчитывается целиком.
    /// Отдельного, более дешёвого пути заводить незачем: размер текста меняют
    /// раз в жизни, а два способа пересчитать одно и то же со временем
    /// разошлись бы.
    func relayout() {
        placeScreens(force: true)
    }

    /// Клавиша раскрывает панель и ею же сворачивает.
    ///
    /// Мышью свернуть можно уводом курсора, а с клавиатуры уводить нечего:
    /// без переключателя раскрытая панель осталась бы висеть до тех пор,
    /// пока к вырезу не подведут указатель, — то есть ровно то, чего у того,
    /// кто пользуется клавиатурой, и нет.
    private func toggleExpanded() {
        if state.isPinnedOpen {
            state.isPinnedOpen = false
            setHovered(false)
            host.updateInteractiveRect()
        } else {
            openExpanded()
        }
    }

    // MARK: - Записи и ссылки

    /// Открывает запись.
    ///
    /// Встречу — **своим окном правки**, а не Календарём Apple. Раньше вело
    /// туда: чтобы передвинуть встречу на полчаса или прочитать, где она,
    /// человек уходил из выреза в чужое окно поверх работы — и возвращался
    /// оттуда руками. Всё, что нужно от встречи в рабочий день, панель
    /// теперь умеет сама.
    ///
    /// Напоминание и задача по-прежнему уходят в своё приложение: править
    /// их вырез не умеет, и подменять переход пустым окном было бы обманом.
    func openItem(_ item: CalendarItem) {
        if item.source == .event, settings.calendarEnabled {
            // Из календаря — с возвратом в него; с главного экрана — без:
            // человек туда не заходил, и открывшийся по закрытии месяц был
            // бы подменой.
            planner.edit(item, fromCalendar: state.overlay == .calendar)
            guard planner.draft != nil else { return }
            router.set(.eventEditor)
            takeKeyboard()
            return
        }
        guard let url = item.appURL else {
            ThingsService.openToday()
            return
        }
        DebugLog.write("открываю запись «\(item.title)» в \(url.scheme ?? "?")")
        NSWorkspace.shared.open(url)
    }

    // MARK: - Мини-календарь

    func openCalendar() {
        guard settings.calendarEnabled else { return }
        planner.open()
        router.set(.calendar)
    }

    private func toggleCalendar() {
        guard settings.calendarEnabled else { return }
        if state.overlay == .calendar {
            router.close()
        } else {
            openCalendar()
        }
    }

    private func composeEvent() {
        planner.compose()
        router.set(.eventEditor)
        takeKeyboard()
    }

    /// Уйти из правки обратно в месяц, ничего не сохраняя.
    ///
    /// Отдельно от крестика: тот закрывает вырез целиком, и человек,
    /// пришедший в правку из календаря, терял вместе с ней и календарь.
    private func backToCalendar() {
        planner.cancelEditing()
        planner.reload()
        router.set(.calendar)
    }

    private func saveEvent() {
        guard planner.save() else { return }
        closeEditor()
    }

    private func deleteEvent() {
        guard planner.deleteEditing() else { return }
        closeEditor()
    }

    /// Куда уходит правка, когда она закончена.
    ///
    /// Возврат в календарь — только если оттуда и пришли. Нажав по встрече
    /// на главном экране, человек в календарь не заходил, и открывшийся
    /// по закрытии месяц был бы подменой.
    private func closeEditor() {
        guard planner.returnsToCalendar else {
            router.close()
            return
        }
        // Перечитываем до показа: правку сохранили только что, а хранилище
        // сообщает об изменениях своим уведомлением и не сразу — список
        // успел бы показать старое.
        planner.reload()
        router.set(.calendar)
    }

    /// Кладёт ссылку встречи в буфер — иногда её нужно переслать, а не открыть.
    func copyLink(_ url: URL) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
        DebugLog.write("ссылка встречи скопирована")
        activities.present(.command(text: t("Ссылка в буфере"), state: .done))
    }

    /// Открывает ссылку встречи. Ссылки берутся из полей события, а не
    /// из содержимого страниц, поэтому открываем как есть — Zoom, Teams
    /// и Телемост сразу в их приложении, если оно стоит (`MeetingOpener`).
    func join(_ url: URL) {
        DebugLog.write("открываю ссылку встречи: \(url.host ?? url.absoluteString)")
        MeetingOpener.open(url)
    }

    // MARK: - Вёрстка

    private func makeRootView(metrics: NotchMetrics, displayID: CGDirectDisplayID) -> NotchView {
        NotchView(
            state: state,
            activities: activities,
            music: music,
            calendar: calendar,
            planner: planner,
            ring: ring,
            things: things,
            privacy: privacy,
            clipboard: clipboard,
            assistant: assistant,
            dictation: dictation,
            weather: weather,
            battery: battery,
            shelf: shelf,
            timer: timer,
            monitor: monitor,
            teleprompter: teleprompter,
            notes: notes,
            draft: draft,
            voice: voice,
            recorder: recorder,
            player: player,
            flash: flash,
            wake: wake,
            keyboardLock: keyboardLock,
            water: water,
            letter: letter,
            critter: critter,
            weatherScenes: weatherScenes,
            digest: digest,
            sites: siteWatch,
            feedsPanel: feedsPanel,
            settings: settings,
            metrics: metrics,
            displayID: displayID,
            // Замыканием, а не значением: вид строится один раз, а состояние
            // меняется по десять раз в секунду. Вёрстка перерисовывается
            // от наблюдаемых служб и на каждой перерисовке спрашивает снимок
            // заново — тот же, по которому считается зона нажатий.
            snapshot: { [weak self] in
                self?.snapshot(for: displayID) ?? NotchController.handleSnapshot
            },
            onTap: { [weak self] in
                // Кольцо и раскрытие панели делят одно и то же нажатие:
                // панель раскрывается по отпусканию, и без этой проверки
                // за выбранной в кольце функцией раскрывалась бы ещё и она.
                guard self?.ring.swallowsTap() != true else { return }
                self?.expandPanel()
            },
            onOpenPrivacy: { [weak self] in self?.router.set(.privacy) },
            onOpenPrivacyOwner: { [weak self] owner in
                self?.router.close()
                if !PrivacyMonitor.openOwner(owner) { PrivacyMonitor.openSettings(for: .microphone) }
            },
            onOpenPrivacySettings: { [weak self] kind in
                self?.router.close()
                PrivacyMonitor.openSettings(for: kind)
            },
            onShowSystemPrivacy: { [weak self] in
                self?.router.close()
                self?.privacy.showSystemDetails()
            },
            onOpenSettings: { [weak self] in self?.onOpenSettings?() },
            onJoin: { [weak self] url in self?.join(url) },
            onInstallUpdate: { [weak self] in self?.updates.install() },
            onOpenReleaseNotes: { [weak self] in self?.onOpenReleaseNotes?() },
            onRunCommand: { [weak self] command in self?.runCommandFromPanel(command) },
            onClearCapture: { [weak self] in self?.assistant.clearCapture() },
            onToggleCapture: { [weak self] in self?.assistant.isCaptureExpanded.toggle() },
            onBeginChoosingModel: { [weak self] command in self?.beginChoosingModel(command) },
            onChooseModel: { [weak self] model in self?.chooseModel(model) },
            onCancelChoosingModel: { [weak self] in self?.assistant.choosingModelFor = nil },
            onMoveHighlight: { [weak self] offset in self?.moveHighlight(offset) ?? false },
            onCycleModel: { [weak self] in self?.cycleModel() ?? false },
            onEscapeHighlight: { [weak self] in self?.escapeHighlight() ?? false },
            onConfirmAction: { [weak self] in self?.confirmPendingAction() },
            onCancelAction: { [weak self] in self?.declinePendingAction() },
            onCopyLink: { [weak self] url in self?.copyLink(url) },
            onOpenItem: { [weak self] item in self?.openItem(item) },
            onCloseOverlay: { [weak self] in self?.closeOverlay() },
            onOpenClipboard: { [weak self] in self?.openClipboard() },
            onUseClipboard: { [weak self] entry in self?.useClipboard(entry) },
            onSaveClipboardToNotes: { [weak self] entry in self?.saveClipboardToNotes(entry) },
            onStopVoice: { [weak self] in self?.voice.stop() },
            onStartVoice: { [weak self] in self?.toggleVoice() },
            onDictateNote: { [weak self] in self?.dictateNote() },
            onDictateQuestion: { [weak self] in self?.toggleQuestionDictation() },
            onStopRecording: { [weak self] in self?.recorder.stop() },
            onToggleRecording: { [weak self] in self?.recorder.toggleNote() },
            onPlayRecording: { [weak self] note in self?.playRecording(note) },
            onDeleteClipboard: { [weak self] entry in self?.clipboard.delete(entry) },
            onClearClipboard: { [weak self] in self?.clipboard.clear() },
            onCopyAnswer: { [weak self] in self?.copyAnswer() },
            onPasteAnswer: { [weak self] in self?.pasteAnswer() },
            onSendDraft: { [weak self] in self?.sendDraft() },
            onStopAnswer: { [weak self] in self?.stopAnswer() },
            onSaveDraft: { [weak self] in self?.saveNote() },
            onSelectMode: { [weak self] mode in self?.selectMode(mode) },
            onNewNote: { [weak self] seed in self?.openNoteComposer(seededWith: seed) },
            onSaveAnswer: { [weak self] in self?.saveAnswer() },
            onToggleNotesSearch: { [weak self] in self?.toggleNotesSearch() },
            onPickMention: { [weak self] mention in self?.pickMention(mention) },
            onPickSlash: { [weak self] tool in self?.pickSlash(tool) },
            onCloseAssistant: { [weak self] in self?.closeAssistant() },
            onOpenNotes: { [weak self] in self?.openNotes() },
            onOpenCalendar: { [weak self] in self?.openCalendar() },
            onComposeEvent: { [weak self] in self?.composeEvent() },
            onEditEventTitle: { [weak self] text in self?.planner.changeTitle(text) },
            onEditEventLocation: { [weak self] text in self?.planner.changeLocation(text) },
            onEditEventNotes: { [weak self] text in self?.planner.changeNotes(text) },
            onChooseEventCalendar: { [weak self] id in self?.planner.chooseCalendar(id) },
            onCycleEventCalendar: { [weak self] in self?.planner.cycleCalendar() },
            onChooseEventSeries: { [weak self] whole in self?.planner.setEditsSeries(whole) },
            onBackToCalendar: { [weak self] in self?.backToCalendar() },
            onMoveEventDay: { [weak self] steps in
                self?.planner.change { $0.movingDay(by: steps) }
            },
            onMoveEventStart: { [weak self] steps in
                self?.planner.change { $0.movingStart(bySteps: steps) }
            },
            onStretchEvent: { [weak self] steps in
                self?.planner.change { $0.stretched(bySteps: steps) }
            },
            onToggleEventAllDay: { [weak self] in self?.planner.toggleAllDay() },
            onSaveEvent: { [weak self] in self?.saveEvent() },
            onDeleteEvent: { [weak self] in self?.deleteEvent() },
            onOpenNote: { [weak self] note in self?.openNote(note) },
            noteActions: noteActions,
            onDeleteNote: { [weak self] note in self?.deleteNote(note) },
            isNoteInVault: { [weak self] note in self?.obsidian.path(ofNote: note.id) != nil },
            onOpenNoteInObsidian: { [weak self] note in self?.openInObsidian(note) },
            onExportNotes: { [weak self] in self?.exportNotes() },
            onRemoveFromShelf: { [weak self] item in self?.removeFromShelf(item) },
            onOpenShelfItem: { [weak self] item in self?.openShelfItem(item) },
            onRevealShelfItem: { [weak self] item in self?.revealShelfItem(item) },
            onClearShelf: { [weak self] in self?.clearShelf() },
            onChooseShelfConversion: { [weak self] urls in self?.chooseShelfConversion(urls) },
            onConvertShelf: { [weak self] option in self?.convertShelf(option) },
            onDismissShelfConversion: { [weak self] in self?.dismissShelfConversion() },
            onBeginShelfDragOut: { [weak self] in self?.beginShelfDragOut() },
            onEndShelfDragOut: { [weak self] in self?.endShelfDragOut() },
            onOpenShelf: { [weak self] in self?.openShelf() },
            onOpenTimer: { [weak self] in self?.openTimer() },
            onOpenMonitor: { [weak self] in self?.openMonitor() },
            onOpenActivityMonitor: { [weak self] in self?.openActivityMonitor() },
            onDismissActivity: { [weak self] activity in self?.dismissActivity(activity) },
            onAnswer: { [weak self] kind, yes in self?.answerActivity(kind, yes: yes) },
            onOpenHub: { [weak self] in self?.openRingMenu() },
            onOpenTeleprompter: { [weak self] in self?.openTeleprompter() },
            onEditCountdown: { [weak self] in
                self?.router.close()
                self?.collapsePanel()
                self?.onOpenSettingsTab?(.home)
            },
            onRunCommandFromHome: { [weak self] command in self?.runCommandFromHome(command) },
            onChooseCommands: { [weak self] in
                self?.router.close()
                self?.collapsePanel()
                self?.onOpenSettingsTab?(.home)
            },
            onOpenExpanded: { [weak self] in self?.openExpanded() },
            onAskAssistant: { [weak self] in self?.askAssistant() },
            onAskQuestion: { [weak self] question in self?.askAssistant(question: question) },
            onTakeKeyboard: { [weak self] in self?.takeKeyboardForHome() },
            onOpenAwake: { [weak self] in self?.openAwake() },
            onChooseAwakeLimit: { [weak self] minutes in self?.chooseAwakeLimit(minutes: minutes) },
            onDisableAwake: { [weak self] in self?.disableAwake() },
            onOpenKeyboardLock: { [weak self] in self?.openKeyboardLock() },
            onLockKeyboard: { [weak self] seconds in self?.lockKeyboard(seconds: seconds) },
            onUnlockKeyboard: { [weak self] in self?.unlockKeyboard() },
            onOpenWater: { [weak self] in self?.openWater() },
            onRecordWater: { [weak self] in self?.recordWater() },
            onUndoWater: { [weak self] in self?.undoWater() },
            onLetterAction: { [weak self] notice, action in self?.answerLetter(notice, action) },
            onOpenFeeds: { [weak self] in self?.openFeeds() },
            onOpenFeedsTab: { [weak self] tab in self?.openFeeds(tab: tab) },
            onOpenFeedsSettings: { [weak self] in
                self?.router.close()
                self?.onOpenSettingsTab?(.feeds)
            },
            onSaveDigest: { [weak self] digest in self?.saveDigestToNotes(digest) },
            onExportDigest: { [weak self] digest in self?.exportDigest(digest) },
            onVerifySite: { [weak self] watch in self?.verifySite(watch) }
        )
    }

    // MARK: - Отладочные входы

    /// Отладочный вход: набить полку и показать её. Настоящее перетаскивание
    /// из отладочной сессии не изобразить — синтетические события мыши
    /// до системы не доходят, — а вёрстку посмотреть надо.
    func debugFillShelf() {
        // Повторный вызов закрывает полку: щёлкнуть мимо неё, а только этим
        // она теперь и закрывается, из отладочной сессии нечем.
        if state.isShelfOpen {
            router.close()
            return
        }
        if shelf.isEmpty {
            let home = FileManager.default.homeDirectoryForCurrentUser
            let candidates = (try? FileManager.default.contentsOfDirectory(
                at: home.appendingPathComponent("Desktop"),
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )) ?? []
            shelf.add(Array(candidates.prefix(7)))
        }
        openShelf()
    }

    /// Отладочный вход: раскрыть панель целиком. Нажать по вырезу
    /// из отладочной сессии нечем.
    ///
    /// Раскрытие удерживается несколько секунд: опрос положения курсора идёт
    /// десять раз в секунду и снял бы наведение на первом же тике — человек
    /// в это время работает мышью, и вернуть курсор на место программно
    /// не выходит.
    /// Закрыть открытую накладку — чтобы снять то, что под ней.
    func debugCloseOverlay() {
        router.close()
    }

    func debugExpand(seconds: TimeInterval = 6) {
        holdOpen(seconds: seconds)
    }

    /// Подержать вырез раскрытым — не для отладки, а чтобы человек видел то,
    /// что настраивает.
    ///
    /// Понадобилось ползунку прозрачности: он живёт в окне настроек, а меняет
    /// вид выреза, и до этого настройку крутили вслепую — панель раскрывается
    /// по наведению, а курсор в это время держит ползунок.
    ///
    /// Тело то же, что у отладочного раскрытия, и по той же причине: опрос
    /// положения курсора идёт десять раз в секунду и снял бы наведение
    /// на первом же тике.
    func holdOpen(seconds: TimeInterval) {
        input.hold(seconds: seconds)
        state.isHovered = true
        state.isPinnedOpen = true
        host.ignoresMouseEvents = false
        host.updateInteractiveRect()
    }

    /// Отладочный вход: открыть ближайшую запись в её приложении.
    func debugOpenFirstItem() {
        guard let item = calendar.upcoming.first else {
            DebugLog.write("отладка: впереди нет записей")
            return
        }
        openItem(item)
    }

    /// Отладочный вход: нажать по чашке в панели из сессии нечем.
    ///
    /// Идёт теми же путями, что и панель выбора, а не мимо них: отладка,
    /// которая ходит в обход настоящего кода, проверяет не то, что работает
    /// у человека.
    func debugToggleAwake() {
        if wake.isOn {
            disableAwake()
        } else {
            chooseAwakeLimit(minutes: wake.limitMinutes)
        }
    }

    /// Отладочный вход: дождаться конца получасового срока в сессии нельзя.
    func debugExpireAwake() { wake.debugExpireNow() }

    /// Отладочные входы: сочетание из скрипта не нажать, а кнопку «Пуск»
    /// в панели — тем более.
    func debugToggleTeleprompter() { toggleTeleprompter() }

    func debugToggleTeleprompterScroll() { teleprompter.toggleScrolling() }

    /// Перебирает строки вопросов телесуфлера: нажать «Ссылку» или «Очистить»
    /// в панели из сессии нечем, а увидеть их надо — они занимают место
    /// полосы управления, и разъехаться им с ней нельзя.
    func debugCycleTeleprompterPrompt() {
        switch teleprompter.prompt {
        case nil: teleprompter.askForLink()
        case .link: teleprompter.askToClear()
        case .clear: teleprompter.cancelPrompt()
        }
    }

    /// Отладочный вход: панель ответа модели без выделенного текста.
    func debugAssistant() {
        openAssistant(
            title: "Проверка потока",
            prompt: "Что такое HTTP? Ответь кратко, тремя пунктами списка, "
                + "выделяя главное."
        )
    }

    /// Отладочные входы: синтетические нажатия из отладочной сессии
    /// до Carbon не доходят — Универсальный доступ выдан только самому
    /// приложению, а не процессу, который их шлёт.
    func debugToggleClipboard() { toggleClipboard() }

    /// Панель с открытым выбором модели у первой команды.
    ///
    /// Выбор открывается нажатием по имени модели в строке, а нажать
    /// из сессии нечем. Проверять же надо именно его: с несколькими
    /// провайдерами в списке появляются одноимённые модели разных серверов,
    /// и по снимку видно, различимы ли они.
    func debugCaptureModels() {
        debugCapture()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, let command = self.visibleCommands.first(where: { $0.kind.usesModel })
            else { return }
            self.beginChoosingModel(command)
        }
    }

    /// История с подсветкой, уведённой вниз: список должен ехать за ней.
    ///
    /// Шаги по одному и с задержкой — по той же причине, что и у команд:
    /// подряд в одном такте панель ещё не построена, и прокрутка,
    /// живущая на `onChange`, не срабатывает ни разу.
    func debugClipboardHighlight(steps: Int) {
        openClipboard()
        debugStepClipboard(left: max(1, steps))
    }

    private func debugStepClipboard(left: Int) {
        guard left > 0 else {
            DebugLog.write("отладка: подсветка истории на \(clipboard.highlighted.map(String.init) ?? "нет")")
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self else { return }
            self.clipboard.moveHighlight(1)
            self.debugStepClipboard(left: left - 1)
        }
    }

    /// Набивает заметками для проверки списка и поиска.
    ///
    /// Тексты нарочно разные и по-русски: поиск складывает регистр своей
    /// колонкой, и проверять его на латинице значит не проверять вовсе.
    /// Список с запросом, под который ничего не нашлось.
    ///
    /// Из сессии в поле поиска не напечатать, а состояние это отдельное:
    /// в нём стоит своя строка объяснения и своя подсказка про Enter.
    /// Проверить её иначе нечем.
    func debugMissingNote() {
        guard settings.notesEnabled else { return }
        notes.query = "зурбаган"
        router.set(.notes)
    }

    func debugFillNotes() {
        let samples = [
            "Купить билеты до Владивостока\nОбратно с пересадкой в Хабаровске",
            "Созвон в четверг, обсудить смету",
            "ПРИВЕТ, Мир — проба регистра",
            "Скидка 50% до пятницы",
            "Отпуск: что взять с собой",
        ]
        for (index, text) in samples.enumerated() {
            let attributed = NSAttributedString(string: text, attributes: [
                .font: NSFont.systemFont(ofSize: Note.bodyFontSize),
                .foregroundColor: NSColor.white,
            ])
            notes.save(
                attributed,
                origin: index == 1 ? .assistant : .typed,
                now: Date().addingTimeInterval(-Double(index) * 3_600)
            )
        }
        DebugLog.write("заметки: набито образцов \(samples.count), всего \(notes.total)")
        openNotes()
    }

    /// Вопрос по заметкам целиком из сессии: переключатель и отправка —
    /// это нажатия, а их отсюда нет.
    /// Панель с длинным вопросом в поле — чтобы увидеть выросшее поле.
    ///
    /// Набрать его из сессии нечем: синтетические нажатия до Carbon
    /// не доходят, а поле растёт именно от набранного. Здесь текст кладётся
    /// прямо в черновик — и дальше всё идёт своим ходом: поле подрастает,
    /// панель за ним, окно вмещает.
    func debugLongQuestion() {
        draft.setMode(.model)
        // Заведомо больше потолка в пять строк: проверяется не только рост,
        // но и то, что выросшее поле упирается в потолок и прокручивается,
        // а панель при этом вписывается в окно.
        // Без `t()`: строка отладочная, её видит только разработчик —
        // как и записи журнала. Переводить её значило бы держать
        // в словарях фразу, которой в интерфейсе нет.
        draft.question = String(
            repeating: "Длинный вопрос, который заведомо не помещается в одну строку и должен растянуть поле ввода на несколько строк подряд.",
            count: 3
        )
        assistant.ask(target: NSWorkspace.shared.frontmostApplication)
        router.set(.assistant)
        takeKeyboard()
        DebugLog.write("панель: длинный вопрос в поле, знаков \(draft.question.count)")
    }

    /// Панель с набранной «@» в поле: список записей открыт.
    ///
    /// Собаку из сессии не нажать — синтетические нажатия до Carbon
    /// не доходят, — а без неё списка не увидеть ни глазами, ни снимком.
    func debugMention() {
        assistant.ask(target: NSWorkspace.shared.frontmostApplication)
        draft.setMode(.model)
        router.set(.assistant)
        takeKeyboard()
        // С задержкой, как и всё, что кладётся в свежеоткрытую панель:
        // подряд, в одном такте, панель к этому мигу ещё не построена.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self else { return }
            self.draft.question = "@"
            self.host.updateInteractiveRect()
            DebugLog.write("упоминания: список открыт, строк \(self.assistant.mentionMatches.count)")
        }
    }

    /// Весь круг с указанием живьём: выбрать первую встречу из списка «@»
    /// и попросить перенести её.
    ///
    /// Ничего не меняет: пишущее останавливается карточкой, а нажать её
    /// из сессии нечем. Так и задумано — это проверка провода, а не правка
    /// чужого календаря.
    func debugMentionRun() {
        askAssistant()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self else { return }
            self.draft.question = "@"
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                guard let first = self.assistant.mentionMatches.first(where: { $0.kind == .event }) else {
                    DebugLog.write("упоминания: встреч под рукой нет, переносить нечего")
                    return
                }
                self.pickMention(first)
                self.draft.question += t("перенеси на завтра в 15:00")
                DebugLog.write("упоминания: отладочный вопрос — \(self.draft.question)")
                self.sendDraft()
            }
        }
    }

    func debugAskNotes() {
        guard settings.ollamaEnabled else {
            DebugLog.write("заметки: Ollama выключена, спрашивать нечем")
            return
        }
        assistant.usesNotes = true
        assistant.ask(target: NSWorkspace.shared.frontmostApplication)
        router.set(.assistant)
        let question = t("О чём мои заметки? Перечисли коротко.")
        retriever.context(for: question) { [weak self] context in
            guard let context else {
                DebugLog.write("заметки: пусто, сперва notesFill")
                return
            }
            DebugLog.write("заметки: вопрос по контексту в \(context.count) симв.")
            self?.assistant.send(question, notesContext: context)
        }
    }

    func debugUseClipboardSlot(_ index: Int) {
        guard let entry = clipboard.entry(atSlot: index) else {
            DebugLog.write("отладка: в буфере нет записи \(index + 1)")
            return
        }
        useClipboard(entry)
    }

    func debugPurr(seconds: TimeInterval = 4) {
        purr.run(seconds: seconds)
    }

    /// Снимок самого острова — единственный способ увидеть его вёрстку
    /// из отладочной сессии.
    func snapshot() {
        host.snapshot()
    }

    func snapshotMirror() {
        host.snapshotInactive(home: screens.home)
    }

    /// Отладочный путь: добавляет к списку напоминание со сроком через
    /// указанное число секунд и скармливает его планировщику.
    func scheduleTestReminder(in seconds: TimeInterval) {
        let item = CalendarItem(
            id: "debug-reminder",
            title: "Проверка напоминания",
            start: Date().addingTimeInterval(seconds),
            end: nil,
            isAllDay: false,
            source: .reminder,
            link: nil,
            colorComponents: [1.0, 0.6, 0.2]
        )
        DebugLog.write("отладка: напоминание через \(Int(seconds)) с")
        alerts.update(items: calendar.upcoming + [item])
    }
}
