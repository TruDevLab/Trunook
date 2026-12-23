import Foundation

/// Подключение по кнопке, как в DeskPet. Сохраняет чужие хуки, в том числе
/// DeskPet, и создаёт резервную копию перед первой правкой.
enum AgentHookIntegration: String, CaseIterable {
    case claude, cursor, opencode, kimiCLI, kimiCode

    var title: String {
        switch self {
        case .claude: return "Claude Code"
        case .cursor: return "Cursor"
        case .opencode: return "OpenCode"
        case .kimiCLI: return "Kimi CLI"
        case .kimiCode: return "Kimi Code"
        }
    }

    var file: String {
        switch self {
        case .claude: return ".claude/settings.json"
        case .cursor: return ".cursor/hooks.json"
        case .opencode: return ".config/opencode/plugins/trunook.js"
        case .kimiCLI: return ".kimi/config.toml"
        case .kimiCode: return ".kimi-code/config.toml"
        }
    }

    private var directory: String {
        switch self {
        case .opencode: return ".config/opencode"
        default: return (file as NSString).deletingLastPathComponent
        }
    }

    func isInstalled(home: URL) -> Bool {
        FileManager.default.fileExists(atPath: home.appendingPathComponent(directory).path)
    }

    func isConnected(home: URL, binary: String) -> Bool {
        guard let text = try? String(contentsOf: home.appendingPathComponent(file), encoding: .utf8) else { return false }
        return text.contains("--trunook-agent-hook") && text.contains(binary)
    }

    func setConnected(_ connect: Bool, home: URL, binary: String, template: URL?) throws {
        let destination = home.appendingPathComponent(file)
        let manager = FileManager.default
        let exists = manager.fileExists(atPath: destination.path)
        if !connect && !exists { return }
        let text = exists ? try String(contentsOf: destination, encoding: .utf8) : ""
        let backup = URL(fileURLWithPath: destination.path + ".bak-trunook")
        if exists && !manager.fileExists(atPath: backup.path) { try manager.copyItem(at: destination, to: backup) }
        try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        switch self {
        case .claude, .cursor:
            try updateJSON(text, connect: connect, binary: binary, destination: destination)
        case .opencode:
            if exists && !text.contains("--trunook-agent-hook") { throw CocoaError(.fileWriteFileExists) }
            if connect {
                guard let template else { throw CocoaError(.fileNoSuchFile) }
                let source = try String(contentsOf: template, encoding: .utf8)
                let path = try JSONSerialization.data(withJSONObject: binary, options: [.fragmentsAllowed, .withoutEscapingSlashes])
                let plugin = source.replacingOccurrences(of: "\"/Applications/Trunook.app/Contents/MacOS/Trunook\"",
                                                         with: String(decoding: path, as: UTF8.self))
                try plugin.write(to: destination, atomically: true, encoding: .utf8)
            } else { try manager.removeItem(at: destination) }
        case .kimiCLI, .kimiCode:
            let begin = "# Trunook AI hooks begin"
            let end = "# Trunook AI hooks end"
            var rest = text
            if let from = rest.range(of: begin), let to = rest.range(of: end, range: from.upperBound..<rest.endIndex) {
                rest.removeSubrange(from.lowerBound..<to.upperBound)
            }
            if connect {
                let events = self == .kimiCode ? ["TurnStarted", "Stop", "PermissionRequest"] : ["UserPromptSubmit", "Stop"]
                let command = (binary.contains(" ") ? Self.quoted(binary) : binary) + " --trunook-agent-hook kimi"
                let value = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
                if !rest.hasSuffix("\n") { rest += "\n" }
                rest += begin + "\n" + events.map { "[[hooks]]\nevent = \"\($0)\"\ncommand = \"\(value)\"\n" }.joined(separator: "\n") + end + "\n"
            }
            try rest.write(to: destination, atomically: true, encoding: .utf8)
        }
    }

    private func updateJSON(_ text: String, connect: Bool, binary: String, destination: URL) throws {
        var root: [String: Any] = [:]
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let object = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            root = object
        }
        if root["hooks"] != nil && !(root["hooks"] is [String: Any]) { throw CocoaError(.fileReadCorruptFile) }
        var hooks = root["hooks"] as? [String: Any] ?? [:]
        // Удаляем исключительно собственные команды, включая команды в общей группе.
        for (event, raw) in hooks {
            guard let groups = raw as? [[String: Any]] else { continue }
            hooks[event] = groups.compactMap { group -> [String: Any]? in
                if let commands = group["hooks"] as? [[String: Any]] {
                    var copy = group
                    let remaining = commands.filter { !(($0["command"] as? String ?? "").contains("--trunook-agent-hook")) }
                    guard !remaining.isEmpty || commands.isEmpty else { return nil }
                    copy["hooks"] = remaining
                    return copy
                }
                return (group["command"] as? String ?? "").contains("--trunook-agent-hook") ? nil : group
            }
        }
        if connect {
            let events = self == .claude ? ["UserPromptSubmit", "Stop", "Notification", "PermissionRequest", "PostToolUse", "SessionEnd"]
                : ["beforeSubmitPrompt", "stop"]
            let command = Self.quoted(binary) + " --trunook-agent-hook " + rawValue
            for event in events {
                if let raw = hooks[event], !(raw is [[String: Any]]) { throw CocoaError(.fileReadCorruptFile) }
                var groups = hooks[event] as? [[String: Any]] ?? []
                let entry: [String: Any] = ["command": command, "timeout": 5]
                if self == .claude {
                    var typed = entry
                    typed["type"] = "command"
                    groups.append(["hooks": [typed]])
                } else { groups.append(entry) }
                hooks[event] = groups
            }
            if self == .cursor && root["version"] == nil { root["version"] = 1 }
        }
        root["hooks"] = hooks
        let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: destination, options: .atomic)
    }

    private static func quoted(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
