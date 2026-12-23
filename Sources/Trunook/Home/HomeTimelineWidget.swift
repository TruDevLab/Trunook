import SwiftUI

/// Плитка «Шкала дня»: лента дня с «сейчас» посередине.
///
/// Одна вёрстка на все размеры — лента: слева прошедшее, справа будущее,
/// отметка «сейчас» стоит в середине, и едет шкала, а не она. Вопрос,
/// ради которого на плитку смотрят, — «что было и что меня ждёт», и лента
/// отвечает на него обеими половинами сразу. Прежняя вертикальная шкала
/// в два ряда показывала день сверху вниз и не отличалась от панели
/// календаря; пользователь попросил плитку как «Ленту дня» из набросков
/// редизайна (30 октября).
///
/// На ленте — встречи дня и идущий таймер. Воды и музыки на ней нет:
/// заходы воды хранятся без времени, а музыка — без истории, и положить
/// их на шкалу можно было бы только выдумав.
///
/// Отдельная плитка, а не представление у «Ближайших встреч»: у списка
/// встреч свой вопрос — «что дальше», и на него он честно отвечает строками.
struct TimelineWidget: View {
    let widget: HomeWidget
    @ObservedObject var planner: CalendarPlanner
    @ObservedObject var timer: TimerService
    let actions: HomeActions
    @ObservedObject private var feed = TrudaybookFeed.shared

    private var mail: [DayMailMark] {
        feed.current()?.marks(on: planner.day) ?? []
    }

    /// Ширина часа на ленте. Столько, чтобы в получасовую встречу влезало
    /// короткое название: по ширине плитки берётся столько часов, сколько
    /// встаёт с таким шагом.
    private static var hourWidth: CGFloat { NotchStyle.scaled(84) }

    private var inner: CGSize { HomeTile<EmptyView>.inner(widget.size) }
    private var isTall: Bool { widget.size.rows > 1 }

    private var captionHeight: CGFloat { NotchStyle.scaled(14) }
    private var nextRowHeight: CGFloat { NotchStyle.scaled(26) }
    private var spacing: CGFloat { isTall ? 6 : 2 }

    /// Место под ленту: плитка без подписи и, в два ряда, без строки
    /// ближайшего дела.
    private var stripeSize: CGSize {
        let taken = captionHeight + spacing + (isTall ? nextRowHeight + spacing : 0)
        return CGSize(width: inner.width, height: max(0, inner.height - taken))
    }

    /// Окно ленты в минутах: от трёх до восьми часов, шагом в полчаса.
    /// Меньше трёх — час прошлого и час будущего, это уже не день;
    /// больше восьми — встречи сжимаются в штрихи без названий.
    private var span: Int {
        let halfHours = Int((Double(inner.width / Self.hourWidth) * 2).rounded())
        return min(16, max(6, halfHours)) * 30
    }

    var body: some View {
        HomeTile(widget: widget, onTap: actions.openCalendar, hint: t("Открыть календарь")) {
            // Такт в полминуты — им живёт отметка «сейчас». Чаще незачем:
            // минута на ленте — доля точки.
            TimelineView(.periodic(from: .now, by: 30)) { context in
                let timeline = DayTimeline.make(
                    items: planner.events,
                    day: planner.day,
                    now: context.date
                ).centered(span: span)
                let next = DayAgenda.nextIndex(in: planner.events, now: context.date)
                    .map { planner.events[$0] }
                VStack(alignment: .leading, spacing: spacing) {
                    HomeCaption(
                        kind: widget.kind,
                        title: Self.title(planner.day, now: context.date),
                        trailing: trailing(timeline, next: next, now: context.date)
                    )
                    DayStripe(
                        timeline: timeline,
                        items: planner.events,
                        focus: focus(now: context.date),
                        size: stripeSize,
                        showsNowLabel: isTall,
                        mail: mail
                    )
                    if isTall {
                        nextRow(next, now: context.date)
                    }
                }
            }
        }
        // Разметку дня планировщик держит для открытого дня: открываем его
        // здесь, иначе после листания в календаре плитка показала бы тот
        // день, на котором календарь закрыли. Так же поступает «Месяц».
        .onAppear { planner.open() }
    }

