import SwiftUI
import AppKit
import TrunookXPC

/// Размеры плашки события.
///
/// Ширина считается по фактической ширине текста ещё до вёрстки: короткое
/// событие получает компактную плашку, длинное упирается в потолок и включает
/// бегущую строку. Раскладка по бокам от чёлки, которая была здесь раньше,
/// этого не позволяла — содержимое переменной ширины из неё вылезало.
struct ActivityLayout {
    // Поля отмеряются **от чёрного тела**, а не от рамки.
    //
    // Форма плашки уводит верхние уголки наружу, и тело у́же рамки
    // на `NotchStyle.shoulderInset` с каждой стороны. Прежние двадцать точек
    // слева превращались в восемь, а четырнадцать справа — в два: значок
    // и число липли к краям, и видно это было только на снимке. Ровно та же
    // ловушка, что ловили в панели ответа модели и в таймере, — плашку тогда
    // не тронули.
    //
    /// Слева отступ больше: обложка вплотную к скруглению выглядит зажатой.
    static var leadingPadding: CGFloat { NotchStyle.shoulderInset + 14 }
    static var trailingPadding: CGFloat { NotchStyle.shoulderInset + 10 }
    static let spacing: CGFloat = 8
    static let iconSize: CGFloat = 24
    static let maxWidth: CGFloat = 360
    /// Потолок для плашек, которые ждут ответа.
    ///
    /// Шире обычного нарочно: обычная плашка сообщает, и недочитанное
    /// можно дочитать бегущей строкой, а у вопроса другой срок годности —
    /// отвечают на него одним нажатием и сразу. Поймано снимком: «Встреча
    /// «Созвон с командой» · Пн, 21 сент., 15:00» уезжала за оба края,
    /// и в кадре стояло «…озвон с командой» · Пн, 21 сент., 1…».
    static let maxAskWidth: CGFloat = 470
    /// Насколько плашка должна выступать за края свёрнутой формы, чтобы
    /// читаться как раскрытие, а не как случайный обрубок.
    static let overhangBeyondNotch: CGFloat = 32

    static let textFont = NSFont.systemFont(ofSize: 12, weight: .medium)
    static let trailingFont = NSFont.systemFont(ofSize: 12, weight: .semibold)

    /// Ширина всей плашки.
    let panelWidth: CGFloat
    /// Сколько остаётся тексту после значка и числа справа.
    let textWidth: CGFloat

    /// Готовые размеры — для плашки со своей раскладкой (помощь при письме).
    init(panelWidth: CGFloat, textWidth: CGFloat) {
        self.panelWidth = panelWidth
        self.textWidth = textWidth
    }

    /// - Parameters:
    ///   - minimumWidth: ширина свёрнутой формы. Плашка не имеет права стать
    ///     уже неё — иначе остров получается меньше самого выреза.
    ///   - trailingIsButton: у кнопки есть собственные поля, и без запаса
    ///     её подпись обрезалась бы.
    ///   - trailingExtra: место под значок справа от значения — например,
    ///     под крестик, которым убирают плашку полки.
    init(
        text: String,
        trailing: String?,
        minimumWidth: CGFloat,
        trailingIsButton: Bool = false,
        trailingExtra: CGFloat = 0,
        maxWidth: CGFloat = ActivityLayout.maxWidth
    ) {
        let trailingWidth = trailing.map {
            TextMeasure.width($0, font: Self.trailingFont)
                + Self.spacing
                + (trailingIsButton ? 22 : 0)
        } ?? 0

        let fixed = Self.leadingPadding + Self.trailingPadding
            + Self.iconSize + Self.spacing
            + trailingWidth + trailingExtra
        let natural = fixed + TextMeasure.width(text, font: Self.textFont)
        let floorWidth = minimumWidth + Self.overhangBeyondNotch

        panelWidth = min(maxWidth, max(floorWidth, natural))
        textWidth = panelWidth - fixed
    }
}

/// Подключиться к встрече — круглой кнопкой с камерой, той же, что
/// в плашке встречи. Одна кнопка на все места: плашка, мини-вид при
/// наведении, плитка встреч. Пока это была капсула со словом
/// «Подключиться» в одних местах и круг в других, одна и та же встреча
/// выглядела по-разному в зависимости от того, где на неё смотрели.
struct MeetingJoinButton: View {
    let url: URL
    var provider: String? = nil
    var diameter: CGFloat = ActivityView.answerDiameter
    let action: (URL) -> Void

