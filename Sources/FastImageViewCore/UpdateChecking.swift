import Foundation

public enum UpdateError: Error, Equatable, LocalizedError {
    case network
    case decoding
    case noAsset
    case insecureURL
    case downloadFailed
    case digestMismatch
    case verificationFailed
    case installFailed
    case destinationNotWritable
    case devMode

    public var errorDescription: String? {
        switch self {
        case .network: return "检查更新失败，请稍后重试"
        case .decoding: return "更新信息解析失败，请稍后重试"
        case .noAsset: return "最新版本未提供 macOS 安装包"
        case .insecureURL: return "更新包地址不安全，已放弃下载"
        case .downloadFailed: return "更新包下载失败，请稍后重试"
        case .digestMismatch: return "更新包校验失败，已放弃安装"
        case .verificationFailed: return "更新包校验失败，已放弃安装"
        case .installFailed: return "更新安装失败，已保留旧版本"
        case .destinationNotWritable: return "无法自动替换当前 App，已为你打开下载的安装包"
        case .devMode: return "当前为开发运行模式，无法自动安装更新"
        }
    }
}

public protocol UpdateReleaseFetching: Sendable {
    /// 返回最新发布；没有任何发布时返回 nil。
    func latestRelease() async throws -> UpdateRelease?
}

public struct GitHubReleaseClient: UpdateReleaseFetching, Sendable {
    public static let defaultEndpoint = URL(string: "https://api.github.com/repos/hcz017/FastImageView/releases/latest")!

    private let endpoint: URL
    private let session: URLSession
    private let userAgent: String

    public init(
        endpoint: URL = GitHubReleaseClient.defaultEndpoint,
        session: URLSession? = nil,
        userAgent: String = "FastImageView"
    ) {
        self.endpoint = endpoint
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 15
            configuration.timeoutIntervalForResource = 30
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            self.session = URLSession(configuration: configuration)
        }
        self.userAgent = userAgent
    }

    public func latestRelease() async throws -> UpdateRelease? {
        var request = URLRequest(url: endpoint)
        request.timeoutInterval = 15
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw UpdateError.network
        }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw UpdateError.network
        }
        return try GitHubReleaseClient.decode(data)
    }

    /// 解析 `releases/latest` 的响应；字段缺失或版本号非法时抛错。
    public static func decode(_ data: Data) throws -> UpdateRelease {
        let payload: GitHubReleasePayload
        do {
            payload = try JSONDecoder().decode(GitHubReleasePayload.self, from: data)
        } catch {
            throw UpdateError.decoding
        }
        guard let version = AppVersion(payload.tagName),
              let htmlURL = URL(string: payload.htmlURL) else {
            throw UpdateError.decoding
        }
        let candidates = payload.assets.compactMap { asset -> UpdateAssetCandidate? in
            guard let url = URL(string: asset.browserDownloadURL) else { return nil }
            return UpdateAssetCandidate(name: asset.name, downloadURL: url, digest: asset.digest)
        }
        let selected = UpdateAssetSelection.select(from: candidates, version: version)
        let asset = selected.map { UpdateAsset(name: $0.name, downloadURL: $0.downloadURL, digest: $0.digest) }
        return UpdateRelease(
            version: version,
            tagName: payload.tagName,
            notes: payload.body ?? "",
            htmlURL: htmlURL,
            asset: asset
        )
    }
}

private struct GitHubReleasePayload: Decodable {
    let tagName: String
    let body: String?
    let htmlURL: String
    let assets: [GitHubReleaseAssetPayload]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case body
        case htmlURL = "html_url"
        case assets
    }
}

private struct GitHubReleaseAssetPayload: Decodable {
    let name: String
    let browserDownloadURL: String
    let digest: String?

    enum CodingKeys: String, CodingKey {
        case name
        case browserDownloadURL = "browser_download_url"
        case digest
    }
}
