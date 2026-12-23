import AppKit
import SwiftUI
import TrunookXPC

/// Что может стоять в мини-виде при наведении.
///
/// Активных событий бывает несколько разом — играет музыка, горит чашка,
/// скоро встреча. Мини-вид показывает одно, а вкладки под строкой позволяют
/// выбрать любое из доступных. Каждое новое наведение начинает с первого.
enum PreviewItem: Hashable {
    case music
    case caffeine
    case meeting

    /// Сколько вперёд встреча или напоминание считается «скорым» и встаёт
    /// в мини-виде раньше молчащей музыки.
    static let soonWindow: TimeInterval = 60 * 60

    /// Встреча, напоминание или задача начнётся в ближайший час или идёт
    /// сейчас. Событие на весь день скорым не бывает: оно «сейчас» весь день.
    static func isSoon(_ item: CalendarItem?, now: Date = Date()) -> Bool {
        guard let item, !item.isAllDay else { return false }
        return item.start.timeIntervalSince(now) <= soonWindow && (item.end ?? item.start) >= now
    }

    /// Какую встречу показать: первую скорую, иначе просто ближайшую.
    /// Не `events.first`: событие на весь день заслоняло бы созвон через
    /// двадцать минут, и мини-вид решил бы, что скорых нет.
    static func featured(_ events: [CalendarItem], now: Date = Date()) -> CalendarItem? {
        events.first { isSoon($0, now: now) } ?? events.first
    }

    /// Активные события по порядку важности: играющая музыка, чашка (она
    /// идёт прямо сейчас), скорая встреча, молчащая музыка, встреча позже.
    ///
    /// Молчащая музыка (`musicIdle` — функция включена, но ничего
    /// не играет) — строка «Ничего не играет», нажатие по ней запускает
    /// плеер. Она встаёт первой, когда в ближайший час ничего нет: встреча
    /// вечером в мини-виде по наведению бесполезна, а включить музыку —
    /// то, ради чего наводят чаще (просьба пользователя).
    static func items(track: NowPlaying?, event: CalendarItem?, caffeine: CaffeineChip?,
                      musicIdle: Bool = false, now: Date = Date()) -> [PreviewItem] {
        var items: [PreviewItem] = []
        let playing = PreviewPanel.hasTrack(track)
        let soon = isSoon(event, now: now)
        if playing { items.append(.music) }
        if caffeine != nil { items.append(.caffeine) }
        if event != nil, soon { items.append(.meeting) }
        if !playing, musicIdle { items.append(.music) }
        if event != nil, !soon { items.append(.meeting) }
        return items
    }

    /// Что на виду: выбранное, если оно ещё активно, иначе первое.
    static func shown(in items: [PreviewItem], selection: PreviewItem?) -> PreviewItem? {
        if let selection, items.contains(selection) { return selection }
        return items.first
    }

    /// Приоритет определяет первый экран, а порядок вкладок фиксирован.
    /// Музыка не должна перемещаться из-под курсора при начале трека.
    static func tabs(in items: [PreviewItem]) -> [PreviewItem] {
        [.music, .meeting, .caffeine].filter { items.contains($0) }
    }

    func tabTitle(event: CalendarItem?) -> String {
        switch self {
        case .music: return t("Музыка")
        case .caffeine: return t("Бодрость")
        case .meeting:
            switch event?.source {
            case .reminder: return t("Напоминание")
            case .things: return t("Задача")
            default: return t("Встреча")
            }
        }
    }
}

