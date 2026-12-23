import AppKit
import SwiftUI

/// Окно знакомства: рассказ и базовая настройка по шагам.
///
/// Шаги настройки — в `WelcomeSetupPages.swift`, правила их показа —
/// в `WelcomeFlow`.
struct WelcomeView: View {
    @ObservedObject var model: WelcomeModel
    @ObservedObject var calendar: CalendarService
    @ObservedObject var launchAtLogin: LaunchAtLogin
    /// Сочетание меню правится прямо здесь, поэтому настройки наблюдаются,
    /// а не берутся снимком.
    @ObservedObject var settings: Settings
    /// Погода — единственное, чему нужна геопозиция, и здесь же выбирается
    /// город, если отдавать её не хочется.
    @ObservedObject var weather: WeatherService
    /// Набранное и найденное при поиске города: `@State` в этом SDK
    /// недоступен, держать негде.
    @ObservedObject var placeSearch: WeatherPlaceSearch
    /// Описания выпусков и README для страницы «Описание». Живут дольше
    /// окна — вместе с ним живёт только вид, а загруженное переживает
    /// закрытие и не качается заново.
    @ObservedObject var releaseNotes: ReleaseNotesService
    /// Отвечает ли Ollama на шаге «Модель». Живёт снаружи вида: проверка
    /// идёт по сети и возвращается позже, чем вёрстка строится.
    @ObservedObject var ai: WelcomeAI
    /// Сочетания заданы пользователем — после правки их надо
    /// перерегистрировать в системе.
    let onHotKeysChanged: () -> Void
    /// Раскрыть вырез на столько секунд: выбирая вид, человек должен видеть
    /// его на самом вырезе, а не на картинке.
    let onPreviewNotch: (TimeInterval) -> Void
    let onFinish: () -> Void

    static var size: CGSize { WelcomeStyle.windowSize }

    var body: some View {
        ZStack {
            AuroraBackground()
            VStack(spacing: 0) {
                header
                if model.mode == .tour {
                    stepNavigation
                        .padding(.top, WelcomeStyle.scaled(10))
                }
                Spacer(minLength: 12)
                content
                    .frame(maxWidth: .infinity)
                Spacer(minLength: 12)
                footer
            }
            .padding(.horizontal, 44)
            .padding(.top, 26)
            .padding(.bottom, 26)
        }
        // Размер задан окном, вёрстка растягивается под него: так фон
        // закрашивает всё до кромок, чем бы окно ни оказалось на деле.
        .frame(
            minWidth: Self.size.width,
            maxWidth: .infinity,
            minHeight: Self.size.height,
            maxHeight: .infinity
        )
        .preferredColorScheme(.dark)
    }

    // MARK: - Шапка

    var header: some View {
        HStack(alignment: .center) {
            WelcomeEyebrow(text: model.eyebrow)
            Spacer(minLength: 0)
            notesButton
            languagePicker
        }
    }

