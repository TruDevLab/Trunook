import Foundation
import Testing
@testable import Trunook

@Suite("Бодрость и работа ИИ")
struct AgentWorkTests {
    @Test("Ручная чашка переживает завершение ИИ, автоматическая выключается")
    func wakeOwnership() {
        let defaults = UserDefaults(suiteName: "trunook-tests-\(UUID())")!
        let wake = WakeGuard(settings: Settings(defaults: defaults))
        wake.setAutomaticWork(true)
        #expect(wake.isOn && wake.isAutomatic && wake.endsAt == nil)
        wake.setLimit(minutes: 30)
        let manualEnd = wake.endsAt
        #expect(!wake.isAutomatic && manualEnd != nil)
        wake.setAutomaticWork(false)
        #expect(wake.isOn && wake.endsAt == manualEnd)
        wake.disable()
        wake.setAutomaticWork(true)
        #expect(wake.isAutomatic)
        wake.setAutomaticWork(false)
        #expect(!wake.isOn)
    }

    @Test("Ручное выключение подавляет автоматический запуск до следующей работы")
    func manualOverride() {
        let wake = WakeGuard(settings: Settings(defaults: UserDefaults(suiteName: "trunook-tests-\(UUID())")!))
        wake.setAutomaticWork(true)
        wake.disable()
        wake.setAutomaticWork(true)
        #expect(!wake.isOn)
        wake.setAutomaticWork(false)
        wake.setAutomaticWork(true)
        #expect(wake.isOn && wake.isAutomatic)
        wake.setAutomaticWork(false)
    }

    @Test("Срок ручной чашки истёк во время ответа ИИ")
    func manualExpiry() {
        let wake = WakeGuard(settings: Settings(defaults: UserDefaults(suiteName: "trunook-tests-\(UUID())")!))
        wake.setLimit(minutes: 15)
        wake.setAutomaticWork(true)
        wake.debugExpireNow()
        #expect(wake.isOn && wake.isAutomatic && wake.endsAt == nil)
        wake.setAutomaticWork(false)
        #expect(!wake.isOn)
    }

    @Test("Отдельные сессии, дубли хуков, ожидание разрешения и отмена")
    func sessions() {
        let monitor = AgentWorkMonitor()
        var notices: [AgentWorkNotice] = []
        monitor.onNotice = { notices.append($0) }
        func event(_ session: String, _ phase: AgentHookEvent.Phase) -> AgentHookEvent {
            AgentHookEvent(agent: "claude", session: session, phase: phase)
        }
        monitor.receive(event("1", .start))
        monitor.receive(event("2", .start))
        monitor.receive(event("1", .stop))
        monitor.receive(event("1", .stop))
        #expect(monitor.isWorking)
        #expect(notices.count == 1)
        monitor.receive(event("2", .ask))
        #expect(!monitor.isWorking)
        #expect(notices.last?.outcome == .permission)
        monitor.receive(event("2", .resume))
        #expect(monitor.isWorking)
        monitor.receive(event("2", .cancel))
        #expect(!monitor.isWorking)
        #expect(notices.count == 2)
    }

    @Test("Codex: старые завершения, несколько новых ходов и частичная строка")
    func codexReader() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("session.jsonl")
        let now = Date()
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func line(_ type: String, id: String, seconds: TimeInterval, duration: Bool = false) -> String {
            let time = iso.string(from: now.addingTimeInterval(seconds))
            return "{\"type\":\"event_msg\",\"timestamp\":\"\(time)\",\"payload\":{\"type\":\"\(type)\",\"turn_id\":\"\(id)\"\(duration ? ",\"duration_ms\":20000" : "")}}\n"
        }
        func append(_ text: String) throws {
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(text.utf8))
        }
        try line("task_complete", id: "old", seconds: -60).write(to: file, atomically: true, encoding: .utf8)
        let reader = CodexWorkReader(root: root, started: now)
        #expect(reader.poll().isEmpty)
        let start = line("task_started", id: "1", seconds: 1)
        try append(start.prefix(20).description)
        #expect(reader.poll().isEmpty)
        try append(String(start.dropFirst(20)))
        #expect(reader.poll().map(\.phase) == [.start])
        try append(line("task_complete", id: "1", seconds: 21, duration: true) + line("task_started", id: "2", seconds: 22))
        let events = reader.poll()
        #expect(events.map(\.phase) == [.stop, .start])
        #expect(events.first?.duration == 20)
        try append(line("turn_aborted", id: "2", seconds: 23))
        #expect(reader.poll().map(\.phase) == [.cancel])
        #expect(reader.poll().isEmpty)
    }

    @Test("Хук Claude сохраняет настройки DeskPet и чужие команды")
    func integration() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dir = home.appendingPathComponent(".claude")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let file = dir.appendingPathComponent("settings.json")
        let original = #"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"DeskPet --claude-hook"}]}]},"custom":42}"#
        try original.write(to: file, atomically: true, encoding: .utf8)
        let integration = AgentHookIntegration.claude
        let binary = "/Applications/Trunook.app/Contents/MacOS/Trunook"
        try integration.setConnected(true, home: home, binary: binary, template: nil)
        #expect(integration.isConnected(home: home, binary: binary))
        try integration.setConnected(true, home: home, binary: binary, template: nil)
        try integration.setConnected(false, home: home, binary: binary, template: nil)
        let content = try String(contentsOf: file, encoding: .utf8)
        #expect(content.contains("DeskPet --claude-hook"))
        #expect(content.contains("42"))
        #expect(!content.contains("--trunook-agent-hook"))
        #expect(try String(contentsOf: URL(fileURLWithPath: file.path + ".bak-trunook"), encoding: .utf8) == original)
    }
}
