import AppKit
import AVFoundation
import CoreAudio
import CoreMediaIO
import ApplicationServices
import TrunookXPC

/// Только показ фактического использования устройств. Ни одного захвата аудио,
/// камеры или экрана, ни запросов разрешений на их захват.
enum PrivacyKind: String, CaseIterable, Identifiable {
    case microphone, camera, screen, systemAudio, unresolved

    var id: String { rawValue }

    var title: String {
        switch self {
        case .microphone: return t("Микрофон используется")
        case .camera: return t("Камера используется")
        case .screen: return t("Захват экрана")
        case .systemAudio: return t("Захват системного звука")
        case .unresolved: return t("Активность аудио и видео")
        }
    }

    var settingsAnchor: String {
        switch self {
        case .microphone: return "Privacy_Microphone"
        case .camera: return "Privacy_Camera"
        case .screen, .systemAudio, .unresolved: return "Privacy_ScreenCapture"
        }
    }
}

struct PrivacyOwner: Equatable, Identifiable {
    let pid: pid_t
    let name: String
    var id: pid_t { pid }
}

struct PrivacyUsage: Equatable, Identifiable {
    let kind: PrivacyKind
    let since: Date
    let owners: [PrivacyOwner]
    var suggestedOwners: [PrivacyOwner] = []
    var id: PrivacyKind { kind }
}

final class PrivacyMonitor: ObservableObject {
    @Published private(set) var usages: [PrivacyUsage] = []
    @Published private(set) var systemApps: [PrivacyOwner] = []
    private let settings: Settings
    private let systemLog = PrivacySystemLog()
    private let queue = DispatchQueue(label: "com.trunook.privacy", qos: .utility)
    private var timer: PowerAwareTimer?
    private var generation = 0
    private var scanning = false
    private var debugUntil: Date?
    private var missed: Set<PrivacyKind> = []
    private var previousSystem: PrivacySystemActivity?
    private var suggested: [PrivacyKind: [PrivacyOwner]] = [:]
    var localMicrophoneActive: (() -> Bool)?

    init(settings: Settings = .shared) { self.settings = settings }

    func start() {
        guard timer == nil else { return }
        generation += 1
        refresh()
        timer = PowerAwareTimer(every: 2, whenSaving: 3) { [weak self] in self?.refresh() }
    }

    func stop() {
        generation += 1
        timer?.invalidate()
        timer = nil
        systemLog.stop()
        systemApps = []
        previousSystem = nil
        suggested.removeAll()
        debugUntil = nil
        missed.removeAll()
        if !usages.isEmpty { usages = [] }
    }

    func refresh() {
        guard settings.privacyIndicatorsEnabled else {
            systemLog.stop()
            previousSystem = nil
            suggested.removeAll()
            if !systemApps.isEmpty { systemApps = [] }
            missed.removeAll()
            if !usages.isEmpty { usages = [] }
            return
        }
        systemLog.ensureRunning()
        if let until = debugUntil, until > Date() { return }
        if debugUntil != nil { missed = Set(usages.map(\.kind)) }
        debugUntil = nil
        guard !scanning else { return }
        scanning = true
        let current = generation
        queue.async { [weak self] in
            let system = self?.systemLog.current
            let sample = PrivacySensors.sample(system: system)
            let apps = system?.apps ?? []
            DispatchQueue.main.async {
                guard let self else { return }
                self.scanning = false
                guard self.generation == current, self.timer != nil,
                      self.settings.privacyIndicatorsEnabled, self.debugUntil == nil else { return }
                var confirmed = sample
                if self.localMicrophoneActive?() == true, confirmed[.microphone] == nil {
                    confirmed[.microphone] = [PrivacyOwner(pid: ProcessInfo.processInfo.processIdentifier, name: "Trunook")]
                }
                if apps != self.systemApps { self.systemApps = apps }
                self.updateCandidates(system, activeApps: apps)
                self.apply(confirmed)
            }
        }
    }

