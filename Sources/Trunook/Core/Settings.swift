import TrunookXPC
import SwiftUI

/// Настройки приложения поверх UserDefaults.
///
/// Свойства сделаны вычисляемыми, а не `@Published`: значение по умолчанию
/// тогда живёт ровно в одном месте — в геттере, и его не нужно дублировать
/// в инициализаторе. Для SwiftUI есть `binding(_:)`.
final class Settings: ObservableObject {
    static let shared = Settings()

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    // MARK: - Общее

    // Автозапуск здесь намеренно отсутствует: его состояние хранит система,
    // см. LaunchAtLogin.

    /// Язык интерфейса. Смену применяет `Localization` — здесь только
    /// хранение, иначе настройки знали бы про загрузку таблиц перевода.
    var language: Language {
        get { Language(rawValue: defaults.string(forKey: "language") ?? "") ?? .system }
        set {
            store(newValue.rawValue, "language")
            Localization.shared.apply(newValue)
        }
    }

    var hapticsEnabled: Bool {
        get { flag("hapticsEnabled", default: true) }
        set { store(newValue, "hapticsEnabled") }
    }

    /// Окно знакомства показано хотя бы раз.
    ///
    /// До этого момента приложение не запрашивает доступы само: диалоги
    /// системы, выскочившие через секунду после первого запуска без всяких
    /// объяснений, — верный способ получить отказ, а он необратим.
    var hasSeenWelcome: Bool {
        get { flag("hasSeenWelcome", default: false) }
        set { store(newValue, "hasSeenWelcome") }
    }

    /// Мурчание в ответ на поглаживание чёлки.
    ///
    /// Отдельный переключатель, а не общий с виброоткликом: звук слышат
    /// окружающие, и выключать его хочется независимо от вибрации.
    var purrEnabled: Bool {
        get { flag("purrEnabled", default: true) }
        set { store(newValue, "purrEnabled") }
    }

    /// Погодные сценки под чёлкой, когда меняется погода: дождь капает,
    /// солнышко всплывает.
    var weatherScenesEnabled: Bool {
        get { flag("weatherScenesEnabled", default: true) }
        set { store(newValue, "weatherScenesEnabled") }
    }

    /// Кот в чёлке: изредка короткая сценка, пока вырезу нечего показывать.
    var critterEnabled: Bool {
        get { flag("critterEnabled", default: true) }
        set { store(newValue, "critterEnabled") }
    }

    /// Как часто кот выходит. По умолчанию — раз в 5–10 минут.
    var critterFrequency: CritterFrequency {
        get { CritterFrequency(rawValue: defaults.string(forKey: "critterFrequency") ?? "") ?? .normal }
        set { store(newValue.rawValue, "critterFrequency") }
    }

    /// Раскрывать вырез по наведению курсора.
    var expandOnHover: Bool {
        get { flag("expandOnHover", default: true) }
        set { store(newValue, "expandOnHover") }
    }

    /// На каких экранах показывать остров. По умолчанию — только на экране
    /// с вырезом, как было до появления настройки.
    var notchScreenMode: NotchScreenMode {
        get { NotchScreenMode(rawValue: defaults.string(forKey: "notchScreenMode") ?? "") ?? .notched }
        set { store(newValue.rawValue, "notchScreenMode") }
    }

    /// Какой экран считать главным — постоянный номер монитора
    /// (`ScreenSlot.key`). `nil` — экран с вырезом, как было всегда.
    /// На главном живёт полный остров с плашками; отключили монитор —
    /// остров возвращается на экран с вырезом и ждёт его.
    var notchHomeScreen: String? {
        get { defaults.string(forKey: "notchHomeScreen").flatMap { $0.isEmpty ? nil : $0 } }
        set { store(newValue ?? "", "notchHomeScreen") }
    }

    /// Имя назначенного монитора — чтобы настройки назвали его, даже
    /// когда он отключён.
    var notchHomeScreenName: String {
        get { defaults.string(forKey: "notchHomeScreenName") ?? "" }
        set { store(newValue, "notchHomeScreenName") }
    }

    /// Вид выреза: 0 — прозрачное стекло, 25 — полупрозрачное,
    /// 50 — матовое (по умолчанию), 75 — темнее, 100 — сплошной чёрный.
    ///
    /// Число, а не набор ступеней: ползунком человек ищет своё, а не выбирает
    /// из чужого списка. Границы держит `Surface.LookScale`.
    var notchLook: Int {
        get {
            if let stored = defaults.object(forKey: "notchLook") as? Int {
                return Surface.LookScale.snap(stored)
            }
            return legacyNotchLook.map(Surface.LookScale.snap) ?? Surface.LookScale.standard
        }
        set {
            store(Surface.LookScale.snap(newValue), "notchLook")
            // Прежние ключи стираются сразу: оставленные, они однажды
            // переспорили бы новый, стоит тому пропасть.
            for key in ["notchDensity", "notchClarity", "opaqueNotch"] {
                defaults.removeObject(forKey: key)
            }
        }
    }

    /// Перенос с прежних средств управления тем же самым — терять сделанный
    /// выбор оттого, что средство стало другим, нельзя.
    ///
    /// Сперва был переключатель «непрозрачный вырез», потом список
    /// из четырёх ступеней, потом два ползунка: затемнение (0…100,
    /// «как обычно» — 40) и прозрачность (0 — матовое, 100 — стекло).
    ///
    /// `nil` — прежних ключей нет: ставим значение по умолчанию.
    private var legacyNotchLook: Int? {
        let keys = ["notchDensity", "notchClarity", "opaqueNotch"]
        guard keys.contains(where: { defaults.object(forKey: $0) != nil }) else { return nil }
        let density: Int
        if let stored = defaults.object(forKey: "notchDensity") as? Int {
            density = stored
        } else if let step = defaults.string(forKey: "notchDensity") {
            density = ["clear": 18, "frosted": 70, "opaque": 100][step] ?? 40
        } else {
            density = defaults.bool(forKey: "opaqueNotch") ? 100 : 40
        }
        guard density < 100 else { return Surface.LookScale.opaque }
        // Темнее обычного — правая половина; светлее — остаётся матовым.
        var look = Surface.LookScale.matte + max(0, density - 40) * 50 / 60
        let clarity = defaults.object(forKey: "notchClarity") as? Int ?? 0
        if clarity > 0 { look = min(look, Surface.LookScale.matte - clarity / 2) }
        return min(Surface.LookScale.opaque - 1, max(0, look))
    }

    /// Вырез над экраном блокировки: погода, заряд, музыка.
    var lockScreenEnabled: Bool {
        get { flag("lockScreenEnabled", default: true) }
        set { store(newValue, "lockScreenEnabled") }
    }

    /// Проверять новые версии на GitHub и скачивать их фоном.
    ///
    /// Включено по умолчанию: выключенный автообновлятель бесполезен — про
    /// переключатель, который надо сперва найти, никто не узнает. Взамен
    /// про эту проверку прямо сказано в разделе «Инфо»: приложение перестало
    /// ходить в интернет только за погодой.
    var autoUpdateEnabled: Bool {
        get { flag("autoUpdateEnabled", default: true) }
        set { store(newValue, "autoUpdateEnabled") }
    }

    /// Когда GitHub спрашивали в последний раз. Пишется только при удачной
    /// проверке: иначе неделя без сети стала бы неделей без проверок вовсе.
    var lastUpdateCheck: Date? {
        get { defaults.object(forKey: "lastUpdateCheck") as? Date }
        set {
            guard let newValue else {
                objectWillChange.send()
                defaults.removeObject(forKey: "lastUpdateCheck")
                return
            }
            store(newValue, "lastUpdateCheck")
        }
    }

    /// Номер версии, с которым приложение запускалось в прошлый раз.
    ///
    /// По нему `LaunchKind` отличает первый запуск после обновления от
    /// обычного: показать конфетти и описание выпуска нужно один раз, а не
    /// каждое утро. Пишется при каждом запуске, читается до записи.
    var lastRunVersion: String? {
        get { defaults.string(forKey: "lastRunVersion") }
        set { store(newValue ?? "", "lastRunVersion") }
    }

    // MARK: - Музыка

    var musicEnabled: Bool {
        get { flag("musicEnabled", default: true) }
        set { store(newValue, "musicEnabled") }
    }

    /// Плеер, который запускает плитка «Музыка», когда ничего не играет.
    var musicPlayer: String {
        get { defaults.string(forKey: "musicPlayer").flatMap { $0.isEmpty ? nil : $0 } ?? MusicPlayer.fallback }
        set { store(newValue, "musicPlayer") }
    }

