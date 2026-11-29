import Foundation
import Observation

public enum UpdateStatus: Equatable, Sendable {
    case idle
    case checking
    case upToDate(current: String)
    case available(UpdateRelease)
    case downloading(UpdateRelease)
    case installing(UpdateRelease)
    case failed(String)

    public var isBusy: Bool {
        switch self {
        case .checking, .downloading, .installing: return true
        case .idle, .upToDate, .available, .failed: return false
        }
    }
}

/// 更新流程的状态机。网络、下载、安装均通过协议注入，便于单测。
@MainActor
@Observable
public final class UpdateCoordinator {
    public private(set) var status: UpdateStatus = .idle
    public var isPresented = false
    public let currentVersion: AppVersion
    /// `swift run` 裸可执行文件无法替换自身，只能提示。
    public let installSupported: Bool

    private let fetching: any UpdateReleaseFetching
    private let downloader: any UpdateDownloading
    private let installer: any UpdateInstalling
    private let defaults: UserDefaults?
    private let now: () -> Date

    public init(
        fetching: any UpdateReleaseFetching,
        downloader: any UpdateDownloading,
        installer: any UpdateInstalling,
        currentVersion: AppVersion,
        installSupported: Bool = true,
        defaults: UserDefaults? = .standard,
        now: @escaping () -> Date = Date.init
    ) {
        self.fetching = fetching
        self.downloader = downloader
        self.installer = installer
        self.currentVersion = currentVersion
        self.installSupported = installSupported
        self.defaults = defaults
        self.now = now
    }

    public var isBusy: Bool { status.isBusy }

    /// 启动后与 24 小时节流后的自动检查。失败静默。
    public func checkAutomatically(enabled: Bool) async {
        guard installSupported else { return }
        let lastCheck = defaults?.object(forKey: UpdatePreferences.lastCheckKey) as? Date
        guard UpdateCheckPolicy.shouldCheckAutomatically(
            enabled: enabled,
            lastCheck: lastCheck,
            now: now()
        ) else { return }
        await checkUpdates(manual: false)
    }

    /// 手动检查不受 24 小时限制，结果始终展示面板。
    public func checkUpdates(manual: Bool) async {
        guard !status.isBusy else { return }
        guard installSupported else {
            guard manual else { return }
            status = .failed(UpdateError.devMode.errorDescription ?? "")
            isPresented = true
            return
        }
        if manual { isPresented = true }
        status = .checking

        let release: UpdateRelease?
        do {
            release = try await fetching.latestRelease()
        } catch {
            status = manual ? .failed(message(for: error)) : .idle
            return
        }

        // 请求成功才记录时间；失败时留待下次启动重试。
        recordCheckDate()

        var outcome: UpdateStatus
        if let release, release.version > currentVersion {
            if release.asset != nil {
                outcome = .available(release)
            } else {
                outcome = manual ? .failed(UpdateError.noAsset.errorDescription ?? "") : .idle
            }
        } else {
            outcome = .upToDate(current: currentVersion.description)
        }

        switch outcome {
        case .available:
            status = outcome
            isPresented = true
        case .upToDate:
            if manual {
                status = outcome
                isPresented = true
            } else {
                status = .idle
            }
        case .failed:
            status = outcome
            isPresented = true
        case .idle:
            status = .idle
        default:
            status = outcome
        }
    }

    public func downloadAndInstall() async {
        guard case .available(let release) = status, let asset = release.asset else { return }
        guard downloadTask == nil else { return }

        let destination = UpdatePaths.zipURL(for: release.version)
        status = .downloading(release)
        let task = Task { () throws -> PreparedUpdate in
            try await downloader.download(asset, to: destination)
            try Task.checkCancellation()
            let prepared = try await installer.prepare(zipURL: destination, release: release)
            try Task.checkCancellation()
            return prepared
        }
        downloadTask = task

        let result: Result<PreparedUpdate, Error>
        do {
            result = .success(try await task.value)
        } catch {
            result = .failure(error)
        }
        downloadTask = nil

        switch result {
        case .success(let prepared):
            status = .installing(release)
            do {
                try await installer.installAndRelaunch(prepared)
            } catch {
                status = .failed(message(for: error))
            }
        case .failure(let error):
            if error is CancellationError {
                try? FileManager.default.removeItem(at: destination.deletingLastPathComponent())
                status = .available(release)
            } else {
                status = .failed(message(for: error))
            }
        }
    }

    public func cancelDownload() {
        downloadTask?.cancel()
    }

    public func dismiss() {
        guard !status.isBusy else { return }
        isPresented = false
        status = .idle
    }

    private var downloadTask: Task<PreparedUpdate, Error>?

    private func recordCheckDate() {
        defaults?.set(now(), forKey: UpdatePreferences.lastCheckKey)
    }

    private func message(for error: Error) -> String {
        if let updateError = error as? UpdateError, let text = updateError.errorDescription {
            return text
        }
        return "更新失败，请稍后重试"
    }
}
