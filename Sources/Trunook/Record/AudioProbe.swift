import TrunookXPC
import AudioToolbox
import AVFoundation
import CoreAudio
import Foundation
import Speech

/// Проба: что из захвата звука и расшифровки доступно **этому** приложению.
///
/// Отдельным заходом, а не проверкой по ходу работы, и на то есть прямая
/// причина из `DEVELOPMENT.md` («Голоса Siri третьим приложениям не отдают»):
/// доступность служб `AVFoundation` и `Speech` зависит от того, кто
/// спрашивает. Скрипт под интерпретатором подписан Apple и отвечает не то,
/// что ответит собранный бинарник со своей подписью. Поэтому проба живёт
/// внутри приложения и вызывается отладочным событием.
///
/// Пишет в журнал и ничего не меняет: ни устройства, ни настроек.
enum AudioProbe {
    static func run() {
        DebugLog.write("проба звука: начали")
        listDevices()
        probeSpeech()
    }

    // MARK: - Устройства

    private static func listDevices() {
        let outputs = AudioDevices.outputs()
        let inputs = AudioDevices.inputs()
        DebugLog.write("проба звука: вывод — \(names(outputs))")
        DebugLog.write("проба звука: ввод — \(names(inputs))")
        DebugLog.write("проба звука: сейчас вывод \(AudioDevices.defaultOutput?.name ?? "—"), "
            + "ввод \(AudioDevices.defaultInput?.name ?? "—")")
    }

    private static func names(_ devices: [AudioDevice]) -> String {
        devices.isEmpty ? "ничего" : devices.map(\.name).joined(separator: ", ")
    }

    // MARK: - Расшифровка

    private static func probeSpeech() {
        guard #available(macOS 26, *) else {
            DebugLog.write("проба звука: расшифровка требует macOS 26, здесь "
                + "\(ProcessInfo.processInfo.operatingSystemVersionString)")
            return
        }
        Task {
            DebugLog.write("проба звука: SpeechTranscriber доступен — \(SpeechTranscriber.isAvailable)")
            let supported = await SpeechTranscriber.supportedLocales
            let installed = await SpeechTranscriber.installedLocales
            DebugLog.write("проба звука: языков поддержано \(supported.count), "
                + "установлено \(installed.count) — \(codes(installed))")
            DebugLog.write("проба звука: поддержаны — \(codes(supported))")

            // Второй модуль расшифровки: у него свой список языков, и он
            // бывает шире. Если чат-модель проекта говорит по-русски,
            // а расшифровка нет — это надо знать до, а не после.
            let dictation = await DictationTranscriber.supportedLocales
            DebugLog.write("проба звука: диктовка поддерживает \(dictation.count) — \(codes(dictation))")

            for code in ["ru-RU", "en-US"] {
                let locale = Locale(identifier: code)
                let match = await SpeechTranscriber.supportedLocale(equivalentTo: locale)
                guard let match else {
                    DebugLog.write("проба звука: \(code) не поддержан вовсе")
                    continue
                }
                let module = SpeechTranscriber(locale: match, preset: .transcription)
                let status = await AssetInventory.status(forModules: [module])
                DebugLog.write("проба звука: \(code) → \(match.identifier), набор \(name(of: status))")
            }

            for code in ["ru-RU", "en-US"] {
                let locale = Locale(identifier: code)
                guard let match = await DictationTranscriber.supportedLocale(equivalentTo: locale)
                else {
                    DebugLog.write("проба звука: диктовка \(code) не поддержана")
                    continue
                }
                let module = DictationTranscriber(locale: match, preset: .longDictation)
                let status = await AssetInventory.status(forModules: [module])
                DebugLog.write("проба звука: диктовка \(code) → \(match.identifier), "
                    + "набор \(name(of: status))")
            }
        }
    }

    @available(macOS 26, *)
    private static func codes(_ locales: [Locale]) -> String {
        locales.isEmpty ? "ничего" : locales.map(\.identifier).joined(separator: ", ")
    }

    /// Состояние набора по-русски: в журнал смотрит человек, а не машина.
    @available(macOS 26, *)
    private static func name(of status: AssetInventory.Status) -> String {
        switch status {
        case .installed: return "установлен"
        case .downloading: return "качается"
        case .supported: return "есть, но не скачан"
        case .unsupported: return "недоступен"
        @unknown default: return "неизвестно"
        }
    }
}
