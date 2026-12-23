import Foundation
import Combine
import AppKit
import SwiftUI
import TrunookXPC

/// Клиент XPC-хелпера. Вся работа с приватным MediaRemote вынесена в отдельный
/// процесс, поэтому если Apple закроет обход — падать будет только он.
final class MusicClient: NSObject, ObservableObject, TrunookHelperClientProtocol {
    @Published private(set) var nowPlaying: NowPlaying?
    @Published private(set) var status: String = "не подключён"

    /// Преобладающий цвет обложки — им красится полоса воспроизведения.
    /// `nil` — обложки нет или она серая.
    ///
    /// Считается здесь, а не в теле полосы, и причина не в скорости самой
    /// по себе. Полоса перерисовывается тридцать раз в секунду, потому что
    /// движется; обложка за это время не меняется ни разу. Разбор картинки
    /// в теле вида означал бы двести пятьдесят шесть пикселей на каждый кадр
    /// ради ответа, известного с начала трека.
    @Published private(set) var artworkTint: Color?

    /// Обложка, по которой посчитан `artworkTint`. Хранится, чтобы не разбирать
    /// одну и ту же картинку дважды.
    private var tintSource: Data?

    /// Срабатывает при смене трека, но не при первом чтении: показывать
    /// плашку о «новом» треке сразу после запуска приложения незачем.
    var onTrackChanged: ((NowPlaying) -> Void)?
    private var hasLoadedOnce = false
    /// Когда последний раз приходили непустые сведения.
    private var lastNonEmptyAt = Date.distantPast
    /// Номер запроса. Ответы XPC приходят не по порядку, и без нумерации
    /// поздний ответ на ранний запрос затирает более свежие сведения.
    private var issuedRequests: UInt64 = 0
    private var appliedRequest: UInt64 = 0

    private var connection: NSXPCConnection?
    private let qobuz = QobuzNowPlaying()
    private var usesQobuzFallback = false
    private var pollTimer: PowerAwareTimer?
    private var burstTimers: [Timer] = []
    private var qobuzObservations: [NSObjectProtocol] = []

    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    func debugQobuz() {
        qobuz.fetch(debug: true) { [weak self] track in
            DispatchQueue.main.async {
                guard let self else { return }
                if let track {
                    DebugLog.write("Qobuz: трек найден, играет=\(track.isPlaying), позиция=\(track.elapsed ?? -1), длительность=\(track.duration ?? -1), обложка=\(track.artwork != nil)")
                } else {
                    DebugLog.write("Qobuz: текущий трек не прочитан")
                }
                DebugLog.write("Qobuz: выбранный источник — \(self.nowPlaying?.bundleIdentifier ?? "нет"), локальный=\(self.usesQobuzFallback)")
            }
        }
        proxy()?.fetchNowPlaying { [weak self] data in
            guard let self else { return }
            let system = data.flatMap { try? self.decoder.decode(NowPlaying.self, from: $0) }
            DebugLog.write("Qobuz: MediaRemote — \(system?.bundleIdentifier ?? "нет"), играет=\(system?.isPlaying == true), трек=\(system?.title != nil)")
        }
    }

