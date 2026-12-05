import Foundation

public enum PreviewPriority: Int, Equatable, Sendable {
    case thumbnail = 0
    case prefetch = 1
    case current = 2

    /// 当前图用 userInitiated，其余后台任务用 utility，避免预取在 CPU 调度层拖住切图。
    public var taskPriority: TaskPriority {
        switch self {
        case .current: return .userInitiated
        case .prefetch, .thumbnail: return .utility
        }
    }
}

public struct PreviewJob: Equatable, Sendable {
    public var id: UUID
    public var url: URL
    public var maxPixelSize: Int
    public var priority: PreviewPriority
}

/// 各类解码任务的在跑数量。查看器分 current / prefetch 两条道，总并发另受上限约束。
public struct PreviewRunning: Equatable, Sendable {
    public var thumbnails: Int
    public var currentViewers: Int
    public var prefetchViewers: Int

    public var totalViewers: Int { currentViewers + prefetchViewers }

    public init(thumbnails: Int = 0, currentViewers: Int = 0, prefetchViewers: Int = 0) {
        self.thumbnails = thumbnails
        self.currentViewers = currentViewers
        self.prefetchViewers = prefetchViewers
    }
}

public struct PreviewScheduler: Equatable, Sendable {
    /// 缩略图与查看器分开排队，查看器不会排在已经开始的缩略图后面。
    public static let maxConcurrentThumbnails = 8
    public static let maxConcurrentCurrentViewers = 2
    /// 预取道单独计数，允许与当前图并行解码，快速翻页时下一张已经在路上。
    public static let maxConcurrentPrefetchViewers = 2
    /// 查看器总并发上限：current 与 prefetch 两条道各自最多两张。
    public static let maxConcurrentViewers = 4

    /// 缩略图按请求时间追加，取任务时从尾部弹出，天然是“最新请求优先”。
    /// 中间被取消或替换的任务留成 nil 占位，避免每次删除都搬动整个数组。
    private var thumbnailJobs: [PreviewJob?] = []
    private var thumbnailIndex: [UUID: Int] = [:]
    private var thumbnailIDByURL: [URL: UUID] = [:]
    private var currentViewers: [PreviewJob] = []
    private var prefetchViewers: [PreviewJob] = []

    public init() {}

    @discardableResult
    public mutating func enqueue(url: URL, maxPixelSize: Int, priority: PreviewPriority) -> UUID {
        if priority == .thumbnail {
            return enqueueThumbnail(url: url, maxPixelSize: maxPixelSize)
        }
        return enqueueViewer(url: url, maxPixelSize: maxPixelSize, priority: priority)
    }

    /// Puts this thumbnail ahead of other queued thumbnails. A second request for the same URL moves the existing job forward.
    @discardableResult
    public mutating func enqueueThumbnailFirst(url: URL, maxPixelSize: Int) -> UUID {
        enqueueThumbnail(url: url, maxPixelSize: maxPixelSize)
    }

    private mutating func enqueueThumbnail(url: URL, maxPixelSize: Int) -> UUID {
        if let id = thumbnailIDByURL[url] {
            removeThumbnail(id: id)
            let job = PreviewJob(id: id, url: url, maxPixelSize: maxPixelSize, priority: .thumbnail)
            appendThumbnail(job)
            return id
        }
        let job = PreviewJob(id: UUID(), url: url, maxPixelSize: maxPixelSize, priority: .thumbnail)
        appendThumbnail(job)
        return job.id
    }

    /// 视口外的预取排在已有缩略图请求之后。已经在队列里的不降级。
    @discardableResult
    public mutating func enqueueThumbnailLast(url: URL, maxPixelSize: Int) -> UUID {
        if let id = thumbnailIDByURL[url] { return id }
        let job = PreviewJob(id: UUID(), url: url, maxPixelSize: maxPixelSize, priority: .thumbnail)
        thumbnailJobs.insert(job, at: 0)
        thumbnailIndex.removeAll(keepingCapacity: true)
        for (index, existing) in thumbnailJobs.enumerated() {
            if let existing { thumbnailIndex[existing.id] = index }
        }
        thumbnailIDByURL[job.url] = job.id
        return job.id
    }

    private mutating func appendThumbnail(_ job: PreviewJob) {
        thumbnailIndex[job.id] = thumbnailJobs.count
        thumbnailJobs.append(job)
        thumbnailIDByURL[job.url] = job.id
    }

    private mutating func removeThumbnail(id: UUID) {
        guard let index = thumbnailIndex.removeValue(forKey: id),
              let job = thumbnailJobs[index] else { return }
        thumbnailJobs[index] = nil
        if thumbnailIDByURL[job.url] == id {
            thumbnailIDByURL.removeValue(forKey: job.url)
        }
        compactThumbnailJobsIfNeeded()
    }

