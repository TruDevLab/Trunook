import AppKit

/// Вертикальный свайп принадлежит той плашке, над которой начался. Смена
/// плашки, горизонтальный жест и инерция не могут закрыть следующее событие.
struct ActivitySwipeDismissal {
    enum Decision: Equatable {
        case passThrough
        case consume
        case dismiss(UUID)
    }

    private enum Axis { case horizontal, vertical }
    private static let threshold: CGFloat = 28
    private static let idleTimeout: TimeInterval = 0.25
    private var target: UUID?
    private var axis: Axis?
    private var isTracking = false
    private var committed = false
    private var distance: CGFloat = 0
    private var initialX: CGFloat = 0
    private var initialY: CGFloat = 0
    private var lastEventAt = Date.distantPast

    mutating func update(
        activityID: UUID?, deltaX: CGFloat, deltaY: CGFloat, inverted: Bool,
        precise: Bool, phase: NSEvent.Phase, momentum: NSEvent.Phase, now: Date
    ) -> Decision {
        guard precise else { return .passThrough }
        if !momentum.isEmpty {
            return axis == .vertical ? .consume : .passThrough
        }
        // Трекпад сообщает начало и конец. Для устройств без фаз границу
        // жеста определяем по паузе, не суммируя два отдельных движения.
        if phase.contains(.began) || phase.contains(.mayBegin) || !isTracking
            || phase.isEmpty && now.timeIntervalSince(lastEventAt) >= Self.idleTimeout {
            target = activityID
            axis = nil
            committed = false
            distance = 0
            initialX = 0
            initialY = 0
            isTracking = true
        }
        lastEventAt = now
        if phase.contains(.ended) || phase.contains(.cancelled) {
            isTracking = false
            return axis == .vertical ? .consume : .passThrough
        }
        guard let target else { return .passThrough }
        var verticalDelta = deltaY
        if axis == nil {
            // Сначала даём пальцам пройти несколько точек, чтобы мелкий
            // горизонтальный шум не помешал уверенно смахнуть плашку вверх.
            initialX += deltaX
            initialY += deltaY
            guard max(abs(initialX), abs(initialY)) >= 3 else { return .consume }
            axis = abs(initialX) > abs(initialY) ? .horizontal : .vertical
            verticalDelta = initialY
        }
        guard axis == .vertical else { return .passThrough }
        if activityID != target { committed = true }
        guard !committed else { return .consume }

        // Направление движения пальцев, независимо от настройки прокрутки.
        let upward = inverted ? -verticalDelta : verticalDelta
        distance = max(0, distance + upward)
        guard distance >= Self.threshold else { return .consume }
        committed = true
        return .dismiss(target)
    }
}
