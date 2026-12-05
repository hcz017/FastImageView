import Darwin
import Foundation

/// 一次目录扫描的结果：文件模型 + 文件身份（用于重命名跟随）。
public struct FolderScan: Sendable {
    public var files: [ImageFile]
    /// 文件名 → 文件身份（目录不递归，文件名在文件夹内唯一）。
    /// 用文件名而不是完整路径做键，避免逐文件标准化路径的开销。
    public var identityByName: [String: String]

    public init(files: [ImageFile], identityByName: [String: String]) {
        self.files = files
        self.identityByName = identityByName
    }
}

public struct FolderScanner: Sendable {
    /// 并行读取目录项的上限。参考 sift 的 READERS：每个 stat 等待远大于计算。
    static let maxReaders = 32

    private struct Stamp {
        var modified: Date
        var identity: String
        /// 云端占位文件：内容不在本地。`SF_DATALESS` 由 `stat` 直接给出，不用逐文件问 iCloud。
        var isDataless: Bool
    }

    public init() {}

    public func scan(folder: URL) throws -> [ImageFile] {
        try scanWithIdentity(folder: folder).files
    }

    /// 在同一次 `stat` 读取中同时得到文件模型和身份。
    /// 目录项并行读取：本地盘能缩短首屏，网络盘上每个 stat 的往返可以重叠。
    public func scanWithIdentity(folder: URL) throws -> FolderScan {
        // 只标准化一次目录：目录项 URL 由它拼出来，路径已经是规范形式。
        // 逐文件的 standardizedFileURL 会解析符号链接，10,000 张要花近 200ms。
        let folder = folder.standardizedFileURL
        let urls = try FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        guard !urls.isEmpty else {
            return FolderScan(files: [], identityByName: [:])
        }
        let readerCount = min(Self.maxReaders, urls.count)
        let chunkSize = (urls.count + readerCount - 1) / readerCount
        let lock = NSLock()
        var slots: [(offset: Int, file: ImageFile, token: String)] = []
        slots.reserveCapacity(urls.count)
        DispatchQueue.concurrentPerform(iterations: readerCount) { chunk in
            let start = chunk * chunkSize
            let end = min(start + chunkSize, urls.count)
            guard start < end else { return }
            var local: [(offset: Int, file: ImageFile, token: String)] = []
            local.reserveCapacity(end - start)
            for offset in start..<end {
                let url = urls[offset]
                guard let stamp = Self.stamp(url: url) else { continue }
                let filename = url.lastPathComponent
                guard let format = ImageFormat.from(filename: filename) else { continue }
                let file = ImageFile(
                    url: url,
                    filename: filename,
                    format: format,
                    modificationDate: stamp.modified,
                    iCloudState: stamp.isDataless ? .notDownloaded : .notCloud,
                    path: url.path
                )
                local.append((offset, file, stamp.identity))
            }
            guard !local.isEmpty else { return }
            lock.lock()
            slots.append(contentsOf: local)
            lock.unlock()
        }
        slots.sort { $0.offset < $1.offset }
        var files: [ImageFile] = []
        var identityByName: [String: String] = [:]
        files.reserveCapacity(slots.count)
        identityByName.reserveCapacity(slots.count)
        for slot in slots {
            files.append(slot.file)
            identityByName[slot.file.filename] = slot.token
        }
        return FolderScan(
            files: ImageOrdering.sorted(files, by: .filename),
            identityByName: identityByName
        )
    }

    /// 只读取一个文件的元数据，用于从访达打开单图时先显示，不必等目录扫描完成。
    public static func file(url: URL) -> ImageFile? {
        guard let stamp = stamp(url: url) else { return nil }
        if (try? url.resourceValues(forKeys: [.isHiddenKey]))?.isHidden == true { return nil }
        let filename = url.lastPathComponent
        guard let format = ImageFormat.from(filename: filename) else { return nil }
        return ImageFile(
            url: url,
            filename: filename,
            format: format,
            modificationDate: stamp.modified,
            iCloudState: stamp.isDataless ? .notDownloaded : .notCloud
        )
    }

    /// `stat` 一次拿齐大小/类型/修改时间/inode，比 `URL.resourceValues` 快一个数量级。
    /// 用 `stat` 而不是 `lstat`：和原来的 `isRegularFileKey` 一样跟随符号链接。
    private static func stamp(url: URL) -> Stamp? {
        var info = stat()
        let ok = url.withUnsafeFileSystemRepresentation { path -> Bool in
            guard let path else { return false }
            return stat(path, &info) == 0
        }
        guard ok, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        let seconds = TimeInterval(info.st_mtimespec.tv_sec)
            + TimeInterval(info.st_mtimespec.tv_nsec) / 1_000_000_000
        return Stamp(
            modified: Date(timeIntervalSince1970: seconds),
            identity: "\(info.st_dev):\(info.st_ino)",
            isDataless: (info.st_flags & UInt32(SF_DATALESS)) != 0
        )
    }
}

extension FolderScanner: FolderScanning {}