/// Мини-представление: то, что видно при наведении, до нажатия.
///
/// Намеренно повторяет раскладку плашки события — значок и одна строка.
/// Наведение и всплывающее уведомление показывают одно и то же по сути,
/// и разная вёрстка для них выглядела бы как сбой, а не как замысел.
struct PreviewPanel: View {
    let track: NowPlaying?
    /// Ближайшая встреча.
    let event: CalendarItem?
    /// Чашка горит — с ней удержание экрана.
    var caffeine: CaffeineChip? = nil
    /// До какого времени держится экран — подпись чашки.
    var caffeineEndsAt: Date? = nil
    /// Что выбрали вкладкой. `nil` — первое по важности.
    var selection: PreviewItem? = nil
    let metrics: NotchMetrics
    /// Точка отсчёта бегущей строки — момент наведения.
    let startDate: Date
    let onTogglePlayback: () -> Void
    /// Перемотать трек на столько секунд — назад со знаком минус.
    let onSkip: (Double) -> Void
    /// Подключиться к встрече по её ссылке.
    let onJoin: (URL) -> Void
    /// Нажали вкладку — показать это событие.
    var onSelect: (PreviewItem) -> Void = { _ in }
    /// Нажали строку чашки — панель бодрости.
    var onOpenCaffeine: () -> Void = {}
    /// Музыка включена в настройках: при тишине в мини-виде строка
    /// «Ничего не играет», которая запускает плеер.
    var musicIdle = false
    /// Переключатель проявляется вместе со строкой мини-вида.
    var tabsShown = true
    /// Имя плеера из настроек — для подсказки строки «Ничего не играет».
    var playerName: String? = nil
    /// Нажали строку «Ничего не играет» — запустить плеер и включить музыку.
    var onStartPlayer: () -> Void = {}

    private static let tabFont = NSFont.systemFont(ofSize: 11, weight: .medium)
    private static let tabHeight: CGFloat = 22
    private static let tabSpacing: CGFloat = 3
    private static let tabPadding: CGFloat = 10
    private static let selectorInset: CGFloat = 2
    private static let selectorGap: CGFloat = 4
    private static let selectorBottomPadding: CGFloat = 8
    private static let singleBottomPadding: CGFloat = 12

    static let selectorExtraHeight = tabHeight + 2 * selectorInset + selectorGap
        + selectorBottomPadding - singleBottomPadding

    private static func tabWidth(_ item: PreviewItem, event: CalendarItem?) -> CGFloat {
        max(58, ceil(TextMeasure.width(item.tabTitle(event: event), font: tabFont)) + 2 * tabPadding)
    }

    static func selectorWidth(items: [PreviewItem], event: CalendarItem?) -> CGFloat {
        guard items.count > 1 else { return 0 }
        return items.reduce(0) { $0 + tabWidth($1, event: event) }
            + CGFloat(items.count - 1) * tabSpacing + 2 * selectorInset
    }

    /// Есть ли что показывать про музыку.
    ///
    /// Нужны и исполнитель, и название: MediaRemote отдаёт сведения порциями
    /// и в паузах между треками присылает огрызки — одно название без
    /// исполнителя или пустоту. Показывать ради них «ничего не играет»
    /// в единственной строке мини-вида расточительно: там полезнее встреча.
    static func hasTrack(_ track: NowPlaying?) -> Bool {
        guard let track, !track.isEmpty else { return false }
        let title = track.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let artist = track.artist?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return !title.isEmpty && !artist.isEmpty
    }

    static func text(track: NowPlaying?, event: CalendarItem? = nil) -> String {
        if hasTrack(track), let track {
            return "\(track.artist ?? "") — \(track.title ?? "")"
        }
        if let event {
            return "\(event.timeLabel) · \(event.title)"
        }
        return t("Ближайших встреч нет")
    }

    /// Строка чашки: «Экран не гаснет · до 14:35» или «без срока».
    static func caffeineText(endsAt: Date?, automatic: Bool = false) -> String {
        if automatic { return t("Бодрость на время работы ИИ") }
        guard let endsAt else { return t("Экран не гаснет · без срока") }
        let formatter = DateFormatter()
        formatter.locale = Settings.shared.language.locale
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        return tf("Экран не гаснет · до %@", formatter.string(from: endsAt))
    }

    /// Текст строки для показанного события.
    static func text(
        for item: PreviewItem?, track: NowPlaying?, event: CalendarItem?, caffeineEndsAt: Date?, automatic: Bool = false
    ) -> String {
        switch item {
        case .music: return hasTrack(track) ? text(track: track) : t("Ничего не играет")
        case .caffeine: return caffeineText(endsAt: caffeineEndsAt, automatic: automatic)
        case .meeting: return text(track: nil, event: event)
        case nil: return text(track: nil, event: nil)
        }
    }