    var body: some View {
        Button { action(url) } label: {
            Image(systemName: "video.fill")
                .font(.system(size: NotchStyle.font(diameter > 24 ? 11 : 10), weight: .bold))
                .foregroundStyle(Palette.positive)
                .frame(width: diameter, height: diameter)
                .background(Circle().fill(Palette.positive.opacity(0.18)))
        }
        .buttonStyle(NotchButtonStyle(diameter: diameter))
        .notchHint(provider.map { t("Подключиться") + " · " + $0 } ?? t("Подключиться"))
        .fixedSize()
    }
}

/// Плашка события — компактная панель, выпадающая из-под выреза.
/// Что делает кнопка-капсула справа в плашке.
enum ActivityButton: Equatable {
    case join(URL)
    case installUpdate
}

/// Пара круглых кнопок в плашке: сделать и не делать.
///
/// Одним типом на все события, которые чего-то ждут, — перерыв, предложение
/// модели, напоминание, вышедшее время, звонок, присланный вопрос. Пока это
/// был частный случай перерыва, каждое новое «ответьте» тянуло за собой свою
/// вёрстку, свой расчёт ширины и свой обработчик; расходятся такие тройки
/// на первой же правке.
struct ActivityAnswer: Equatable {
    struct Key: Equatable {
        let symbol: String
        /// Подпись под чёлкой при наведении: круглый значок сам по себе
        /// не говорит, что случится.
        let hint: String
        /// Зелёная ли кнопка. Согласие красят, отказ оставляют белым:
        /// две одинаковые кнопки заставляли бы читать подпись каждый раз.
        var isPositive: Bool = false
        /// Красная — только у отбоя: отказ и сброс звонка это разные вещи,
        /// и «положить трубку» обязано выглядеть опасным.
        var isDangerous: Bool = false
    }

    /// Главное действие — левая кнопка.
    let yes: Key
    /// Второе. Может не быть вовсе: «Открыть» в плашке стоит и одно.
    let no: Key?

    var count: Int { no == nil ? 1 : 2 }
}

struct ActivityView: View {
    let activity: Activity
    let track: NowPlaying?
    let metrics: NotchMetrics
    let onJoin: (URL) -> Void
    /// Поставить скачанное обновление и перезапуститься.
    let onInstallUpdate: () -> Void
    /// Убрать именно эту плашку через действие универсального доступа.
    let onDismiss: (Activity) -> Void
    /// Ответ на плашку, которая его ждёт: `true` — главное действие,
    /// `false` — второе. Один путь на перерыв, предложение модели,
    /// напоминание, таймер, звонок и присланный вопрос: разбирает случай
    /// контроллер, у которого и так все службы под рукой.
    let onAnswer: (Activity.Kind, Bool) -> Void
    /// Нажатие по самой плашке. У неинтерактивных не вызывается.
    let onOpen: () -> Void
    /// Отложить скопированное в заметки, не открывая ничего.
    let onSaveToNotes: (ClipboardEntry) -> Void
    /// Заметки включены. От этого зависит не только кнопка, но и ширина
    /// плашки — поэтому признак приходит и сюда, и в расчёт размера.
    let notesEnabled: Bool
    /// Плашка показана — значок выпрыгивает, кнопки ответа следом
    /// (`NotchMotion.Cascade`).
    var revealed = true

    static func layout(
        for kind: Activity.Kind,
        track: NowPlaying?,
        metrics: NotchMetrics,
        notesEnabled: Bool
    ) -> ActivityLayout {
        if let offer = writingOffer(for: kind) {
            return WritingHelpButtons.layout(for: offer, text: text(for: kind, track: track), metrics: metrics)
        }
        return ActivityLayout(
            text: text(for: kind, track: track),
            trailing: trailing(for: kind),
            minimumWidth: metrics.closed.width,
            trailingIsButton: button(for: kind) != nil,
            trailingExtra: sideButtonCount(kind, notesEnabled: notesEnabled) * sideButtonWidth
                + answerRoom(for: kind) + likeRoom(for: kind, track: track),
            maxWidth: answer(for: kind) == nil
                ? ActivityLayout.maxWidth : ActivityLayout.maxAskWidth
        )
    }

