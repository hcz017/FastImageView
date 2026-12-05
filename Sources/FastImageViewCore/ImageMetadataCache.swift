import Foundation

/// 读取图片像素尺寸的最小接口，便于在测试中注入替身。
public protocol ImageMetadataReading: Sendable {
    func pixelSize(url: URL) -> ImagePixelSize?
}

extension ImageIOThumbnailDecoder: ImageMetadataReading {}

/// 缓存键：路径 + 修改时间。文件被替换后自动失效。
public struct ImageMetadataKey: Hashable, Sendable {
    public var path: String
    public var modifiedMillis: Int64

    public init(url: URL, modified: Date) {
        path = url.standardizedFileURL.path
        modifiedMillis = Int64((modified.timeIntervalSince1970 * 1000).rounded())
    }
}

public enum ImageMetadataLookup: Equatable, Sendable {
    case miss
    /// `nil` 表示已经读过但失败，避免反复重试。
    case hit(ImagePixelSize?)
}

/// 像素尺寸缓存：命中即返回，未命中异步补读。读盘本身由调用方放到后台线程。
public final class ImageMetadataCache: @unchecked Sendable {
    private let lock = NSLock()
    private let reader: any ImageMetadataReading
    private let capacity: Int
    private var entries: [ImageMetadataKey: ImagePixelSize?] = [:]
    private var order: [ImageMetadataKey] = []
    private var loading = Set<ImageMetadataKey>()

    public init(reader: any ImageMetadataReading = ImageIOThumbnailDecoder(), capacity: Int = 4096) {
        self.reader = reader
        self.capacity = max(1, capacity)
    }

    public func lookup(url: URL, modified: Date) -> ImageMetadataLookup {
        lookup(key: ImageMetadataKey(url: url, modified: modified))
    }

    public func lookup(key: ImageMetadataKey) -> ImageMetadataLookup {
        lock.lock()
        defer { lock.unlock() }
        guard let size = entries[key] else { return .miss }
        return .hit(size)
    }

    /// 缓存未命中且没有在途任务时返回 true，并登记为在途；否则 false。
    public func claimLoad(url: URL, modified: Date) -> Bool {
        claimLoad(key: ImageMetadataKey(url: url, modified: modified))
    }

    public func claimLoad(key: ImageMetadataKey) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if entries.keys.contains(key) { return false }
        return loading.insert(key).inserted
    }

    public func store(url: URL, modified: Date, size: ImagePixelSize?) {
        store(key: ImageMetadataKey(url: url, modified: modified), size: size)
    }

    public func store(key: ImageMetadataKey, size: ImagePixelSize?) {
        lock.lock()
        defer { lock.unlock() }
        loading.remove(key)
        entries[key] = size
        order.removeAll { $0 == key }
        order.append(key)
        evictIfNeededLocked()
    }

    /// 读取并缓存。应在后台线程调用；无论成败都会清掉在途标记。
    @discardableResult
    public func load(url: URL, modified: Date) -> ImagePixelSize? {
        load(key: ImageMetadataKey(url: url, modified: modified))
    }

    @discardableResult
    public func load(key: ImageMetadataKey) -> ImagePixelSize? {
        if case .hit(let cached) = lookup(key: key) {
            return cached
        }
        let size = reader.pixelSize(url: URL(fileURLWithPath: key.path))
        store(key: key, size: size)
        return size
    }

    public func release(url: URL, modified: Date) {
        release(key: ImageMetadataKey(url: url, modified: modified))
    }

    public func release(key: ImageMetadataKey) {
        lock.lock()
        defer { lock.unlock() }
        loading.remove(key)
    }

    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }

    private func evictIfNeededLocked() {
        guard entries.count > capacity else { return }
        let excess = entries.count - capacity
        let victims = order.prefix(excess)
        for key in victims {
            entries.removeValue(forKey: key)
        }
        order.removeFirst(excess)
    }
}
