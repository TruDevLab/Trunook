import SwiftUI
import TrunookXPC

// MARK: - Музыка

/// Трек и одна кнопка — «играть» или «пауза».
///
/// «Назад» и «вперёд» не добавлены и в широкой плитке: перематывают свайпом
/// двумя пальцами, а кнопки повторяли бы жест ценой места под название.
///
/// Когда ничего не играет, нажатие на плитку и на «играть» запускает плеер
/// из настроек и включает в нём музыку (`MusicPlayer.start`): MediaRemote
/// без играющего отдаёт «играть» «Музыке» Apple.
struct MusicWidget: View {
    let widget: HomeWidget
    @ObservedObject var music: MusicClient
    @ObservedObject var settings: Settings

    var body: some View {
        HomeTile(widget: widget,
                 onTap: hasTrack ? nil : openPlayer,
                 hint: hasTrack ? nil : playerHint) {
            switch widget.size {
            case .small:
                HStack(spacing: 6) {
                    artwork(side: 38)
                    Spacer(minLength: 0)
                    transport
                }
                .frame(maxHeight: .infinity)
            case .large:
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .top) {
                        artwork(side: 64)
                        Spacer(minLength: 0)
                        transport
                    }
                    titles
                }
            default:
                HStack(spacing: 10) {
                    artwork(side: widget.size == .full ? 44 : 40)
                    titles
                    Spacer(minLength: 6)
                    transport
                }
                .frame(maxHeight: .infinity)
            }
        }
    }

    /// Играет ли что-нибудь на самом деле: в паузах между треками
    /// MediaRemote присылает запись с пустым названием.
    private var hasTrack: Bool { !(music.nowPlaying?.title ?? "").isEmpty }

    private var titles: some View {
        titleStack.notchSwap(music.nowPlaying?.title)
    }

    private var titleStack: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(hasTrack ? music.nowPlaying?.title ?? "" : t("Ничего не играет"))
                .font(.system(size: NotchStyle.font(12.5), weight: .semibold))
                .lineLimit(1)
            if hasTrack, let artist = music.nowPlaying?.artist, !artist.isEmpty {
                Text(artist)
                    .font(.system(size: NotchStyle.font(11)))
                    .foregroundStyle(.white.opacity(NotchStyle.secondaryOpacity))
                    .lineLimit(1)
            }
        }
    }

    private func artwork(side: CGFloat) -> some View {
        Group {
            if let data = music.nowPlaying?.artwork, let image = NSImage(data: data) {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                RoundedRectangle(cornerRadius: NotchStyle.rowRadius, style: .continuous)
                    .fill(.white.opacity(0.12))
                    .overlay(
                        Image(systemName: "music.note")
                            .foregroundStyle(.white.opacity(NotchStyle.secondaryOpacity))
                    )
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: NotchStyle.rowRadius, style: .continuous))
        // Обложка, пришедшая позже названия, проявляется; новый трек —
        // переворот карточкой, как в мини-виде и плашке.
        .animation(NotchMotion.timed(.easeOut(duration: 0.28)), value: music.nowPlaying?.artwork?.count)
        .notchFlip(music.nowPlaying?.title)
    }

    private var transport: some View {
        HStack(spacing: 6) {
            // Сердечко — когда есть трек и плитка не самая маленькая:
            // в 1×1 место только под «играть».
            if TrackLike.supports(music.nowPlaying), widget.size != .small {
                TrackLikeButton(diameter: 30)
            }
            playButton
        }
    }

    private var playButton: some View {
        let isPlaying = music.nowPlaying?.isPlaying == true
        return HomeTileButton(
            symbol: isPlaying ? "pause.fill" : "play.fill",
            hint: isPlaying ? t("Пауза") : (hasTrack ? t("Играть") : playerHint),
            diameter: 30
        ) {
            if hasTrack { music.send(.togglePlayPause) } else { openPlayer() }
        }
    }

    private func openPlayer() { MusicPlayer.start(settings.musicPlayer) }

    private var playerHint: String {
        tf("Включить музыку в %@", MusicPlayer.name(for: settings.musicPlayer) ?? t("Музыка"))
    }
}

// MARK: - Ближайшие встречи

/// Ближайшее время и то, что идёт следом.
///
/// В один ряд — одна встреча, в два — до трёх. Подключиться можно в любой
/// плитке — круглой кнопкой с камерой (`MeetingJoinButton`), она не отнимает
/// места у названия. Ссылка рядом — только во всю ширину.
struct ScheduleWidget: View {
    let widget: HomeWidget
    let events: [CalendarItem]
    let actions: HomeActions

    static var rowHeight: CGFloat { NotchStyle.scaled(34) }

    private var capacity: Int {
        let height = HomeTile<EmptyView>.inner(widget.size).height
        return max(1, Int((height + NotchStyle.rowSpacing) / (Self.rowHeight + NotchStyle.rowSpacing)))
    }

    private var visible: [CalendarItem] { Array(events.prefix(capacity)) }

    private var showsCopy: Bool { widget.size.columns == HomeGrid.columns }