    /// Сколько кнопок стоит справа от значения — за пределами нажимаемой
    /// части плашки.
    ///
    /// Считается здесь, а не выписывается по месту: по этому же числу
    /// отмеряется ширина плашки, и разойдясь с рисунком, оно обрезало бы
    /// последнюю кнопку.
    static func sideButtonCount(_ kind: Activity.Kind, notesEnabled: Bool) -> CGFloat {
        notesEntry(for: kind, notesEnabled: notesEnabled) == nil ? 0 : 1
    }

    /// Запись, которую с этой плашки можно отложить в заметки.
    ///
    /// Только у скопированного текста: изображение в заметку не положить,
    /// а список путей к файлам заметкой не является — файлы откладывают
    /// на полку.
    static func notesEntry(for kind: Activity.Kind, notesEnabled: Bool) -> ClipboardEntry? {
        guard notesEnabled, case let .clipboard(entry) = kind else { return nil }
        return entry.notesText == nil ? nil : entry
    }

    /// Место под одну боковую кнопку вместе с отступом от значения.
    ///
    /// Считается от самой кнопки: выписанное числом, оно разошлось бы с ней
    /// при первой же правке размера — а разойдясь, обрезало бы кнопку.
    static var sideButtonWidth: CGFloat { NotchPanelButton.size + ActivityLayout.spacing }

    /// Что делает кнопка-капсула, если она в плашке есть.
    ///
    /// Одной функцией на оба применения нарочно: по её ответу и отмеряется
    /// место под кнопку (`trailingIsButton`), и рисуется сама кнопка. Пока
    /// это были две отдельные проверки — на ссылку встречи в расчёте ширины
    /// и на неё же в вёрстке, — им полагалось молча совпадать, а это ровно
    /// тот сорт уговора, который однажды нарушают.
    static func button(for kind: Activity.Kind) -> ActivityButton? {
        switch kind {
        case .update:
            return .installUpdate
        case let .siteChanged(_, _, url):
            return .join(url)
        default:
            return nil
        }
    }

    private var layout: ActivityLayout {
        Self.layout(
            for: activity.kind,
            track: track,
            metrics: metrics,
            notesEnabled: notesEnabled
        )
    }

