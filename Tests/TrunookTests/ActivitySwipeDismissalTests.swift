import AppKit
import Foundation
import Testing
@testable import Trunook

@Suite("Смахивание уведомлений")
struct ActivitySwipeDismissalTests {
    private let first = UUID()
    private let second = UUID()
    private let start = Date(timeIntervalSince1970: 100)

    @Test("Вверх закрывает плашку при обеих настройках направления прокрутки")
    func direction() {
        for inverted in [true, false] {
            var gesture = ActivitySwipeDismissal()
            let dy: CGFloat = inverted ? -15 : 15
            #expect(gesture.update(activityID: first, deltaX: 1, deltaY: 0, inverted: inverted,
                                   precise: true, phase: .began, momentum: [], now: start) == .consume)
            #expect(gesture.update(activityID: first, deltaX: 0, deltaY: dy, inverted: inverted,
                                   precise: true, phase: .changed, momentum: [], now: start) == .consume)
            #expect(gesture.update(activityID: first, deltaX: 0, deltaY: dy, inverted: inverted,
                                   precise: true, phase: .changed, momentum: [], now: start) == .dismiss(first))
        }
    }

    @Test("Горизонтальный свайп не превращается в закрытие, движение вниз не закрывает плашку")
    func otherDirections() {
        var horizontal = ActivitySwipeDismissal()
        #expect(horizontal.update(activityID: first, deltaX: -10, deltaY: -1, inverted: true,
                                  precise: true, phase: .began, momentum: [], now: start) == .passThrough)
        #expect(horizontal.update(activityID: first, deltaX: -1, deltaY: -50, inverted: true,
                                  precise: true, phase: .changed, momentum: [], now: start) == .passThrough)
        var down = ActivitySwipeDismissal()
        #expect(down.update(activityID: first, deltaX: 0, deltaY: 100, inverted: true,
                            precise: true, phase: .began, momentum: [], now: start) == .consume)
        #expect(down.update(activityID: first, deltaX: 0, deltaY: 100, inverted: true,
                            precise: true, phase: .changed, momentum: [], now: start) == .consume)
    }

    @Test("Инерция и продолжение одного свайпа не закрывают следующую плашку")
    func oneDismissal() {
        var gesture = ActivitySwipeDismissal()
        #expect(gesture.update(activityID: first, deltaX: 0, deltaY: -35, inverted: true,
                               precise: true, phase: .began, momentum: [], now: start) == .dismiss(first))
        #expect(gesture.update(activityID: second, deltaX: 0, deltaY: -60, inverted: true,
                               precise: true, phase: .changed, momentum: [], now: start.addingTimeInterval(1)) == .consume)
        #expect(gesture.update(activityID: second, deltaX: 0, deltaY: 0, inverted: true,
                               precise: true, phase: .ended, momentum: [], now: start) == .consume)
        #expect(gesture.update(activityID: second, deltaX: 0, deltaY: -50, inverted: true,
                               precise: true, phase: [], momentum: .changed, now: start) == .consume)
        #expect(gesture.update(activityID: second, deltaX: 0, deltaY: -35, inverted: true,
                               precise: true, phase: .began, momentum: [], now: start) == .dismiss(second))
    }

    @Test("Колесо мыши и жест, начавшийся вне плашки, остаются обычной прокруткой")
    func scope() {
        var gesture = ActivitySwipeDismissal()
        #expect(gesture.update(activityID: first, deltaX: 0, deltaY: -50, inverted: true,
                               precise: false, phase: [], momentum: [], now: start) == .passThrough)
        #expect(gesture.update(activityID: nil, deltaX: 0, deltaY: -10, inverted: true,
                               precise: true, phase: .began, momentum: [], now: start) == .passThrough)
        #expect(gesture.update(activityID: first, deltaX: 0, deltaY: -35, inverted: true,
                               precise: true, phase: .changed, momentum: [], now: start) == .passThrough)
    }

    @Test("Отмена, смена события и два незаконченных жеста не закрывают плашку")
    func staleGesture() {
        var gesture = ActivitySwipeDismissal()
        #expect(gesture.update(activityID: first, deltaX: 0, deltaY: -20, inverted: true,
                               precise: true, phase: .began, momentum: [], now: start) == .consume)
        #expect(gesture.update(activityID: second, deltaX: 0, deltaY: -20, inverted: true,
                               precise: true, phase: .changed, momentum: [], now: start) == .consume)
        #expect(gesture.update(activityID: second, deltaX: 0, deltaY: 0, inverted: true,
                               precise: true, phase: .cancelled, momentum: [], now: start) == .consume)
        #expect(gesture.update(activityID: second, deltaX: 0, deltaY: -20, inverted: true,
                               precise: true, phase: [], momentum: [], now: start) == .consume)
        #expect(gesture.update(activityID: second, deltaX: 0, deltaY: -20, inverted: true,
                               precise: true, phase: [], momentum: [], now: start.addingTimeInterval(0.5)) == .consume)
    }
}
