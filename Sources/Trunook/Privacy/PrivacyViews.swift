import SwiftUI

extension PrivacyKind {
    var symbol: String {
        switch self {
        case .microphone: return "mic.fill"
        case .camera: return "video.fill"
        case .screen: return "rectangle.on.rectangle"
        case .systemAudio: return "waveform"
        case .unresolved: return "circle.dashed"
        }
    }

    var tint: Color {
        switch self {
        case .microphone: return Palette.amber
        case .camera: return Palette.mint
        case .screen: return Palette.violet
        case .systemAudio: return Palette.cyan
        case .unresolved: return Palette.rose
        }
    }
}

/// Компактная точка помещается в левое крыло полоски.
struct PrivacyDotButton: View {
    let width: CGFloat
    let height: CGFloat
    let onOpen: () -> Void
    @ObservedObject private var motion = MotionPreference.shared

    var body: some View {
        Button(action: onOpen) {
            TimelineView(.periodic(from: .now, by: 0.65)) { context in
                let lit = Int(context.date.timeIntervalSinceReferenceDate / 0.65).isMultiple(of: 2)
                Circle()
                    .fill(Palette.negative)
                    .frame(width: 8, height: 8)
                    // В узком крыле оставляем запас от скруглённого края.
                    .offset(x: max(0, 29 - width / 2))
                    .opacity(motion.reduceMotion || lit ? 1 : 0.36)
                    .animation(motion.reduceMotion ? nil : .easeInOut(duration: 0.25), value: lit)
            }
            .frame(width: width, height: height)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .notchHint(t("Активность устройств"))
    }
}

/// Самостоятельная полоска, когда других компактных состояний нет.
struct PrivacyChipView: View {
    let metrics: NotchMetrics
    let onOpen: () -> Void

    static let sideWidth: CGFloat = 42
    static func width(metrics: NotchMetrics) -> CGFloat { metrics.notchWidth + 2 * sideWidth }

    var body: some View {
        CompactChip(metrics: metrics, sideWidth: Self.sideWidth, onOpen: onOpen, onOpenPrivacy: onOpen) {
            EmptyView()
        } trailing: {
            Color.clear
        }
    }

    static func duration(since: Date, at date: Date) -> String {
        let minutes = max(0, Int(date.timeIntervalSince(since) / 60))
        if minutes >= 60 { return tf("%d ч", minutes / 60) }
        return minutes == 0 ? t("Сейчас") : tf("%d мин", minutes)
    }
}

/// Детали использования — из значка. Названия процессов отображаются только
/// когда CoreAudio действительно сообщил PID; иначе остаются сведения macOS.
struct PrivacyPanel: View {
    let usages: [PrivacyUsage]
    let metrics: NotchMetrics
    let systemApps: [PrivacyOwner]
    let onOpenOwner: (PrivacyOwner) -> Void
    let onOpenSettings: (PrivacyKind) -> Void
    let onShowSystemDetails: () -> Void
    let onClose: () -> Void

    private static let rowHeight: CGFloat = 38
    private static let spacing: CGFloat = 5

    static func width(metrics: NotchMetrics) -> CGFloat {
        max(420, metrics.notchWidth + 210)
    }

    static func height(notchHeight: CGFloat, usages: [PrivacyUsage]) -> CGFloat {
        let rows = max(1, usages.count)
        let details = usages.contains { $0.owners.isEmpty } ? 31 + spacing : 0
        return NotchStyle.height(notchHeight: notchHeight,
                                contentHeight: CGFloat(rows) * rowHeight + CGFloat(rows - 1) * spacing + details)
    }

    var body: some View {
        NotchPanel(metrics: metrics, width: Self.width(metrics: metrics)) {
            NotchPanelTitle(symbol: "lock.shield", title: t("Устройства"), tint: Palette.mint)
        } trailing: {
            NotchPanelButton(symbol: "xmark", hint: t("Закрыть"), action: onClose)
        } content: {
            VStack(spacing: Self.spacing) {
                if usages.isEmpty {
                    Text(t("Активность устройств не обнаружена"))
                        .font(.system(size: NotchStyle.headerFontSize))
                        .foregroundStyle(.white.opacity(NotchStyle.secondaryOpacity))
                        .frame(maxWidth: .infinity)
                        .frame(height: Self.rowHeight)
                } else {
                    ForEach(usages) { usage in row(usage) }
                    if usages.contains(where: { $0.owners.isEmpty }) { systemDetails }
                }
            }
        }
    }

    private var systemDetails: some View {
        Button(action: onShowSystemDetails) {
            HStack(spacing: 6) {
                Image(systemName: "switch.2")
                    .foregroundStyle(Palette.cyan)
                VStack(alignment: .leading, spacing: 2) {
                    Text(t("Показать приложения в Пункте управления"))
                        .font(.system(size: NotchStyle.font(10), weight: .medium))
                        .foregroundStyle(.white)
                    if !systemApps.isEmpty {
                        Text(systemApps.map(\.name).joined(separator: ", "))
                            .font(.system(size: NotchStyle.font(9)))
                            .foregroundStyle(.white.opacity(NotchStyle.secondaryOpacity))
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.right")
                    .foregroundStyle(.white.opacity(NotchStyle.secondaryOpacity))
            }
            .padding(.horizontal, 8)
            .frame(height: 31)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .surface(.tile, in: RoundedRectangle(cornerRadius: NotchStyle.tileRadius), glass: Surface.inNotch)
    }

    private func ownerText(_ usage: PrivacyUsage) -> String {
        if !usage.owners.isEmpty { return usage.owners.map(\.name).joined(separator: ", ") }
        if !usage.suggestedOwners.isEmpty {
            return tf("Возможно: %@", usage.suggestedOwners.map(\.name).joined(separator: ", "))
        }
        return t("Приложение не определено")
    }

    private func row(_ usage: PrivacyUsage) -> some View {
        HStack(spacing: 9) {
            Image(systemName: usage.kind.symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(usage.kind.tint)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 3) {
                Text(usage.kind.title)
                    .font(.system(size: NotchStyle.headerFontSize, weight: .medium))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(ownerText(usage))
                    .font(.system(size: NotchStyle.font(10)))
                    .foregroundStyle(.white.opacity(NotchStyle.secondaryOpacity))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            TimelineView(.periodic(from: usage.since, by: 30)) { context in
                Text(PrivacyChipView.duration(since: usage.since, at: context.date))
                    .font(.system(size: NotchStyle.font(10)).monospacedDigit())
                    .foregroundStyle(.white.opacity(NotchStyle.secondaryOpacity))
                    .lineLimit(1)
            }
            if usage.owners.count == 1, let owner = usage.owners.first {
                NotchPanelButton(symbol: "arrow.up.forward.app", hint: t("Открыть приложение")) {
                    onOpenOwner(owner)
                }
            }
            NotchPanelButton(symbol: "gearshape", hint: t("Открыть настройки конфиденциальности")) {
                onOpenSettings(usage.kind)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: Self.rowHeight)
        .surface(.tile, in: RoundedRectangle(cornerRadius: NotchStyle.tileRadius), glass: Surface.inNotch)
    }
}