    /// Ссылка на видеозвонок, если строка сейчас про встречу и ссылка у неё есть.
    ///
    /// Та же кнопка, что у плашки в момент начала встречи: навёл на чёлку,
    /// увидел, что созвон через минуту, — и подключаешься оттуда же, а не
    /// ждёшь, пока всплывёт плашка, и не ищешь ссылку в календаре. Одной
    /// функцией на расчёт ширины и на вёрстку — по тому же правилу, что
    /// `ActivityView.button(for:)`: две проверки однажды разошлись бы.
    static func joinLink(track: NowPlaying?, event: CalendarItem?) -> URL? {
        guard !hasTrack(track) else { return nil }
        return event?.link?.url
    }

    /// Раскладка одной строки — для показанного события.
    private static func rowLayout(
        _ item: PreviewItem?, track: NowPlaying?, event: CalendarItem?, caffeineEndsAt: Date?,
        minimumWidth: CGFloat, automatic: Bool
    ) -> ActivityLayout {
        let join = item == .meeting && event?.link != nil
        return ActivityLayout(
            text: text(for: item, track: track, event: event, caffeineEndsAt: caffeineEndsAt, automatic: automatic),
            trailing: nil,
            minimumWidth: minimumWidth,
            trailingExtra: (item == .music && hasTrack(track) ? skipRoom(track) : 0)
                + (join ? ActivityLayout.spacing + ActivityView.answerDiameter : 0)
        )
    }

    /// Ширина мини-вида.
    ///
    /// Ширина одна для всех вкладок, чтобы переключение не сдвигало кнопки.
    /// Учитываем и самую широкую строку, и подписи переключателя.
    static func layout(
        track: NowPlaying?,
        event: CalendarItem?,
        caffeine: CaffeineChip? = nil,
        caffeineEndsAt: Date? = nil,
        selection: PreviewItem? = nil,
        musicIdle: Bool = false,
        metrics: NotchMetrics
    ) -> ActivityLayout {
        let items = PreviewItem.items(track: track, event: event, caffeine: caffeine, musicIdle: musicIdle)
        let shown = PreviewItem.shown(in: items, selection: selection)
        guard items.count > 1 else {
            return rowLayout(shown, track: track, event: event, caffeineEndsAt: caffeineEndsAt,
                             minimumWidth: metrics.closed.width, automatic: caffeine?.isAutomatic == true)
        }
        let selectorFloor = selectorWidth(items: items, event: event)
            + ActivityLayout.leadingPadding + ActivityLayout.trailingPadding
            - ActivityLayout.overhangBeyondNotch
        let floor = max(metrics.closed.width, selectorFloor)
        let widest = items.map {
            rowLayout($0, track: track, event: event, caffeineEndsAt: caffeineEndsAt, minimumWidth: floor, automatic: caffeine?.isAutomatic == true).panelWidth
        }.max() ?? 0
        return rowLayout(shown, track: track, event: event, caffeineEndsAt: caffeineEndsAt,
                         minimumWidth: max(floor, widest - ActivityLayout.overhangBeyondNotch), automatic: caffeine?.isAutomatic == true)
    }

    static func size(
        track: NowPlaying?, event: CalendarItem?, caffeine: CaffeineChip? = nil,
        caffeineEndsAt: Date? = nil, selection: PreviewItem? = nil,
        musicIdle: Bool = false, metrics: NotchMetrics
    ) -> CGSize {
        let layout = Self.layout(track: track, event: event, caffeine: caffeine,
                                 caffeineEndsAt: caffeineEndsAt, selection: selection,
                                 musicIdle: musicIdle, metrics: metrics)
        let base = metrics.activity(width: layout.panelWidth)
        let items = PreviewItem.items(track: track, event: event, caffeine: caffeine, musicIdle: musicIdle)
        return CGSize(width: base.width, height: base.height + (items.count > 1 ? selectorExtraHeight : 0))
    }

