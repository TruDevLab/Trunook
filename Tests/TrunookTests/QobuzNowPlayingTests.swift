import Foundation
import Testing
import TrunookXPC
@testable import Trunook

@Suite("Текущий трек Qobuz")
struct QobuzNowPlayingTests {
    @Test("Позиция в миллисекундах и индекс обычной очереди")
    func очередь() throws {
        let data = Data("""
        {"player":{"data":{"position":{"value":12000,"timestamp":1700000000000}}},
         "playqueue":{"data":{"currentIndex":1,"shuffled":false,
           "items":[{"trackId":123},{"trackId":456}],"shuffledItems":[]}}}
        """.utf8)
        let state = try #require(QobuzNowPlaying.State.read(data))
        #expect(state.trackID == 456)
        #expect(state.position == 12)
        #expect(state.timestamp == Date(timeIntervalSince1970: 1700000000))
    }

    @Test("Перемешанная очередь и выход за её границы")
    func перемешивание() {
        let data = Data("""
        {"playqueue":{"data":{"currentIndex":0,"shuffled":true,
         "items":[{"trackId":123}],"shuffledItems":[{"trackId":456}]}}}
        """.utf8)
        #expect(QobuzNowPlaying.State.read(data)?.trackID == 456)
        let empty = Data("""
        {"playqueue":{"data":{"currentIndex":2,"shuffled":true,
         "items":[{"trackId":123}],"shuffledItems":[{"trackId":456}]}}}
        """.utf8)
        #expect(QobuzNowPlaying.State.read(empty) == nil)
        #expect(QobuzNowPlaying.State.read(Data("{".utf8)) == nil)
    }

    @Test("Три ссылки мини-плеера распознаются, ссылки разных альбомов — нет")
    func метаданные() throws {
        let links = [
            QobuzNowPlaying.Link(title: "Песня", path: "/album/abc123"),
            QobuzNowPlaying.Link(title: "Исполнитель", path: "/artist/456"),
            QobuzNowPlaying.Link(title: "Альбом", path: "/album/abc123"),
        ]
        let metadata = try #require(QobuzNowPlaying.Metadata.read(links))
        #expect(metadata.title == "Песня")
        #expect(metadata.artist == "Исполнитель")
        #expect(metadata.albumID == "abc123")
        var catalog = links
        catalog[2] = .init(title: "Другой альбом", path: "/album/other")
        #expect(QobuzNowPlaying.Metadata.read(catalog) == nil)
    }

    @Test("Плеер с чтением позиции, но без перемотки, не оставляет места под её кнопки")
    func перемотка() {
        let local = NowPlaying(title: "Песня", artist: "Исполнитель",
                               bundleIdentifier: QobuzNowPlaying.bundleID, isPlaying: true,
                               duration: 180, elapsed: 25, seekSupported: false)
        #expect(PreviewPanel.skipRoom(local) == 0)
        let system = NowPlaying(title: "Песня", artist: "Исполнитель", isPlaying: true,
                                duration: 180, elapsed: 25)
        #expect(PreviewPanel.skipRoom(system) > 0)
    }
}