    /// Показывать всплывающую подсказку при смене трека.
    /// Свайп поперёк переключает трек в другую сторону.
    ///
    /// Отдельно от системной «естественной прокрутки»: ту уже учитывает сам
    /// расчёт направления, а это — про вкус. Одним «вперёд» кажется движение
    /// пальцев влево, как листают ленту, другим вправо, как переворачивают
    /// страницу, и спорить тут не о чем.
    var swipeInverted: Bool {
        get { flag("swipeInverted", default: false) }
        set { store(newValue, "swipeInverted") }
    }

    var showTrackChanges: Bool {
        get { flag("showTrackChanges", default: true) }
        set { store(newValue, "showTrackChanges") }
    }

    // MARK: - Быстрые команды

    /// Запросы к модели — отдельно от самих команд: остальные типы работают
    /// без всякой Ollama, и требовать её ради «открыть папку» неправильно.
    var ollamaEnabled: Bool {
        get { flag("ollamaEnabled", default: false) }
        set { store(newValue, "ollamaEnabled") }
    }

    /// Просить модель отвечать сразу, без раздумий.
    ///
    /// Выключено: выигрыш во времени бывает большим, но он зависит
    /// от модели. `qwen3:8b` с этим проходит круг помощника за 0,7 секунды
    /// вместо 5,6 и не теряет ни одного вызова; `qwen3:4b` с тем же полем
    /// начинает рассуждать прямо в ответе. Решать это за человека нельзя —
    /// ошибка видна не в скорости, а в тексте, который он прочтёт.
    var fastAnswers: Bool {
        get { flag("fastAnswers", default: false) }
        set { store(newValue, "fastAnswers") }
    }

    /// Запускать стоящую Ollama вместе с Trunook.
    ///
    /// Включено: самая частая беда с местным движком — он установлен
    /// и не запущен, и первый вопрос дня падает ни за чем. Чужое приложение
    /// всё-таки чужое, поэтому выключатель есть, и правило работает только
    /// при включённой модели.
    var ollamaAutoStart: Bool {
        get { flag("ollamaAutoStart", default: true) }
        set { store(newValue, "ollamaAutoStart") }
    }

    /// Ollama поставлена нами.
    ///
    /// Нужно не для учёта, а для правдивости слов: только зная это, можно
    /// написать «её поставил Trunook» и сказать, что удалять её придётся
    /// отдельно — она останется, даже если Trunook убрать.
    var didInstallOllamaApp: Bool {
        get { flag("didInstallOllamaApp", default: false) }
        set { store(newValue, "didInstallOllamaApp") }
    }

    /// Раскрыт ли раздел «Дополнительно» в настройках модели.
    ///
    /// Решение по умолчанию принимает `migrateAdvancedProviders()`: тому,
    /// кто уже настроил ключ или второго провайдера, прятать настроенное
    /// нельзя.
    var showsAdvancedProviders: Bool {
        get { flag("showsAdvancedProviders", default: false) }
        set { store(newValue, "showsAdvancedProviders") }
    }

    /// Помощник может действовать, а не только отвечать словами.
    ///
    /// Выключено по умолчанию, как и всё, что трогает чужие данные. Своего
    /// набора инструментов помощник не держит: каждый жив ровно пока включена
    /// его функция — см. `AgentTool.isEnabled(_:)`.
    var agentEnabled: Bool {
        get { flag("agentEnabled", default: false) }
        set { store(newValue, "agentEnabled") }
    }

    /// Закрывать панель команд нажатием мимо неё.
    ///
    /// Выключено по умолчанию — панель закреплена, как телесуфлер. С ней
    /// работают в чужом окне: читают ответ, переключаются к письму, копируют
    /// оттуда кусок и возвращаются дописать вопрос. Каждое такое переключение
    /// — нажатие мимо, и панель закрывалась ровно посреди работы, унося
    /// с собой разговор. Закрыть её можно крестиком, Esc или тем же
    /// сочетанием, которым открыли.
    var assistantClosesOnClickOutside: Bool {
        get { flag("assistantClosesOnClickOutside", default: false) }
        set { store(newValue, "assistantClosesOnClickOutside") }
    }

    /// Пустое поле означает адрес по умолчанию — так пользователю не нужно
    /// знать про localhost, чтобы всё заработало.
    var ollamaURL: String {
        get {
            let stored = defaults.string(forKey: "ollamaURL") ?? ""
            return stored.isEmpty ? Self.defaultOllamaURL : stored
        }
        set { store(newValue, "ollamaURL") }
    }

    static let defaultOllamaURL = "http://localhost:11434"

    /// Сырое значение для поля ввода: пустое так и остаётся пустым.
    var ollamaURLRaw: String {
        get { defaults.string(forKey: "ollamaURL") ?? "" }
        set { store(newValue, "ollamaURL") }
    }

    /// Раскрыть основную панель.
    var expandedHotKey: HotKeySpec? {
        get { hotKey("expandedHotKey", default: .expanded) }
        set { storeHotKey(newValue, "expandedHotKey") }
    }

    /// Захватить выделенное и открыть разговор с моделью.
    ///
    /// Наследует значение старого `menuHotKey`, если человек его менял.
    /// Сочетание, заданное руками, отбирать нельзя: до 0.11.0 на нём
    /// открывалось меню быстрых команд, а меню превратилось в список команд
    /// внутри этой же панели — действие то же самое, только полнее. Перенос
    /// однократный: старый ключ после чтения стирается.
    var assistantHotKey: HotKeySpec? {
        get {
            if let stored = hotKey("assistantHotKey", default: nil) { return stored }
            if let legacy = hotKey("menuHotKey", default: nil) {
                storeHotKey(legacy, "assistantHotKey")
                defaults.removeObject(forKey: "menuHotKey")
                return legacy
            }
            return .assistant
        }
        set { storeHotKey(newValue, "assistantHotKey") }
    }

    var ollamaModel: String {
        get { defaults.string(forKey: "ollamaModel") ?? RecommendedModel.chat }
        set { store(newValue, "ollamaModel") }
    }

    /// Сколько держать модель загруженной после запроса.
    var ollamaKeepAlive: String {
        get { defaults.string(forKey: "ollamaKeepAlive") ?? "30m" }
        set { store(newValue, "ollamaKeepAlive") }
    }

    // MARK: - Провайдеры модели

    /// Основной провайдер: он отвечает на свободный вопрос и на команды,
    /// у которых своей модели нет.
    ///
    /// Всегда включён. Провайдер, выбранный основным и при этом выключенный,
    /// означал бы, что вопрос уходит туда, где его никто не ждёт, — а понять
    /// это по экрану было бы нельзя.
    var aiProvider: AIProvider {
        get { AIProvider(rawValue: defaults.string(forKey: "aiProvider") ?? "") ?? .ollama }
        set {
            store(newValue.rawValue, "aiProvider")
            enableProvider(newValue)
        }
    }

    /// Какие провайдеры включены. Порядок — как в `AIProvider.allCases`:
    /// список в настройках не переставляют, а хранить порядок значило бы
    /// показывать его разным в разных местах.
    var enabledProviders: [AIProvider] {
        get {
            let raw = defaults.stringArray(forKey: "enabledProviders")
            // Пусто — старый набор настроек: включён ровно тот, что был
            // единственным. Сохранять при этом ничего не нужно: то же самое
            // посчитается заново при следующем запросе.
            guard let raw else { return [aiProvider] }
            let stored = Set(raw.compactMap(AIProvider.init(rawValue:)))
            let all = AIProvider.allCases.filter { stored.contains($0) }
            return all.contains(aiProvider) ? all : all + [aiProvider]
        }
        set {
            let unique = AIProvider.allCases.filter(newValue.contains)
            store(unique.map(\.rawValue), "enabledProviders")
        }
    }

    func isProviderEnabled(_ provider: AIProvider) -> Bool {
        enabledProviders.contains(provider)
    }

    private func enableProvider(_ provider: AIProvider) {
        guard !isProviderEnabled(provider) else { return }
        enabledProviders = enabledProviders + [provider]
    }

    /// Включить или выключить провайдера.
    ///
    /// Основного выключить нельзя: без него запрос уходить некуда. Тому,
    /// кто действительно хочет от него избавиться, надо сперва назначить
    /// основным другого — и это верный порядок, а не придирка.
    func setProvider(_ provider: AIProvider, enabled: Bool) {
        if enabled {
            enableProvider(provider)
            return
        }
        guard provider != aiProvider else { return }
        enabledProviders = enabledProviders.filter { $0 != provider }
    }

    // MARK: Настройки каждого провайдера по отдельности

    // Адрес, ключ и модель хранятся **у каждого провайдера свои**. Общими
    // они были ровно одну версию, и этого хватило: ключ от прежнего
    // провайдера оставался в поле нового, уходил с запросом и получал отказ,
    // в котором виноватым выглядел новый сервер.

    private func key(_ name: String, _ provider: AIProvider) -> String {
        name + "." + provider.rawValue
    }