    /// Переход к описанию выпусков и обратно.
    ///
    /// В шапке рядом с языком, а не в шагах: описание — не часть знакомства,
    /// а справка, за которой приходят отдельно. Знакомство им не начинается
    /// и не заканчивается, поэтому и места в череде шагов у него нет.
    var notesButton: some View {
        Button {
            model.toggleNotes()
            if model.mode == .notes { releaseNotes.present() }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: model.mode == .notes ? "sparkles" : "doc.text")
                    .font(.system(size: WelcomeStyle.micro, weight: .medium))
                    .symbolSwap(model.mode == .notes)
                Text(model.mode == .notes ? t("Знакомство") : t("Описание"))
                    .font(.system(size: WelcomeStyle.caption, weight: .medium, design: .rounded))
            }
            .foregroundStyle(Color.white.opacity(0.7))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                Capsule()
                    .fill(Color.white.opacity(0.07))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.13), lineWidth: 0.5))
            )
            // Подложка нарисована фоном, а фон в проверке попаданий
            // не участвует: без этого кнопка нажималась бы только по буквам.
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .padding(.trailing, 8)
    }

    /// Язык переключается прямо здесь, а не только в настройках: человек,
    /// открывший приложение впервые, ещё не знает, где эти настройки, —
    /// а прочитать знакомство ему нужно уже сейчас.
    var languagePicker: some View {
        Menu {
            ForEach(Language.allCases) { language in
                Button {
                    settings.language = language
                } label: {
                    if settings.language == language {
                        Label(language.title, systemImage: "checkmark")
                    } else {
                        Text(language.title)
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "globe")
                    .font(.system(size: WelcomeStyle.micro, weight: .medium))
                Text(settings.language.title)
                    .font(.system(size: WelcomeStyle.caption, weight: .medium, design: .rounded))
            }
            .foregroundStyle(Color.white.opacity(0.7))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                Capsule()
                    .fill(Color.white.opacity(0.07))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.13), lineWidth: 0.5))
            )
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .padding(.trailing, 14)
    }

    /// Именованные группы шагов. В меню входят только шаги выбранных функций.
    var stepNavigation: some View {
        HStack(spacing: WelcomeStyle.scaled(12)) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: WelcomeStyle.scaled(6)) {
                    ForEach(WelcomeModel.StepGroup.allCases) { group in
                        let steps = group.steps(in: model.steps)
                        let selected = model.step.group == group
                        if !steps.isEmpty {
                            Menu {
                                ForEach(steps) { step in
                                    Button { model.go(to: step) } label: {
                                        if model.step == step {
                                            Label(step.title, systemImage: "checkmark")
                                        } else {
                                            Text(step.title)
                                        }
                                    }
                                }
                            } label: {
                                Text(group.title)
                                    .font(.system(size: WelcomeStyle.title, weight: selected ? .semibold : .medium))
                            }
                            .menuStyle(.borderlessButton)
                            .menuIndicator(.hidden)
                            .fixedSize()
                            .padding(.horizontal, WelcomeStyle.scaled(8))
                            .padding(.vertical, WelcomeStyle.scaled(5))
                            .background(RoundedRectangle(cornerRadius: 8).fill(selected ? WelcomePalette.cyan.opacity(0.18) : Color.white.opacity(0.05)))
                            .accessibilityLabel(group.title)
                            .accessibilityValue(selected ? model.step.title : "")
                            .accessibilityAddTraits(selected ? [.isSelected] : [])
                        }
                    }
                }
            }
            Spacer(minLength: 0)
            Text(tf("Шаг %d из %d", model.steps.prefix(while: { $0.rawValue <= model.step.rawValue }).count, model.steps.count))
                .font(.system(size: WelcomeStyle.caption, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(Color.white.opacity(0.6))
                .fixedSize()
        }
        .padding(.bottom, WelcomeStyle.scaled(8))
        .overlay(alignment: .bottom) { Rectangle().fill(Color.white.opacity(0.1)).frame(height: 1) }
    }

    // MARK: - Содержимое шага

    @ViewBuilder
    var content: some View {
        switch model.mode {
        case .notes:
            WelcomeNotesPage(notes: releaseNotes)
        case .tour:
            tourContent
        }
    }

    @ViewBuilder
    var tourContent: some View {
        switch model.step {
        case .intro: introStep
        case .features: featuresStep
        case .uses: usesStep
        case .look: lookStep
        case .calendar: calendarStep
        case .weather: weatherStep
        case .home: homeStep
        case .controls: controlsStep
        case .ai:
            WelcomeAIPage(
                settings: settings,
                state: ai,
                models: .shared,
                installer: .shared,
                engine: .shared
            )
        case .permissions: permissionsStep
        case .done: doneStep
        }
    }

    // MARK: Шаг 1 — что это

    var introStep: some View {
        VStack(spacing: 22) {
            VStack(spacing: 9) {
                Text("Trunook")
                    .font(.system(size: WelcomeStyle.hero, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                Text(t("Вырез MacBook становится центром управления"))
                    .font(.system(size: WelcomeStyle.deck, weight: .regular, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.62))
            }
            WelcomeNotchDemo()
            featureRow
        }
    }

    /// Два ряда по семь.
    ///
    /// Длина ряда — не вкусовщина, а расчёт: содержимое, которое шире окна,
    /// раздвигает его, и обрезаются **оба** края разом — заголовок слева,
    /// кнопки справа. На восьми плитках по 96 точек это уже ловили.
    /// Семь по 88 с зазорами дают 676 точек при окне 780 — запас есть,
    /// и его держит проверка `рядыПлитокПомещаютсяВОкно`.
    /// Третий ряд не заводить: под ним ещё демонстрация выреза и заголовок.
    ///
    /// Заметки и голос стоят рядом с моделью намеренно: это одна и та же
    /// панель и один и тот же разговор — порознь они читались бы как три
    /// разные функции. Ради этого буфер уехал во второй ряд: соседство
    /// по смыслу важнее порядка, в котором функции появлялись.
    var featureRow: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                feature("music.note", t("Музыка"), WelcomePalette.violet)
                feature("calendar", t("Календарь"), WelcomePalette.cyan)
                feature("text.viewfinder", t("Захват"), WelcomePalette.mint)
                feature("video.fill", t("Встречи"), WelcomePalette.violet)
                feature("sparkles", t("Модель"), WelcomePalette.violet)
                feature("waveform", t("Голос"), WelcomePalette.violet)
                feature("list.bullet.rectangle", t("Заметки"), WelcomePalette.violet)
            }
            HStack(spacing: 10) {
                feature("doc.on.clipboard.fill", t("Буфер"), WelcomePalette.cyan)
                feature("tray.full.fill", t("Полка"), WelcomePalette.violet)
                feature("timer", t("Таймер"), WelcomePalette.mint)
                feature("gauge.with.dots.needle.67percent", t("Нагрузка"), WelcomePalette.cyan)
                feature("text.alignleft", t("Суфлер"), WelcomePalette.violet)
                feature("cloud.sun.fill", t("Погода"), WelcomePalette.cyan)
                feature("bolt.fill", t("Питание"), WelcomePalette.mint)
            }
        }
    }

    /// Сколько плиток в самом длинном ряду — для проверки ширины.
    static let widestFeatureRow = 7

    func feature(_ symbol: String, _ title: String, _ tint: Color) -> some View {
        WelcomeCard {
            VStack(spacing: 7) {
                Image(systemName: symbol)
                    .font(.system(size: WelcomeStyle.glyph, weight: .medium))
                    .foregroundStyle(tint)
                Text(title)
                    .font(.system(size: WelcomeStyle.caption, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.72))
            }
            .frame(width: WelcomeStyle.featureTile.width,
                   height: WelcomeStyle.featureTile.height)
        }
    }

    // MARK: - Возможности

    /// Разделы возможностей: список слева, описание справа.
    ///
    /// Вертикально, а не сеткой плиток, как на первом экране: плитка отвечает
    /// на «что это умеет» одним взглядом и больше ни на что, а под словом
    /// «Полка» не угадать, что файлы кладут перетаскиванием на чёлку. Плиток
    /// к тому же стало больше, чем помещается в ряд.
    ///
    /// Читают этот шаг вразнобой — человек ищет то, чего не понял, — поэтому
    /// список и описание видны разом, а не сменяют друг друга.
    var featuresStep: some View {
        VStack(alignment: .leading, spacing: WelcomeStyle.scaled(12)) {
            Text(t("Возможности"))
                .font(.system(size: WelcomeStyle.chapter, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .accessibilityAddTraits(.isHeader)
            featureGroups
            HStack(alignment: .top, spacing: WelcomeStyle.scaled(12)) {
                featureList
                ScrollView(.vertical) {
                    featureDetail
                        .padding(.bottom, 2)
                }
            }
        }
    }

    var featureGroups: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: WelcomeStyle.scaled(5)) {
                    ForEach(NavigationGroup.allCases) { group in
                        let selected = group == model.feature.group
                        Button {
                            if let feature = WelcomeModel.Feature.features(in: group).first {
                                model.feature = feature
                            }
                        } label: {
                            Text(group.title)
                                .font(.system(size: WelcomeStyle.caption, weight: selected ? .semibold : .medium))
                                .foregroundStyle(selected ? .white : Color.white.opacity(0.65))
                                .padding(.horizontal, WelcomeStyle.scaled(10))
                                .padding(.vertical, WelcomeStyle.scaled(7))
                                .background(RoundedRectangle(cornerRadius: 7).fill(selected ? Color.white.opacity(0.16) : .clear))
                                .contentShape(RoundedRectangle(cornerRadius: 7))
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? [.isSelected] : [])
                        .id(group)
                    }
                }
                .padding(3)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.06)))
            }
            .onAppear { reader.scrollTo(model.feature.group) }
            .onChange(of: model.feature.group) { _, group in reader.scrollTo(group) }
        }
    }

    var featureList: some View {
        ScrollViewReader { reader in
            ScrollView(.vertical) {
                VStack(spacing: 3) {
                    ForEach(WelcomeModel.Feature.features(in: model.feature.group)) { feature in
                        featureRow(feature).id(feature)
                    }
                }
            }
            .onAppear { reader.scrollTo(model.feature) }
            .onChange(of: model.feature) { _, feature in reader.scrollTo(feature) }
        }
        .frame(width: WelcomeStyle.featureSidebar)
    }

    func featureRow(_ feature: WelcomeModel.Feature) -> some View {
        let isCurrent = model.feature == feature
        return Button {
            model.feature = feature
        } label: {
            HStack(spacing: 9) {
                Image(systemName: feature.symbol)
                    .font(.system(size: WelcomeStyle.glyph))
                    .foregroundStyle(isCurrent ? Color.white : Color.white.opacity(0.5))
                    .frame(width: WelcomeStyle.glyph * 1.6)
                Text(feature.title)
                    .font(.system(size: WelcomeStyle.title,
                                  weight: isCurrent ? .semibold : .regular,
                                  design: .rounded))
                    .foregroundStyle(isCurrent ? Color.white : Color.white.opacity(0.65))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            // Плотнее обычного: разделов шестнадцать, и чем больше их видно
            // без прокрутки, тем меньше шанс, что до нужного не доберутся.
            .padding(.vertical, WelcomeStyle.scaled(8))
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isCurrent ? Color.white.opacity(0.09) : .clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        // Диктору важно не только имя, но и то, что выбрано сейчас:
        // подсветку он не видит.
        .accessibilityAddTraits(isCurrent ? [.isSelected] : [])
    }

    var featureDetail: some View {
        WelcomeCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 11) {
                    WelcomeGlyph(
                        symbol: model.feature.symbol,
                        tint: WelcomePalette.violet,
                        size: WelcomeStyle.tile
                    )
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.feature.title)
                            .font(.system(size: WelcomeStyle.title, weight: .semibold,
                                          design: .rounded))
                            .foregroundStyle(.white)
                        Text(model.feature.summary)
                            .font(.system(size: WelcomeStyle.caption, design: .rounded))
                            .foregroundStyle(Color.white.opacity(0.5))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }

                Text(model.feature.detail)
                    .font(.system(size: WelcomeStyle.body, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.75))
                    .fixedSize(horizontal: false, vertical: true)
                    .lineSpacing(3)

                // Случай из жизни — отдельным блоком, а не абзацем следом.
                // Слитый с описанием, он читается как продолжение объяснения
                // и теряется в нём, хотя отвечает на вопрос, который человек
                // задаёт первым: «а мне это когда пригодится».
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: "quote.opening")
                        .font(.system(size: WelcomeStyle.caption))
                        .foregroundStyle(Color.white.opacity(0.35))
                    Text(model.feature.example)
                        .font(.system(size: WelcomeStyle.body, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.6))
                        .fixedSize(horizontal: false, vertical: true)
                        .lineSpacing(3)
                }
                .padding(.top, 2)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Главное сочетание: захватить выделенное и спросить о нём модель.
    ///
    /// Показывается настоящее и правится на месте: набирать его заново
    /// в настройках после того, как оно уже названо здесь, — лишний шаг,
    /// а вписанное в текст оно к тому же врёт, стоит его сменить.
    var assistantHotKeyRow: some View {
        WelcomeCard {
            HStack(spacing: 13) {
                WelcomeGlyph(symbol: "text.viewfinder", size: WelcomeStyle.tile)
                VStack(alignment: .leading, spacing: 2) {
                    Text(t("Спросить о выделенном"))
                        .font(.system(size: WelcomeStyle.title, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                    Text(slotsHint)
                        .font(.system(size: WelcomeStyle.detail, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.55))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                HotKeyRecorder(
                    spec: Binding(
                        get: { settings.assistantHotKey },
                        set: { spec in
                            settings.assistantHotKey = spec
                            onHotKeysChanged()
                        }
                    ),
                    placeholder: t("Не назначено")
                )
                .frame(width: WelcomeStyle.shortcutField.width,
                       height: WelcomeStyle.shortcutField.height)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
    }

    /// История буфера вызывается своим сочетанием — его тоже показываем
    /// настоящим и правим на месте.
    var clipboardHotKeyRow: some View {
        WelcomeCard {
            HStack(spacing: 13) {
                WelcomeGlyph(symbol: "doc.on.clipboard", size: WelcomeStyle.tile)
                VStack(alignment: .leading, spacing: 2) {
                    Text(t("История буфера обмена"))
                        .font(.system(size: WelcomeStyle.title, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                    Text(clipboardSlotsHint)
                        .font(.system(size: WelcomeStyle.detail, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.55))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                HotKeyRecorder(
                    spec: Binding(
                        get: { settings.clipboardHotKey },
                        set: { spec in
                            settings.clipboardHotKey = spec
                            onHotKeysChanged()
                        }
                    ),
                    placeholder: t("Не назначено")
                )
                .frame(width: WelcomeStyle.shortcutField.width,
                       height: WelcomeStyle.shortcutField.height)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
    }

    /// Полка: своё сочетание и объяснение, что файлы кладут перетаскиванием.
    var shelfHotKeyRow: some View {
        WelcomeCard {
            HStack(spacing: 13) {
                WelcomeGlyph(symbol: "tray.full", size: WelcomeStyle.tile)
                VStack(alignment: .leading, spacing: 2) {
                    Text(t("Полка для файлов"))
                        .font(.system(size: WelcomeStyle.title, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                    Text(shelfHint)
                        .font(.system(size: WelcomeStyle.detail, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.55))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                HotKeyRecorder(
                    spec: Binding(
                        get: { settings.shelfHotKey },
                        set: { spec in
                            settings.shelfHotKey = spec
                            onHotKeysChanged()
                        }
                    ),
                    placeholder: t("Не назначено")
                )
                .frame(width: WelcomeStyle.shortcutField.width,
                       height: WelcomeStyle.shortcutField.height)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
    }

    /// Таймер: своё сочетание и подсказка про полоску в чёлке — иначе о ней
    /// узнают случайно.
    /// Переключатель окон: сочетание у него не записывается, а выбирается —
    /// ⌘Tab вместо системного, ⌥Tab рядом с ним или выключен.
    var switcherRow: some View {
        WelcomeCard {
            HStack(spacing: 13) {
                WelcomeGlyph(symbol: "macwindow.on.rectangle", size: WelcomeStyle.tile)
                VStack(alignment: .leading, spacing: 2) {
                    Text(t("Переключатель окон"))
                        .font(.system(size: WelcomeStyle.title, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                    Text(t("Окна и вкладки браузера в вырезе — держите и листайте Tab"))
                        .font(.system(size: WelcomeStyle.detail, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.55))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Picker(t("Переключатель окон"), selection: Binding(
                    get: { settings.windowSwitcherEnabled ? settings.windowSwitcherTrigger.rawValue : "off" },
                    set: { value in
                        if let trigger = SwitcherTrigger(rawValue: value) {
                            settings.windowSwitcherTrigger = trigger
                            settings.windowSwitcherEnabled = true
                        } else {
                            settings.windowSwitcherEnabled = false
                        }
                    }
                )) {
                    ForEach(SwitcherTrigger.allCases) { trigger in
                        Text(trigger.title).tag(trigger.rawValue)
                    }
                    Text(t("Выключен")).tag("off")
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: WelcomeStyle.shortcutField.width)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
    }

    var timerHotKeyRow: some View {
        WelcomeCard {
            HStack(spacing: 13) {
                WelcomeGlyph(symbol: "timer", size: WelcomeStyle.tile)
                VStack(alignment: .leading, spacing: 2) {
                    Text(t("Таймер и секундомер"))
                        .font(.system(size: WelcomeStyle.title, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                    Text(t("Пока идёт, чёлка раздвигается счётом — нажмите по нему"))
                        .font(.system(size: WelcomeStyle.detail, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.55))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                HotKeyRecorder(
                    spec: Binding(
                        get: { settings.timerHotKey },
                        set: { spec in
                            settings.timerHotKey = spec
                            onHotKeysChanged()
                        }
                    ),
                    placeholder: t("Не назначено")
                )
                .frame(width: WelcomeStyle.shortcutField.width,
                       height: WelcomeStyle.shortcutField.height)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
    }

    /// Календарь: строки не было вовсе, как когда-то у голоса.
    ///
    /// Функция появилась позже остальных, а список с тех пор не пересматривали
    /// — и человек, прошедший знакомство целиком, о ⌃⌥D не узнавал ниоткуда.
    /// Стоит рядом с таймером: оба про время.
    var calendarHotKeyRow: some View {
        WelcomeCard {
            HStack(spacing: 13) {
                WelcomeGlyph(symbol: "calendar", size: WelcomeStyle.tile)
                VStack(alignment: .leading, spacing: 2) {
                    Text(t("Мини-календарь"))
                        .font(.system(size: WelcomeStyle.title, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                    Text(t("Месяц и дела дня. Нажатие по событию открывает его правку"))
                        .font(.system(size: WelcomeStyle.detail, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.55))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                HotKeyRecorder(
                    spec: Binding(
                        get: { settings.calendarHotKey },
                        set: { spec in
                            settings.calendarHotKey = spec
                            onHotKeysChanged()
                        }
                    ),
                    placeholder: t("Не назначено")
                )
                .frame(width: WelcomeStyle.shortcutField.width,
                       height: WelcomeStyle.shortcutField.height)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
    }

    /// Заметки. Клавиша тут не удобство: записать мысль, не трогая мышь, —
    /// то, ради чего заметку и открывают.
    ///
    /// Название и пояснение говорят про **ИИ**, а не про «заметки» вообще:
    /// заметки есть у всех, а имя записи, которое придумывает модель,
    /// и поиск по всему архиву её же силами — то, чего от заметок в вырезе
    /// никто не ждёт, и не сказать об этом значит не сказать ничего.
    var notesHotKeyRow: some View {
        WelcomeCard {
            HStack(spacing: 13) {
                WelcomeGlyph(
                    symbol: "square.and.pencil",
                    tint: WelcomePalette.violet,
                    size: WelcomeStyle.tile
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text(t("Новая заметка с ИИ"))
                        .font(.system(size: WelcomeStyle.title, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                    Text(t("Клавиша открывает пустую заметку. Название ей придумает модель, а потом у неё же можно спросить по всем заметкам разом — ответит по вашим записям, а не по общим знаниям"))
                        .font(.system(size: WelcomeStyle.detail, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.55))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                HotKeyRecorder(
                    spec: Binding(
                        get: { settings.notesHotKey },
                        set: { spec in
                            settings.notesHotKey = spec
                            onHotKeysChanged()
                        }
                    ),
                    placeholder: t("Не назначено")
                )
                .frame(width: WelcomeStyle.shortcutField.width,
                       height: WelcomeStyle.shortcutField.height)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
    }

    /// Голосовой заход — единственная строка списка, где вызов не сочетание,
    /// а **модификатор, нажатый дважды**. Клавише здесь взяться неоткуда:
    /// вопрос задают вслух, не отрывая рук от того, чем заняты, и лишняя
    /// буква в сочетании этому мешает.
    ///
    /// Строка была потеряна: голос появился позже остальных функций, а список
    /// сочетаний с тех пор не пересматривали — и единственный способ узнать
    /// про вызов оставался в настройках, куда за этим не идут.
    var voiceTriggerRow: some View {
        WelcomeCard {
            HStack(spacing: 13) {
                WelcomeGlyph(
                    symbol: "waveform",
                    tint: WelcomePalette.violet,
                    size: WelcomeStyle.tile
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text(t("Спросить голосом"))
                        .font(.system(size: WelcomeStyle.title, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                    Text(t("Модификатор, нажатый дважды подряд. Вопрос вслух, ответ вслух — панель не раскрывается, светится сам вырез. Второй модификатор спрашивает по вашим заметкам"))
                        .font(.system(size: WelcomeStyle.detail, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.55))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 5) {
                    voiceCallRow(
                        hint: t("Спросить"),
                        trigger: Binding(
                            get: { settings.voiceTrigger },
                            set: { settings.voiceTrigger = $0; onHotKeysChanged() }
                        ),
                        key: Binding(
                            get: { settings.voiceHotKey },
                            set: { settings.voiceHotKey = $0; onHotKeysChanged() }
                        )
                    )
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        }
    }

    /// Один вызов голоса: жест **или** сочетание клавиш.
    ///
    /// Выбор, а не оба сразу: «Своё сочетание» — такой же пункт списка,
    /// как ⌃⌃ и ⌘⌘, и поле ввода появляется только под него. Два всегда
    /// видимых поля рядом обещали бы два разных вызова, работающих заодно.
    ///
    /// Подпись у каждой строки своя: два одинаковых набора полей рядом
    /// иначе не различить.
    func voiceCallRow(
        hint: String,
        trigger: Binding<VoiceTrigger>,
        key: Binding<HotKeySpec?>
    ) -> some View {
        HStack(spacing: 6) {
            Text(hint)
                .font(.system(size: WelcomeStyle.detail, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.45))
            Picker("", selection: trigger) {
                ForEach(VoiceTrigger.allCases) { value in
                    Text(value.title).tag(value)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(width: WelcomeStyle.voiceTriggerField)
            // Поле появляется только под свой выбор: постоянно висящее,
            // оно обещало бы второй вызов, работающий заодно с жестом.
            if trigger.wrappedValue == .hotKey {
                HotKeyRecorder(spec: key, placeholder: t("Не назначено"))
                    .frame(width: WelcomeStyle.shortcutField.width,
                           height: WelcomeStyle.shortcutField.height)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(hint)
    }

    /// Запись разговора: единственная строка списка, где клавиша не
    /// открывает панель, а начинает работу. Поэтому и сказано не «что
    /// откроется», а что произойдёт после — иначе человек нажмёт и станет
    /// ждать окна, которого нет.
    ///
    /// Показывается только там, где работает: расшифровка на устройстве
    /// появилась в macOS 26, и обещать её на старой системе нельзя.
    @ViewBuilder
    var recordHotKeyRow: some View {
        if RecorderService.isSupported {
            WelcomeCard {
                HStack(spacing: 13) {
                    WelcomeGlyph(
                        symbol: "waveform.circle.fill",
                        tint: WelcomePalette.mint,
                        size: WelcomeStyle.tile
                    )
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t("Аудиозаметка"))
                            .font(.system(size: WelcomeStyle.title, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white)
                        Text(t("Клавиша начинает и заканчивает запись с микрофона. Сказанное станет заметкой с пересказом и списком задач."))
                            .font(.system(size: WelcomeStyle.detail, design: .rounded))
                            .foregroundStyle(Color.white.opacity(0.55))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    HotKeyRecorder(
                        spec: Binding(
                            get: { settings.recordHotKey },
                            set: { spec in
                                settings.recordHotKey = spec
                                onHotKeysChanged()
                            }
                        ),
                        placeholder: t("Не назначено")
                    )
                    .frame(width: WelcomeStyle.shortcutField.width,
                           height: WelcomeStyle.shortcutField.height)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
        }
    }

    /// Нагрузка: сочетание и куда ведёт нажатие по показателю.
    /// Телесуфлер — единственное, чего в списке возможностей не угадать
    /// по названию: «текст под чёлкой» звучит странно, пока не сказано, что
    /// под чёлкой стоит камера.
    var teleprompterHotKeyRow: some View {
        WelcomeCard {
            HStack(spacing: 13) {
                WelcomeGlyph(symbol: "text.alignleft", tint: WelcomePalette.violet, size: WelcomeStyle.tile)
                VStack(alignment: .leading, spacing: 2) {
                    Text(t("Телесуфлер"))
                        .font(.system(size: WelcomeStyle.title, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                    Text(t("Текст под чёлкой — там, где камера. С оформлением и автопрокруткой: читая с середины экрана, смотришь мимо объектива"))
                        .font(.system(size: WelcomeStyle.detail, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.55))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                HotKeyRecorder(
                    spec: Binding(
                        get: { settings.teleprompterHotKey },
                        set: { spec in
                            settings.teleprompterHotKey = spec
                            onHotKeysChanged()
                        }
                    ),
                    placeholder: t("Не назначено")
                )
                .frame(width: WelcomeStyle.shortcutField.width,
                       height: WelcomeStyle.shortcutField.height)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
    }

    var monitorHotKeyRow: some View {
        WelcomeCard {
            HStack(spacing: 13) {
                WelcomeGlyph(symbol: "gauge.with.dots.needle.67percent", size: WelcomeStyle.tile)
                VStack(alignment: .leading, spacing: 2) {
                    Text(t("Нагрузка на систему"))
                        .font(.system(size: WelcomeStyle.title, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                    Text(t("Процессор, память и диск. Нажмите — откроется Мониторинг системы"))
                        .font(.system(size: WelcomeStyle.detail, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.55))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                HotKeyRecorder(
                    spec: Binding(
                        get: { settings.monitorHotKey },
                        set: { spec in
                            settings.monitorHotKey = spec
                            onHotKeysChanged()
                        }
                    ),
                    placeholder: t("Не назначено")
                )
                .frame(width: WelcomeStyle.shortcutField.width,
                       height: WelcomeStyle.shortcutField.height)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
    }

    var shelfHint: String {
        settings.shelfEnabled
            ? t("Ведите файлы на чёлку. Обратно — перетаскиванием, насовсем")
            : t("Приём файлов выключен в настройках")
    }

    var clipboardSlotsHint: String {
        let slots = settings.clipboardSlotModifiers
        guard slots != .off else {
            return t("Копирования запоминаются; клавиши номеров выключены в настройках")
        }
        return tf("Последние девять записей — %@", slots.title)
    }

    /// Сочетания команд перечисляются те, что назначены на самом деле.
    var slotsHint: String {
        let assigned = settings.quickCommands.compactMap { $0.hotKey?.display }
        guard !assigned.isEmpty else {
            return t("Выделенное попадёт в панель разговора, команды — списком под полем")
        }
        return t("Команды напрямую: ") + assigned.joined(separator: ", ")
    }

    func gesture(_ symbol: String, _ title: String, _ detail: String) -> some View {
        WelcomeCard {
            HStack(spacing: 13) {
                WelcomeGlyph(symbol: symbol, size: WelcomeStyle.tile)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: WelcomeStyle.title, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                    Text(detail)
                        .font(.system(size: WelcomeStyle.detail, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.55))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
    }

    // MARK: Шаг 3 — доступы

    /// Строк здесь больше, чем помещается: у погоды разворачивается поиск
    /// города, и без прокрутки нижние карточки ушли бы под обрез — окно
    /// обрезает содержимое молча, с обеих сторон сразу.
    var permissionsStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            stepTitle(t("Что разрешить"),
                      subtitle: t("Без доступа приложение работает, но соответствующая часть молчит."))
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 8) {
                    // Только то, что нужно выбранному: доступ к микрофону
                    // тому, кто не пользуется голосом, — лишний вопрос.
                    ForEach(WelcomeModel.Permission.onboarding.filter(model.isRequired)) { permission in
                        permissionRow(permission)
                    }
                    launchRow
                    updatesRow
                    Text(t("Доступ выдаётся один раз и переживает обновления приложения. Отказ система запоминает — вернуть его можно только в Системных настройках."))
                        .font(.system(size: WelcomeStyle.caption, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.4))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    /// Погода — единственная часть, которой нужна геопозиция.
    ///
    /// Здесь же и выход для тех, кто её не отдаёт: названный город работает
    /// не хуже, а системного диалога о положении тогда не будет вовсе.
    /// Сказать об этом надо именно на шаге доступов — иначе человек откажет
    /// системе и решит, что погода просто сломана.
    var weatherRow: some View {
        let byPlace = settings.weatherSource == .place

        return WelcomeCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 13) {
                    WelcomeGlyph(symbol: "cloud.sun.fill", tint: WelcomePalette.cyan, size: WelcomeStyle.tile)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t("Погода"))
                            .font(.system(size: WelcomeStyle.title, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white)
                        Text(byPlace
                             ? t("По названному городу — доступ к геопозиции не нужен вовсе")
                             : t("По геопозиции. Не хотите её отдавать — назовите город"))
                            .font(.system(size: WelcomeStyle.detail, design: .rounded))
                            .foregroundStyle(Color.white.opacity(0.55))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Button(byPlace ? t("По геопозиции") : t("Указать город")) {
                        settings.weatherSource = byPlace ? .location : .place
                        placeSearch.reset()
                        weather.placeChanged()
                    }
                    .buttonStyle(WelcomeGhostButton())
                }
                if byPlace { placeField }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
        }
        .animation(.easeOut(duration: 0.25), value: byPlace)
    }

    @ViewBuilder
    var placeField: some View {
        if let place = settings.weatherPlace {
            HStack(spacing: 8) {
                Image(systemName: "mappin.circle.fill")
                    .foregroundStyle(WelcomePalette.mint)
                Text(place.title)
                    .font(.system(size: WelcomeStyle.body, weight: .medium, design: .rounded))
                    .foregroundStyle(.white)
                Spacer(minLength: 8)
                Button(t("Сменить")) {
                    settings.weatherPlace = nil
                    placeSearch.reset()
                }
                .buttonStyle(WelcomeGhostButton())
            }
        } else {
            HStack(spacing: 8) {
                TextField(t("Название города"), text: $placeSearch.query)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: WelcomeStyle.body, design: .rounded))
                    // По нажатию Enter, а не по каждой букве: иначе запрос
                    // уходил бы на каждое нажатие клавиши.
                    .onSubmit { placeSearch.search() }
                Button(t("Найти")) { placeSearch.search() }
                    .buttonStyle(WelcomeGhostButton())
                    .disabled(placeSearch.query.trimmingCharacters(in: .whitespaces).count < 2)
            }

            if let message = placeSearch.message {
                Text(message)
                    .font(.system(size: WelcomeStyle.caption, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.5))
            }

            // Четыре строки, а не весь список: карточка на шаге доступов
            // не должна вырастать во весь экран, а тёзки идут первыми.
            ForEach(placeSearch.results.prefix(4)) { found in
                Button {
                    settings.weatherPlace = found
                    placeSearch.reset()
                    weather.placeChanged()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "mappin")
                            .font(.system(size: WelcomeStyle.caption))
                            .foregroundStyle(Color.white.opacity(0.45))
                        Text(found.title)
                            .font(.system(size: WelcomeStyle.detail, design: .rounded))
                            .foregroundStyle(Color.white.opacity(0.8))
                        Spacer(minLength: 8)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    func permissionRow(_ permission: WelcomeModel.Permission) -> some View {
        let state = model.state(of: permission)
        let needed = model.isRequired(permission) && state != .granted

        return WelcomeCard(highlighted: needed) {
            HStack(spacing: 13) {
                WelcomeGlyph(
                    symbol: permission.icon,
                    tint: state == .granted ? WelcomePalette.mint : WelcomePalette.cyan,
                    size: WelcomeStyle.tile
                )
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(permission.title)
                            .font(.system(size: WelcomeStyle.title, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white)
                        stateBadge(state)
                    }
                    Text(permission.explanation)
                        .font(.system(size: WelcomeStyle.detail, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.55))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                // У выданного доступа кнопки нет вовсе: нажимать нечего,
                // а надпись «Выдан» второй раз повторяла бы значок состояния.
                if state == .granted {
                    Image(systemName: "checkmark")
                        .font(.system(size: WelcomeStyle.title, weight: .semibold))
                        .foregroundStyle(WelcomePalette.mint)
                        .padding(.trailing, 8)
                } else {
                    Button(model.actionTitle(for: permission)) {
                        model.act(on: permission)
                    }
                    .buttonStyle(WelcomeGhostButton())
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
        }
        .animation(.easeOut(duration: 0.3), value: state)
    }

    func stateBadge(_ state: WelcomeModel.PermissionState) -> some View {
        let tint: Color
        switch state {
        case .granted: tint = WelcomePalette.mint
        case .notAsked: tint = Color.white.opacity(0.45)
        case .denied: tint = WelcomePalette.amber
        }
        return HStack(spacing: 4) {
            Circle().fill(tint).frame(width: 5, height: 5)
            Text(state.label)
                .font(.system(size: WelcomeStyle.micro, weight: .medium, design: .monospaced))
                .foregroundStyle(tint)
        }
    }

    var launchRow: some View {
        WelcomeCard {
            HStack(spacing: 13) {
                WelcomeGlyph(symbol: "power", tint: WelcomePalette.violet, size: WelcomeStyle.tile)
                VStack(alignment: .leading, spacing: 2) {
                    Text(t("Запускать при входе в систему"))
                        .font(.system(size: WelcomeStyle.title, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                    Text(t("Вырез должен быть на месте с первой секунды — иначе о нём забываешь"))
                        .font(.system(size: WelcomeStyle.detail, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.55))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                // Подпись скрыта визуально — слева уже стоит своя строка, —
                // но в дереве доступности остаётся: без неё выключатель
                // объявлялся безымянным.
                Toggle(t("Запускать при входе в систему"), isOn: Binding(
                    get: { launchAtLogin.isEnabled },
                    set: { launchAtLogin.isEnabled = $0 }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(WelcomePalette.cyan)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
    }

    /// Обновления — не разрешение, а единственное, кроме погоды, обращение
    /// приложения в интернет. Сказать об этом надо там же, где спрашивают
    /// про доступы: узнать о такой проверке из настроек, наткнувшись на неё
    /// случайно, — худший способ о ней узнать.
    var updatesRow: some View {
        WelcomeCard {
            HStack(spacing: 13) {
                WelcomeGlyph(symbol: "arrow.down.circle.fill", tint: WelcomePalette.mint, size: WelcomeStyle.tile)
                VStack(alignment: .leading, spacing: 2) {
                    Text(t("Обновляться самому"))
                        .font(.system(size: WelcomeStyle.title, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                    Text(t("Раз в сутки спрашивает GitHub о новой версии и скачивает её фоном. Ставится по нажатию"))
                        .font(.system(size: WelcomeStyle.detail, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.55))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                // Подпись скрыта визуально, но в дереве доступности остаётся:
                // без неё выключатель объявлялся бы безымянным.
                Toggle(t("Обновляться самому"), isOn: settings.binding(\.autoUpdateEnabled))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(WelcomePalette.cyan)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
    }

    /// Ollama — не разрешение, а отдельная программа, и без неё запросы
    /// к модели просто не заработают. Сказать об этом надо там же, где
    /// человек настраивает всё остальное: иначе он найдёт пустую команду
    /// и решит, что она сломана.

    // MARK: Шаг 4 — готово

    var doneStep: some View {
        VStack(spacing: 20) {
            ZStack {
                Circle()
                    .fill(WelcomePalette.mint.opacity(0.14))
                    .frame(width: WelcomeStyle.markWell, height: WelcomeStyle.markWell)
                    .overlay(Circle().strokeBorder(WelcomePalette.mint.opacity(0.35), lineWidth: 1))
                Image(systemName: "checkmark")
                    .font(.system(size: WelcomeStyle.mark, weight: .semibold))
                    .foregroundStyle(WelcomePalette.mint)
            }

            VStack(spacing: 8) {
                Text(t("Всё готово"))
                    .font(.system(size: WelcomeStyle.finale, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                Text(model.pendingCount == 0
                     ? t("Доступы выданы. Наведите курсор на вырез — и он раскроется.")
                     : tf("Осталось невыданных доступов: %d. ", model.pendingCount)
                       + t("Их можно выдать позже — в настройках или на прошлом шаге."))
                    .font(.system(size: WelcomeStyle.title, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.6))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 460)
            }

            HStack(spacing: 10) {
                hintCard("menubar.arrow.up.rectangle", t("Значок в строке меню"),
                         t("Настройки, обновление трека и выход"))
                hintCard("sparkles", t("Это окно"),
                         t("Открывается снова из меню — «Знакомство»"))
            }
        }
    }

    func hintCard(_ symbol: String, _ title: String, _ detail: String) -> some View {
        WelcomeCard {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: WelcomeStyle.glyph, weight: .medium))
                    .foregroundStyle(WelcomePalette.cyan)
                Text(title)
                    .font(.system(size: WelcomeStyle.body, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                Text(detail)
                    .font(.system(size: WelcomeStyle.caption, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.5))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .frame(width: WelcomeStyle.hintCardWidth, alignment: .leading)
        }
    }

    // MARK: - Общее

    func stepTitle(_ title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: WelcomeStyle.chapter, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
            Text(subtitle)
                .font(.system(size: WelcomeStyle.title, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.55))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    var footer: some View {
        if model.mode == .notes {
            // В описании шагов нет, идти некуда — остаётся только уйти.
            HStack(spacing: 12) {
                Spacer(minLength: 0)
                Button(t("Готово")) { onFinish() }
                    .buttonStyle(WelcomePrimaryButton())
            }
        } else {
            tourFooter
        }
    }

    var tourFooter: some View {
        HStack(spacing: 12) {
            // На шаге настройки пропускают его, а не всё знакомство.
            if model.step.isSetup {
                Button(t("Пропустить шаг")) { model.next() }
                    .buttonStyle(WelcomeGhostButton(isQuiet: true))
            } else if !model.isLastStep {
                Button(t("Пропустить знакомство")) { onFinish() }
                    .buttonStyle(WelcomeGhostButton(isQuiet: true))
            }
            Spacer(minLength: 0)
            if model.canGoBack {
                Button(t("Назад")) { model.back() }
                    .buttonStyle(WelcomeGhostButton())
            }
            Button(model.isLastStep ? t("Начать") : t("Дальше")) {
                if model.isLastStep { onFinish() } else { model.next() }
            }
            .buttonStyle(WelcomePrimaryButton())
        }
    }
}