    /// Шаг перемотки.
    static let skipStep: Double = 10

    /// Место под две кнопки перемотки и сердечко (если у плеера есть лайк) —
    /// тем же расчётом, что у кнопок ответа в плашках: одной мерой и для
    /// ширины, и для вёрстки.
    static func skipRoom(_ track: NowPlaying?) -> CGFloat {
        let count: CGFloat = (TrackLike.supports(track) ? 1 : 0) + (track?.seekSupported == false ? 0 : 2)
        guard count > 0 else { return 0 }
        return ActivityLayout.spacing + count * ActivityView.answerDiameter + (count - 1) * ActivityView.answerSpacing
    }

    private var items: [PreviewItem] {
        PreviewItem.items(track: track, event: event, caffeine: caffeine, musicIdle: musicIdle)
    }
    private var shown: PreviewItem? { PreviewItem.shown(in: items, selection: selection) }

    private var layout: ActivityLayout {
        Self.layout(track: track, event: event, caffeine: caffeine, caffeineEndsAt: caffeineEndsAt,
                    selection: selection, musicIdle: musicIdle, metrics: metrics)
    }

    var body: some View {
        VStack(spacing: Self.selectorGap) {
            row.frame(maxWidth: .infinity, alignment: .leading)
            if items.count > 1 {
                selector
                    .notchCascade(4, shown: tabsShown, scale: 0.96, lift: 3)
                    .allowsHitTesting(tabsShown)
            }
        }
        .padding(.leading, ActivityLayout.leadingPadding)
        .padding(.trailing, ActivityLayout.trailingPadding)
        .padding(.top, metrics.notchHeight + 6)
        .padding(.bottom, items.count > 1 ? Self.selectorBottomPadding : Self.singleBottomPadding)
        .foregroundStyle(.white)
    }

