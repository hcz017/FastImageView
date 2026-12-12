import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers
import FastImageViewCore

struct ContentView: View {
    @Environment(\.appTheme) private var theme
    @Bindable var model: BrowserModel
    @State private var scroll = ScrollAccumulator()
    @State private var viewerHovered = false
    @State private var retainedViewerImage: CGImage?
    @State private var dropTargeted = false
    @State private var panOrigin: ImagePan?
    @State private var comparePanOrigin: ImagePan?
    /// 网格缩放的唯一状态来源，工具栏加减号改它。
    @State private var gridZoom = GridZoomController()
    /// 网格图片显示模式（原比例 / 占满单格），工具栏切换。
    @State private var gridDisplay = GridImageDisplayController()
    @State private var pendingSearchFocus = false
    @State private var formatMenuPresented = false
    @State private var ratingMenuPresented = false
    @State private var sortMenuPresented = false
    @State private var captureSummary = ""
    /// 已读取过的拍摄信息，切换图片时先取缓存，避免信息面板先消失再出现。
    @State private var captureSummaryCache: [ImageMetadataKey: String] = [:]
    @State private var showCaptureInfo = false
    @StateObject private var ratingFeedback = RatingFeedbackModel()
    @State private var gifStarted = Date()
    @StateObject private var gifClip = GIFClip()
    @StateObject private var toasts = ToastModel()

    // MARK: 网格 ↔ 大图过渡
    /// 根内容区域尺寸，用于计算大图中图片的最终位置。
    @State private var contentSize = CGSize.zero
    /// 网格缩略图可见区域（根坐标空间）。进入大图后清空，返回时重新填充。
    @State private var gridImageFrames: [URL: CGRect] = [:]
    /// 大图当前显示区域（根坐标空间），随缩放、平移更新。
    @State private var viewerImageRect: CGRect?
    @State private var hero: HeroTransition?
    @State private var heroProgress: CGFloat = 0
    @State private var heroOpacity: Double = 1
    @State private var heroToken = UUID()
    @State private var isTransitioning = false
    /// 进入大图时先隐藏真实图片，等过渡结束再显示，避免重影。
    @State private var viewerImageHidden = false
    /// 退出大图时用同一块画布盖住网格，等目标格子布局稳定后再淡出。
    @State private var exitCoverOpacity: Double = 0
    @State private var pendingExit: PendingExit?

    private struct PendingExit {
        let url: URL
        let token: UUID
    }

    var body: some View {
        interactiveContent
            .alert("无法完成操作", isPresented: errorPresented) {
                Button("好") { model.statusMessage = nil }
            } message: {
                Text(model.statusMessage ?? "")
            }
    }

    /// 根内容、窗口外观与过渡图层。
    private var presentedContent: some View {
        mainContent
            .frame(minWidth: 720, minHeight: 480)
            .coordinateSpace(name: HeroTransitionSpace.name)
            .background { contentSizeReader }
            .onPreferenceChange(GridImageFramePreferenceKey.self) { frames in
                // 大图模式下网格已卸载，忽略此时清空 / 延迟到达的数值。
                guard model.mode == .grid else { return }
                let visible = frames.filter { $0.value.width > 0 && $0.value.height > 0 }
                gridImageFrames = visible
            }
            .navigationTitle(windowTitle)
            .navigationSubtitle(toolbarSubtitle)
            .toolbar { browserToolbar }
            .overlay(alignment: .bottom) {
                toastView
            }
            .overlay {
                transitionLayer
            }
            .animation(.easeOut(duration: 0.18), value: toasts.current?.id)
    }

    @ViewBuilder
    private var mainContent: some View {
        VStack(spacing: 0) {
            switch model.mode {
            case .noFolder:
                if model.isScanning {
                    loadingState
                } else {
                    empty
                }
            case .grid:
                GridBrowserView(
                    model: model,
                    zoom: gridZoom,
                    display: gridDisplay,
                    makeMenu: { makeContextMenu(for: $0) }
                )
                    .searchable(text: keyword, placement: .toolbar, prompt: "搜索")
                    .background {
                        SearchFieldWidthSetter(
                            preferredWidth: theme.searchFieldWidth,
                            maximumWidth: theme.searchFieldMaxWidth
                        )
                    }
            case .viewer:
                if let file = model.catalog.selectedFile {
                    viewer(file)
                }
            case .compare:
                compareView
            }
        }
    }

