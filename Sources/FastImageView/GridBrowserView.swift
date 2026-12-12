import AppKit
import SwiftUI
import FastImageViewCore

// MARK: - 缩放状态

/// 网格每行张数状态。加减号直接切换档位，格子宽度由档位和可用宽度换算。
@MainActor
@Observable
final class GridZoomController {
    /// 当前档位（每行张数），会写入 UserDefaults。
    private(set) var columns: Int
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = defaults.object(forKey: GridColumnCount.defaultsKey) as? Int
            ?? GridColumnCount.defaultCount
        columns = GridColumnCount.clamped(stored)
    }

    /// 工具栏减号（`delta < 0`，格子变小）或加号（`delta > 0`，格子变大）。
    func step(by delta: Int) {
        let next = GridColumnCount.stepped(columns, by: delta)
        guard next != columns else { return }
        columns = next
        defaults.set(columns, forKey: GridColumnCount.defaultsKey)
    }
}

// MARK: - 图片显示模式

/// 网格图片显示模式（原比例 / 占满单格），会写入 UserDefaults。
@MainActor
@Observable
final class GridImageDisplayController {
    /// 当前模式，切换后立即持久化。
    private(set) var mode: GridImageDisplay
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        mode = GridImageDisplay(defaults: defaults)
    }

    /// 在「原比例」和「占满单格」之间切换。
    func toggle() {
        mode = mode.toggled
        mode.save(to: defaults)
    }
}

/// 工具栏与辅助功能用的中文名称和图标。
extension GridImageDisplay {
    var title: String {
        switch self {
        case .original: return "原比例"
        case .fillSquare: return "占满单格"
        }
    }

    var systemImage: String {
        switch self {
        case .original: return "aspectratio"
        case .fillSquare: return "square"
        }
    }
}

// MARK: - 网格

/// 缩略图网格。格子宽度来自 `GridZoomController`，视图本身不决定列数。
struct GridBrowserView: View {
    @Environment(\.appTheme) private var theme
    @Bindable var model: BrowserModel
    var zoom: GridZoomController
    var display: GridImageDisplayController
    var makeMenu: (ImageFile) -> NSMenu

    var body: some View {
        if model.catalog.filtered.isEmpty {
            StatePlaceholder(
                icon: "photo.on.rectangle.angled",
                message: "没有匹配的图片",
                actionTitle: "清除筛选",
                action: clearFilters
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            gridScroller
        }
    }

    private var gridScroller: some View {
        let spacing = Double(theme.gridSpacing)
        let margin = Double(theme.spacingLG)
        return GeometryReader { geo in
            let available = max(0, Double(geo.size.width) - margin * 2)
            ScrollViewReader { proxy in
                ScrollView {
                    ZoomGridContent(
                        model: model,
                        files: model.catalog.filtered,
                        displayMode: display.mode,
                        width: GridZoom.restingWidth(
                            columns: zoom.columns,
                            availableWidth: available,
                            spacing: spacing
                        ),
                        availableWidth: available,
                        spacing: spacing,
                        margin: margin,
                        makeMenu: makeMenu
                    )
                }
                .onAppear {
                    revealSelection(using: proxy)
                }
                .onChange(of: model.catalog.selectionID) { _, _ in
                    revealSelection(using: proxy)
                }
            }
        }
    }

    private func revealSelection(using proxy: ScrollViewProxy) {
        guard model.mode == .grid, let id = model.catalog.selectionID else { return }
        proxy.scrollTo(id)
    }

    private func clearFilters() {
        model.setKeyword("")
        let formats = model.catalog.selectedFormats
        for format in formats {
            model.toggleFormat(format)
        }
        model.clearRatingFilter()
    }
}

/// 网格内容。`width` 是当前格子宽度，列数由它和可用宽度推出来。
private struct ZoomGridContent: View {
    @Bindable var model: BrowserModel
    /// 由外层算好再传进来，避免每次重排都重新过滤整个目录。
    let files: [ImageFile]
    let displayMode: GridImageDisplay
    let width: Double
    let availableWidth: Double
    let spacing: Double
    let margin: Double
    let makeMenu: (ImageFile) -> NSMenu

