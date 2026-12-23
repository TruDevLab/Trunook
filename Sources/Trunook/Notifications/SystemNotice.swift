import AppKit
import DiskArbitration
import Foundation

/// Подключённый физический внешний том. Идентификаторы проверяются заново
/// перед действием, чтобы старое уведомление не извлекло другой диск.
struct ExternalVolume: Equatable {
    let url: URL
    let name: String
    let bsdName: String
    let uuid: String?

    static func mounted(at url: URL) -> ExternalVolume? {
        guard let values = try? url.resourceValues(forKeys: [.volumeNameKey, .volumeIsLocalKey, .volumeUUIDStringKey]),
              values.volumeIsLocal == true,
              let session = DASessionCreate(kCFAllocatorDefault),
              let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, url as CFURL),
              let description = DADiskCopyDescription(disk) as? [String: Any],
              description[kDADiskDescriptionDeviceInternalKey as String] as? Bool == false,
              let transport = description[kDADiskDescriptionDeviceProtocolKey as String] as? String,
              !transport.localizedCaseInsensitiveContains("virtual"),
              !transport.localizedCaseInsensitiveContains("image"),
              let bsdName = description[kDADiskDescriptionMediaBSDNameKey as String] as? String
        else { return nil }
        return ExternalVolume(url: url, name: values.volumeName ?? url.lastPathComponent,
                              bsdName: bsdName, uuid: values.volumeUUIDString)
    }

    var isMounted: Bool {
        guard let current = Self.mounted(at: url) else { return false }
        return current.bsdName == bsdName && current.uuid == uuid
    }
}

enum SystemNotice: Equatable {
    case audio(output: String?, input: String?)
    case bluetooth(name: String, percentage: Int)
    case vpn(name: String)
    case disk(ExternalVolume)
    case agent(AgentWorkNotice)

    var label: String {
        switch self {
        case .audio: return "смена звука"
        case .bluetooth: return "заряд Bluetooth"
        case .vpn: return "VPN отключён"
        case .disk: return "подключение диска"
        case .agent: return "работа ИИ"
        }
    }

    func isEnabled(in settings: Settings) -> Bool {
        switch self {
        case .audio: return settings.audioRouteNotices
        case .bluetooth: return settings.bluetoothBatteryNotices
        case .vpn: return settings.vpnDisconnectNotices
        case .disk: return settings.externalDiskNotices
        case .agent: return settings.agentWorkNotices
        }
    }

    var text: String {
        switch self {
        case let .audio(output, input):
            if let output, let input {
                return tf("Выход: %@ · Микрофон: %@", output, input)
            }
            if let output { return tf("Звук: %@", output) }
            return tf("Микрофон: %@", input ?? "")
        case let .bluetooth(name, _): return tf("Низкий заряд: %@", name)
        case let .vpn(name): return tf("VPN отключён: %@", name)
        case let .disk(volume): return tf("Диск подключён: %@", volume.name)
        case let .agent(notice): return notice.text
        }
    }

    var symbol: String {
        switch self {
        case let .audio(output, _): return output == nil ? "mic.fill" : "headphones"
        case .bluetooth: return "battery.25"
        case .vpn: return "lock.slash.fill"
        case .disk: return "externaldrive.fill"
        case let .agent(notice): return notice.symbol
        }
    }

    var settingsURL: URL? {
        let pane: String
        switch self {
        case .audio: pane = "com.apple.Sound-Settings.extension"
        case .bluetooth: pane = "com.apple.BluetoothSettings"
        case .vpn: pane = "com.apple.Network-Settings.extension"
        case .disk, .agent: return nil
        }
        return URL(string: "x-apple.systempreferences:\(pane)")
    }
}