    /// Адрес провайдера. Пусто — адрес его преднастройки: чтобы всё
    /// заработало, знать адрес не обязательно.
    func apiURL(for provider: AIProvider) -> String {
        let stored = apiURLRaw(for: provider)
        if !stored.isEmpty { return stored }
        return provider == .ollama ? Self.defaultOllamaURL : (provider.presetURL ?? "")
    }

    /// Сырое значение для поля ввода: пустое так и остаётся пустым.
    func apiURLRaw(for provider: AIProvider) -> String {
        defaults.string(forKey: key("apiURL", provider)) ?? ""
    }

    func setAPIURL(_ value: String, for provider: AIProvider) {
        store(value, key("apiURL", provider))
    }

    /// Ключ доступа.
    ///
    /// Лежит в настройках приложения, а не в связке ключей. Связка потребовала
    /// бы своего разрешения на каждую пересборку: подпись у нас самодельная,
    /// и после смены сертификата система спросила бы доступ заново — см.
    /// «Разрешения привязаны к подписи» в `DEVELOPMENT.md`. Заводилось это
    /// ради своего сервера на своей же машине, где ключ и так лежит рядом
    /// в открытом виде; для облачного ключа это стоит помнить.
    func apiKey(for provider: AIProvider) -> String {
        defaults.string(forKey: key("apiKey", provider)) ?? ""
    }

    func setAPIKey(_ value: String, for provider: AIProvider) {
        store(value, key("apiKey", provider))
    }

    func apiModel(for provider: AIProvider) -> String {
        defaults.string(forKey: key("apiModel", provider)) ?? ""
    }

    func setAPIModel(_ value: String, for provider: AIProvider) {
        store(value, key("apiModel", provider))
    }

    /// Модель, которой отвечает основной провайдер.
    var defaultModel: ModelRef {
        ModelRef(provider: aiProvider, name: apiModel(for: aiProvider))
    }

    /// Разбор сохранённого имени модели — команды или разговора.
    func modelRef(_ stored: String?) -> ModelRef? {
        guard let stored, !stored.isEmpty else { return nil }
        return ModelRef.parse(stored, fallback: aiProvider)
    }

    /// Разовый перенос настроек, лежавших общими на всех.
    ///
    /// Адрес Ollama жил в `ollamaURL`, её модель — в `ollamaModel`, а адрес,
    /// ключ и модель второго провайдера — в общих `apiURL`, `apiKey`
    /// и `apiModel`. Провайдеров стало сколько угодно, и общие поля потеряли
    /// смысл: переносим их тому, кто был выбран, и больше к ним не возвращаемся.
    /// Разовое решение: раскрыть ли «Дополнительно» с самого начала.
    ///
    /// Тому, у кого прописан облачный ключ, включён второй провайдер или
    /// задан свой адрес, новый экран обязан показать всё это сразу.
    /// Свёрнутый раздел читался бы как «ключ пропал после обновления» —
    /// а он на месте: прятать провайдеров это лишь отрисовка, и ничего
    /// сохранённого не переносится и не удаляется.
    func migrateAdvancedProviders() {
        guard !flag("didDecideAdvancedProviders", default: false) else { return }

        // Адрес считается своим, только если он **не** тот, что подставлен
        // по умолчанию. Первая проверка на живой машине показала обратное:
        // `migrateProviderSettings` переписывает `localhost:11434` в поле
        // провайдера прямым текстом, и «непустой адрес» оказался у всех —
        // раздел раскрылся бы каждому, то есть не спрятался бы ни у кого.
        let address = apiURLRaw(for: .ollama).trimmingCharacters(in: .whitespacesAndNewlines)
        let ownAddress = !address.isEmpty && address != Self.defaultOllamaURL

        let custom = enabledProviders.count > 1
            || aiProvider != .ollama
            || AIProvider.allCases.contains { !apiKey(for: $0).isEmpty }
            || ownAddress
        store(custom, "showsAdvancedProviders")
        store(true, "didDecideAdvancedProviders")
        DebugLog.write("настройки: «Дополнительно» \(custom ? "раскрыто" : "свёрнуто") по прошлым настройкам")
    }

    func migrateProviderSettings() {
        guard !flag("didSplitProviderSettings", default: false) else { return }

        if let url = defaults.string(forKey: "ollamaURL"), !url.isEmpty {
            setAPIURL(url, for: .ollama)
        }
        if let model = defaults.string(forKey: "ollamaModel"), !model.isEmpty {
            setAPIModel(model, for: .ollama)
        }

        let owner = aiProvider
        let legacyURL = defaults.string(forKey: "apiURL") ?? ""
        let legacyKey = defaults.string(forKey: "apiKey") ?? ""
        let legacyModel = defaults.string(forKey: "apiModel") ?? ""

        // Кому принадлежали общие поля.
        //
        // Обычно — выбранному провайдеру. Но выбранной могла оказаться
        // и Ollama, у которой этих полей нет вовсе: человек настроил чужой
        // сервер, а потом вернулся к местному, и ключ остался лежать ничьим.
        // Тогда хозяина узнаём по адресу; не узнали — отдаём кастомному
        // и включаем его. Терять набранный ключ молча нельзя: заново
        // его взять неоткуда.
        if !legacyKey.isEmpty || !legacyModel.isEmpty || !legacyURL.isEmpty {
            let heir = owner != .ollama
                ? owner
                : AIProvider.allCases.first { $0.presetURL == legacyURL && !legacyURL.isEmpty }
                    ?? .custom
            if !legacyURL.isEmpty { setAPIURL(legacyURL, for: heir) }
            if !legacyKey.isEmpty { setAPIKey(legacyKey, for: heir) }
            if !legacyModel.isEmpty { setAPIModel(legacyModel, for: heir) }
            enabledProviders = [owner, heir]
            DebugLog.write("настройки: общие поля провайдера отданы \(heir.rawValue)")
        } else {
            enabledProviders = [owner]
        }

        // Старые поля убираем. Оставленная копия ключа — это секрет, лежащий
        // там, где его больше никто не читает и никто не сотрёт.
        for key in ["apiURL", "apiKey", "apiModel"] { defaults.removeObject(forKey: key) }

        store(true, "didSplitProviderSettings")
        DebugLog.write("настройки: провайдеры разведены по своим полям, основной — \(owner.rawValue)")
    }

    var quickCommandsEnabled: Bool {
        get { flag("quickCommandsEnabled", default: true) }
        set { store(newValue, "quickCommandsEnabled") }
    }

    var quickCommands: [QuickCommand] {
        get { decoded("quickCommands") { QuickCommands.load(from: defaults) } }
        set {
            objectWillChange.send()
            QuickCommands.save(newValue, to: defaults)
        }
    }

    /// Изменение одной команды без перезаписи всего набора вручную.
    func updateCommand(_ command: QuickCommand) {
        var all = quickCommands
        guard let index = all.firstIndex(where: { $0.id == command.id }) else { return }
        all[index] = command
        quickCommands = all
    }

    /// Заводит пустую команду в конце списка и возвращает её номер.
    @discardableResult
    func addCommand() -> Int {
        var all = quickCommands
        let command = QuickCommand.blank(id: QuickCommands.nextID(after: all))
        all.append(command)
        quickCommands = all
        return command.id
    }

    func removeCommand(id: Int) {
        var all = quickCommands
        all.removeAll { $0.id == id }
        quickCommands = all
    }

    /// Ставит команду на место другой — перетаскиванием в настройках.
    ///
    /// Целью назван сосед, а не номер места: перетаскивают на строку, которую
    /// видят, и её номер меняется по ходу самой перестановки. Считать индекс
    /// снаружи значило бы считать его дважды и однажды разойтись.
    func moveCommand(id: Int, onto targetID: Int) {
        guard id != targetID else { return }
        var all = quickCommands
        guard let from = all.firstIndex(where: { $0.id == id }),
              let to = all.firstIndex(where: { $0.id == targetID })
        else { return }
        let moved = all.remove(at: from)
        all.insert(moved, at: to)
        quickCommands = all
    }

    // MARK: - Главный экран

    /// Плитки главного экрана в порядке укладки.
    ///
    /// Пока раскладку не сохраняли, действует стандартная. Она не пишется
    /// в настройки при запуске: иначе поправленная в новой версии раскладка
    /// по умолчанию не дошла бы до того, кто свою так и не заводил.
    var homeWidgets: [HomeWidget] {
        get { decoded(HomeWidgets.key) { HomeWidgets.load(from: defaults) ?? HomeWidgets.standard } }
        set {
            objectWillChange.send()
            HomeWidgets.save(newValue, to: defaults)
        }
    }

    @discardableResult
    func addHomeWidget(_ kind: HomeWidgetKind) -> Int {
        var all = homeWidgets
        let id = HomeWidgets.nextID(after: all)
        all.append(HomeWidget(id: id, kind: kind, size: kind.defaultSize))
        homeWidgets = all
        return id
    }

