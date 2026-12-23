import AVFoundation
import SwiftUI

/// Выбранная вкладка настроек.
///
/// Отдельный объект, а не `@State`: в этом тулчейне `@State` недоступен —
/// он реализован макросом, а плагин SwiftUI-макросов поставляется с Xcode.
final class SettingsSelection: ObservableObject {
    @Published var tab: Tab = .general
    @Published var search = ""
    @Published var expandedGroups: Set<NavigationGroup> = [.app]

    /// Над какой командой сейчас держат перетаскиваемую. `nil` — ни над какой.
    ///
    /// Живёт здесь, а не в самой карточке: `@State` в этом тулчейне
    /// недоступен, а подсветка цели обязана пережить перерисовку. Одна на всё
    /// окно — целей одновременно всё равно не бывает двух.
    @Published var commandDropTarget: Int?

    /// Над какой плиткой главного экрана держат перетаскиваемую — и какая
    /// выделена. Здесь по той же причине, что и подсветка цели у команд.
    @Published var homeDropTarget: Int?
    @Published var homeSelected: Int?

    /// Раскрыт ли раздел «Дополнительно» с адресами и ключами.
    ///
    /// В объекте, а не в настройке напрямую: `@State` в этом тулчейне
    /// недоступен, а раскрытие обязано пережить перерисовку. Настройка
    /// хранит его между запусками — здесь живёт то, что видно сейчас.
    @Published var showsAdvancedProviders = Settings.shared.showsAdvancedProviders

    /// У какой команды открыт выбор значка. `nil` — ни у какой.
    ///
    /// Здесь по той же причине, что и подсветка цели: `@State` в этом
    /// тулчейне недоступен, а `popover` нужен `Binding<Bool>`, переживающий
    /// перерисовку.
    @Published var symbolPickerFor: Int?

    /// Набранное в полях добавления темы и сайта — по той же причине.
    @Published var newDigestTopic = ""
    /// Отмеченные галочкой темы из подсказки модели.
    @Published var chosenTopicSuggestions: Set<String> = []
    @Published var newSiteURL = ""
    @Published var newSiteTarget = ""
}

