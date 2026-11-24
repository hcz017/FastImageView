import Foundation

/// 路径加修改时间能对上时，拍摄时间是已知的。`known(nil)` 表示文件里没有拍摄时间。
public enum CaptureDateKnowledge: Equatable, Sendable {
    case unknown
    case known(Date?)
}

public struct CaptureDateFact: Equatable, Sendable {
    public var path: String
    public var modified: Date
    public var capturedAt: Date?

    public init(path: String, modified: Date, capturedAt: Date?) {
        self.path = path
        self.modified = modified
        self.capturedAt = capturedAt
    }
}

public struct CaptureDateIndex: Equatable, Codable, Sendable {
    public struct Entry: Equatable, Codable, Sendable {
        public var modifiedMillis: Int64
        public var capturedAt: Date?
    }

    public private(set) var entries: [String: Entry]

    public init(entries: [String: Entry] = [:]) {
        self.entries = entries
    }

    public func knowledge(path: String, modified: Date) -> CaptureDateKnowledge {
        guard let entry = entries[path], entry.modifiedMillis == Self.millis(modified) else {
            return .unknown
        }
        return .known(entry.capturedAt)
    }

    public mutating func remember(path: String, modified: Date, capturedAt: Date?) {
        entries[path] = Entry(modifiedMillis: Self.millis(modified), capturedAt: capturedAt)
    }

    public static func millis(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded())
    }
}

public protocol CaptureDateStoring: Sendable {
    func knowledge(path: String, modified: Date) -> CaptureDateKnowledge
    func remember(_ facts: [CaptureDateFact])
}

public final class MemoryCaptureDateStore: CaptureDateStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var index = CaptureDateIndex()

    public init() {}

    public func knowledge(path: String, modified: Date) -> CaptureDateKnowledge {
        lock.lock()
        defer { lock.unlock() }
        return index.knowledge(path: path, modified: modified)
    }

    public func remember(_ facts: [CaptureDateFact]) {
        guard !facts.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        for fact in facts {
            index.remember(path: fact.path, modified: fact.modified, capturedAt: fact.capturedAt)
        }
    }
}

/// 拍摄时间缓存。修改时间变了就视为未读，避免继续使用过期的 EXIF。
public final class CaptureDateDiskStore: CaptureDateStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var index: CaptureDateIndex
    private let fileURL: URL

    public init(directory: URL) throws {
        fileURL = directory.appendingPathComponent("CaptureDates.json")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: fileURL),
           let loaded = try? JSONDecoder().decode(CaptureDateIndex.self, from: data) {
            index = loaded
        } else {
            index = CaptureDateIndex()
        }
    }

    public static func liveDirectory() -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return caches.appendingPathComponent("local.FastImageView", isDirectory: true)
    }

    public static func live() -> CaptureDateDiskStore? {
        try? CaptureDateDiskStore(directory: liveDirectory())
    }

    public func knowledge(path: String, modified: Date) -> CaptureDateKnowledge {
        lock.lock()
        defer { lock.unlock() }
        return index.knowledge(path: path, modified: modified)
    }

    public func remember(_ facts: [CaptureDateFact]) {
        guard !facts.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        for fact in facts {
            index.remember(path: fact.path, modified: fact.modified, capturedAt: fact.capturedAt)
        }
        guard let data = try? JSONEncoder().encode(index) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