    func removeHomeWidget(id: Int) {
        homeWidgets = homeWidgets.filter { $0.id != id }
    }

    /// Размер, под который у виджета нет вёрстки, не ставится вовсе.
    ///
    /// Запись пересобирается через `init`, а не правится полем: у плитки
    /// команд от размера зависит, сколько их на ней стоит, и присвоенный
    /// напрямую размер оставил бы четыре команды на плитке в одну клетку.
    func setHomeWidgetSize(id: Int, _ size: HomeWidgetSize) {
        var all = homeWidgets
        guard let index = all.firstIndex(where: { $0.id == id }),
              all[index].kind.allowedSizes.contains(size)
        else { return }
        let old = all[index]
        all[index] = HomeWidget(id: old.id, kind: old.kind, size: size, commands: old.commands)
        homeWidgets = all
    }

    /// Какие команды стоят на плитке команд.
    ///
    /// Лишние отрезает сама запись: сколько их влезает, знает размер плитки,
    /// и второй такой счёт разошёлся бы с первым.
    func setHomeWidgetCommands(id: Int, _ commands: [Int]) {
        var all = homeWidgets
        guard let index = all.firstIndex(where: { $0.id == id }) else { return }
        let old = all[index]
        all[index] = HomeWidget(id: old.id, kind: old.kind, size: old.size, commands: commands)
        homeWidgets = all
    }

    /// Ставит плитку на место другой — перетаскиванием, как и команды.
    func moveHomeWidget(id: Int, onto targetID: Int) {
        guard id != targetID else { return }
        var all = homeWidgets
        guard let from = all.firstIndex(where: { $0.id == id }),
              let to = all.firstIndex(where: { $0.id == targetID })
        else { return }
        let moved = all.remove(at: from)
        all.insert(moved, at: to)
        homeWidgets = all
    }

    /// Название события для плитки обратного отсчёта.
    var countdownEventTitle: String {
        get { defaults.string(forKey: "countdownEventTitle") ?? "" }
        set { store(newValue, "countdownEventTitle") }
    }

    /// К какому мигу считает плитка. `nil` — ещё не задан.
    var countdownEventDate: Date? {
        get { defaults.object(forKey: "countdownEventDate") as? Date }
        set {
            objectWillChange.send()
            if let newValue { defaults.set(newValue, forKey: "countdownEventDate") }
            else { defaults.removeObject(forKey: "countdownEventDate") }
        }
    }

    /// Какое событие отсчёта уже отпраздновали: плашка и залп — один раз
    /// на дату, а не на каждый запуск после неё.
    var countdownCelebratedDate: Date? {
        get { defaults.object(forKey: "countdownCelebratedDate") as? Date }
        set { defaults.set(newValue, forKey: "countdownCelebratedDate") }
    }

    // MARK: - Вода

    /// Что выпито за сегодня.
    ///
    /// Вместе с датой: день сменился — счёт начинается с нуля, и проверяется
    /// это при чтении, а не таймером в полночь. Таймер, который должен был
    /// сработать во сне машины, не срабатывает вовсе.
    ///
    /// Цели нет намеренно — так решил пользователь: человек не весь день
    /// за компьютером, и «выполнено 40%» врало бы о дне, половину которого
    /// приложение не видело.
    var waterDay: WaterDay {
        get {
            guard let data = defaults.data(forKey: "waterDay"),
                  let stored = try? JSONDecoder().decode(WaterDay.self, from: data)
            else { return .empty(on: Date()) }
            return stored
        }
        set {
            objectWillChange.send()
            defaults.set(try? JSONEncoder().encode(newValue), forKey: "waterDay")
        }
    }

    // MARK: - Перерывы

    /// Как часто напоминать о перерыве, в минутах. Ноль — не напоминать.
    var breakReminderMinutes: Int {
        get { defaults.object(forKey: "breakReminderMinutes") as? Int ?? 0 }
        set { store(newValue, "breakReminderMinutes") }
    }

    /// Как часто напоминать попить воды, в минутах. Ноль — не напоминать.
    var waterReminderMinutes: Int {
        get { defaults.object(forKey: "waterReminderMinutes") as? Int ?? 0 }
        set { store(newValue, "waterReminderMinutes") }
    }

    /// Как часто напоминать размяться, в минутах. Ноль — не напоминать.
    var stretchReminderMinutes: Int {
        get { defaults.object(forKey: "stretchReminderMinutes") as? Int ?? 0 }
        set { store(newValue, "stretchReminderMinutes") }
    }

    // MARK: - Помощь при письме

    /// Выделили текст в чужом приложении — под чёлкой плашка с командами.
    var writingHelpEnabled: Bool {
        get { flag("writingHelpEnabled", default: true) }
        set { store(newValue, "writingHelpEnabled") }
    }

    // MARK: - Раскладка окон

    /// Окно, донесённое до чёлки, раскладывается по выбранному месту.
    var windowSnapEnabled: Bool {
        get { flag("windowSnapEnabled", default: true) }
        set { store(newValue, "windowSnapEnabled") }
    }

    /// После половины, трети или четверти — выбрать окно на остаток экрана.
    var windowFillEnabled: Bool {
        get { flag("windowFillEnabled", default: true) }
        set { store(newValue, "windowFillEnabled") }
    }

    // MARK: - Переключатель окон

    /// ⌘Tab (или ⌥Tab) открывает в вырезе переключатель окон и вкладок.
    var windowSwitcherEnabled: Bool {
        get { flag("windowSwitcherEnabled", default: true) }
        set { store(newValue, "windowSwitcherEnabled") }
    }

    /// Каким модификатором держат переключатель.
    var windowSwitcherTrigger: SwitcherTrigger {
        get { SwitcherTrigger(rawValue: defaults.string(forKey: "windowSwitcherTrigger") ?? "") ?? .command }
        set { store(newValue.rawValue, "windowSwitcherTrigger") }
    }

    /// Показывать вкладки окон браузера.
    var windowSwitcherTabs: Bool {
        get { flag("windowSwitcherTabs", default: true) }
        set { store(newValue, "windowSwitcherTabs") }
    }

    /// Миниатюры окон в переключателе. Выключены: им нужна «Запись экрана»,
    /// и спрашивать её у каждого, кто миниатюр не просил, незачем.
    var windowSwitcherThumbnails: Bool {
        get { flag("windowSwitcherThumbnails", default: false) }
        set { store(newValue, "windowSwitcherThumbnails") }
    }

    func resetHomeWidgets() {
        objectWillChange.send()
        defaults.removeObject(forKey: HomeWidgets.key)
    }

    // MARK: - Буфер обмена

    var clipboardEnabled: Bool {
        get { flag("clipboardEnabled", default: true) }
        set { store(newValue, "clipboardEnabled") }
    }

    var clipboardHotKey: HotKeySpec? {
        get { hotKey("clipboardHotKey", default: .clipboard) }
        set { storeHotKey(newValue, "clipboardHotKey") }
    }

    var clipboardSlotModifiers: ClipboardSlotModifiers {
        get {
            let raw = defaults.string(forKey: "clipboardSlotModifiers") ?? ""
            return ClipboardSlotModifiers(rawValue: raw) ?? .controlShift
        }
        set { store(newValue.rawValue, "clipboardSlotModifiers") }
    }

    /// Сколько записей держим. Потолок нужен не ради места, а ради списка:
    /// в вырезе всё равно видно несколько строк, а прокручивать сотню
    /// в поисках нужного бессмысленно — для архива есть отдельные программы.
    var clipboardLimit: Int {
        get { defaults.object(forKey: "clipboardLimit") as? Int ?? 30 }
        set { store(newValue, "clipboardLimit") }
    }

    /// Срок хранения в часах. Ноль — хранить, пока не вытеснится потолком.
    var clipboardLifetimeHours: Int {
        get { defaults.object(forKey: "clipboardLifetimeHours") as? Int ?? 24 }
        set { store(newValue, "clipboardLifetimeHours") }
    }

    var clipboardLifetime: TimeInterval {
        TimeInterval(clipboardLifetimeHours) * 3600
    }

    /// Вставлять выбранную запись в активное приложение, а не только класть
    /// её в буфер.
    var clipboardPastes: Bool {
        get { flag("clipboardPastes", default: true) }
        set { store(newValue, "clipboardPastes") }
    }

    /// Показывать плашку в вырезе при каждом копировании.
    var clipboardShowsChip: Bool {
        get { flag("clipboardShowsChip", default: true) }
        set { store(newValue, "clipboardShowsChip") }
    }

    // MARK: - Полка