    var body: some View {
        Group {
            if let offer = Self.writingOffer(for: activity.kind) {
                writingHelp(offer)
            } else {
                row
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: Text(t("Закрыть"))) { onDismiss(activity) }
    }

    /// Помощь при письме — в два ряда: сверху выделенный текст бегущей
    /// строкой, под ним кнопки команд. В одну строку тексту оставалось
    /// полторы сотни точек, и он обрывался на полуслове.
    ///
    /// Нажатие по тексту — та же плашка целиком (`onOpen`), кнопки — рядом,
    /// а не внутри: кнопка, вложенная в кнопку, нажатий не получает.
    private func writingHelp(_ offer: WritingHelpOffer) -> some View {
        VStack(alignment: .leading, spacing: WritingHelpButtons.rowGap) {
            Button(action: onOpen) {
                HStack(spacing: ActivityLayout.spacing) {
                    icon
                        .frame(width: ActivityLayout.iconSize, height: ActivityLayout.iconSize)
                        .notchCascade(0, shown: revealed, scale: 0.4, lift: 0, pop: true)
                    MarqueeText(
                        text: Self.text(for: activity.kind, track: track),
                        font: ActivityLayout.textFont,
                        availableWidth: layout.textWidth,
                        startDate: activity.createdAt,
                        startDelay: 1,
                        scrollsWhenSaving: true
                    )
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())

            WritingHelpButtons(offer: offer)
                .frame(maxWidth: .infinity)
                .notchCascade(3, shown: revealed, scale: 0.6, lift: 0, pop: true)
        }
        .padding(.horizontal, ActivityLayout.leadingPadding)
        .padding(.top, metrics.notchHeight + 6)
        .padding(.bottom, 12)
        .foregroundStyle(.white)
    }

    private var row: some View {
        HStack(spacing: ActivityLayout.spacing) {
            // Действия находятся рядом с телом плашки, чтобы нажатие по
            // отдельной кнопке не вызывало открытие самой плашки.
            if activity.isInteractive {
                Button(action: onOpen) { content }
                    .buttonStyle(PressableStyle())
            } else {
                content
            }

            // Скопированное — сразу в заметки, не открывая ни истории,
            // ни панели. Плашка и так висит перед глазами четыре секунды
            // ровно затем, чтобы по ней успели попасть курсором, — а решение
            // «это стоит сохранить» приходит именно в тот миг, когда текст
            // скопирован, а не когда за ним вернутся в историю.
            //
            // Отдельной кнопкой рядом, а не внутри: сама плашка — тоже
            // кнопка, а кнопка, вложенная в кнопку, нажатий не получает.
            if let entry = Self.notesEntry(for: activity.kind, notesEnabled: notesEnabled) {
                sideButton(
                    symbol: "tray.and.arrow.down",
                    hint: t("В заметки"),
                    tint: Palette.assistant
                ) { onSaveToNotes(entry) }
            }

            // Ждущая плашка не уходит сама: ответ — круглыми кнопками,
            // подпись всплывает под чёлкой при наведении.
            if case .trackChanged = activity.kind, TrackLike.supports(track) {
                TrackLikeButton()
                    .notchCascade(3, shown: revealed, scale: 0.6, lift: 0, pop: true)
            }

            if let answer = Self.answer(for: activity.kind) {
                answerButtons(answer)
                    .notchCascade(3, shown: revealed, scale: 0.6, lift: 0, pop: true)
            }

        }
        .padding(.leading, ActivityLayout.leadingPadding)
        // У ждущей плашки справа кнопки ростом со значок слева — и поле
        // такое же, как слева: иначе плашка читалась кривой.
        .padding(.trailing, Self.answer(for: activity.kind) == nil
                 ? ActivityLayout.trailingPadding : ActivityLayout.leadingPadding)
        // Содержимое начинается ровно под аппаратным вырезом.
        .padding(.top, metrics.notchHeight + 6)
        .padding(.bottom, 12)
        .foregroundStyle(.white)
    }

    /// Чего ждёт эта плашка и какими кнопками на это отвечают.
    ///
    /// Одной функцией и для расчёта ширины, и для вёрстки — по той же
    /// причине, что и `button(for:)`: двум проверкам полагалось бы молча
    /// совпадать, а это ровно тот уговор, который однажды нарушают.
    static func answer(for kind: Activity.Kind) -> ActivityAnswer? {
        switch kind {
        case let .systemNotice(notice):
            switch notice {
            case .audio:
                return ActivityAnswer(yes: .init(symbol: "gearshape", hint: t("Настройки звука")), no: nil)
            case .bluetooth:
                return ActivityAnswer(yes: .init(symbol: "gearshape", hint: t("Настройки Bluetooth")), no: nil)
            case .vpn:
                return ActivityAnswer(yes: .init(symbol: "gearshape", hint: t("Настройки сети")), no: nil)
            case let .agent(notice):
                return notice.canOpen ? ActivityAnswer(yes: .init(symbol: "arrow.up.forward.app", hint: t("Открыть приложение")), no: nil) : nil
            case .disk:
                return ActivityAnswer(yes: .init(symbol: "folder", hint: t("Открыть в Finder")),
                                      no: .init(symbol: "eject", hint: t("Извлечь")))
            }
        case .breakReminder:
            return ActivityAnswer(
                yes: .init(symbol: "checkmark", hint: t("Готово"), isPositive: true),
                no: .init(symbol: "xmark", hint: t("Пропустить"))
            )
        case let .agentConfirm(action):
            // Подпись согласия — та же, что на кнопке карточки в панели:
            // «Создать», «Напомнить», «Записать». Человек должен узнавать
            // одно и то же действие, откуда бы он его ни подтверждал.
            return ActivityAnswer(
                yes: .init(symbol: "checkmark", hint: action.confirm, isPositive: true),
                no: .init(symbol: "xmark", hint: t("Отмена"))
            )
        case .reminderDue:
            return ActivityAnswer(
                yes: .init(symbol: "checkmark", hint: t("Готово"), isPositive: true),
                no: .init(symbol: "clock.arrow.circlepath", hint: t("Через 15 минут"))
            )
        case .timer:
            // У вышедшего времени ответа «да/нет» нет, но движение после
            // звонка всегда одно из двух: продлить или завести заново.
            return ActivityAnswer(
                yes: .init(symbol: "plus", hint: t("Ещё 5 минут"), isPositive: true),
                no: .init(symbol: "arrow.clockwise", hint: t("Повторить"))
            )
        case let .incomingCall(invite):
            return ActivityAnswer(
                yes: .init(symbol: "phone.fill", hint: t("Ответить"), isPositive: true),
                no: invite.canDecline
                    ? .init(symbol: "phone.down.fill", hint: t("Отклонить"), isDangerous: true)
                    : nil
            )
        case let .meeting(item, _):
            // Круглой кнопкой, как «Подключиться» в плашке встречи
            // от Trudaybook: одна и та же встреча не должна выглядеть
            // по-разному в зависимости от того, кто о ней напомнил.
            guard item.link != nil else { return nil }
            return ActivityAnswer(
                yes: .init(symbol: "video.fill", hint: t("Подключиться"), isPositive: true),
                no: nil
            )
        case let .external(notice):
            guard let first = notice.actions.first else { return nil }
            return ActivityAnswer(
                yes: .init(symbol: first.symbol, hint: first.title, isPositive: first.isPositive),
                no: notice.actions.dropFirst().first.map {
                    .init(symbol: $0.symbol, hint: $0.title, isPositive: $0.isPositive)
                }
            )
        default:
            return nil
        }
    }

    /// Поперечник кнопок ответа — ровно значок слева: плашка симметрична.
    static var answerDiameter: CGFloat { ActivityLayout.iconSize + 2 }
    static let answerSpacing: CGFloat = 8

    /// Сколько кнопки ответа прибавляют к ширине: промежуток от текста,
    /// сами кнопки с промежутками и разница полей справа и слева.
    /// Кнопки команд у плашки помощи при письме.
    static func writingOffer(for kind: Activity.Kind) -> WritingHelpOffer? {
        guard case let .writingHelp(offer) = kind, !offer.buttons.isEmpty else { return nil }
        return offer
    }

    /// Сердечко у плашки новой песни — лайк, не раскрывая выреза.
    static func likeRoom(for kind: Activity.Kind, track: NowPlaying?) -> CGFloat {
        guard case .trackChanged = kind, TrackLike.supports(track) else { return 0 }
        return ActivityLayout.spacing + answerDiameter
    }

    static func answerRoom(for kind: Activity.Kind) -> CGFloat {
        guard let answer = answer(for: kind) else { return 0 }
        let count = CGFloat(answer.count)
        return ActivityLayout.spacing + count * answerDiameter
            + (count - 1) * answerSpacing
            + (ActivityLayout.leadingPadding - ActivityLayout.trailingPadding)
    }

    /// «Готово» и «Пропустить» — круглыми кнопками с подложкой, как везде
    /// в вырезе: голые значки кнопками не читались.
    private func answerButtons(_ answer: ActivityAnswer) -> some View {
        HStack(spacing: Self.answerSpacing) {
            answerButton(answer.yes) { onAnswer(activity.kind, true) }
            if let no = answer.no {
                answerButton(no) { onAnswer(activity.kind, false) }
            }
        }
        .fixedSize()
    }

    /// Одна круглая кнопка ответа.
    ///
    /// Своя подложка поверх общей: на чёрном теле плашки общая почти
    /// не видна, и голый значок кнопкой не читался.
    private func answerButton(
        _ key: ActivityAnswer.Key,
        action: @escaping () -> Void
    ) -> some View {
        let tint: Color = key.isDangerous
            ? Palette.negative
            : (key.isPositive ? Palette.positive : .white.opacity(NotchStyle.primaryOpacity))
        return Button(action: action) {
            Image(systemName: key.symbol)
                .font(.system(size: NotchStyle.font(key.isPositive ? 11 : 10), weight: .bold))
                .foregroundStyle(tint)
                .frame(width: Self.answerDiameter, height: Self.answerDiameter)
                .background(Circle().fill(
                    key.isPositive || key.isDangerous ? tint.opacity(0.18) : .white.opacity(0.14)
                ))
        }
        .buttonStyle(NotchButtonStyle(diameter: Self.answerDiameter))
        .notchHint(key.hint)
    }

    /// Кнопка сбоку от плашки — за пределами её нажимаемой части.
    ///
    /// Размер тот же, что у кнопок в шапках панелей: это одни и те же кнопки,
    /// и попадать в них должно быть одинаково легко. По этому же размеру
    /// отмеряется место в раскладке — см. `sideButtonWidth`.
    private func sideButton(
        symbol: String,
        hint: String,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: NotchStyle.font(10), weight: .bold))
                .foregroundStyle(tint)
                .frame(width: NotchPanelButton.size, height: NotchPanelButton.size)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .notchHint(hint)
        .fixedSize()
    }

