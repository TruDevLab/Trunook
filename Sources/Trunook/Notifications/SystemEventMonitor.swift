import AppKit
import CoreAudio
import Foundation
import IOKit
import TrunookXPC

/// Сравниваем UID маршрута, поскольку идентификатор CoreAudio может меняться
/// после перезапуска аудиослужбы. Первое чтение устанавливает исходный маршрут.
struct AudioRouteChanges {
    private var initialized = false
    private var output: AudioDevice?
    private var input: AudioDevice?

    mutating func update(output: AudioDevice?, input: AudioDevice?) -> SystemNotice? {
        let changedOutput = initialized && output != nil && output?.uid != self.output?.uid ? output?.name : nil
        let changedInput = initialized && input != nil && input?.uid != self.input?.uid ? input?.name : nil
        if let output { self.output = output }
        if let input { self.input = input }
        initialized = initialized || output != nil || input != nil
        guard changedOutput != nil || changedInput != nil else { return nil }
        return .audio(output: changedOutput, input: changedInput)
    }
}

struct BluetoothBattery: Equatable {
    let id: String
    let name: String
    let percentage: Int
}

struct BluetoothBatteryAlerts {
    private var warned: [String: Int] = [:]

    mutating func update(_ devices: [BluetoothBattery]) -> [SystemNotice] {
        var result: [SystemNotice] = []
        for device in devices where (0...100).contains(device.percentage) {
            let charge = device.percentage
            if charge >= 25 { warned[device.id] = nil; continue }
            guard charge <= 20 else { continue }
            let level = charge <= 5 ? 2 : 1
            guard level > (warned[device.id] ?? 0) else { continue }
            warned[device.id] = level
            result.append(.bluetooth(name: device.name, percentage: charge))
        }
        return result
    }
}

struct VPNConnection: Equatable {
    enum Status: String { case connected = "Connected", disconnected = "Disconnected", connecting = "Connecting", disconnecting = "Disconnecting" }
    let id: String
    let name: String
    let status: Status

    /// Вывод штатного scutil содержит именно сетевые VPN-соединения;
    /// полагаемся на их статус, а не на наличие интерфейсов utun.
    static func parseList(_ output: String) -> [VPNConnection]? {
        guard output.contains("Available network connection services") else { return nil }
        let pattern = #"^\s*\*?\s*\((Connected|Disconnected|Connecting|Disconnecting)\)\s+([0-9A-Fa-f-]{36})\s+[^\"]*\"([^\"]+)\"\s*\[(.*?)\]"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        return output.split(whereSeparator: \.isNewline).compactMap { line in
            let line = String(line)
            guard let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
                  let statusRange = Range(match.range(at: 1), in: line),
                  let status = Status(rawValue: String(line[statusRange])),
                  let idRange = Range(match.range(at: 2), in: line),
                  let nameRange = Range(match.range(at: 3), in: line),
                  let typeRange = Range(match.range(at: 4), in: line),
                  !line[typeRange].localizedCaseInsensitiveContains("PPPoE")
            else { return nil }
            return VPNConnection(id: String(line[idRange]).uppercased(), name: String(line[nameRange]), status: status)
        }
    }
}

struct VPNChanges {
    private var connected: [String: String] = [:]

    mutating func update(_ connections: [VPNConnection]) -> [SystemNotice] {
        var result: [SystemNotice] = []
        for connection in connections {
            switch connection.status {
            case .connected: connected[connection.id] = connection.name
            case .disconnected:
                if connected.removeValue(forKey: connection.id) != nil {
                    result.append(.vpn(name: connection.name))
                }
            case .connecting, .disconnecting: break
            }
        }
        return result
    }
}