    private mutating func popThumbnail() -> PreviewJob? {
        while let candidate = thumbnailJobs.popLast() {
            guard let job = candidate else { continue }
            thumbnailIndex.removeValue(forKey: job.id)
            if thumbnailIDByURL[job.url] == job.id {
                thumbnailIDByURL.removeValue(forKey: job.url)
            }
            return job
        }
        return nil
    }

    private mutating func compactThumbnailJobsIfNeeded() {
        guard thumbnailJobs.count > 64, thumbnailJobs.count > thumbnailIndex.count * 2 else { return }
        let compacted: [PreviewJob] = thumbnailJobs.compactMap { $0 }
        thumbnailJobs = compacted
        thumbnailIndex.removeAll(keepingCapacity: true)
        for (index, job) in compacted.enumerated() {
            thumbnailIndex[job.id] = index
        }
    }

    private mutating func enqueueViewer(url: URL, maxPixelSize: Int, priority: PreviewPriority) -> UUID {
        if let index = currentViewers.firstIndex(where: { $0.url == url && $0.maxPixelSize == maxPixelSize }) {
            var job = currentViewers.remove(at: index)
            job.priority = priority
            placeViewer(job)
            return job.id
        }
        if let index = prefetchViewers.firstIndex(where: { $0.url == url && $0.maxPixelSize == maxPixelSize }) {
            var job = prefetchViewers.remove(at: index)
            job.priority = priority
            placeViewer(job)
            return job.id
        }
        let job = PreviewJob(id: UUID(), url: url, maxPixelSize: maxPixelSize, priority: priority)
        placeViewer(job)
        return job.id
    }

    private mutating func placeViewer(_ job: PreviewJob) {
        if job.priority == .current {
            // 当前图最后请求的这张最先解；更早的当前图任务会在下一次 showViewer 时被裁掉。
            currentViewers.insert(job, at: 0)
        } else {
            // 预取按由近到远的入队顺序执行，避免越过最近的一张先去解远处。
            prefetchViewers.append(job)
        }
    }

    @discardableResult
    public mutating func cancelQueuedThumbnails(url: URL) -> [PreviewJob] {
        guard let id = thumbnailIDByURL[url],
              let index = thumbnailIndex[id],
              let job = thumbnailJobs[index] else { return [] }
        removeThumbnail(id: id)
        return [job]
    }

    @discardableResult
    public mutating func yieldQueuedThumbnails() -> [PreviewJob] {
        let removed = thumbnailJobs.compactMap { $0 }
        thumbnailJobs.removeAll(keepingCapacity: true)
        thumbnailIndex.removeAll(keepingCapacity: true)
        thumbnailIDByURL.removeAll(keepingCapacity: true)
        return removed
    }

    /// Drops queued viewer jobs that are no longer wanted at their decoded size.
    @discardableResult
    public mutating func dropQueuedViewerJobs(keeping wanted: [URL: Int]) -> [PreviewJob] {
        let removedCurrent = currentViewers.filter { wanted[$0.url] != $0.maxPixelSize }
        let removedPrefetch = prefetchViewers.filter { wanted[$0.url] != $0.maxPixelSize }
        currentViewers.removeAll { wanted[$0.url] != $0.maxPixelSize }
        prefetchViewers.removeAll { wanted[$0.url] != $0.maxPixelSize }
        return removedCurrent + removedPrefetch
    }

    public mutating func cancel(url: URL) {
        if let id = thumbnailIDByURL[url] {
            removeThumbnail(id: id)
        }
        currentViewers.removeAll { $0.url == url }
        prefetchViewers.removeAll { $0.url == url }
    }

    public mutating func startNext(running: PreviewRunning) -> PreviewJob? {
        // current 永远优先；没有待启动的 current 时，用空余槽位预取下一张，
        // 预取用 utility QoS，不会在 CPU 调度层压过 current。
        if running.currentViewers < Self.maxConcurrentCurrentViewers,
           let job = popCurrentViewer() {
            return job
        }
        if running.currentViewers < Self.maxConcurrentCurrentViewers,
           running.prefetchViewers < Self.maxConcurrentPrefetchViewers,
           running.totalViewers < Self.maxConcurrentViewers,
           let job = popPrefetchViewer() {
            return job
        }
        if running.thumbnails < Self.maxConcurrentThumbnails, let job = popThumbnail() {
            return job
        }
        return nil
    }

    /// 排队中的缩略图数量，供后台预热控制队列深度。
    public var pendingThumbnailCount: Int {
        thumbnailIndex.count
    }

    private mutating func popCurrentViewer() -> PreviewJob? {
        currentViewers.isEmpty ? nil : currentViewers.removeFirst()
    }

    private mutating func popPrefetchViewer() -> PreviewJob? {
        prefetchViewers.isEmpty ? nil : prefetchViewers.removeFirst()
    }
}