    /// Полка занимает полоску приёма по самой чёлке, а та ест нажатия
    /// в своих границах. Кому она не нужна — выключает, и полоски нет вовсе.
    var shelfEnabled: Bool {
        get { flag("shelfEnabled", default: true) }
        set { store(newValue, "shelfEnabled") }
    }

    var shelfHotKey: HotKeySpec? {
        get { hotKey("shelfHotKey", default: .shelf) }
        set { storeHotKey(newValue, "shelfHotKey") }
    }

    // MARK: - Погода

    var monitorEnabled: Bool {
        get { flag("monitorEnabled", default: true) }
        set { store(newValue, "monitorEnabled") }
    }

    var monitorHotKey: HotKeySpec? {
        get { hotKey("monitorHotKey", default: .monitor) }
        set { storeHotKey(newValue, "monitorHotKey") }
    }

    var timerEnabled: Bool {
        get { flag("timerEnabled", default: true) }
        set { store(newValue, "timerEnabled") }
    }

    var timerSoundEnabled: Bool {
        get { flag("timerSoundEnabled", default: true) }
        set { store(newValue, "timerSoundEnabled") }
    }

    /// После работы сам заводится перерыв, после перерыва — снова работа.
    /// Помидор без перерыва — просто таймер, поэтому по умолчанию включено.
    /// Запускать перерыв служба всё равно не станет: решать, отдыхать ли
    /// сейчас, человеку.
    var pomodoroChainsRest: Bool {
        get { flag("pomodoroChainsRest", default: true) }
        set { store(newValue, "pomodoroChainsRest") }
    }

    var timerHotKey: HotKeySpec? {
        get { hotKey("timerHotKey", default: .timer) }
        set { storeHotKey(newValue, "timerHotKey") }
    }

    var weatherEnabled: Bool {
        get { flag("weatherEnabled", default: false) }
        set { store(newValue, "weatherEnabled") }
    }

    /// Когда показывать плашку с погодой.
    var weatherAlertMode: WeatherAlertMode {
        get { WeatherAlertMode(rawValue: defaults.string(forKey: "weatherAlertMode") ?? "") ?? .onChange }
        set { store(newValue.rawValue, "weatherAlertMode") }
    }

    /// Период для режима «по расписанию», в часах.
    var weatherPeriodHours: Int {
        get { defaults.object(forKey: "weatherPeriodHours") as? Int ?? 3 }
        set { store(newValue, "weatherPeriodHours") }
    }

    /// Откуда брать координаты. По умолчанию геопозиция — она точнее и сама
    /// следует за переездом. Но доступ к ней отдают не все, а погода нужна
    /// и им: город указывается руками, и тогда система про положение
    /// не спрашивается вовсе.
    // MARK: - Чашка кофе

    /// Показывать ли чашку в раскрытой панели.
    ///
    /// Единственная настройка, которая чашке осталась. Срок раньше выбирали
    /// здесь; теперь он выбирается нажатием по самой чашке — там же, где
    /// виден отсчёт и кнопка «Выключить». Настройка «по умолчанию предлагать
    /// столько-то» пережила появление живого выбора и стала лишней: место,
    /// где решение принимают, и место, где его подготавливают, разошлись
    /// по разным окнам, а решение одно.
    var caffeineEnabled: Bool {
        get { defaults.object(forKey: "caffeineEnabled") as? Bool ?? true }
        set { store(newValue, "caffeineEnabled") }
    }

    var autoCaffeineForAI: Bool {
        get { flag("autoCaffeineForAI", default: true) }
        set { store(newValue, "autoCaffeineForAI") }
    }

    var agentWorkNotices: Bool {
        get { flag("agentWorkNotices", default: true) }
        set { store(newValue, "agentWorkNotices") }
    }

    /// Через сколько минут удержание экрана снимается само. Ноль —
    /// не снимается вовсе.
    ///
    /// По умолчанию без ограничения: чашку включают осознанно и под конкретное
    /// дело, и приложение, само погасившее экран посреди этого дела, было бы
    /// хуже забытой включённой чашки. Кому нужен предохранитель — выбирает
    /// срок нажатием по чашке.
    ///
    /// Хранится по-прежнему: панель чашки помнит выбранный срок между
    /// запусками, иначе его пришлось бы задавать каждый раз заново.
    /// Бодрость не даёт Mac уснуть и при закрытой крышке (`LidSleep`):
    /// включение спросит пароль администратора. Выключено по умолчанию.
    var caffeineLidClosed: Bool {
        get { flag("caffeineLidClosed", default: false) }
        set { store(newValue, "caffeineLidClosed") }
    }


    // MARK: - Сколько держатся плашки событий

    /// Во сколько раз дольше обычного висят плашки. Ноль — «пока не уберу».
    ///
    /// Сроки у плашек короткие — от двух до девяти секунд, — и подобраны они
    /// под того, кто в этот момент смотрит на экран. Тому, кто читает медленнее,
    /// или тому, кто перевёл взгляд на секунду позже, девяти секунд на то,
    /// чтобы прочесть название встречи и попасть в «Подключиться», не хватает,
    /// а продлить их было нечем: таймер одноразовый и ни на что не смотрит.
    ///
    /// Убирается плашка в любом случае наведением на вырез — поэтому вариант
    /// «пока не уберу» не запирает её навсегда.
    var activityHold: Int {
        get { defaults.object(forKey: "activityHold") as? Int ?? 1 }
        set { store(newValue, "activityHold") }
    }

    // MARK: - Размер текста

    /// Размер текста в процентах от обычного.
    ///
    /// Своя настройка, а не системная, и это не самодеятельность: в macOS нет
    /// общесистемного размера текста, который читало бы приложение, — есть
    /// увеличение всего экрана, а оно к тексту отношения не имеет. Значит
    /// средство изменить размер обязано быть в самом приложении.
    ///
    /// Считается от ста: сто — как было.
    var textScale: Int {
        get { defaults.object(forKey: "textScale") as? Int ?? 100 }
        set { store(newValue, "textScale") }
    }

    /// Размеры на выбор. Двести — не для ровного счёта: столько требует
    /// критерий доступности от средства изменения размера текста.
    static let textScales = [100, 125, 150, 200]

    /// Во сколько раз растягивать. Ноль — «пока не уберу», единица —
    /// «как обычно». Десятка есть не для ровного счёта: столько требует
    /// критерий доступности от настройки, которая заменяет собой отсутствие
    /// предупреждения о том, что время вышло.
    static let activityHolds = [1, 3, 10, 0]

    // MARK: - Телесуфлер

    var teleprompterHotKey: HotKeySpec? {
        get { hotKey("teleprompterHotKey", default: .teleprompter) }
        set { storeHotKey(newValue, "teleprompterHotKey") }
    }

    /// Скорость автопрокрутки в точках в секунду.
    ///
    /// В точках, а не в «строках в минуту»: строки в телесуфлере разной
    /// высоты — заголовок вдвое выше обычной, — и счёт по строкам дёргал бы
    /// текст на каждом заголовке.
    var teleprompterSpeed: Int {
        get { defaults.object(forKey: "teleprompterSpeed") as? Int ?? 40 }
        set { store(newValue, "teleprompterSpeed") }
    }

    // MARK: - Заметки

    /// Заметки живут в панели модели и без неё: набрать и сохранить можно
    /// с выключенной Ollama. Поэтому выключатель свой, а не общий с Ollama.
    var notesEnabled: Bool {
        get { flag("notesEnabled", default: true) }
        set { store(newValue, "notesEnabled") }
    }

    var notesHotKey: HotKeySpec? {
        get { hotKey("notesHotKey", default: .notes) }
        set { storeHotKey(newValue, "notesHotKey") }
    }

    /// Выделенный текст сразу в заметки — ничего не открывая.
    ///
    /// Отдельно от `notesHotKey`, потому что это разные действия, а не одно
    /// с оговоркой: то открывает пустую заметку, чтобы её набрали, это
    /// записывает уже написанное чужой рукой и не показывает ничего, кроме
    /// подтверждения.
    var noteSelectionHotKey: HotKeySpec? {
        get { hotKey("noteSelectionHotKey", default: .noteSelection) }
        set { storeHotKey(newValue, "noteSelectionHotKey") }
    }

    /// Имя заметке придумывает модель.
    ///
    /// Отдельно от `ollamaEnabled`: модель может быть нужна для команд
    /// и вопросов, а тратить её на именование каждой заметки — нет.
    var notesTitleByModel: Bool {
        get { flag("notesTitleByModel", default: true) }
        set { store(newValue, "notesTitleByModel") }
    }

    // MARK: - Запись и расшифровка