    // MARK: - Подписи

    /// Справа в подписи. В один ряд — ближайшее дело, ради него на плитку
    /// и смотрят, а места под отдельную строку нет. В два ряда ближайшее
    /// стоит своей строкой под лентой, и повторять его незачем.
    /// Не сегодняшний день — окно ленты: «сейчас» там нет, и без окна
    /// неясно, какую часть дня показывают.
    private func trailing(_ timeline: DayTimeline, next: CalendarItem?, now: Date) -> String? {
        guard !planner.events.isEmpty else { return t("свободно") }
        guard timeline.currentMinute != nil else {
            return DayTimeline.rangeLabel(from: timeline.startMinute, to: timeline.endMinute)
        }
        guard !isTall, let next else { return nil }
        return Self.shortTitle(next.title) + " · " + DayAgenda.badge(for: next, now: now)
    }

    /// Название дела в подписи — не длиннее шестнадцати знаков: подпись
    /// плитки в одну строку, и длинное название вытеснило бы время,
    /// а время здесь важнее.
    static func shortTitle(_ title: String, limit: Int = 16) -> String {
        title.count > limit ? String(title.prefix(limit - 1)) + "…" : title
    }

    /// Строка ближайшего дела под лентой: цвет календаря, название,
    /// «через 13 мин · 14:45–15:15» и кнопка подключения, если у встречи
    /// есть ссылка.
    @ViewBuilder
    private func nextRow(_ next: CalendarItem?, now: Date) -> some View {
        HStack(spacing: 6) {
            if let next {
                Circle()
                    .fill(next.color)
                    .frame(width: 6, height: 6)
                Text(next.title)
                    .font(.system(size: NotchStyle.font(11.5), weight: .semibold))
                    .foregroundStyle(.white.opacity(0.95))
                    .lineLimit(1)
                    .layoutPriority(1)
                Text(DayAgenda.badge(for: next, now: now) + " · " + CalendarPanel.span(next))
                    .font(.system(size: NotchStyle.font(10.5)))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(NotchStyle.tertiaryOpacity))
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let link = next.link {
                    MeetingJoinButton(
                        url: link.url,
                        provider: link.provider.title,
                        diameter: NotchStyle.scaled(24),
                        action: actions.join
                    )
                }
            } else {
                Text(t("Дальше свободно"))
                    .font(.system(size: NotchStyle.font(11)))
                    .foregroundStyle(.white.opacity(NotchStyle.tertiaryOpacity))
                Spacer(minLength: 0)
            }
        }
        .frame(height: nextRowHeight)
    }

    // MARK: - Таймер

    /// Отрезок идущего таймера в минутах от полуночи: начало вычисляется
    /// назад от «сейчас» по прошедшему, конец — вперёд по оставшемуся.
    /// Секундомер и стоящий таймер не рисуются: у первого нет конца,
    /// у второго — места во времени.
    private func focus(now: Date, calendar: Calendar = .current) -> ClosedRange<Int>? {
        guard timer.mode == .timer, timer.isRunning,
              calendar.isDate(planner.day, inSameDayAs: now) else { return nil }
        let minute = now.timeIntervalSince(calendar.startOfDay(for: now)) / 60
        let start = max(0, Int((minute - timer.elapsed / 60).rounded()))
        let end = Int((minute + timer.remaining / 60).rounded())
        return start...max(start + 1, end)
    }

    /// «Сегодня» или дата: плитка показывает открытый в календаре день,
    /// а он почти всегда сегодняшний.
    static func title(_ day: Date, now: Date, calendar: Calendar = .current) -> String {
        calendar.isDate(day, inSameDayAs: now)
            ? t("Сегодня")
            : CalendarPanel.dayLabel(day)
    }
}

// MARK: - Лента

