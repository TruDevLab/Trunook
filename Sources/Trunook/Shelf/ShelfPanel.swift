import AppKit
import SwiftUI

/// Полка: файлы, отложенные в вырез, чтобы вытащить их в другом окне.
///
/// Плитками, а не строками — в отличие от истории буфера. У файла опознаётся
/// не текст, а вид: миниатюра плюс имя. Ради этого же имя показывается
/// в две строки: у файлов совпадают начала, а различаются хвосты.
struct ShelfPanel: View {
    let items: [ShelfItem]
    let thumbnail: (ShelfItem) -> NSImage
    let metrics: NotchMetrics
    /// Перетаскивание уже над полкой — подсвечиваем, куда ронять.
    let isDropTarget: Bool
    /// Раздел под файлами, пока их держат над полкой.
    let dropZone: ShelfDropZone
    /// Держат одни архивы — второй раздел распаковывает, а не сжимает.
    let dropUnpacks: Bool
    let dropCanConvert: Bool
    let conversion: ShelfConversionPanelState?
    let onChooseConversion: ([URL]) -> Void
    let onConvert: (ConvertOption) -> Void
    let onDismissConversion: () -> Void
    let onRemove: (ShelfItem) -> Void
    let onOpen: (ShelfItem) -> Void
    let onRevealInFinder: (ShelfItem) -> Void
    let onClear: () -> Void
    /// Файл потащили с полки наружу. Нужно контроллеру, чтобы он не закрыл
    /// панель по уходу курсора: уводить курсор — и есть способ вытащить файл.
    let onBeginDragOut: () -> Void
    let onEndDragOut: () -> Void
    let onClose: () -> Void

    /// Ширина считается от сетки, а не задана числом: поле содержимого
    /// отмеряется от чёрного тела, и подобранная под прежнее поле ширина
    /// обрезала бы четвёртую колонку.
    static var width: CGFloat {
        CGFloat(columns) * tileWidth
            + CGFloat(columns - 1) * tileSpacing
            + 2 * NotchStyle.bodyInset
    }
    static var tileWidth: CGFloat { NotchStyle.scaled(96) }
    static var tileHeight: CGFloat { NotchStyle.scaled(78) }
    static var tileSpacing: CGFloat { NotchStyle.gridSpacing }
    private static var zoneWidth: CGFloat {
        (width - 2 * NotchStyle.bodyInset - CGFloat(ShelfDropZone.allCases.count - 1) * tileSpacing)
            / CGFloat(ShelfDropZone.allCases.count)
    }
    static let columns = 4
    /// Сколько рядов видно без прокрутки. Три уже закрывают треть экрана.
    static let visibleRows = 2

    static func height(notchHeight: CGFloat, count: Int) -> CGFloat {
        NotchStyle.height(notchHeight: notchHeight, contentHeight: gridHeight(count: count))
    }

    static func gridHeight(count: Int) -> CGFloat {
        let rows = max(1, min(rowCount(for: count), visibleRows))
        return CGFloat(rows) * tileHeight + CGFloat(rows - 1) * tileSpacing
    }

    static func rowCount(for count: Int) -> Int {
        max(1, Int(ceil(Double(count) / Double(columns))))
    }

    private var columnLayout: [GridItem] {
        Array(
            repeating: GridItem(.fixed(Self.tileWidth), spacing: Self.tileSpacing),
            count: Self.columns
        )
    }

    var body: some View {
        NotchPanel(metrics: metrics, width: Self.width, bodyPadding: NotchStyle.bottomPadding) {
            HStack(spacing: 5) {
                NotchPanelTitle(symbol: "tray.full", title: t("Полка"), tint: Palette.shelf)
                if !items.isEmpty, conversion == nil {
                    NotchPanelCount(value: items.count)
                }
            }
        } trailing: {
            HStack(spacing: 2) {
                if !items.isEmpty, conversion == nil {
                    NotchPanelButton(symbol: "arrow.triangle.2.circlepath", hint: t("Конвертировать всё")) {
                        onChooseConversion(items.map(\.url))
                    }
                    NotchPanelButton(symbol: "trash", hint: t("Очистить полку"), action: onClear)
                }
                // Крестик — общий для всех накладок и всегда последний
                // в крыле: где бы человек ни находился, закрывается панель
                // одинаково и в одном и том же месте.
                NotchPanelButton(symbol: "xmark", hint: t("Закрыть"), action: onClose)
            }
        } content: {
            // Слоями, а не ветвлением: разделы появляются поверх сетки
            // прозрачностью, и тождество вида при этом не меняется.
            ZStack(alignment: .top) {
                Group {
                    if let conversion { conversionContent(conversion) }
                    else if items.isEmpty { empty }
                    else { grid }
                }
                    .opacity(isDropTarget ? 0 : 1)
                    .allowsHitTesting(!isDropTarget)
                zones
                    .opacity(isDropTarget ? 1 : 0)
                    .allowsHitTesting(false)
            }
            // Высота — та, что отвёл расчёт размера: полная сетка, пока
            // держат файлы, иначе — по числу лежащих.
            .frame(height: Self.gridHeight(count: isDropTarget || conversion != nil ? Self.columns * Self.visibleRows : items.count),
                   alignment: .top)
            .clipped()
            .animation(.easeOut(duration: 0.15), value: isDropTarget)
        }
    }

