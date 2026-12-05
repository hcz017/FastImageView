import XCTest
@testable import FastImageViewCore

private final class ScriptedScanner: FolderScanning {
    var result: Result<[ImageFile], Error> = .success([])
    var scanCount = 0
    var scanDelay: TimeInterval = 0

    func scan(folder: URL) throws -> [ImageFile] {
        scanCount += 1
        if scanDelay > 0 {
            Thread.sleep(forTimeInterval: scanDelay)
        }
        return try result.get()
    }
}

private final class RecordingPipeline: PreviewPipeline {
    var generation = 0
    var onGenerationChange: (() -> Void)?
    var resetCount = 0
    var beginFolderURLs: [URL] = []
    var flushCount = 0
    var cancelled: [URL] = []
    var viewerCurrents: [URL] = []
    var viewerPixelSizes: [Int] = []
    var viewerAheads: [[URL]] = []
    var viewerPrefetchSizes: [Int] = []
    var thumbnailRequests: [URL] = []
    var prefetched: [URL] = []
    func reset() { resetCount += 1 }
    func beginFolder(url: URL) {
        beginFolderURLs.append(url)
        reset()
    }
    func flush() { flushCount += 1 }
    func cancel(url: URL) { cancelled.append(url) }
    func requestThumbnail(file: ImageFile) { thumbnailRequests.append(file.url) }
    func cancelQueuedThumbnail(url: URL) {}
    var failedURLs: Set<URL> = []
    func showViewer(current: ImageFile, previous: ImageFile?, next: ImageFile?, maxPixelSize: Int) {
        viewerCurrents.append(current.url)
        viewerPixelSizes.append(maxPixelSize)
    }
    func showViewer(
        current: ImageFile,
        previous: ImageFile?,
        next: ImageFile?,
        ahead: [ImageFile],
        prefetchPixelSize: Int,
        maxPixelSize: Int
    ) {
        viewerCurrents.append(current.url)
        viewerPixelSizes.append(maxPixelSize)
        viewerAheads.append(ahead.map(\.url))
        viewerPrefetchSizes.append(prefetchPixelSize)
    }
    func prefetchThumbnail(file: ImageFile) {
        prefetched.append(file.url)
    }
    func cachedThumbnail(file: ImageFile) -> CGImage? { nil }
    func cachedViewerImage(file: ImageFile) -> CGImage? { nil }
    func didFail(url: URL) -> Bool { failedURLs.contains(url) }
}

private final class ModelTrash: TrashStorage {
    var files: Set<String>
    init(files: Set<String>) { self.files = files }
    func exists(_ url: URL) -> Bool { files.contains(url.path) }
    func trash(at url: URL) throws -> URL {
        guard files.remove(url.path) != nil else { throw CocoaError(.fileNoSuchFile) }
        let dest = URL(fileURLWithPath: "/trash/\(url.lastPathComponent)")
        files.insert(dest.path)
        return dest
    }
    func move(from: URL, to: URL) throws {
        guard files.remove(from.path) != nil else { throw CocoaError(.fileNoSuchFile) }
        files.insert(to.path)
    }
}

@MainActor
final class BrowserModelTests: XCTestCase {
    private func file(_ name: String, format: ImageFormat = .jpeg, modified: Date = .distantPast) -> ImageFile {
        ImageFile(url: URL(fileURLWithPath: "/pics/\(name)"), filename: name, format: format, modificationDate: modified, iCloudState: .notCloud)
    }

    private func model(files: [ImageFile]) -> (BrowserModel, RecordingPipeline, ModelTrash) {
        let scanner = ScriptedScanner()
        scanner.result = .success(files)
        let pipeline = RecordingPipeline()
        let trash = ModelTrash(files: Set(files.map(\.url.path)))
        let model = BrowserModel(scanner: scanner, deletion: DeletionService(storage: trash), previews: pipeline)
        return (model, pipeline, trash)
    }

    func testStaleScanDoesNotReplaceNewerFolder() {
        let scanner = ScriptedScanner()
        let pipeline = RecordingPipeline()
        let model = BrowserModel(scanner: scanner, deletion: DeletionService(storage: ModelTrash(files: [])), previews: pipeline)
        let old = model.beginOpen()
        let newer = model.beginOpen()
        model.acceptScan(generation: old, outcome: .success([file("old.jpg")]))
        XCTAssertNil(model.folderURL)
        model.pendingFolderURL = URL(fileURLWithPath: "/new")
        model.acceptScan(generation: newer, outcome: .success([file("new.jpg")]))
        XCTAssertEqual(model.catalog.files.map(\.filename), ["new.jpg"])
        XCTAssertEqual(model.folderURL, URL(fileURLWithPath: "/new"))
    }

    func testDeleteThenUndoRestoresSelectionInsideFilter() {
        let (model, pipeline, _) = model(files: [file("a.jpg"), file("b.jpg"), file("c.jpg")])
        let generation = model.beginOpen()
        model.pendingFolderURL = URL(fileURLWithPath: "/pics")
        model.acceptScan(generation: generation, outcome: .success([file("a.jpg"), file("b.jpg"), file("c.jpg")]))
        model.deleteSelected()
        XCTAssertEqual(model.catalog.selectedFile?.filename, "b.jpg")
        XCTAssertEqual(pipeline.cancelled.count, 1)
        model.undo()
        XCTAssertEqual(model.catalog.selectedFile?.filename, "a.jpg")
        XCTAssertEqual(model.catalog.files.count, 3)
    }

    func testUndoKeepsSelectionWhenRestoredFileIsFilteredOut() {
        let files = [file("a.jpg"), file("b.nef", format: .nef)]
        let (model, _, _) = model(files: files)
        let generation = model.beginOpen()
        model.pendingFolderURL = URL(fileURLWithPath: "/pics")
        model.acceptScan(generation: generation, outcome: .success(files))
        model.deleteSelected()
        model.toggleFormat(.nef)
        model.undo()
        XCTAssertEqual(model.catalog.selectedFile?.filename, "b.nef")
        XCTAssertTrue(model.catalog.files.contains(where: { $0.filename == "a.jpg" }))
    }

    func testFailedOpenKeepsCurrentFolder() {
        let scanner = ScriptedScanner()
        let model = BrowserModel(scanner: scanner, deletion: DeletionService(storage: ModelTrash(files: [])), previews: RecordingPipeline())
        let first = model.beginOpen()
        model.pendingFolderURL = URL(fileURLWithPath: "/ok")
        model.acceptScan(generation: first, outcome: .success([file("a.jpg")]))
        let second = model.beginOpen()
        model.pendingFolderURL = URL(fileURLWithPath: "/bad")
        model.acceptScan(generation: second, outcome: .failure(CocoaError(.fileReadNoPermission)))
        XCTAssertEqual(model.folderURL, URL(fileURLWithPath: "/ok"))
        XCTAssertEqual(model.catalog.files.map(\.filename), ["a.jpg"])
        XCTAssertNotNil(model.statusMessage)
    }

    func testNotDownloadedSkipsThumbnailQueue() {
        let pending = ImageFile(url: URL(fileURLWithPath: "/pics/c.jpg"), filename: "c.jpg", format: .jpeg, modificationDate: .distantPast, iCloudState: .notDownloaded)
        let (model, pipeline, _) = model(files: [pending])
        model.thumbnailRequest(pending)
        XCTAssertTrue(pipeline.thumbnailRequests.isEmpty)
    }

