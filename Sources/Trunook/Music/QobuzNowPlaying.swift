import AppKit
import ApplicationServices
import SQLite3
import TrunookXPC

/// Qobuz на Mac отдаёт дорожку своему проигрывателю, но не публикует её
/// в системном Now Playing. Читаем локальную очередь и мини-плеер через AX.
/// Всё чтение идёт в отдельной очереди, только пока Qobuz запущен.
final class QobuzNowPlaying {
    static let bundleID = "com.qobuz.desktop"
    static var runningApp: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
    }

    struct State: Equatable {
        let trackID: Int64
        let position: Double?
        let timestamp: Date?

        private struct Stored<Value: Decodable>: Decodable { let data: Value }
        private struct Queue: Decodable {
            struct Item: Decodable { let trackId: Int64 }
            let currentIndex: Int?
            let shuffled: Bool
            let items: [Item]
            let shuffledItems: [Item]?
        }
        private struct Player: Decodable {
            struct Position: Decodable { let value: Double; let timestamp: Double? }
            let position: Position?
        }
        private struct File: Decodable {
            let playqueue: Stored<Queue>
            let player: Stored<Player>?
        }

        /// Индекс относится к перемешанной очереди, если включено перемешивание.
        /// Позиция и её отметка времени — миллисекунды, как в самом Qobuz.
        static func read(_ data: Data) -> State? {
            guard let file = try? JSONDecoder().decode(File.self, from: data) else { return nil }
            let queue = file.playqueue.data
            let items = queue.shuffled ? (queue.shuffledItems ?? []) : queue.items
            guard let index = queue.currentIndex, items.indices.contains(index), items[index].trackId > 0 else { return nil }
            let position = file.player?.data.position
            return State(trackID: items[index].trackId,
                         position: position.map { max(0, $0.value / 1000) },
                         timestamp: position?.timestamp.map { Date(timeIntervalSince1970: $0 / 1000) })
        }
    }

    struct Link: Equatable {
        let title: String
        let path: String
    }

    struct Metadata: Equatable {
        let title: String
        let artist: String
        let album: String
        let albumID: String

        /// В строке плеера три ссылки: название трека ведёт на альбом,
        /// исполнитель — на свою страницу, затем ссылка на тот же альбом.
        /// Это позволяет отличить текущий трек от карточек в каталоге.
        static func read(_ links: [Link]) -> Metadata? {
            guard links.count == 3, links[0].path.hasPrefix("/album/"),
                  links[1].path.hasPrefix("/artist/"), links[0].path == links[2].path,
                  links.allSatisfy({ !$0.title.isEmpty }) else { return nil }
            let albumID = String(links[0].path.dropFirst("/album/".count))
            guard !albumID.isEmpty, albumID.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
            return Metadata(title: links[0].title, artist: links[1].title,
                            album: links[2].title, albumID: albumID)
        }
    }

    private struct PlayerView {
        let metadata: Metadata
        let slider: AXUIElement
        let titleLink: AXUIElement
        let playing: Bool?
        var position: Double? { QobuzNowPlaying.number(slider, kAXValueAttribute).map { $0 / 1000 } }
        var duration: Double? { QobuzNowPlaying.number(slider, kAXMaxValueAttribute).map { $0 / 1000 } }
    }

    private static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Qobuz", isDirectory: true)
    private let queue = DispatchQueue(label: "com.trunook.qobuz", qos: .utility)
    private var pid: pid_t?
    private var requestedAccessibility = false
    private var enabledAccessibility = false
    private var player: AXUIElement?
    private var cachedTrackID: Int64?
    private var cachedMetadata: Metadata?
    private var cachedDuration: Double?
    private var cachedArtwork: Data?
    private var previousState: State?
    private var lastPlaying = false
    private var lastTrack: NowPlaying?
    private var metadataMismatchAt: Date?

    private static func state() -> State? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("player-0.json")) else { return nil }
        return State.read(data)
    }

    func fetch(debug: Bool = false, _ completion: @escaping (NowPlaying?) -> Void) {
        queue.async {
            completion(self.read(debug: debug))
        }
    }

    private func read(debug: Bool) -> NowPlaying? {
        guard let app = Self.runningApp, let state = Self.state() else {
            if debug { DebugLog.write("Qobuz: приложение или активная очередь отсутствует") }
            reset()
            return nil
        }
        if pid != app.processIdentifier { reset(); pid = app.processIdentifier }
        let view = playerView(of: app)
        if debug { DebugLog.write("Qobuz: очередь прочитана, панель доступна=\(view != nil)") }
        if cachedTrackID != state.trackID {
            cachedTrackID = state.trackID
            cachedMetadata = nil
            cachedDuration = nil
            cachedArtwork = nil
            metadataMismatchAt = nil
            lastPlaying = false
        }
        if let view {
            // Очередь может записаться через долю секунды после обновления UI.
            // Пока эти снимки различаются, не запоминаем чужие метаданные.
            guard Self.state()?.trackID == state.trackID else { return nil }
            if let cachedMetadata, cachedMetadata.title != view.metadata.title,
               previousState?.trackID == state.trackID {
                if metadataMismatchAt == nil { metadataMismatchAt = Date() }
                if let mismatch = metadataMismatchAt, Date().timeIntervalSince(mismatch) < 2 { return lastTrack }
            }
            metadataMismatchAt = nil
            if cachedMetadata != view.metadata { cachedArtwork = nil }
            cachedMetadata = view.metadata
            cachedDuration = view.duration
        } else if cachedMetadata == nil {
            let stored = Self.metadataInLibrary(trackID: state.trackID)
            cachedMetadata = stored?.0
            cachedDuration = stored?.1
        }
        guard let metadata = cachedMetadata else { return nil }
        if cachedArtwork == nil { cachedArtwork = Self.artwork(albumID: metadata.albumID) }

        // Если окно закрыто, файл очереди обновляется при движении позиции.
        // По одной записи нельзя узнать, поставлена ли музыка на паузу.
        let moving = previousState?.trackID == state.trackID
            && (state.position ?? 0) > (previousState?.position ?? 0) + 1
        let fresh = state.timestamp.map { Date().timeIntervalSince($0) < 14 } ?? false
        let playing = view?.playing ?? (fresh && (moving || lastPlaying))
        previousState = state
        lastPlaying = playing
        let now = Date()
        let duration = view?.duration ?? cachedDuration
        let position = view?.position ?? state.position.map { stored in
            guard playing, let timestamp = state.timestamp else { return stored }
            let projected = stored + max(0, now.timeIntervalSince(timestamp))
            return min(projected, duration ?? projected)
        }
        let track = NowPlaying(title: metadata.title, artist: metadata.artist, album: metadata.album,
                               bundleIdentifier: Self.bundleID, trackID: String(state.trackID) + "|" + metadata.title,
                               isPlaying: playing, duration: duration, elapsed: position,
                               playbackRate: playing ? 1 : 0, timestamp: now, artwork: cachedArtwork,
                               seekSupported: false)
        lastTrack = track
        return track
    }

    private func reset() {
        if enabledAccessibility, let pid, Self.runningApp?.processIdentifier == pid {
            let app = AXTree.application(pid: pid)
            AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanFalse)
        }
        pid = nil
        requestedAccessibility = false
        enabledAccessibility = false
        player = nil
        cachedTrackID = nil
        cachedMetadata = nil
        cachedDuration = nil
        cachedArtwork = nil
        previousState = nil
        lastPlaying = false
        lastTrack = nil
        metadataMismatchAt = nil
    }

    /// В Qobuz строка плеера — последний блок веб-области. Не обходим
    /// каталог треков: там могут быть тысячи ссылок и карточек.
    private func playerView(of app: NSRunningApplication) -> PlayerView? {
        guard AXTree.isTrusted else { return nil }
        if let player, let view = Self.view(in: player) { return view }
        player = nil
        let ax = AXTree.application(pid: app.processIdentifier)
        // Electron по умолчанию отдаёт урезанное дерево с пустыми группами.
        // AXManualAccessibility — предусмотренный Electron способ получить
        // полноценное дерево для вспомогательного приложения.
        if !requestedAccessibility {
            requestedAccessibility = true
            var value: CFTypeRef?
            AXUIElementCopyAttributeValue(ax, "AXManualAccessibility" as CFString, &value)
            let result = AXUIElementSetAttributeValue(ax, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            enabledAccessibility = result == .success && (value as? Bool) != true
            DebugLog.write("Qobuz: полное дерево доступности — \(result.rawValue)")
        }
        for window in AXTree.windows(of: ax) {
            // У Electron могут быть разные веб-области в одном окне.
            // Ищем именно основной интерфейс Qobuz, а не скрытые страницы.
            guard let area = Self.mainArea(in: window) else { continue }
            if let root = Self.playerContainer(in: area), let view = Self.view(in: root) {
                player = root
                return view
            }
        }
        return nil
    }

    private static func isPlayerContainer(_ element: AXUIElement) -> Bool {
        AXTree.string(element, "AXDOMIdentifier") == "bottomPlayerContainer"
            || AXTree.string(element, kAXIdentifierAttribute) == "bottomPlayerContainer"
    }

    /// Широким поиском находим нижнюю панель, не читая сначала всё дерево
    /// каталога. Chromium может оставлять дополнительные группы-обёртки.
    private static func playerContainer(in area: AXUIElement) -> AXUIElement? {
        var pending: [AXUIElement] = [area]
        var index = 0
        let deadline = Date().addingTimeInterval(0.5)
        while index < pending.count, index < 400, Date() < deadline {
            let element = pending[index]
            index += 1
            if isPlayerContainer(element) { return element }
            pending.append(contentsOf: AXTree.children(of: element).reversed())
        }
        return nil
    }

    private static func playerNodes(in root: AXUIElement) -> [AXUIElement] {
        var result: [AXUIElement] = []
        func visit(_ element: AXUIElement, depth: Int) {
            guard depth <= 12, result.count < 150 else { return }
            result.append(element)
            for child in AXTree.children(of: element) { visit(child, depth: depth + 1) }
        }
        visit(root, depth: 0)
        return result
    }

    private static func mainArea(in window: AXUIElement) -> AXUIElement? {
        AXTree.firstDescendant(of: window, maxDepth: 6) { element in
            AXTree.role(of: element) == "AXWebArea"
                && AXTree.url(of: element)?.lastPathComponent == "app.html"
        } ?? AXTree.webArea(in: window)
    }

    func stop() { queue.async { self.reset() } }

    private static func view(in root: AXUIElement) -> PlayerView? {
        let children = playerNodes(in: root)
        guard let slider = children.first(where: { AXTree.role(of: $0) == kAXSliderRole }),
              children.contains(where: { AXTree.role(of: $0) == kAXProgressIndicatorRole }) else { return nil }
        let linkElements = children.filter { AXTree.role(of: $0) == "AXLink" }
        guard let metadata = Metadata.read(Array(linkElements.compactMap(Self.link).prefix(3))),
              let titleLink = linkElements.first else { return nil }

        // Иконки транспорта Qobuz 8.x — текстовые символы из своего шрифта.
        // Смотрим их только внутри найденной панели текущего трека.
        let controls = children.filter { AXTree.role(of: $0) == kAXStaticTextRole }
        func control(_ glyph: String) -> AXUIElement? {
            controls.first { AXTree.labels(of: $0).contains(glyph) }
        }
        let pause = control("\u{E939}")
        let play = control("\u{E971}")
        let loading = control("\u{E909}")
        return PlayerView(metadata: metadata, slider: slider, titleLink: titleLink,
                          playing: pause != nil || loading != nil ? true : (play != nil ? false : nil))
    }

    private static func link(_ element: AXUIElement) -> Link? {
        guard AXTree.role(of: element) == "AXLink",
              let url = AXTree.url(of: element) ?? AXTree.string(element, kAXValueAttribute).flatMap(URL.init(string:)),
              let title = AXTree.labels(of: element).first else { return nil }
        return Link(title: title.trimmingCharacters(in: .whitespacesAndNewlines), path: url.path)
    }

    private static func number(_ element: AXUIElement, _ attribute: String) -> Double? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return (value as? NSNumber)?.doubleValue
    }

    /// Треки, сохранённые в библиотеке или загруженные заранее, лежат в SQLite.
    /// Открываем только на чтение; обычные потоковые треки там могут отсутствовать.
    private static func metadataInLibrary(trackID: Int64) -> (Metadata, Double?)? {
        var db: OpaquePointer?
        let result = sqlite3_open_v2(directory.appendingPathComponent("qobuz.db").path,
                                     &db, SQLITE_OPEN_READONLY, nil)
        defer { sqlite3_close(db) }
        guard result == SQLITE_OK else { return nil }
        sqlite3_busy_timeout(db, 100)
        let queries = [
            "SELECT title, track_artists_names, release_name, release_id, duration FROM S_Track WHERE id = ?",
            "SELECT t.title, a.name, al.title, al.id, t.duration FROM L_Track t JOIN L_Artist a ON a.id=t.artist_id JOIN L_Album al ON al.id=t.album_id WHERE t.track_id = ?",
        ]
        for query in queries {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { continue }
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_int64(statement, 1, trackID)
            guard sqlite3_step(statement) == SQLITE_ROW else { continue }
            func text(_ column: Int32) -> String {
                sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
            }
            let title = text(0), artist = text(1).replacingOccurrences(of: "  ", with: ", ")
            guard !title.isEmpty, !artist.isEmpty else { continue }
            return (Metadata(title: title, artist: artist, album: text(2), albumID: text(3)),
                    sqlite3_column_type(statement, 4) == SQLITE_NULL ? nil : sqlite3_column_double(statement, 4))
        }
        return nil
    }

    private static func artwork(albumID: String) -> Data? {
        guard !albumID.isEmpty, albumID.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        return try? Data(contentsOf: directory.appendingPathComponent("tmp/Assets/\(albumID)/small_cover.png"))
    }

    /// Команды адресуются Qobuz. Общая команда MediaRemote могла бы запустить
    /// «Музыку» Apple или переключить чужой трек.
    func send(_ command: MediaCommand, completion: @escaping (Bool) -> Void) {
        queue.async {
            guard let app = Self.runningApp, let view = self.playerView(of: app) else { completion(false); return }
            let key: CGKeyCode
            let flags: CGEventFlags
            switch command {
            case .play where view.playing == true, .pause where view.playing == false:
                completion(true); return
            case .play, .pause, .togglePlayPause: key = 49; flags = []
            case .previousTrack: key = 123; flags = .maskControl
            case .nextTrack: key = 124; flags = .maskControl
            case .stop: completion(false); return
            }
            // AXPress на текстовой иконке возвращает успех, но Electron
            // не переключает трек. У Qobuz есть свои сочетания Space и ⌃←/→.
            let focused = AXUIElementSetAttributeValue(view.titleLink, kAXFocusedAttribute as CFString,
                                                       kCFBooleanTrue) == .success
            guard focused, let source = CGEventSource(stateID: .hidSystemState),
                  let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false) else {
                completion(false); return
            }
            down.flags = flags
            up.flags = flags
            down.postToPid(app.processIdentifier)
            up.postToPid(app.processIdentifier)
            completion(true)
        }
    }

}
