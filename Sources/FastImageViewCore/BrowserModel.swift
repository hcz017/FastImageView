import CoreGraphics
import Foundation
import Observation

public protocol FolderScanning {
    func scan(folder: URL) throws -> [ImageFile]
    func scanWithIdentity(folder: URL) throws -> FolderScan
}

public extension FolderScanning {
    /// 测试替身默认只提供文件列表；真实扫描器会同时返回文件身份。
    func scanWithIdentity(folder: URL) throws -> FolderScan {
        FolderScan(files: try scan(folder: folder), identityByName: [:])
    }
}

public struct UndoEntry: Equatable, Sendable {
    public var files: [ImageFile]
    public var trashURLs: [URL]

    public init(files: [ImageFile], trashURLs: [URL]) {
        self.files = files
        self.trashURLs = trashURLs
    }
}

@MainActor
public protocol PreviewPipeline: AnyObject {
    var generation: Int { get }
    var onGenerationChange: (() -> Void)? { get set }
    func reset()
    /// 切换目录。真实实现保留缩略图内存缓存；测试替身默认沿用 reset。
    func beginFolder(url: URL)
    /// 退出前把待写的磁盘索引刷出去。默认无需处理。
    func flush()
    func cancel(url: URL)
    func requestThumbnail(file: ImageFile)
    func prefetchThumbnail(file: ImageFile)
    func cancelQueuedThumbnail(url: URL)
    func showViewer(current: ImageFile, previous: ImageFile?, next: ImageFile?, maxPixelSize: Int)
    /// 带浏览方向预取的版本；`ahead` 按由近到远排列。
    func showViewer(current: ImageFile, previous: ImageFile?, next: ImageFile?, ahead: [ImageFile], prefetchPixelSize: Int, maxPixelSize: Int)
    func showCompare(files: [ImageFile], maxPixelSize: Int)
    func cachedThumbnail(file: ImageFile) -> CGImage?
    func cachedViewerImage(file: ImageFile) -> CGImage?
    func didFail(url: URL) -> Bool
    /// 缩略图排队/解码中的数量，供后台预热背压。测试替身默认 0。
    var thumbnailBacklog: Int { get }
}

public extension PreviewPipeline {
    /// 测试替身默认保持旧的“切目录即清空”行为。
    func beginFolder(url: URL) {
        reset()
    }

    func flush() {}

    /// 测试替身默认忽略预取参数，行为与原 showViewer 一致。
    func showViewer(
        current: ImageFile,
        previous: ImageFile?,
        next: ImageFile?,
        ahead: [ImageFile],
        prefetchPixelSize: Int,
        maxPixelSize: Int
    ) {
        showViewer(current: current, previous: previous, next: next, maxPixelSize: maxPixelSize)
    }

    var thumbnailBacklog: Int { 0 }

    /// 视口外的预取。测试替身默认并进普通缩略图请求。
    func prefetchThumbnail(file: ImageFile) {
        requestThumbnail(file: file)
    }

    /// 默认实现让测试替身无需改动即可编译。
    func showCompare(files: [ImageFile], maxPixelSize: Int) {
        guard let current = files.first else { return }
        showViewer(
            current: current,
            previous: files.count > 1 ? files[1] : nil,
            next: files.count > 2 ? files[2] : nil,
            maxPixelSize: maxPixelSize
        )
    }
}

@MainActor
@Observable
public final class BrowserModel {
    /// 对比会话快照，用于从大图返回。
    private struct CompareReturn {
        var files: [ImageFile]
        var sourceSizes: [URL: ImagePixelSize]
        var zoom: ViewerZoom
        var pan: ImagePan
    }

    public private(set) var folderURL: URL?
    public var pendingFolderURL: URL?
    public private(set) var catalog = ImageCatalog()
    public private(set) var mode: BrowserMode = .noFolder
    public private(set) var openError: String?
    public var statusMessage: String?
    public private(set) var zoom: ViewerZoom = .fit
    public private(set) var pan = ImagePan.zero
    public private(set) var compareFiles: [ImageFile] = []
    public private(set) var compareZoom: ViewerZoom = .fit
    public private(set) var comparePan = ImagePan.zero
    public private(set) var compareLayouts: [URL: ViewerLayout] = [:]
    private var compareSourceSizes: [URL: ImagePixelSize] = [:]
    /// 从对比进入大图时暂存的会话，供返回按钮与 Esc 恢复。
    private var compareReturn: CompareReturn?
    public private(set) var viewerLayout: ViewerLayout?
    public private(set) var viewerSourceSize: ImagePixelSize?
    public private(set) var screenLongEdge = 1800
    public private(set) var renderGeneration = 0
    public private(set) var generation = 0
    public private(set) var isScanning = false
    public private(set) var listingRevision = 0
    public private(set) var recentFolders: [URL]
    /// 文件标准路径 → 分级（1...5）。
    public private(set) var ratings: [String: Int]
    private var recentList: RecentFolderList
    private let recentDefaults: UserDefaults?
    private let ratingStore: any RatingStoring
    /// 分级版本号。后台扫描期间若用户改过分级，回主线程后按新值重算映射。
    private var ratingsRevision = 0
    private let sessionStore: any SessionStoring
    /// 扫描完成后要定位到大图的文件；`private(set)` 便于测试断言恢复结果。
    private(set) var pendingSelectionURL: URL?
    private var pendingSelectionURLs: [URL] = []
    /// 最近一次切换的方向（+1 向后、-1 向前），用于按浏览方向预取。
    public private(set) var browsingDirection = 1
    private var thumbnailWarmTask: Task<Void, Never>?
    private let thumbnailWarmBacklog = 8
    private var undoStack: [UndoEntry] = []
    private var fileIdentity: [String: String] = [:]
    /// 本次会话打开过的目录列表。再次切回时先铺网格，再后台扫描确认变化。
    private var listingCache: [String: FolderScan] = [:]
    private var listingCacheOrder: [String] = []
    private let listingCacheLimit = 4
    private var folderRefreshTask: Task<Void, Never>?
    private var captureDateTask: Task<Void, Never>?
    private var captureDateDelayTask: Task<Void, Never>?
    private var captureDateGeneration = 0
    /// 路径和修改时间都对上才算读过。文件被替换后会重新读。
    private var captureDateAttempted = Set<String>()
    private let captureDateLoader: any CaptureDateLoading
    private let captureDateStore: any CaptureDateStoring
    private var viewerSourceKey: ImageMetadataKey?
    /// 后台元数据读回的代号：切换图片或目录后丢弃过期结果。
    private var viewerSourceToken = 0
    private var folderWatch: any FolderWatching
    private let scanner: any FolderScanning
    private let deletion: DeletionService
    private let previews: any PreviewPipeline
    private let cloudDownloader: any CloudDownloading
    private let metadataCache: ImageMetadataCache
    /// 正在下载（含排队）的云盘文件，供界面显示「下载中…」。
    public private(set) var cloudDownloadingURLs = Set<URL>()
    private var activeCloudURLs = Set<URL>()
    private var queuedCloudURLs: [URL] = []
    private var cloudStartedAt: [URL: Date] = [:]
    private var cloudPollTask: Task<Void, Never>?
    private let cloudDownloadLimit = 4
    private let cloudDownloadTimeout: TimeInterval = 300