struct SettingsView: View {
    @ObservedObject var settings: Settings
    @ObservedObject var launchAtLogin: LaunchAtLogin
    @ObservedObject var calendar: CalendarService
    @ObservedObject var selection: SettingsSelection
    @ObservedObject var models: ModelList
    @ObservedObject var shortcuts: ShortcutsService
    @ObservedObject var browsers: BrowserList
    @ObservedObject var players: MusicPlayerList
    @ObservedObject var clipboard: ClipboardService
    @ObservedObject var weather: WeatherService
    /// Заметки: их число показывается в разделе, а очистка идёт через службу.
    @ObservedObject var notes: NotesService
    @ObservedObject var obsidian: ObsidianService
    let linker: NoteLinker
    @ObservedObject var installer = ModelInstaller.shared
    @ObservedObject var engine = OllamaEngine.shared
    /// Языковые наборы расшифровки: что установлено и как поставить.
    @ObservedObject var transcripts = TranscriptAssets()
    /// Обновления: строка состояния и подпись кнопки живут от её состояния.
    @ObservedObject var updates: UpdateService
    /// Сводки и слежка: состояние последней сборки и найденные значения.
    @ObservedObject var digest: DigestService
    @ObservedObject var siteWatch: SiteWatchService
    /// Доступы — общим узлом со знакомством.
    @ObservedObject var permissions: PermissionCenter
    /// Поиск города. Живёт снаружи, а не в теле вида: `@State` в этом SDK
    /// недоступен, а полю ввода и списку найденного где-то держаться надо.
    @ObservedObject var placeSearch: WeatherPlaceSearch
    /// «Уменьшить прозрачность»: из неё считаются плотности `SettingsStyle`.
    /// Наблюдается здесь, в корне окна, — оттуда перерисовка расходится
    /// по всем разделам.
    @ObservedObject var motion = MotionPreference.shared
    @ObservedObject var power = PowerPreference.shared
    /// Сочетания заданы пользователем, поэтому после правки их надо
    /// перерегистрировать в системе.
    let onHotKeysChanged: () -> Void
    /// Размеры панелей поменялись — окну выреза нужно пересчитать себя.
    ///
    /// Своим вызовом, а не наблюдением за настройками: окно строится один раз,
    /// и высота с шириной берутся из расчёта в тот момент. Без оповещения
    /// панель, выросшая вместе с текстом, обрезалась бы окном прежнего
    /// размера — молча, как и всё, что окно обрезает.
    let onLayoutChanged: () -> Void
    /// Окно знакомства открывается заново из настроек: оно показывается само
    /// только при первом запуске, а вернуться к нему хотят и позже —
    /// перечитать про жесты или переспросить доступы.
    let onOpenWelcome: () -> Void
    /// Открыть описание выпуска — ту же страницу окна знакомства, что
    /// показывается сама после обновления.
    let onOpenReleaseNotes: () -> Void
    /// Прочитать образец выбранным голосом. Выбирать его иначе нечем:
    /// у голосов случайные имена, а разница между ними — только на слух.
    let onPreviewVoice: () -> Void
    /// Подержать вырез раскрытым, пока человек смотрит на то, что настраивает.
    ///
    /// Ползунок прозрачности меняет вид выреза, а живёт в другом окне: панель
    /// раскрывается по наведению, и курсор в этот миг держит ползунок —
    /// настройку крутили бы вслепую.
    let onPreviewNotch: (TimeInterval) -> Void
    /// Показать образец вопроса от программы — чтобы было видно, о чём
    /// вообще настройка, до того как её включать.
    let onPreviewNotice: () -> Void

    static var sidebarWidth: CGFloat { SettingsStyle.sidebarWidth }
    static var size: CGSize { SettingsStyle.windowSize }

