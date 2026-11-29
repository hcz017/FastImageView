import XCTest
@testable import FastImageViewCore

@MainActor
final class UpdateCoordinatorTests: XCTestCase {
    private let fixedNow = Date(timeIntervalSince1970: 2_000_000)

    func testManualCheckShowsAvailableAndRecordsDate() async {
        let release = makeRelease("1.3.0")
        let defaults = makeDefaults()
        let coordinator = makeCoordinator(
            fetcher: FakeFetcher(result: .success(release)),
            defaults: defaults
        )

        await coordinator.checkUpdates(manual: true)

        XCTAssertEqual(coordinator.status, .available(release))
        XCTAssertTrue(coordinator.isPresented)
        XCTAssertEqual(defaults.object(forKey: UpdatePreferences.lastCheckKey) as? Date, fixedNow)
    }

    func testAutomaticCheckOnNewerVersionPresentsPanel() async {
        let release = makeRelease("1.3.0")
        let coordinator = makeCoordinator(
            fetcher: FakeFetcher(result: .success(release)),
            defaults: makeDefaults()
        )

        await coordinator.checkAutomatically(enabled: true)

        XCTAssertEqual(coordinator.status, .available(release))
        XCTAssertTrue(coordinator.isPresented)
    }

    func testAutomaticCheckUpToDateStaysSilent() async {
        let release = makeRelease("1.2.1")
        let defaults = makeDefaults()
        let coordinator = makeCoordinator(
            fetcher: FakeFetcher(result: .success(release)),
            defaults: defaults
        )

        await coordinator.checkAutomatically(enabled: true)

        XCTAssertEqual(coordinator.status, .idle)
        XCTAssertFalse(coordinator.isPresented)
        XCTAssertEqual(defaults.object(forKey: UpdatePreferences.lastCheckKey) as? Date, fixedNow)
    }

    func testAutomaticCheckRespectsThrottle() async {
        let defaults = makeDefaults()
        defaults.set(fixedNow.addingTimeInterval(-3600), forKey: UpdatePreferences.lastCheckKey)
        let fetcher = FakeFetcher(result: .success(makeRelease("1.3.0")))
        let coordinator = makeCoordinator(fetcher: fetcher, defaults: defaults)

        await coordinator.checkAutomatically(enabled: true)

        XCTAssertEqual(fetcher.callCount, 0)
        XCTAssertEqual(coordinator.status, .idle)
        XCTAssertFalse(coordinator.isPresented)
    }

    func testAutomaticCheckDisabledDoesNothing() async {
        let fetcher = FakeFetcher(result: .success(makeRelease("1.3.0")))
        let coordinator = makeCoordinator(fetcher: fetcher, defaults: makeDefaults())

        await coordinator.checkAutomatically(enabled: false)

        XCTAssertEqual(fetcher.callCount, 0)
        XCTAssertEqual(coordinator.status, .idle)
    }

    func testAutomaticCheckFailureIsSilentAndDoesNotRecordDate() async {
        let defaults = makeDefaults()
        let coordinator = makeCoordinator(
            fetcher: FakeFetcher(result: .failure(UpdateError.network)),
            defaults: defaults
        )

        await coordinator.checkAutomatically(enabled: true)

        XCTAssertEqual(coordinator.status, .idle)
        XCTAssertFalse(coordinator.isPresented)
        XCTAssertNil(defaults.object(forKey: UpdatePreferences.lastCheckKey))
    }

    func testManualCheckFailureShowsPanel() async {
        let coordinator = makeCoordinator(
            fetcher: FakeFetcher(result: .failure(UpdateError.network)),
            defaults: makeDefaults()
        )

        await coordinator.checkUpdates(manual: true)

        XCTAssertEqual(coordinator.status, .failed("检查更新失败，请稍后重试"))
        XCTAssertTrue(coordinator.isPresented)
    }

    func testManualCheckWithoutAssetShowsMessage() async {
        let release = makeRelease("1.3.0", hasAsset: false)
        let coordinator = makeCoordinator(
            fetcher: FakeFetcher(result: .success(release)),
            defaults: makeDefaults()
        )

        await coordinator.checkUpdates(manual: true)

        XCTAssertEqual(coordinator.status, .failed("最新版本未提供 macOS 安装包"))
        XCTAssertTrue(coordinator.isPresented)
    }

    func testAutomaticCheckWithoutAssetStaysSilent() async {
        let release = makeRelease("1.3.0", hasAsset: false)
        let coordinator = makeCoordinator(
            fetcher: FakeFetcher(result: .success(release)),
            defaults: makeDefaults()
        )

        await coordinator.checkAutomatically(enabled: true)

        XCTAssertEqual(coordinator.status, .idle)
        XCTAssertFalse(coordinator.isPresented)
    }

