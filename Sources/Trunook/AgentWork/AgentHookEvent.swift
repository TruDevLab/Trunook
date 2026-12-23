import AppKit
import Darwin

/// Единый формат хуков. Совместим с локальными событиями DeskPet.
struct AgentHookEvent: Equatable {
    enum Phase: String { case start, stop, ask, wait, resume, cancel }

    let agent: String
    let session: String
    let phase: Phase
    var project: String? = nil
    var transcript: String? = nil
    var appPID: pid_t? = nil
    var failed = false
    var duration: TimeInterval? = nil
    var occurredAt = Date()

    static let names = ["claude": "Claude", "cursor": "Cursor", "opencode": "OpenCode", "codex": "Codex",
                        "kimi": "Kimi", "ollama": "Ollama", "debug": "Codex"]
    static let notification = Notification.Name("com.trunook.agentWork")
    static let deskPetNotification = Notification.Name("com.trudevlab.mypetbit.agent")

    var key: String { "\(agent):\(session)" }

    init(agent: String, session: String, phase: Phase) {
        self.agent = agent
        self.session = session
        self.phase = phase
    }

    init?(info: [String: String]) {
        guard let agent = info["agent"], Self.names[agent] != nil,
              let kind = info["kind"], let phase = Phase(rawValue: kind) else { return nil }
        self.init(agent: agent, session: String((info["session"] ?? "default").prefix(200)),
                  phase: info["status"] == "aborted" ? .cancel : phase)
        project = (info["title"] ?? info["cwd"].map { ($0 as NSString).lastPathComponent }).map { String($0.prefix(80)) }
        transcript = info["transcript"]
        appPID = info["app"].flatMap(pid_t.init)
        failed = info["status"] == "error"
    }

    static func normalize(agent: String, json: [String: Any]) -> [String: String]? {
        guard names[agent] != nil else { return nil }
        let event = (json["hook_event_name"] ?? json["type"]) as? String ?? ""
        let message = (json["message"] ?? json["body"] ?? json["title"]) as? String ?? ""
        let lower = (message + " " + (json["notification_type"] as? String ?? "")).lowercased()
        let phase: Phase
        switch event {
        case "UserPromptSubmit", "beforeSubmitPrompt", "TurnStarted": phase = .start
        case "Stop", "stop", "agent-turn-complete": phase = .stop
        case "Interrupt", "SessionEnd", "TurnCancelled": phase = .cancel
        case "PermissionRequest": phase = .ask
        case "PostToolUse": phase = .resume
        case "Notification":
            if lower.contains("permission") || lower.contains("approv") || lower.contains("разреш") { phase = .ask }
            else if lower.contains("waiting for your input") || lower.contains("idle_prompt") { phase = .wait }
            else { return nil }
        default: return nil
        }
        let session = (json["session_id"] ?? json["conversation_id"] ?? json["thread-id"] ?? json["turn-id"]) as? String
        var info = ["agent": agent, "kind": phase.rawValue, "session": session ?? "default"]
        info["cwd"] = (json["cwd"] as? String) ?? (json["workspace_roots"] as? [String])?.first
        info["title"] = json["session_title"] as? String
        info["transcript"] = json["transcript_path"] as? String
        info["status"] = json["status"] as? String
        return info
    }

    /// Бинарник хука только передаёт событие. Он не запускает оконное приложение.
    static func runCommand(_ args: [String]) -> Bool {
        guard let index = args.firstIndex(of: "--trunook-agent-hook"), args.indices.contains(index + 1) else { return false }
        let agent = args[index + 1]
        let data = args.last.flatMap { $0.hasPrefix("{") ? Data($0.utf8) : nil }
            ?? FileHandle.standardInput.readDataToEndOfFile()
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if agent == "cursor" {
            print((json["hook_event_name"] as? String) == "beforeSubmitPrompt" ? #"{"continue": true}"# : "{}")
        }
        if var info = normalize(agent: agent, json: json) {
            info["app"] = AgentProcesses.guiAncestor().map(String.init)
            DistributedNotificationCenter.default().postNotificationName(notification, object: nil, userInfo: info, deliverImmediately: true)
        }
        return true
    }
}

/// Достаточно процессов текущего пользователя, как в DeskPet.
enum AgentProcesses {
    static func guiAncestor() -> pid_t? {
        var pid = getppid()
        for _ in 0..<12 where pid > 1 {
            if let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular { return pid }
            var mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
            var info = kinfo_proc()
            var size = MemoryLayout<kinfo_proc>.stride
            guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
            pid = info.kp_eproc.e_ppid
        }
        return nil
    }

    static func all() -> [kinfo_proc] {
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_UID, Int32(getuid())]
        var size = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0 else { return [] }
        let stride = MemoryLayout<kinfo_proc>.stride
        var list = [kinfo_proc](repeating: kinfo_proc(), count: size / stride + 32)
        size = list.count * stride
        guard sysctl(&mib, 4, &list, &size, nil, 0) == 0 else { return [] }
        return Array(list.prefix(size / stride))
    }

    static func name(_ process: kinfo_proc) -> String {
        withUnsafeBytes(of: process.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    static func arguments(of pid: pid_t) -> [String] {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return [] }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &bytes, &size, nil, 0) == 0, size > 4 else { return [] }
        let argc = bytes.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        var index = 4
        while index < size && bytes[index] != 0 { index += 1 }
        while index < size && bytes[index] == 0 { index += 1 }
        var result: [String] = []
        while result.count < argc && index < size {
            let start = index
            while index < size && bytes[index] != 0 { index += 1 }
            result.append(String(decoding: bytes[start..<index], as: UTF8.self))
            index += 1
        }
        return result
    }
}