    public init(
        scanner: any FolderScanning,
        deletion: DeletionService,
        previews: any PreviewPipeline,
        recentFolders: RecentFolderList = RecentFolderList(),
        recentDefaults: UserDefaults? = nil,
        folderWatch: any FolderWatching = IdleFolderWatch(),
        ratingStore: any RatingStoring = InMemoryRatingStore(),
        cloudDownloader: any CloudDownloading = UbiquitousDownloader(),
        captureDateLoader: any CaptureDateLoading = ImageIOCaptureDateLoader(),
        captureDateStore: any CaptureDateStoring = MemoryCaptureDateStore(),
        metadataCache: ImageMetadataCache = ImageMetadataCache(),
        sessionStore: any SessionStoring = InMemorySessionStore()
    ) {
        self.scanner = scanner
        self.deletion = deletion
        self.previews = previews
        self.recentList = recentFolders
        self.recentFolders = recentFolders.urls
        self.recentDefaults = recentDefaults
        self.folderWatch = folderWatch
        self.ratingStore = ratingStore
        self.cloudDownloader = cloudDownloader
        self.captureDateLoader = captureDateLoader
        self.captureDateStore = captureDateStore
        self.metadataCache = metadataCache
        self.sessionStore = sessionStore
        self.ratings = ratingStore.load()
        let savedSort = ImageSort(defaults: recentDefaults)
        if savedSort != .filename {
            catalog.setSort(savedSort)
        }
        let savedDirection = ImageSortDirection(defaults: recentDefaults)
        if savedDirection != .ascending {
            catalog.setSortDirection(savedDirection)
        }
        self.renderGeneration = previews.generation
        previews.onGenerationChange = { [weak self] in
            guard let self else { return }
            self.renderGeneration = self.previews.generation
        }
    }

    public static func live() -> BrowserModel {
        let defaults = UserDefaults.standard
        // 网格与查看器共享同一份元数据缓存，避免切图时重复读文件头。
        let metadata = ImageMetadataCache()
        return BrowserModel(
            scanner: FolderScanner(),
            deletion: DeletionService(storage: FileManagerTrashStorage()),
            previews: LivePreviewPipeline(diskThumbnails: ThumbnailDiskStore.live(), metadataCache: metadata),
            recentFolders: RecentFolderList(defaults: defaults),
            recentDefaults: defaults,
            folderWatch: DispatchFolderWatch(),
            ratingStore: UserDefaultsRatingStore(defaults: defaults),
            captureDateStore: CaptureDateDiskStore.live() ?? MemoryCaptureDateStore(),
            metadataCache: metadata,
            sessionStore: UserDefaultsSessionStore(defaults: defaults)
        )
    }

    public var canUndo: Bool { !undoStack.isEmpty }

    public var fit: ViewerFit {
        switch zoom {
        case .fit: return .fit
        case .actual, .multiple: return .actual
        }
    }

    public var prefersPan: Bool {
        switch zoom {
        case .fit:
            return false
        case .actual, .multiple:
            guard let layout = viewerLayout else { return true }
            return ZoomMath.prefersPan(
                contentWidth: layout.contentWidth,
                contentHeight: layout.contentHeight,
                viewportWidth: layout.viewportWidth,
                viewportHeight: layout.viewportHeight
            )
        }
    }

    public var zoomLabel: String {
        switch zoom {
        case .fit:
            return "适合"
        case .actual:
            return "100%"
        case .multiple(let value):
            let percent = Int((ZoomMath.displayScale(fitScale: viewerLayout?.fitScale ?? 1, multiple: value) * 100).rounded())
            return "\(percent)%"
        }
    }

    public func zoomMultiple(fitScale: Double) -> Double {
        switch zoom {
        case .fit:
            return 1
        case .actual:
            return ZoomMath.actualMultiple(fitScale: fitScale)
        case .multiple(let value):
            return value
        }
    }

    // MARK: 对比模式

    /// 全部可见选中项；超过 3 张时 `openCompare` 会拒绝，入口据此禁用。
    public var compareCandidateFiles: [ImageFile] { catalog.compareSelection(limit: .max) }

    public var canOpenCompare: Bool { (2...3).contains(compareCandidateFiles.count) }

    /// 大图是否由对比模式进入，可返回对比。
    public var canReturnToCompare: Bool { mode == .viewer && compareReturn != nil }

    public func compareSourceSize(for file: ImageFile) -> ImagePixelSize? {
        compareSourceSizes[file.url]
    }

    public func compareMultiple(fitScale: Double) -> Double {
        switch compareZoom {
        case .fit:
            return 1
        case .actual:
            return ZoomMath.actualMultiple(fitScale: fitScale)
        case .multiple(let value):
            return value
        }
    }

    public var comparePrefersPan: Bool {
        switch compareZoom {
        case .fit: return false
        case .actual, .multiple: return true
        }
    }

    public var compareZoomLabel: String {
        switch compareZoom {
        case .fit:
            return "适合"
        case .actual:
            return "100%"
        case .multiple(let value):
            let fitScale = compareLayouts.values.map(\.fitScale).min() ?? 1
            let percent = Int((ZoomMath.displayScale(fitScale: fitScale, multiple: value) * 100).rounded())
            return "\(percent)%"
        }
    }

    /// 仅当选中 2–3 张时进入；失败返回 `false` 且不改变模式。
    @discardableResult
    public func openCompare(screenLongEdge: Int) -> Bool {
        let files = compareCandidateFiles
        guard (2...3).contains(files.count) else { return false }
        if mode == .viewer { closeViewer() }
        self.screenLongEdge = screenLongEdge
        compareFiles = files
        compareSourceSizes = [:]
        var pending: [(url: URL, modified: Date)] = []
        for file in files where file.iCloudState != .notDownloaded {
            let key = ImageMetadataKey(url: file.url, modified: file.modificationDate)
            switch metadataCache.lookup(key: key) {
            case .hit(let size):
                if let size { compareSourceSizes[file.url] = size }
            case .miss:
                pending.append((file.url, file.modificationDate))
            }
        }
        compareZoom = .fit
        comparePan = .zero
        compareLayouts = [:]
        mode = .compare
        refreshCompareImages()
        loadCompareSourceSizes(pending)
        saveSession()
        return true
    }

    /// 未命中缓存的对比图在后台补读；回主线程后只更新仍在本轮对比里的文件。
    private func loadCompareSourceSizes(_ pending: [(url: URL, modified: Date)]) {
        guard !pending.isEmpty else { return }
        let cache = metadataCache
        Task.detached(priority: .utility) {
            var sizes: [URL: ImagePixelSize] = [:]
            for entry in pending {
                guard cache.claimLoad(url: entry.url, modified: entry.modified) else { continue }
                if let size = cache.load(url: entry.url, modified: entry.modified) {
                    sizes[entry.url] = size
                }
            }
            guard !sizes.isEmpty else { return }
            let loaded = sizes
            await MainActor.run { [weak self] in
                guard let self, self.mode == .compare else { return }
                let active = Set(self.compareFiles.map(\.url))
                for (url, size) in loaded where active.contains(url) {
                    self.compareSourceSizes[url] = size
                }
            }
        }
    }

    public func closeCompare() {
        let wasComparing = mode == .compare
        if wasComparing { mode = .grid }
        compareReturn = nil
        compareFiles = []
        compareSourceSizes = [:]
        compareZoom = .fit
        comparePan = .zero
        compareLayouts = [:]
        startThumbnailWarm()
        if wasComparing { saveSession() }
    }

    public func openViewerFromCompare(url: URL, screenLongEdge: Int) {
        guard compareFiles.contains(where: { $0.url == url }) else { return }
        self.screenLongEdge = screenLongEdge
        var next = catalog
        next.focus(url: url)
        catalog = next
        let snapshot = CompareReturn(
            files: compareFiles,
            sourceSizes: compareSourceSizes,
            zoom: compareZoom,
            pan: comparePan
        )
        closeCompare()
        compareReturn = snapshot
        browsingDirection = 1
        zoom = .fit
        pan = .zero
        mode = .viewer
        refreshViewer()
    }

    /// 从大图返回对比；仅当本次大图由对比进入时有效。
    @discardableResult
    public func returnToCompare(screenLongEdge: Int) -> Bool {
        guard mode == .viewer, let snapshot = compareReturn else { return false }
        self.screenLongEdge = screenLongEdge
        compareReturn = nil
        compareFiles = snapshot.files
        compareSourceSizes = snapshot.sourceSizes
        compareZoom = snapshot.zoom
        comparePan = snapshot.pan
        compareLayouts = [:]
        resetViewerSource()
        mode = .compare
        refreshCompareImages()
        saveSession()
        return true
    }