    func testPrefetchThumbnailsAsksForNearbyRowsAndSkipsCloudFiles() {
        let files = (0..<6).map { file("\($0).jpg") }
        let cloud = ImageFile(
            url: URL(fileURLWithPath: "/pics/cloud.jpg"),
            filename: "cloud.jpg",
            format: .jpeg,
            modificationDate: .distantPast,
            iCloudState: .notDownloaded
        )
        let listed = files + [cloud]
        let (model, pipeline, _) = model(files: listed)
        let generation = model.beginOpen()
        model.pendingFolderURL = URL(fileURLWithPath: "/pics")
        model.acceptScan(generation: generation, outcome: .success(listed))
        pipeline.thumbnailRequests.removeAll()
        pipeline.prefetched.removeAll()
        model.prefetchThumbnails(around: files[2], columns: 2, rows: 1)
        XCTAssertEqual(
            pipeline.prefetched.map(\.lastPathComponent),
            ["0.jpg", "1.jpg", "3.jpg", "4.jpg"]
        )
    }

    func testMissingFileIsRemovedWithoutUndo() {
        let files = [file("a.jpg"), file("b.jpg")]
        let (model, pipeline, _) = model(files: files)
        let generation = model.beginOpen()
        model.pendingFolderURL = URL(fileURLWithPath: "/pics")
        model.acceptScan(generation: generation, outcome: .success(files))
        pipeline.failedURLs.insert(files[0].url)
        model.noteUnavailable(files[0].url)
        XCTAssertEqual(model.catalog.selectedFile?.filename, "b.jpg")
        model.undo()
        XCTAssertEqual(model.catalog.files.map(\.filename), ["b.jpg"])
    }

    func testOpenFileSelectsThatImageInTheViewer() {
        let files = [file("a.jpg"), file("b.jpg")]
        let (model, pipeline, _) = model(files: files)
        let generation = model.beginOpening(
            folder: URL(fileURLWithPath: "/pics"),
            selecting: files[1].url,
            screenLongEdge: 1800
        )
        model.acceptScan(generation: generation, outcome: .success(files))
        XCTAssertEqual(model.mode, .viewer)
        XCTAssertEqual(model.catalog.selectedFile?.filename, "b.jpg")
        XCTAssertEqual(pipeline.viewerCurrents, [files[1].url])
    }

    func testOpenImageFileShowsTheViewerBeforeTheFolderScanReturns() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let opened = root.appendingPathComponent("a.jpg")
        try Data().write(to: opened)
        let scanned = ImageFile(
            url: opened,
            filename: "a.jpg",
            format: .jpeg,
            modificationDate: .distantPast,
            iCloudState: .notCloud
        )

        let scanner = ScriptedScanner()
        scanner.result = .success([scanned])
        let pipeline = RecordingPipeline()
        let model = BrowserModel(
            scanner: scanner,
            deletion: DeletionService(storage: ModelTrash(files: [])),
            previews: pipeline
        )

        model.openImageFile(opened, screenLongEdge: 1800)