    /// Запись разговора с расшифровкой в заметку.
    ///
    /// Выключена по умолчанию по той же причине, что и синхронизация
    /// с Obsidian: с выключенной настройкой приложение не просит доступа
    /// к звуку системы, не заводит отвода и ведёт себя ровно так же,
    /// как до появления этой работы.
    /// Сколько дней хранить записи в заметках. Ноль — бессрочно: удалять
    /// записи человека молча, пока он сам не выбрал срок, нельзя.
    var audioRetentionDays: Int {
        get { defaults.object(forKey: "audioRetentionDays") as? Int ?? 0 }
        set { store(newValue, "audioRetentionDays") }
    }

    var recordEnabled: Bool {
        get { flag("recordEnabled", default: false) }
        set { store(newValue, "recordEnabled") }
    }

    /// Начать и закончить аудиозаметку.
    var recordHotKey: HotKeySpec? {
        get { hotKey("recordHotKey", default: .record) }
        set { storeHotKey(newValue, "recordHotKey") }
    }

    /// Язык расшифровки. Пусто — язык интерфейса.
    ///
    /// Отдельно от языка интерфейса, потому что это разные вещи: интерфейс
    /// держат на родном языке, а встречи бывают на чужом, и расшифровывать
    /// английский разговор русской моделью бессмысленно.
    var transcribeLanguage: String {
        get { defaults.string(forKey: "transcribeLanguage") ?? "" }
        set { store(newValue, "transcribeLanguage") }
    }

    /// Язык, которым расшифровывать, с учётом умолчания.
    var transcribeLocale: Locale {
        transcribeLanguage.isEmpty
            ? Localization.shared.resolved.locale
            : Locale(identifier: transcribeLanguage)
    }

    // MARK: - Obsidian

    /// Синхронизация с хранилищем Obsidian.
    ///
    /// Выключена по умолчанию, и это не осторожность ради осторожности:
    /// Obsidian есть далеко не у всех, а с выключенной настройкой
    /// приложение не заводит ни слежения за папкой, ни таймера сверки
    /// и ведёт себя ровно так же, как до появления этой работы.
    var obsidianEnabled: Bool {
        get { flag("obsidianEnabled", default: false) }
        set { store(newValue, "obsidianEnabled") }
    }

    /// Путь к папке хранилища.
    ///
    /// Пусто по умолчанию и **никогда не угадывается**: стандартного места
    /// у Obsidian нет, одно хранилище лежит в «Документах», другое
    /// на внешнем диске, третье внутри iCloud. Папку называет человек.
    var obsidianVaultPath: String {
        get { defaults.string(forKey: "obsidianVaultPath") ?? "" }
        set { store(newValue.trimmingCharacters(in: .whitespacesAndNewlines), "obsidianVaultPath") }
    }