    private func apply(_ sample: [PrivacyKind: [PrivacyOwner]]) {
        // Один пропущенный ответ драйвера или Пункта управления не гасит
        // значок посреди разговора. Второй подряд означает завершение.
        var stable = sample
        for usage in usages where sample[usage.kind] == nil && !missed.contains(usage.kind) {
            stable[usage.kind] = usage.owners
        }
        missed = Set(usages.map(\.kind)).subtracting(sample.keys)
        var updated = Self.merge(previous: usages, sample: stable, now: Date())
        for index in updated.indices where updated[index].owners.isEmpty {
            updated[index].suggestedOwners = suggested[updated[index].kind] ?? []
        }
        guard updated != usages else { return }
        let before = Set(usages.map(\.kind))
        let after = Set(updated.map(\.kind))
        if before != after {
            DebugLog.write("индикаторы: активны \(updated.map { $0.kind.rawValue })")
        }
        usages = updated
    }

    private func updateCandidates(_ system: PrivacySystemActivity?, activeApps: [PrivacyOwner]) {
        guard previousSystem != system else { return }
        defer { previousSystem = system }
        suggested.removeAll()
        guard let system, let previousSystem,
              let (kind, bundle) = system.newActivityCandidate(after: previousSystem) else { return }
        if let app = PrivacySystemActivity.owner(for: bundle) { suggested[kind] = [app] }
        for usage in usages where previousSystem.activeKinds.contains(usage.kind) {
            let owners = usage.owners.filter { activeApps.contains($0) }
            if !owners.isEmpty { suggested[usage.kind] = owners }
        }
    }

    /// Отсчёт начинается с первого фактически наблюдавшегося срабатывания.
    /// При смене приложения той же категории отсчёт сохраняется.
    static func merge(previous: [PrivacyUsage], sample: [PrivacyKind: [PrivacyOwner]], now: Date) -> [PrivacyUsage] {
        PrivacyKind.allCases.compactMap { kind in
            guard let owners = sample[kind] else { return nil }
            let since = previous.first { $0.kind == kind }?.since ?? now
            return PrivacyUsage(kind: kind, since: since, owners: owners)
        }
    }

    /// Только для отладки вёрстки. Опрос реальных устройств возобновится сам.
    func debugShow() {
        debugUntil = Date().addingTimeInterval(10)
        missed.removeAll()
        suggested.removeAll()
        previousSystem = nil
        apply([.microphone: [], .camera: [], .screen: [], .systemAudio: []])
    }

    func debugProbe() {
        queue.async { [weak self] in
            let system = self?.systemLog.current
            let sample = PrivacySensors.sample(system: system)
            DebugLog.write("индикаторы: проба — \(sample.keys.map(\.rawValue).sorted()), системное состояние \(String(describing: system?.activeKinds)), владельцы \(sample.mapValues { $0.map(\.name) })")
            PrivacySensors.dumpSystemItems()
        }
    }

    func showSystemDetails() {
        queue.async {
            let opened = PrivacySensors.openSystemDetails()
            if !opened {
                DispatchQueue.main.async { Self.openSettings(for: .screen) }
            }
        }
    }

    static func openSettings(for kind: PrivacyKind) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(kind.settingsAnchor)") {
            NSWorkspace.shared.open(url)
        }
    }

    static func openOwner(_ owner: PrivacyOwner) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: owner.pid),
              !app.isTerminated, app.localizedName == owner.name else { return false }
        return app.activate(options: [])
    }
}