    var body: some View {
        let columns = GridZoom.columnCount(tileWidth: width, availableWidth: availableWidth, spacing: spacing)
        let showsFormatBadge = !GridColumnCount.hidesFormatBadge(columns: columns)
        LazyVGrid(
            columns: Array(repeating: GridItem(.fixed(width), spacing: CGFloat(spacing)), count: columns),
            spacing: CGFloat(spacing)
        ) {
            ForEach(files) { file in
                GridCell(
                    model: model,
                    file: file,
                    displayMode: displayMode,
                    gridColumns: columns,
                    showsFormatBadge: showsFormatBadge,
                    makeMenu: { makeMenu(file) }
                )
                .id(file.url)
            }
        }
        .padding(.horizontal, CGFloat(margin))
        .padding(.vertical, CGFloat(margin))
        .frame(maxWidth: .infinity)
    }
}

/// 网格格子独立订阅自己的状态。悬停和单张缩略图完成都不再让整屏重绘。
private struct GridCell: View {
    @Environment(\.appTheme) private var theme
    @Bindable var model: BrowserModel
    let file: ImageFile
    var displayMode: GridImageDisplay
    var gridColumns: Int
    var showsFormatBadge: Bool
    var makeMenu: () -> NSMenu
    @State private var hovered = false

    var body: some View {
        let selected = isSelected
        VStack(spacing: theme.spacingSM) {
            ZStack {
                theme.thumbnailPlaceholder
                GridThumbnail(model: model, file: file, fillsCell: displayMode.fillsCell)
            }
            .aspectRatio(theme.tileAspectRatio, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: theme.radiusSmall))
            .overlay {
                RoundedRectangle(cornerRadius: theme.radiusSmall)
                    .strokeBorder(theme.tileStroke, lineWidth: 1)
            }
            .overlay(alignment: .bottomLeading) {
                if showsFormatBadge {
                    formatBadge(file.format)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if let level = model.rating(for: file) {
                    RatingBadge(level: level)
                        .padding(theme.spacingXS)
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: theme.radiusSmall)
                    .strokeBorder(
                        selected ? theme.selectionStroke : .clear,
                        lineWidth: theme.selectionStrokeWidth
                    )
            }
            .scaleEffect(hovered && !selected ? theme.hoverScale : 1)
            .compositingGroup()
            .shadow(
                color: hovered ? theme.tileShadowHover : theme.tileShadow,
                radius: hovered ? theme.tileShadowHoverRadius : theme.tileShadowRadius,
                y: hovered ? theme.tileShadowHoverY : theme.tileShadowY
            )
            .animation(theme.animationFast, value: hovered)
            Text(file.filename)
                .lineLimit(1)
                .truncationMode(.middle)
                .font(.caption)
                .fontWeight(selected ? .medium : .regular)
                .foregroundStyle(selected ? .primary : .secondary)
                .help(file.filename)
        }
        .padding(theme.spacingXS)
        .contentShape(Rectangle())
        .background(selected ? theme.selectionFill : Color.clear, in: RoundedRectangle(cornerRadius: theme.radiusLarge))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .overlay {
            ClickCountCatcher(
                onClick: { clickCount, flags in
                    NSApp.keyWindow?.makeFirstResponder(nil)
                    let gesture: SelectionGesture
                    if flags.contains(.command) {
                        gesture = .toggle
                    } else if flags.contains(.shift) {
                        gesture = .extend
                    } else {
                        gesture = .only
                    }
                    model.select(url: file.url, gesture: gesture)
                    if clickCount >= 2, gesture == .only {
                        model.openViewer(screenLongEdge: screenLongEdge())
                    }
                },
                onHover: { hovering in
                    hovered = hovering
                },
                makeMenu: makeMenu
            )
        }
        .onAppear {
            model.thumbnailRequest(file)
            model.prefetchThumbnails(around: file, columns: gridColumns)
        }
        .onChange(of: gridColumns) { _, columns in
            model.prefetchThumbnails(around: file, columns: columns)
        }
        .onDisappear { model.thumbnailRelease(file) }
    }

    private var isSelected: Bool {
        let ids = model.catalog.selectionIDs
        if ids.isEmpty { return model.catalog.selectionID == file.url }
        return ids.contains(file.url)
    }

    private func formatBadge(_ format: ImageFormat) -> some View {
        HStack(spacing: theme.spacingXS) {
            Circle()
                .fill(theme.badgeColor(for: format))
                .frame(width: theme.badgeDotSize, height: theme.badgeDotSize)
            Text(format.badge)
                .font(.caption2.weight(.semibold))
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, theme.spacingSM)
        .frame(height: theme.badgeHeight)
        .background(.thinMaterial, in: Capsule())
        .padding(theme.spacingXS)
    }
}

/// 只有这一个视图读取缩略图代次，一张图解码完不会带动其它格子。
private struct GridThumbnail: View {
    @Bindable var model: BrowserModel
    let file: ImageFile
    /// 是否裁剪填满格子（占满单格模式）。
    let fillsCell: Bool