    /// Ключ трека для переворота обложки — только у плашки новой песни.
    private var trackKey: String? {
        guard case .trackChanged = activity.kind else { return nil }
        return track?.title ?? ""
    }

    private var content: some View {
        HStack(spacing: ActivityLayout.spacing) {
            icon
                .frame(width: ActivityLayout.iconSize, height: ActivityLayout.iconSize)
                // Новая песня, пока плашка ещё висит, — обложка переворачивается
                // карточкой (`NotchMotion.Flip`). У прочих плашек ключ один
                // и тот же — переворота нет.
                .notchFlip(trackKey ?? "")
                .notchCascade(0, shown: revealed, scale: 0.4, lift: 0, pop: true)

            MarqueeText(
                text: Self.text(for: activity.kind, track: track),
                font: ActivityLayout.textFont,
                availableWidth: layout.textWidth,
                startDate: activity.createdAt
            )
            // Только у плашки трека: строка таймера меняется каждую секунду
            // и перетекала бы непрерывно. Поправка исполнителя через
            // полсекунду после названия — тоже перетекание, а не скачок.
            .notchSwap(trackKey == nil ? "" : (Self.text(for: activity.kind, track: track) ?? ""))

            if let action = Self.button(for: activity.kind) {
                Button { perform(action) } label: {
                    Text(Self.trailing(for: activity.kind) ?? t("Подключиться"))
                        .font(Font(ActivityLayout.trailingFont))
                        .foregroundStyle(actionLabelColor)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        // Цветом события, а не серым. Это единственное
                        // действие, ради которого плашку и показывают, —
                        // «Подключиться» к встрече, «Обновить» до новой
                        // версии, — а серая капсула проигрывала по весу
                        // даже собственной подписи рядом.
                        //
                        // И со стеклом: плашка вокруг стеклянная, и ровная
                        // заливка на ней читалась наклейкой. Цвет при этом
                        // остаётся заливкой под стеклом — иначе он зависел бы
                        // от обоев, а подпись подобрана по нему раз и навсегда.
                        .accentSurface(in: Capsule(), tint: tint, glass: Surface.inNotch)
                }
                .buttonStyle(PressableStyle())
                .fixedSize()
            } else if let trailing = Self.trailing(for: activity.kind) {
                Text(trailing)
                    .font(Font(ActivityLayout.trailingFont))
                    .monospacedDigit()
                    .foregroundStyle(tint)
                    .fixedSize()
            }
        }
        .contentShape(Rectangle())
    }

