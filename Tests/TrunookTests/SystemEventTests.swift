import Foundation
import Testing
@testable import Trunook

@Suite("Системные события")
struct SystemEventTests {
    @Test("Смена обоих маршрутов объединяется в одно событие, первая проба и пропущенный ответ тихие")
    func routes() {
        let builtIn = AudioDevice(id: 1, uid: "built-in", name: "Mac")
        let headphones = AudioDevice(id: 2, uid: "headphones", name: "Headphones")
        let mic = AudioDevice(id: 3, uid: "mic", name: "Mic")
        var state = AudioRouteChanges()
        #expect(state.update(output: builtIn, input: builtIn) == nil)
        #expect(state.update(output: headphones, input: mic) == .audio(output: "Headphones", input: "Mic"))
        #expect(state.update(output: nil, input: nil) == nil)
        #expect(state.update(output: headphones, input: mic) == nil)
        #expect(state.update(output: builtIn, input: mic) == .audio(output: "Mac", input: nil))
    }

    @Test("Оповещение при 20% и 5%, повтор только после зарядки")
    func battery() {
        var alerts = BluetoothBatteryAlerts()
        func device(_ percentage: Int) -> BluetoothBattery { .init(id: "1", name: "Mouse", percentage: percentage) }
        #expect(alerts.update([device(21)]).isEmpty)
        #expect(alerts.update([device(20)]) == [.bluetooth(name: "Mouse", percentage: 20)])
        #expect(alerts.update([device(19)]).isEmpty)
        #expect(alerts.update([device(5)]) == [.bluetooth(name: "Mouse", percentage: 5)])
        #expect(alerts.update([device(4)]).isEmpty)
        #expect(alerts.update([device(26)]).isEmpty)
        #expect(alerts.update([device(20)]).count == 1)
    }

    @Test("VPN предупреждает после подтверждённого разрыва, при запуске отключённого VPN предупреждения нет")
    func vpn() throws {
        let header = "Available network connection services in the current set (*=enabled):\n"
        func list(_ status: String) throws -> [VPNConnection] {
            try #require(VPNConnection.parseList(header + "* (\(status))   11111111-2222-3333-4444-555555555555 PPP --> L2TP       \"Test VPN\" [PPP:L2TP]"))
        }
        var state = VPNChanges()
        #expect(try state.update(list("Disconnected")).isEmpty)
        #expect(try state.update(list("Connected")).isEmpty)
        #expect(try state.update(list("Disconnecting")).isEmpty)
        #expect(try state.update(list("Disconnected")) == [.vpn(name: "Test VPN")])
        #expect(try state.update(list("Disconnected")).isEmpty)
        #expect(VPNConnection.parseList("scutil error") == nil)
    }

    @Test("Плашки системных событий вмещают действия без крестика")
    func layouts() {
        let volume = ExternalVolume(url: URL(fileURLWithPath: "/Volumes/Test"), name: "Test", bsdName: "disk99s1", uuid: "test")
        let metrics = NotchMetrics(notchWidth: 185, notchHeight: 32)
        for notice in [SystemNotice.audio(output: "Headphones", input: "Microphone"), .bluetooth(name: "Mouse", percentage: 15), .vpn(name: "Test VPN"), .disk(volume)] {
            let kind = Activity.Kind.systemNotice(notice)
            #expect(Activity(kind: kind).isInteractive)
            #expect(ActivityView.sideButtonCount(kind, notesEnabled: true) == 0)
            #expect(ActivityView.answer(for: kind)?.count == (notice == .disk(volume) ? 2 : 1))
            let layout = ActivityView.layout(for: kind, track: nil, metrics: metrics, notesEnabled: true)
            #expect(layout.textWidth > 40)
            #expect(layout.panelWidth <= metrics.windowSize.width)
        }
    }
}