    public func setCompareFit(_ fit: ViewerFit, screenLongEdge: Int) {
        guard mode == .compare else { return }
        self.screenLongEdge = screenLongEdge
        compareZoom = fit == .fit ? .fit : .actual
        comparePan = .zero
        refreshCompareImages()
    }

    public func setCompareZoomMultiple(_ raw: Double, screenLongEdge: Int) {
        guard mode == .compare else { return }
        self.screenLongEdge = screenLongEdge
        let previous = compareMaxPixel
        let clamped = ZoomMath.clamp(raw)
        if ZoomMath.isFit(clamped) {
            compareZoom = .fit
            comparePan = .zero
        } else {
            compareZoom = .multiple(clamped)
            reclampComparePan()
        }
        if previous != compareMaxPixel { refreshCompareImages() }
    }

    public func zoomCompare(by factor: Double, screenLongEdge: Int) {
        let fitScale = compareLayouts.values.map(\.fitScale).min() ?? 1
        setCompareZoomMultiple(compareMultiple(fitScale: fitScale) * factor, screenLongEdge: screenLongEdge)
    }

    public func applyCompareMagnification(_ magnification: Double, screenLongEdge: Int) {
        guard let current = compareGestureMultiple else { return }
        setCompareGestureMultiple(
            ZoomMath.applyingMagnify(multiple: current, magnification: magnification),
            screenLongEdge: screenLongEdge
        )
    }

    public func applyCompareScrollZoom(_ deltaY: Double, screenLongEdge: Int) {
        guard let current = compareGestureMultiple else { return }
        setCompareGestureMultiple(
            ZoomMath.applyingScroll(multiple: current, deltaY: deltaY),
            screenLongEdge: screenLongEdge
        )
    }

    /// 手势缩放基于当前倍率；`actual` 需要各格布局才能换算成共享倍率。
    private var compareGestureMultiple: Double? {
        switch compareZoom {
        case .fit:
            return 1
        case .actual:
            guard let fitScale = compareLayouts.values.map(\.fitScale).min() else { return nil }
            return ZoomMath.actualMultiple(fitScale: fitScale)
        case .multiple(let value):
            return value
        }
    }

    /// 连续手势缩放以「适合」为下限，且不在 1 附近吸附回 `.fit`，
    /// 否则捏合初期的负向抖动会让画面先缩到比当前更小。
    private func setCompareGestureMultiple(_ raw: Double, screenLongEdge: Int) {
        guard mode == .compare else { return }
        self.screenLongEdge = screenLongEdge
        let previous = compareMaxPixel
        let clamped = ZoomMath.clamp(raw)
        if clamped <= 1 {
            compareZoom = .fit
            comparePan = .zero
        } else {
            compareZoom = .multiple(clamped)
            reclampComparePan()
        }
        if previous != compareMaxPixel { refreshCompareImages() }
    }

    public func noteCompareLayout(url: URL, layout: ViewerLayout) {
        guard compareFiles.contains(where: { $0.url == url }) else { return }
        guard compareLayouts[url] != layout else { return }
        compareLayouts[url] = layout
        reclampComparePan()
    }

    public func setComparePan(x: Double, y: Double) {
        comparePan = ComparePan.clamped(x: x, y: y, layouts: Array(compareLayouts.values))
    }

    public func comparePanBy(dx: Double, dy: Double) {
        setComparePan(x: comparePan.x + dx, y: comparePan.y + dy)
    }

    private var compareMaxPixel: Int {
        PreviewMaxPixel.compare(zoom: compareZoom, panes: compareFiles.count, screenLongEdge: screenLongEdge)
    }

    private func refreshCompareImages() {
        guard !compareFiles.isEmpty else { return }
        for file in compareFiles where file.iCloudState == .notDownloaded {
            requestCloudDownload(file)
        }
        previews.showCompare(files: compareFiles, maxPixelSize: compareMaxPixel)
    }

    private func reclampComparePan() {
        comparePan = ComparePan.clamped(
            x: comparePan.x,
            y: comparePan.y,
            layouts: Array(compareLayouts.values)
        )
    }

    /// 对比快照跟随目录与筛选：不足 2 张时退回网格。
    private func refreshCompare() {
        guard mode == .compare else { return }
        let visible = Set(catalog.filtered.map(\.url))
        let kept = compareFiles.filter { visible.contains($0.url) }
        guard kept.count >= 2 else {
            closeCompare()
            return
        }
        let keptURLs = Set(kept.map(\.url))
        guard keptURLs != Set(compareFiles.map(\.url)) else { return }
        compareFiles = kept
        compareSourceSizes = compareSourceSizes.filter { keptURLs.contains($0.key) }
        compareLayouts = compareLayouts.filter { keptURLs.contains($0.key) }
        reclampComparePan()
        refreshCompareImages()
    }

    public func beginOpen() -> Int {
        generation += 1
        isScanning = true
        resetCloudDownloads()
        resetCaptureDates()
        resetViewerSource()
        thumbnailWarmTask?.cancel()
        thumbnailWarmTask = nil
        browsingDirection = 1
        return generation
    }

    public func setSort(_ sort: ImageSort) {
        guard catalog.sort != sort else { return }
        catalog.setSort(sort)
        if let recentDefaults {
            sort.save(to: recentDefaults)
        }
        scheduleCaptureDateLoad()
        startThumbnailWarm()
    }

    public func setSortDirection(_ direction: ImageSortDirection) {
        guard catalog.sortDirection != direction else { return }
        catalog.setSortDirection(direction)
        if let recentDefaults {
            direction.save(to: recentDefaults)
        }
        startThumbnailWarm()
    }

    private func resetCaptureDates() {
        captureDateTask?.cancel()
        captureDateTask = nil
        captureDateDelayTask?.cancel()
        captureDateDelayTask = nil
        captureDateGeneration += 1
        captureDateAttempted = []
        catalog.clearCaptureDates()
    }