    // MARK: - Содержимое по типу события

    @ViewBuilder
    private var icon: some View {
        switch activity.kind {
        case let .command(_, state):
            switch state {
            case .running:
                RoundedRectangle(cornerRadius: NotchStyle.artRadius, style: .continuous)
                    .fill(.white.opacity(0.12))
                    .overlay(ProgressView().controlSize(.small).scaleEffect(0.7))
            case .done:
                iconTile("checkmark.circle.fill")
            case .failed:
                iconTile("exclamationmark.triangle.fill")
            }
        case let .clipboard(entry):
            iconTile(entry.kind.symbol)
        case .shelf:
            iconTile("tray.full")
        case .timer:
            iconTile("timer")
        case let .weather(_, symbol):
            iconTile(symbol)
        case .caffeine:
            iconTile("cup.and.saucer.fill")
        case let .meeting(item, _):
            iconTile(item.symbol)
        case .trackChanged:
            // Обложка приходит от плеера позже названия — проявляется
            // из заглушки, а не подменяет её рывком.
            Group {
                if let artwork = track?.artwork, let image = NSImage(data: artwork) {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .clipShape(RoundedRectangle(cornerRadius: NotchStyle.artRadius, style: .continuous))
                } else {
                    iconTile("music.note")
                }
            }
            .animation(NotchMotion.timed(.easeOut(duration: 0.28)), value: track?.artwork?.count)
        case .powerConnected:
            iconTile("bolt.fill")
        case .powerDisconnected:
            iconTile("bolt.slash.fill")
        case .lowBattery:
            iconTile("battery.25")
        case let .systemNotice(notice):
            iconTile(notice.symbol)
        case .update:
            iconTile("arrow.down.circle.fill")
        case .digestReady:
            iconTile("newspaper.fill")
        case .siteChanged:
            iconTile("binoculars.fill")
        case let .breakReminder(kind):
            iconTile(kind.symbol)
        case .countdownReached:
            iconTile("party.popper.fill")
        case .waterLogged:
            iconTile("drop.fill")
        case let .agentConfirm(action):
            iconTile(action.tool.symbol)
        case let .reminderDue(item):
            iconTile(item.symbol)
        case .incomingCall:
            iconTile("phone.arrow.down.left.fill")
        case let .external(notice):
            iconTile(notice.symbol)
        case .writingHelp:
            iconTile("character.cursor.ibeam")
        }
    }

