import TrunookXPC
import Foundation
import IOKit.pwr_mgt

/// Не даёт экрану гаснуть, а значит и блокироваться.
///
/// Через `IOPMAssertionCreateWithName` — тот же механизм, которым пользуется
/// системный `caffeinate`. Публичный, разрешений не требует и не трогает
/// настройки энергосбережения: пока живёт ассерция, система просто не считает
/// простой поводом погасить экран, а как только её отпустили — всё возвращается
/// к обычным правилам само.
///
/// Экран и блокировка тут одно и то же: блокировка наступает вслед за гашением
/// экрана, и удержав экран, удерживаешь и её.
final class WakeGuard: ObservableObject {
    /// Держим ли экран прямо сейчас.
    @Published private(set) var isOn = false
    /// Чашка включена автоматически, без выбранного пользователем срока.
    @Published private(set) var isAutomatic = false
    private var automaticRequested = false
    private var automaticSuppressed = false

    /// До какого момента держим. `nil` — без ограничения либо выключено.
    ///
    /// Наружу нужен потому, что срок теперь выбирают прямо в вырезе,
    /// а выбрав — хотят видеть, сколько осталось. Раньше срок жил только
    /// в настройках, и знать о нём было неоткуда: чашка горела одинаково
    /// и первую минуту, и последнюю.
    @Published private(set) var endsAt: Date?

    /// Срок, с которым включили в этот раз, в минутах. Ноль — без ограничения.
    ///
    /// Отдельно от `draftMinutes`: тот — что стоит на шкале выбора,
    /// а этот — с чем чашка горит сейчас. Разойтись они могут с того момента,
    /// как срок стало можно выбрать на месте.
    @Published private(set) var activeLimitMinutes = 0

    /// Срок на шкале выбора. Не настройка: шкала каждый раз встаёт на
    /// четверть часа (`defaultMinutes`) — так попросил пользователь; прошлый выбор
    /// под прошлое дело не годится для следующего.
    @Published var draftMinutes = WakeGuard.defaultMinutes

    /// Сон по закрытой крышке выключен нами (`LidSleep`) на это включение.
    @Published private(set) var holdsLid = false

    /// Срок по умолчанию — четверть часа. Было полчаса; пользователь попросил
    /// короче: чаще всего чашку зовут на короткое дело.
    static let defaultMinutes = 15

    /// Срок вышел, и удержание снялось само. Отдельно от обычного выключения:
    /// человек этого не нажимал, и не сказать ему значит оставить его гадать,
    /// почему экран вдруг снова гаснет.
    var onExpired: (() -> Void)?

    private let settings: Settings

    /// Ассерция живёт ровно столько, сколько процесс: система отпускает её
    /// сама, если приложение упало или его сняли. Поэтому состояние
    /// не сохраняется между запусками — иначе после перезапуска экран
    /// молча не гас бы, и связать это было бы не с чем.
    private var assertion: IOPMAssertionID = IOPMAssertionID(0)

    /// Будильник на снятие удержания. Ноль минут в настройках — будильника
    /// нет вовсе.
    private var limitTimer: Timer?

    init(settings: Settings = .shared) {
        self.settings = settings
    }

    /// Срок, если его не выбрали: четверть часа.
    var limitMinutes: Int { Self.defaultMinutes }

    /// Шкала — снова на четверть часа. Зовут при открытии панели у погасшей чашки.
    func resetDraft() { draftMinutes = Self.defaultMinutes }

    /// Имя, которое показывают `pmset -g assertions` и Мониторинг системы
    /// в столбце «Препятствует переходу в режим сна». По нему человек поймёт,
    /// кто именно держит его экран, — и это единственный способ выяснить
    /// такое снаружи.
    ///
    /// Латиницей, и это не небрежность: реестр ассерций молча отбрасывает
    /// имена не в ASCII. Проверено — русское название доходило туда пустой
    /// строкой, и приложение переставало быть узнаваемым ровно там, где
    /// его ищут. По той же причине имя не переводится: его читает система,
    /// а не человек в интерфейсе.
    private static let reason = "Trunook: keeping the display awake" as CFString

    deinit {
        limitTimer?.invalidate()
        release()
    }

    /// Включить или переставить срок, не выключая.
    ///
    /// Одна точка на оба случая: панель выбора открывают и при погасшей
    /// чашке, и при горящей, а требовать от неё разбираться, что именно
    /// сейчас происходит, значило бы держать это правило в двух местах.
    func setLimit(minutes: Int) {
        guard isOn else {
            enable(minutes: minutes)
            return
        }
        if isAutomatic {
            isAutomatic = false
            if settings.caffeineLidClosed { holdLid() }
        }
        scheduleLimit(minutes: minutes)
        DebugLog.write("бодрость: срок переставлен"
                       + (minutes > 0 ? " на \(minutes) мин" : " на без ограничения"))
    }

