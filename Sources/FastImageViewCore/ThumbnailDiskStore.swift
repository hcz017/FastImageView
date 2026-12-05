import CoreGraphics
import CryptoKit
import Foundation
import ImageIO

public enum ThumbnailDiskKey {
    public static func make(path: String, maxPixelSize: Int, modified: Date) -> String {
        let token = "\(path)|\(maxPixelSize)|\(modified.timeIntervalSince1970)"
        let digest = SHA256.hash(data: Data(token.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

public struct ThumbnailDiskRecord: Equatable, Codable, Sendable {
    public var fileName: String
    public var bytes: Int
    public var lastAccess: Date
    public var sourcePath: String
}

/// Which thumbnail files stay on disk when the folder is over its byte cap.
public struct ThumbnailDiskIndex: Equatable, Codable, Sendable {
    public var byteLimit: Int
    public private(set) var records: [String: ThumbnailDiskRecord]

    public init(byteLimit: Int, records: [String: ThumbnailDiskRecord] = [:]) {
        self.byteLimit = byteLimit
        self.records = records
    }

    public var totalBytes: Int {
        records.values.reduce(0) { $0 + $1.bytes }
    }

    /// Remembers a file and returns the filenames of older files that no longer fit.
    /// The file just written stays even when it alone is larger than the cap.
    public mutating func remember(
        key: String,
        fileName: String,
        bytes: Int,
        sourcePath: String,
        at date: Date
    ) -> [String] {
        records[key] = ThumbnailDiskRecord(
            fileName: fileName,
            bytes: bytes,
            lastAccess: date,
            sourcePath: sourcePath
        )
        return evict(protecting: key)
    }

    public mutating func touch(key: String, at date: Date) {
        guard var record = records[key] else { return }
        record.lastAccess = date
        records[key] = record
    }

    public mutating func removeSource(_ path: String) -> [String] {
        let matches = records.filter { $0.value.sourcePath == path }
        for key in matches.keys {
            records.removeValue(forKey: key)
        }
        return matches.values.map(\.fileName)
    }

    public mutating func remove(key: String) -> String? {
        let fileName = records[key]?.fileName
        records.removeValue(forKey: key)
        return fileName
    }

    private mutating func evict(protecting protected: String) -> [String] {
        guard totalBytes > byteLimit else { return [] }
        // 一次排好序，淘汰到九成上限，避免每写一张都重新全表扫描。
        let target = byteLimit * 9 / 10
        let candidates = records
            .filter { $0.key != protected }
            .sorted { lhs, rhs in
                if lhs.value.lastAccess == rhs.value.lastAccess {
                    return lhs.key < rhs.key
                }
                return lhs.value.lastAccess < rhs.value.lastAccess
            }
        var removed: [String] = []
        var bytes = totalBytes
        for (key, record) in candidates {
            guard bytes > target else { break }
            bytes -= record.bytes
            removed.append(record.fileName)
            records.removeValue(forKey: key)
        }
        return removed
    }
}

/// JPEG thumbnails under ~/Library/Caches. Switching folders clears memory only.
public final class ThumbnailDiskStore: @unchecked Sendable {
    public static let byteLimit = CacheBudget.thumbnailDiskBytes
    private static let indexName = "index.json"
    private static let flushEveryReads = 32

    public let directory: URL
    private let lock = NSLock()
    /// 串行化索引文件落盘，保证后生成的快照不会被旧快照覆盖。
    private let persistLock = NSLock()
    private var index: ThumbnailDiskIndex
    private let indexURL: URL
    private let policy: ThumbnailPersistPolicy
    private let scheduler: any ThumbnailFlushScheduling
    private var pendingWrites = 0
    private var readsSinceFlush = 0
    private var accessDirty = false
    private var immediateFlushScheduled = false

    public init(
        directory: URL,
        byteLimit: Int = ThumbnailDiskStore.byteLimit,
        policy: ThumbnailPersistPolicy = ThumbnailPersistPolicy(),
        scheduler: any ThumbnailFlushScheduling = DispatchThumbnailFlushScheduler()
    ) throws {
        self.directory = directory
        self.indexURL = directory.appendingPathComponent(Self.indexName)
        self.policy = policy
        self.scheduler = scheduler
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: indexURL),
           var loaded = try? JSONDecoder().decode(ThumbnailDiskIndex.self, from: data) {
            loaded.byteLimit = byteLimit
            index = loaded
        } else {
            index = ThumbnailDiskIndex(byteLimit: byteLimit)
        }
        reconcileLocked()
    }

    deinit {
        scheduler.cancel()
        flush()
    }

    public static func liveDirectory() -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return caches.appendingPathComponent("local.FastImageView/Thumbnails", isDirectory: true)
    }

    public static func live() -> ThumbnailDiskStore? {
        try? ThumbnailDiskStore(directory: liveDirectory())
    }

    public func image(path: String, maxPixelSize: Int, modified: Date) -> CGImage? {
        let key = ThumbnailDiskKey.make(path: path, maxPixelSize: maxPixelSize, modified: modified)
        lock.lock()
        guard let record = index.records[key] else {
            lock.unlock()
            return nil
        }
        let fileURL = directory.appendingPathComponent(record.fileName)
        index.touch(key: key, at: Date())
        readsSinceFlush += 1
        var accessUpdateDue = false
        if readsSinceFlush >= Self.flushEveryReads {
            readsSinceFlush = 0
            accessDirty = true
            accessUpdateDue = true
        }
        lock.unlock()

        // access 更新只排一次合并写，不在解码线程同步落盘。
        if accessUpdateDue {
            scheduleFlush(force: true)
        }

        // ImageIO 解码放在锁外，否则磁盘命中的缩略图会被这个锁串行化。
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(fileURL as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, options) else {
            invalidate(key: key)
            return nil
        }
        return image
    }

    public func store(path: String, maxPixelSize: Int, modified: Date, image: CGImage) {
        guard let data = ThumbnailJPEG.data(from: image) else { return }
        let key = ThumbnailDiskKey.make(path: path, maxPixelSize: maxPixelSize, modified: modified)
        let fileName = key + ".jpg"
        let fileURL = directory.appendingPathComponent(fileName)
        do {
            try data.write(to: fileURL, options: .atomic)
        } catch {
            return
        }
        lock.lock()
        let doomed = index.remember(
            key: key,
            fileName: fileName,
            bytes: data.count,
            sourcePath: path,
            at: Date()
        )
        pendingWrites += 1
        let force = policy.shouldFlushNow(pendingWrites: pendingWrites)
        lock.unlock()
        removeFiles(doomed, except: fileName)
        scheduleFlush(force: force)
    }

    public func remove(path: String) {
        lock.lock()
        let names = index.removeSource(path)
        if !names.isEmpty {
            pendingWrites += 1
        }
        let force = !names.isEmpty && policy.shouldFlushNow(pendingWrites: pendingWrites)
        lock.unlock()
        guard !names.isEmpty else { return }
        removeFiles(names)
        scheduleFlush(force: force)
    }

    private func invalidate(key: String) {
        lock.lock()
        let fileName = index.remove(key: key)
        if fileName != nil {
            pendingWrites += 1
        }
        let force = fileName != nil && policy.shouldFlushNow(pendingWrites: pendingWrites)
        lock.unlock()
        guard let fileName else { return }
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(fileName))
        scheduleFlush(force: force)
    }

    /// 立即把当前索引写盘。退出前和测试里直接调用。
    public func flush() {
        scheduler.cancel()
        persistLock.lock()
        lock.lock()
        let snapshot = index
        let dirty = pendingWrites > 0 || accessDirty
        pendingWrites = 0
        accessDirty = false
        readsSinceFlush = 0
        immediateFlushScheduled = false
        lock.unlock()
        if dirty {
            persist(snapshot)
        }
        persistLock.unlock()
        if dirty {
            // 落盘期间若又发生变更，再安排一次空闲合并写。
            scheduleFlush(force: false)
        }
    }

    /// 安排一次合并写。`force` 表示达到阈值立即写，否则等空闲 debounce。
    private func scheduleFlush(force: Bool) {
        lock.lock()
        guard pendingWrites > 0 || accessDirty else {
            lock.unlock()
            return
        }
        if force {
            guard !immediateFlushScheduled else {
                lock.unlock()
                return
            }
            immediateFlushScheduled = true
            lock.unlock()
            schedule(after: 0)
        } else {
            // debounce：每次内容变更都从当前时刻重新计时。
            immediateFlushScheduled = false
            lock.unlock()
            schedule(after: policy.idleFlushInterval)
        }
    }

    private func schedule(after seconds: TimeInterval) {
        scheduler.schedule(after: seconds) { [weak self] in
            self?.performScheduledFlush()
        }
    }

    private func performScheduledFlush() {
        lock.lock()
        immediateFlushScheduled = false
        lock.unlock()
        flush()
    }

    private func removeFiles(_ names: [String], except protected: String? = nil) {
        let files = FileManager.default
        for name in names where name != protected {
            try? files.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    private func reconcileLocked() {
        let files = FileManager.default
        let existing = Set((try? files.contentsOfDirectory(atPath: directory.path)) ?? [])
        let missing = index.records.keys.filter { key in
            !existing.contains(index.records[key]?.fileName ?? "")
        }
        var changed = false
        for key in missing {
            _ = index.remove(key: key)
            changed = true
        }
        let known = Set(index.records.values.map(\.fileName))
        for name in existing where name != Self.indexName && !known.contains(name) {
            try? files.removeItem(at: directory.appendingPathComponent(name))
        }
        if changed { persist(index) }
    }

    private func persist(_ snapshot: ThumbnailDiskIndex) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }
}

private enum ThumbnailJPEG {
    static func data(from image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else {
            return nil
        }
        let properties = [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary
        CGImageDestinationAddImage(destination, image, properties)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}