/// Лента дня: часы по горизонтали, встречи полосами, таймер дорожкой
/// под ними, «сейчас» — белой чертой.
///
/// Прошедшее приглушено, а не убрано: левая половина ленты отвечает
/// на «что уже было», и пустая она читалась бы как свободное утро.
struct DayStripe: View {
    let timeline: DayTimeline
    let items: [CalendarItem]
    /// Отрезок идущего таймера, минуты от полуночи.
    var focus: ClosedRange<Int>?
    let size: CGSize
    /// Плашка «сейчас» над чертой. Только в высокой плитке: в низкой
    /// она съела бы треть высоты полос.
    var showsNowLabel = false
    /// Письма дня из Trudaybook — точками в своей полоске под встречами.
    var mail: [DayMailMark] = []

    private static var labelHeight: CGFloat { NotchStyle.scaled(12) }
    private static var nowLabelHeight: CGFloat { NotchStyle.scaled(13) }
    private static var focusHeight: CGFloat { NotchStyle.scaled(5) }
    /// Уже этого полоса не видна вовсе.
    private static let minimumBlockWidth: CGFloat = 3
    /// Уже этого название в полосу не пишется: две буквы и многоточие
    /// читаются хуже, чем цвет без подписи.
    private static var titledBlockWidth: CGFloat { NotchStyle.scaled(30) }
    /// Насколько гаснет прошедшее.
    private static let pastOpacity = 0.4

    private var topInset: CGFloat { showsNowLabel ? Self.nowLabelHeight + 2 : 0 }
    private var trackHeight: CGFloat { max(8, size.height - Self.labelHeight - topInset) }
    private var focusGap: CGFloat { focus == nil ? 0 : Self.focusHeight + 3 }
    /// Своя полоска под точки писем. Поверх полос, как у прежней ленты,
    /// нельзя: в низкой плитке точки ложились прямо на название встречи.
    private var mailGap: CGFloat { shownMail.isEmpty ? 0 : 6 }
    private var blocksHeight: CGFloat { max(4, trackHeight - focusGap - mailGap) }

    private var shownMail: [DayMailMark] {
        mail.filter { $0.minute >= timeline.startMinute && $0.minute <= timeline.endMinute }
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .topLeading) {
                if showsNowLabel { nowLabel }
                ZStack(alignment: .topLeading) {
                    ticks
                    ForEach(timeline.blocks) { block in
                        blockView(block)
                    }
                    focusTrack
                    mailDots
                    nowLine
                }
                .frame(width: size.width, height: trackHeight, alignment: .topLeading)
                .clipped()
                .offset(y: topInset)
            }
            .frame(width: size.width, height: trackHeight + topInset, alignment: .topLeading)
            labels
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    private func x(of minute: Int) -> CGFloat {
        CGFloat(timeline.fraction(of: minute)) * size.width
    }

    private var now: Int? { timeline.currentMinute }

    /// Целые часы внутри окна. Окно ленты не по часам — первый час
    /// округляется вверх.
    private var hourMarks: [Int] {
        let step = 60 * DayTimeline.hourStep(
            hours: timeline.hours,
            // Под подпись «14:00» и воздух вокруг неё.
            fitting: max(1, Int(size.width / NotchStyle.scaled(34)))
        )
        let first = (timeline.startMinute + 59) / 60 * 60
        guard first <= timeline.endMinute else { return [] }
        return Array(stride(from: first, through: timeline.endMinute, by: step))
    }