    /// - Parameter minutes: срок этого включения. `nil` — взять из настроек.
    func enable(minutes: Int? = nil) {
        guard !isOn else { return }
        activate(minutes: minutes ?? limitMinutes, automatic: false)
    }

    private func activate(minutes: Int, automatic: Bool) {
        var identifier = IOPMAssertionID(0)
        let status = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            Self.reason,
            &identifier
        )
        guard status == kIOReturnSuccess else {
            // Промолчать нельзя: подложка под чашкой сказала бы, что экран
            // держится, а он бы гас.
            DebugLog.write("бодрость: не удалось удержать экран, код \(status)")
            return
        }
        assertion = identifier
        isAutomatic = automatic
        isOn = true
        if !automatic && settings.caffeineLidClosed { holdLid() }
        scheduleLimit(minutes: minutes)
        DebugLog.write("бодрость: экран удерживается"
                       + (automatic ? ", на время работы ИИ" : (minutes > 0 ? ", срок \(minutes) мин" : ", без ограничения")))
    }

    /// Автоматика не меняет ручной срок и не включает удержание закрытой крышки.
    /// Ручное выключение подавляет автоматический запуск до следующей работы.
    func setAutomaticWork(_ working: Bool) {
        automaticRequested = working
        if !working {
            automaticSuppressed = false
            if isAutomatic { turnOff() }
            return
        }
        if !isOn && !automaticSuppressed { activate(minutes: 0, automatic: true) }
    }

    /// Заводит будильник на снятие удержания.
    private func scheduleLimit(minutes: Int) {
        limitTimer?.invalidate()
        limitTimer = nil
        activeLimitMinutes = minutes
        endsAt = nil
        guard minutes > 0 else { return }
        endsAt = Date().addingTimeInterval(TimeInterval(minutes) * 60)

        let timer = Timer(timeInterval: TimeInterval(minutes) * 60, repeats: false) { [weak self] _ in
            self?.expire()
        }
        // .common, иначе будильник замирает, пока человек держит открытым меню
        // или тянет ползунок, — и срок растягивался бы на это время.
        RunLoop.main.add(timer, forMode: .common)
        limitTimer = timer
    }

    /// Отладочный вход: ждать полчаса, чтобы посмотреть, что будет по срокам,
    /// нельзя, а посмотреть надо.
    func debugExpireNow() { expire() }

    private func expire() {
        guard isOn && !isAutomatic else { return }
        if automaticRequested && !automaticSuppressed {
            releaseLid()
            scheduleLimit(minutes: 0)
            isAutomatic = true
            DebugLog.write("бодрость: ручной срок вышел, ИИ ещё работает")
        } else {
            turnOff()
            onExpired?()
        }
    }

    func disable() {
        automaticSuppressed = automaticRequested
        turnOff()
    }

    private func turnOff() {
        guard isOn else { return }
        limitTimer?.invalidate()
        limitTimer = nil
        endsAt = nil
        activeLimitMinutes = 0
        release()
        releaseLid()
        isAutomatic = false
        isOn = false
        DebugLog.write("бодрость: экран отпущен")
    }

    // MARK: - Закрытая крышка

    /// Переключатель «С закрытой крышкой». У горящей чашки действует сразу.
    func setLidClosed(_ on: Bool) {
        settings.caffeineLidClosed = on
        guard isOn && !isAutomatic else { return }
        if on { holdLid() } else { releaseLid() }
    }

    /// Чем кончилось включение: `false` — пароль не дали, крышка усыпит Mac.
    var onLidRefused: (() -> Void)?

    private func holdLid() {
        guard !holdsLid else { return }
        LidSleep.set(true) { [weak self] ok in
            guard let self else { return }
            // Пока спрашивали пароль, чашку могли погасить — тогда вернуть.
            guard self.isOn && !self.isAutomatic else {
                if ok { LidSleep.set(false) { _ in } }
                return
            }
            self.holdsLid = ok
            if !ok { self.onLidRefused?() }
        }
    }

    private func releaseLid() {
        guard holdsLid else { return }
        holdsLid = false
        LidSleep.set(false) { _ in }
    }

    /// При выходе из приложения — дождаться, иначе сон останется выключенным.
    func releaseLidNow() {
        guard holdsLid else { return }
        holdsLid = false
        LidSleep.setNow(false)
    }

    /// Отпустить ассерцию, не трогая наблюдаемое состояние: нужно и обычному
    /// выключению, и завершению приложения.
    private func release() {
        guard assertion != IOPMAssertionID(0) else { return }
        IOPMAssertionRelease(assertion)
        assertion = IOPMAssertionID(0)
    }
}
