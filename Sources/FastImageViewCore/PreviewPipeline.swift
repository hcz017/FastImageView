import CoreGraphics
import Foundation
import ImageIO

public struct ImageIOThumbnailDecoder: Sendable {
    public init() {}

    public func thumbnail(url: URL, maxPixelSize: Int, isRaw: Bool = false) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(
            source,
            ImageIOThumbnailOptions.imageIndex,
            ImageIOThumbnailOptions.dictionary(maxPixelSize: maxPixelSize, isRaw: isRaw) as CFDictionary
        )
    }

    public func longEdge(url: URL) -> Int? {
        pixelSize(url: url).map { max($0.width, $0.height) }
    }

    public func pixelSize(url: URL) -> ImagePixelSize? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return nil
        }
        let width = (props[kCGImagePropertyPixelWidth] as? Int)
            ?? (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue
        let height = (props[kCGImagePropertyPixelHeight] as? Int)
            ?? (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue
        guard let width, let height, width > 0, height > 0 else { return nil }
        let orientation = (props[kCGImagePropertyOrientation] as? Int)
            ?? (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue
            ?? 1
        return ImagePixelSize.oriented(width: width, height: height, orientation: orientation)
    }
}

/// Pure write/drop decision for completed decode jobs (epoch + wanted viewer pixels).
public struct PreviewDecodeWriteDecision: Equatable, Sendable {
    public var shouldWrite: Bool

    public init(shouldWrite: Bool) {
        self.shouldWrite = shouldWrite
    }

    public static func decide(
        jobEpoch: Int,
        currentEpoch: Int,
        priority: PreviewPriority,
        url: URL,
        maxPixelSize: Int,
        wantedViewerPixels: [URL: Int]
    ) -> PreviewDecodeWriteDecision {
        guard jobEpoch == currentEpoch else {
            return PreviewDecodeWriteDecision(shouldWrite: false)
        }
        if priority == .thumbnail {
            return PreviewDecodeWriteDecision(shouldWrite: true)
        }
        return PreviewDecodeWriteDecision(shouldWrite: wantedViewerPixels[url] == maxPixelSize)
    }
}

@MainActor
public final class LivePreviewPipeline: PreviewPipeline {
    public var onGenerationChange: (() -> Void)?
    public private(set) var generation = 0 {
        didSet { onGenerationChange?() }
    }
    private var scheduler = PreviewScheduler()
    private let thumbnails = ImageByteCache(byteLimit: CacheBudget.thumbnailBytes)
    private let viewers = ImageByteCache(byteLimit: CacheBudget.viewerBytes)
    private let diskThumbnails: ThumbnailDiskStore?
    private let decoder = ImageIOThumbnailDecoder()
    private let metadataCache: ImageMetadataCache
    private var running = PreviewRunning()
    private var decodeEpoch = 0
    private var failures = Set<URL>()
    private var viewerPixels: [URL: Int] = [:]
    private var fileDates: [UUID: Date] = [:]
    private var queuedIDsByURL: [URL: Set<UUID>] = [:]
    private var wantedViewerPixels: [URL: Int] = [:]
    /// 这些 URL 的解码完成才需要刷新界面；浏览方向的预取完成不重绘整屏。
    private var viewerGenerationURLs: Set<URL> = []
    private var decodingThumbnails: [URL: UUID] = [:]
    private var generationUpdateScheduled = false

    private struct RunningViewer {
        var id: UUID
        var maxPixelSize: Int
        var promotedToCurrent: Bool
    }
    private var runningViewersByURL: [URL: RunningViewer] = [:]

    /// 仅供测试断言各车道在跑任务数。
    var runningJobCounts: PreviewRunning { running }

    /// 排队或在解码的缩略图数量，供后台预热做背压。
    public var thumbnailBacklog: Int {
        scheduler.pendingThumbnailCount + decodingThumbnails.count
    }

    public init(
        diskThumbnails: ThumbnailDiskStore? = nil,
        metadataCache: ImageMetadataCache = ImageMetadataCache()
    ) {
        self.diskThumbnails = diskThumbnails
        self.metadataCache = metadataCache
    }

    public func reset() {
        scheduler = PreviewScheduler()
        thumbnails.removeAll()
        viewers.removeAll()
        failures.removeAll()
        viewerPixels.removeAll()
        fileDates.removeAll()
        queuedIDsByURL.removeAll()
        wantedViewerPixels.removeAll()
        viewerGenerationURLs.removeAll()
        decodingThumbnails.removeAll()
        runningViewersByURL.removeAll()
        decodeEpoch += 1
        generation += 1
    }

    /// 切换目录：保留缩略图内存缓存，清掉大图与所有排队状态。
    /// 在跑任务的计数不能清零，否则完成时会减成负数并破坏并发限制。
    public func beginFolder(url: URL) {
        scheduler = PreviewScheduler()
        viewers.removeAll()
        failures.removeAll()
        viewerPixels.removeAll()
        fileDates.removeAll()
        queuedIDsByURL.removeAll()
        wantedViewerPixels.removeAll()
        viewerGenerationURLs.removeAll()
        decodingThumbnails.removeAll()
        runningViewersByURL.removeAll()
        decodeEpoch += 1
        generation += 1
    }

    public func flush() {
        diskThumbnails?.flush()
    }

    public func cancel(url: URL) {
        scheduler.cancel(url: url)
        thumbnails.remove(url: url)
        viewers.remove(url: url)
        diskThumbnails?.remove(path: url.path)
        viewerPixels.removeValue(forKey: url)
        failures.remove(url)
        if let ids = queuedIDsByURL.removeValue(forKey: url) {
            for id in ids {
                fileDates.removeValue(forKey: id)
            }
        }
    }

    public func requestThumbnail(file: ImageFile) {
        guard file.iCloudState != .notDownloaded else { return }
        guard !failures.contains(file.url) else { return }
        if thumbnails.image(url: file.url, maxPixelSize: PreviewMaxPixel.thumbnail, modified: file.modificationDate) != nil { return }
        if decodingThumbnails[file.url] != nil { return }
        if queuedIDsByURL[file.url] != nil {
            _ = scheduler.enqueueThumbnailFirst(url: file.url, maxPixelSize: PreviewMaxPixel.thumbnail)
            return
        }
        let id = scheduler.enqueueThumbnailFirst(url: file.url, maxPixelSize: PreviewMaxPixel.thumbnail)
        remember(file, id: id)
        pump()
    }

    public func prefetchThumbnail(file: ImageFile) {
        guard file.iCloudState != .notDownloaded else { return }
        guard !failures.contains(file.url) else { return }
        if thumbnails.image(url: file.url, maxPixelSize: PreviewMaxPixel.thumbnail, modified: file.modificationDate) != nil { return }
        if decodingThumbnails[file.url] != nil { return }
        if queuedIDsByURL[file.url] != nil { return }
        let id = scheduler.enqueueThumbnailLast(url: file.url, maxPixelSize: PreviewMaxPixel.thumbnail)
        remember(file, id: id)
        pump()
    }

    public func cancelQueuedThumbnail(url: URL) {
        for job in scheduler.cancelQueuedThumbnails(url: url) {
            untrackQueued(id: job.id, url: job.url)
        }
    }

    public func showViewer(current: ImageFile, previous: ImageFile?, next: ImageFile?, maxPixelSize: Int) {
        showViewer(
            current: current,
            previous: previous,
            next: next,
            ahead: [],
            prefetchPixelSize: maxPixelSize,
            maxPixelSize: maxPixelSize
        )
    }

    /// `ahead` 是浏览方向上的后续图片，按由近到远排列；它们和前后邻居一样用
    /// `prefetchPixelSize`（屏幕级）解码，等真正切过去时直接命中缓存，
    /// 需要全尺寸时再补一张更大尺寸（旧尺寸继续显示，不会灰屏）。
    public func showViewer(
        current: ImageFile,
        previous: ImageFile?,
        next: ImageFile?,
        ahead: [ImageFile],
        prefetchPixelSize: Int,
        maxPixelSize: Int
    ) {
        viewerGenerationURLs = [current.url]
        for job in scheduler.yieldQueuedThumbnails() {
            untrackQueued(id: job.id, url: job.url)
        }

        var candidates: [(file: ImageFile, requested: Int, priority: PreviewPriority)] = [
            (current, maxPixelSize, .current)
        ]
        // 先按浏览方向排（由近到远），再补反方向的一张，预取槽位不会被反方向占满。
        let neighbours: [ImageFile] = [previous, next].compactMap { $0 }
        for file in ahead + neighbours {
            candidates.append((file, prefetchPixelSize, .prefetch))
        }

        var wantedPixels: [URL: Int] = [:]
        var jobs: [(file: ImageFile, pixels: Int, priority: PreviewPriority)] = []
        var seen = Set<URL>()
        for candidate in candidates {
            let file = candidate.file
            guard file.iCloudState != .notDownloaded, seen.insert(file.url).inserted else { continue }
            let pixels = resolvedPixelSize(file: file, requested: candidate.requested)
            if viewers.image(url: file.url, maxPixelSize: pixels, modified: file.modificationDate) != nil {
                viewerPixels[file.url] = pixels
                continue
            }
            // 已有其它尺寸的缓存时先继续显示它（viewerPixels 保留旧尺寸），
            // 同时把目标尺寸排进队列；解码完成后 view generation 会替换成清晰版。
            wantedPixels[file.url] = pixels
            if let runningViewer = runningViewersByURL[file.url],
               runningViewer.maxPixelSize == pixels {
                // 同 URL 同尺寸已经在解码，不重复入队；切成当前图时标记提升。
                if candidate.priority == .current, !runningViewer.promotedToCurrent {
                    runningViewersByURL[file.url]?.promotedToCurrent = true
                }
            } else {
                jobs.append((file, pixels, candidate.priority))
            }
        }

        for job in scheduler.dropQueuedViewerJobs(keeping: wantedPixels) {
            untrackQueued(id: job.id, url: job.url)
        }
        wantedViewerPixels = wantedPixels

        for job in jobs {
            enqueueViewer(job.file, maxPixelSize: job.pixels, priority: job.priority)
        }
        pump()
    }

    public func showCompare(files: [ImageFile], maxPixelSize: Int) {
        viewerGenerationURLs = Set(files.map(\.url))
        for job in scheduler.yieldQueuedThumbnails() {
            untrackQueued(id: job.id, url: job.url)
        }

        var wantedPixels: [URL: Int] = [:]
        var jobs: [(file: ImageFile, pixels: Int)] = []
        for file in files {
            guard file.iCloudState != .notDownloaded else { continue }
            let pixels = resolvedPixelSize(file: file, requested: maxPixelSize)
            if viewers.image(url: file.url, maxPixelSize: pixels, modified: file.modificationDate) != nil {
                viewerPixels[file.url] = pixels
            } else {
                wantedPixels[file.url] = pixels
                if let runningViewer = runningViewersByURL[file.url],
                   runningViewer.maxPixelSize == pixels {
                    if !runningViewer.promotedToCurrent {
                        runningViewersByURL[file.url]?.promotedToCurrent = true
                    }
                } else {
                    jobs.append((file, pixels))
                }
            }
        }

        for job in scheduler.dropQueuedViewerJobs(keeping: wantedPixels) {
            untrackQueued(id: job.id, url: job.url)
        }
        wantedViewerPixels = wantedPixels

        for job in jobs {
            enqueueViewer(job.file, maxPixelSize: job.pixels, priority: .current)
        }
        pump()
    }

    public func cachedThumbnail(file: ImageFile) -> CGImage? {
        thumbnails.image(url: file.url, maxPixelSize: PreviewMaxPixel.thumbnail, modified: file.modificationDate)
    }

    public func cachedViewerImage(file: ImageFile) -> CGImage? {
        guard let pixels = viewerPixels[file.url] else { return nil }
        return viewers.image(url: file.url, maxPixelSize: pixels, modified: file.modificationDate)
    }

    /// 仅供测试：当前为这张图保留的缓存尺寸。
    func viewerPixelSize(for url: URL) -> Int? {
        viewerPixels[url]
    }

    public func didFail(url: URL) -> Bool { failures.contains(url) }

    private func remember(_ file: ImageFile, id: UUID) {
        trackQueued(id: id, url: file.url, modified: file.modificationDate)
    }

    private func enqueueViewer(_ file: ImageFile, maxPixelSize: Int, priority: PreviewPriority) {
        guard file.iCloudState != .notDownloaded else { return }
        guard viewers.image(url: file.url, maxPixelSize: maxPixelSize, modified: file.modificationDate) == nil else {
            viewerPixels[file.url] = maxPixelSize
            return
        }
        let id = scheduler.enqueue(url: file.url, maxPixelSize: maxPixelSize, priority: priority)
        trackQueued(id: id, url: file.url, modified: file.modificationDate)
    }

    private func trackQueued(id: UUID, url: URL, modified: Date) {
        fileDates[id] = modified
        queuedIDsByURL[url, default: []].insert(id)
    }

    private func untrackQueued(id: UUID, url: URL) {
        fileDates.removeValue(forKey: id)
        queuedIDsByURL[url]?.remove(id)
        if queuedIDsByURL[url]?.isEmpty == true {
            queuedIDsByURL.removeValue(forKey: url)
        }
    }

    private func resolvedPixelSize(file: ImageFile, requested: Int) -> Int {
        guard !file.format.isRaw, requested == PreviewMaxPixel.rawActualCap else { return requested }
        let key = ImageMetadataKey(url: file.url, modified: file.modificationDate)
        switch metadataCache.lookup(key: key) {
        case .hit(let size):
            guard let size else { return requested }
            return min(max(size.width, size.height), PreviewMaxPixel.rawActualCap)
        case .miss:
            // 首次未命中先用保守上限，后台补读；第二次起按实际长边。
            if metadataCache.claimLoad(key: key) {
                let cache = metadataCache
                Task.detached(priority: .utility) {
                    cache.load(key: key)
                }
            }
            return requested
        }
    }

    private func pump() {
        while let job = scheduler.startNext(running: running) {
            switch job.priority {
            case .thumbnail:
                running.thumbnails += 1
            case .current:
                running.currentViewers += 1
            case .prefetch:
                running.prefetchViewers += 1
            }
            let modified = fileDates[job.id] ?? .distantPast
            untrackQueued(id: job.id, url: job.url)
            let priority = job.priority
            let epoch = decodeEpoch
            let disk = diskThumbnails
            let path = job.url.path
            if priority == .thumbnail {
                decodingThumbnails[job.url] = job.id
            } else {
                runningViewersByURL[job.url] = RunningViewer(
                    id: job.id,
                    maxPixelSize: job.maxPixelSize,
                    promotedToCurrent: priority == .current
                )
            }
            Task.detached(priority: priority.taskPriority) { [decoder] in
                let image: CGImage?
                var loadedFromDisk = false
                let isRaw = ImageFormat.from(filename: job.url.lastPathComponent)?.isRaw ?? false
                if priority == .thumbnail,
                   let disk,
                   let cached = disk.image(path: path, maxPixelSize: job.maxPixelSize, modified: modified) {
                    image = cached
                    loadedFromDisk = true
                } else {
                    image = decoder.thumbnail(url: job.url, maxPixelSize: job.maxPixelSize, isRaw: isRaw)
                }
                if priority == .thumbnail, let image, !loadedFromDisk, FileManager.default.fileExists(atPath: path) {
                    disk?.store(path: path, maxPixelSize: job.maxPixelSize, modified: modified, image: image)
                }
                await MainActor.run {
                    switch priority {
                    case .thumbnail:
                        self.running.thumbnails = max(0, self.running.thumbnails - 1)
                        if self.decodingThumbnails[job.url] == job.id {
                            self.decodingThumbnails.removeValue(forKey: job.url)
                        }
                    case .current:
                        self.running.currentViewers = max(0, self.running.currentViewers - 1)
                    case .prefetch:
                        self.running.prefetchViewers = max(0, self.running.prefetchViewers - 1)
                    }
                    if priority != .thumbnail, self.runningViewersByURL[job.url]?.id == job.id {
                        self.runningViewersByURL.removeValue(forKey: job.url)
                    }
                    let decision = PreviewDecodeWriteDecision.decide(
                        jobEpoch: epoch,
                        currentEpoch: self.decodeEpoch,
                        priority: priority,
                        url: job.url,
                        maxPixelSize: job.maxPixelSize,
                        wantedViewerPixels: self.wantedViewerPixels
                    )
                    if decision.shouldWrite {
                        if let image {
                            let cache = priority == .thumbnail ? self.thumbnails : self.viewers
                            cache.insert(url: job.url, maxPixelSize: job.maxPixelSize, modified: modified, image: image)
                            if priority != .thumbnail { self.viewerPixels[job.url] = job.maxPixelSize }
                        } else {
                            self.failures.insert(job.url)
                        }
                        if priority == .thumbnail || self.viewerGenerationURLs.contains(job.url) {
                            self.scheduleGenerationUpdate()
                        }
                    } else if epoch == self.decodeEpoch,
                              priority != .thumbnail,
                              let image,
                              job.maxPixelSize <= PreviewMaxPixel.fitCap {
                        // 目标尺寸变大了（如适合 -> 100%）：屏幕级结果虽然不再是目标尺寸，
                        // 仍留在缓存里作为即时占位图，等全尺寸解完再替换。
                        self.viewers.insert(url: job.url, maxPixelSize: job.maxPixelSize, modified: modified, image: image)
                        if self.viewerImageMissing(url: job.url, modified: modified) {
                            self.viewerPixels[job.url] = job.maxPixelSize
                            if self.viewerGenerationURLs.contains(job.url) {
                                self.scheduleGenerationUpdate()
                            }
                        }
                    }
                    self.pump()
                }
            }
        }
    }

    private func viewerImageMissing(url: URL, modified: Date) -> Bool {
        guard let pixels = viewerPixels[url] else { return true }
        return viewers.image(url: url, maxPixelSize: pixels, modified: modified) == nil
    }

    /// 一批解码完成只触发一次 SwiftUI 重绘，避免整屏 cell 随每张图重复重算。
    private func scheduleGenerationUpdate() {
        guard !generationUpdateScheduled else { return }
        generationUpdateScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.generationUpdateScheduled = false
                self.generation += 1
            }
        }
    }
}