    /// Окно устроено как «Системные настройки»: список разделов слева,
    /// содержимое справа.
    ///
    /// Раскладка своя, а не `NavigationSplitView`, и это не возврат к прежнему
    /// столбику кнопок. Список слева остался настоящим `List` с выбором —
    /// со всем, что к нему прилагается: ходом стрелками, выделением
    /// системного вида, признаком выбранного для диктора.
    ///
    /// `NavigationSplitView` пришлось снять из-за фона. Он подкладывает
    /// под полосу разделов `NSVisualEffectView` с материалом полосы, и тот
    /// закрашивает всё, что подложено средствами SwiftUI: слева окно упиралось
    /// в ровный серый прямоугольник, справа светилось. Погасить его не вышло
    /// ни через `scrollContentBackground`, ни обходом дерева окна — SwiftUI
    /// восстанавливает материал сам.
    ///
    /// Потеряна при этом одна вещь: перетаскиваемая граница между колонками.
    /// Полоса разделов и так была прибита к одной ширине.
    ///
    /// `NavigationSplitView` вместо `HStack` с прочерченной вручную линией —
    /// и разница не в одной линии. Родная раскладка приносит с собой всё,
    /// что к ней прилагается: полупрозрачную полосу разделов с подложкой
    /// окна, ход по списку стрелками, выделение системного вида,
    /// перетаскиваемую границу. Самодельная не приносила ничего из этого,
    /// и каждую мелочь пришлось бы дописывать по одной.
    ///
    /// Тёмное оформление задано окну целиком в `SettingsWindowController`,
    /// поэтому `preferredColorScheme` здесь больше нет: два места, где
    /// назначается тема, рано или поздно разойдутся.
    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            detail
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .tint(SettingsStyle.accent)
        // Тот же фон, что в окне знакомства, и по той же причине: оба окна
        // рассказывают про вырез, а вырез чёрный и живёт на обоях. Ровная
        // серая подложка читается как чужое приложение, открытое рядом.
        //
        // Фон подложен под всё окно, а полосе разделов и форме их собственные
        // подложки сняты, — иначе он был бы виден только по краям. Карточки
        // разделов свои подложки сохраняют: сквозь них читать нельзя,
        // а лежат они поверх плывущих пятен.
        .background(AuroraBackground(intensity: 0.4))
    }

    /// Полоса разделов.
    ///
    /// `List` с выбором, а не столбик кнопок: раньше каждая строка была
    /// `Button`, и всё, что список умеет сам, приходилось изображать —
    /// подложку выбранного, метку слева, признак для диктора. Ход по списку
    /// стрелками не изображался вовсе: кнопки не образуют списка, между ними
    /// нечем ходить.
    var sidebar: some View {
        let groups = NavigationGroup.allCases.map { ($0, selection.matchingTabs(in: $0)) }
        let hasResults = groups.contains { !$0.1.isEmpty }
        return VStack(spacing: 0) {
            searchField
                .padding(.horizontal, SettingsStyle.scaled(12))
                .padding(.top, SettingsStyle.scaled(12))
                .padding(.bottom, SettingsStyle.scaled(8))
            ScrollViewReader { reader in
                List(selection: $selection.tab) {
                    ForEach(groups.filter { !$0.1.isEmpty }, id: \.0) { group, tabs in
                        Section(isExpanded: groupExpansion(group)) {
                            ForEach(tabs) { tab in
                                sidebarRow(tab)
                                    .tag(tab)
                                    .id(tab)
                            }
                        } header: {
                            HStack(spacing: SettingsStyle.gap) {
                                Image(systemName: group.icon)
                                    .accessibilityHidden(true)
                                Text(group.title)
                            }
                            .font(.system(size: SettingsStyle.font(12), weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.86))
                        }
                    }
                }
                .listStyle(.sidebar)
                .scrollContentBackground(.hidden)
                .overlay {
                    if !hasResults {
                        Text(t("Нет результатов"))
                            .font(.system(size: SettingsStyle.font(12)))
                            .foregroundStyle(SettingsStyle.secondary)
                            .padding()
                    }
                }
                .onAppear { reader.scrollTo(selection.tab) }
                .onChange(of: selection.tab) { _, tab in
                    selection.expandedGroups.insert(tab.group)
                    reader.scrollTo(tab)
                }
            }
        }
        .frame(width: Self.sidebarWidth)
    }

    private func groupExpansion(_ group: NavigationGroup) -> Binding<Bool> {
        Binding(
            get: { !selection.search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || selection.expandedGroups.contains(group) },
            set: { expanded in
                guard selection.search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                if expanded { selection.expandedGroups.insert(group) }
                else { selection.expandedGroups.remove(group) }
            }
        )
    }

    private var searchField: some View {
        HStack(spacing: SettingsStyle.gap) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(SettingsStyle.secondary)
                .accessibilityHidden(true)
            TextField(t("Поиск настроек"), text: $selection.search)
                .textFieldStyle(.plain)
                .accessibilityLabel(t("Поиск настроек"))
                .onSubmit {
                    if let first = NavigationGroup.allCases.lazy.compactMap({ selection.matchingTabs(in: $0).first }).first {
                        selection.tab = first
                        selection.expandedGroups.insert(first.group)
                    }
                }
            if !selection.search.isEmpty {
                Button { selection.search = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(SettingsStyle.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(t("Очистить поиск"))
            }
        }
        .font(.system(size: SettingsStyle.font(12)))
        .padding(.horizontal, SettingsStyle.scaled(9))
        .padding(.vertical, SettingsStyle.scaled(7))
        .background(RoundedRectangle(cornerRadius: SettingsStyle.scaled(7)).fill(Color(nsColor: .controlBackgroundColor).opacity(0.65)))
    }

    private func sidebarRow(_ tab: SettingsSelection.Tab) -> some View {
        HStack(spacing: SettingsStyle.gap) {
            RoundedRectangle(cornerRadius: SettingsStyle.glyphRadius, style: .continuous)
                .fill(tab.tint)
                .frame(width: SettingsStyle.glyphSide, height: SettingsStyle.glyphSide)
                .overlay(
                    Image(systemName: tab.icon)
                        .font(.system(size: SettingsStyle.font(10), weight: .semibold))
                        .foregroundStyle(.black.opacity(0.85))
                )
                .accessibilityHidden(true)
            Text(tab.title)
                .font(.system(size: SettingsStyle.font(13)))
                .lineLimit(1)
                .help(tab.title)
        }
    }

    var detail: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text(selection.tab.group.title)
                    .font(.system(size: SettingsStyle.font(11), weight: .medium))
                    .foregroundStyle(SettingsStyle.secondary)
                Text(selection.tab.title)
                    .font(.system(size: SettingsStyle.font(22), weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
            }
            .padding(.horizontal, SettingsStyle.scaled(20))
            .padding(.top, SettingsStyle.scaled(16))
            .padding(.bottom, SettingsStyle.scaled(8))
            Form {
                switch selection.tab {
                case .general: generalSection
                case .notch: notchSection
                case .home: homeSection
                case .hotkeys: hotKeysCard
                case .permissions: permissionsCard
                case .info: infoSection
                case .notifications: plashkiCard
                case .systemEvents: systemEventsCard
                case .privacy: privacyCard
                case .meetingNotices:
                    meetingsCard
                    callsCard
                case .externalNotices:
                    questionsCard
                    questionsTryCard
                case .calendar: calendarSection
                case .music: musicCard
                case .weather: weatherSection
                case .notes: notesSection
                case .record: recordCard
                case .feeds: feedsSection
                case .sites: sitesSettingsSection
                case .model: modelSection
                case .assistantActions: assistantActionsSection
                case .agents: agentIntegrationsCard
                case .commands: commandsSection
                case .voice: voiceSection
                case .windows:
                    windowSnapCard
                    windowSwitcherCard
                case .clipboard: clipboardSection
                case .shelf: shelfSection
                case .timer:
                    timerSection
                    countdownSettingsCard
                case .breaks: breaksCard
                case .caffeine: caffeineCard
                case .monitor: monitorSection
                case .teleprompter: teleprompterSection
                }
            }
            .id(selection.tab)
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - Запись и расшифровка

    /// Что вырез показывает **сам**, без спроса: трек, погода, питание.
    ///
    /// Признак деления назван словами, и в этом весь смысл перестройки:
    /// пятнадцать разделов делились по функциям, то есть ни по чему —
    /// предсказать, где искать музыку, было нельзя, её приходилось помнить.
    // MARK: - Главный экран

    // MARK: - Вырез

    // MARK: - Сводки и сайты

    // MARK: - Движок моделей

    // MARK: - Модели к скачиванию

    // MARK: - Дополнительно

    /// Функция раздела держится на модели, а модель выключена. Сказано
    /// здесь, а не только в «ИИ»: человек ищет причину там, где не работает.
    func modelRequiredCard(_ text: String) -> some View {
        section(t("Нужна модель"), icon: "exclamationmark.triangle") {
            HStack {
                Text(text)
                    .foregroundStyle(SettingsStyle.secondary)
                Spacer()
                Button(tf("Открыть «%@»", SettingsSelection.Tab.model.title)) { selection.select(.model) }
            }
        }
    }

    // MARK: - Доступы и сочетания

    /// Карточка раздела.
    ///
    /// Настоящая `Section` внутри `Form`, а не нарисованная подложка
    /// со своей обводкой и своим скруглением. Значок в заголовке остался —
    /// он в этом окне единственное, что отличает одну карточку от другой
    /// при беглом взгляде.
    /// То же, но со значком провайдера вместо системного символа.
    func section<Content: View>(
        _ title: String,
        mark provider: AIProvider,
        @ViewBuilder content: () -> Content
    ) -> some View {
        section(title, icon: nil, mark: provider, content: content)
    }

    func section<Content: View>(
        _ title: String,
        icon: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        section(title, icon: icon, mark: nil, content: content)
    }

    func section<Content: View>(
        _ title: String,
        icon: String?,
        mark provider: AIProvider?,
        @ViewBuilder content: () -> Content
    ) -> some View {
        Section {
            content()
                // Подложка карточки. Системная ушла вместе с фоном формы —
                // а без неё строки лежали прямо на плывущих пятнах, и текст
                // читался тем хуже, чем ярче пятно под ним.
                //
                // Полупрозрачная, а не глухая: сквозь неё фон виден, но уже
                // приглушённым — ровно настолько, чтобы связь с окном
                // знакомства осталась, а строка перестала спорить с пятном.
                .listRowBackground(
                    Color(nsColor: .controlBackgroundColor).opacity(0.72)
                )
        } header: {
            if title != selection.tab.title {
                HStack(spacing: 6) {
                    Group {
                        if let provider {
                            ProviderIcon(provider: provider, size: SettingsStyle.font(13))
                        } else {
                            Image(systemName: icon ?? "circle")
                                .font(.system(size: SettingsStyle.font(11), weight: .semibold))
                        }
                    }
                    .foregroundStyle(SettingsStyle.tertiary)
                    Text(title)
                        .font(.system(size: SettingsStyle.font(12), weight: .semibold))
                        .foregroundStyle(SettingsStyle.secondary)
                }
            }
        }
    }

    /// Многострочное поле: промт и сценарий пишут абзацами.
    @ViewBuilder
    func multilineEditor(
        text: Binding<String>,
        placeholder: String,
        minHeight: CGFloat,
        isCode: Bool = false
    ) -> some View {
        ZStack(alignment: .topLeading) {
            if text.wrappedValue.isEmpty {
                Text(placeholder)
                    .font(.system(size: SettingsStyle.font(isCode ? 11 : 12),
                                  design: isCode ? .monospaced : .default))
                    .foregroundStyle(Color(nsColor: .placeholderTextColor))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 8)
                    .allowsHitTesting(false)
            }
            TextEditor(text: text)
                .font(.system(size: SettingsStyle.font(isCode ? 11 : 12),
                              design: isCode ? .monospaced : .default))
                .scrollContentBackground(.hidden)
                .padding(.horizontal, 5)
                .padding(.vertical, 4)
        }
        .frame(minHeight: minHeight, alignment: .topLeading)
        // Рамка системная. Своя была нарисована двумя прямоугольниками,
        // и обводка у неё выходила 1.26:1 к подложке карточки при норме 3:1
        // для границ элементов управления: поле для промта выглядело
        // как пустое место в карточке. Системная норму держит по определению
        // и сама показывает фокус — тем же способом, что все прочие поля.
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color(nsColor: .textBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
        )
    }

    /// Пояснение под настройкой.
    ///
    /// Во всю ширину строки, а не по содержимому: в `Form` строка занимает
    /// всю карточку, и текст, прижатый к центру, читался бы как подпись
    /// к соседнему элементу управления, а не как пояснение к своему.
    func hint(_ text: String) -> some View {
        Text(text)
            .font(.system(size: SettingsStyle.font(11.5)))
            .foregroundStyle(SettingsStyle.tertiary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            // Линия сверху убрана: пояснение относится к настройке над ним,
            // а разделитель отрезал его от неё и приклеивал к следующей.
            // Снизу линия остаётся — она и отделяет пару «настройка
            // с пояснением» от того, что идёт дальше.
            .listRowSeparator(.hidden, edges: .top)
    }
}
