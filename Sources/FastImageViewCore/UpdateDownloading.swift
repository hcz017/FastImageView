import CryptoKit
import Foundation

public protocol UpdateDownloading: Sendable {
    func download(_ asset: UpdateAsset, to destination: URL) async throws
}

public enum UpdatePaths {
    /// `~/Library/Caches/FastImageView/Updates`
    public static var updatesDirectory: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return base
            .appendingPathComponent("FastImageView", isDirectory: true)
            .appendingPathComponent("Updates", isDirectory: true)
    }

    /// `Updates/<版本>/FastImageView-v<版本>-macos.zip`
    public static func zipURL(for version: AppVersion) -> URL {
        updatesDirectory
            .appendingPathComponent(version.description, isDirectory: true)
            .appendingPathComponent("FastImageView-v\(version.description)-macos.zip")
    }
}

public struct URLSessionUpdateDownloader: UpdateDownloading, Sendable {
    private let session: URLSession

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 60
            configuration.timeoutIntervalForResource = 600
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            self.session = URLSession(configuration: configuration)
        }
    }

    public func download(_ asset: UpdateAsset, to destination: URL) async throws {
        guard asset.downloadURL.scheme?.lowercased() == "https" else {
            throw UpdateError.insecureURL
        }

        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
        } catch {
            throw UpdateError.downloadFailed
        }

        let temporaryURL: URL
        let response: URLResponse
        do {
            (temporaryURL, response) = try await session.download(from: asset.downloadURL)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw UpdateError.downloadFailed
        }

        if Task.isCancelled {
            try? fileManager.removeItem(at: temporaryURL)
            throw CancellationError()
        }

        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            try? fileManager.removeItem(at: temporaryURL)
            throw UpdateError.downloadFailed
        }

        do {
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }
            try fileManager.moveItem(at: temporaryURL, to: destination)
        } catch {
            try? fileManager.removeItem(at: temporaryURL)
            throw UpdateError.downloadFailed
        }

        if let digest = asset.digest {
            try Self.verifyDigest(digest, file: destination)
        }
    }

    /// 校验 `sha256:<hex>` 摘要；算法不支持时视为校验失败。
    static func verifyDigest(_ digest: String, file: URL) throws {
        let parts = digest.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].lowercased() == "sha256" else {
            throw UpdateError.verificationFailed
        }
        let expected = parts[1].lowercased()
        guard let actual = try? sha256Hex(of: file), actual == expected else {
            throw UpdateError.digestMismatch
        }
    }

    static func sha256Hex(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