    /// Формат строки трека: исполнитель, затем название.
    static func text(for kind: Activity.Kind, track: NowPlaying?) -> String {
        switch kind {
        case let .command(text, _):
            return text
        case let .clipboard(entry):
            return entry.oneLine
        case let .shelf(count):
            return tf("На полке файлов: %d", count)
        case let .weather(text, _):
            return text
        case let .caffeine(change):
            switch change {
            case let .on(minutes):
                return minutes > 0
                    ? tf("Экран не гаснет %d мин", minutes)
                    : t("Экран не будет гаснуть")
            case .off:
                return t("Экран снова гаснет как обычно")
            case .expired:
                return t("Время вышло — экран снова гаснет")
            }
        case let .timer(text):
            return text
        case let .meeting(item, minutes):
            return minutes <= 0 ? tf("Сейчас: %@", item.title) : tf("Через %d мин: %@", minutes, item.title)
        case .trackChanged:
            return PreviewPanel.text(track: track)
        case .powerConnected:
            return t("Питание подключено")
        case .powerDisconnected:
            return t("Работа от батареи")
        case .lowBattery:
            return t("Низкий заряд")
        case let .systemNotice(notice):
            return notice.text
        case let .update(version):
            return tf("Вышла новая версия %@", version)
        case let .digestReady(entries):
            return entries > 0 ? tf("Сводка готова: новостей %d", entries) : t("Сводка готова")
        case let .siteChanged(name, text, _):
            return "\(name): \(text)"
        case let .breakReminder(kind):
            return kind.message
        case let .countdownReached(title):
            return title.isEmpty ? t("Событие наступило") : tf("Наступило: %@", title)
        case let .waterLogged(portion):
            return tf("Выпито %@", WaterVolume.label(portion))
        case let .agentConfirm(action):
            // Название и **начало** подробности: у плашки одна строка,
            // а длинная строка в ней бежит — и вопрос, на который отвечают
            // одним нажатием, пришлось бы дочитывать, дожидаясь прокрутки.
            // Поймано снимком: «Встреча «Созвон с командой» · Пн, 21 сент.,
            // 15:00 · 1 ч» уезжала за край с обеих сторон.
            //
            // Режется по «·», потому что подробность им и собрана: первым
            // стоит время, а за ним длительность и место — то, что в вырезе
            // и не спрашивают.
            let head = action.detail.components(separatedBy: " · ").first ?? ""
            return head.isEmpty ? action.title : "\(action.title) · \(head)"
        case let .reminderDue(item):
            return item.title
        case let .incomingCall(invite):
            return invite.text
        case let .external(notice):
            return "\(notice.source): \(notice.title)"
        // Начало выделенного одной строкой — узнать, к чему кнопки.
        case let .writingHelp(offer):
            return offer.text.split(whereSeparator: \.isNewline).joined(separator: " ")
        }
    }

    static func trailing(for kind: Activity.Kind) -> String? {
        switch kind {
        case .command:
            return nil
        case .clipboard:
            return t("В буфере")
        // У полки значения справа нет: нажимается вся плашка целиком,
        // и подсказывать «Открыть» отдельным словом незачем.
        case .shelf:
            return nil
        case .weather:
            return nil
        case .caffeine:
            return nil
        case .timer:
            return nil
        case .meeting:
            // «Подключиться» — круглой кнопкой ответа (`answer(for:)`),
            // подпись всплывает при наведении.
            return nil
        case .trackChanged:
            return nil
        case let .powerConnected(percentage),
             let .powerDisconnected(percentage),
             let .lowBattery(percentage):
            return "\(percentage)%"
        case let .systemNotice(notice):
            if case let .bluetooth(_, percentage) = notice { return "\(percentage)%" }
            return nil
        case .update:
            return t("Обновить")
        case .digestReady:
            return nil
        case .siteChanged:
            return t("Открыть")
        // Итог дня — справа от текста, тем же местом, каким плашка заряда
        // показывает проценты. У напоминания он стоит и до ответа: человек
        // видит, сколько уже выпил, ещё не нажав галочку.
        case .breakReminder(.water), .waterLogged:
            let total = WaterLog.shared.day.total
            return total > 0 ? WaterVolume.label(total) : nil
        case .breakReminder, .countdownReached:
            return nil
        // У ждущих плашек значения справа нет: место там занято кнопками
        // ответа, и слово рядом с ними спорило бы с ними за смысл.
        case .agentConfirm, .reminderDue, .incomingCall, .external, .writingHelp:
            return nil
        }
    }

