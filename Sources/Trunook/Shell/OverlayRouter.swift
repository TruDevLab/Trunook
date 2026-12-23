import TrunookXPC
import AppKit

/// Кто сейчас поверх выреза и по какому правилу он закроется.
///
/// Накладки занимают одно место: история буфера, разговор с моделью,
/// полка и меню функций рисуются в одном и том же прямоугольнике. Значит
/// открытие любой из них обязано закрывать предыдущую, и держать это правило
/// нужно в одном месте, а не в каждой кнопке.
final class OverlayRouter {
    private let state: NotchState
    private let host: NotchWindowHost

    /// Накладка сменилась. Побочные действия — вибрация, плашки, зона приёма
    /// файлов — остаются за контроллером: службы принадлежат ему.
    var onChange: ((NotchState.Overlay?) -> Void)?

    /// Накладку убрал ушедший курсор — не крестик, не клавиша, не открытие
    /// соседней. Отличать этот случай нужно потому, что он единственный
    /// означает «человек ушёл от выреза совсем», а не «закончил с этой
    /// панелью и остался».
    var onCursorExit: (() -> Void)?

    /// Накладка закрывается по уходу курсора, но только после того, как он
    /// в неё хоть раз зашёл: вызванная клавишей иначе схлопнулась бы сразу,
    /// ведь курсор в этот момент где угодно.
    private var cursorEntered = false

    init(state: NotchState, host: NotchWindowHost) {
        self.state = state
        self.host = host
    }

    var current: NotchState.Overlay? { state.overlay }

    /// Единая точка смены накладки.
    func set(_ overlay: NotchState.Overlay?) {
        guard state.overlay != overlay else { return }
        state.overlay = overlay
        cursorEntered = false
        DebugLog.write("накладка: \(overlay.map(Self.name(of:)) ?? "закрыта")")
        onChange?(overlay)
    }

    /// Клавишей накладку и открывают, и убирают тем же сочетанием.
    func toggle(_ overlay: NotchState.Overlay) {
        set(state.overlay == overlay ? nil : overlay)
    }

    func close() {
        set(nil)
    }

    /// Нажатие мимо накладки или Esc.
    ///
    /// Не всякая накладка этому поддаётся: телесуфлер держат открытым, пока
    /// работают в чужом окне, и нажатие мимо для него — обычная работа,
    /// а не «я закончил». Правило живёт в самой накладке.
    func dismiss() {
        guard state.overlay?.closesOnClickOutside == true else { return }
        set(nil)
    }

    /// Курсор зашёл в накладку и вышел — закрываем.
    func updateHover(at location: CGPoint) {
        // Не всякая накладка закрывается уходом курсора: с полкой и ответом
        // модели работают руками, и курсор заведомо уходит за их границы.
        // Правило живёт в самой накладке — см. `closesOnCursorExit`.
        //
        // Щелчок мимо ловит глобальный монитор нажатий: он срабатывает только
        // на события, ушедшие в чужое приложение, то есть ровно на «мимо».
        guard state.overlay?.closesOnCursorExit == true else { return }
        // Пока шкалу таймера тянут, панель не закрывается ничем.
        //
        // Пятнадцать минут по шкале — это почти двести точек хода, и рука
        // за них выходит за края панели раньше, чем добирается до нужного
        // деления. Панель, закрывшаяся посреди жеста, выглядит поломкой:
        // человек ведёт руку, а всё пропадает.
        //
        // Правило накладки при этом остаётся прежним — отпустил, ушёл
        // курсором, закрылось.
        //
        // Отпускание проверяется состоянием кнопки мыши, а не только концом
        // жеста: `DragGesture` о своём конце не сообщает, если кнопку
        // отпустили за пределами окна, — и накладка осталась бы открытой
        // навсегда. Опрос здесь и так идёт десять раз в секунду.
        if TimerDialGrip.shared.isHeld {
            guard NSEvent.pressedMouseButtons == 0 else { return }
            TimerDialGrip.shared.end()
        }

        if rect.contains(location) {
            cursorEntered = true
        } else if cursorEntered {
            set(nil)
            onCursorExit?()
        }
    }

    /// Прямоугольник накладки в координатах экрана. Размер берётся тем же
    /// расчётом, что и зона нажатий, — иначе они разойдутся.
    private var rect: CGRect {
        guard state.overlay != nil, let size = host.currentContentSize else { return .zero }
        return host.topAlignedRect(size: size)
    }

    static func name(of overlay: NotchState.Overlay) -> String {
        switch overlay {
        case .clipboard: return "история буфера"
        case .assistant: return "ответ модели"
        case .shelf: return "полка"
        case .timer: return "таймер"
        case .monitor: return "нагрузка"
        case .privacy: return "активность устройств"
        case .teleprompter: return "телесуфлер"
        case .caffeine: return "бодрость"
        case .keyboardLock: return "блокировка клавиатуры"
        case .water: return "вода"
        case .notes: return "список заметок"
        case .calendar: return "календарь"
        case .eventEditor: return "правка события"
        case .feeds: return "сводки"
        case .windowSnap: return "раскладка окна"
        case .letter: return "превью письма"
        case .windowSwitcher: return "переключатель окон"
        }
    }
}