/// Системные запросы выполняются в очереди наблюдателя. CoreAudio и CoreMediaIO
/// дают состояние ввода, не его содержимое. Для экрана читается системный
/// индикатор в строке меню: глобального публичного API активности чужих SCStream нет.
enum PrivacySensors {
    static func sample(system: PrivacySystemActivity? = nil) -> [PrivacyKind: [PrivacyOwner]] {
        var result: [PrivacyKind: [PrivacyOwner]] = [:]
        if let microphones = runningMicrophones() {
            if microphones.active { result[.microphone] = microphones.owners }
        } else if AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified
        ).devices.contains(where: \.isInUseByAnotherApplication) {
            result[.microphone] = []
        }
        let camera = cameraUsage()
        if camera.active { result[.camera] = camera.owners }
        if let system {
            let apps = system.apps
            for kind in system.activeKinds {
                if result[kind] == nil || result[kind]?.isEmpty == true {
                    // Полный список приложений известен системе, но не
                    // распределение ресурсов между ними. Один процесс можно
                    // отнести ко всем активным ресурсам однозначно.
                    result[kind] = system.bundleIDs.count == 1 || system.activeKinds == [kind] ? apps : []
                }
            }
        }
        let items = systemItems()
        for item in items {
            for kind in item.activeKinds where result[kind] == nil { result[kind] = [] }
        }
        // Общий пункт аудио/видео не опровергает явное завершение активности.
        if result.isEmpty, system?.activeKinds.isEmpty != true,
           items.contains(where: \.isAVModule) { result[.unresolved] = [] }
        return result
    }

    private static func audioIDs(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                                 scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID]? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr else { return nil }
        guard size > 0 else { return [] }
        guard Int(size).isMultiple(of: MemoryLayout<AudioObjectID>.size) else { return nil }
        var values = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        let status = values.withUnsafeMutableBytes { raw in
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, raw.baseAddress!)
        }
        guard status == noErr else { return nil }
        return Array(values.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    private static func audioValue(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private static func runningMicrophones() -> (active: Bool, owners: [PrivacyOwner])? {
        guard #available(macOS 14.2, *),
              let processes = audioIDs(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList)
        else { return nil }
        var active = false
        var owners: [PrivacyOwner] = []
        for process in processes {
            guard audioValue(process, kAudioProcessPropertyIsRunningInput) == 1 else { continue }
            // Даже при IsRunningInput CoreAudio может перечислить динамики
            // или неизвестное устройство (например, CoreSpeech при музыке).
            // Нужен действительно используемый физический входной поток.
            guard let devices = audioIDs(process, kAudioProcessPropertyDevices, scope: kAudioObjectPropertyScopeInput),
                  devices.contains(where: microphoneDevice) else { continue }
            active = true
            guard let raw = audioValue(process, kAudioProcessPropertyPID),
                  let app = NSRunningApplication(processIdentifier: pid_t(bitPattern: raw)),
                  let name = app.localizedName else { continue }
            let owner = PrivacyOwner(pid: app.processIdentifier, name: name)
            if !owners.contains(owner) { owners.append(owner) }
        }
        return (active, owners.sorted { $0.pid < $1.pid })
    }

    private static func microphoneDevice(_ device: AudioObjectID) -> Bool {
        guard device != kAudioObjectUnknown,
              let transport = audioValue(device, kAudioDevicePropertyTransportType),
              let streams = audioIDs(device, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput),
              streams.contains(where: { $0 != kAudioObjectUnknown }) else { return false }
        if transport == kAudioDeviceTransportTypeAggregate {
            let children = audioIDs(device, kAudioAggregateDevicePropertyActiveSubDeviceList) ?? []
            return children.contains { child in
                isPhysicalInputDevice(
                    child, transport: audioValue(child, kAudioDevicePropertyTransportType),
                    streams: audioIDs(child, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput)
                )
            }
        }
        return isPhysicalInputDevice(device, transport: transport, streams: streams)
    }

    static func isPhysicalInputDevice(_ device: AudioObjectID, transport: UInt32?, streams: [AudioObjectID]?) -> Bool {
        guard device != kAudioObjectUnknown, let transport,
              transport != kAudioDeviceTransportTypeVirtual,
              transport != kAudioDeviceTransportTypeAggregate else { return false }
        return streams?.contains(where: { $0 != kAudioObjectUnknown }) == true
    }

    private static func cameraUsage() -> (active: Bool, owners: [PrivacyOwner]) {
        var address = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else {
            return (false, [])
        }
        var devices = [CMIODeviceID](repeating: 0, count: Int(size) / MemoryLayout<CMIODeviceID>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(system, &address, 0, nil, size, &used, &devices) == noErr else {
            return (false, [])
        }
        var active = false
        var owners: [PrivacyOwner] = []
        for device in devices.prefix(Int(used) / MemoryLayout<CMIODeviceID>.size) {
            var running = CMIOObjectPropertyAddress(
                mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
                mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeWildcard),
                mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementWildcard))
            var value: UInt32 = 0
            var dataUsed: UInt32 = 0
            guard CMIOObjectGetPropertyData(device, &running, 0, nil, UInt32(MemoryLayout<UInt32>.size), &dataUsed, &value) == noErr,
                  value != 0 else { continue }
            active = true
            // Если устройство занято монопольно, CMIO сообщает PID владельца.
            // У разделяемых камер это значение -1; там нужна атрибуция macOS.
            var hog = running
            hog.mSelector = CMIOObjectPropertySelector(kCMIODevicePropertyHogMode)
            var pid: pid_t = -1
            if CMIOObjectGetPropertyData(device, &hog, 0, nil, UInt32(MemoryLayout<pid_t>.size), &dataUsed, &pid) == noErr,
               pid > 0, let app = NSRunningApplication(processIdentifier: pid), let name = app.localizedName {
                let owner = PrivacyOwner(pid: pid, name: name)
                if !owners.contains(owner) { owners.append(owner) }
            }
        }
        return (active, owners.sorted { $0.pid < $1.pid })
    }

    /// Подписи только системных элементов меню, без обхода окон приложений.
    struct StatusItem {
        let identifier: String
        let labels: [String]

        var isAVModule: Bool {
            let id = identifier.lowercased()
            return id.hasPrefix("av-module-pill-") || id.contains("audiovideomodule")
        }

        var activeKinds: Set<PrivacyKind> {
            let normalized = Set(labels.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
            let text = normalized.joined(separator: " ")
            let id = identifier.lowercased()
            let isTransientVideo = isAVModule || id.contains("privacy")
                || id.contains("screencapture") || id.contains("screenrecording")
            var result: Set<PrivacyKind> = []
            // Обычные пункты «Повтор экрана» и «Снимок экрана» есть и в покое.
            // Не принимаем их за захват. Ищем именно признаки активной записи.
            if ["stop screen recording", "screen is being recorded", "screen is being shared",
                "recording your screen", "sharing your screen", "screen recording in progress",
                "screen sharing in progress", "остановить запись экрана", "запись экрана идёт",
                "экран записывается", "экран транслируется", "идёт демонстрация экрана",
                "停止屏幕录制", "正在录制屏幕", "正在共享屏幕"].contains(where: text.contains)
                || isTransientVideo && !normalized.isDisjoint(with: ["screen recording", "screen sharing", "screen capture",
                    "запись экрана", "демонстрация экрана", "屏幕录制", "屏幕共享"]) {
                result.insert(.screen)
            }
            if ["system audio is being recorded", "recording system audio", "system audio recording",
                "записывается системный звук", "запись системного звука", "正在录制系统音频"].contains(where: text.contains) {
                result.insert(.systemAudio)
            }
            if ["microphone in use", "microphone is in use", "микрофон используется", "正在使用麦克风"].contains(where: text.contains) {
                result.insert(.microphone)
            }
            if ["camera in use", "camera is in use", "камера используется", "正在使用摄像头"].contains(where: text.contains) {
                result.insert(.camera)
            }
            return result
        }
    }

    private static let systemBundleIDs = [
        "com.apple.controlcenter", "com.apple.MenuBarAgent", "com.apple.systemuiserver", "com.apple.replayd",
        "com.apple.screencaptureui", "com.apple.ScreenSharingMenulet"
    ]

    private static let screenWindowNames: Set<String> = [
        "Screen Recording", "Stop Screen Recording", "ScreenRecordingModule", "ScreenCaptureModule",
        "Stop Recording", "Запись экрана", "Остановить запись экрана", "屏幕录制", "停止屏幕录制"
    ]

    private static func systemMenuNodes() -> [(AXUIElement, StatusItem)] {
        guard AXTree.isTrusted else { return [] }
        let apps = systemBundleIDs.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0) }
        var result: [(AXUIElement, StatusItem)] = []
        for app in apps {
            let root = AXTree.application(pid: app.processIdentifier)
            var bars: [AXUIElement] = []
            for attribute in ["AXExtrasMenuBar", kAXMenuBarAttribute as String] {
                var value: CFTypeRef?
                guard AXUIElementCopyAttributeValue(root, attribute as CFString, &value) == .success,
                      let bar = AXTree.element(value) else { continue }
                if !bars.contains(where: { CFEqual($0, bar) }) { bars.append(bar) }
            }
            for bar in AXTree.children(of: root).prefix(12) where AXTree.role(of: bar) == kAXMenuBarRole {
                if !bars.contains(where: { CFEqual($0, bar) }) { bars.append(bar) }
            }
            for bar in bars {
                for node in AXTree.children(of: bar).prefix(40) {
                    let id = AXTree.string(node, kAXIdentifierAttribute) ?? ""
                    let labels = AXTree.labels(of: node)
                    result.append((node, StatusItem(identifier: id, labels: labels)))
                }
            }
        }
        return result
    }

    static func openSystemDetails() -> Bool {
        let nodes = systemMenuNodes()
        if let item = nodes.first(where: { _, item in
            let id = item.identifier.lowercased()
            return id.hasPrefix("av-module-pill-") || id.contains("audiovideomodule")
        }) {
            return AXTree.press(item.0)
        }
        if let item = nodes.first(where: { _, item in
            item.identifier.lowercased() == "controlcenter" ||
            item.labels.contains(where: { ["пункт управления", "control center", "控制中心"].contains($0.lowercased()) })
        }) { return AXTree.press(item.0) }
        return false
    }

    private static func systemItems() -> [StatusItem] {
        let apps = systemBundleIDs.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0) }
        var items = systemMenuNodes().map { $0.1 }
        // Встроенное приложение Screenshot может иметь самостоятельный
        // значок остановки. Имена окон доступны только при уже выданном
        // доступе к записи экрана. Запрашивать его здесь не нужно.
        if !items.contains(where: { $0.activeKinds.contains(.screen) }) && CGPreflightScreenCaptureAccess() {
            let ids = Set(apps.map(\.processIdentifier))
            if let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                         kCGNullWindowID) as? [[String: Any]] {
                for window in windows {
                    guard let pid = window[kCGWindowOwnerPID as String] as? pid_t, ids.contains(pid),
                          let name = window[kCGWindowName as String] as? String,
                          screenWindowNames.contains(name),
                          let layer = window[kCGWindowLayer as String] as? Int, layer >= Int(CGWindowLevelForKey(.statusWindow))
                    else { continue }
                    items.append(StatusItem(identifier: "ScreenCaptureModule", labels: [name, "screen recording"]))
                }
            }
        }
        return items
    }

    static func dumpSystemItems() {
        DebugLog.write("индикаторы: AX доступ \(AXTree.isTrusted), метаданные окон \(CGPreflightScreenCaptureAccess())")
        let items = systemItems()
        for item in items {
            DebugLog.write("индикаторы: системный элемент \(item.identifier) — \(item.labels)")
        }
        // Отладка ограничена системными процессами интерфейса. Никаких
        // окон пользовательских приложений и снимков их содержимого.
        for id in systemBundleIDs {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: id) {
                let root = AXTree.application(pid: app.processIdentifier)
                var attributes: CFArray?
                AXUIElementCopyAttributeNames(root, &attributes)
                DebugLog.write("индикаторы: \(id) AX атрибуты \(attributes as? [String] ?? [])")
                let children = AXTree.children(of: root).prefix(12)
                for child in children {
                    DebugLog.write("индикаторы: \(id) ребёнок \(AXTree.role(of: child)) \(AXTree.string(child, kAXIdentifierAttribute) ?? "") \(AXTree.labels(of: child))")
                }
            }
        }
        if CGPreflightScreenCaptureAccess(),
           let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] {
            let ids = Set(systemBundleIDs.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0) }.map(\.processIdentifier))
            for window in windows {
                guard let pid = window[kCGWindowOwnerPID as String] as? pid_t, ids.contains(pid),
                      let name = window[kCGWindowName as String] as? String, !name.isEmpty else { continue }
                DebugLog.write("индикаторы: системное окно \(name) слой \(window[kCGWindowLayer as String] ?? "?")")
            }
        }
    }
}
