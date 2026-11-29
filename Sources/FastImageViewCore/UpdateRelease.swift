import Foundation

/// 发布包中的一个可下载资源。
public struct UpdateAsset: Equatable, Sendable {
    public let name: String
    public let downloadURL: URL
    /// GitHub 返回的摘要，格式为 "sha256:..."；旧版本接口可能不提供。
    public let digest: String?

    public init(name: String, downloadURL: URL, digest: String?) {
        self.name = name
        self.downloadURL = downloadURL
        self.digest = digest
    }
}

/// 从 GitHub Releases 解析出的一个版本。
public struct UpdateRelease: Equatable, Sendable {
    public let version: AppVersion
    public let tagName: String
    public let notes: String
    public let htmlURL: URL
    /// 找不到匹配的 macOS 安装包时为 nil。
    public let asset: UpdateAsset?

    public init(version: AppVersion, tagName: String, notes: String, htmlURL: URL, asset: UpdateAsset?) {
        self.version = version
        self.tagName = tagName
        self.notes = notes
        self.htmlURL = htmlURL
        self.asset = asset
    }
}

/// 资源选择前的中间结构，便于单独测试选择规则。
public struct UpdateAssetCandidate: Equatable, Sendable {
    public let name: String
    public let downloadURL: URL
    public let digest: String?

    public init(name: String, downloadURL: URL, digest: String?) {
        self.name = name
        self.downloadURL = downloadURL
        self.digest = digest
    }
}

public enum UpdateAssetSelection {
    /// 选择 macOS 安装包：必须是 HTTPS、名称以 `-macos.zip` 结尾且包含 `fastimageview`。
    /// 多个候选时优先包含目标版本号的那个，否则取第一个。
    public static func select(from candidates: [UpdateAssetCandidate], version: AppVersion) -> UpdateAssetCandidate? {
        let matches = candidates.filter { candidate in
            guard candidate.downloadURL.scheme?.lowercased() == "https" else { return false }
            let name = candidate.name.lowercased()
            return name.hasSuffix("-macos.zip") && name.contains("fastimageview")
        }
        guard !matches.isEmpty else { return nil }
        let versionText = version.description.lowercased()
        if let preferred = matches.first(where: { $0.name.lowercased().contains(versionText) }) {
            return preferred
        }
        return matches.first
    }
}
