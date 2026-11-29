import Foundation

/// 已下载、解压并校验完成，等待替换当前 App 的更新。
public struct PreparedUpdate: Equatable, Sendable {
    /// 解压后的新 App。
    public let appURL: URL
    /// 下载与解压使用的临时目录，安装结束后清理。
    public let workingDirectory: URL
    /// 当前运行中的 App 路径。
    public let destinationURL: URL
    public let version: AppVersion

    public init(appURL: URL, workingDirectory: URL, destinationURL: URL, version: AppVersion) {
        self.appURL = appURL
        self.workingDirectory = workingDirectory
        self.destinationURL = destinationURL
        self.version = version
    }
}

public protocol UpdateInstalling: Sendable {
    /// 解压并校验安装包，失败时抛错，不修改当前 App。
    func prepare(zipURL: URL, release: UpdateRelease) async throws -> PreparedUpdate
    /// 启动替换脚本并退出当前 App。
    func installAndRelaunch(_ prepared: PreparedUpdate) async throws
}