    @ToolbarContentBuilder
    private var browserToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            if model.mode == .viewer || model.mode == .compare {
                Button {
                    guard !isTransitioning else { return }
                    if model.mode == .compare {
                        model.closeCompare()
                    } else if model.canReturnToCompare {
                        model.returnToCompare(screenLongEdge: screenLongEdge())
                    } else {
                        model.closeViewer()
                    }
                } label: {
                    Label("返回", systemImage: "chevron.backward")
                }
                .labelStyle(.iconOnly)
                .help("返回 (Esc)")
                .accessibilityLabel("返回")
                .disabled(isTransitioning)
            } else {
                Button {
                    chooseFolder(model)
                } label: {
                    Label("打开", systemImage: "folder")
                }
                .labelStyle(.titleAndIcon)
                .help("打开文件夹 (⌘O)")
            }
        }
        if model.mode == .grid {
            ToolbarItem(placement: .primaryAction) {
                thumbnailScaleControl
            }
            ToolbarGroupBreak()
            ToolbarItemGroup(placement: .primaryAction) {
                formatMenu
                ratingMenu
                sortMenu
            }
            ToolbarGroupBreak()
            ToolbarItemGroup(placement: .primaryAction) {
                compareButton
                imageDisplayButton
                if model.catalog.selectedFile != nil {
                    shareButton
                    trashButton
                }
            }
            if model.isScanning {
                ToolbarGroupBreak()
                ToolbarItem(placement: .primaryAction) {
                    scanningIndicator
                }
            }
        }
        if model.mode == .viewer, model.catalog.selectedFile != nil {
            ToolbarItemGroup(placement: .primaryAction) {
                viewerToolbarItems
            }
            ToolbarGroupBreak()
            ToolbarItemGroup(placement: .primaryAction) {
                captureInfoButton
                shareButton
                trashButton
            }
        }
        if model.mode == .compare, !model.compareFiles.isEmpty {
            ToolbarItemGroup(placement: .primaryAction) {
                compareToolbarItems
            }
        }
    }

    /// 事件监听与过渡状态驱动。
    private var interactiveContent: some View {
        presentedContent
            .onChange(of: model.mode) { oldMode, newMode in
                handleModeTransition(from: oldMode, to: newMode)
            }
            .onChange(of: gridImageFrames) { _, _ in
                if let pendingExit {
                    startExitAnimationIfPossible(pendingExit)
                }
            }
            .onChange(of: model.folderURL) { _, _ in
                toasts.dismiss()
                retainedViewerImage = nil
            }
            .onChange(of: model.listingRevision) { _, _ in
                toasts.show("列表已更新", canUndo: false)
            }
            .onReceive(NotificationCenter.default.publisher(for: .undoTrashRequested)) { _ in
                toasts.undo(in: model)
            }
            .onReceive(NotificationCenter.default.publisher(for: .copyImageRequested)) { _ in
                copyPrimaryImage()
            }
            .onReceive(NotificationCenter.default.publisher(for: .copyPathsRequested)) { _ in
                copySelectionPaths()
            }
            .onReceive(NotificationCenter.default.publisher(for: .shareRequested)) { _ in
                shareCurrent()
            }
            .onReceive(NotificationCenter.default.publisher(for: .focusSearchRequested)) { _ in
                focusSearch()
            }
            .onReceive(NotificationCenter.default.publisher(for: .toggleCaptureInfoRequested)) { _ in
                showCaptureInfo.toggle()
            }
            .onChange(of: model.mode) { _, mode in
                guard pendingSearchFocus, mode == .grid else { return }
                pendingSearchFocus = false
                DispatchQueue.main.async { focusSearchField() }
            }
            .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
                guard providers.contains(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
                    return false
                }
                Task { @MainActor in
                    let urls = await FileDrop.load(providers)
                    model.openDropped(urls, screenLongEdge: screenLongEdge())
                }
                return true
            }
            .overlay {
                if dropTargeted {
                    RoundedRectangle(cornerRadius: theme.radiusLarge)
                        .strokeBorder(theme.selectionStroke, lineWidth: theme.selectionStrokeWidth)
                        .background(theme.selectionFill)
                        .overlay {
                            Text("松开以打开")
                                .font(.title3.weight(.semibold))
                        }
                        .padding(theme.spacingSM)
                        .allowsHitTesting(false)
                }
            }
            .onChange(of: model.mode) { _, mode in
                if mode != .grid {
                    formatMenuPresented = false
                    ratingMenuPresented = false
                    sortMenuPresented = false
                    NSApp.keyWindow?.makeFirstResponder(nil)
                }
                if mode != .viewer {
                    captureSummary = ""
                }
            }
            .background {
                EventMonitor(
                    scroll: $scroll,
                    model: model,
                    toasts: toasts,
                    ratingFeedback: ratingFeedback,
                    gridZoom: gridZoom,
                    filterMenuPresented: formatMenuPresented || ratingMenuPresented,
                    isTransitioning: isTransitioning
                )
            }
    }

    private var errorPresented: Binding<Bool> {
        Binding(get: { model.statusMessage != nil }, set: { if !$0 { model.statusMessage = nil } })
    }

    // MARK: - 网格 ↔ 大图过渡

    /// 记录根内容区域尺寸，过渡终点按同一视口计算，避免与工具栏 / 窗口尺寸偏差。
    private var contentSizeReader: some View {
        GeometryReader { geo in
            Color.clear
                .onAppear { contentSize = geo.size }
                .onChange(of: geo.size) { _, size in contentSize = size }
        }
    }

    private var transitionLayer: some View {
        ZStack {
            if exitCoverOpacity > 0 {
                theme.viewerCanvas
                    .opacity(exitCoverOpacity)
                    .allowsHitTesting(false)
            }
            if let hero {
                heroLayer(hero)
                    .opacity(heroOpacity)
            }
            if isTransitioning {
                // 过渡期间拦住网格点击与双击，避免连续切换打乱动画状态。
                Color.clear
                    .contentShape(Rectangle())
            }
        }
    }

    private func heroLayer(_ hero: HeroTransition) -> some View {
        let rect = interpolatedRect(hero.startRect, hero.endRect, progress: heroProgress)
        let corner = hero.phase == .entering
            ? theme.radiusSmall * (1 - heroProgress)
            : theme.radiusSmall * heroProgress
        return Image(decorative: hero.image, scale: 1)
            .resizable()
            .interpolation(.high)
            .scaledToFill()
            .frame(width: max(rect.width, 1), height: max(rect.height, 1))
            .clipShape(RoundedRectangle(cornerRadius: max(corner, 0), style: .continuous))
            .position(x: rect.midX, y: rect.midY)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func interpolatedRect(_ start: CGRect, _ end: CGRect, progress: CGFloat) -> CGRect {
        let t = min(max(progress, 0), 1)
        return CGRect(
            x: start.minX + (end.minX - start.minX) * t,
            y: start.minY + (end.minY - start.minY) * t,
            width: start.width + (end.width - start.width) * t,
            height: start.height + (end.height - start.height) * t
        )
    }

    private func handleModeTransition(from oldMode: BrowserMode, to newMode: BrowserMode) {
        switch (oldMode, newMode) {
        case (.grid, .viewer):
            beginEnterTransition()
        case (.viewer, .grid):
            beginExitTransition()
        default:
            break
        }
    }

    private func beginEnterTransition() {
        let file = model.catalog.selectedFile
        let sourceFrame = file.flatMap { gridImageFrames[$0.url] }
        // 网格即将卸载；无论是否播放动画，都先清掉旧坐标，退出时只认新布局。
        gridImageFrames = [:]

        guard !isTransitioning,
              let file,
              let frame = sourceFrame,
              frame.width > 0, frame.height > 0,
              let image = heroImage(for: file),
              contentSize.width > 0, contentSize.height > 0 else { return }

        let token = UUID()
        heroToken = token
        isTransitioning = true
        viewerImageHidden = true
        heroOpacity = 1
        exitCoverOpacity = 0
        pendingExit = nil
        hero = HeroTransition(
            phase: .entering,
            image: image,
            startRect: frame,
            endRect: viewerFitRect(for: image),
            token: token
        )
        heroProgress = 0
        DispatchQueue.main.async {
            guard heroToken == token else { return }
            withAnimation(theme.animationHero) {
                heroProgress = 1
            }
        }
        scheduleHeroCompletion(token: token)
    }

    private func beginExitTransition() {
        guard !isTransitioning,
              let file = model.catalog.selectedFile,
              model.catalog.index(of: file.url) != nil,
              let start = viewerImageRect,
              start.width > 1, start.height > 1,
              start.minX.isFinite, start.minY.isFinite,
              let image = heroImage(for: file) else { return }

        let token = UUID()
        heroToken = token
        isTransitioning = true
        viewerImageHidden = false
        heroOpacity = 1
        exitCoverOpacity = 1
        let pending = PendingExit(url: file.url, token: token)
        pendingExit = pending
        hero = HeroTransition(
            phase: .exiting,
            image: image,
            startRect: start,
            endRect: start,
            token: token
        )
        heroProgress = 0
        // 网格可能在同一帧内已经重建，先试一次；否则等 preference 回调。
        startExitAnimationIfPossible(pending)
        scheduleExitTimeout(token: token)
    }

    private func startExitAnimationIfPossible(_ pending: PendingExit) {
        guard pending.token == heroToken,
              pendingExit?.token == pending.token else { return }
        // 等一帧：网格重建后的 revealSelection 滚动与偏好值可能在同一轮更新里，
        // 下一轮再取终点可避免拿到滚动前的旧坐标。
        DispatchQueue.main.async {
            self.startExitAnimationNow(pending)
        }
    }

    private func startExitAnimationNow(_ pending: PendingExit) {
        guard pending.token == heroToken,
              pendingExit?.token == pending.token,
              var hero,
              let target = gridImageFrames[pending.url],
              target.width > 0, target.height > 0 else { return }

        pendingExit = nil
        hero.endRect = target
        self.hero = hero
        withAnimation(theme.animationHero) {
            heroProgress = 1
            exitCoverOpacity = 0
        }
        scheduleHeroCompletion(token: pending.token)
    }

    private func scheduleHeroCompletion(token: UUID) {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(theme.heroDuration + 0.02))
            guard heroToken == token else { return }
            finishHeroTransition()
        }
    }

    /// 网格位置迟迟没有回调时直接淡出，避免动画卡在半途。
    private func scheduleExitTimeout(token: UUID) {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(theme.heroDuration))
            guard heroToken == token, pendingExit?.token == token else { return }
            pendingExit = nil
            withAnimation(.easeOut(duration: 0.15)) {
                heroOpacity = 0
            }
            exitCoverOpacity = 0
            try? await Task.sleep(for: .seconds(0.16))
            guard heroToken == token else { return }
            finishHeroTransition()
        }
    }

    private func finishHeroTransition() {
        hero = nil
        pendingExit = nil
        isTransitioning = false
        viewerImageHidden = false
        heroOpacity = 1
        exitCoverOpacity = 0
    }

    /// 过渡使用的图片：优先当前大图解码结果，其次 GIF 首帧，最后网格缩略图。
    private func heroImage(for file: ImageFile) -> CGImage? {
        if let image = model.cachedViewerImage(file) {
            return image
        }
        if file.format == .gif, gifClip.url == file.url, let frame = gifClip.frames.first {
            return frame
        }
        return model.cachedThumbnail(file)
    }

    /// 大图「适合窗口」时的图片显示区域，按与 `viewerMetrics` 相同的方式计算。
    private func viewerFitRect(for image: CGImage) -> CGRect {
        let layout = ViewerImageSizing.layoutSize(
            decodedWidth: image.width,
            decodedHeight: image.height,
            source: model.viewerSourceSize
        )
        let pad = Double(theme.spacingLG)
        let fitW = max(Double(contentSize.width) - pad * 2, 1)
        let fitH = max(Double(contentSize.height) - pad * 2, 1)
        let fitScale = ZoomMath.fitScale(
            imageWidth: Double(layout.width),
            imageHeight: Double(layout.height),
            viewportWidth: fitW,
            viewportHeight: fitH
        )
        let display = ZoomMath.displayScale(
            fitScale: fitScale,
            multiple: model.zoomMultiple(fitScale: fitScale)
        )
        let width = Double(layout.width) * display
        let height = Double(layout.height) * display
        return CGRect(
            x: (contentSize.width - width) / 2,
            y: (contentSize.height - height) / 2,
            width: width,
            height: height
        )
    }

    private var toolbarSubtitle: String {
        switch model.mode {
        case .grid:
            return model.folderURL == nil ? "" : folderCountText
        case .viewer:
            guard let file = model.catalog.selectedFile else { return "" }
            return viewerSubtitle(file)
        case .compare:
            var text = "已选 \(model.compareFiles.count) · 共 \(model.catalog.files.count) 张"
            if model.compareZoom != .fit {
                text += " · \(model.compareZoomLabel)"
            }
            return text
        case .noFolder:
            return ""
        }
    }

    private func viewerSubtitle(_ file: ImageFile) -> String {
        var text = viewerIndexText(file)
        if model.zoom != .fit {
            text += " · \(model.zoomLabel)"
            if let image = model.cachedViewerImage(file) ?? retainedViewerImage {
                text += " · \(image.width)×\(image.height)"
            }
        }
        return text
    }

    private var windowTitle: String {
        switch model.mode {
        case .viewer:
            return model.catalog.selectedFile?.filename
                ?? model.folderURL?.lastPathComponent
                ?? "FastImageView"
        case .grid:
            return model.folderURL?.lastPathComponent ?? "FastImageView"
        case .compare:
            let folder = model.folderURL?.lastPathComponent ?? "FastImageView"
            return "对比 \(model.compareFiles.count) 张 · \(folder)"
        case .noFolder:
            return "FastImageView"
        }
    }

    private var scanningIndicator: some View {
        ProgressView()
            .controlSize(.small)
            .help("正在读取文件夹…")
            .accessibilityLabel("正在读取文件夹")
    }

    @ViewBuilder
    private var viewerToolbarItems: some View {
        if model.mode == .viewer, model.catalog.selectedFile != nil {
            let controlWidth = viewerToolbarControlWidth - theme.viewerZoomWidthInset
            let zoomButtonWidth = controlWidth * 0.28
            ControlGroup {
                Button {
                    model.zoom(by: 1 / ZoomMath.step, screenLongEdge: screenLongEdge())
                } label: {
                    Image(systemName: "minus.magnifyingglass")
                }
                .frame(width: zoomButtonWidth)
                .help("缩小 (⌘−)")
                .accessibilityLabel("缩小")
                Text(model.zoomLabel)
                    .font(.caption.monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .frame(width: controlWidth - zoomButtonWidth * 2)
                    .accessibilityLabel("缩放 \(model.zoomLabel)")
                Button {
                    model.zoom(by: ZoomMath.step, screenLongEdge: screenLongEdge())
                } label: {
                    Image(systemName: "plus.magnifyingglass")
                }
                .frame(width: zoomButtonWidth)
                .help("放大 (⌘+)")
                .accessibilityLabel("放大")
            }
            .fixedSize()
            ControlGroup {
                Picker("显示方式", selection: fitPickerSelection) {
                    Text("适合").tag(Optional(ViewerFit.fit))
                    Text("100%").tag(Optional(ViewerFit.actual))
                }
                .pickerStyle(.segmented)
                .help("适合窗口 (0) / 实际像素 (1)")
                .accessibilityLabel("显示方式")
            }
            .fixedSize()
        }
    }

    /// 与「适合 / 100%」分段控件的固有宽度一致，供缩放控件对齐。
    private var viewerToolbarControlWidth: CGFloat {
        let control = NSSegmentedControl(
            labels: ["适合", "100%"],
            trackingMode: .selectOne,
            target: nil,
            action: nil
        )
        control.controlSize = .large
        control.segmentStyle = .separated
        control.sizeToFit()
        return control.fittingSize.width
    }

    private var captureInfoButton: some View {
        Button {
            showCaptureInfo.toggle()
        } label: {
            Image(systemName: showCaptureInfo ? "info.circle.fill" : "info.circle")
        }
        .help(showCaptureInfo ? "隐藏图片信息 (I)" : "显示图片信息 (I)")
        .accessibilityLabel("图片信息")
        .accessibilityValue(showCaptureInfo ? "显示中" : "已隐藏")
    }

    @ViewBuilder
    private var compareButton: some View {
        let count = model.compareCandidateFiles.count
        Button {
            openCompare()
        } label: {
            Label(count == 2 || count == 3 ? "对比 \(count) 张" : "对比", systemImage: "rectangle.split.3x1")
        }
        .labelStyle(.titleAndIcon)
        .fixedSize()
        .disabled(!model.canOpenCompare)
        .help("对比选中的 2–3 张图片 (P)")
        .accessibilityLabel("对比选中的图片")
    }

    @ViewBuilder
    private var compareToolbarItems: some View {
        if model.mode == .compare, !model.compareFiles.isEmpty {
            ControlGroup {
                Button {
                    model.zoomCompare(by: 1 / ZoomMath.step, screenLongEdge: screenLongEdge())
                } label: {
                    Image(systemName: "minus.magnifyingglass")
                }
                .help("缩小 (⌘−)")
                .accessibilityLabel("缩小")
                Text(model.compareZoomLabel)
                    .font(.caption.monospacedDigit())
                    .frame(minWidth: 44)
                    .accessibilityLabel("缩放 \(model.compareZoomLabel)")
                Button {
                    model.zoomCompare(by: ZoomMath.step, screenLongEdge: screenLongEdge())
                } label: {
                    Image(systemName: "plus.magnifyingglass")
                }
                .help("放大 (⌘+)")
                .accessibilityLabel("放大")
            }
            ControlGroup {
                Picker("显示方式", selection: compareFitPickerSelection) {
                    Text("适合").tag(Optional(ViewerFit.fit))
                    Text("100%").tag(Optional(ViewerFit.actual))
                }
                .pickerStyle(.segmented)
                .help("适合窗口 (0) / 实际像素 (1)")
                .accessibilityLabel("显示方式")
            }
            .fixedSize()
        }
    }

    /// 自定义缩放时两个分段都不高亮，由左侧百分比说明当前比例。
    private var compareFitPickerSelection: Binding<ViewerFit?> {
        Binding(
            get: {
                switch model.compareZoom {
                case .fit: return .fit
                case .actual: return .actual
                case .multiple: return nil
                }
            },
            set: { fit in
                guard let fit else { return }
                model.setCompareFit(fit, screenLongEdge: screenLongEdge())
            }
        )
    }

    private func openCompare() {
        if !model.openCompare(screenLongEdge: screenLongEdge()) {
            toasts.show("请选择 2 到 3 张图片进行对比", canUndo: false)
        }
    }

    /// 分段控件只覆盖「适合 / 实际像素」两种状态；自定义缩放（⌘±、捏合、滚轮）
    /// 返回 nil，两个分段都不高亮，由左侧的缩放百分比标签说明当前比例。
    private var fitPickerSelection: Binding<ViewerFit?> {
        Binding(
            get: {
                switch model.zoom {
                case .fit: return .fit
                case .actual: return .actual
                case .multiple: return nil
                }
            },
            set: { fit in
                guard let fit else { return }
                model.setFit(fit, screenLongEdge: screenLongEdge())
            }
        )
    }

    private var shareButton: some View {
        Button {
            shareCurrent()
        } label: {
            Image(systemName: "square.and.arrow.up")
        }
        .help("分享 (⌘⇧S)")
        .accessibilityLabel("分享")
    }

    private var trashButton: some View {
        Button(role: .destructive) {
            toasts.deleteSelection(in: model)
        } label: {
            Image(systemName: "trash")
        }
        .help(trashHelp)
        .accessibilityLabel(trashHelp)
    }

    // MARK: - 空状态（未打开文件夹）

    private var loadingState: some View {
        VStack(spacing: theme.spacingMD) {
            ProgressView()
                .controlSize(.large)
            Text("正在读取文件夹…")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial)
        .accessibilityElement(children: .combine)
    }

    private var empty: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: theme.spacingXL) {
                    VStack(spacing: theme.spacingSM) {
                        Image(systemName: "photo.stack")
                            .font(.largeTitle)
                            .imageScale(.large)
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(.secondary)
                        Text("打开一个文件夹开始浏览")
                            .font(.title2.weight(.semibold))
                        Text("支持 JPG、PNG、HEIC、TIFF 与常见相机原片")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Button("打开文件夹…") { chooseFolder(model) }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .keyboardShortcut(.defaultAction)
                    if let openError = model.openError {
                        Text(openError)
                            .font(.callout)
                            .foregroundStyle(.red)
                            .multilineTextAlignment(.center)
                    }
                    if !model.recentFolders.isEmpty {
                        recentFolders
                    }
                }
                .padding(.horizontal, theme.spacingLG)
                .padding(.vertical, theme.spacingXL)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height, alignment: .center)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(.regularMaterial)
    }

    private var recentFolders: some View {
        VStack(alignment: .leading, spacing: theme.spacingSM) {
            Text("最近打开")
                .font(.headline)
            ForEach(model.recentFolders, id: \.path) { url in
                RecentFolderRow(
                    url: url,
                    missing: !FileManager.default.fileExists(atPath: url.path),
                    onOpen: { model.open(folder: url) },
                    onRemove: { model.removeRecent(url) }
                )
            }
        }
        .frame(maxWidth: 480)
        .padding(theme.spacingLG)
        .background(.background, in: RoundedRectangle(cornerRadius: theme.radiusLarge))
    }

    // MARK: - 筛选栏

    private var formatMenu: some View {
        Button {
            formatMenuPresented = true
        } label: {
            HStack(spacing: theme.spacingXS) {
                Image(systemName: "line.3.horizontal.decrease.circle")
                Text("格式")
            }
        }
        .fixedSize()
        .help("按格式筛选")
        .disabled(model.catalog.availableFormats.isEmpty)
        .popover(isPresented: $formatMenuPresented) {
            formatMenuContent
        }
        .accessibilityLabel("按格式筛选")
        .accessibilityValue(model.catalog.selectedFormats.isEmpty ? "未启用筛选" : "已启用筛选")
    }

    private var formatMenuContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            FilterMenuRow(
                title: "全部格式",
                checked: model.catalog.selectedFormats.isEmpty,
                enabled: !model.catalog.selectedFormats.isEmpty,
                action: clearFormats
            )
            Divider()
                .padding(.vertical, theme.spacingXS)
            ForEach(model.catalog.availableFormats, id: \.self) { format in
                FilterMenuRow(
                    title: format.badge,
                    checked: model.catalog.selectedFormats.contains(format),
                    enabled: true,
                    action: { model.toggleFormat(format) }
                )
            }
        }
        .padding(theme.spacingXS)
        .frame(minWidth: theme.formatMenuWidth, alignment: .leading)
    }

    private var ratingMenu: some View {
        Button {
            ratingMenuPresented = true
        } label: {
            HStack(spacing: theme.spacingXS) {
                Image(systemName: model.catalog.hasRatingFilter ? "star.circle.fill" : "star.circle")
                Text("分级")
            }
        }
        .fixedSize()
        .help("按分级筛选")
        .popover(isPresented: $ratingMenuPresented) {
            ratingMenuContent
        }
        .accessibilityLabel("按分级筛选")
        .accessibilityValue(model.catalog.hasRatingFilter ? "已启用筛选" : "未启用筛选")
    }

    private var ratingMenuContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            FilterMenuRow(
                title: "全部评级",
                checked: !model.catalog.hasRatingFilter,
                enabled: model.catalog.hasRatingFilter,
                reservesRatingSlot: true,
                action: model.clearRatingFilter
            )
            FilterMenuRow(
                title: "未分级",
                checked: model.catalog.includesUnrated,
                enabled: true,
                reservesRatingSlot: true,
                action: model.toggleUnratedFilter
            )
            Divider()
                .padding(.vertical, theme.spacingXS)
            ForEach(1...5, id: \.self) { level in
                FilterMenuRow(
                    title: "\(level) 级",
                    checked: model.catalog.selectedRatings.contains(level),
                    enabled: true,
                    ratingLevel: level,
                    action: { model.toggleRatingFilter(level) }
                )
            }
        }
        .padding(theme.spacingXS)
        .frame(minWidth: theme.formatMenuWidth, alignment: .leading)
    }

    private var sortMenu: some View {
        Button {
            sortMenuPresented = true
        } label: {
            HStack(spacing: theme.spacingXS) {
                Image(systemName: "arrow.up.arrow.down")
                Text("排序")
            }
        }
        .fixedSize()
        .help("按文件名或拍摄时间排序，可升序或降序")
        .popover(isPresented: $sortMenuPresented) {
            sortMenuContent
        }
        .accessibilityLabel("排序")
        .accessibilityValue(sortMenuTitle)
    }

    private var sortMenuContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            FilterMenuRow(
                title: "文件名",
                checked: model.catalog.sort == .filename,
                enabled: true,
                action: { chooseSort(.filename) }
            )
            FilterMenuRow(
                title: "拍摄时间",
                checked: model.catalog.sort == .captureTime,
                enabled: true,
                action: { chooseSort(.captureTime) }
            )
            Divider()
                .padding(.vertical, theme.spacingXS)
            FilterMenuRow(
                title: "升序",
                checked: model.catalog.sortDirection == .ascending,
                enabled: true,
                action: { chooseSortDirection(.ascending) }
            )
            FilterMenuRow(
                title: "降序",
                checked: model.catalog.sortDirection == .descending,
                enabled: true,
                action: { chooseSortDirection(.descending) }
            )
        }
        .padding(theme.spacingXS)
        .frame(minWidth: theme.formatMenuWidth, alignment: .leading)
    }

    private var sortMenuTitle: String {
        let basis: String
        switch model.catalog.sort {
        case .filename: basis = "文件名"
        case .captureTime: basis = "拍摄时间"
        }
        let direction = model.catalog.sortDirection == .ascending ? "升序" : "降序"
        return "\(basis)，\(direction)"
    }

    private func chooseSort(_ sort: ImageSort) {
        model.setSort(sort)
        sortMenuPresented = false
    }

    private func chooseSortDirection(_ direction: ImageSortDirection) {
        model.setSortDirection(direction)
        sortMenuPresented = false
    }

    private var thumbnailScaleControl: some View {
        let columns = gridZoom.columns
        return ControlGroup {
            Button {
                gridZoom.step(by: -1)
            } label: {
                Image(systemName: "minus")
            }
            .help("缩小缩略图")
            .accessibilityLabel("缩小缩略图")
            .disabled(columns == GridColumnCount.counts.first)
            Button {
                gridZoom.step(by: 1)
            } label: {
                Image(systemName: "plus")
            }
            .help("放大缩略图")
            .accessibilityLabel("放大缩略图")
            .disabled(columns == GridColumnCount.counts.last)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("缩略图大小")
    }

    /// 图片显示模式切换：原比例（完整显示）↔ 占满单格（裁剪填满）。
    private var imageDisplayButton: some View {
        let mode = gridDisplay.mode
        return Button {
            gridDisplay.toggle()
        } label: {
            Label(mode.title, systemImage: mode.systemImage)
        }
        .labelStyle(.iconOnly)
        .help(mode.fillsCell ? "图片显示：占满单格（裁剪填满），点击切回原比例" : "图片显示：原比例（完整显示），点击切换为占满单格")
        .accessibilityLabel("图片显示模式")
        .accessibilityValue(mode.title)
    }

    private var trashHelp: String {
        let count = model.catalog.deletionTargets.count
        if count > 1 { return "将 \(count) 张移到废纸篓 (Delete)" }
        return "移到废纸篓 (Delete)"
    }

    private var folderCountText: String {
        let total = model.catalog.files.count
        let count: String
        if model.catalog.keyword.isEmpty && model.catalog.selectedFormats.isEmpty {
            count = "\(total) 张"
        } else {
            count = "\(model.catalog.visibleCount)/\(total) 张"
        }
        let selected = model.catalog.deletionTargets.count
        if selected > 1 { return "已选 \(selected) · \(count)" }
        return count
    }

    private func clearFormats() {
        let formats = model.catalog.selectedFormats
        for format in formats {
            model.toggleFormat(format)
        }
    }

    private var keyword: Binding<String> {
        Binding(get: { model.catalog.keyword }, set: { model.setKeyword($0) })
    }

    private func isSelected(_ file: ImageFile) -> Bool {
        let ids = model.catalog.selectionIDs
        if ids.isEmpty { return model.catalog.selectionID == file.url }
        return ids.contains(file.url)
    }

    private func resignSearchFocus() {
        NSApp.keyWindow?.makeFirstResponder(nil)
    }

    private func makeContextMenu(for file: ImageFile) -> NSMenu {
        if !isSelected(file) {
            model.select(url: file.url)
        }
        resignSearchFocus()
        let copy = copySet(for: file)
        let canOpenViewer = model.catalog.deletionTargets.count <= 1
        let compareCount = model.compareCandidateFiles.count
        let model = self.model
        let toasts = self.toasts
        let target = ContextMenuTarget()
        target.onOpen = {
            model.openViewer(screenLongEdge: screenLongEdge())
        }
        target.onCompare = {
            if !model.openCompare(screenLongEdge: screenLongEdge()) {
                toasts.show("请选择 2 到 3 张图片进行对比", canUndo: false)
            }
        }
        target.onReveal = {
            NSWorkspace.shared.activateFileViewerSelecting([file.url])
        }
        target.onCopyName = {
            Clipboard.copyFilenames(copy.filenames)
        }
        target.onCopyImage = {
            copyImages(copy.urls)
        }
        target.onCopyPath = {
            Clipboard.copyPaths(copy.paths)
        }
        target.onShare = {
            Sharing.present(urls: copy.urls)
        }
        target.onTrash = {
            toasts.deleteSelection(in: model)
        }
        target.onRate = { level in
            model.setRating(level)
        }
        target.onClearRating = {
            model.clearRating()
        }

        let menu = NSMenu()
        menu.autoenablesItems = false
        if canOpenViewer {
            addContextItem(menu, title: "在大图中打开", action: #selector(ContextMenuTarget.openAction(_:)), target: target)
        }
        if (2...3).contains(compareCount) {
            addContextItem(menu, title: "对比 \(compareCount) 张", action: #selector(ContextMenuTarget.compareAction(_:)), target: target)
        }
        addContextItem(menu, title: "在访达中显示", action: #selector(ContextMenuTarget.revealAction(_:)), target: target)
        addContextItem(menu, title: copy.filenames.count > 1 ? "拷贝 \(copy.filenames.count) 个文件名" : "拷贝文件名", action: #selector(ContextMenuTarget.copyNameAction(_:)), target: target)
        addContextItem(menu, title: copy.urls.count > 1 ? "拷贝 \(copy.urls.count) 张图片" : "拷贝图片", action: #selector(ContextMenuTarget.copyImageAction(_:)), target: target)
        addContextItem(menu, title: copy.paths.count > 1 ? "拷贝 \(copy.paths.count) 个路径" : "拷贝路径", action: #selector(ContextMenuTarget.copyPathAction(_:)), target: target)
        addContextItem(menu, title: copy.urls.count > 1 ? "分享 \(copy.urls.count) 张…" : "分享…", action: #selector(ContextMenuTarget.shareAction(_:)), target: target)
        addRatingSubmenu(to: menu, target: target, targets: model.catalog.deletionTargets)
        menu.addItem(.separator())
        addContextItem(menu, title: "移到废纸篓", action: #selector(ContextMenuTarget.trashAction(_:)), target: target)
        return menu
    }

    /// 网格右键的「分级」子菜单：多选且等级不一致时不勾选任何项。
    private func addRatingSubmenu(to menu: NSMenu, target: ContextMenuTarget, targets: [ImageFile]) {
        let levels = Set(targets.compactMap { model.rating(for: $0) })
        let current = levels.count == 1 ? levels.first : nil
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        for level in 1...5 {
            let item = NSMenuItem(
                title: "\(level) 级",
                action: #selector(ContextMenuTarget.rateAction(_:)),
                keyEquivalent: ""
            )
            item.target = target
            item.tag = level
            item.state = current == level ? .on : .off
            submenu.addItem(item)
        }
        submenu.addItem(.separator())
        let clear = NSMenuItem(
            title: "清除分级",
            action: #selector(ContextMenuTarget.clearRatingAction(_:)),
            keyEquivalent: ""
        )
        clear.target = target
        clear.isEnabled = !levels.isEmpty
        submenu.addItem(clear)
        let root = NSMenuItem(title: "分级", action: nil, keyEquivalent: "")
        root.submenu = submenu
        menu.addItem(root)
    }

    @ViewBuilder
    private func ratingContextMenu(_ file: ImageFile) -> some View {
        let current = model.rating(for: file)
        Menu("分级") {
            ForEach(1...5, id: \.self) { level in
                Button {
                    ratingFeedback.rate(level, in: model)
                } label: {
                    if current == level {
                        Label("\(level) 级", systemImage: "checkmark")
                    } else {
                        Text("\(level) 级")
                    }
                }
            }
            Divider()
            Button("清除分级") { ratingFeedback.clear(in: model) }
                .disabled(current == nil)
        }
    }

    private func addContextItem(_ menu: NSMenu, title: String, action: Selector, target: ContextMenuTarget) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = target
        item.representedObject = target
        menu.addItem(item)
    }

    // MARK: - 对比

    private var compareView: some View {
        let _ = model.renderGeneration
        return HStack(spacing: 0) {
            ForEach(Array(model.compareFiles.enumerated()), id: \.element.url) { entry in
                if entry.offset > 0 {
                    Divider()
                }
                comparePane(file: entry.element, index: entry.offset)
            }
        }
        .background(theme.viewerCanvas)
    }

    private func comparePane(file: ImageFile, index: Int) -> some View {
        GeometryReader { geo in
            let metrics = compareMetrics(file: file, viewport: geo.size)
            ZStack {
                compareContent(file, metrics: metrics.content)
                    .frame(width: metrics.content.width, height: metrics.content.height)
                    .offset(x: model.comparePan.x, y: model.comparePan.y)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            .contentShape(Rectangle())
            .gesture(compareDrag)
            .onTapGesture(count: 2) {
                model.openViewerFromCompare(url: file.url, screenLongEdge: screenLongEdge())
            }
            .onAppear {
                publishCompareLayout(file: file, metrics: metrics, viewport: geo.size)
            }
            .onChange(of: geo.size) { _, size in
                publishCompareLayout(file: file, metrics: compareMetrics(file: file, viewport: size), viewport: size)
            }
            .onChange(of: model.compareZoom) { _, _ in
                publishCompareLayout(file: file, metrics: compareMetrics(file: file, viewport: geo.size), viewport: geo.size)
            }
            .onChange(of: model.renderGeneration) { _, _ in
                publishCompareLayout(file: file, metrics: compareMetrics(file: file, viewport: geo.size), viewport: geo.size)
            }
            .overlay(alignment: .bottom) {
                compareLabel(file, index: index)
            }
            .contextMenu {
                Button("在大图中打开") {
                    model.openViewerFromCompare(url: file.url, screenLongEdge: screenLongEdge())
                }
                Button("在访达中显示") {
                    NSWorkspace.shared.activateFileViewerSelecting([file.url])
                }
                Button("拷贝文件名") { Clipboard.copyFilenames([file.filename]) }
                Button("拷贝图片") { copyImages([file.url]) }
                Button("拷贝路径") { Clipboard.copyPaths([file.url.path]) }
            }
        }
    }

    @ViewBuilder
    private func compareContent(_ file: ImageFile, metrics: CGSize) -> some View {
        if file.iCloudState == .notDownloaded {
            if model.isCloudDownloading(file.url) {
                StatePlaceholder(icon: "arrow.down.circle", message: "下载中…")
                    .frame(width: metrics.width, height: metrics.height)
            } else {
                StatePlaceholder(icon: "icloud.and.arrow.down", message: "未下载")
                    .frame(width: metrics.width, height: metrics.height)
            }
        } else if model.failed(file.url) {
            StatePlaceholder(icon: "exclamationmark.triangle", message: "无法打开")
                .frame(width: metrics.width, height: metrics.height)
                .onAppear { model.noteUnavailable(file.url) }
        } else if let image = model.cachedViewerImage(file) {
            Image(decorative: image, scale: 1)
                .resizable()
                .interpolation(.high)
                .frame(width: metrics.width, height: metrics.height)
        } else {
            StatePlaceholder(icon: "photo", message: "加载中…")
                .frame(width: metrics.width, height: metrics.height)
        }
    }

    private func compareMetrics(file: ImageFile, viewport: CGSize) -> (fitScale: Double, content: CGSize) {
        guard let source = model.compareSourceSize(for: file)
            ?? model.cachedViewerImage(file).map({ ImagePixelSize(width: $0.width, height: $0.height) })
        else {
            return (1, CGSize(width: viewport.width, height: viewport.height))
        }
        let pad = Double(theme.spacingLG)
        let fitW = max(Double(viewport.width) - pad * 2, 1)
        let fitH = max(Double(viewport.height) - pad * 2, 1)
        let fitScale = ZoomMath.fitScale(
            imageWidth: Double(source.width),
            imageHeight: Double(source.height),
            viewportWidth: fitW,
            viewportHeight: fitH
        )
        let display = ZoomMath.displayScale(
            fitScale: fitScale,
            multiple: model.compareMultiple(fitScale: fitScale)
        )
        return (
            fitScale,
            CGSize(width: Double(source.width) * display, height: Double(source.height) * display)
        )
    }

    private func publishCompareLayout(file: ImageFile, metrics: (fitScale: Double, content: CGSize), viewport: CGSize) {
        model.noteCompareLayout(
            url: file.url,
            layout: ViewerLayout(
                contentWidth: Double(metrics.content.width),
                contentHeight: Double(metrics.content.height),
                viewportWidth: Double(viewport.width),
                viewportHeight: Double(viewport.height),
                fitScale: metrics.fitScale
            )
        )
    }

    private var compareDrag: some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                if comparePanOrigin == nil { comparePanOrigin = model.comparePan }
                let origin = comparePanOrigin ?? .zero
                model.setComparePan(
                    x: origin.x + Double(value.translation.width),
                    y: origin.y + Double(value.translation.height)
                )
            }
            .onEnded { _ in
                comparePanOrigin = nil
            }
    }

    private func compareLabel(_ file: ImageFile, index: Int) -> some View {
        HStack(spacing: theme.spacingSM) {
            Text("\(index + 1)")
                .font(.caption2.monospacedDigit().weight(.semibold))
                .foregroundStyle(.secondary)
            Text(file.filename)
                .font(.caption)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, theme.spacingMD)
        .padding(.vertical, theme.spacingXS)
        .background(.regularMaterial, in: Capsule())
        .padding(.bottom, theme.spacingMD)
        .allowsHitTesting(false)
        .accessibilityLabel("第 \(index + 1) 张，\(file.filename)")
    }

    // MARK: - 查看器

    private func viewer(_ file: ImageFile) -> some View {
        let _ = model.renderGeneration
        return viewerContent(file)
            .opacity(viewerImageHidden ? 0 : 1)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(theme.viewerCanvas)
            .contextMenu {
                Button("在访达中显示") {
                    NSWorkspace.shared.activateFileViewerSelecting([file.url])
                }
                Button("拷贝文件名") { Clipboard.copyFilenames([file.filename]) }
                Button("拷贝图片") { copyImages([file.url]) }
                Button("拷贝路径") { Clipboard.copyPaths([file.url.path]) }
                Button("分享…") { Sharing.present(urls: [file.url]) }
                ratingContextMenu(file)
                Divider()
                Button("移到废纸篓", role: .destructive) {
                    toasts.deleteSelection(in: model)
                }
            }
            .overlay(alignment: .leading) {
                viewerNavButton(previous: true, file: file)
            }
            .overlay(alignment: .trailing) {
                viewerNavButton(previous: false, file: file)
            }
            .overlay(alignment: .bottomTrailing) {
                if let feedback = ratingFeedback.current {
                    RatingFeedbackBadge(level: feedback.level, clearing: feedback.clearing)
                        .id(feedback.id)
                        .padding(theme.spacingXL)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .overlay(alignment: .topLeading) {
                if showCaptureInfo, !captureSummary.isEmpty {
                    Text(captureSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        .padding(.horizontal, theme.spacingMD)
                        .padding(.vertical, theme.spacingSM)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: theme.radiusSmall))
                        .frame(maxWidth: theme.captureInfoMaxWidth, alignment: .leading)
                        .fixedSize(horizontal: true, vertical: true)
                        .padding(theme.spacingLG)
                        .allowsHitTesting(false)
                        .accessibilityLabel("图片信息")
                }
            }
            .onHover { viewerHovered = $0 }
            .task(id: file.url) {
                await loadViewerDetails(file)
            }
            .onChange(of: file.url) { _, _ in
                panOrigin = nil
                // 命中缓存则立即替换；未命中时先保留上一张的内容，等新内容读完再更新，
                // 避免面板先隐藏再出现造成闪烁。
                if let cached = captureSummaryCache[ImageMetadataKey(url: file.url, modified: file.modificationDate)] {
                    captureSummary = cached
                }
                gifStarted = Date()
                ratingFeedback.dismiss()
                if let image = model.cachedViewerImage(file) {
                    retainedViewerImage = image
                }
            }
            .onChange(of: model.renderGeneration) { _, _ in
                if let image = model.cachedViewerImage(file) {
                    retainedViewerImage = image
                }
            }
    }

    @ViewBuilder
    private func viewerNavButton(previous: Bool, file: ImageFile) -> some View {
        if viewerHovered {
            let index = model.catalog.index(of: file.url) ?? 0
            let enabled = previous ? index > 0 : index + 1 < model.catalog.visibleCount
            Button {
                model.moveSelection(by: previous ? -1 : 1, screenLongEdge: screenLongEdge())
            } label: {
                Image(systemName: previous ? "chevron.left" : "chevron.right")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 38, height: 38)
                    .background(.regularMaterial, in: Circle())
                    .overlay(Circle().strokeBorder(.white.opacity(0.14)))
                    .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
            }
            .buttonStyle(.plain)
            .disabled(!enabled)
            .opacity(enabled ? 1 : 0.35)
            .padding(previous ? .leading : .trailing, theme.spacingLG)
            .help(previous ? "上一张 (←)" : "下一张 (→)")
            .accessibilityLabel(previous ? "上一张" : "下一张")
        }
    }

    private func toggleFit() {
        model.setFit(model.fit == .fit ? .actual : .fit, screenLongEdge: screenLongEdge())
    }

    private func viewerIndexText(_ file: ImageFile) -> String {
        guard let index = model.catalog.index(of: file.url) else { return "" }
        return "\(index + 1)/\(model.catalog.visibleCount)"
    }

    @ViewBuilder
    private func viewerContent(_ file: ImageFile) -> some View {
        if file.iCloudState == .notDownloaded {
            if model.isCloudDownloading(file.url) {
                StatePlaceholder(icon: "arrow.down.circle", message: "下载中…")
            } else {
                StatePlaceholder(icon: "icloud.and.arrow.down", message: "未下载")
            }
        } else if model.failed(file.url) {
            StatePlaceholder(icon: "exclamationmark.triangle", message: "无法打开")
                .onAppear { model.noteUnavailable(file.url) }
        } else if file.format == .gif, gifClip.url == file.url, gifClip.frames.count > 1 {
            animatedGIF(gifClip.frames, delays: gifClip.delays)
        } else if let image = model.cachedViewerImage(file) {
            zoomableImage(image, dimmed: false)
                .onAppear { retainedViewerImage = image }
        } else if let thumbnail = model.cachedThumbnail(file) {
            // 大图未解出时先用网格里的缩略图占位并压暗，避免用户误以为没切换。
            ZStack {
                zoomableImage(thumbnail, dimmed: true)
                ProgressView()
                    .controlSize(.small)
                    .padding(theme.spacingSM)
                    .background(.regularMaterial, in: Capsule())
                    .accessibilityLabel("正在加载")
            }
        } else if let retained = retainedViewerImage {
            ZStack {
                zoomableImage(retained, dimmed: true)
                ProgressView()
                    .controlSize(.small)
                    .padding(theme.spacingSM)
                    .background(.regularMaterial, in: Capsule())
                    .accessibilityLabel("正在加载")
            }
        } else {
            StatePlaceholder(icon: "photo", message: "加载中…")
        }
    }

    private func zoomableImage(_ image: CGImage, dimmed: Bool) -> some View {
        let layout = ViewerImageSizing.layoutSize(
            decodedWidth: image.width,
            decodedHeight: image.height,
            source: model.viewerSourceSize
        )
        let soft = ViewerImageSizing.isUpscalingPreview(
            decodedWidth: image.width,
            decodedHeight: image.height,
            layout: layout
        )
        return zoomCanvas(imageWidth: Double(layout.width), imageHeight: Double(layout.height)) { metrics in
            placedImage(image, metrics: metrics, dimmed: dimmed, soft: soft)
        }
    }

    private func animatedGIF(_ frames: [CGImage], delays: [Double]) -> some View {
        let sample = frames[0]
        let layout = ViewerImageSizing.layoutSize(
            decodedWidth: sample.width,
            decodedHeight: sample.height,
            source: model.viewerSourceSize
        )
        return zoomCanvas(imageWidth: Double(layout.width), imageHeight: Double(layout.height)) { metrics in
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                let index = GIFPlayback.index(
                    elapsed: context.date.timeIntervalSince(gifStarted),
                    delays: delays
                )
                placedImage(frames[min(index, frames.count - 1)], metrics: metrics, dimmed: false, soft: false)
            }
        }
    }

    private func zoomCanvas<Content: View>(imageWidth: Double, imageHeight: Double, @ViewBuilder content: @escaping (CGSize) -> Content) -> some View {
        GeometryReader { geo in
            let metrics = viewerMetrics(imageWidth: imageWidth, imageHeight: imageHeight, viewport: geo.size)
            content(metrics.content)
                .frame(width: geo.size.width, height: geo.size.height)
                .contentShape(Rectangle())
                .gesture(viewerDrag)
                .onTapGesture(count: 2) { toggleFit() }
                .onAppear { publishViewerLayout(metrics, viewport: geo.size) }
                .onChange(of: geo.size) { _, size in
                    publishViewerLayout(viewerMetrics(imageWidth: imageWidth, imageHeight: imageHeight, viewport: size), viewport: size)
                }
                .onChange(of: model.zoom) { _, _ in
                    publishViewerLayout(viewerMetrics(imageWidth: imageWidth, imageHeight: imageHeight, viewport: geo.size), viewport: geo.size)
                }
                .onChange(of: model.viewerSourceSize) { _, _ in
                    publishViewerLayout(viewerMetrics(imageWidth: imageWidth, imageHeight: imageHeight, viewport: geo.size), viewport: geo.size)
                }
                .onChange(of: model.pan) { _, _ in
                    publishViewerLayout(viewerMetrics(imageWidth: imageWidth, imageHeight: imageHeight, viewport: geo.size), viewport: geo.size)
                }
                .onChange(of: imageWidth) { _, _ in
                    publishViewerLayout(viewerMetrics(imageWidth: imageWidth, imageHeight: imageHeight, viewport: geo.size), viewport: geo.size)
                }
                .onChange(of: imageHeight) { _, _ in
                    publishViewerLayout(viewerMetrics(imageWidth: imageWidth, imageHeight: imageHeight, viewport: geo.size), viewport: geo.size)
                }
        }
    }

    private func placedImage(_ image: CGImage, metrics: CGSize, dimmed: Bool, soft: Bool) -> some View {
        Image(decorative: image, scale: 1)
            .resizable()
            .interpolation(soft ? .medium : .high)
            .frame(width: metrics.width, height: metrics.height)
            .opacity(dimmed ? 0.55 : 1)
            .offset(x: model.pan.x, y: model.pan.y)
    }

    private var viewerDrag: some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                if panOrigin == nil { panOrigin = model.pan }
                let origin = panOrigin ?? .zero
                model.setPan(x: origin.x + Double(value.translation.width), y: origin.y + Double(value.translation.height))
            }
            .onEnded { _ in
                panOrigin = nil
            }
    }

    private func viewerMetrics(imageWidth: Double, imageHeight: Double, viewport: CGSize) -> (fitScale: Double, content: CGSize) {
        let pad = Double(theme.spacingLG)
        let fitW = max(Double(viewport.width) - pad * 2, 1)
        let fitH = max(Double(viewport.height) - pad * 2, 1)
        let fitScale = ZoomMath.fitScale(
            imageWidth: imageWidth,
            imageHeight: imageHeight,
            viewportWidth: fitW,
            viewportHeight: fitH
        )
        let display = ZoomMath.displayScale(fitScale: fitScale, multiple: model.zoomMultiple(fitScale: fitScale))
        return (fitScale, CGSize(width: imageWidth * display, height: imageHeight * display))
    }

    private func publishViewerLayout(_ metrics: (fitScale: Double, content: CGSize), viewport: CGSize) {
        model.noteViewerLayout(
            ViewerLayout(
                contentWidth: Double(metrics.content.width),
                contentHeight: Double(metrics.content.height),
                viewportWidth: Double(viewport.width),
                viewportHeight: Double(viewport.height),
                fitScale: metrics.fitScale
            )
        )
        // 记录图片在根内容区域的显示位置，退出大图时从这里开始缩小。
        viewerImageRect = CGRect(
            x: (viewport.width - metrics.content.width) / 2 + model.pan.x,
            y: (viewport.height - metrics.content.height) / 2 + model.pan.y,
            width: metrics.content.width,
            height: metrics.content.height
        )
    }

    private func copySet(for file: ImageFile) -> CopySet {
        CopyRouting.make(clicked: file.url, orderedSelection: model.catalog.deletionTargets.map(\.url))
    }

    /// ⌘C 与分享共用：优先多选，其次当前选中项。
    private var selectionURLs: [URL] {
        let targets = model.catalog.deletionTargets
        if !targets.isEmpty { return targets.map(\.url) }
        return model.catalog.selectedFile.map { [$0.url] } ?? []
    }

    private func shareCurrent() {
        switch model.mode {
        case .viewer:
            if let file = model.catalog.selectedFile {
                Sharing.present(urls: [file.url])
            }
        case .grid:
            Sharing.present(urls: selectionURLs)
        case .compare, .noFolder:
            break
        }
    }

    private func copyPrimaryImage() {
        copyImages(selectionURLs)
    }

    private func copySelectionPaths() {
        let targets = model.catalog.deletionTargets
        let paths = (targets.isEmpty ? model.catalog.selectedFile.map { [$0] } ?? [] : targets).map(\.url.path)
        Clipboard.copyPaths(paths)
    }

    private func loadViewerDetails(_ file: ImageFile) async {
        let url = file.url
        if file.format == .gif {
            gifStarted = Date()
            gifClip.load(url: url, maxPixelSize: min(screenLongEdge(), GIFPlayback.maxPixel))
        } else {
            gifClip.clear()
        }
        let key = ImageMetadataKey(url: url, modified: file.modificationDate)
        if let cached = captureSummaryCache[key] {
            captureSummary = cached
            return
        }
        let summary = await Task.detached(priority: .utility) {
            CaptureInfoReader.load(url: url).summary
        }.value
        captureSummaryCache[key] = summary
        guard file.url == url else { return }
        captureSummary = summary
    }

    private func focusSearch() {
        guard model.mode != .noFolder else { return }
        if model.mode == .viewer {
            pendingSearchFocus = true
            model.closeViewer()
            return
        }
        if model.mode == .compare {
            pendingSearchFocus = true
            model.closeCompare()
            return
        }
        DispatchQueue.main.async { focusSearchField() }
    }

    private func focusSearchField() {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow else { return }
        applySearchFieldWidth(in: window)
        if let field = SearchFieldFinder.find(in: window) {
            window.makeFirstResponder(field)
            return
        }
        DispatchQueue.main.async {
            guard let window = NSApp.keyWindow ?? NSApp.mainWindow else { return }
            self.applySearchFieldWidth(in: window)
            guard let field = SearchFieldFinder.find(in: window) else { return }
            window.makeFirstResponder(field)
        }
    }

    private func applySearchFieldWidth(in window: NSWindow) {
        SearchFieldFinder.applyWidth(
            preferred: theme.searchFieldWidth,
            maximum: theme.searchFieldMaxWidth,
            in: window
        )
    }

    private func copyImages(_ urls: [URL]) {
        guard Clipboard.copyImages(at: urls) else {
            model.statusMessage = urls.count > 1 ? "无法拷贝这些图片" : "无法拷贝这张图片"
            return
        }
    }

    @ViewBuilder
    private var toastView: some View {
        if let toast = toasts.current {
            HStack(spacing: theme.spacingMD) {
                Image(systemName: toast.canUndo ? "trash" : "checkmark.circle")
                    .foregroundStyle(.secondary)
                Text(toast.message)
                    .font(.callout)
                if toast.canUndo {
                    Button("撤销") {
                        toasts.undo(in: model)
                    }
                    .buttonStyle(.borderless)
                    .fontWeight(.semibold)
                    .help("撤销移到废纸篓 (⌘Z)")
                }
                Button {
                    toasts.dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help("关闭")
                .accessibilityLabel("关闭提示")
            }
            .padding(.horizontal, theme.spacingLG)
            .padding(.vertical, theme.spacingSM)
            .background(.regularMaterial, in: Capsule())
            .overlay {
                Capsule().strokeBorder(.white.opacity(0.12))
            }
            .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
            .padding(.bottom, theme.spacingLG)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

/// 大图右下角的分级反馈：设置时弹出黄色徽标，取消时先褪色再淡出。
@MainActor
private final class RatingFeedbackModel: ObservableObject {
    struct Feedback: Identifiable, Equatable {
        let id = UUID()
        let level: Int
        let clearing: Bool
    }

    @Published private(set) var current: Feedback?
    private var dismissTask: Task<Void, Never>?

    /// 设置分级；若目标本来已是该级，BrowserModel 会清除它，此时播放褪色动画。
    func rate(_ level: Int, in model: BrowserModel) {
        let previous = model.catalog.selectedFile.flatMap { model.rating(for: $0) }
        model.setRating(level)
        let updated = model.catalog.selectedFile.flatMap { model.rating(for: $0) }
        if let updated {
            show(Feedback(level: updated, clearing: false))
        } else if let previous {
            show(Feedback(level: previous, clearing: true))
        }
    }

    func clear(in model: BrowserModel) {
        let previous = model.catalog.selectedFile.flatMap { model.rating(for: $0) }
        model.clearRating()
        if let previous {
            show(Feedback(level: previous, clearing: true))
        }
    }

    func dismiss() {
        dismissTask?.cancel()
        current = nil
    }

    private func show(_ feedback: Feedback) {
        dismissTask?.cancel()
        withAnimation(.spring(response: 0.28, dampingFraction: 0.72)) {
            current = feedback
        }
        let delay: UInt64 = feedback.clearing ? 1_100_000_000 : 900_000_000
        dismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled, self?.current?.id == feedback.id else { return }
            withAnimation(.easeOut(duration: feedback.clearing ? 0.4 : 0.28)) {
                self?.current = nil
            }
        }
    }
}

/// macOS 26 起，相邻工具栏项会共用一块背景。固定间距把它们拆成独立的组。
private struct ToolbarGroupBreak: ToolbarContent {
    var body: some ToolbarContent {
        if #available(macOS 26.0, *) {
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }
    }
}

/// 设置分级时弹入黄色徽标；取消分级时先褪色，再由外层淡出。
private struct RatingFeedbackBadge: View {
    @Environment(\.appTheme) private var theme
    let level: Int
    let clearing: Bool
    @State private var appeared = false
    @State private var desaturated = false

    var body: some View {
        RatingBadge(level: level, size: theme.ratingFeedbackSize)
            .saturation(desaturated ? 0 : 1)
            .scaleEffect(appeared ? 1 : 0.7)
            .opacity(appeared ? 1 : 0)
            .onAppear {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                    appeared = true
                }
            }
            .task(id: clearing) {
                guard clearing else { return }
                try? await Task.sleep(nanoseconds: 150_000_000)
                withAnimation(.easeInOut(duration: 0.4)) {
                    desaturated = true
                }
            }
            .accessibilityLabel(clearing ? "已取消分级" : "分级 \(level)")
    }
}

@MainActor
private final class ToastModel: ObservableObject {
    struct Toast: Identifiable, Equatable {
        let id = UUID()
        let message: String
        let canUndo: Bool
    }

    @Published private(set) var current: Toast?
    private var dismissTask: Task<Void, Never>?

    func deleteSelection(in model: BrowserModel) {
        let before = model.catalog.files.count
        model.deleteSelected()
        let removed = before - model.catalog.files.count
        guard removed > 0 else { return }
        show(removed > 1 ? "已将 \(removed) 张移到废纸篓" : "已移到废纸篓", canUndo: true)
    }

    func undo(in model: BrowserModel) {
        let before = model.catalog.files.count
        model.undo()
        let restored = model.catalog.files.count - before
        guard restored > 0 else { return }
        show(restored > 1 ? "已恢复 \(restored) 张" : "已恢复", canUndo: false)
    }

    func show(_ message: String, canUndo: Bool) {
        dismissTask?.cancel()
        current = Toast(message: message, canUndo: canUndo)
        let id = current?.id
        let delay: UInt64 = canUndo ? 6_000_000_000 : 3_000_000_000
        dismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled, self?.current?.id == id else { return }
            self?.current = nil
        }
    }

    func dismiss() {
        dismissTask?.cancel()
        current = nil
    }
}

/// 筛选面板中的一行：点击只切换勾选，不关闭面板。
private struct FilterMenuRow: View {
    @Environment(\.appTheme) private var theme
    let title: String
    let checked: Bool
    let enabled: Bool
    var reservesRatingSlot = false
    var ratingLevel: Int?
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: theme.spacingSM) {
                if let ratingLevel {
                    RatingBadge(level: ratingLevel, showsShadow: false)
                    .accessibilityHidden(true)
                } else if reservesRatingSlot {
                    Color.clear
                        .frame(width: theme.badgeHeight, height: theme.badgeHeight)
                }
                Text(title)
                    .foregroundStyle(.primary)
                Spacer(minLength: theme.spacingSM)
                Image(systemName: "checkmark")
                    .fontWeight(.semibold)
                    .opacity(checked ? 1 : 0)
                    .frame(width: theme.menuCheckmarkWidth, alignment: .trailing)
            }
            .padding(.horizontal, theme.spacingSM)
            .padding(.vertical, theme.spacingXS)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: theme.radiusBadge)
                    .fill(hovered && enabled ? theme.recentRowHoverFill : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .onHover { hovered = $0 }
        .accessibilityValue(checked ? "已勾选" : "未勾选")
    }
}

private struct RecentFolderRow: View {
    @Environment(\.appTheme) private var theme
    let url: URL
    let missing: Bool
    let onOpen: () -> Void
    let onRemove: () -> Void
    @State private var hovered = false

    var body: some View {
        HStack(spacing: theme.spacingSM) {
            Button(action: onOpen) {
                HStack(spacing: theme.spacingSM) {
                    Image(systemName: "folder")
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: theme.spacingXS) {
                        Text(url.lastPathComponent)
                            .lineLimit(1)
                            .foregroundStyle(.primary)
                        Text(missing ? "路径已不存在" : url.path)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(missing)
            .accessibilityLabel(missing ? "\(url.lastPathComponent)，路径已不存在" : url.lastPathComponent)

            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .opacity(hovered ? 1 : 0)
            .help("从最近打开中移除")
            .accessibilityLabel("从最近打开中移除 \(url.lastPathComponent)")
        }
        .padding(.horizontal, theme.spacingMD)
        .padding(.vertical, theme.spacingSM)
        .background(
            hovered ? theme.recentRowHoverFill : theme.recentRowFill,
            in: RoundedRectangle(cornerRadius: theme.radiusSmall)
        )
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .contextMenu {
            Button("从最近打开中移除", role: .destructive) { onRemove() }
        }
    }
}

/// 空状态 / 加载状态 / 错误状态的统一占位组件。
struct StatePlaceholder: View {
    @Environment(\.appTheme) private var theme

    var icon: String
    var message: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: theme.spacingMD) {
            Image(systemName: icon)
                .font(.largeTitle)
                .imageScale(.large)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.tertiary)
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
    }
}

func screenLongEdge() -> Int {
    let screen = NSScreen.main
    let scale = screen?.backingScaleFactor ?? 2
    let width = Int((screen?.frame.width ?? 1440) * scale)
    let height = Int((screen?.frame.height ?? 900) * scale)
    return max(width, height)
}

private final class ContextMenuTarget: NSObject {
    var onOpen: (() -> Void)?
    var onCompare: (() -> Void)?
    var onReveal: (() -> Void)?
    var onCopyName: (() -> Void)?
    var onCopyImage: (() -> Void)?
    var onCopyPath: (() -> Void)?
    var onShare: (() -> Void)?
    var onTrash: (() -> Void)?
    var onRate: ((Int) -> Void)?
    var onClearRating: (() -> Void)?

    @objc func openAction(_ sender: Any?) { onOpen?() }
    @objc func compareAction(_ sender: Any?) { onCompare?() }
    @objc func revealAction(_ sender: Any?) { onReveal?() }
    @objc func copyNameAction(_ sender: Any?) { onCopyName?() }
    @objc func copyImageAction(_ sender: Any?) { onCopyImage?() }
    @objc func copyPathAction(_ sender: Any?) { onCopyPath?() }
    @objc func shareAction(_ sender: Any?) { onShare?() }
    @objc func trashAction(_ sender: Any?) { onTrash?() }
    @objc func rateAction(_ sender: NSMenuItem) { onRate?(sender.tag) }
    @objc func clearRatingAction(_ sender: Any?) { onClearRating?() }
}

private struct EventMonitor: NSViewRepresentable {
    @Binding var scroll: ScrollAccumulator
    var model: BrowserModel
    var toasts: ToastModel
    var ratingFeedback: RatingFeedbackModel
    var gridZoom: GridZoomController
    var filterMenuPresented: Bool
    var isTransitioning: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> MonitorHostView {
        let view = MonitorHostView()
        view.coordinator = context.coordinator
        return view
    }

    func updateNSView(_ nsView: MonitorHostView, context: Context) {
        context.coordinator.scroll = $scroll
        context.coordinator.model = model
        context.coordinator.toasts = toasts
        context.coordinator.ratingFeedback = ratingFeedback
        context.coordinator.gridZoom = gridZoom
        context.coordinator.filterMenuPresented = filterMenuPresented
        context.coordinator.isTransitioning = isTransitioning
        nsView.coordinator = context.coordinator
    }

    @MainActor
    final class Coordinator {
        var scroll: Binding<ScrollAccumulator>?
        var model: BrowserModel?
        var toasts: ToastModel?
        var ratingFeedback: RatingFeedbackModel?
        var gridZoom: GridZoomController?
        var filterMenuPresented = false
        var isTransitioning = false

        func handleKeyDown(_ event: NSEvent) -> NSEvent? {
            guard let model else { return event }
            // 筛选面板打开时按键交给面板处理（Esc 关闭），不再驱动网格选择/打开/删除。
            if filterMenuPresented { return event }
            let chord = KeyChord(
                keyCode: event.keyCode,
                command: event.modifierFlags.contains(.command),
                shift: event.modifierFlags.contains(.shift),
                charactersIgnoringModifiers: event.charactersIgnoringModifiers ?? ""
            )
            let editingText = NSApp.keyWindow?.firstResponder is NSTextView
            let focus: KeyFocus = editingText ? .keyword : .browser
            let action = interpretKey(chord, focus: focus, mode: model.mode)
            // 过渡动画期间不接受再次切换模式或换图，避免动画与界面状态错位。
            if isTransitioning {
                switch action {
                case .openViewer, .closeViewer, .move, .moveRow, .openCompare:
                    return nil
                default:
                    break
                }
            }
            switch action {
            case .passThrough:
                return event
            case .resignKeywordFocus:
                NSApp.keyWindow?.makeFirstResponder(nil)
                return nil
            case .deletePhoto:
                if let toasts {
                    toasts.deleteSelection(in: model)
                } else {
                    model.deleteSelected()
                }
                return nil
            case .undoTrash:
                if let toasts {
                    toasts.undo(in: model)
                } else {
                    model.undo()
                }
                return nil
            case .move(let delta):
                model.moveSelection(by: delta, screenLongEdge: screenLongEdge())
                return nil
            case .moveRow(let rows):
                model.moveSelection(byRows: rows, columns: gridZoom?.columns ?? 1, screenLongEdge: screenLongEdge())
                return nil
            case .setRating(let level):
                if model.mode == .viewer {
                    ratingFeedback?.rate(level, in: model)
                } else {
                    model.setRating(level)
                }
                return nil
            case .toggleRatingFilter(let level):
                model.toggleRatingFilter(level)
                return nil
            case .focusSearch:
                NotificationCenter.default.post(name: .focusSearchRequested, object: nil)
                return nil
            case .openViewer:
                NSApp.keyWindow?.makeFirstResponder(nil)
                model.openViewer(screenLongEdge: screenLongEdge())
                return nil
            case .openCompare:
                if !model.openCompare(screenLongEdge: screenLongEdge()) {
                    toasts?.show("请选择 2 到 3 张图片进行对比", canUndo: false)
                }
                return nil
            case .closeViewer:
                if model.mode == .compare {
                    model.closeCompare()
                } else if model.canReturnToCompare {
                    model.returnToCompare(screenLongEdge: screenLongEdge())
                } else {
                    model.closeViewer()
                }
                return nil
            case .zoomIn:
                if model.mode == .compare {
                    model.zoomCompare(by: ZoomMath.step, screenLongEdge: screenLongEdge())
                } else {
                    model.zoom(by: ZoomMath.step, screenLongEdge: screenLongEdge())
                }
                return nil
            case .zoomOut:
                if model.mode == .compare {
                    model.zoomCompare(by: 1 / ZoomMath.step, screenLongEdge: screenLongEdge())
                } else {
                    model.zoom(by: 1 / ZoomMath.step, screenLongEdge: screenLongEdge())
                }
                return nil
            case .copyImage:
                NotificationCenter.default.post(name: .copyImageRequested, object: nil)
                return nil
            case .toggleCaptureInfo:
                NotificationCenter.default.post(name: .toggleCaptureInfoRequested, object: nil)
                return nil
            case .consume:
                return nil
            case .openFolder:
                return event
            }
        }

        func handleMagnify(_ event: NSEvent) -> NSEvent? {
            guard let model else { return event }
            if isTransitioning { return nil }
            switch model.mode {
            case .viewer:
                model.applyMagnification(event.magnification, screenLongEdge: screenLongEdge())
                return nil
            case .compare:
                model.applyCompareMagnification(event.magnification, screenLongEdge: screenLongEdge())
                return nil
            case .grid:
                // 网格不支持双指缩放，事件交给系统默认处理。
                return event
            case .noFolder:
                return event
            }
        }

        func handleScrollWheel(_ event: NSEvent) -> NSEvent? {
            guard let model, let scroll else { return event }
            // 过渡期间不滚动、不缩放，保证动画终点与目标布局一致。
            if isTransitioning { return nil }
            if model.mode == .compare {
                if event.modifierFlags.contains(.command) {
                    // 惯性事件会带上一段手势的余量，混进缩放会突然改变倍率。
                    if event.momentumPhase.isEmpty {
                        model.applyCompareScrollZoom(event.scrollingDeltaY, screenLongEdge: screenLongEdge())
                    }
                } else if model.comparePrefersPan {
                    model.comparePanBy(dx: event.scrollingDeltaX, dy: event.scrollingDeltaY)
                }
                return nil
            }
            guard model.mode == .viewer else { return event }
            if event.modifierFlags.contains(.command) {
                if event.momentumPhase.isEmpty {
                    model.applyScrollZoom(event.scrollingDeltaY, screenLongEdge: screenLongEdge())
                }
                return nil
            }
            if model.prefersPan {
                model.panBy(dx: event.scrollingDeltaX, dy: event.scrollingDeltaY)
                return nil
            }
            let raw = specDeltas(
                scrollingDeltaX: event.scrollingDeltaX,
                scrollingDeltaY: event.scrollingDeltaY
            )
            let sample = ScrollSample(
                deltaX: raw.x,
                deltaY: raw.y,
                precise: event.hasPreciseScrollingDeltas,
                fingerDown: event.phase.contains(.began) || event.phase.contains(.changed) || event.phase.contains(.stationary),
                inertial: event.momentumPhase != [] && event.phase == []
            )
            var accumulator = scroll.wrappedValue
            let step = accumulator.consume(sample)
            scroll.wrappedValue = accumulator
            if step != 0 {
                model.moveSelection(by: step, screenLongEdge: screenLongEdge())
            }
            return step == 0 ? event : nil
        }
    }
}

private final class MonitorHostView: NSView {
    weak var coordinator: EventMonitor.Coordinator?
    private var keyMonitor: Any?
    private var scrollMonitor: Any?
    private var magnifyMonitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            installMonitors()
        } else {
            removeMonitors()
        }
    }

    deinit {
        removeMonitors()
    }

    private func installMonitors() {
        guard keyMonitor == nil, let coordinator else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated {
                coordinator.handleKeyDown(event)
            }
        }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            MainActor.assumeIsolated {
                coordinator.handleScrollWheel(event)
            }
        }
        magnifyMonitor = NSEvent.addLocalMonitorForEvents(matching: .magnify) { event in
            MainActor.assumeIsolated {
                coordinator.handleMagnify(event)
            }
        }
    }

    private func removeMonitors() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        if let scrollMonitor {
            NSEvent.removeMonitor(scrollMonitor)
            self.scrollMonitor = nil
        }
        if let magnifyMonitor {
            NSEvent.removeMonitor(magnifyMonitor)
            self.magnifyMonitor = nil
        }
    }
}