    /// 打开文件夹后预读拍摄时间。按文件名等排序时延后 300ms 再开始，避免和首屏抢主线程；
    /// 按拍摄时间排序时立即开始。缓存查询和 EXIF 读取都在后台完成。
    private func scheduleCaptureDateLoad() {
        if catalog.sort == .captureTime {
            captureDateDelayTask?.cancel()
            captureDateDelayTask = nil
            startCaptureDateLoad()
            return
        }
        guard captureDateDelayTask == nil else { return }
        captureDateDelayTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard let self, !Task.isCancelled else { return }
            self.captureDateDelayTask = nil
            self.startCaptureDateLoad()
        }
    }

    private func startCaptureDateLoad() {
        let pending = catalog.files.filter { file in
            file.iCloudState != .notDownloaded && !captureDateAttempted.contains(captureAttemptKey(file))
        }
        guard !pending.isEmpty else { return }
        captureDateAttempted.formUnion(pending.map(captureAttemptKey))

        let token = captureDateGeneration
        let loader = captureDateLoader
        let store = captureDateStore
        let priority: TaskPriority = catalog.sort == .captureTime ? .userInitiated : .utility
        captureDateTask = Task.detached(priority: priority) {
            // 缓存查询放到后台，主线程不再为每个文件加一次锁。
            var knownDates: [URL: Date] = [:]
            var misses: [ImageFile] = []
            misses.reserveCapacity(pending.count)
            for file in pending {
                switch store.knowledge(path: file.path, modified: file.modificationDate) {
                case .unknown:
                    misses.append(file)
                case .known(let date):
                    if let date {
                        knownDates[file.url] = date
                    }
                }
            }
            if !knownDates.isEmpty {
                let known = knownDates
                await MainActor.run { [weak self] in
                    guard let self, token == self.captureDateGeneration else { return }
                    self.catalog.mergeCaptureDates(known, reorder: false)
                    self.catalog.reorderByCaptureTimeIfNeeded()
                }
            }
            guard !misses.isEmpty else { return }

            let batchSize = 16
            var index = 0
            var lastReorder = Date.distantPast
            while index < misses.count {
                if Task.isCancelled { return }
                let end = min(index + batchSize, misses.count)
                let batch = Array(misses[index..<end])
                index = end
                let reads = await Self.loadCaptureDates(batch, loader: loader, limit: 4)
                if Task.isCancelled { return }
                let facts = reads.compactMap { read -> CaptureDateFact? in
                    guard let file = batch.first(where: { $0.url == read.url }) else { return nil }
                    return CaptureDateFact(
                        path: file.path,
                        modified: file.modificationDate,
                        capturedAt: read.capturedAt
                    )
                }
                store.remember(facts)
                let dates = reads.reduce(into: [URL: Date]()) { partial, read in
                    if let date = read.capturedAt {
                        partial[read.url] = date
                    }
                }
                let now = Date()
                let shouldReorder = now.timeIntervalSince(lastReorder) >= 0.5
                if shouldReorder {
                    lastReorder = now
                }
                await MainActor.run { [weak self] in
                    guard let self, token == self.captureDateGeneration else { return }
                    self.catalog.mergeCaptureDates(dates, reorder: false)
                    if shouldReorder {
                        self.catalog.reorderByCaptureTimeIfNeeded()
                    }
                }
            }
            // 最后一批即使没到节流间隔也要补一次，保证最终顺序正确。
            await MainActor.run { [weak self] in
                guard let self, token == self.captureDateGeneration else { return }
                self.catalog.reorderByCaptureTimeIfNeeded()
            }
        }
    }

    private func captureAttemptKey(_ file: ImageFile) -> String {
        "\(file.path)|\(CaptureDateIndex.millis(file.modificationDate))"
    }

    private nonisolated static func loadCaptureDates(
        _ files: [ImageFile],
        loader: any CaptureDateLoading,
        limit: Int
    ) async -> [CaptureDateRead] {
        await withTaskGroup(of: CaptureDateRead?.self) { group in
            var next = 0
            var inFlight = 0
            var results: [CaptureDateRead] = []
            results.reserveCapacity(files.count)

            func enqueue() {
                while inFlight < limit, next < files.count {
                    let url = files[next].url
                    next += 1
                    inFlight += 1
                    group.addTask {
                        if Task.isCancelled { return nil }
                        return loader.captureDates(for: [url]).first
                    }
                }
            }

            enqueue()
            for await read in group {
                inFlight -= 1
                if let read {
                    results.append(read)
                }
                if Task.isCancelled { break }
                enqueue()
            }
            return results
        }
    }

    public func open(folder: URL, selecting file: URL? = nil, selectingMany: [URL] = [], screenLongEdge: Int? = nil) {
        let token = beginOpening(folder: folder, selecting: file, selectingMany: selectingMany, screenLongEdge: screenLongEdge)
        let scanner = self.scanner
        let ratingsSnapshot = ratings
        let ratingsRevision = ratingsRevision
        // 本次会话打开过这个目录：立即用上次的列表铺网格，扫描变化交给后台。
        let cached = cachedListing(for: folder)
        if let cached {
            acceptScan(
                generation: token,
                outcome: .success(cached.files),
                identityByName: cached.identityByName,
                ratingsMap: Self.ratingsMap(for: cached.files, ratings: ratingsSnapshot),
                ratingsRevision: ratingsRevision
            )
        }
        Task.detached(priority: .userInitiated) {
            // 扫描、identity 与分级映射全部在后台算好，主线程只接收结果。
            let outcome = Result {
                let scan = try scanner.scanWithIdentity(folder: folder)
                return (scan, Self.ratingsMap(for: scan.files, ratings: ratingsSnapshot))
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                if cached != nil {
                    // 网格已经出现；只把后台扫描的差异合并进来。
                    guard self.generation == token else { return }
                    switch outcome {
                    case .success(let listing):
                        self.applyFolderListing(
                            listing.0.files,
                            identityByName: listing.0.identityByName,
                            ratingsMap: listing.1,
                            ratingsRevision: ratingsRevision
                        )
                        self.rememberListing(listing.0, for: folder)
                    case .failure(let error):
                        self.statusMessage = error.localizedDescription
                    }
                    return
                }
                switch outcome {
                case .success(let listing):
                    self.acceptScan(
                        generation: token,
                        outcome: .success(listing.0.files),
                        identityByName: listing.0.identityByName,
                        ratingsMap: listing.1,
                        ratingsRevision: ratingsRevision
                    )
                case .failure(let error):
                    self.acceptScan(generation: token, outcome: .failure(error))
                }
            }
        }
    }

    public func openImageFile(_ url: URL, screenLongEdge: Int) {
        let file = url.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: file.path, isDirectory: &isDirectory) else {
            open(folder: file.deletingLastPathComponent(), selecting: file, screenLongEdge: screenLongEdge)
            return
        }
        if isDirectory.boolValue {
            open(folder: file, screenLongEdge: screenLongEdge)
        } else {
            openSingleImage(file, screenLongEdge: screenLongEdge)
        }
    }

    /// 从访达打开单张图时先直接进 viewer，父目录扫描在后台补全列表。
    private func openSingleImage(_ url: URL, screenLongEdge: Int) {
        guard let file = FolderScanner.file(url: url) else {
            open(folder: url.deletingLastPathComponent(), selecting: url, screenLongEdge: screenLongEdge)
            return
        }
        self.screenLongEdge = screenLongEdge
        let folder = url.deletingLastPathComponent()
        pendingFolderURL = folder
        pendingSelectionURL = url
        pendingSelectionURLs = []
        let token = beginOpen()
        previews.beginFolder(url: folder)
        undoStack.removeAll()
        catalog.replaceFiles([file], alreadySorted: true)
        folderURL = folder
        recentList.remember(folder)
        recentFolders = recentList.urls
        if let recentDefaults {
            recentList.save(to: recentDefaults)
        }
        zoom = .fit
        pan = .zero
        openError = nil
        select(url: file.url)
        mode = .viewer
        fileIdentity = [:]
        pendingSelectionURL = nil
        watchCurrentFolder()
        refreshViewer()

        let scanner = self.scanner
        let ratingsSnapshot = ratings
        let ratingsRevision = ratingsRevision
        Task.detached(priority: .userInitiated) {
            let outcome = Result {
                let scan = try scanner.scanWithIdentity(folder: folder)
                return (scan, Self.ratingsMap(for: scan.files, ratings: ratingsSnapshot))
            }
            await MainActor.run { [weak self] in
                switch outcome {
                case .success(let listing):
                    self?.acceptDirectScan(
                        generation: token,
                        outcome: .success(listing.0.files),
                        identityByName: listing.0.identityByName,
                        ratingsMap: listing.1,
                        ratingsRevision: ratingsRevision
                    )
                case .failure(let error):
                    self?.acceptDirectScan(generation: token, outcome: .failure(error))
                }
            }
        }
    }

    public func openDropped(_ urls: [URL], screenLongEdge: Int) {
        let decision = DropRouting.decide(urls: urls) { url in
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
        }
        switch decision {
        case .none:
            statusMessage = "没有可打开的图片或文件夹"
        case .folder(let folder):
            open(folder: folder, screenLongEdge: screenLongEdge)
        case .image(let file):
            openImageFile(file, screenLongEdge: screenLongEdge)
        case .images(let folder, let files):
            open(folder: folder, selectingMany: files, screenLongEdge: screenLongEdge)
        }
    }

    // MARK: 会话恢复

    /// 当前状态对应的可恢复会话；没有打开文件夹时为 `nil`。
    public var currentSession: BrowserSession? {
        guard let folder = folderURL ?? pendingFolderURL else { return nil }
        let viewer = mode == .viewer ? catalog.selectedFile?.url : nil
        return BrowserSession(folder: folder, viewer: viewer)
    }

    /// 把当前文件夹/大图状态写入存储，供下次启动恢复。
    public func saveSession() {
        if let currentSession {
            sessionStore.save(currentSession)
        } else {
            sessionStore.clear()
        }
    }

    /// 启动时恢复上次退出的文件夹；上次在大图则直接恢复到那张图。
    /// 文件夹已不存在时清掉记录，留在空状态。
    public func restoreLastSession(screenLongEdge: Int) {
        guard folderURL == nil, mode == .noFolder else { return }
        guard let session = sessionStore.load() else { return }
        let folder = URL(fileURLWithPath: session.folderPath, isDirectory: true)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            sessionStore.clear()
            return
        }
        open(
            folder: folder,
            selecting: session.viewerPath.map { URL(fileURLWithPath: $0) },
            screenLongEdge: screenLongEdge
        )
    }

    /// 关闭当前文件夹，回到最近打开的文件夹列表（首页）。
    public func returnHome() {
        guard mode != .noFolder || folderURL != nil || pendingFolderURL != nil else { return }
        generation += 1
        isScanning = false
        pendingFolderURL = nil
        pendingSelectionURL = nil
        pendingSelectionURLs = []
        folderRefreshTask?.cancel()
        folderRefreshTask = nil
        folderWatch.stop()
        previews.reset()
        resetCloudDownloads()
        resetCaptureDates()
        thumbnailWarmTask?.cancel()
        thumbnailWarmTask = nil
        undoStack.removeAll()
        catalog.replaceFiles([])
        fileIdentity = [:]
        folderURL = nil
        mode = .noFolder
        browsingDirection = 1
        zoom = .fit
        pan = .zero
        viewerLayout = nil
        resetViewerSource()
        compareReturn = nil
        compareFiles = []
        compareSourceSizes = [:]
        compareZoom = .fit
        comparePan = .zero
        compareLayouts = [:]
        openError = nil
        statusMessage = nil
        saveSession()
    }

    func beginOpening(folder: URL, selecting file: URL? = nil, selectingMany: [URL] = [], screenLongEdge: Int? = nil) -> Int {
        if let screenLongEdge { self.screenLongEdge = screenLongEdge }
        pendingFolderURL = folder
        pendingSelectionURL = file
        pendingSelectionURLs = selectingMany
        // 选好文件夹就记下来，扫描中退出也能回到这里。
        sessionStore.save(BrowserSession(folder: folder, viewer: file))
        return beginOpen()
    }

    public func acceptScan(
        generation: Int,
        outcome: Result<[ImageFile], Error>,
        identityByName: [String: String]? = nil,
        ratingsMap: [URL: Int]? = nil,
        ratingsRevision: Int? = nil
    ) {
        guard generation == self.generation else { return }
        isScanning = false
        switch outcome {
        case .failure(let error):
            pendingSelectionURL = nil
            pendingSelectionURLs = []
            if folderURL == nil {
                openError = error.localizedDescription
                mode = .noFolder
            } else {
                statusMessage = error.localizedDescription
            }
        case .success(let files):
            if let folder = pendingFolderURL ?? folderURL {
                previews.beginFolder(url: folder)
            } else {
                previews.reset()
            }
            closeCompare()
            undoStack.removeAll()
            let map = (ratingsMap != nil && (ratingsRevision == nil || ratingsRevision == self.ratingsRevision))
                ? ratingsMap!
                : catalogRatings(for: files)
            catalog.replaceFiles(files, ratings: map, alreadySorted: true)
            folderURL = pendingFolderURL
            if let folder = pendingFolderURL {
                recentList.remember(folder)
                recentFolders = recentList.urls
                if let recentDefaults {
                    recentList.save(to: recentDefaults)
                }
            }
            zoom = .fit
            pan = .zero
            openError = nil
            // 先把待选路径标准化一次，避免对目录里每个文件都调用 standardizedFileURL。
            let pendingPaths = Set(pendingSelectionURLs.map(\.standardizedFileURL.path))
            let many = files.filter { pendingPaths.contains($0.path) }
            if many.count > 1 {
                var next = catalog
                next.applySelection(url: many[0].url, gesture: .only)
                for match in many.dropFirst() {
                    next.applySelection(url: match.url, gesture: .toggle)
                }
                catalog = next
                mode = .grid
            } else if let wanted = (many.first?.url ?? pendingSelectionURL)?.standardizedFileURL.path,
               let match = files.first(where: { $0.path == wanted }) {
                select(url: match.url)
                mode = .viewer
                refreshViewer()
            } else {
                mode = .grid
            }
            pendingSelectionURL = nil
            pendingSelectionURLs = []
            fileIdentity = identityByName ?? FileIdentity.byName(files)
            watchCurrentFolder()
            scheduleCaptureDateLoad()
            startThumbnailWarm()
            rememberListing(FolderScan(files: files, identityByName: fileIdentity), for: folderURL)
            saveSession()
        }
    }

    /// 单图直接打开后的后台扫描结果：只补全列表，不重置已显示的图、缩放和选中项。
    private func acceptDirectScan(
        generation: Int,
        outcome: Result<[ImageFile], Error>,
        identityByName: [String: String]? = nil,
        ratingsMap: [URL: Int]? = nil,
        ratingsRevision: Int? = nil
    ) {
        guard generation == self.generation else { return }
        isScanning = false
        switch outcome {
        case .failure(let error):
            statusMessage = error.localizedDescription
        case .success(let files):
            catalog.refresh(with: files, alreadySorted: true)
            if let ratingsMap, ratingsRevision == nil || ratingsRevision == self.ratingsRevision {
                catalog.ratings = ratingsMap
            } else {
                syncCatalogRatings()
            }
            fileIdentity = identityByName ?? FileIdentity.byName(files)
            scheduleCaptureDateLoad()
            startThumbnailWarm()
            rememberListing(FolderScan(files: files, identityByName: fileIdentity), for: folderURL)
            if mode == .viewer {
                if catalog.selectedFile == nil {
                    mode = .grid
                    saveSession()
                } else {
                    refreshViewer()
                }
            }
        }
    }

    func applyFolderListing(
        _ files: [ImageFile],
        identityByName: [String: String],
        ratingsMap: [URL: Int]? = nil,
        ratingsRevision: Int? = nil
    ) {
        let selectedName = catalog.selectionID?.lastPathComponent
        if files == catalog.files {
            fileIdentity = identityByName
            rememberListing(FolderScan(files: files, identityByName: identityByName), for: folderURL)
            return
        }
        let oldURLs = Set(catalog.files.map(\.url))
        let oldToken = selectedName.flatMap { fileIdentity[$0] }
        let renamed = renamedSelection(selectedName: selectedName, oldToken: oldToken, files: files, identityByName: identityByName)
        catalog.refresh(with: files, renamedSelection: renamed, alreadySorted: true)
        // 后台扫描已算好映射时直接套用；扫描期间改过分级则回主线程重算。
        if let ratingsMap, ratingsRevision == nil || ratingsRevision == self.ratingsRevision {
            catalog.ratings = ratingsMap
        } else {
            syncCatalogRatings()
        }
        fileIdentity = identityByName
        scheduleCaptureDateLoad()
        listingRevision += 1
        for url in oldURLs.subtracting(files.map(\.url)) {
            previews.cancel(url: url)
        }
        if mode == .viewer {
            if catalog.selectedFile == nil {
                mode = .grid
                saveSession()
            } else {
                refreshViewer()
            }
        } else if mode == .compare {
            refreshCompare()
        }
        startThumbnailWarm()
        rememberListing(FolderScan(files: files, identityByName: fileIdentity), for: folderURL)
    }

    private func listingKey(for folder: URL) -> String {
        folder.standardizedFileURL.path
    }

    private func cachedListing(for folder: URL) -> FolderScan? {
        let key = listingKey(for: folder)
        guard let scan = listingCache[key] else { return nil }
        listingCacheOrder.removeAll { $0 == key }
        listingCacheOrder.append(key)
        return scan
    }

    private func rememberListing(_ scan: FolderScan, for folder: URL?) {
        guard let folder else { return }
        let key = listingKey(for: folder)
        listingCache[key] = scan
        listingCacheOrder.removeAll { $0 == key }
        listingCacheOrder.append(key)
        while listingCacheOrder.count > listingCacheLimit {
            let victim = listingCacheOrder.removeFirst()
            listingCache.removeValue(forKey: victim)
        }
    }

    private func invalidateListingCache(for folder: URL?) {
        guard let folder else { return }
        let key = listingKey(for: folder)
        listingCache.removeValue(forKey: key)
        listingCacheOrder.removeAll { $0 == key }
    }

    private func renamedSelection(selectedName: String?, oldToken: String?, files: [ImageFile], identityByName: [String: String]) -> URL? {
        guard let selectedName, let oldToken else { return nil }
        guard !files.contains(where: { $0.filename == selectedName }) else { return nil }
        return files.first { identityByName[$0.filename] == oldToken }?.url
    }

    private func watchCurrentFolder() {
        guard let folder = folderURL else {
            folderWatch.stop()
            return
        }
        folderWatch.start(folder: folder) { [weak self] in
            MainActor.assumeIsolated {
                self?.scheduleFolderRefresh()
            }
        }
    }

    private func scheduleFolderRefresh() {
        folderRefreshTask?.cancel()
        let folder = folderURL
        let token = generation
        folderRefreshTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled, let folder else { return }
            guard self.folderURL == folder, self.generation == token else { return }
            let scanner = self.scanner
            let ratingsSnapshot = self.ratings
            let ratingsRevision = self.ratingsRevision
            let outcome = await Task.detached(priority: .utility) {
                Result {
                    let scan = try scanner.scanWithIdentity(folder: folder)
                    return (scan, Self.ratingsMap(for: scan.files, ratings: ratingsSnapshot))
                }
            }.value
            guard !Task.isCancelled, self.folderURL == folder, self.generation == token else { return }
            switch outcome {
            case .failure(let error):
                self.statusMessage = error.localizedDescription
            case .success(let listing):
                self.applyFolderListing(
                    listing.0.files,
                    identityByName: listing.0.identityByName,
                    ratingsMap: listing.1,
                    ratingsRevision: ratingsRevision
                )
            }
        }
    }

    public func setKeyword(_ value: String) {
        var next = catalog
        next.keyword = value
        next.clampSelection()
        catalog = next
        leaveViewerIfNeeded()
        startThumbnailWarm()
    }

    public func toggleFormat(_ format: ImageFormat) {
        var next = catalog
        if next.selectedFormats.contains(format) { next.selectedFormats.remove(format) }
        else { next.selectedFormats.insert(format) }
        next.clampSelection()
        catalog = next
        leaveViewerIfNeeded()
        startThumbnailWarm()
    }

    // MARK: 分级

    /// 当前可设置分级的图片：网格为全部选中项，大图为当前图片。
    public var ratingTargets: [ImageFile] {
        if mode == .viewer {
            return catalog.selectedFile.map { [$0] } ?? []
        }
        if mode == .compare { return [] }
        return catalog.deletionTargets
    }

    public var canRate: Bool { !ratingTargets.isEmpty }

    public func rating(for file: ImageFile) -> Int? {
        ratings[file.path]
    }

    /// 作用于当前目标：若全部已是该等级则清除，否则统一设为该等级。
    public func setRating(_ level: Int) {
        guard (1...5).contains(level) else { return }
        let targets = ratingTargets
        guard !targets.isEmpty else { return }
        let allAtLevel = targets.allSatisfy { rating(for: $0) == level }
        var next = ratings
        for file in targets {
            let key = file.path
            if allAtLevel {
                next.removeValue(forKey: key)
            } else {
                next[key] = level
            }
        }
        applyRatings(next)
    }

    public func clearRating() {
        let targets = ratingTargets
        guard !targets.isEmpty else { return }
        var next = ratings
        var changed = false
        for file in targets {
            if next.removeValue(forKey: file.path) != nil {
                changed = true
            }
        }
        guard changed else { return }
        applyRatings(next)
    }

    public func toggleRatingFilter(_ level: Int) {
        guard (1...5).contains(level) else { return }
        var next = catalog
        if next.selectedRatings.contains(level) {
            next.selectedRatings.remove(level)
        } else {
            next.selectedRatings.insert(level)
        }
        next.clampSelection()
        catalog = next
        leaveViewerIfNeeded()
    }

    public func toggleUnratedFilter() {
        var next = catalog
        next.includesUnrated.toggle()
        next.clampSelection()
        catalog = next
        leaveViewerIfNeeded()
    }

    public func clearRatingFilter() {
        var next = catalog
        next.selectedRatings = []
        next.includesUnrated = false
        next.clampSelection()
        catalog = next
        leaveViewerIfNeeded()
    }

    private func applyRatings(_ next: [String: Int]) {
        ratings = next
        ratingsRevision += 1
        ratingStore.save(next)
        var updated = catalog
        updated.ratings = catalogRatings(for: updated.files)
        updated.clampSelection()
        catalog = updated
        leaveViewerIfNeeded()
    }

    private func syncCatalogRatings() {
        catalog.ratings = catalogRatings(for: catalog.files)
    }

    private func catalogRatings(for files: [ImageFile]) -> [URL: Int] {
        Self.ratingsMap(for: files, ratings: ratings)
    }

    /// 后台扫描线程使用：只读快照，不触碰主线程状态。
    private nonisolated static func ratingsMap(for files: [ImageFile], ratings: [String: Int]) -> [URL: Int] {
        var map: [URL: Int] = [:]
        map.reserveCapacity(files.count)
        for file in files {
            if let level = ratings[file.path] {
                map[file.url] = level
            }
        }
        return map
    }

    public func select(url: URL, gesture: SelectionGesture = .only) {
        var next = catalog
        next.applySelection(url: url, gesture: gesture)
        catalog = next
    }

    public func moveSelection(by delta: Int, screenLongEdge: Int) {
        self.screenLongEdge = screenLongEdge
        browsingDirection = delta >= 0 ? 1 : -1
        var next = catalog
        next.moveSelection(by: delta)
        catalog = next
        pan = .zero
        if mode == .viewer { refreshViewer() }
    }

    public func moveSelection(byRows rows: Int, columns: Int, screenLongEdge: Int) {
        self.screenLongEdge = screenLongEdge
        browsingDirection = rows >= 0 ? 1 : -1
        var next = catalog
        next.moveSelection(byRows: rows, columns: max(columns, 1))
        catalog = next
        pan = .zero
        if mode == .viewer { refreshViewer() }
    }

    public func openViewer(screenLongEdge: Int) {
        guard catalog.selectedFile != nil else { return }
        browsingDirection = 1
        compareReturn = nil
        if mode == .compare { closeCompare() }
        self.screenLongEdge = screenLongEdge
        zoom = .fit
        pan = .zero
        mode = .viewer
        refreshViewer()
    }

    public func closeViewer() {
        let wasViewing = mode == .viewer
        if wasViewing { mode = .grid }
        compareReturn = nil
        resetViewerSource()
        // 进入大图时丢弃了排队的缩略图，回到网格后重新补上（已缓存的会直接跳过）。
        startThumbnailWarm()
        if wasViewing { saveSession() }
    }

    public func setFit(_ fit: ViewerFit, screenLongEdge: Int) {
        guard mode == .viewer else { return }
        self.screenLongEdge = screenLongEdge
        switch fit {
        case .fit:
            zoom = .fit
        case .actual:
            zoom = .actual
        }
        pan = .zero
        refreshViewer()
    }

    public func setZoomMultiple(_ raw: Double, screenLongEdge: Int) {
        self.screenLongEdge = screenLongEdge
        let previous = PreviewMaxPixel.viewer(zoom: zoom, screenLongEdge: screenLongEdge)
        let clamped = ZoomMath.clamp(raw)
        if ZoomMath.isFit(clamped) {
            zoom = .fit
            pan = .zero
        } else {
            zoom = .multiple(clamped)
            reclampPan()
        }
        let next = PreviewMaxPixel.viewer(zoom: zoom, screenLongEdge: screenLongEdge)
        if previous != next, mode == .viewer {
            refreshViewer()
        }
    }

    public func zoom(by factor: Double, screenLongEdge: Int) {
        let current = zoomMultiple(fitScale: viewerLayout?.fitScale ?? 1)
        setZoomMultiple(current * factor, screenLongEdge: screenLongEdge)
    }

    public func applyMagnification(_ magnification: Double, screenLongEdge: Int) {
        let current = zoomMultiple(fitScale: viewerLayout?.fitScale ?? 1)
        setZoomMultiple(
            ZoomMath.applyingMagnify(multiple: current, magnification: magnification),
            screenLongEdge: screenLongEdge
        )
    }

    public func applyScrollZoom(_ deltaY: Double, screenLongEdge: Int) {
        let current = zoomMultiple(fitScale: viewerLayout?.fitScale ?? 1)
        setZoomMultiple(ZoomMath.applyingScroll(multiple: current, deltaY: deltaY), screenLongEdge: screenLongEdge)
    }

    public func noteViewerLayout(_ layout: ViewerLayout) {
        guard layout != viewerLayout else { return }
        viewerLayout = layout
        reclampPan()
    }

    public func setPan(x: Double, y: Double) {
        guard let layout = viewerLayout else {
            pan = ImagePan(x: x, y: y)
            return
        }
        pan = ImagePan.clamped(
            x: x,
            y: y,
            contentWidth: layout.contentWidth,
            contentHeight: layout.contentHeight,
            viewportWidth: layout.viewportWidth,
            viewportHeight: layout.viewportHeight
        )
    }

    public func panBy(dx: Double, dy: Double) {
        setPan(x: pan.x + dx, y: pan.y + dy)
    }

    public func deleteSelected() {
        guard mode != .compare else { return }
        let targets = mode == .viewer
            ? (catalog.selectedFile.map { [$0] } ?? [])
            : catalog.deletionTargets
        guard !targets.isEmpty else { return }
        var trashedFiles: [ImageFile] = []
        var trashURLs: [URL] = []
        var removed: Set<URL> = []
        for file in targets {
            do {
                let trashed = try deletion.trash(url: file.url)
                trashedFiles.append(file)
                trashURLs.append(trashed.trashURL)
                removed.insert(file.url)
            } catch DeletionError.missing {
                removed.insert(file.url)
            } catch {
                statusMessage = error.localizedDescription
                break
            }
        }
        if !trashedFiles.isEmpty {
            undoStack.append(UndoEntry(files: trashedFiles, trashURLs: trashURLs))
        }
        guard !removed.isEmpty else { return }
        compareReturn = nil
        var next = catalog
        _ = next.remove(urls: removed)
        catalog = next
        invalidateListingCache(for: folderURL)
        for url in removed {
            previews.cancel(url: url)
            cancelCloudDownload(url)
        }
        if mode == .viewer && catalog.selectedFile == nil { mode = .grid }
        else if mode == .viewer { refreshViewer() }
    }

    public func undo() {
        guard var entry = undoStack.popLast() else { return }
        var restored: [ImageFile] = []
        while !entry.files.isEmpty {
            let file = entry.files.removeFirst()
            let trashURL = entry.trashURLs.removeFirst()
            do {
                try deletion.restore(TrashedFile(originalURL: file.url, trashURL: trashURL))
                restored.append(file)
            } catch {
                entry.files.insert(file, at: 0)
                entry.trashURLs.insert(trashURL, at: 0)
                undoStack.append(entry)
                if !restored.isEmpty {
                    var next = catalog
                    next.restore(restored)
                    catalog = next
                    scheduleCaptureDateLoad()
                }
                statusMessage = error.localizedDescription
                return
            }
        }
        let previousSelection = catalog.selectionID
        var next = catalog
        next.restore(restored)
        catalog = next
        invalidateListingCache(for: folderURL)
        scheduleCaptureDateLoad()
        if mode == .compare {
            refreshCompare()
        } else if mode == .viewer {
            if catalog.selectedFile != nil {
                refreshViewer()
            } else if let previousSelection, catalog.filtered.contains(where: { $0.url == previousSelection }) {
                refreshViewer()
            } else {
                mode = .grid
            }
        }
    }

    public func removeRecent(_ url: URL) {
        recentList.remove(url)
        recentFolders = recentList.urls
        if let recentDefaults {
            recentList.save(to: recentDefaults)
        }
    }

    public func thumbnailRequest(_ file: ImageFile) {
        guard file.iCloudState != .notDownloaded else {
            requestCloudDownload(file)
            return
        }
        previews.requestThumbnail(file: file)
    }

    /// 当前格子上下各若干行。未下载的云端文件不预取，也不因此开始下载。
    public func prefetchThumbnails(around file: ImageFile, columns: Int, rows: Int = ThumbnailPrefetch.rows) {
        guard let index = catalog.index(of: file.url) else { return }
        let nearby = ThumbnailPrefetch.files(aroundIndex: index, in: catalog.filtered, columns: columns, rows: rows)
        for item in nearby where item.iCloudState != .notDownloaded {
            previews.prefetchThumbnail(file: item)
        }
    }

    public func thumbnailRelease(_ file: ImageFile) {
        previews.cancelQueuedThumbnail(url: file.url)
        guard !activeCloudURLs.contains(file.url) else { return }
        guard !isCloudNeededByViewer(file.url) else { return }
        queuedCloudURLs.removeAll { $0 == file.url }
        cloudDownloadingURLs.remove(file.url)
    }

    /// 大图与对比模式下仍在使用的文件不应因网格 cell 消失而取消排队。
    private func isCloudNeededByViewer(_ url: URL) -> Bool {
        if mode == .viewer, catalog.selectedFile?.url == url { return true }
        if mode == .compare, compareFiles.contains(where: { $0.url == url }) { return true }
        return false
    }

    public func isCloudDownloading(_ url: URL) -> Bool {
        cloudDownloadingURLs.contains(url)
    }

    /// 可见的未下载文件自动请求下载，完成后轮询状态并补做解码。
    private func requestCloudDownload(_ file: ImageFile) {
        let url = file.url
        guard file.iCloudState == .notDownloaded else { return }
        guard !cloudDownloadingURLs.contains(url) else { return }
        // 状态可能已被访达或网盘客户端刷新，先复查再决定是否需要下载。
        if let state = cloudDownloader.state(of: url), state != .notDownloaded {
            applyDownloadedState(url)
            return
        }
        cloudDownloadingURLs.insert(url)
        if activeCloudURLs.count < cloudDownloadLimit {
            startCloudDownload(url)
        } else {
            queuedCloudURLs.append(url)
        }
        ensureCloudPolling()
    }

    private func startCloudDownload(_ url: URL) {
        cloudStartedAt[url] = Date()
        guard cloudDownloader.requestDownload(url: url) else {
            abandonCloudDownload(url)
            return
        }
        activeCloudURLs.insert(url)
    }

    private func abandonCloudDownload(_ url: URL) {
        activeCloudURLs.remove(url)
        queuedCloudURLs.removeAll { $0 == url }
        cloudDownloadingURLs.remove(url)
        cloudStartedAt.removeValue(forKey: url)
        fillCloudSlots()
    }

    /// 空出并发槽位后启动排队中的下载。
    private func fillCloudSlots() {
        while activeCloudURLs.count < cloudDownloadLimit, !queuedCloudURLs.isEmpty {
            let url = queuedCloudURLs.removeFirst()
            guard cloudDownloadingURLs.contains(url) else { continue }
            startCloudDownload(url)
        }
    }

    /// 轮询一次下载状态；测试可直接调用，无需等待定时器。
    func pollCloudDownloads() {
        let now = Date()
        for url in activeCloudURLs {
            guard let state = cloudDownloader.state(of: url) else { continue }
            if state != .notDownloaded {
                finishCloudDownload(url)
            } else if let started = cloudStartedAt[url], now.timeIntervalSince(started) > cloudDownloadTimeout {
                abandonCloudDownload(url)
            }
        }
        fillCloudSlots()
        if cloudDownloadingURLs.isEmpty {
            cloudPollTask?.cancel()
            cloudPollTask = nil
        }
    }

    private func finishCloudDownload(_ url: URL) {
        activeCloudURLs.remove(url)
        cloudStartedAt.removeValue(forKey: url)
        cloudDownloadingURLs.remove(url)
        applyDownloadedState(url)
        fillCloudSlots()
    }

    /// 下载完成后把新状态写回目录，重新请求缩略图，并刷新大图/对比。
    private func applyDownloadedState(_ url: URL) {
        var updatedFile: ImageFile?
        var next = catalog
        if let index = next.files.firstIndex(where: { $0.url == url }) {
            next.files[index].iCloudState = .downloaded
            updatedFile = next.files[index]
            catalog = next
        }
        if let index = compareFiles.firstIndex(where: { $0.url == url }) {
            var nextCompare = compareFiles
            nextCompare[index].iCloudState = .downloaded
            compareFiles = nextCompare
            let file = nextCompare[index]
            let key = ImageMetadataKey(url: url, modified: file.modificationDate)
            switch metadataCache.lookup(key: key) {
            case .hit(let size):
                if let size { compareSourceSizes[url] = size }
            case .miss:
                // 首次下载完成不阻塞主线程；布局先用已解码尺寸兜底。
                loadCompareSourceSizes([(url, file.modificationDate)])
            }
        }
        guard let updatedFile else { return }
        scheduleCaptureDateLoad()
        previews.requestThumbnail(file: updatedFile)
        if mode == .viewer, catalog.selectedFile?.url == url {
            refreshViewer()
        } else if mode == .compare, compareFiles.contains(where: { $0.url == url }) {
            refreshCompareImages()
        }
    }

    private func ensureCloudPolling() {
        guard cloudPollTask == nil, !cloudDownloadingURLs.isEmpty else { return }
        cloudPollTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled, !self.cloudDownloadingURLs.isEmpty {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { return }
                self.pollCloudDownloads()
            }
            self?.cloudPollTask = nil
        }
    }

    private func resetCloudDownloads() {
        cloudPollTask?.cancel()
        cloudPollTask = nil
        cloudDownloadingURLs.removeAll()
        activeCloudURLs.removeAll()
        queuedCloudURLs.removeAll()
        cloudStartedAt.removeAll()
    }

    private func cancelCloudDownload(_ url: URL) {
        if activeCloudURLs.contains(url) {
            abandonCloudDownload(url)
        } else {
            queuedCloudURLs.removeAll { $0 == url }
            cloudDownloadingURLs.remove(url)
        }
    }

    public func noteUnavailable(_ url: URL) {
        guard previews.didFail(url: url) else { return }
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        guard catalog.files.contains(where: { $0.url == url }) else { return }
        var next = catalog
        _ = next.remove(urls: [url])
        catalog = next
        invalidateListingCache(for: folderURL)
        if mode == .compare {
            refreshCompare()
        } else if mode == .viewer && catalog.selectedFile == nil {
            mode = .grid
        } else if mode == .viewer {
            refreshViewer()
        }
        previews.cancel(url: url)
    }

    public func cachedThumbnail(_ file: ImageFile) -> CGImage? {
        previews.cachedThumbnail(file: file)
    }

    public func cachedViewerImage(_ file: ImageFile) -> CGImage? {
        previews.cachedViewerImage(file: file)
    }

    public func failed(_ url: URL) -> Bool { previews.didFail(url: url) }

    private func reclampPan() {
        guard let layout = viewerLayout else { return }
        pan = ImagePan.clamped(
            x: pan.x,
            y: pan.y,
            contentWidth: layout.contentWidth,
            contentHeight: layout.contentHeight,
            viewportWidth: layout.viewportWidth,
            viewportHeight: layout.viewportHeight
        )
    }

    private func leaveViewerIfNeeded() {
        if mode == .viewer && catalog.selectedFile == nil {
            compareReturn = nil
            mode = .grid
            saveSession()
        } else if mode == .compare {
            refreshCompare()
        }
    }

    private func refreshViewer() {
        guard let current = catalog.selectedFile else { return }
        rememberViewerSourceSize(for: current.url)
        let previous = catalog.neighbor(of: current.url, offset: -1)
        let next = catalog.neighbor(of: current.url, offset: 1)
        for file in [current] + [previous, next].compactMap({ $0 }) where file.iCloudState == .notDownloaded {
            requestCloudDownload(file)
        }
        let pixels = PreviewMaxPixel.viewer(zoom: zoom, screenLongEdge: screenLongEdge)
        let prefetchPixels = PreviewMaxPixel.viewer(zoom: .fit, screenLongEdge: screenLongEdge)
        previews.showViewer(
            current: current,
            previous: previous,
            next: next,
            ahead: viewerAheadFiles(for: current.url),
            prefetchPixelSize: prefetchPixels,
            maxPixelSize: pixels
        )
        saveSession()
    }

    /// 浏览方向上紧接着的几张，按由近到远。
    private func viewerAheadFiles(for url: URL, count: Int = 3) -> [ImageFile] {
        (1...count).compactMap { catalog.neighbor(of: url, offset: $0 * browsingDirection) }
    }

    /// 打开或筛选变化后按显示顺序预热缩略图。带背压：前台滚动请求优先，
    /// 队列浅了才继续喂，避免一次塞满上千个任务。
    private func startThumbnailWarm() {
        thumbnailWarmTask?.cancel()
        let files = catalog.filtered
        guard !files.isEmpty else {
            thumbnailWarmTask = nil
            return
        }
        let token = generation
        thumbnailWarmTask = Task { @MainActor [weak self] in
            for file in files {
                guard let self, !Task.isCancelled, token == self.generation else { return }
                // 大图/对比模式下把解码槽位让给查看器，回到网格再继续预热。
                while self.mode == .viewer || self.mode == .compare {
                    try? await Task.sleep(nanoseconds: 50_000_000)
                    if Task.isCancelled || token != self.generation { return }
                }
                while self.previews.thumbnailBacklog >= self.thumbnailWarmBacklog {
                    try? await Task.sleep(nanoseconds: 20_000_000)
                    if Task.isCancelled || token != self.generation { return }
                }
                guard file.iCloudState != .notDownloaded else { continue }
                self.previews.prefetchThumbnail(file: file)
            }
        }
    }

    /// 切图时不再同步读图片头：命中缓存立即用，未命中先留空、后台补读。
    private func rememberViewerSourceSize(for url: URL) {
        guard let index = catalog.index(of: url) else { return }
        let file = catalog.filtered[index]
        guard file.iCloudState != .notDownloaded else { return }
        let key = ImageMetadataKey(url: file.url, modified: file.modificationDate)
        if viewerSourceKey != key {
            viewerSourceKey = key
            viewerSourceSize = nil
            viewerSourceToken += 1
        }
        switch metadataCache.lookup(key: key) {
        case .hit(let size):
            viewerSourceSize = size
        case .miss:
            guard metadataCache.claimLoad(key: key) else { return }
            viewerSourceToken += 1
            let token = viewerSourceToken
            let cache = metadataCache
            Task.detached(priority: .utility) {
                let size = cache.load(key: key)
                await MainActor.run { [weak self] in
                    guard let self, token == self.viewerSourceToken, self.viewerSourceKey == key else { return }
                    self.viewerSourceSize = size
                }
            }
        }
    }

    private func resetViewerSource() {
        viewerSourceKey = nil
        viewerSourceSize = nil
        viewerSourceToken += 1
    }

    /// 退出前把待写的磁盘索引刷出去。
    public func flushCaches() {
        previews.flush()
        captureDateStore.flush()
    }
}
