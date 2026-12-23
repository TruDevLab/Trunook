import AppKit
import OSLog

/// На новых macOS системный AV-значок объединяет камеру, микрофон и захват
/// экрана. Его AX-подпись от типа активности не меняется. Пункт управления
/// публикует при изменении этого состояния общедоступные диагностические
/// события. Читаем только их, без попыток получить закрытые данные systemstatusd.
struct PrivacySystemActivity: Equatable {
    let microphone: Bool
    let camera: Bool
    let sharing: Bool
    let bundleIDs: [String]

    static let marker = "Activity icon changed to "
    static let bundlesMarker = "Application bundle IDs changed; activity="
    static let predicate = "subsystem == 'com.apple.controlcenter' AND category == 'audioVideoLA' AND (eventMessage CONTAINS 'Activity icon changed to ' OR eventMessage CONTAINS 'Application bundle IDs changed; activity=')"

    static func parse(_ message: String) -> PrivacySystemActivity? {
        guard message.contains(marker),
              let bundles = message.range(of: " apps="),
              let microphone = flag("anyAppMic", in: message),
              let camera = flag("anyAppCamera", in: message),
              let sharing = flag("anyAppSharingContent", in: message) else { return nil }
        return PrivacySystemActivity(microphone: microphone, camera: camera,
            sharing: sharing || flag("faceTimeScreenSharing", in: message) == true,
            bundleIDs: parseBundles(String(message[bundles.upperBound...])))
    }

    private static func flag(_ name: String, in message: String) -> Bool? {
        if message.contains("\(name)=true") { return true }
        if message.contains("\(name)=false") { return false }
        return nil
    }

    func updatingBundles(from message: String) -> PrivacySystemActivity? {
        guard let start = message.range(of: Self.bundlesMarker),
              let end = message.range(of: " displayable=", range: start.upperBound..<message.endIndex)
        else { return nil }
        let activity = String(message[start.upperBound..<end.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        // ControlCenter может закончить последнюю активность одним событием
        // списка приложений, без отдельной смены значка.
        if activity.isEmpty {
            return PrivacySystemActivity(microphone: false, camera: false, sharing: false, bundleIDs: [])
        }
        return PrivacySystemActivity(microphone: microphone, camera: camera, sharing: sharing,
                                     bundleIDs: Self.parseBundles(activity))
    }

    private static func parseBundles(_ raw: String) -> [String] {
        let ids = raw.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ",")
            .map(String.init)
            .filter { $0.contains(".") && !$0.contains("<") && !$0.contains(" ") }
        return Array(Set(ids)).sorted()
    }

    var activeKinds: Set<PrivacyKind> {
        var result: Set<PrivacyKind> = []
        if microphone { result.insert(.microphone) }
        if camera { result.insert(.camera) }
        if sharing { result.insert(.screen) }
        return result
    }

    /// Единственный новый ресурс и единственное новое приложение — полезная
    /// подсказка, если включение произошло на фоне других активных устройств.
    /// Это совпадение переходов, а не утверждение о точном владельце.
    func newActivityCandidate(after previous: PrivacySystemActivity) -> (PrivacyKind, String)? {
        let addedKinds = activeKinds.subtracting(previous.activeKinds)
        let addedApps = Set(bundleIDs).subtracting(previous.bundleIDs)
        guard previous.activeKinds.isSubset(of: activeKinds),
              Set(previous.bundleIDs).isSubset(of: bundleIDs),
              addedKinds.count == 1, addedApps.count == 1,
              let kind = addedKinds.first, let app = addedApps.first else { return nil }
        return (kind, app)
    }

    static func owner(for id: String) -> PrivacyOwner? {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first,
              !app.isTerminated, let name = app.localizedName else { return nil }
        return PrivacyOwner(pid: app.processIdentifier, name: name)
    }

    var apps: [PrivacyOwner] {
        bundleIDs.compactMap(Self.owner(for:))
    }
}

/// Узко отфильтрованный поток событий, вместо регулярного выполнения
/// `log show`. При недоступном системном журнале остаются CoreAudio, CMIO
/// и доступные элементы Пункта управления.
final class PrivacySystemLog: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.trunook.privacy.log", qos: .utility)
    private let lock = NSLock()
    private var latest: PrivacySystemActivity?
    private var process: Process?
    private var pipe: Pipe?
    private var buffer = Data()
    private var generation = 0
    private var retryAfter = Date.distantPast

