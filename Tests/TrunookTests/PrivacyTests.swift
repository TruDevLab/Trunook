import CoreAudio
import Foundation
import Testing
@testable import Trunook

@Suite("Индикаторы активности устройств")
struct PrivacyTests {
    private let metrics = NotchMetrics(notchWidth: 185, notchHeight: 32)

    @Test("Активное устройство расширяет чёлку только по горизонтали")
    func expands() {
        let usage = PrivacyUsage(kind: .microphone, since: .now, owners: [])
        let quiet = NotchInputs().resolve()
        let active = NotchInputs(privacy: [usage]).resolve()
        #expect(quiet.presentation == .collapsed)
        #expect(active.presentation == .chip)
        #expect(active.size(metrics: metrics).height == metrics.notchHeight)
        #expect(active.size(metrics: metrics).width == PrivacyChipView.width(metrics: metrics))
    }

    @Test("Приватность не меняет размеры обычных панелей и компактных полосок")
    func coexists() {
        let usages = PrivacyKind.allCases.map { PrivacyUsage(kind: $0, since: .now, owners: []) }
        let meeting = CalendarItem(id: "1", title: "Встреча", start: .now, end: nil,
                                   isAllDay: false, source: .event, link: nil, colorComponents: nil)
        for inputs in [NotchInputs(activity: Activity(kind: .trackChanged)),
                       NotchInputs(isHovered: true), NotchInputs(voicePhase: .listening),
                       NotchInputs(isPinnedOpen: true), NotchInputs(chip: meeting),
                       NotchInputs(timerChip: TimerChip(symbol: "timer", showsHours: false)),
                       NotchInputs(recordingChip: RecordingChip(isRecording: true, showsHours: false)),
                       NotchInputs(caffeineChip: CaffeineChip(showsHours: false, isEndless: true)),
                       NotchInputs(feedChip: FeedChip(digest: true, sites: false))] {
            let base = inputs.resolve().size(metrics: metrics)
            var active = inputs
            active.privacy = usages
            let snapshot = active.resolve()
            #expect(snapshot.presentation == inputs.resolve().presentation)
            #expect(snapshot.size(metrics: metrics) == base)
            #expect(snapshot.size(metrics: metrics).width <= metrics.windowSize.width)
        }
    }

    @Test("Накладки сохраняют свою геометрию, на зеркальном экране и экране блокировки сведения скрыты")
    func overlays() {
        let usage = PrivacyUsage(kind: .screen, since: .now, owners: [])
        let normal = NotchInputs(overlay: .shelf, shelfCount: 6)
        var active = normal
        active.privacy = [usage]
        #expect(active.resolve().size(metrics: metrics) == normal.resolve().size(metrics: metrics))
        #expect(active.lockScreen().privacy.isEmpty)
        #expect(NotchInputs(privacy: [usage]).passive().resolve().presentation == .collapsed)
    }

    @Test("Время начала сохраняется при смене владельца и сбрасывается после окончания")
    func duration() {
        let first = Date(timeIntervalSince1970: 100)
        let second = first.addingTimeInterval(10)
        let initial = PrivacyMonitor.merge(previous: [], sample: [.microphone: []], now: first)
        let owner = PrivacyOwner(pid: 7, name: "Test")
        let updated = PrivacyMonitor.merge(previous: initial, sample: [.microphone: [owner], .camera: []], now: second)
        #expect(updated.first?.since == first)
        #expect(updated.first?.owners == [owner])
        #expect(updated.last?.since == second)
        let ended = PrivacyMonitor.merge(previous: updated, sample: [:], now: second)
        #expect(ended.isEmpty)
        #expect(PrivacyMonitor.merge(previous: ended, sample: [.microphone: []], now: second).first?.since == second)
    }

    @Test("Статический пункт повтора экрана не означает активный захват")
    func staticControls() {
        let items: [PrivacySensors.StatusItem] = [
            .init(identifier: "ScreenMirroring", labels: ["Повтор экрана"]),
            .init(identifier: "Screenshot", labels: ["Снимок экрана"]),
            .init(identifier: "ScreenRecordingSettings", labels: ["Разрешить запись экрана"]),
        ]
        #expect(items.allSatisfy { $0.activeKinds.isEmpty })
    }