/// Наблюдение работает в одной фоновой очереди, без захвата звука,
/// подключения устройств и изменения сетевых настроек.
final class SystemEventMonitor {
    var onEvent: ((SystemNotice) -> Void)?
    var onVolumeUnmount: ((URL) -> Void)?
    private let settings: Settings
    private let queue = DispatchQueue(label: "com.trunook.system-events", qos: .utility)
    private let audioQueue = DispatchQueue(label: "com.trunook.system-audio", qos: .utility)
    private var audioListener: AudioObjectPropertyListenerBlock?
    private var audioSelectors: [AudioObjectPropertySelector] = []
    private var audioRefresh: DispatchWorkItem?
    private var audioScanning = false
    private var mountTokens: [URL: UUID] = [:]
    private var timer: PowerAwareTimer?
    private var mountObserver: NSObjectProtocol?
    private var unmountObserver: NSObjectProtocol?
    private var generation = 0
    private var scanning = false
    private var audio = AudioRouteChanges()
    private var batteries = BluetoothBatteryAlerts()
    private var vpn = VPNChanges()
    private var lastVPN = Date.distantPast
    private var lastBluetooth = Date.distantPast

    init(settings: Settings = .shared) { self.settings = settings }

    func start() {
        guard timer == nil else { return }
        generation += 1
        let center = NSWorkspace.shared.notificationCenter
        mountObserver = center.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] notification in
            guard let self, self.settings.externalDiskNotices,
                  let mountURL = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
            let url = mountURL.standardizedFileURL
            let token = UUID()
            self.mountTokens[url] = token
            let generation = self.generation
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let volume = ExternalVolume.mounted(at: url)
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.generation == generation, self.mountTokens[url] == token else { return }
                    self.mountTokens[url] = nil
                    guard let volume, self.settings.externalDiskNotices else { return }
                    self.onEvent?(.disk(volume))
                }
            }
        }
        unmountObserver = center.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main) { [weak self] notification in
            if let url = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL {
                self?.mountTokens[url.standardizedFileURL] = nil
                self?.onVolumeUnmount?(url)
            }
        }
        timer = PowerAwareTimer(every: 4, whenSaving: 8) { [weak self] in self?.refresh() }
        observeAudio()
        refresh()
    }

    func stop() {
        generation += 1
        timer?.invalidate()
        timer = nil
        let center = NSWorkspace.shared.notificationCenter
        if let mountObserver { center.removeObserver(mountObserver) }
        if let unmountObserver { center.removeObserver(unmountObserver) }
        mountObserver = nil
        unmountObserver = nil
        mountTokens.removeAll()
        audioRefresh?.cancel()
        audioRefresh = nil
        if let audioListener {
            for selector in audioSelectors {
                var address = AudioDevices.address(selector)
                AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, audioListener)
            }
        }
        audioListener = nil
        audioSelectors.removeAll()
        audio = AudioRouteChanges()
        vpn = VPNChanges()
        lastVPN = .distantPast
        lastBluetooth = .distantPast
    }

    private func observeAudio() {
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self, self.timer != nil else { return }
            // Гарнитура переключает вход и выход двумя событиями подряд.
            self.audioRefresh?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.refreshAudio() }
            self.audioRefresh = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
        }
        audioListener = listener
        for selector in [kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDefaultOutputDevice] {
            var address = AudioDevices.address(selector)
            if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, listener) == noErr {
                audioSelectors.append(selector)
            }
        }
    }

    private func refreshAudio() {
        guard settings.audioRouteNotices else { audio = AudioRouteChanges(); return }
        guard !audioScanning else { return }
        audioScanning = true
        let generation = self.generation
        audioQueue.async { [weak self] in
            let output = AudioDevices.defaultOutput
            let input = AudioDevices.defaultInput
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.audioScanning = false
                guard self.generation == generation, self.timer != nil, self.settings.audioRouteNotices else { return }
                if let event = self.audio.update(output: output, input: input) { self.onEvent?(event) }
            }
        }
    }

    private func refresh() {
        refreshAudio()
        guard !scanning else { return }
        let bluetoothEnabled = settings.bluetoothBatteryNotices
        let vpnEnabled = settings.vpnDisconnectNotices
        if !vpnEnabled { vpn = VPNChanges(); lastVPN = .distantPast }
        if !bluetoothEnabled { lastBluetooth = .distantPast }
        let now = Date()
        let saving = PowerPreference.shared.saving
        let checkVPN = vpnEnabled && now.timeIntervalSince(lastVPN) >= (saving ? 16 : 8)
        let checkBluetooth = bluetoothEnabled && now.timeIntervalSince(lastBluetooth) >= (saving ? 120 : 60)
        guard checkVPN || checkBluetooth else { return }
        if checkVPN { lastVPN = now }
        if checkBluetooth { lastBluetooth = now }
        scanning = true
        let generation = self.generation
        queue.async { [weak self] in
            let connections = checkVPN ? SystemEventSensors.vpnConnections() : nil
            let devices = checkBluetooth ? SystemEventSensors.bluetoothBatteries() : []
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.scanning = false
                guard self.generation == generation, self.timer != nil else { return }
                if let connections, self.settings.vpnDisconnectNotices {
                    self.vpn.update(connections).forEach { self.onEvent?($0) }
                }
                if checkBluetooth, self.settings.bluetoothBatteryNotices {
                    self.batteries.update(devices).forEach { self.onEvent?($0) }
                }
            }
        }
    }

    func debugProbe() {
        queue.async {
            let connections = SystemEventSensors.vpnConnections()
            let devices = SystemEventSensors.bluetoothBatteries()
            DebugLog.write("системные события: VPN \(connections?.map { $0.status.rawValue } ?? []), Bluetooth \(devices.map { "\($0.percentage)%" })")
        }
    }

}