    var current: PrivacySystemActivity? { lock.withLock { latest } }

    func ensureRunning() {
        guard #available(macOS 26, *) else { return }
        queue.async { [weak self] in
            guard let self, self.process == nil, Date() >= self.retryAfter else { return }
            self.start()
        }
    }

    func stop() {
        queue.sync {
            self.generation += 1
            self.pipe?.fileHandleForReading.readabilityHandler = nil
            if self.process?.isRunning == true { self.process?.terminate() }
            self.process = nil
            self.pipe = nil
            self.buffer.removeAll()
            self.retryAfter = .distantPast
            self.lock.withLock { self.latest = nil }
        }
    }

    private func start() {
        generation += 1
        let currentGeneration = generation
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/log")
        process.arguments = ["stream", "--style", "compact", "--level", "default",
                             "--timeout", "5m", "--color", "none",
                             "--predicate", PrivacySystemActivity.predicate]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        pipe.fileHandleForReading.readabilityHandler = { [weak self] file in
            let data = file.availableData
            guard !data.isEmpty else {
                file.readabilityHandler = nil
                return
            }
            self?.queue.async { [weak self] in
                guard let self, self.generation == currentGeneration else { return }
                self.consume(data)
            }
        }
        process.terminationHandler = { [weak self] finished in
            let normal = finished.terminationStatus == 0
            self?.queue.async { [weak self] in
                guard let self, self.generation == currentGeneration else { return }
                self.generation += 1
                self.pipe?.fileHandleForReading.readabilityHandler = nil
                self.process = nil
                self.pipe = nil
                self.buffer.removeAll()
                self.retryAfter = normal ? .distantPast : Date().addingTimeInterval(30)
                if !normal { self.lock.withLock { self.latest = nil } }
            }
        }
        do {
            try process.run()
            self.process = process
            self.pipe = pipe
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            retryAfter = Date().addingTimeInterval(60)
            return
        }

        // Первоначальное состояние — последнее событие действующего
        // экземпляра ControlCenter. Поиск выполняется один раз в фоне.
        let before = self.current
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let state = Self.initialState(lookback: before == nil ? 6 * 3600 : 30)
            self?.queue.async { [weak self] in
                guard let self, self.generation == currentGeneration else { return }
                self.lock.withLock { if self.latest == before, let state { self.latest = state } }
            }
        }
    }

    private func consume(_ data: Data) {
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 10) {
            let line = String(decoding: buffer[..<newline], as: UTF8.self)
            buffer.removeSubrange(...newline)
            lock.withLock {
                if let activity = PrivacySystemActivity.parse(line) {
                    latest = activity
                } else if let activity = latest?.updatingBundles(from: line) {
                    latest = activity
                }
            }
        }
        // Защита от неполной/неожиданной строки чужого процесса.
        if buffer.count > 32_768 { buffer.removeAll() }
    }

    private static func initialState(lookback: TimeInterval) -> PrivacySystemActivity? {
        guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.controlcenter").first?.processIdentifier,
              let store = try? OSLogStore.local() else { return nil }
        let predicate = NSPredicate(format: "subsystem == %@ AND category == %@ AND (composedMessage CONTAINS %@ OR composedMessage CONTAINS %@)",
                                    "com.apple.controlcenter", "audioVideoLA",
                                    PrivacySystemActivity.marker, PrivacySystemActivity.bundlesMarker)
        let position = store.position(date: Date().addingTimeInterval(-lookback))
        guard let entries = try? store.getEntries(at: position, matching: predicate) else { return nil }
        var state: PrivacySystemActivity?
        for case let entry as OSLogEntryLog in entries where entry.processIdentifier == pid {
            if let current = PrivacySystemActivity.parse(entry.composedMessage) {
                state = current
            } else if let current = state?.updatingBundles(from: entry.composedMessage) {
                state = current
            }
        }
        return state
    }
}