    var body: some View {
        let _ = model.renderGeneration
        if file.iCloudState == .notDownloaded {
            label(model.isCloudDownloading(file.url) ? "下载中…" : "未下载")
        } else if let image = model.cachedThumbnail(file) {
            AnimatedGridThumbnail(image: image, fillsCell: fillsCell, url: file.url)
        } else if model.failed(file.url) {
            label("无法打开")
                .onAppear { model.noteUnavailable(file.url) }
        } else {
            label(" ")
        }
    }

    private func label(_ text: String) -> some View {
        ZStack {
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 在「原比例」（完整显示，可能留白）和「占满单格」（裁剪填满）之间做几何过渡。
/// 图片从适应正方形缩放到填满正方形，可见区域随之从图片自身比例平滑过渡到 1:1。
/// 格子本身始终是正方形，过渡期间不会推动下一行。
private struct AnimatedGridThumbnail: View {
    @Environment(\.appTheme) private var theme
    let image: CGImage
    let fillsCell: Bool
    let url: URL
    @State private var fillProgress: CGFloat

    init(image: CGImage, fillsCell: Bool, url: URL) {
        self.image = image
        self.fillsCell = fillsCell
        self.url = url
        _fillProgress = State(initialValue: fillsCell ? 1 : 0)
    }

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let imageWidth = max(CGFloat(image.width), 1)
            let imageHeight = max(CGFloat(image.height), 1)
            let fitScale = min(side / imageWidth, side / imageHeight)
            let fillScale = max(side / imageWidth, side / imageHeight)
            let scale = fitScale + (fillScale - fitScale) * fillProgress
            let displaySize = CGSize(width: imageWidth * scale, height: imageHeight * scale)
            // 占满单格时图片被裁剪，可见区域就是格子本身；原比例时取实际显示区域。
            let box = geo.frame(in: .named(HeroTransitionSpace.name))
            let visibleRect = fillsCell
                ? box
                : CGRect(
                    x: box.midX - displaySize.width / 2,
                    y: box.midY - displaySize.height / 2,
                    width: displaySize.width,
                    height: displaySize.height
                )
            Image(decorative: image, scale: 1)
                .resizable()
                .frame(width: displaySize.width, height: displaySize.height)
                .position(x: geo.size.width / 2, y: geo.size.height / 2)
                .preference(key: GridImageFramePreferenceKey.self, value: [url: visibleRect])
        }
        .clipped()
        .onChange(of: fillsCell) { _, fills in
            withAnimation(theme.animationTileMorph) {
                fillProgress = fills ? 1 : 0
            }
        }
    }
}

/// 滚动过程中格子会从指针下穿过。这段时间忽略进入事件，避免每个格子都做悬停动画。
private enum GridScrollHoverGate {
    private static var suppressUntil: CFTimeInterval = 0
    private static var monitor: Any?

    static var isScrolling: Bool {
        CACurrentMediaTime() < suppressUntil
    }

    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            if event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 {
                suppressUntil = CACurrentMediaTime() + 0.2
            }
            return event
        }
    }
}

private struct ClickCountCatcher: NSViewRepresentable {
    var onClick: (Int, NSEvent.ModifierFlags) -> Void
    var onHover: (Bool) -> Void = { _ in }
    var makeMenu: (() -> NSMenu)? = nil

    func makeNSView(context: Context) -> ClickCountView {
        GridScrollHoverGate.install()
        let view = ClickCountView()
        view.onClick = onClick
        view.onHover = onHover
        view.makeMenu = makeMenu
        return view
    }

    func updateNSView(_ nsView: ClickCountView, context: Context) {
        nsView.onClick = onClick
        nsView.onHover = onHover
        nsView.makeMenu = makeMenu
    }
}

private final class ClickCountView: NSView {
    var onClick: ((Int, NSEvent.ModifierFlags) -> Void)?
    var onHover: ((Bool) -> Void)?
    var makeMenu: (() -> NSMenu)?
    private var hoverTracking: NSTrackingArea?

    override func hitTest(_ point: NSPoint) -> NSView? { self }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        // 滚动时系统会反复调用。区域没变就保留，避免每个格子每帧拆掉再建。
        if let hoverTracking, hoverTracking.rect.equalTo(bounds) {
            return
        }
        if let hoverTracking {
            removeTrackingArea(hoverTracking)
        }
        guard bounds.width > 0, bounds.height > 0 else { return }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard !GridScrollHoverGate.isScrolling else { return }
        onHover?(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHover?(false)
    }

    override func mouseDown(with event: NSEvent) {
        onClick?(event.clickCount, event.modifierFlags)
    }

    override func rightMouseDown(with event: NSEvent) {
        if let menu = makeMenu?() {
            NSMenu.popUpContextMenu(menu, with: event, for: self)
        } else {
            super.rightMouseDown(with: event)
        }
    }
}