    func start() {
        connect()
        refresh()
        schedulePolling()
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            qobuzObservations.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                guard let self, let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      app.bundleIdentifier == QobuzNowPlaying.bundleID else { return }
                if name == NSWorkspace.didTerminateApplicationNotification { self.qobuz.stop() }
                self.schedulePolling()
                self.refresh()
            })
        }
    }

    private func schedulePolling() {
        // Уведомления MediaRemote приходят не про всё — например, движение
        // ползунка внутри трека молчит. Подстраховываемся редким опросом.
        // В энергосбережении — раз в полминуты: уведомления MediaRemote
        // приходят и так, опрос лишь подстраховка (`ENERGY.md`, Р3).
        // Qobuz не присылает системные уведомления даже при смене песни,
        // поэтому пока он запущен, оставляем пятисекундный опрос и на батарее.
        pollTimer?.invalidate()
        let savingInterval: TimeInterval = QobuzNowPlaying.runningApp == nil ? 30 : 5
        pollTimer = PowerAwareTimer(every: 5, whenSaving: savingInterval) { [weak self] in
            self?.refresh()
        }
    }

    func stop() {
        if !qobuzObservations.isEmpty {
            qobuzObservations.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
            qobuzObservations.removeAll()
        }
        pollTimer?.invalidate()
        pollTimer = nil
        burstTimers.forEach { $0.invalidate() }
        burstTimers.removeAll()
        proxy()?.stopObserving()
        connection?.invalidate()
        connection = nil
        qobuz.stop()
        issuedRequests += 1
        appliedRequest = issuedRequests
    }

    private func connect() {
        let connection = NSXPCConnection(serviceName: trunookHelperServiceName)
        connection.remoteObjectInterface = NSXPCInterface(with: TrunookHelperProtocol.self)
        connection.exportedInterface = NSXPCInterface(with: TrunookHelperClientProtocol.self)
        connection.exportedObject = self
        connection.invalidationHandler = { [weak self] in
            DispatchQueue.main.async { self?.status = "хелпер недоступен" }
        }
        connection.interruptionHandler = { [weak self] in
            DispatchQueue.main.async { self?.status = "хелпер перезапускается" }
        }
        connection.resume()
        self.connection = connection
        proxy()?.startObserving()
    }

    private func proxy() -> TrunookHelperProtocol? {
        connection?.remoteObjectProxyWithErrorHandler { [weak self] error in
            DispatchQueue.main.async {
                self?.status = "ошибка XPC: \(error.localizedDescription)"
            }
        } as? TrunookHelperProtocol
    }

    func refresh() {
        guard let proxy = proxy() else {
            status = "хелпер не отвечает"
            return
        }
        issuedRequests += 1
        let sequence = issuedRequests
        proxy.fetchNowPlaying { [weak self] data in
            self?.apply(data, sequence: sequence)
        }
    }

    func send(_ command: MediaCommand) {
        if usesQobuzFallback {
            qobuz.send(command) { [weak self] ok in
                if !ok { DebugLog.write("музыка: Qobuz не принял команду \(command.rawValue)") }
                DispatchQueue.main.async { self?.refreshBurst() }
            }
            return
        }
        proxy()?.send(command: command.rawValue) { [weak self] ok in
            guard ok else { return }
            DispatchQueue.main.async { self?.refreshBurst() }
        }
    }

    /// Перемотать на `delta` секунд от нынешней позиции — назад со знаком
    /// минус. Позиция считается на сейчас (`NowPlaying.position`), а не берётся
    /// из последнего опроса: между опросами трек ушёл вперёд.
    func skip(by delta: Double) {
        guard let track = nowPlaying, track.seekSupported != false, let position = track.position() else { return }
        var target = max(0, position + delta)
        if let duration = track.duration { target = min(target, max(0, duration - 1)) }
        seek(to: target)
    }

    func seek(to seconds: Double) {
        guard !usesQobuzFallback, nowPlaying?.seekSupported != false else { return }
        proxy()?.setElapsed(seconds) { [weak self] _ in
            DispatchQueue.main.async { self?.refreshBurst() }
        }
    }

    /// Серия чтений после команды вместо одного через фиксированную паузу.
    ///
    /// MediaRemote обновляет сведения не мгновенно и не за один шаг: сперва
    /// меняются название и исполнитель, обложка приезжает отдельно и позже.
    /// Единственное чтение через 0.3 с успевало застать промежуточное
    /// состояние — старую обложку рядом с новым названием — и держало его
    /// до следующего планового опроса через пять секунд.
    private func refreshBurst() {
        burstTimers.forEach { $0.invalidate() }
        burstTimers.removeAll()

        // Короткая серия: основной канал — уведомления от системы, это лишь
        // подстраховка на случай, если конкретный плеер их не рассылает.
        for delay in [0.3, 1.0, 2.0] {
            let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
                self?.refresh()
            }
            RunLoop.main.add(timer, forMode: .common)
            burstTimers.append(timer)
        }
    }

    // MARK: - Обратный канал от хелпера

    /// Пересчитать цвет обложки.
    ///
    /// Только когда обложка действительно другая. Сравнение по самим байтам,
    /// а не по признаку «сменился трек»: у альбома обложка одна на все треки,
    /// и разбирать её заново на каждой песне незачем. Обратный случай тоже
    /// бывает — плеер присылает обложку не сразу, а через секунду после
    /// названия, и тогда трек тот же, а картинка новая.
    private func updateTint(for track: NowPlaying?, isNewTrack: Bool) {
        let artwork = track?.artwork
        guard artwork != tintSource || (isNewTrack && artwork == nil) else { return }
        tintSource = artwork
        artworkTint = ArtworkTint.color(from: artwork)
    }

    func nowPlayingDidChange(_ payload: Data?) {
        // Хелпер прислал свежие сведения по собственному почину — считаем их
        // новее всех запросов, отправленных до этого момента.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.issuedRequests += 1
            self.apply(payload, sequence: self.issuedRequests)
        }
    }

    private func apply(_ data: Data?, sequence: UInt64) {
        let snapshot = data.flatMap { try? decoder.decode(NowPlaying.self, from: $0) }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            guard sequence >= self.appliedRequest else { return }
            // Системный играющий трек всегда в приоритете. Пока он на паузе
            // или вовсе отсутствует, проверяем Qobuz, который не публикует
            // свою очередь в MediaRemote.
            if snapshot?.isPlaying != true, snapshot?.bundleIdentifier != QobuzNowPlaying.bundleID,
               QobuzNowPlaying.runningApp != nil {
                self.qobuz.fetch { [weak self] localTrack in
                    DispatchQueue.main.async {
                        guard let self else { return }
                        let useLocal = localTrack != nil && (snapshot == nil || snapshot?.isEmpty == true
                            || localTrack?.isPlaying == true || self.usesQobuzFallback)
                        self.applySnapshot(useLocal ? localTrack : snapshot, sequence: sequence, qobuzFallback: useLocal)
                    }
                }
            } else {
                self.applySnapshot(snapshot, sequence: sequence, qobuzFallback: false)
            }
        }
    }

    private func applySnapshot(_ snapshot: NowPlaying?, sequence: UInt64, qobuzFallback: Bool) {
        guard sequence >= appliedRequest, connection != nil else { return }
        appliedRequest = sequence
        guard usesQobuzFallback != qobuzFallback || isFresh(snapshot) else { return }
        guard self.accept(snapshot) else { return }

        let previous = self.nowPlaying
        let isNewTrack = !Self.isSameTrack(snapshot, previous) || usesQobuzFallback != qobuzFallback
        self.usesQobuzFallback = qobuzFallback

        var merged = snapshot
        if !isNewTrack, let previous {
            Self.carryOver(from: previous, into: &merged)
        }

        // Сравнение перед записью: `@Published` шлёт изменение и при том же
        // значении, а опрос раз в пять секунд почти всегда приносит то же
        // самое — и каждый раз пересобирал вырез на всех экранах
        // (`ENERGY.md`, О4).
        if merged != previous { self.nowPlaying = merged }
        let status = merged == nil ? "ничего не играет" : "подключён"
        if status != self.status { self.status = status }
        self.updateTint(for: merged, isNewTrack: isNewTrack)

        if let merged, isNewTrack, self.hasLoadedOnce, !merged.isEmpty {
            DebugLog.write(
                "музыка: «\(previous?.title ?? "—")» / \(previous?.artist ?? "—")"
                + " → «\(merged.title ?? "?")» / \(merged.artist ?? "—")"
            )
            self.onTrackChanged?(merged)
        } else if !isNewTrack, previous?.artist != merged?.artist {
            DebugLog.write("музыка: исполнитель уточнён "
                           + "\(previous?.artist ?? "—") → \(merged?.artist ?? "—")")
        }
        self.hasLoadedOnce = true
    }

    /// Отсеивает пустые ответы, приходящие в момент смены трека.
    ///
    /// MediaRemote отдаёт пустоту между старыми и новыми сведениями. Принимая
    /// её как есть, трек на мгновение «пропадает», а вернувшись, считается
    /// новым — и плашка о смене выскакивает дважды подряд.
    ///
    /// Считать пустые ответы подряд не годится: в момент переключения их
    /// прилетает сразу несколько, потому что в полёте одновременно несколько
    /// запросов. Поэтому решает не счётчик, а время: пустота признаётся
    /// настоящей, только если длится дольше окна переключения.
    private func accept(_ snapshot: NowPlaying?) -> Bool {
        let isEmpty = snapshot == nil || snapshot?.isEmpty == true
        guard isEmpty else {
            lastNonEmptyAt = Date()
            return true
        }
        guard nowPlaying != nil else { return true }

        guard Date().timeIntervalSince(lastNonEmptyAt) >= Self.emptyGracePeriod else {
            return false
        }
        DebugLog.write("музыка: воспроизведение остановлено")
        return true
    }

    /// Сколько терпим пустоту, прежде чем признать её остановкой.
    private static let emptyGracePeriod: TimeInterval = 2

    /// Тот же самый трек или уже другой.
    ///
    /// Исполнителя в сравнении нет намеренно. MediaRemote отдаёт сведения
    /// порциями и в момент переключения успевает сообщить новое название
    /// со старым исполнителем — проверено в журнале: «мы с тобой как будто»
    /// приезжало с исполнителем предыдущего трека и лишь через полсекунды
    /// исправлялось. Сравнение по исполнителю считало бы это второй сменой
    /// трека, и плашка выскакивала бы дважды.
    ///
    /// Когда плеер сообщает собственный идентификатор, полагаемся на него:
    /// он единственный различает одноимённые треки подряд.
    private static func isSameTrack(_ lhs: NowPlaying?, _ rhs: NowPlaying?) -> Bool {
        guard let lhs, let rhs else { return lhs == nil && rhs == nil }
        if let left = lhs.bundleIdentifier, let right = rhs.bundleIdentifier, left != right { return false }
        if let left = lhs.trackID, let right = rhs.trackID {
            return left == right
        }
        return lhs.title == rhs.title
    }

    /// Переносит поля, которых в новом ответе ещё нет.
    ///
    /// Часть ответов по тому же треку возвращается без обложки, исполнителя
    /// или длительности. Принимая их как есть, мы бы гасили уже показанное.
    private static func carryOver(from previous: NowPlaying, into snapshot: inout NowPlaying?) {
        guard snapshot != nil else { return }
        if snapshot?.artwork == nil { snapshot?.artwork = previous.artwork }
        if snapshot?.artist?.isEmpty ?? true { snapshot?.artist = previous.artist }
        if snapshot?.album?.isEmpty ?? true { snapshot?.album = previous.album }
        if snapshot?.duration == nil { snapshot?.duration = previous.duration }
    }

    /// Отбрасывает устаревшие сведения по отметке времени самого MediaRemote.
    ///
    /// Порядок отправки запросов — лишь косвенный признак свежести: ответ
    /// может прийти позже, но содержать более раннее состояние. У сведений
    /// есть собственная отметка, и она надёжнее любых наших догадок.
    private func isFresh(_ snapshot: NowPlaying?) -> Bool {
        if let incoming = snapshot?.bundleIdentifier, let current = nowPlaying?.bundleIdentifier, incoming != current {
            return true
        }
        guard let incoming = snapshot?.timestamp,
              let current = nowPlaying?.timestamp
        else { return true }

        guard incoming >= current else {
            DebugLog.write("музыка: устаревший ответ отброшен")
            return false
        }
        return true
    }
}