    /// Имя подпапки внутри хранилища, куда приложение кладёт свои заметки.
    /// Только её содержимое ходит в обе стороны.
    var obsidianFolder: String {
        get {
            let stored = (defaults.string(forKey: "obsidianFolder") ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return stored.isEmpty ? Vault.defaultFolder : stored
        }
        set { store(newValue.trimmingCharacters(in: .whitespacesAndNewlines), "obsidianFolder") }
    }

    /// Читать ли остальное хранилище — ради поиска, контекста модели и связей.
    var obsidianIndexVault: Bool {
        get { flag("obsidianIndexVault", default: true) }
        set { store(newValue, "obsidianIndexVault") }
    }

    /// Искать смысловые связи между заметками.
    var obsidianLinksEnabled: Bool {
        get { flag("obsidianLinksEnabled", default: false) }
        set { store(newValue, "obsidianLinksEnabled") }
    }

    /// Искать связи только у новых заметок.
    ///
    /// Включено по умолчанию, и это про уважение к чужому времени: у архива
    /// на пять тысяч заметок первый проход — это пять тысяч запросов
    /// к чат-модели, часы работы и разогретый вентилятор. Человек, который
    /// только что включил связи, такого не заказывал.
    ///
    /// Векторов это не касается: на них держится поиск по заметкам,
    /// и считаются они для всех. Вектор — один дешёвый запрос к маленькой
    /// модели, а связь — разговор с большой.
    var linksOnlyNew: Bool {
        get { flag("linksOnlyNew", default: true) }
        set { store(newValue, "linksOnlyNew") }
    }

    /// Граница «новизны»: заметки старше неё связями не трогаем.
    /// Пусто — связывать все.
    var linksSince: Date? {
        get { defaults.object(forKey: "linksSince") as? Date }
        set {
            guard let newValue else {
                objectWillChange.send()
                defaults.removeObject(forKey: "linksSince")
                return
            }
            store(newValue, "linksSince")
        }
    }

    /// Дописывать найденные связи в сами файлы хранилища.
    ///
    /// Отдельно от поиска связей и тоже выключено: одно дело показать связи
    /// в панели, другое — писать в личные файлы человека. Второе он
    /// разрешает отдельно.
    var obsidianLinksToFiles: Bool {
        get { flag("obsidianLinksToFiles", default: false) }
        set { store(newValue, "obsidianLinksToFiles") }
    }

    /// Модель, считающая векторы смысла. Хранится как `ModelRef`.
    ///
    /// Ключ общий, а не «обсидиановский»: по векторам теперь работает
    /// и поиск по заметкам, а не только связи. Прежнее имя ключа переезжает
    /// сюда в `migrateEmbedModel`.
    var embedModel: String {
        get {
            let stored = defaults.string(forKey: "embedModel") ?? ""
            return stored.isEmpty ? "ollama|" + RecommendedModel.embed : stored
        }
        set { store(newValue, "embedModel") }
    }

    /// «Найти в заметках» отбирает нужное по смыслу, а не грузит модели
    /// все заметки подряд.
    var notesVectorSearch: Bool {
        get { flag("notesVectorSearch", default: true) }
        set { store(newValue, "notesVectorSearch") }
    }

    /// Сколько заметок отдавать модели при векторном поиске.
    ///
    /// Штуками, а не символами: при отборе по смыслу важно **сколько**
    /// заметок подходит, а не сколько знаков в них влезло. Потолок символов
    /// остаётся сверху и режет уже отобранное.
    var notesVectorCount: Int {
        get {
            let stored = defaults.object(forKey: "notesVectorCount") as? Int ?? 6
            return max(2, min(20, stored))
        }
        set { store(max(2, min(20, newValue)), "notesVectorCount") }
    }

    /// Насколько близкими должны быть заметки, чтобы счесть их связанными.
    /// В сотых долях: 70 — это 0,70.
    var obsidianLinkThreshold: Int {
        get {
            let stored = defaults.object(forKey: "obsidianLinkThreshold") as? Int ?? 70
            return max(50, min(95, stored))
        }
        set { store(max(50, min(95, newValue)), "obsidianLinkThreshold") }
    }

    /// Переезд модели векторов с обсидианового ключа на общий.
    ///
    /// Старый ключ обязательно стирается: оставленный, он однажды переспорил
    /// бы новый — ровно так уже случалось с настройками провайдеров.
    func migrateEmbedModel() {
        guard defaults.string(forKey: "embedModel") == nil,
              let old = defaults.string(forKey: "obsidianEmbedModel"), !old.isEmpty
        else {
            defaults.removeObject(forKey: "obsidianEmbedModel")
            return
        }
        defaults.set(old, forKey: "embedModel")
        defaults.removeObject(forKey: "obsidianEmbedModel")
    }

    /// Когда сверка последний раз прошла успешно.
    var lastObsidianSync: Date? {
        get { defaults.object(forKey: "lastObsidianSync") as? Date }
        set {
            guard let newValue else {
                objectWillChange.send()
                defaults.removeObject(forKey: "lastObsidianSync")
                return
            }
            store(newValue, "lastObsidianSync")
        }
    }

    // MARK: - Голос

    var voiceEnabled: Bool {
        get { flag("voiceEnabled", default: true) }
        set { store(newValue, "voiceEnabled") }
    }

    /// Чем зовут обычный голосовой вопрос — модификатор, нажатый дважды.
    var voiceTrigger: VoiceTrigger {
        get { VoiceTrigger(rawValue: defaults.string(forKey: "voiceTrigger") ?? "") ?? .control }
        set { store(newValue.rawValue, "voiceTrigger") }
    }

    /// Язык распознавания. Пусто — язык интерфейса.
    ///
    /// Отдельно от языка интерфейса, потому что это разные вещи: интерфейс
    /// держат на одном языке, а говорить могут на другом, и заставлять
    /// человека переключать всё приложение ради одного вопроса незачем.
    /// Спросить голосом обычным сочетанием клавиш.
    ///
    /// В дополнение к модификатору, нажатому дважды, а не вместо него.
    /// Жест удобен тем, что не занимает буквы, но он же и капризен: двойное
    /// нажатие ловится по времени между нажатиями, а его человек выдерживает
    /// не всегда. Сочетание срабатывает без разговоров.
    ///
    /// По умолчанию не назначено: свободных букв в ⌃⌥ почти не осталось,
    /// и занимать одну из них за человека нельзя. Жест при этом работает
    /// из коробки, так что голос доступен и без этой настройки.
    var voiceHotKey: HotKeySpec? {
        get { hotKey("voiceHotKey", default: nil) }
        set { storeHotKey(newValue, "voiceHotKey") }
    }

    var voiceLanguage: Language? {
        get { Language(rawValue: defaults.string(forKey: "voiceLanguage") ?? "") }
        set { store(newValue?.rawValue ?? "", "voiceLanguage") }
    }

    /// Голос озвучки. Пусто — лучший из установленных для этого языка.
    var voiceIdentifier: String? {
        get {
            let stored = defaults.string(forKey: "voiceIdentifier") ?? ""
            return stored.isEmpty ? nil : stored
        }
        set { store(newValue ?? "", "voiceIdentifier") }
    }

    /// Скорость чтения ступенями от обычной, см. `SpeechSpeaker.rate(forStep:)`.
    var voiceRateStep: Int {
        get { defaults.object(forKey: "voiceRateStep") as? Int ?? 0 }
        set {
            let limit = SpeechSpeaker.rateSteps
            store(min(limit, max(-limit, newValue)), "voiceRateStep")
        }
    }

    /// Сколько тишины считается концом фразы, в десятых долях секунды.
    ///
    /// В десятых, а не дробным числом: `UserDefaults` дробные хранит, но
    /// в `Picker` их пришлось бы сравнивать на равенство — а это ровно тот
    /// случай, когда 1.5 не равно 1.5.
    var voiceSilenceTenths: Int {
        get { defaults.object(forKey: "voiceSilenceTenths") as? Int ?? 15 }
        set { store(max(5, min(40, newValue)), "voiceSilenceTenths") }
    }

    var voiceSilence: TimeInterval { TimeInterval(voiceSilenceTenths) / 10 }

    /// Слушать дальше, дочитав ответ.
    ///
    /// Включено: разговор голосом идёт кругами, как разговор с человеком, —
    /// уточнить сказанное можно не поднимая руки. Молчание в ответ гасит
    /// заход само, поэтому выключать это ради тишины не нужно; выключатель
    /// здесь для тех, кому микрофон, живущий лишнюю секунду, важнее удобства.
    var voiceKeepsListening: Bool {
        get { flag("voiceKeepsListening", default: true) }
        set { store(newValue, "voiceKeepsListening") }
    }

    /// Какой моделью отвечать голосу. Пустая строка — как в разговоре.
    ///
    /// По умолчанию самая лёгкая модель каталога: голосу скорость важнее,
    /// разбор — у `VoiceModel`. Не скачанная модель не подставляется,
    /// и голос тогда отвечает моделью разговора.
    var voiceModel: String {
        get { defaults.string(forKey: "voiceModel") ?? VoiceModel.defaultStored }
        set { store(newValue, "voiceModel") }
    }

    /// Сколько символов заметок уходит в контекст **голосового** вопроса.
    ///
    /// Свой потолок, меньше текстового, и это не мелочь. Ответа в тексте
    /// ждут глазами и терпят; голосового ждут ушами, и полминуты тишины
    /// человек читает как «не сработало». Контекст — главное, за что платят
    /// временем, поэтому у голоса он свой.
    var voiceNotesContextLimit: Int {
        get { defaults.object(forKey: "voiceNotesContextLimit") as? Int ?? 6_000 }
        set { store(max(1_000, newValue), "voiceNotesContextLimit") }
    }

    // MARK: - Сводка новостей

    var digestEnabled: Bool {
        get { flag("digestEnabled", default: false) }
        set { store(newValue, "digestEnabled") }
    }

    var digestTopics: [DigestTopic] {
        get { DigestTopics.load(from: defaults) }
        set {
            objectWillChange.send()
            DigestTopics.save(newValue, to: defaults)
        }
    }

    @discardableResult
    func addDigestTopic(_ title: String) -> Int {
        var all = digestTopics
        let id = DigestTopics.nextID(after: all)
        all.append(DigestTopic(id: id, title: title))
        digestTopics = all
        return id
    }

    /// Новое название — новые запросы: старые искали бы прежнюю тему.
    func updateDigestTopic(_ topic: DigestTopic) {
        var all = digestTopics
        guard let index = all.firstIndex(where: { $0.id == topic.id }) else { return }
        var updated = topic
        if updated.title != all[index].title { updated.queries = [] }
        all[index] = updated
        digestTopics = all
    }

    func removeDigestTopic(id: Int) {
        digestTopics = digestTopics.filter { $0.id != id }
    }

    var digestSchedule: DigestSchedule {
        get {
            guard let data = defaults.data(forKey: DigestSchedule.key),
                  let stored = try? JSONDecoder().decode(DigestSchedule.self, from: data)
            else { return DigestSchedule() }
            return stored
        }
        set {
            objectWillChange.send()
            defaults.set(try? JSONEncoder().encode(newValue), forKey: DigestSchedule.key)
        }
    }

    /// Модель сводки. Пустая строка — модель разговора.
    var digestModel: String {
        get { defaults.string(forKey: "digestModel") ?? "" }
        set { store(newValue, "digestModel") }
    }

    /// От какого времени считается расписание сводки. Пишется при удачной
    /// сборке и при первом включении — см. `DigestSchedule.anchor`.
    var lastDigestRun: Date? {
        get { defaults.object(forKey: "lastDigestRun") as? Date }
        set {
            guard let newValue else {
                objectWillChange.send()
                defaults.removeObject(forKey: "lastDigestRun")
                return
            }
            store(newValue, "lastDigestRun")
        }
    }

    // MARK: - Слежка за сайтами

    var feedsHotKey: HotKeySpec? {
        get { hotKey("feedsHotKey", default: .feeds) }
        set { storeHotKey(newValue, "feedsHotKey") }
    }

    var siteWatchEnabled: Bool {
        get { flag("siteWatchEnabled", default: false) }
        set { store(newValue, "siteWatchEnabled") }
    }

    var siteWatches: [SiteWatch] {
        get { SiteWatches.load(from: defaults) }
        set {
            objectWillChange.send()
            SiteWatches.save(newValue, to: defaults)
        }
    }

    @discardableResult
    func addSiteWatch(url: String, target: String) -> Int {
        var all = siteWatches
        let id = SiteWatches.nextID(after: all)
        all.append(SiteWatch(id: id, url: url, name: "", target: target))
        siteWatches = all
        return id
    }

    func updateSiteWatch(_ watch: SiteWatch) {
        var all = siteWatches
        guard let index = all.firstIndex(where: { $0.id == watch.id }) else { return }
        all[index] = watch
        siteWatches = all
    }

    func removeSiteWatch(id: Int) {
        siteWatches = siteWatches.filter { $0.id != id }
    }

    // MARK: - Погода

    var weatherSource: WeatherSource {
        get {
            let stored = WeatherSource(rawValue: defaults.string(forKey: "weatherSource") ?? "")
            // Город, выбранный до появления переключателя, сам себя объявляет:
            // раз он есть, значит его и выбирали.
            return stored ?? (weatherPlace == nil ? .location : .place)
        }
        set { store(newValue.rawValue, "weatherSource") }
    }

    var weatherPlace: WeatherPlace? {
        get {
            guard let data = defaults.data(forKey: "weatherPlace") else { return nil }
            return try? JSONDecoder().decode(WeatherPlace.self, from: data)
        }
        set {
            objectWillChange.send()
            defaults.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: "weatherPlace")
        }
    }

    // MARK: - Индикаторы конфиденциальности

    var privacyIndicatorsEnabled: Bool {
        get { flag("privacyIndicatorsEnabled", default: true) }
        set { store(newValue, "privacyIndicatorsEnabled") }
    }

    var audioRouteNotices: Bool {
        get { flag("audioRouteNotices", default: true) }
        set { store(newValue, "audioRouteNotices") }
    }

    var bluetoothBatteryNotices: Bool {
        get { flag("bluetoothBatteryNotices", default: true) }
        set { store(newValue, "bluetoothBatteryNotices") }
    }

    var vpnDisconnectNotices: Bool {
        get { flag("vpnDisconnectNotices", default: true) }
        set { store(newValue, "vpnDisconnectNotices") }
    }

    var externalDiskNotices: Bool {
        get { flag("externalDiskNotices", default: true) }
        set { store(newValue, "externalDiskNotices") }
    }

    // MARK: - Календарь

    /// Сочетание мини-календаря. Отдельно от `calendarEnabled`: выключенный
    /// календарь клавишу не занимает вовсе.
    var calendarHotKey: HotKeySpec? {
        get { hotKey("calendarHotKey", default: .calendar) }
        set { storeHotKey(newValue, "calendarHotKey") }
    }

