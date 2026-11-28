import AppKit
import SwiftUI
import FastImageViewCore

// MARK: - 缩放状态

/// 网格缩放状态。格子宽度是唯一可变的值：
/// - 捏合直接改宽度，连续跟随手指、不吸附；
/// - 加减号和松手停靠时，用弹簧把宽度过渡到目标档位；
/// - 列数始终由宽度推算，视图逐帧重排，所以不会出现「换布局」的跳变。
@MainActor
@Observable
final class GridZoomController {
    /// 停靠档位（每行张数），会写入 UserDefaults。
    private(set) var columns: Int
    /// 当前格子宽度；`nil` 表示还没拿到可用宽度。
    private(set) var tileWidth: Double?
    private(set) var availableWidth: Double = 0

    private var spacing = Double(AppTheme().gridSpacing)
    private var animation = AppTheme().gridZoomSpring
    private let defaults: UserDefaults
    private var isPinching = false
    private var settleTask: Task<Void, Never>?
    private var persistedColumns: Int

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = defaults.object(forKey: GridColumnCount.defaultsKey) as? Int
            ?? GridColumnCount.defaultCount
        let restored = GridColumnCount.clamped(stored)
        columns = restored
        persistedColumns = restored
    }

    /// 视图量到内容宽度后调用。停在档位上时，窗口缩放要按当前档位重新铺满；
    /// 捏合中或收尾动画中则保持宽度，不打断手指或动画。
    func configure(availableWidth: Double, spacing: Double, animation: Animation) {
        let previousWidth = self.availableWidth
        let previousSpacing = self.spacing
        self.spacing = spacing
        self.animation = animation
        self.availableWidth = availableWidth
        guard availableWidth > 0 else { return }
        guard let current = tileWidth else {
            tileWidth = restingWidth
            return
        }
        let restingBefore = GridZoom.restingWidth(
            columns: columns,
            availableWidth: previousWidth,
            spacing: previousSpacing
        )
        let wasAtRest = abs(current - restingBefore) < 0.5
        if abs(availableWidth - previousWidth) > 0.5, wasAtRest, !isPinching {
            tileWidth = restingWidth
        }
    }

    /// 工具栏减号（`delta < 0`，格子变小）或加号（`delta > 0`，格子变大）。
    func step(by delta: Int) {
        guard availableWidth > 0 else { return }
        cancelSettleTask()
        isPinching = false
        let next = GridColumnCount.stepped(columns, by: delta)
        guard next != columns else { return }
        columns = next
        persist()
        withAnimation(animation) {
            tileWidth = restingWidth
        }
    }

    /// 触控板捏合。`event.magnification` 是相对上一次的增量，所以按比例累乘。
    func applyMagnification(_ event: NSEvent) {
        let magnification = Double(event.magnification)
        let phase = event.phase
        if phase.contains(.ended) || phase.contains(.cancelled) {
            if magnification != 0 {
                magnify(by: magnification)
            }
            settle()
            return
        }
        isPinching = true
        cancelSettleTask()
        magnify(by: magnification)
        if phase.isEmpty {
            // 没有手势阶段的捏合事件：停顿一下再停靠，避免每个事件都触发一次收尾。
            scheduleSettleAfterPause()
        }
    }

    /// 不带 AppKit 的捏合入口，方便单独验证缩放手感。
    func magnify(by magnification: Double) {
        guard availableWidth > 0 else { return }
        let current = tileWidth ?? restingWidth
        tileWidth = GridZoom.magnifiedWidth(
            current,
            magnification: magnification,
            availableWidth: availableWidth,
            spacing: spacing
        )
    }

    var restingWidth: Double {
        GridZoom.restingWidth(columns: columns, availableWidth: availableWidth, spacing: spacing)
    }

    /// 松手停靠到最近的档位。没有手势阶段的事件也会在停顿后走到这里。
    func settle() {
        cancelSettleTask()
        isPinching = false
        guard availableWidth > 0, let width = tileWidth else { return }
        let result = GridZoom.settled(width, availableWidth: availableWidth, spacing: spacing)
        columns = result.columns
        persist()
        guard abs(result.width - width) >= 0.25 else {
            tileWidth = result.width
            return
        }
        withAnimation(animation) {
            tileWidth = result.width
        }
    }

    private func scheduleSettleAfterPause() {
        cancelSettleTask()
        settleTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled else { return }
            self?.settle()
        }
    }

    private func cancelSettleTask() {
        settleTask?.cancel()
        settleTask = nil
    }

    private func persist() {
        guard columns != persistedColumns else { return }
        persistedColumns = columns
        defaults.set(columns, forKey: GridColumnCount.defaultsKey)
    }
}

// MARK: - 网格

/// 缩略图网格。格子宽度来自 `GridZoomController`，视图本身不决定列数。
struct GridBrowserView: View {
    @Environment(\.appTheme) private var theme
    @Bindable var model: BrowserModel
    var zoom: GridZoomController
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
                        width: zoom.tileWidth ?? GridZoom.restingWidth(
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
                    zoom.configure(availableWidth: available, spacing: spacing, animation: theme.gridZoomSpring)
                    revealSelection(using: proxy)
                }
                .onChange(of: available) { _, width in
                    zoom.configure(availableWidth: width, spacing: spacing, animation: theme.gridZoomSpring)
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

/// 网格内容。`width` 是唯一参与动画的值：捏合时直接改它，加减号和松手时把它放进
/// `withAnimation`，SwiftUI 会逐帧插值并重新布局，得到连续的缩放而不是一格一格跳。
private struct ZoomGridContent: View, Animatable {
    @Bindable var model: BrowserModel
    /// 由外层算好再传进来：动画逐帧重排时不必每帧重新过滤整个目录。
    let files: [ImageFile]
    var width: Double
    let availableWidth: Double
    let spacing: Double
    let margin: Double
    let makeMenu: (ImageFile) -> NSMenu

    var animatableData: Double {
        get { width }
        set { width = newValue }
    }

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
    var gridColumns: Int
    var showsFormatBadge: Bool
    var makeMenu: () -> NSMenu
    @State private var hovered = false

    var body: some View {
        let selected = isSelected
        VStack(spacing: theme.spacingSM) {
            ZStack {
                theme.thumbnailPlaceholder
                GridThumbnail(model: model, file: file)
                    .scaledToFit()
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

    var body: some View {
        let _ = model.renderGeneration
        if file.iCloudState == .notDownloaded {
            label(model.isCloudDownloading(file.url) ? "下载中…" : "未下载")
        } else if let image = model.cachedThumbnail(file) {
            Image(decorative: image, scale: 1)
                .resizable()
                .scaledToFit()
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