    /// Разделы на время перетаскивания: колонки во всю высоту сетки.
    ///
    /// Колонками, а не плитками в два ряда: раздел узнаёт окно приёма
    /// по одной горизонтали, см. `ShelfDropZone.at`. Высота — полной сетки:
    /// окно приёма раздаётся под полную полку, и панель на время
    /// перетаскивания растёт до того же.
    private var zones: some View {
        HStack(spacing: Self.tileSpacing) {
            ForEach(ShelfDropZone.allCases) { zone in
                zoneTile(zone)
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func zoneTile(_ zone: ShelfDropZone) -> some View {
        let enabled = zone != .convert || dropCanConvert
        let active = enabled && zone == dropZone
        return VStack(spacing: 8) {
            Image(systemName: zone.symbol(unpacks: dropUnpacks))
                .font(.system(size: NotchStyle.font(22), weight: .semibold))
                .foregroundStyle(active ? zone.tint : .white.opacity(NotchStyle.secondaryOpacity))
            Text(zone.title(unpacks: dropUnpacks))
                .font(.system(size: NotchStyle.font(10.5), weight: .medium))
                .foregroundStyle(.white.opacity(active ? NotchStyle.primaryOpacity : NotchStyle.secondaryOpacity))
                .multilineTextAlignment(.center)
                .lineLimit(zone == .convert ? 1 : 2)
                .minimumScaleFactor(0.85)
            if zone == .shelf, !items.isEmpty {
                Text(tf("лежит %d", items.count))
                    .font(.system(size: NotchStyle.font(9)))
                    .foregroundStyle(.white.opacity(NotchStyle.tertiaryOpacity))
            }
        }
        .opacity(enabled ? 1 : 0.38)
        .padding(.horizontal, 4)
        .frame(width: Self.zoneWidth)
        .frame(maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: NotchStyle.tileRadius, style: .continuous)
                .fill(active ? zone.tint.opacity(0.22) : .white.opacity(NotchStyle.tileFill))
        )
        .overlay(
            RoundedRectangle(cornerRadius: NotchStyle.tileRadius, style: .continuous)
                .strokeBorder(zone.tint.opacity(active ? 0.7 : 0), lineWidth: 1)
        )
        .animation(.easeOut(duration: 0.12), value: active)
    }

    @ViewBuilder
    private func conversionContent(_ state: ShelfConversionPanelState) -> some View {
        switch state {
        case .choosing(let request):
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    NotchPanelButton(symbol: "chevron.left", hint: t("Назад"), action: onDismissConversion)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t("Конвертировать в…"))
                            .font(.system(size: NotchStyle.headerFontSize, weight: .semibold))
                        Text(request.urls.count == 1 ? request.urls[0].lastPathComponent : tf("Файлов: %d", request.urls.count))
                            .font(.system(size: NotchStyle.font(10)))
                            .foregroundStyle(.white.opacity(NotchStyle.secondaryOpacity))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.white)
                ScrollView(.vertical) {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 5) {
                        ForEach(request.options) { option in
                            Button { onConvert(option) } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: option.symbol)
                                        .foregroundStyle(Palette.cyan)
                                    Text(option.title)
                                        .lineLimit(2)
                                    Spacer(minLength: 0)
                                }
                                .font(.system(size: NotchStyle.font(10.5), weight: .medium))
                                .foregroundStyle(.white.opacity(NotchStyle.primaryOpacity))
                                .padding(.horizontal, 8)
                                .frame(minHeight: NotchStyle.scaled(34))
                                .background(.white.opacity(NotchStyle.tileFill), in: RoundedRectangle(cornerRadius: NotchStyle.tileRadius))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(PressableStyle())
                        }
                    }
                }
            }
        case .running(let title, let progress, let cancelling):
            VStack(spacing: 10) {
                Text(cancelling ? t("Останавливаю…") : t("Конвертирую…"))
                    .font(.system(size: NotchStyle.headerFontSize, weight: .semibold))
                Text(title)
                    .font(.system(size: NotchStyle.font(11)))
                    .foregroundStyle(.white.opacity(NotchStyle.secondaryOpacity))
                    .lineLimit(1)
                if let progress {
                    ProgressView(value: progress)
                        .tint(Palette.cyan)
                        .frame(maxWidth: 180)
                } else {
                    ProgressView().controlSize(.small)
                }
                Button(t("Остановить"), action: onDismissConversion)
                    .buttonStyle(PressableStyle())
                    .disabled(cancelling)
                    .foregroundStyle(Palette.cyan)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            VStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(Palette.negative)
                Text(t("Не удалось конвертировать"))
                    .font(.system(size: NotchStyle.headerFontSize, weight: .semibold))
                ScrollView(.vertical) {
                    Text(message)
                        .font(.system(size: NotchStyle.font(10)))
                        .foregroundStyle(.white.opacity(NotchStyle.secondaryOpacity))
                        .multilineTextAlignment(.center)
                }
                .frame(maxHeight: 65)
                Button(t("Назад"), action: onDismissConversion)
                    .buttonStyle(PressableStyle())
                    .foregroundStyle(Palette.cyan)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var empty: some View {
        VStack(spacing: 3) {
            Text(t("Полка пуста"))
                .font(.system(size: NotchStyle.headerFontSize, weight: .medium))
                .foregroundStyle(.white.opacity(NotchStyle.secondaryOpacity))
            Text(t("Перетащите файлы на чёлку — они лягут сюда"))
                .font(.system(size: NotchStyle.font(10)))
                .foregroundStyle(.white.opacity(NotchStyle.tertiaryOpacity))
        }
        .frame(maxWidth: .infinity)
        .frame(height: Self.gridHeight(count: 0))
        .background(dropHint)
    }

    private var grid: some View {
        ScrollView(.vertical, showsIndicators: false) {
            LazyVGrid(columns: columnLayout, spacing: Self.tileSpacing) {
                ForEach(items) { tile($0) }
            }
        }
        .frame(height: Self.gridHeight(count: items.count))
        .background(dropHint)
    }

    /// Пунктир под сеткой, пока файл ведут над полкой.
    @ViewBuilder
    private var dropHint: some View {
        RoundedRectangle(cornerRadius: NotchStyle.tileRadius, style: .continuous)
            .strokeBorder(
                Palette.shelf.opacity(isDropTarget ? 0.5 : 0),
                style: StrokeStyle(lineWidth: 1, dash: [4, 3])
            )
            .padding(-4)
            .animation(.easeOut(duration: 0.15), value: isDropTarget)
    }

    private func tile(_ item: ShelfItem) -> some View {
        NotchTile(id: "shelf-" + item.id.uuidString) {
            tileBody(item)
        }
    }

    private func tileBody(_ item: ShelfItem) -> some View {
        VStack(spacing: 4) {
            Image(nsImage: thumbnail(item))
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 34, height: 34)

            Text(item.name)
                .font(.system(size: NotchStyle.font(9.5)))
                .foregroundStyle(.white.opacity(0.9))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .truncationMode(.middle)

            Text(item.subtitle)
                .font(.system(size: NotchStyle.font(8.5)))
                // Ступенью, а не числом по месту: 0.32 давала 2.67:1 —
                // вдвое ниже нормы, притом что это самый мелкий текст
                // в приложении и читать его труднее всего.
                .foregroundStyle(.white.opacity(NotchStyle.tertiaryOpacity))
                .lineLimit(1)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 6)
        .frame(width: Self.tileWidth, height: Self.tileHeight)
        // Нажатие, перетаскивание и правая кнопка — на AppKit: `.onDrag`
        // в вырезе не работает, потому что вырез не становится ключевым
        // окном. Подробности — в `ShelfDragOut`.
        .overlay(
            ShelfDragOut(
                item: item,
                icon: thumbnail(item),
                onBegin: onBeginDragOut,
                // Ушедший файл снимается с полки: она отдаёт его насовсем.
                // Оставшийся — остаётся, иначе запись пропала бы, а файл нет.
                onEnd: { moved in
                    onEndDragOut()
                    if moved { onRemove(item) }
                },
                onClick: { onOpen(item) },
                onReveal: { onRevealInFinder(item) },
                onRemove: { onRemove(item) },
                onConvert: Converters.category(item.url) == nil ? nil : { onChooseConversion([item.url]) }
            )
        )
    }
}