    /// Цвет значка в плашке.
    ///
    /// Весь до единого — из `Palette`. Раньше половина шла оттуда, а половина
    /// системными `.green`, `.cyan`, `.orange`, и это ломалось дважды.
    ///
    /// По смыслу: `Palette.shelf` — янтарный, а плашка полки брала `.cyan`.
    /// Одно и то же событие было оранжевым в панели и голубым в плашке
    /// под чёлкой, то есть цвет переставал что-либо значить ровно там, где
    /// он единственное, чем событие и опознаётся.
    ///
    /// По оттенку: системные цвета рассчитаны на оба режима и на чёрном теле
    /// заметно тусклее собственных. Рядом в этом же `switch` стояли обе пары,
    /// и разницу было видно, не выходя из файла.
    private var tint: Color {
        switch activity.kind {
        case let .command(_, state):
            switch state {
            case .running: return Palette.panel
            case .done: return Palette.positive
            case .failed: return Palette.warning
            }
        case .clipboard: return Palette.clipboard
        case .shelf: return Palette.shelf
        case .weather: return Palette.weather
        case .caffeine: return Palette.caffeine
        case .timer: return Palette.timer
        case let .meeting(item, _): return item.color
        case .powerConnected: return Palette.positive
        case .lowBattery: return Palette.warning
        case let .systemNotice(notice):
            switch notice {
            case .audio: return Palette.cyan
            case .bluetooth, .vpn: return Palette.warning
            case .disk: return Palette.shelf
            case let .agent(notice): return notice.outcome == .finished ? Palette.positive : Palette.warning
            }
        // Мятный, а не янтарный: янтарь в этом наборе означает «что-то
        // не так», а готовое обновление — хорошая новость.
        case .update: return Palette.positive
        case .digestReady, .siteChanged: return Palette.feeds
        case .countdownReached: return Palette.magenta
        case .waterLogged: return Palette.blue
        case let .breakReminder(kind):
            switch kind {
            case .rest: return Palette.amber
            case .water: return Palette.blue
            case .stretch: return Palette.positive
            }
        case .powerDisconnected, .trackChanged: return Palette.panel
        // Цветом той функции, о которой речь: предложение модели — цветом
        // помощника, напоминание — цветом календаря.
        case .agentConfirm: return Palette.assistant
        case let .reminderDue(item): return item.color
        // Зелёный у звонка — не «всё хорошо», а «снимай трубку»: тем же
        // цветом звонок подписан везде, где его вообще рисуют.
        case .incomingCall: return Palette.positive
        case .external: return Palette.assistant
        case .writingHelp: return Palette.assistant
        }
    }

    /// Подпись на цветной капсуле: тёмная на светлом цвете, светлая на тёмном.
    ///
    /// Считается, а не выбирается по случаю: цвет встречи приходит
    /// из календаря, и там бывает и бледно-жёлтый, и тёмно-синий. Белая
    /// подпись, годная для второго, на первом пропадает вовсе.
    ///
    /// Порог 0.55, а не 0.5: подпись жирная и мелкая, и на середине шкалы
    /// ей лучше уйти в чёрное.
    private var actionLabelColor: Color { Self.labelColor(on: tint) }

    /// То же правило для всякой цветной капсулы — у мини-вида она своя.
    static func labelColor(on tint: Color) -> Color {
        let color = NSColor(tint).usingColorSpace(.sRGB) ?? .white
        let luminance = 0.2126 * color.redComponent
            + 0.7152 * color.greenComponent
            + 0.0722 * color.blueComponent
        return luminance > 0.55 ? .black.opacity(0.85) : .white
    }

    private func perform(_ action: ActivityButton) {
        switch action {
        case let .join(link): onJoin(link)
        case .installUpdate: onInstallUpdate()
        }
    }

    private func iconTile(_ symbol: String) -> some View {
        RoundedRectangle(cornerRadius: NotchStyle.artRadius, style: .continuous)
            .fill(.white.opacity(0.12))
            .overlay(
                Image(systemName: symbol)
                    .font(.system(size: NotchStyle.font(12), weight: .medium))
                    .foregroundStyle(tint)
            )
    }
}
