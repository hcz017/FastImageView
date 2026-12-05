import Foundation

/// 退出时的浏览状态：文件夹，以及可选的大图文件。
/// 用标准化的绝对路径持久化，重启后即使工作目录变化也能找回。
public struct BrowserSession: Equatable, Sendable {
    public var folderPath: String
    /// `nil` 表示退出时在文件列表页；有值时恢复到大图。
    public var viewerPath: String?

    public init(folderPath: String, viewerPath: String? = nil) {
        self.folderPath = folderPath
        self.viewerPath = viewerPath
    }

    public init(folder: URL, viewer: URL? = nil) {
        self.init(
            folderPath: folder.standardizedFileURL.path,
            viewerPath: viewer?.standardizedFileURL.path
        )
    }
}

/// 会话存储。默认实现落 UserDefaults，测试用内存实现。
public protocol SessionStoring: Sendable {
    func load() -> BrowserSession?
    func save(_ session: BrowserSession)
    func clear()
}

/// 测试替身：不落盘，可注入初始会话。
public final class InMemorySessionStore: SessionStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var session: BrowserSession?

    public init(session: BrowserSession? = nil) {
        self.session = session
    }

    public func load() -> BrowserSession? {
        lock.lock()
        defer { lock.unlock() }
        return session
    }

    public func save(_ session: BrowserSession) {
        lock.lock()
        self.session = session
        lock.unlock()
    }

    public func clear() {
        lock.lock()
        session = nil
        lock.unlock()
    }
}

public struct UserDefaultsSessionStore: SessionStoring, @unchecked Sendable {
    public static let folderKey = "lastSessionFolderPath"
    public static let viewerKey = "lastSessionViewerPath"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// 没有文件夹记录时返回 `nil`；非法或空路径当作没有记录。
    public func load() -> BrowserSession? {
        guard let folder = defaults.string(forKey: Self.folderKey), !folder.isEmpty else { return nil }
        let viewer = defaults.string(forKey: Self.viewerKey)
        return BrowserSession(folderPath: folder, viewerPath: viewer?.isEmpty == false ? viewer : nil)
    }

    public func save(_ session: BrowserSession) {
        defaults.set(session.folderPath, forKey: Self.folderKey)
        if let viewer = session.viewerPath {
            defaults.set(viewer, forKey: Self.viewerKey)
        } else {
            defaults.removeObject(forKey: Self.viewerKey)
        }
    }

    public func clear() {
        defaults.removeObject(forKey: Self.folderKey)
        defaults.removeObject(forKey: Self.viewerKey)
    }
}