    private var selector: some View {
        HStack(spacing: Self.tabSpacing) {
            ForEach(PreviewItem.tabs(in: items), id: \.self) { item in
                let selected = item == shown
                Button {
                    if !selected { onSelect(item) }
                } label: {
                    Text(item.tabTitle(event: event))
                        .font(Font(Self.tabFont))
                        .foregroundStyle(.white.opacity(selected ? 1 : NotchStyle.titleOpacity))
                        .lineLimit(1)
                        .frame(width: Self.tabWidth(item, event: event), height: Self.tabHeight)
                        .background {
                            Capsule().fill(.white.opacity(selected ? 0.20 : 0))
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel(hint(for: item))
                .accessibilityAddTraits(selected ? [.isSelected] : [])
            }
        }
        .padding(Self.selectorInset)
        .background(Capsule().fill(.black.opacity(0.38)))
        .overlay(Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 0.5))
        .fixedSize()
        .frame(maxWidth: .infinity)
        .animation(NotchMotion.timed(.easeInOut(duration: 0.15)), value: shown)
    }

    @ViewBuilder
    private var row: some View {
        switch shown {
        case .caffeine:
            // Вся строка — кнопка: чашку открывают ради срока, как и полоску
            // с отсчётом в свёрнутой чёлке.
            Button(action: onOpenCaffeine) {
                HStack(spacing: ActivityLayout.spacing) {
                    caffeineIcon(size: ActivityLayout.iconSize)
                    MarqueeText(
                        text: Self.caffeineText(endsAt: caffeineEndsAt, automatic: caffeine?.isAutomatic == true),
                        font: ActivityLayout.textFont,
                        availableWidth: layout.textWidth,
                        startDate: startDate
                    )
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .notchHint(t("Бодрость"))
        case .music where !Self.hasTrack(track):
            // Тишина: вся строка — кнопка, как у чашки. Перематывать нечего,
            // а нажимают сюда ради одного — включить музыку.
            Button(action: onStartPlayer) {
                HStack(spacing: ActivityLayout.spacing) {
                    // Своя подложка, а не заглушка обложки: у той в середине
                    // нота, и «играть» поверх неё сливалось в кашу.
                    RoundedRectangle(cornerRadius: NotchStyle.artRadius, style: .continuous)
                        .fill(.white.opacity(0.12))
                        .overlay(Image(systemName: "play.fill")
                            .font(.system(size: NotchStyle.font(11), weight: .bold))
                            .foregroundStyle(.white))
                        .frame(width: ActivityLayout.iconSize, height: ActivityLayout.iconSize)
                    MarqueeText(
                        text: t("Ничего не играет"),
                        font: ActivityLayout.textFont,
                        availableWidth: layout.textWidth,
                        startDate: startDate
                    )
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .notchHint(tf("Включить музыку в %@", playerName ?? t("Музыка")))
        default:
            let line = Self.text(for: shown, track: track, event: event, caffeineEndsAt: caffeineEndsAt)
            HStack(spacing: ActivityLayout.spacing) {
                // Новый трек или другая встреча — обложка и строка перетекают,
                // а не подменяются (`NotchMotion.Swap`).
                leading
                    .frame(width: ActivityLayout.iconSize, height: ActivityLayout.iconSize)
                    // Трек — переворот карточкой, встреча — перетекание.
                    .notchFlip(shown == .music ? (track?.title ?? "") : "")
                    .notchSwap(shown == .music ? "" : line, alignment: .center)

                MarqueeText(
                    text: line,
                    font: ActivityLayout.textFont,
                    availableWidth: layout.textWidth,
                    startDate: startDate
                )
                .notchSwap(line)

                if shown == .meeting, let link = event?.link?.url {
                    MeetingJoinButton(url: link, provider: event?.link?.provider.title, action: onJoin)
                }

                if shown == .music, Self.hasTrack(track), Self.skipRoom(track) > 0 {
                    HStack(spacing: ActivityView.answerSpacing) {
                        if TrackLike.supports(track) { TrackLikeButton() }
                        if track?.seekSupported != false {
                            skipButton(symbol: "gobackward.10", hint: t("Назад на 10 секунд"), delta: -Self.skipStep)
                            skipButton(symbol: "goforward.10", hint: t("Вперёд на 10 секунд"), delta: Self.skipStep)
                        }
                    }
                    .fixedSize()
                }
            }
        }
    }

    private func hint(for item: PreviewItem) -> String {
        switch item {
        case .music: return t("Показать музыку")
        case .caffeine: return t("Показать бодрость")
        case .meeting: return event.map { tf("Показать: %@", $0.title) } ?? t("Показать встречу")
        }
    }

    private func caffeineIcon(size: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: NotchStyle.artRadius, style: .continuous)
            .fill(Palette.caffeine.opacity(0.22))
            .overlay(
                Image(systemName: "cup.and.saucer.fill")
                    .font(.system(size: NotchStyle.font(size > 22 ? 11 : 9.5), weight: .semibold))
                    .foregroundStyle(Palette.caffeine)
            )
            .frame(width: size, height: size)
    }

    /// Слева либо обложка-кнопка, либо значок встречи: нажимать в строке
    /// со встречей нечего, а кнопка воспроизведения там сбивала бы с толку.
    @ViewBuilder
    private var leading: some View {
        if shown == .music {
            artworkButton
        } else {
            RoundedRectangle(cornerRadius: NotchStyle.artRadius, style: .continuous)
                .fill(.white.opacity(0.12))
                .overlay(
                    Image(systemName: event?.symbol ?? "calendar")
                        .font(.system(size: NotchStyle.font(12), weight: .medium))
                        .foregroundStyle(event?.color ?? .white.opacity(0.5))
                )
        }
    }

    /// Круглая кнопка перемотки — как кнопки ответа в плашках.
    private func skipButton(symbol: String, hint: String, delta: Double) -> some View {
        Button { onSkip(delta) } label: {
            Image(systemName: symbol)
                .font(.system(size: NotchStyle.font(11), weight: .bold))
                .foregroundStyle(.white.opacity(NotchStyle.primaryOpacity))
                .frame(width: ActivityView.answerDiameter, height: ActivityView.answerDiameter)
                .background(Circle().fill(.white.opacity(0.14)))
        }
        .buttonStyle(NotchButtonStyle(diameter: ActivityView.answerDiameter))
        .notchHint(hint)
    }

    /// Обложка работает кнопкой воспроизведения.
    ///
    /// Значок показан всегда, а не по наведению на саму обложку: мини-вид
    /// и так существует только пока курсор над островом, так что «всегда»
    /// здесь и означает «при наведении». Заодно не нужно хранить состояние
    /// наведения, недоступное без `@State`.
    private var artworkButton: some View {
        Button(action: onTogglePlayback) {
            artwork
                .overlay {
                    ZStack {
                        Color.black.opacity(0.4)
                        Image(systemName: track?.isPlaying == true ? "pause.fill" : "play.fill")
                            .font(.system(size: NotchStyle.font(10), weight: .bold))
                            .symbolSwap(track?.isPlaying == true)
                            .foregroundStyle(.white)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: NotchStyle.artRadius, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: NotchStyle.artRadius, style: .continuous))
        }
        .buttonStyle(PressableStyle())
        // Обложка — картинка, своего текста у неё нет: без имени диктор
        // объявлял бы её просто «кнопкой». Подпись меняется вместе
        // со значком, как и у кнопки воспроизведения в раскрытой панели.
        .notchHint(track?.isPlaying == true ? t("Пауза") : t("Играть"))
    }


    private var artwork: some View {
        // Обложка приходит позже названия — проявляется, а не подменяет.
        artworkImage
            .animation(NotchMotion.timed(.easeOut(duration: 0.28)), value: track?.artwork?.count)
    }

    @ViewBuilder
    private var artworkImage: some View {
        if let data = track?.artwork, let image = NSImage(data: data) {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .clipShape(RoundedRectangle(cornerRadius: NotchStyle.artRadius, style: .continuous))
        } else {
            RoundedRectangle(cornerRadius: NotchStyle.artRadius, style: .continuous)
                .fill(.white.opacity(0.12))
                .overlay(
                    Image(systemName: "music.note")
                        .font(.system(size: NotchStyle.font(12), weight: .medium))
                        .foregroundStyle(.white.opacity(0.5))
                )
        }
    }
}

/// Значок направления, всплывающий при свайпе двумя пальцами.
///
/// Без подложки: он показывается в расширении острова, где под ним пусто,
/// и кружок вокруг выглядел бы лишней деталью.
struct SwipeIndicator: View {
    let direction: SwipeDirection
    /// Трек уже переключён — значок «щёлкает»: рывок в сторону перелистывания
    /// с отскоком и встряска стрелок. Видно, что жест засчитан.
    var committed = false

    var body: some View {
        let sign: Double = direction == .next ? 1 : -1
        Image(systemName: direction == .next ? "forward.fill" : "backward.fill")
            .font(.system(size: NotchStyle.font(14), weight: .semibold))
            .foregroundStyle(.white)
            .symbolSwap(direction == .next)
            .symbolEffect(.bounce.byLayer, options: .speed(1 / NotchMotion.slowdown),
                          value: NotchMotion.reduced ? false : committed)
            .keyframeAnimator(initialValue: 0.0, trigger: NotchMotion.reduced ? false : committed) { view, x in
                view.offset(x: x)
            } keyframes: { _ in
                KeyframeTrack {
                    SpringKeyframe(committed ? 9 * sign : 0, duration: 0.09 * NotchMotion.slowdown, spring: .snappy)
                    SpringKeyframe(0, duration: 0.4 * NotchMotion.slowdown, spring: .bouncy)
                }
            }
            .frame(width: NotchSizing.swipeExtension)
            // Плашки под чёлкой здесь быть не может: указатель живёт
            // во время жеста двумя пальцами, а не по наведению — показывать
            // подпись некому и некогда. Имя всё равно нужно: значок
            // сообщает, куда переключится трек, если довести палец.
            .accessibilityLabel(direction == .next ? t("Следующий трек") : t("Предыдущий трек"))
    }
}