    func testDownloadSuccessHandsOffToInstaller() async {
        let release = makeRelease("1.3.0")
        let installer = FakeInstaller()
        let coordinator = makeCoordinator(
            fetcher: FakeFetcher(result: .success(release)),
            installer: installer,
            defaults: makeDefaults()
        )
        await coordinator.checkUpdates(manual: true)

        await coordinator.downloadAndInstall()

        XCTAssertEqual(installer.installCount, 1)
        XCTAssertEqual(installer.lastPrepared?.version, release.version)
        XCTAssertEqual(coordinator.status, .installing(release))
    }

    func testDownloadFailureShowsMessage() async {
        let release = makeRelease("1.3.0")
        let coordinator = makeCoordinator(
            fetcher: FakeFetcher(result: .success(release)),
            downloader: FakeDownloader(error: UpdateError.downloadFailed),
            defaults: makeDefaults()
        )
        await coordinator.checkUpdates(manual: true)

        await coordinator.downloadAndInstall()

        XCTAssertEqual(coordinator.status, .failed("更新包下载失败，请稍后重试"))
    }

    func testDownloadCancellationRestoresAvailable() async {
        let release = makeRelease("1.3.0")
        let coordinator = makeCoordinator(
            fetcher: FakeFetcher(result: .success(release)),
            downloader: FakeDownloader(error: CancellationError()),
            defaults: makeDefaults()
        )
        await coordinator.checkUpdates(manual: true)

        await coordinator.downloadAndInstall()

        XCTAssertEqual(coordinator.status, .available(release))
    }

    func testUnsupportedInstallationOnlyWarnsOnManualCheck() async {
        let fetcher = FakeFetcher(result: .success(makeRelease("1.3.0")))
        let coordinator = makeCoordinator(fetcher: fetcher, installSupported: false, defaults: makeDefaults())

        await coordinator.checkAutomatically(enabled: true)
        XCTAssertEqual(coordinator.status, .idle)
        XCTAssertEqual(fetcher.callCount, 0)

        await coordinator.checkUpdates(manual: true)
        XCTAssertEqual(coordinator.status, .failed("当前为开发运行模式，无法自动安装更新"))
        XCTAssertTrue(coordinator.isPresented)
        XCTAssertEqual(fetcher.callCount, 0)
    }

    // MARK: - Helpers

    private func makeCoordinator(
        fetcher: FakeFetcher,
        downloader: FakeDownloader = FakeDownloader(),
        installer: FakeInstaller = FakeInstaller(),
        installSupported: Bool = true,
        defaults: UserDefaults
    ) -> UpdateCoordinator {
        UpdateCoordinator(
            fetching: fetcher,
            downloader: downloader,
            installer: installer,
            currentVersion: AppVersion("1.2.1")!,
            installSupported: installSupported,
            defaults: defaults,
            now: { [fixedNow] in fixedNow }
        )
    }

    private func makeRelease(_ version: String, hasAsset: Bool = true) -> UpdateRelease {
        let parsed = AppVersion(version)!
        let asset = hasAsset
            ? UpdateAsset(
                name: "FastImageView-v\(version)-macos.zip",
                downloadURL: URL(string: "https://example.com/FastImageView-v\(version)-macos.zip")!,
                digest: nil
            )
            : nil
        return UpdateRelease(
            version: parsed,
            tagName: "v\(version)",
            notes: "更新说明",
            htmlURL: URL(string: "https://example.com/release")!,
            asset: asset
        )
    }

    private func makeDefaults() -> UserDefaults {
        let name = "UpdateCoordinatorTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }
}

private final class FakeFetcher: UpdateReleaseFetching, @unchecked Sendable {
    var result: Result<UpdateRelease?, Error>
    private(set) var callCount = 0

    init(result: Result<UpdateRelease?, Error>) {
        self.result = result
    }

    func latestRelease() async throws -> UpdateRelease? {
        callCount += 1
        return try result.get()
    }
}

private final class FakeDownloader: UpdateDownloading, @unchecked Sendable {
    var error: Error?
    private(set) var destinations: [URL] = []

    init(error: Error? = nil) {
        self.error = error
    }

    func download(_ asset: UpdateAsset, to destination: URL) async throws {
        destinations.append(destination)
        if let error { throw error }
    }
}

private final class FakeInstaller: UpdateInstalling, @unchecked Sendable {
    var prepareError: Error?
    var installError: Error?
    private(set) var installCount = 0
    private(set) var lastPrepared: PreparedUpdate?

    func prepare(zipURL: URL, release: UpdateRelease) async throws -> PreparedUpdate {
        if let prepareError { throw prepareError }
        let directory = zipURL.deletingLastPathComponent()
        return PreparedUpdate(
            appURL: directory.appendingPathComponent("FastImageView.app"),
            workingDirectory: directory,
            destinationURL: URL(fileURLWithPath: "/Applications/FastImageView.app"),
            version: release.version
        )
    }

    func installAndRelaunch(_ prepared: PreparedUpdate) async throws {
        installCount += 1
        lastPrepared = prepared
        if let installError { throw installError }
    }
}