/// Метаданные уже подключённых устройств. У IOKit доступны HID-аксессуары,
/// системный отчёт дополняет их данными гарнитур, когда те сообщают заряд.
enum SystemEventSensors {
    static func vpnConnections() -> [VPNConnection]? {
        guard let data = command("/usr/sbin/scutil", ["--nc", "list"], timeout: 3),
              let output = String(data: data, encoding: .utf8) else { return nil }
        return VPNConnection.parseList(output)
    }

    static func bluetoothBatteries() -> [BluetoothBattery] {
        let profile = command("/usr/sbin/system_profiler", ["SPBluetoothDataType", "-json", "-detailLevel", "basic"], timeout: 8)
        let accessories = profile.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let controllers = accessories?["SPBluetoothDataType"] as? [[String: Any]] ?? []
        let connected = controllers.flatMap { $0["device_connected"] as? [[String: [String: Any]]] ?? [] }
        var names: [String: String] = [:]
        var result: [String: BluetoothBattery] = [:]
        for device in connected {
            for (name, info) in device {
                guard let address = info["device_address"] as? String else { continue }
                let id = normalized(address)
                names[id] = name
                let percentages = ["device_batteryLevelMain", "device_batteryLevelLeft", "device_batteryLevelRight", "device_batteryLevel"].compactMap { percentage(info[$0]) }
                if let charge = percentages.min() { result[id] = BluetoothBattery(id: id, name: name, percentage: charge) }
            }
        }
        for className in ["AppleDeviceManagementHIDEventService", "IOHIDDevice"] {
            var iterator: io_iterator_t = 0
            guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(className), &iterator) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(iterator) }
            while case let entry = IOIteratorNext(iterator), entry != 0 {
                defer { IOObjectRelease(entry) }
                func property(_ key: String) -> Any? {
                    IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
                }
                guard (property("Transport") as? String)?.localizedCaseInsensitiveContains("Bluetooth") == true,
                      let address = property("DeviceAddress") as? String ?? property("SerialNumber") as? String,
                      let charge = percentage(property("BatteryPercent")) ?? percentage(property("BatteryLevel")) else { continue }
                let id = normalized(address)
                let name = names[id] ?? (property("Product") as? String).flatMap { $0.isEmpty ? nil : $0 } ?? t("Bluetooth-устройство")
                if let previous = result[id], previous.percentage <= charge { continue }
                result[id] = BluetoothBattery(id: id, name: name, percentage: charge)
            }
        }
        return result.values.sorted { $0.id < $1.id }
    }

    private static func normalized(_ address: String) -> String {
        address.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    private static func percentage(_ value: Any?) -> Int? {
        let number = value as? Int ?? (value as? String).flatMap { Int($0.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "%")))) }
        guard let number, (0...100).contains(number) else { return nil }
        return number
    }

    private static func command(_ executable: String, _ arguments: [String], timeout: TimeInterval) -> Data? {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["LC_ALL"] = "C"
        process.environment = environment
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let cancel = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: cancel)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        cancel.cancel()
        return process.terminationStatus == 0 ? data : nil
    }
}