    @Test("Активный аудиопроцесс с динамиками или пустым маршрутом не захватывает микрофон")
    func physicalMicrophoneInput() {
        // CoreSpeech при воспроизведении музыки перечислял в input
        // встроенные динамики без входных потоков и неизвестное устройство.
        #expect(!PrivacySensors.isPhysicalInputDevice(10, transport: kAudioDeviceTransportTypeBuiltIn, streams: []))
        #expect(!PrivacySensors.isPhysicalInputDevice(kAudioObjectUnknown, transport: nil, streams: nil))
        #expect(!PrivacySensors.isPhysicalInputDevice(11, transport: kAudioDeviceTransportTypeBuiltIn, streams: [kAudioObjectUnknown]))
        #expect(!PrivacySensors.isPhysicalInputDevice(12, transport: kAudioDeviceTransportTypeVirtual, streams: [20]))
        #expect(!PrivacySensors.isPhysicalInputDevice(13, transport: kAudioDeviceTransportTypeBuiltIn, streams: nil))
        #expect(PrivacySensors.isPhysicalInputDevice(14, transport: kAudioDeviceTransportTypeBuiltIn, streams: [21]))
        #expect(PrivacySensors.isPhysicalInputDevice(15, transport: kAudioDeviceTransportTypeUSB, streams: [22]))
    }

    @Test("Действительная запись экрана и звука распознаются отдельно")
    func screenAndAudio() {
        #expect(PrivacySensors.StatusItem(identifier: "AudioVideoModule", labels: ["Screen Recording"]).activeKinds == [.screen])
        #expect(PrivacySensors.StatusItem(identifier: "", labels: ["Остановить запись экрана"]).activeKinds == [.screen])
        #expect(PrivacySensors.StatusItem(identifier: "", labels: ["正在共享屏幕"]).activeKinds == [.screen])
        #expect(PrivacySensors.StatusItem(identifier: "", labels: ["System audio is being recorded"]).activeKinds == [.systemAudio])
        #expect(PrivacySensors.StatusItem(identifier: "", labels: ["Microphone in use", "Camera in use"]).activeKinds == [.microphone, .camera])
    }
    @Test("Состояние захвата из событий Пункта управления, включая одновременное использование устройств")
    func controlCenterActivity() throws {
        let start = "Activity icon changed to sharingContent; sharePlaySession=false faceTimeSharingContent=false faceTimeScreenSharing=false remoteControlActive=false anyAppSharingContent=true anyAppCamera=true anyAppMic=true apps=org.example.call,org.example.share"
        let active = try #require(PrivacySystemActivity.parse(start))
        #expect(active.activeKinds == [.microphone, .camera, .screen])
        #expect(active.bundleIDs == ["org.example.call", "org.example.share"])
        let update = try #require(active.updatingBundles(from: "Application bundle IDs changed; activity=org.example.call displayable=org.example.call all=org.example.call,org.example.share"))
        #expect(update.bundleIDs == ["org.example.call"])
        let stop = "Activity icon changed to camera; sharePlaySession=false faceTimeSharingContent=false faceTimeScreenSharing=false remoteControlActive=false anyAppSharingContent=false anyAppCamera=true anyAppMic=true apps=org.example.call"
        let before = try #require(PrivacySystemActivity.parse(stop))
        #expect(before.activeKinds == [.microphone, .camera])
        #expect(active.newActivityCandidate(after: before)?.0 == .screen)
        #expect(active.newActivityCandidate(after: before)?.1 == "org.example.share")
        #expect(before.newActivityCandidate(after: active) == nil)
        #expect(PrivacySystemActivity.parse("Activity icon changed to sharingContent") == nil)
        // Наблюдавшееся завершение Телемоста: отдельного события смены значка нет.
        let ended = try #require(before.updatingBundles(from: "Application bundle IDs changed; activity= displayable= all="))
        #expect(ended.activeKinds.isEmpty)
        #expect(ended.bundleIDs.isEmpty)
        let screenEnded = try #require(active.updatingBundles(from: "Application bundle IDs changed; activity= displayable= all=org.example.share"))
        #expect(screenEnded.activeKinds.isEmpty)
    }

    @Test("Одна точка занимает одинаковую ширину при любом числе датчиков")
    func oneDot() {
        let usages = PrivacyKind.allCases.map { PrivacyUsage(kind: $0, since: .now, owners: []) }
        let one = NotchInputs(privacy: Array(usages.prefix(1))).resolve().size(metrics: metrics)
        let all = NotchInputs(privacy: usages).resolve().size(metrics: metrics)
        #expect(one == all)
        #expect(all.width == metrics.notchWidth + 2 * PrivacyChipView.sideWidth)
    }
}