        XCTAssertEqual(model.mode, .viewer)
        XCTAssertEqual(model.catalog.selectedFile?.url, opened.standardizedFileURL)
        XCTAssertEqual(model.folderURL?.standardizedFileURL.path, root.standardizedFileURL.path)
        XCTAssertEqual(pipeline.resetCount, 1)
        XCTAssertEqual(pipeline.beginFolderURLs.map(\.standardizedFileURL.path), [root.standardizedFileURL.path])
        XCTAssertEqual(pipeline.viewerCurrents.last, opened.standardizedFileURL)
    }

    func testRefreshRemovesDeletedFileAndFollowsRename() {
        let files = [file("a.jpg"), file("b.jpg")]
        let (model, pipeline, _) = model(files: files)
        let generation = model.beginOpen()
        model.pendingFolderURL = URL(fileURLWithPath: "/pics")
        model.acceptScan(generation: generation, outcome: .success(files))
        model.setKeyword("jpg")
        model.applyFolderListing(
            files,
            identityByName: [
                files[0].filename: "same",
                files[1].filename: "other"
            ]
        )
        let renamed = ImageFile(
            url: URL(fileURLWithPath: "/pics/a-renamed.jpg"),
            filename: "a-renamed.jpg",
            format: .jpeg,
            modificationDate: .distantPast,
            iCloudState: .notCloud
        )
        model.applyFolderListing(
            [renamed, files[1]],
            identityByName: [
                renamed.filename: "same",
                files[1].filename: "other"
            ]
        )
        XCTAssertEqual(model.catalog.keyword, "jpg")
        XCTAssertEqual(model.catalog.selectedFile?.filename, "a-renamed.jpg")
        XCTAssertEqual(pipeline.cancelled, [files[0].url])
    }

    func testScanningFlagFollowsTheLatestGeneration() {
        let (model, _, _) = model(files: [])
        let old = model.beginOpening(folder: URL(fileURLWithPath: "/old"))
        XCTAssertTrue(model.isScanning)
        let new = model.beginOpening(folder: URL(fileURLWithPath: "/new"))
        model.acceptScan(generation: old, outcome: .success([]))
        XCTAssertTrue(model.isScanning)
        model.acceptScan(generation: new, outcome: .success([]))
        XCTAssertFalse(model.isScanning)
        XCTAssertEqual(model.folderURL, URL(fileURLWithPath: "/new"))
    }

    func testListingRevisionOnlyChangesWhenFilesChange() {
        let files = [file("a.jpg"), file("b.jpg")]
        let (model, _, _) = model(files: files)
        let generation = model.beginOpen()
        model.pendingFolderURL = URL(fileURLWithPath: "/pics")
        model.acceptScan(generation: generation, outcome: .success(files))
        let revision = model.listingRevision

        model.applyFolderListing(files, identityByName: [:])
        XCTAssertEqual(model.listingRevision, revision)

        model.applyFolderListing(files + [file("c.jpg")], identityByName: [:])
        XCTAssertEqual(model.listingRevision, revision + 1)
    }

    func testDeletingASelectionTrashesEveryFileAndUndoRestoresThem() {
        let files = [file("a.jpg"), file("b.jpg"), file("c.jpg")]
        let (model, pipeline, trash) = model(files: files)
        let generation = model.beginOpen()
        model.pendingFolderURL = URL(fileURLWithPath: "/pics")
        model.acceptScan(generation: generation, outcome: .success(files))
        model.select(url: files[0].url)
        model.select(url: files[1].url, gesture: .toggle)
        model.deleteSelected()
        XCTAssertEqual(model.catalog.files.map(\.filename), ["c.jpg"])
        XCTAssertEqual(model.catalog.selectedFile?.filename, "c.jpg")
        XCTAssertEqual(Set(pipeline.cancelled.map(\.lastPathComponent)), ["a.jpg", "b.jpg"])
        XCTAssertFalse(trash.exists(files[0].url))
        XCTAssertFalse(trash.exists(files[1].url))
        model.undo()
        XCTAssertEqual(model.catalog.deletionTargets.map(\.filename), ["a.jpg", "b.jpg"])
        XCTAssertEqual(model.catalog.files.count, 3)
    }

    func testLeavingFitRequestsAFullSizeDecode() {
        let files = [file("a.jpg")]
        let (model, pipeline, _) = model(files: files)
        let generation = model.beginOpening(folder: URL(fileURLWithPath: "/pics"), selecting: files[0].url, screenLongEdge: 1800)
        model.acceptScan(generation: generation, outcome: .success(files))
        XCTAssertEqual(pipeline.viewerPixelSizes, [1800])
        model.noteViewerLayout(ViewerLayout(contentWidth: 100, contentHeight: 80, viewportWidth: 200, viewportHeight: 160, fitScale: 0.5))
        model.zoom(by: ZoomMath.step, screenLongEdge: 1800)
        XCTAssertEqual(pipeline.viewerPixelSizes.last, 16384)
        XCTAssertEqual(model.zoom, .multiple(1.25))
    }

    func testDragPanClampsAndFitClearsIt() {
        let (model, _, _) = model(files: [])
        model.noteViewerLayout(ViewerLayout(contentWidth: 400, contentHeight: 200, viewportWidth: 300, viewportHeight: 200, fitScale: 1))
        model.setZoomMultiple(2, screenLongEdge: 1800)
        model.setPan(x: 1000, y: 10)
        XCTAssertEqual(model.pan.x, 50)
        model.setZoomMultiple(1, screenLongEdge: 1800)
        XCTAssertEqual(model.pan, .zero)
        XCTAssertEqual(model.zoom, .fit)
    }

    func testRenderGenerationFollowsPipelineChanges() {
        let (model, pipeline, _) = model(files: [])
        XCTAssertEqual(model.renderGeneration, 0)
        pipeline.generation = 7
        pipeline.onGenerationChange?()
        XCTAssertEqual(model.renderGeneration, 7)
    }

    func testRemoveRecentUpdatesListAndDefaults() {
        let defaults = UserDefaults(suiteName: "BrowserModelRemoveRecentTests")!
        defaults.removePersistentDomain(forName: "BrowserModelRemoveRecentTests")
        let model = BrowserModel(
            scanner: ScriptedScanner(),
            deletion: DeletionService(storage: ModelTrash(files: [])),
            previews: RecordingPipeline(),
            recentDefaults: defaults
        )
        let url = URL(fileURLWithPath: "/pics")
        let generation = model.beginOpen()
        model.pendingFolderURL = url
        model.acceptScan(generation: generation, outcome: .success([]))
        XCTAssertEqual(model.recentFolders.map(\.path), ["/pics"])

        model.removeRecent(url)
        XCTAssertEqual(model.recentFolders, [])
        XCTAssertEqual(defaults.stringArray(forKey: "recentFolderPaths") ?? [], [])
    }

    // MARK: 分级

    private func openedRatedModel(files: [ImageFile], ratings: [String: Int] = [:]) -> (BrowserModel, InMemoryRatingStore) {
        let scanner = ScriptedScanner()
        scanner.result = .success(files)
        let store = InMemoryRatingStore(ratings: ratings)
        let model = BrowserModel(
            scanner: scanner,
            deletion: DeletionService(storage: ModelTrash(files: Set(files.map(\.url.path)))),
            previews: RecordingPipeline(),
            ratingStore: store
        )
        let generation = model.beginOpen()
        model.pendingFolderURL = URL(fileURLWithPath: "/pics")
        model.acceptScan(generation: generation, outcome: .success(files))
        return (model, store)
    }

    func testSetRatingAppliesToSelectionAndRepeatClears() {
        let files = [file("a.jpg"), file("b.jpg"), file("c.jpg")]
        let (model, store) = openedRatedModel(files: files)
        model.select(url: files[0].url)
        model.select(url: files[1].url, gesture: .toggle)

        model.setRating(3)
        XCTAssertEqual(model.rating(for: files[0]), 3)
        XCTAssertEqual(model.rating(for: files[1]), 3)
        XCTAssertNil(model.rating(for: files[2]))
        XCTAssertEqual(store.ratings.count, 2)

        model.setRating(3)
        XCTAssertNil(model.rating(for: files[0]))
        XCTAssertNil(model.rating(for: files[1]))
        XCTAssertTrue(store.ratings.isEmpty)
    }

    func testSetRatingUnifiesMixedLevelsAndClearRating() {
        let files = [file("a.jpg"), file("b.jpg")]
        let ratings = [
            files[0].url.standardizedFileURL.path: 1,
            files[1].url.standardizedFileURL.path: 2
        ]
        let (model, _) = openedRatedModel(files: files, ratings: ratings)
        model.select(url: files[0].url)
        model.select(url: files[1].url, gesture: .toggle)

        model.setRating(4)
        XCTAssertEqual(model.rating(for: files[0]), 4)
        XCTAssertEqual(model.rating(for: files[1]), 4)

        model.clearRating()
        XCTAssertNil(model.rating(for: files[0]))
        XCTAssertNil(model.rating(for: files[1]))
    }

    func testRatingFilterTogglesAndResetsWhenFolderChanges() {
        let files = [file("a.jpg"), file("b.jpg"), file("c.jpg")]
        let ratings = [
            files[0].url.standardizedFileURL.path: 1,
            files[1].url.standardizedFileURL.path: 2
        ]
        let (model, _) = openedRatedModel(files: files, ratings: ratings)

        model.toggleRatingFilter(1)
        XCTAssertEqual(model.catalog.filtered.map(\.filename), ["a.jpg"])
        XCTAssertEqual(model.catalog.selectionID, files[0].url)

        model.toggleUnratedFilter()
        XCTAssertEqual(model.catalog.filtered.map(\.filename), ["a.jpg", "c.jpg"])

        model.clearRatingFilter()
        XCTAssertEqual(model.catalog.filtered.count, 3)

        model.toggleRatingFilter(2)
        let generation = model.beginOpen()
        model.pendingFolderURL = URL(fileURLWithPath: "/other")
        model.acceptScan(generation: generation, outcome: .success([file("d.jpg")]))
        XCTAssertTrue(model.catalog.selectedRatings.isEmpty)
        XCTAssertFalse(model.catalog.includesUnrated)
    }

    func testRatingFilterMovesSelectionOffHiddenFile() {
        let files = [file("a.jpg"), file("b.jpg")]
        let ratings = [
            files[0].url.standardizedFileURL.path: 1,
            files[1].url.standardizedFileURL.path: 2
        ]
        let (model, _) = openedRatedModel(files: files, ratings: ratings)
        model.select(url: files[0].url)

        model.toggleRatingFilter(2)
        XCTAssertEqual(model.catalog.selectedFile?.filename, "b.jpg")
        model.toggleRatingFilter(2)
        XCTAssertEqual(model.catalog.selectedFile?.filename, "b.jpg")
    }

    func testRatingSurvivesTrashAndUndo() {
        let files = [file("a.jpg"), file("b.jpg")]
        let (model, _) = openedRatedModel(
            files: files,
            ratings: [files[0].url.standardizedFileURL.path: 5]
        )
        model.select(url: files[0].url)
        model.deleteSelected()
        XCTAssertNil(model.catalog.files.first(where: { $0.filename == "a.jpg" }))

        model.undo()
        XCTAssertEqual(model.catalog.files.count, 2)
        XCTAssertEqual(model.rating(for: files[0]), 5)
    }

    func testRatingsLoadFromStoreOnInit() {
        let file = self.file("a.jpg")
        let store = InMemoryRatingStore(ratings: [file.url.standardizedFileURL.path: 4])
        let model = BrowserModel(
            scanner: ScriptedScanner(),
            deletion: DeletionService(storage: ModelTrash(files: [])),
            previews: RecordingPipeline(),
            ratingStore: store
        )
        XCTAssertEqual(model.rating(for: file), 4)
    }

    // MARK: 对比

    private func selected(_ model: BrowserModel, files: [ImageFile]) {
        model.select(url: files[0].url)
        for file in files.dropFirst() {
            model.select(url: file.url, gesture: .toggle)
        }
    }

    func testOpenCompareKeepsGridOrderForTwoOrThreeFiles() {
        let files = [file("a.jpg"), file("b.jpg"), file("c.jpg")]
        let (model, _) = openedRatedModel(files: files)
        selected(model, files: [files[2], files[0]])
        XCTAssertTrue(model.openCompare(screenLongEdge: 1800))
        XCTAssertEqual(model.mode, .compare)
        XCTAssertEqual(model.compareFiles.map(\.filename), ["a.jpg", "c.jpg"])

        model.closeCompare()
        selected(model, files: [files[1], files[2], files[0]])
        XCTAssertTrue(model.openCompare(screenLongEdge: 1800))
        XCTAssertEqual(model.compareFiles.map(\.filename), ["a.jpg", "b.jpg", "c.jpg"])
    }

    func testOpenCompareRejectsFewerThanTwoOrMoreThanThree() {
        let files = [file("a.jpg"), file("b.jpg"), file("c.jpg"), file("d.jpg")]
        let (model, _) = openedRatedModel(files: files)

        model.select(url: files[0].url)
        XCTAssertFalse(model.canOpenCompare)
        XCTAssertFalse(model.openCompare(screenLongEdge: 1800))
        XCTAssertEqual(model.mode, .grid)

        selected(model, files: files)
        XCTAssertEqual(model.compareCandidateFiles.count, 4)
        XCTAssertFalse(model.canOpenCompare)
        XCTAssertFalse(model.openCompare(screenLongEdge: 1800))
        XCTAssertEqual(model.mode, .grid)
        XCTAssertTrue(model.compareFiles.isEmpty)
    }

    func testCloseCompareClearsStateAndKeepsSelection() {
        let files = [file("a.jpg"), file("b.jpg")]
        let (model, _) = openedRatedModel(files: files)
        selected(model, files: files)
        XCTAssertTrue(model.openCompare(screenLongEdge: 1800))
        model.setCompareFit(.actual, screenLongEdge: 1800)
        model.closeCompare()

        XCTAssertEqual(model.mode, .grid)
        XCTAssertTrue(model.compareFiles.isEmpty)
        XCTAssertEqual(model.compareZoom, .fit)
        XCTAssertEqual(model.comparePan, .zero)
        XCTAssertEqual(model.catalog.deletionTargets.map(\.filename), ["a.jpg", "b.jpg"])
    }

    func testOpenViewerFromCompareKeepsMultiSelection() {
        let files = [file("a.jpg"), file("b.jpg"), file("c.jpg")]
        let (model, _) = openedRatedModel(files: files)
        selected(model, files: files)
        XCTAssertTrue(model.openCompare(screenLongEdge: 1800))

        model.openViewerFromCompare(url: files[1].url, screenLongEdge: 1800)
        XCTAssertEqual(model.mode, .viewer)
        XCTAssertEqual(model.catalog.selectedFile?.filename, "b.jpg")
        XCTAssertEqual(model.catalog.selectionIDs, Set(files.map(\.url)))
        XCTAssertTrue(model.compareFiles.isEmpty)
        XCTAssertTrue(model.canReturnToCompare)
    }

    func testReturnToCompareRestoresSnapshotAndThenExitsToGrid() {
        let files = [file("a.jpg"), file("b.jpg"), file("c.jpg")]
        let (model, _) = openedRatedModel(files: files)
        selected(model, files: files)
        XCTAssertTrue(model.openCompare(screenLongEdge: 1800))
        model.setCompareZoomMultiple(2, screenLongEdge: 1800)

        model.openViewerFromCompare(url: files[1].url, screenLongEdge: 1800)
        XCTAssertTrue(model.returnToCompare(screenLongEdge: 1800))

        XCTAssertEqual(model.mode, .compare)
        XCTAssertEqual(model.compareFiles.map(\.filename), ["a.jpg", "b.jpg", "c.jpg"])
        XCTAssertEqual(model.compareZoom, .multiple(2))
        XCTAssertFalse(model.canReturnToCompare)

        model.closeCompare()
        XCTAssertEqual(model.mode, .grid)
        XCTAssertEqual(model.catalog.selectionIDs, Set(files.map(\.url)))
    }

    func testViewerOpenedFromGridCannotReturnToCompare() {
        let files = [file("a.jpg"), file("b.jpg")]
        let (model, _) = openedRatedModel(files: files)
        model.select(url: files[0].url)
        model.openViewer(screenLongEdge: 1800)

        XCTAssertFalse(model.canReturnToCompare)
        XCTAssertFalse(model.returnToCompare(screenLongEdge: 1800))
        XCTAssertEqual(model.mode, .viewer)

        model.closeViewer()
        XCTAssertEqual(model.mode, .grid)
        XCTAssertFalse(model.canReturnToCompare)
    }

    func testCloseViewerFromCompareDropsTheSnapshot() {
        let files = [file("a.jpg"), file("b.jpg")]
        let (model, _) = openedRatedModel(files: files)
        selected(model, files: files)
        XCTAssertTrue(model.openCompare(screenLongEdge: 1800))
        model.openViewerFromCompare(url: files[0].url, screenLongEdge: 1800)

        model.closeViewer()
        XCTAssertEqual(model.mode, .grid)
        XCTAssertFalse(model.canReturnToCompare)
    }

    func testCompareFollowsFilteringAndExitsBelowTwo() {
        let files = [file("a.jpg"), file("b.jpg"), file("c.jpg")]
        let (model, _) = openedRatedModel(files: files)
        selected(model, files: files)
        XCTAssertTrue(model.openCompare(screenLongEdge: 1800))

        model.setKeyword("a.jpg")
        // 只剩 1 张，自动退回网格。
        XCTAssertEqual(model.mode, .grid)
        XCTAssertTrue(model.compareFiles.isEmpty)
    }

    func testComparePrunesWhenVisibleFilesDropButKeepsTwo() {
        let files = [file("a.jpg"), file("b.jpg"), file("c.jpg")]
        let (model, _) = openedRatedModel(files: files)
        selected(model, files: files)
        XCTAssertTrue(model.openCompare(screenLongEdge: 1800))

        model.applyFolderListing([files[0], files[1]], identityByName: [:])
        XCTAssertEqual(model.mode, .compare)
        XCTAssertEqual(model.compareFiles.map(\.filename), ["a.jpg", "b.jpg"])
    }

    func testOpeningAnotherFolderClearsCompare() {
        let files = [file("a.jpg"), file("b.jpg")]
        let (model, _) = openedRatedModel(files: files)
        selected(model, files: files)
        XCTAssertTrue(model.openCompare(screenLongEdge: 1800))

        let generation = model.beginOpen()
        model.pendingFolderURL = URL(fileURLWithPath: "/other")
        model.acceptScan(generation: generation, outcome: .success([file("d.jpg")]))
        XCTAssertEqual(model.mode, .grid)
        XCTAssertTrue(model.compareFiles.isEmpty)
    }

    func testCompareZoomSwitchesAndClearsPan() {
        let files = [file("a.jpg"), file("b.jpg")]
        let (model, _) = openedRatedModel(files: files)
        selected(model, files: files)
        XCTAssertTrue(model.openCompare(screenLongEdge: 1800))
        model.noteCompareLayout(
            url: files[0].url,
            layout: ViewerLayout(contentWidth: 4000, contentHeight: 3000, viewportWidth: 1000, viewportHeight: 1000, fitScale: 0.25)
        )
        model.noteCompareLayout(
            url: files[1].url,
            layout: ViewerLayout(contentWidth: 3000, contentHeight: 2000, viewportWidth: 1000, viewportHeight: 1000, fitScale: 0.33)
        )
        model.setComparePan(x: 2000, y: 2000)
        XCTAssertEqual(model.comparePan.x, 1000)
        XCTAssertEqual(model.comparePan.y, 500)

        model.setCompareFit(.actual, screenLongEdge: 1800)
        XCTAssertEqual(model.compareZoom, .actual)
        XCTAssertEqual(model.comparePan, .zero)
        XCTAssertEqual(model.compareZoomLabel, "100%")

        model.setCompareZoomMultiple(1.5, screenLongEdge: 1800)
        XCTAssertEqual(model.compareZoom, .multiple(1.5))

        model.setCompareFit(.fit, screenLongEdge: 1800)
        XCTAssertEqual(model.compareZoom, .fit)
        XCTAssertEqual(model.comparePan, .zero)
    }

    func testComparePinchNeverShrinksBelowFit() {
        let files = [file("a.jpg"), file("b.jpg")]
        let (model, _) = openedRatedModel(files: files)
        selected(model, files: files)
        XCTAssertTrue(model.openCompare(screenLongEdge: 1800))

        model.applyCompareMagnification(-0.5, screenLongEdge: 1800)
        XCTAssertEqual(model.compareZoom, .fit)
        XCTAssertEqual(model.comparePan, .zero)

        model.applyCompareScrollZoom(-40, screenLongEdge: 1800)
        XCTAssertEqual(model.compareZoom, .fit)
    }

    func testComparePinchStaysContinuousJustAboveFit() {
        let files = [file("a.jpg"), file("b.jpg")]
        let (model, _) = openedRatedModel(files: files)
        selected(model, files: files)
        XCTAssertTrue(model.openCompare(screenLongEdge: 1800))

        model.applyCompareMagnification(0.01, screenLongEdge: 1800)
        XCTAssertEqual(model.compareZoom, .multiple(1.01))
        XCTAssertEqual(model.compareZoomLabel, "101%")
    }

    func testComparePinchOutFromMultipleStopsAtFit() {
        let files = [file("a.jpg"), file("b.jpg")]
        let (model, _) = openedRatedModel(files: files)
        selected(model, files: files)
        XCTAssertTrue(model.openCompare(screenLongEdge: 1800))
        model.setCompareZoomMultiple(1.2, screenLongEdge: 1800)

        model.applyCompareMagnification(-0.5, screenLongEdge: 1800)
        XCTAssertEqual(model.compareZoom, .fit)
        XCTAssertEqual(model.comparePan, .zero)
    }

    func testComparePinchFromActualWaitsForLayoutsThenZooms() {
        let files = [file("a.jpg"), file("b.jpg")]
        let (model, _) = openedRatedModel(files: files)
        selected(model, files: files)
        XCTAssertTrue(model.openCompare(screenLongEdge: 1800))
        model.setCompareFit(.actual, screenLongEdge: 1800)

        // 布局尚未发布时不能把 100% 误判成 1 倍，否则会先缩回「适合」。
        model.applyCompareMagnification(0.25, screenLongEdge: 1800)
        XCTAssertEqual(model.compareZoom, .actual)

        model.noteCompareLayout(
            url: files[0].url,
            layout: ViewerLayout(contentWidth: 4000, contentHeight: 3000, viewportWidth: 1000, viewportHeight: 1000, fitScale: 0.25)
        )
        model.noteCompareLayout(
            url: files[1].url,
            layout: ViewerLayout(contentWidth: 3000, contentHeight: 2000, viewportWidth: 1000, viewportHeight: 1000, fitScale: 0.33)
        )
        model.applyCompareMagnification(0.25, screenLongEdge: 1800)
        XCTAssertEqual(model.compareZoom, .multiple(5))
    }

    func testCompareRatingTargetsAreEmpty() {
        let files = [file("a.jpg"), file("b.jpg")]
        let (model, _) = openedRatedModel(files: files)
        selected(model, files: files)
        XCTAssertTrue(model.openCompare(screenLongEdge: 1800))
        XCTAssertTrue(model.ratingTargets.isEmpty)
        model.setRating(3)
        XCTAssertNil(model.rating(for: files[0]))
    }

    func testFolderOpenPrefetchesCaptureDatesWhileSortedByFilename() async throws {
        let local = file("a.jpg")
        let loader = FlagCaptureDates()
        let model = BrowserModel(
            scanner: ScriptedScanner(),
            deletion: DeletionService(storage: ModelTrash(files: [])),
            previews: RecordingPipeline(),
            captureDateLoader: loader
        )
        let generation = model.beginOpen()
        model.pendingFolderURL = URL(fileURLWithPath: "/pics")
        model.acceptScan(generation: generation, outcome: .success([local]))

        XCTAssertEqual(model.catalog.sort, .filename)
        XCTAssertFalse(loader.saw(local.url), "非拍摄时间排序不应在首屏同步读取 EXIF")
        let deadline = Date().addingTimeInterval(3)
        while !loader.saw(local.url) {
            if Date() >= deadline {
                XCTFail("按文件名浏览时没有预读拍摄时间")
                return
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    func testAcceptScanUsesPrecomputedRatingsWithoutTouchingFileSystem() {
        let rated = file("a.jpg")
        let model = BrowserModel(
            scanner: ScriptedScanner(),
            deletion: DeletionService(storage: ModelTrash(files: [])),
            previews: RecordingPipeline()
        )
        let generation = model.beginOpen()
        model.pendingFolderURL = URL(fileURLWithPath: "/pics")
        model.acceptScan(
            generation: generation,
            outcome: .success([rated]),
            ratingsMap: [rated.url: 5]
        )
        XCTAssertEqual(model.catalog.ratings[rated.url], 5)
    }

    func testCachedCaptureDatesSortWithoutReadingFiles() async throws {
        let older = file("a.jpg", modified: Date(timeIntervalSince1970: 10))
        let newer = file("b.jpg", modified: Date(timeIntervalSince1970: 20))
        let store = MemoryCaptureDateStore()
        store.remember([
            CaptureDateFact(path: older.url.path, modified: older.modificationDate, capturedAt: Date(timeIntervalSince1970: 200)),
            CaptureDateFact(path: newer.url.path, modified: newer.modificationDate, capturedAt: Date(timeIntervalSince1970: 100))
        ])
        let loader = FlagCaptureDates()
        let model = BrowserModel(
            scanner: ScriptedScanner(),
            deletion: DeletionService(storage: ModelTrash(files: [])),
            previews: RecordingPipeline(),
            captureDateLoader: loader,
            captureDateStore: store
        )
        let generation = model.beginOpen()
        model.pendingFolderURL = URL(fileURLWithPath: "/pics")
        model.acceptScan(generation: generation, outcome: .success([older, newer]))
        model.setSort(.captureTime)

        let deadline = Date().addingTimeInterval(3)
        while model.catalog.files.map(\.filename) != ["b.jpg", "a.jpg"] {
            if Date() >= deadline {
                XCTFail("缓存中的拍摄时间没有用于排序")
                return
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertFalse(loader.saw(older.url))
        XCTAssertFalse(loader.saw(newer.url))
    }

    func testMissingCaptureDateIsRemembered() async throws {
        let image = file("a.jpg")
        let store = MemoryCaptureDateStore()
        let loader = FlagCaptureDates()
        let model = BrowserModel(
            scanner: ScriptedScanner(),
            deletion: DeletionService(storage: ModelTrash(files: [])),
            previews: RecordingPipeline(),
            captureDateLoader: loader,
            captureDateStore: store
        )
        let generation = model.beginOpen()
        model.pendingFolderURL = URL(fileURLWithPath: "/pics")
        model.acceptScan(generation: generation, outcome: .success([image]))

        let deadline = Date().addingTimeInterval(3)
        while store.knowledge(path: image.url.path, modified: image.modificationDate) != .known(nil) {
            if Date() >= deadline {
                XCTFail("没有拍摄时间的文件没有记入缓存")
                return
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }

        let loader2 = FlagCaptureDates()
        let model2 = BrowserModel(
            scanner: ScriptedScanner(),
            deletion: DeletionService(storage: ModelTrash(files: [])),
            previews: RecordingPipeline(),
            captureDateLoader: loader2,
            captureDateStore: store
        )
        let generation2 = model2.beginOpen()
        model2.pendingFolderURL = URL(fileURLWithPath: "/pics")
        model2.acceptScan(generation: generation2, outcome: .success([image]))
        XCTAssertFalse(loader2.saw(image.url))
    }

    func testChangedModificationDateReadsCaptureDateAgain() async throws {
        let updated = file("a.jpg", modified: Date(timeIntervalSince1970: 11))
        let store = MemoryCaptureDateStore()
        store.remember([
            CaptureDateFact(
                path: updated.url.path,
                modified: Date(timeIntervalSince1970: 10),
                capturedAt: Date(timeIntervalSince1970: 1)
            )
        ])
        let loader = FlagCaptureDates()
        let model = BrowserModel(
            scanner: ScriptedScanner(),
            deletion: DeletionService(storage: ModelTrash(files: [])),
            previews: RecordingPipeline(),
            captureDateLoader: loader,
            captureDateStore: store
        )
        let generation = model.beginOpen()
        model.pendingFolderURL = URL(fileURLWithPath: "/pics")
        model.acceptScan(generation: generation, outcome: .success([updated]))

        let deadline = Date().addingTimeInterval(3)
        while !loader.saw(updated.url) {
            if Date() >= deadline {
                XCTFail("修改时间变了却没有重新读取拍摄时间")
                return
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    func testCaptureTimeSortUsesLoadedDates() async throws {
        let a = file("a.jpg")
        let b = file("b.jpg")
        let loader = FixedCaptureDates(dates: [
            a.url: Date(timeIntervalSince1970: 20),
            b.url: Date(timeIntervalSince1970: 10)
        ])
        let model = BrowserModel(
            scanner: ScriptedScanner(),
            deletion: DeletionService(storage: ModelTrash(files: [])),
            previews: RecordingPipeline(),
            captureDateLoader: loader
        )
        let generation = model.beginOpen()
        model.pendingFolderURL = URL(fileURLWithPath: "/pics")
        model.acceptScan(generation: generation, outcome: .success([a, b]))
        model.setSort(.captureTime)
        let deadline = Date().addingTimeInterval(3)
        while model.catalog.files.map(\.filename) != ["b.jpg", "a.jpg"] {
            if Date() >= deadline {
                XCTFail("排序没有按拍摄时间更新")
                return
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(model.catalog.selectionID, a.url)
    }

    func testCaptureTimeSortSkipsFilesStillInICloud() async throws {
        let local = file("a.jpg")
        let cloud = ImageFile(
            url: URL(fileURLWithPath: "/pics/b.jpg"),
            filename: "b.jpg",
            format: .jpeg,
            modificationDate: .distantPast,
            iCloudState: .notDownloaded
        )
        let loader = FlagCaptureDates()
        let model = BrowserModel(
            scanner: ScriptedScanner(),
            deletion: DeletionService(storage: ModelTrash(files: [])),
            previews: RecordingPipeline(),
            captureDateLoader: loader
        )
        let generation = model.beginOpen()
        model.pendingFolderURL = URL(fileURLWithPath: "/pics")
        model.acceptScan(generation: generation, outcome: .success([local, cloud]))
        model.setSort(.captureTime)
        let deadline = Date().addingTimeInterval(3)
        while !loader.saw(local.url) {
            if Date() >= deadline {
                XCTFail("没有读取本地图片的拍摄时间")
                return
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertFalse(loader.saw(cloud.url))
    }

    func testViewerPrefetchesAheadInBrowsingDirection() {
        let files = (0..<8).map { file("\($0).jpg") }
        let (model, pipeline, _) = model(files: files)
        let generation = model.beginOpening(
            folder: URL(fileURLWithPath: "/pics"),
            selecting: files[4].url,
            screenLongEdge: 1800
        )
        model.acceptScan(generation: generation, outcome: .success(files))

        XCTAssertEqual(pipeline.viewerAheads.last, [files[5].url, files[6].url, files[7].url])
        model.moveSelection(by: 1, screenLongEdge: 1800)
        XCTAssertEqual(pipeline.viewerAheads.last, [files[6].url, files[7].url])
        model.moveSelection(by: -1, screenLongEdge: 1800)
        XCTAssertEqual(pipeline.viewerAheads.last, [files[3].url, files[2].url, files[1].url])
        XCTAssertEqual(pipeline.viewerPrefetchSizes.last, 1800)
    }

    func testActualZoomPrefetchesNeighboursAtScreenSize() {
        let files = (0..<4).map { file("\($0).jpg") }
        let (model, pipeline, _) = model(files: files)
        let generation = model.beginOpening(
            folder: URL(fileURLWithPath: "/pics"),
            selecting: files[0].url,
            screenLongEdge: 5120
        )
        model.acceptScan(generation: generation, outcome: .success(files))
        XCTAssertEqual(pipeline.viewerPixelSizes.last, PreviewMaxPixel.fitCap)
        XCTAssertEqual(pipeline.viewerPrefetchSizes.last, PreviewMaxPixel.fitCap)

        model.setFit(.actual, screenLongEdge: 5120)
        XCTAssertEqual(pipeline.viewerPixelSizes.last, PreviewMaxPixel.rawActualCap)
        XCTAssertEqual(pipeline.viewerPrefetchSizes.last, PreviewMaxPixel.fitCap)
    }

    func testOpenFolderWarmsEveryVisibleThumbnailInOrder() async throws {
        let files = (0..<12).map { file("\($0).jpg") }
        let (model, pipeline, _) = model(files: files)
        let generation = model.beginOpen()
        model.pendingFolderURL = URL(fileURLWithPath: "/pics")
        model.acceptScan(generation: generation, outcome: .success(files))

        let deadline = Date().addingTimeInterval(3)
        while pipeline.prefetched.count < files.count {
            if Date() >= deadline {
                XCTFail("后台没有预热全部缩略图")
                return
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(pipeline.prefetched, files.map(\.url))
    }

    func testReopeningAFolderShowsTheCachedListingImmediately() async throws {
        let files = [file("a.jpg"), file("b.jpg")]
        let scanner = ScriptedScanner()
        scanner.result = .success(files)
        scanner.scanDelay = 0.3
        let model = BrowserModel(
            scanner: scanner,
            deletion: DeletionService(storage: ModelTrash(files: [])),
            previews: RecordingPipeline()
        )
        let folder = URL(fileURLWithPath: "/pics")

        model.open(folder: folder)
        let deadline = Date().addingTimeInterval(3)
        while model.isScanning {
            if Date() >= deadline {
                XCTFail("第一次扫描没有完成")
                return
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(model.catalog.files.count, 2)

        model.open(folder: folder)
        // 缓存列表同步铺开，不等扫描的 300ms。
        XCTAssertEqual(model.catalog.files.map(\.filename), ["a.jpg", "b.jpg"])
        XCTAssertFalse(model.isScanning)
    }

    func testReopeningAFolderPicksUpChangesInTheBackground() async throws {
        let first = file("a.jpg")
        let second = file("b.jpg")
        let scanner = ScriptedScanner()
        scanner.result = .success([first])
        let model = BrowserModel(
            scanner: scanner,
            deletion: DeletionService(storage: ModelTrash(files: [])),
            previews: RecordingPipeline()
        )
        let folder = URL(fileURLWithPath: "/pics")

        model.open(folder: folder)
        let deadline = Date().addingTimeInterval(3)
        while model.isScanning {
            if Date() >= deadline {
                XCTFail("第一次扫描没有完成")
                return
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(model.catalog.files.count, 1)

        scanner.result = .success([first, second])
        model.open(folder: folder)
        XCTAssertEqual(model.catalog.files.count, 1, "先用缓存铺开")
        while model.catalog.files.count < 2 {
            if Date() >= deadline {
                XCTFail("后台扫描结果没有合并进来")
                return
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(model.catalog.files.map(\.filename), ["a.jpg", "b.jpg"])
    }

    func testAcceptScanSwitchesFolderThroughBeginFolder() {
        let files = [file("a.jpg")]
        let (model, pipeline, _) = model(files: files)
        let generation = model.beginOpen()
        model.pendingFolderURL = URL(fileURLWithPath: "/pics")
        model.acceptScan(generation: generation, outcome: .success(files))
        XCTAssertEqual(pipeline.beginFolderURLs.map(\.path), ["/pics"])
    }

    func testAcceptScanUsesProvidedIdentityForRename() {
        let original = file("a.jpg")
        let (model, _, _) = model(files: [original])
        let generation = model.beginOpen()
        model.pendingFolderURL = URL(fileURLWithPath: "/pics")
        model.acceptScan(
            generation: generation,
            outcome: .success([original]),
            identityByName: [original.filename: "token"]
        )
        let renamed = ImageFile(
            url: URL(fileURLWithPath: "/pics/a-renamed.jpg"),
            filename: "a-renamed.jpg",
            format: .jpeg,
            modificationDate: .distantPast,
            iCloudState: .notCloud
        )
        model.applyFolderListing([renamed], identityByName: [renamed.filename: "token"])
        XCTAssertEqual(model.catalog.selectedFile?.filename, "a-renamed.jpg")
    }

    func testFolderListingAppliesBackgroundRatingsMap() {
        let files = [file("a.jpg"), file("b.jpg")]
        let (model, _, _) = model(files: files)
        let generation = model.beginOpen()
        model.pendingFolderURL = URL(fileURLWithPath: "/pics")
        model.acceptScan(generation: generation, outcome: .success(files))

        model.applyFolderListing(
            files + [file("c.jpg")],
            identityByName: [:],
            ratingsMap: [files[0].url: 4],
            ratingsRevision: 0
        )
        XCTAssertEqual(model.catalog.ratings[files[0].url], 4)
        XCTAssertNil(model.catalog.ratings[files[1].url])
    }

    func testMovingSelectionDoesNotReadMetadataSynchronously() async throws {
        let reader = SlowMetadataReader()
        let cache = ImageMetadataCache(reader: reader)
        let files = (0..<5).map { file("\($0).jpg") }
        let scanner = ScriptedScanner()
        scanner.result = .success(files)
        let pipeline = RecordingPipeline()
        let model = BrowserModel(
            scanner: scanner,
            deletion: DeletionService(storage: ModelTrash(files: Set(files.map(\.url.path)))),
            previews: pipeline,
            metadataCache: cache
        )
        let generation = model.beginOpen()
        model.pendingFolderURL = URL(fileURLWithPath: "/pics")
        model.acceptScan(generation: generation, outcome: .success(files))
        model.openViewer(screenLongEdge: 1800)
        for _ in 0..<4 {
            model.moveSelection(by: 1, screenLongEdge: 1800)
        }

        XCTAssertEqual(reader.readCount, 0, "切图路径不应同步读图片头")

        let deadline = Date().addingTimeInterval(3)
        while model.viewerSourceSize == nil {
            if Date() >= deadline {
                XCTFail("后台没有补读图片尺寸")
                return
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(model.viewerSourceSize, ImagePixelSize(width: 6000, height: 4000))
    }

    func testFlushCachesFlushesPipelineAndCaptureDateStore() {
        let captureDates = RecordingCaptureDateStore()
        let pipeline = RecordingPipeline()
        let model = BrowserModel(
            scanner: ScriptedScanner(),
            deletion: DeletionService(storage: ModelTrash(files: [])),
            previews: pipeline,
            captureDateStore: captureDates
        )
        model.flushCaches()
        XCTAssertEqual(pipeline.flushCount, 1)
        XCTAssertEqual(captureDates.flushCount, 1)
    }

    func testSortPreferenceIsRemembered() {
        let suite = "FastImageView.sort.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let scanner = ScriptedScanner()
        let model = BrowserModel(
            scanner: scanner,
            deletion: DeletionService(storage: ModelTrash(files: [])),
            previews: RecordingPipeline(),
            recentDefaults: defaults,
            captureDateLoader: FixedCaptureDates(dates: [:])
        )
        model.setSort(.captureTime)
        let restored = BrowserModel(
            scanner: scanner,
            deletion: DeletionService(storage: ModelTrash(files: [])),
            previews: RecordingPipeline(),
            recentDefaults: defaults,
            captureDateLoader: FixedCaptureDates(dates: [:])
        )
        XCTAssertEqual(restored.catalog.sort, .captureTime)
        XCTAssertEqual(restored.catalog.sortDirection, .ascending)

        model.setSortDirection(.descending)
        let reversed = BrowserModel(
            scanner: scanner,
            deletion: DeletionService(storage: ModelTrash(files: [])),
            previews: RecordingPipeline(),
            recentDefaults: defaults,
            captureDateLoader: FixedCaptureDates(dates: [:])
        )
        XCTAssertEqual(reversed.catalog.sort, .captureTime)
        XCTAssertEqual(reversed.catalog.sortDirection, .descending)
    }

    // MARK: 会话恢复

    private func sessionModel(
        scanner: ScriptedScanner,
        store: InMemorySessionStore,
        files: [ImageFile] = []
    ) -> BrowserModel {
        BrowserModel(
            scanner: scanner,
            deletion: DeletionService(storage: ModelTrash(files: Set(files.map(\.url.path)))),
            previews: RecordingPipeline(),
            sessionStore: store
        )
    }

    func testSaveSessionRecordsFolderViewerAndHome() {
        let files = [file("a.jpg"), file("b.jpg")]
        let scanner = ScriptedScanner()
        scanner.result = .success(files)
        let store = InMemorySessionStore()
        let model = sessionModel(scanner: scanner, store: store, files: files)

        model.pendingFolderURL = URL(fileURLWithPath: "/pics")
        model.acceptScan(generation: model.beginOpen(), outcome: .success(files))
        XCTAssertEqual(store.load(), BrowserSession(folderPath: "/pics"))

        model.openViewer(screenLongEdge: 1000)
        XCTAssertEqual(store.load()?.viewerPath, "/pics/a.jpg")

        model.moveSelection(by: 1, screenLongEdge: 1000)
        XCTAssertEqual(store.load()?.viewerPath, "/pics/b.jpg")

        model.returnHome()
        XCTAssertEqual(model.mode, .noFolder)
        XCTAssertNil(model.folderURL)
        XCTAssertTrue(model.catalog.files.isEmpty)
        XCTAssertTrue(model.recentFolders.contains(URL(fileURLWithPath: "/pics")))
        XCTAssertNil(store.load())

        // 已经在首页时再调用不产生副作用。
        model.returnHome()
        XCTAssertEqual(model.mode, .noFolder)
        XCTAssertNil(store.load())
    }

    func testReturnHomeClosesFolderFromViewerAndCompare() {
        let files = [file("a.jpg"), file("b.jpg")]
        let scanner = ScriptedScanner()
        scanner.result = .success(files)
        let model = sessionModel(scanner: scanner, store: InMemorySessionStore(), files: files)
        model.pendingFolderURL = URL(fileURLWithPath: "/pics")
        model.acceptScan(generation: model.beginOpen(), outcome: .success(files))

        model.openViewer(screenLongEdge: 1000)
        XCTAssertEqual(model.mode, .viewer)
        model.returnHome()
        XCTAssertEqual(model.mode, .noFolder)
        XCTAssertNil(model.folderURL)

        // 重新打开同一文件夹，再从对比回到首页。
        model.pendingFolderURL = URL(fileURLWithPath: "/pics")
        model.acceptScan(generation: model.beginOpen(), outcome: .success(files))
        model.select(url: files[0].url)
        model.select(url: files[1].url, gesture: .toggle)
        XCTAssertTrue(model.openCompare(screenLongEdge: 1000))
        XCTAssertEqual(model.mode, .compare)
        model.returnHome()
        XCTAssertEqual(model.mode, .noFolder)
        XCTAssertNil(model.folderURL)
    }

    func testReturnHomeFromGridClosesFolder() {
        let files = [file("a.jpg")]
        let scanner = ScriptedScanner()
        scanner.result = .success(files)
        let store = InMemorySessionStore()
        let model = sessionModel(scanner: scanner, store: store, files: files)
        model.pendingFolderURL = URL(fileURLWithPath: "/pics")
        model.acceptScan(generation: model.beginOpen(), outcome: .success(files))
        XCTAssertEqual(model.mode, .grid)

        model.returnHome()

        XCTAssertEqual(model.mode, .noFolder)
        XCTAssertNil(model.folderURL)
        XCTAssertNil(model.openError)
        XCTAssertTrue(model.catalog.files.isEmpty)
        XCTAssertNil(store.load())
    }

    func testRestoreLastSessionReopensFolderAndViewer() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("FastImageViewRestore-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let viewer = folder.appendingPathComponent("a.jpg")
        let files = [
            ImageFile(url: viewer, filename: "a.jpg", format: .jpeg, modificationDate: .distantPast, iCloudState: .notCloud)
        ]
        let scanner = ScriptedScanner()
        scanner.result = .success(files)
        let store = InMemorySessionStore(session: BrowserSession(folder: folder, viewer: viewer))
        let model = sessionModel(scanner: scanner, store: store, files: files)

        model.restoreLastSession(screenLongEdge: 1200)

        XCTAssertEqual(model.pendingFolderURL, folder)
        XCTAssertEqual(model.pendingSelectionURL, viewer)
        XCTAssertTrue(model.isScanning)

        // restore 启动的后台扫描可能晚到，用新 generation 手动收尾，结果确定。
        let generation = model.beginOpening(folder: folder, selecting: viewer, screenLongEdge: 1200)
        model.acceptScan(generation: generation, outcome: .success(files))

        XCTAssertEqual(model.folderURL, folder)
        XCTAssertEqual(model.mode, .viewer)
        XCTAssertEqual(model.catalog.selectedFile?.url, viewer)
        XCTAssertEqual(store.load()?.viewerPath, viewer.standardizedFileURL.path)
    }

    func testRestoreLastSessionClearsMissingFolder() {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("FastImageViewMissing-\(UUID().uuidString)", isDirectory: true)
        let store = InMemorySessionStore(session: BrowserSession(folderPath: missing.path))
        let model = sessionModel(scanner: ScriptedScanner(), store: store)

        model.restoreLastSession(screenLongEdge: 1000)

        XCTAssertNil(model.pendingFolderURL)
        XCTAssertNil(store.load())
        XCTAssertEqual(model.mode, .noFolder)
    }
}

private struct FixedCaptureDates: CaptureDateLoading {
    var dates: [URL: Date]

    func captureDates(for urls: [URL]) -> [CaptureDateRead] {
        urls.map { CaptureDateRead(url: $0, capturedAt: dates[$0]) }
    }
}

private final class FlagCaptureDates: CaptureDateLoading, @unchecked Sendable {
    private let lock = NSLock()
    private var requested = Set<URL>()

    func captureDates(for urls: [URL]) -> [CaptureDateRead] {
        lock.lock()
        requested.formUnion(urls)
        lock.unlock()
        return urls.map { CaptureDateRead(url: $0, capturedAt: nil) }
    }

    func saw(_ url: URL) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return requested.contains(url)
    }
}

private final class SlowMetadataReader: ImageMetadataReading, @unchecked Sendable {
    private let lock = NSLock()
    private var reads = 0

    func pixelSize(url: URL) -> ImagePixelSize? {
        Thread.sleep(forTimeInterval: 0.05)
        lock.lock()
        defer { lock.unlock() }
        reads += 1
        return ImagePixelSize(width: 6000, height: 4000)
    }

    var readCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return reads
    }
}

private final class RecordingCaptureDateStore: CaptureDateStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var flushes = 0

    func knowledge(path: String, modified: Date) -> CaptureDateKnowledge { .unknown }
    func remember(_ facts: [CaptureDateFact]) {}

    func flush() {
        lock.lock()
        flushes += 1
        lock.unlock()
    }

    var flushCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return flushes
    }
}