    private var ticks: some View {
        ForEach(hourMarks, id: \.self) { minute in
            Rectangle()
                .fill(.white.opacity(0.08))
                .frame(width: 1, height: trackHeight)
                .offset(x: min(x(of: minute), size.width - 1))
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func blockView(_ block: DayTimeline.Block) -> some View {
        if items.indices.contains(block.index) {
            let event = items[block.index]
            let left = x(of: block.startMinute)
            let width = max(Self.minimumBlockWidth, x(of: block.endMinute) - left)
            // Полоса, начатая до окна, обрезается по левому краю, а не
            // уезжает за него: иначе её название пряталось бы за краем.
            let shownLeft = max(0, left)
            let shownWidth = min(width - (shownLeft - left), size.width - shownLeft)
            // Одновременные дела делят высоту ленты, а не ложатся друг
            // на друга: наложение читалось бы как одно дело подлиннее.
            let height = max(2, (blocksHeight - CGFloat(block.lanes - 1)) / CGFloat(block.lanes))
            let past = now.map { block.endMinute <= $0 } ?? false
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: NotchStyle.scaled(4), style: .continuous)
                    .fill(event.color.opacity(0.55))
                if shownWidth >= Self.titledBlockWidth, height >= NotchStyle.scaled(11) {
                    Text(event.title)
                        .font(.system(size: NotchStyle.font(9), weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .padding(.horizontal, 4)
                }
            }
            .frame(width: max(0, shownWidth), height: height)
            .opacity(past ? Self.pastOpacity : 1)
            .offset(x: shownLeft, y: CGFloat(block.lane) * (height + 1))
            .accessibilityLabel(event.title)
            .accessibilityValue(CalendarPanel.span(event))
        }
    }

    /// Таймер: пройденное сплошным, оставшееся бледным — граница между
    /// ними совпадает с чертой «сейчас».
    @ViewBuilder
    private var focusTrack: some View {
        if let focus, let now {
            let y = trackHeight - Self.focusHeight
            let start = max(0, x(of: focus.lowerBound))
            let middle = min(size.width, max(start, x(of: now)))
            let end = min(size.width, max(middle, x(of: focus.upperBound)))
            Capsule()
                .fill(Palette.timer.opacity(0.35))
                .frame(width: max(0, end - start), height: Self.focusHeight)
                .offset(x: start, y: y)
            Capsule()
                .fill(Palette.timer)
                .frame(width: max(0, middle - start), height: Self.focusHeight)
                .offset(x: start, y: y)
                .accessibilityLabel(t("Таймер"))
        }
    }

    private var mailDots: some View {
        ForEach(Array(shownMail.enumerated()), id: \.offset) { _, mark in
            Circle()
                .fill(mark.important ? Palette.amber : Color.white)
                .opacity(mark.done ? 0.35 : 0.95)
                .frame(width: 4, height: 4)
                .offset(x: min(max(0, x(of: mark.minute) - 2), size.width - 4), y: blocksHeight + 2)
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var nowLine: some View {
        if let now {
            Capsule()
                .fill(.white)
                .frame(width: 2, height: trackHeight)
                .offset(x: min(max(0, x(of: now) - 1), size.width - 2))
                .accessibilityHidden(true)
        }
    }

    /// Плашка «сейчас» над чертой. У краёв суток черта уходит от середины,
    /// и плашка прижимается к краю ленты, а не режется им.
    @ViewBuilder
    private var nowLabel: some View {
        if let now {
            let width = NotchStyle.scaled(42)
            Text(t("сейчас"))
                .font(.system(size: NotchStyle.font(8.5), weight: .semibold))
                .foregroundStyle(.black)
                .lineLimit(1)
                .fixedSize()
                .frame(width: width, height: Self.nowLabelHeight)
                .background(Capsule().fill(.white))
                .offset(x: min(max(0, x(of: now) - width / 2), size.width - width))
                .accessibilityHidden(true)
        }
    }

    private var labels: some View {
        let width = NotchStyle.scaled(30)
        return ZStack(alignment: .topLeading) {
            ForEach(hourMarks, id: \.self) { minute in
                Text(String(format: "%d:00", minute / 60 % 24))
                    .font(.system(size: NotchStyle.font(9)))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(NotchStyle.tertiaryOpacity))
                    .fixedSize()
                    .frame(width: width)
                    // Подпись стоит под своей чертой, крайние прижаты
                    // к краям: иначе вылезают за плитку и режутся.
                    .offset(x: max(0, min(x(of: minute) - width / 2, size.width - width)))
            }
        }
        .frame(width: size.width, height: Self.labelHeight, alignment: .topLeading)
        .clipped()
        .accessibilityHidden(true)
    }
}