    var body: some View {
        HomeTile(widget: widget, onTap: actions.openCalendar, hint: t("Открыть календарь")) {
            if visible.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    HomeCaption(kind: widget.kind)
                    HomeEmpty(text: t("Встреч нет"))
                }
            } else {
                // В один ряд строка встаёт по центру плитки, в два — сверху:
                // список, повисший посередине, читается как недогруженный.
                VStack(alignment: .leading, spacing: NotchStyle.rowSpacing) {
                    ForEach(visible) { event in
                        row(event)
                    }
                }
                .frame(maxHeight: .infinity, alignment: widget.size.rows == 1 ? .center : .top)
            }
        }
    }

    private func row(_ event: CalendarItem) -> some View {
        HStack(spacing: 8) {
            Button { actions.openItem(event) } label: {
                HStack(spacing: 8) {
                    Circle()
                        .fill(event.color)
                        .frame(width: 7, height: 7)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(event.title)
                            .font(.system(size: NotchStyle.font(12)))
                            .lineLimit(1)
                        Text(event.isAllDay ? event.timeLabel : "\(event.timeLabel) · \(event.countdown())")
                            .font(.system(size: NotchStyle.font(10), weight: .medium))
                            .foregroundStyle(.white.opacity(0.55))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                }
                .frame(height: Self.rowHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .notchActionHint(t("Открыть в Календаре"))

            if let link = event.link {
                if showsCopy {
                    Button { actions.copyLink(link.url) } label: {
                        Image(systemName: "link")
                            .font(.system(size: NotchStyle.font(11), weight: .semibold))
                            .padding(7)
                            .background(Circle().fill(.white.opacity(0.18)))
                    }
                    .buttonStyle(PressableStyle())
                    .notchHint(t("Скопировать ссылку"))
                }

                MeetingJoinButton(url: link.url, provider: link.provider.title, action: actions.join)
            }
        }
    }
}

// MARK: - Месяц

/// Сетка месяца: сегодня выделено, дни со встречами ярче пустых.
struct MonthWidget: View {
    let widget: HomeWidget
    @ObservedObject var planner: CalendarPlanner
    let actions: HomeActions

    var body: some View {
        let grid = planner.grid
        HomeTile(widget: widget, onTap: actions.openCalendar, hint: t("Открыть календарь")) {
            VStack(alignment: .leading, spacing: 2) {
                HomeCaption(kind: widget.kind, title: Self.monthTitle(grid.anchor))
                VStack(spacing: 0) {
                    ForEach(grid.weeks) { week in
                        HStack(spacing: 0) {
                            ForEach(week.days) { day in
                                cell(day)
                            }
                        }
                        .frame(maxHeight: .infinity)
                    }
                }
            }
        }
        // Разметку дней планировщик держит только для открытого месяца:
        // открываем его здесь, иначе после листания в календаре плитка
        // показала бы тот месяц, на котором календарь закрыли.
        .onAppear { planner.open() }
    }

    private func cell(_ day: CalendarMonth.Day) -> some View {
        let isToday = planner.isToday(day.date)
        let marked = planner.hasEvents(day.date)
        return Text("\(day.number)")
            .font(.system(size: NotchStyle.font(9.5), weight: isToday || marked ? .bold : .regular))
            .monospacedDigit()
            .foregroundStyle(.white.opacity(
                !day.isInMonth ? 0.2 : (isToday || marked ? NotchStyle.primaryOpacity : 0.5)
            ))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                Circle()
                    .fill(Palette.calendar.opacity(isToday ? 0.55 : 0))
                    .frame(width: 16, height: 16)
            )
    }

    /// «Сентябрь» — месяц отдельно, без числа и в именительном падеже.
    static func monthTitle(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Localization.shared.resolved.locale
        formatter.setLocalizedDateFormatFromTemplate("LLLL")
        return formatter.string(from: date).capitalizedFirst
    }
}

// MARK: - Задачи

struct TasksWidget: View {
    let widget: HomeWidget
    @ObservedObject var things: ThingsService
    let actions: HomeActions

