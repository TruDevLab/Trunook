import Foundation

/// Codex CLI и Desktop записывают начало/конец хода в локальный JSONL.
/// Читаем только метаданные этих событий, не сохраняем историю запросов и ответов.
final class CodexWorkReader {
    struct Turn: Equatable {
        let id: String
        let phase: AgentHookEvent.Phase
        let date: Date
        let duration: TimeInterval?
    }

    private struct FileState {
        let modified: Date
        let size: Int
        let offset: Int
        let turn: Turn?
    }

    private let root: URL
    private let started: Date
    private var files: [URL: FileState] = [:]
    private static let staleAfter: TimeInterval = 15 * 60
    private static let scanLimit = 8 * 1024 * 1024
    private let iso = ISO8601DateFormatter()
    private static let lifecycleMarkers = ["task_started", "task_complete", "turn_started", "turn_completed", "turn_aborted", "task_aborted"]
        .map { Data("\"\($0)\"".utf8) }

    init(root: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/sessions"), started: Date = Date()) {
        self.root = root
        self.started = started
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    }

    func poll(now: Date = Date()) -> [AgentHookEvent] {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        guard let entries = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]) else { return [] }
        var result: [AgentHookEvent] = []
        var seen = Set<URL>()
        for case let url as URL in entries where url.pathExtension == "jsonl" {
            guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true,
                  let modified = values.contentModificationDate, let size = values.fileSize else { continue }
            let previous = files[url]
            let session = url.deletingPathExtension().lastPathComponent
            if now.timeIntervalSince(modified) >= Self.staleAfter {
                if previous?.turn?.phase == .start { result.append(AgentHookEvent(agent: "codex", session: session, phase: .cancel)) }
                continue
            }
            seen.insert(url)
            guard previous?.modified != modified || previous?.size != size else { continue }
            let existing = previous.flatMap { $0.size <= size ? $0 : nil }
            guard let batch = readTurns(in: url, size: size, since: existing?.offset) else { continue }
            let latest = batch.turns.last ?? existing?.turn
            files[url] = FileState(modified: modified, size: size, offset: batch.offset, turn: latest)
            for turn in batch.turns where turn != existing?.turn {
                if turn.phase != .start && turn.date < started { continue }
                var event = AgentHookEvent(agent: "codex", session: session, phase: turn.phase)
                event.occurredAt = turn.date
                event.duration = turn.duration
                event.transcript = url.path
                event.project = batch.project
                result.append(event)
            }
        }
        for (url, previous) in files where !seen.contains(url) && previous.turn?.phase == .start {
            let session = url.deletingPathExtension().lastPathComponent
            if !result.contains(where: { $0.session == session }) {
                result.append(AgentHookEvent(agent: "codex", session: session, phase: .cancel))
            }
        }
        files = files.filter { seen.contains($0.key) }
        return result
    }

    private func readTurns(in url: URL, size: Int, since offset: Int?) -> (turns: [Turn], offset: Int, project: String?)? {
        guard size > 0, let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        let info = metadata(file)
        if info.child { return ([], size, nil) }
        let from = max(offset ?? 0, size - Self.scanLimit)
        guard (try? file.seek(toOffset: UInt64(from))) != nil,
              let data = try? file.read(upToCount: size - from) else { return nil }
        guard let lastNewline = data.lastIndex(of: 10) else { return ([], from, info.project) }
        let consumed = from + lastNewline + 1
        var lines = data[..<lastNewline].split(separator: 10)
        // В начале хвоста может оказаться обрезанная строка. При обычном
        // последовательном чтении offset всегда стоит сразу после перевода строки.
        if from > 0 && from != offset && !lines.isEmpty { lines.removeFirst() }
        if offset == nil {
            // В уже существующем сеансе нужен только его текущий статус.
            let latest = lines.reversed().lazy.compactMap { self.parse($0) }.first
            return (latest.map { [$0] } ?? [], consumed, info.project)
        }
        return (lines.compactMap(parse), consumed, info.project)
    }

    private func metadata(_ file: FileHandle) -> (child: Bool, project: String?) {
        guard (try? file.seek(toOffset: 0)) != nil,
              let data = try? file.read(upToCount: 64 * 1024),
              let line = data.split(separator: 10).first,
              let json = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
              json["type"] as? String == "session_meta", let payload = json["payload"] as? [String: Any] else { return (false, nil) }
        let source = payload["source"] as? [String: Any]
        let project = (payload["cwd"] as? String).map { String(($0 as NSString).lastPathComponent.prefix(80)) }
        return (source?["subagent"] != nil, project)
    }

    func parse(_ line: Data.SubSequence) -> Turn? {
        // Быстрый фильтр, чтобы не декодировать крупные сообщения инструментов.
        guard line.range(of: Data("\"event_msg\"".utf8)) != nil,
              Self.lifecycleMarkers.contains(where: { line.range(of: $0) != nil }),
              let json = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
              json["type"] as? String == "event_msg", let payload = json["payload"] as? [String: Any],
              let kind = payload["type"] as? String, let id = payload["turn_id"] as? String,
              (payload["root_turn_id"] as? String ?? id) == id else { return nil }
        let phase: AgentHookEvent.Phase
        switch kind {
        case "task_started", "turn_started": phase = .start
        case "task_complete", "turn_completed": phase = .stop
        case "turn_aborted", "task_aborted": phase = .cancel
        default: return nil
        }
        guard let timestamp = json["timestamp"] as? String,
              let date = iso.date(from: timestamp) ?? ISO8601DateFormatter().date(from: timestamp) else { return nil }
        let duration = (payload["duration_ms"] as? Double).flatMap { $0.isFinite && $0 >= 0 && $0 < 86_400_000 * 7 ? $0 / 1000 : nil }
        return Turn(id: id, phase: phase, date: date, duration: duration)
    }
}
