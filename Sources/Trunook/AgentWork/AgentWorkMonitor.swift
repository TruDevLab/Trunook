import TrunookXPC
import AppKit

struct AgentWorkNotice: Equatable {
    enum Outcome: Equatable { case finished, failed, permission, waiting }
    let agent: String
    let project: String?
    let outcome: Outcome
    let duration: TimeInterval?
    let appPID: pid_t?
    let bundleID: String?

    var text: String {
        let title: String
        switch outcome {
        case .finished: title = tf("%@ завершил работу", agent)
        case .failed: title = tf("%@ остановился с ошибкой", agent)
        case .permission: title = tf("%@ просит разрешение", agent)
        case .waiting: title = tf("%@ ждёт ответа", agent)
        }
        return [title, project, duration.map { TimerService.clock(max(0, $0)) }].compactMap { $0 }.joined(separator: " · ")
    }

    var symbol: String {
        switch outcome {
        case .finished: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        case .permission, .waiting: return "hand.raised.fill"
        }
    }

    var canOpen: Bool { appPID != nil || bundleID != nil }

    func open() {
        if let appPID, let app = NSRunningApplication(processIdentifier: appPID),
           app.bundleIdentifier == bundleID, !app.isTerminated {
            app.activate()
        } else if let bundleID, let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
            app.activate()
        }
    }
}

/// Сессии независимы. Кофе держится, пока хотя бы одна работает; завершение
/// одной из нескольких не снимает системную ассерцию.
final class AgentWorkMonitor {
    private struct Session {
        var start: Date
        var lastEvent: Date
        var project: String?
        var transcript: String?
        var appPID: pid_t?
        var waiting: Bool
    }

    var onWorking: ((Bool) -> Void)?
    var onNotice: ((AgentWorkNotice) -> Void)?
    private var sessions: [String: Session] = [:]
    private var lastStopped: [String: Date] = [:]
    private var lastAgentStop = Date.distantPast
    private(set) var isWorking = false
    private var observers: [NSObjectProtocol] = []
    private var timer: Timer?
    private var reader: CodexWorkReader?
    private let queue = DispatchQueue(label: "com.trunook.agentWork.read", qos: .utility)
    private var polling = false
    private var ollama = OllamaWorkProbe()
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        let center = DistributedNotificationCenter.default()
        for name in [AgentHookEvent.notification, AgentHookEvent.deskPetNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                guard let info = notification.userInfo as? [String: String], let event = AgentHookEvent(info: info) else { return }
                self?.receive(event)
            })
        }
        reader = CodexWorkReader()
        ollama = OllamaWorkProbe()
        let timer = Timer(timeInterval: 3, repeats: true) { [weak self] _ in self?.poll() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        poll()
    }

    func stop() {
        started = false
        timer?.invalidate()
        timer = nil
        for observer in observers { DistributedNotificationCenter.default().removeObserver(observer) }
        observers.removeAll()
        reader = nil
        sessions.removeAll()
        lastStopped.removeAll()
        lastAgentStop = .distantPast
        updateWorking()
    }

    func receive(_ event: AgentHookEvent, now: Date = Date()) {
        let key = event.key
        switch event.phase {
        case .start:
            // Два хука (DeskPet и Trunook) либо новая порция журнала Codex
            // могут сообщить одно начало. Сохраняем исходное время.
            if var current = sessions[key] {
                current.lastEvent = now
                current.project = event.project ?? current.project
                current.transcript = event.transcript ?? current.transcript
                current.appPID = event.appPID ?? current.appPID
                current.waiting = false
                sessions[key] = current
            } else {
                sessions[key] = Session(start: min(event.occurredAt, now), lastEvent: now, project: event.project,
                                        transcript: event.transcript, appPID: event.appPID, waiting: false)
                lastStopped[key] = nil
            }
        case .resume:
            if var current = sessions[key] {
                current.waiting = false
                current.lastEvent = now
                sessions[key] = current
            }
        case .ask, .wait:
            guard var current = sessions[key], !current.waiting else { return }
            current.waiting = true
            current.lastEvent = now
            sessions[key] = current
            report(event, session: current, outcome: event.phase == .ask ? .permission : .waiting, duration: nil)
        case .cancel:
            sessions[key] = nil
            lastStopped[key] = now
        case .stop:
            let current = sessions.removeValue(forKey: key)
            if let last = lastStopped[key], now.timeIntervalSince(last) < 10 { break }
            lastStopped[key] = now
            // Codex сам записывает длительность. Это позволяет показать ход,
            // который целиком прошёл между двумя опросами.
            let duration = event.duration ?? current.map { max(0, now.timeIntervalSince($0.start)) }
            if event.agent == "ollama" && now.timeIntervalSince(lastAgentStop) < 15 { break }
            if event.agent != "ollama" { lastAgentStop = now }
            report(event, session: current, outcome: event.failed ? .failed : .finished, duration: duration)
        }
        updateWorking()
    }

    private func report(_ event: AgentHookEvent, session: Session?, outcome: AgentWorkNotice.Outcome, duration: TimeInterval?) {
        let pid = event.appPID ?? session?.appPID
        let app = pid.flatMap { NSRunningApplication(processIdentifier: $0) }
        let bundles = ["codex": "com.openai.codex", "debug": "com.openai.codex", "claude": "com.anthropic.claudefordesktop",
                       "cursor": "com.todesktop.230313mzl4w4u92", "ollama": "com.electron.ollama"]
        let bundle = app?.bundleIdentifier ?? bundles[event.agent]
        onNotice?(AgentWorkNotice(agent: AgentHookEvent.names[event.agent] ?? event.agent, project: event.project ?? session?.project,
                                  outcome: outcome, duration: duration, appPID: app?.processIdentifier, bundleID: bundle))
    }

    private func updateWorking() {
        let working = sessions.values.contains { !$0.waiting }
        guard working != isWorking else { return }
        isWorking = working
        DebugLog.write(working ? "ИИ: активна работа" : "ИИ: активных сессий нет")
        onWorking?(working)
    }

    private func poll() {
        guard !polling, let reader else { return }
        polling = true
        let ollama = ollama
        queue.async { [weak self] in
            let events = reader.poll()
            let ollamaEvent = ollama.poll()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.polling = false
                guard self.reader === reader else { return }
                for event in events { self.receive(event) }
                if let ollamaEvent { self.receive(ollamaEvent) }
                self.prune()
            }
        }
    }

    /// Если агент аварийно закончил работу, Stop может не прийти. Изменение
    /// журнала продлевает сессию, иначе снимаем её по тайм-ауту DeskPet.
    func prune(now: Date = Date()) {
        for (key, session) in sessions {
            if key.hasPrefix("ollama:") { continue }
            let touched = session.transcript.flatMap { path -> Date? in
                guard path.hasPrefix(FileManager.default.homeDirectoryForCurrentUser.path + "/") else { return nil }
                return (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
            }
            let fresh = max(session.lastEvent, touched ?? .distantPast)
            if session.waiting, let touched, touched > session.lastEvent.addingTimeInterval(3) {
                var resumed = session
                resumed.waiting = false
                resumed.lastEvent = touched
                sessions[key] = resumed
            }
            if now.timeIntervalSince(fresh) >= (session.transcript == nil ? 3600 : 900) { sessions[key] = nil }
        }
        lastStopped = lastStopped.filter { now.timeIntervalSince($0.value) < 60 }
        updateWorking()
    }
}