    var body: some View {
        let tasks = things.todayTitles
        let capacity = HomeListRow.capacity(widget.size)
        let shown = Array(tasks.prefix(capacity))
        HomeTile(widget: widget, onTap: actions.openTasks, hint: t("Открыть в Things")) {
            VStack(alignment: .leading, spacing: 4) {
                HomeCaption(
                    kind: widget.kind,
                    trailing: tasks.count > shown.count ? "+\(tasks.count - shown.count)" : nil
                )
                if tasks.isEmpty {
                    HomeEmpty(text: t("Задач на сегодня нет"))
                } else {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(shown.enumerated()), id: \.offset) { _, task in
                            HStack(spacing: 6) {
                                Image(systemName: "circle")
                                    .font(.system(size: NotchStyle.font(8), weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.5))
                                HomeListRow(text: task)
                            }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Вопрос к ИИ

/// Плитка, похожая на поле ввода.
///
/// Набирать прямо в ней нельзя, и это не упрощение: вырез фокуса не отбирает,
/// пока его не попросят, — на этом держится «выделил, спросил, вставил
/// обратно». Нажатие открывает разговор с фокусом в настоящем поле.
struct AskWidget: View {
    let widget: HomeWidget
    @ObservedObject var settings: Settings
    let actions: HomeActions
    @ObservedObject private var draft = AskWidgetDraft.shared

    var body: some View {
        // Нажатие по телу плитки отдано полю: щелчок мимо строки набора
        // открывал бы команды, и попасть в поле было бы лотереей.
        // Без модели поля нет, и плитка по-прежнему ведёт в команды.
        HomeTile(
            widget: widget,
            onTap: widget.size != .small && actions.askQuestion != nil ? nil : actions.ask,
            hint: t("Команды")
        ) {
            if widget.size == .small {
                compact
            } else if actions.askQuestion != nil {
                input
            } else {
                field
            }
        }
    }

    /// Строка набора: пишут прямо в плитке, Enter отправляет вопрос
    /// модели — панель команд открывается уже с ответом.
    ///
    /// Щелчок в поле отдаёт вырезу клавиатуру: главный экран фокус
    /// не берёт, и без этого набор ушёл бы в окно под ним.
    private var input: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles")
                .font(.system(size: NotchStyle.font(12), weight: .semibold))
                .foregroundStyle(widget.kind.tint)
            FocusedTextField(
                text: $draft.text,
                placeholder: t("Спросите модель"),
                onSubmit: submit,
                onFocusChange: { focused in
                    draft.isFocused = focused
                    if focused { actions.takeKeyboard() }
                },
                focusesOnAppear: false
            )
            .frame(height: NotchStyle.scaled(18))
            .accessibilityLabel(t("Вопрос к ИИ"))
            if let dictate {
                HomeTileButton(symbol: "mic.fill", hint: t("Надиктовать вопрос"), action: dictate)
            }
        }
        .padding(.horizontal, 10)
        .frame(maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: NotchStyle.rowRadius, style: .continuous)
                .strokeBorder(.white.opacity(draft.isFocused ? 0.34 : 0.14), lineWidth: 1)
        )
    }

    /// Enter в поле: пустое не отправляется, набранное стирается сразу —
    /// вопрос уже ушёл в панель команд, и в плитке ему не место.
    private func submit() {
        let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let askQuestion = actions.askQuestion else { return }
        draft.text = ""
        askQuestion(text)
    }

    /// Без модели: полоса, похожая на поле набора, — нажатие открывает
    /// команды и заметки.
    private var field: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles")
                .font(.system(size: NotchStyle.font(12), weight: .semibold))
                .foregroundStyle(widget.kind.tint)
            Text(t("Команды и заметки…"))
                .font(.system(size: NotchStyle.font(12.5)))
                .foregroundStyle(.white.opacity(NotchStyle.tertiaryOpacity))
                .lineLimit(1)
            Spacer(minLength: 4)
            if let dictate {
                HomeTileButton(symbol: "mic.fill", hint: t("Надиктовать вопрос"), action: dictate)
            }
        }
        .padding(.horizontal, 10)
        .frame(maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: NotchStyle.rowRadius, style: .continuous)
                .strokeBorder(.white.opacity(0.14), lineWidth: 1)
        )
    }

    /// Плитка 1×1: кнопка диктовки и название.
    ///
    /// Без рамки поля и без «Спросить…»: в клетку они встали бы обрезанным
    /// обещанием набора, которого здесь всё равно нет. Остаётся то, за чем
    /// к плитке тянутся, — голос под пальцем; нажатие мимо кнопки открывает
    /// команды, как и у плиток пошире.
    private var compact: some View {
        VStack(spacing: 3) {
            if let dictate {
                HomeTileButton(symbol: "mic.fill", hint: t("Надиктовать вопрос"), action: dictate)
            } else {
                // Голос выключен — на месте кнопки значок функции: иначе
                // плитка осталась бы пустой клеткой с одной подписью.
                Image(systemName: widget.kind.symbol)
                    .font(.system(size: NotchStyle.font(16), weight: .medium))
                    .foregroundStyle(widget.kind.tint)
                    .frame(height: NotchStyle.scaled(26))
            }
            Text(widget.kind.title)
                .font(.system(size: NotchStyle.font(10.5), weight: .medium))
                .foregroundStyle(.white.opacity(0.9))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Надиктовать вопрос: открыть команды и сразу начать запись.
    ///
    /// Пусто, когда голос выключен: кнопка, которая ответит «включите
    /// в настройках», в плитке 1×1 была бы единственной.
    private var dictate: (() -> Void)? {
        guard settings.voiceEnabled, let ask = actions.ask else { return nil }
        return {
            ask()
            actions.dictateQuestion()
        }
    }
}

/// Набранное в плитке «Вопрос к ИИ».
///
/// Отдельным объектом, а не полем плитки: `@State` в этом тулчейне
/// недоступен, а плитку SwiftUI пересобирает при каждой перерисовке
/// главного экрана — набранное пропадало бы на полуслове.
final class AskWidgetDraft: ObservableObject {
    static let shared = AskWidgetDraft()
    @Published var text = ""
    /// Поле в фокусе — обводка ярче, как у поля панели команд.
    @Published var isFocused = false
}