    var calendarEnabled: Bool {
        get { flag("calendarEnabled", default: true) }
        set { store(newValue, "calendarEnabled") }
    }

    /// Каким показывать дела дня в мини-календаре: списком или шкалой
    /// времени. Переключается кнопкой в крыле самой панели, здесь — только
    /// хранение.
    ///
    /// По умолчанию список: шкала — новый вид панели, а не замена прежнему,
    /// и менять его тому, кто ничего не выбирал, не за что.
    var calendarDayView: CalendarDayView {
        get { CalendarDayView(rawValue: defaults.string(forKey: "calendarDayView") ?? "") ?? .list }
        set { store(newValue.rawValue, "calendarDayView") }
    }

    /// Какие заметки показывает список: все, из Trudaybook или свои.
    /// Выбор запоминается, как вид дня в календаре.
    var notesFilter: NoteFilter {
        get { NoteFilter(rawValue: defaults.string(forKey: "notesFilter") ?? "") ?? .all }
        set { store(newValue.rawValue, "notesFilter") }
    }

    /// Список заметок строками или плитками. По умолчанию строками —
    /// как было.
    var notesLayout: NotesLayout {
        get { NotesLayout(rawValue: defaults.string(forKey: "notesLayout") ?? "") ?? .list }
        set { store(newValue.rawValue, "notesLayout") }
    }

    var remindersEnabled: Bool {
        get { flag("remindersEnabled", default: true) }
        set { store(newValue, "remindersEnabled") }
    }

    var thingsEnabled: Bool {
        get { flag("thingsEnabled", default: false) }
        set { store(newValue, "thingsEnabled") }
    }

    /// За сколько минут до начала предупреждать. Ноль — в момент события.
    var eventLeadMinutes: Int {
        get { defaults.object(forKey: "eventLeadMinutes") as? Int ?? 5 }
        set { store(newValue, "eventLeadMinutes") }
    }

    /// Дополнительно напомнить в сам момент начала.
    var alertAtEventStart: Bool {
        get { flag("alertAtEventStart", default: true) }
        set { store(newValue, "alertAtEventStart") }
    }

    /// Показывать обратный отсчёт рядом с вырезом, пока встреча близко.
    var showCountdown: Bool {
        get { flag("showCountdown", default: true) }
        set { store(newValue, "showCountdown") }
    }

    /// За сколько минут до начала появляется обратный отсчёт.
    var countdownWindowMinutes: Int {
        get { defaults.object(forKey: "countdownWindowMinutes") as? Int ?? 15 }
        set { store(newValue, "countdownWindowMinutes") }
    }

    /// Пустой набор означает «все календари», в том числе те, что появятся
    /// в системе позже.
    var enabledCalendarIDs: Set<String> {
        get { Set(defaults.stringArray(forKey: "enabledCalendarIDs") ?? []) }
        set { store(Array(newValue), "enabledCalendarIDs") }
    }

    /// То же для списков напоминаний.
    var enabledReminderListIDs: Set<String> {
        get { Set(defaults.stringArray(forKey: "enabledReminderListIDs") ?? []) }
        set { store(Array(newValue), "enabledReminderListIDs") }
    }

    /// Включён ли конкретный источник. Пустой набор значит «все включены»,
    /// поэтому снятие первой галочки означает «выбрать все, кроме этого».
    func isSourceEnabled(_ id: String, in keyPath: ReferenceWritableKeyPath<Settings, Set<String>>, all: [String]) -> Bool {
        let selected = self[keyPath: keyPath]
        return selected.isEmpty || selected.contains(id)
    }

    func setSource(_ id: String, enabled: Bool, in keyPath: ReferenceWritableKeyPath<Settings, Set<String>>, all: [String]) {
        var selected = self[keyPath: keyPath]
        if selected.isEmpty { selected = Set(all) }
        if enabled { selected.insert(id) } else { selected.remove(id) }
        // Если отмечено всё, возвращаемся к пустому набору: тогда новые
        // календари появятся сами, без похода в настройки.
        self[keyPath: keyPath] = selected == Set(all) ? [] : selected
    }

    // MARK: - Энергосбережение

    /// Когда приложение отключает украшения и фоновую работу модели.
    ///
    /// По умолчанию — вслед за режимом энергосбережения macOS: человек,
    /// включивший его, уже сказал, что батарея важнее. Работа
    /// от аккумулятора сама по себе такого не говорит.
    var powerSavingMode: PowerSavingMode {
        get { PowerSavingMode(rawValue: defaults.string(forKey: "powerSavingMode") ?? "") ?? .lowPowerMode }
        set { store(newValue.rawValue, "powerSavingMode") }
    }

    // MARK: - Батарея

    var batteryEnabled: Bool {
        get { flag("batteryEnabled", default: true) }
        set { store(newValue, "batteryEnabled") }
    }

    var warnOnLowBattery: Bool {
        get { flag("warnOnLowBattery", default: true) }
        set { store(newValue, "warnOnLowBattery") }
    }

    var lowBatteryThreshold: Int {
        get { defaults.object(forKey: "lowBatteryThreshold") as? Int ?? 20 }
        set { store(newValue, "lowBatteryThreshold") }
    }

    // MARK: - Внутреннее

    /// Разобранные значения, хранимые в `UserDefaults` как JSON, — вместе
    /// с байтами, из которых они разобраны.
    private var decodedCache: [String: (data: Data?, value: Any)] = [:]

    /// Разобрать значение один раз, пока его байты в `UserDefaults` не менялись.
    ///
    /// Раскладку главного экрана и команды читает расчёт выреза — на каждом
    /// тике опроса мыши и для каждого окна. Разбор JSON на каждом чтении
    /// был двумя третями всей работы приложения в покое (`ENERGY.md`, О2).
    ///
    /// Ключ кэша — сами байты, а не сброс при записи: так подхватывается
    /// и запись мимо `Settings` — `defaults write` при отладке, миграция
    /// внутри `QuickCommands.load`. Сравнение байтов стоит доли того,
    /// что стоил разбор. Байты берутся после загрузки: миграция могла
    /// переписать значение, и кэш должен запомнить уже новое.
    private func decoded<T>(_ key: String, _ load: () -> T) -> T {
        let data = defaults.data(forKey: key)
        if let hit = decodedCache[key], hit.data == data, let value = hit.value as? T {
            return value
        }
        let value = load()
        decodedCache[key] = (defaults.data(forKey: key), value)
        return value
    }

    private func flag(_ key: String, default fallback: Bool) -> Bool {
        defaults.object(forKey: key) as? Bool ?? fallback
    }

    private func store(_ value: Any, _ key: String) {
        objectWillChange.send()
        defaults.set(value, forKey: key)
    }

    // MARK: Сочетания клавиш
    //
    // Отдельной парой методов, а не пятью одинаковыми телами get/set. Тела
    // писались копированием образца, и две из пяти пар потеряли при этом
    // `objectWillChange.send()`: поле записи сочетания в настройках
    // не перерисовывалось, пока перерисоваться не заставит что-нибудь
    // постороннее. Строку, которую так легко забыть, надо писать один раз.

    private func hotKey(_ key: String, default fallback: HotKeySpec?) -> HotKeySpec? {
        decoded(key) {
            guard let data = defaults.data(forKey: key) else { return fallback }
            return try? JSONDecoder().decode(HotKeySpec.self, from: data)
        }
    }

    private func storeHotKey(_ value: HotKeySpec?, _ key: String) {
        objectWillChange.send()
        defaults.set(value.flatMap { try? JSONEncoder().encode($0) }, forKey: key)
    }

    /// Принимать ли уведомления, присланные снаружи — скриптами и хуками.
    ///
    /// По умолчанию выключено. Это единственная дверь, через которую
    /// в вырез попадает чужое содержимое, и открывать её надо руками,
    /// понимая зачем: у того, кто пишет в папку, уже есть права человека,
    /// но спрашивать от его имени — отдельное решение.
    var inboxEnabled: Bool {
        get { flag("inboxEnabled", default: false) }
        set { store(newValue, "inboxEnabled") }
    }

    /// Показывать ли входящие звонки чужих приложений.
    ///
    /// Выключено по умолчанию и по другой причине: для этого нужен
    /// Универсальный доступ, и просить его у того, кто звонками
    /// не пользуется, незачем.
    var callsEnabled: Bool {
        get { flag("callsEnabled", default: false) }
        set { store(newValue, "callsEnabled") }
    }

    /// Связывает настройку с элементом управления SwiftUI.
    /// Вычисляемые свойства не дают проекции `$`, поэтому делаем вручную.
    func binding<Value>(_ keyPath: ReferenceWritableKeyPath<Settings, Value>) -> Binding<Value> {
        Binding(
            get: { self[keyPath: keyPath] },
            set: { self[keyPath: keyPath] = $0 }
        )
    }
}