/// DeskPet определяет локальную генерацию Ollama по нагрузке runner.
/// Два горячих замера для начала, три холодных для конца.
final class OllamaWorkProbe {
    private var ticks: [pid_t: UInt64] = [:]
    private var lastSample = Date()
    private var hot = 0
    private var cold = 0
    private var busy = false
    private static let timebase: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom)
    }()

    func poll(now: Date = Date()) -> AgentHookEvent? {
        let elapsed = now.timeIntervalSince(lastSample)
        lastSample = now
        var current: [pid_t: UInt64] = [:]
        var cpu = 0.0
        for process in AgentProcesses.all() {
            let name = AgentProcesses.name(process)
            let pid = process.kp_proc.p_pid
            guard name == "llama-server" || (name == "ollama" && AgentProcesses.arguments(of: pid).contains("runner")) else { continue }
            var info = proc_taskinfo()
            let size = Int32(MemoryLayout<proc_taskinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size) == size else { continue }
            let total = info.pti_total_user + info.pti_total_system
            current[pid] = total
            if let previous = ticks[pid], total >= previous, elapsed > 0 {
                cpu += Double(total - previous) * Self.timebase / 1e9 / elapsed
            }
        }
        ticks = current
        if cpu > 0.4 { hot += 1; cold = 0 }
        else if cpu < 0.15 { cold += 1; hot = 0 }
        else { hot = 0; cold = 0 }
        if !busy && hot >= 2 {
            busy = true
            return AgentHookEvent(agent: "ollama", session: "local", phase: .start)
        }
        if busy && cold >= 3 {
            busy = false
            return AgentHookEvent(agent: "ollama", session: "local", phase: .stop)
        }
        return nil
    }
}
