import CoreGraphics
import ImageIO
import XCTest
@testable import FastImageViewCore

final class PreviewPipelineTests: XCTestCase {
    func testJPEGAndPNGProduceThumbnailsWithinCap() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
        let decoder = ImageIOThumbnailDecoder()
        for name in ["sample.jpg", "sample.png"] {
            let url = root.appendingPathComponent(name)
            let image = try XCTUnwrap(decoder.thumbnail(url: url, maxPixelSize: 400))
            XCTAssertLessThanOrEqual(max(image.width, image.height), 400)
        }
    }

    func testNEFFixtureIsOptional() throws {
        guard let path = ProcessInfo.processInfo.environment["FASTIMAGEVIEW_NEF_FIXTURE"] else {
            throw XCTSkip("FASTIMAGEVIEW_NEF_FIXTURE 未设置")
        }
        let url = URL(fileURLWithPath: path)
        let decoder = ImageIOThumbnailDecoder()
        let fit = try XCTUnwrap(decoder.thumbnail(url: url, maxPixelSize: 900, isRaw: true))
        let zoomed = try XCTUnwrap(decoder.thumbnail(url: url, maxPixelSize: 16384, isRaw: true))
        XCTAssertLessThanOrEqual(max(zoomed.width, zoomed.height), 16384)
        // RAW 必须始终走内嵌预览，否则 ImageIO 会按请求尺寸切换渲染路径，缩放时颜色跳变。
        XCTAssertEqual(fit.colorSpace?.name as String?, zoomed.colorSpace?.name as String?)
        XCTAssertEqual(fit.bitsPerComponent, zoomed.bitsPerComponent)
    }

    func testStaleEpochDropsThumbnail() {
        let url = URL(fileURLWithPath: "/tmp/thumb.jpg")
        let decision = PreviewDecodeWriteDecision.decide(
            jobEpoch: 1,
            currentEpoch: 2,
            priority: .thumbnail,
            url: url,
            maxPixelSize: 400,
            wantedViewerPixels: [:]
        )
        XCTAssertFalse(decision.shouldWrite)
    }

    func testStaleEpochDropsViewerImage() {
        let url = URL(fileURLWithPath: "/tmp/viewer.jpg")
        let decision = PreviewDecodeWriteDecision.decide(
            jobEpoch: 0,
            currentEpoch: 1,
            priority: .current,
            url: url,
            maxPixelSize: 1800,
            wantedViewerPixels: [url: 1800]
        )
        XCTAssertFalse(decision.shouldWrite)
    }

    func testCurrentEpochAllowsThumbnail() {
        let url = URL(fileURLWithPath: "/tmp/thumb.jpg")
        let decision = PreviewDecodeWriteDecision.decide(
            jobEpoch: 3,
            currentEpoch: 3,
            priority: .thumbnail,
            url: url,
            maxPixelSize: 400,
            wantedViewerPixels: [:]
        )
        XCTAssertTrue(decision.shouldWrite)
    }

    func testCurrentEpochDropsViewerURLNotInWantedSet() {
        let url = URL(fileURLWithPath: "/tmp/old.jpg")
        let wanted = [URL(fileURLWithPath: "/tmp/current.jpg"): 1800]
        let decision = PreviewDecodeWriteDecision.decide(
            jobEpoch: 5,
            currentEpoch: 5,
            priority: .prefetch,
            url: url,
            maxPixelSize: 1800,
            wantedViewerPixels: wanted
        )
        XCTAssertFalse(decision.shouldWrite)
    }

    func testCurrentEpochAllowsViewerURLThatIsWanted() {
        let url = URL(fileURLWithPath: "/tmp/current.jpg")
        let decision = PreviewDecodeWriteDecision.decide(
            jobEpoch: 5,
            currentEpoch: 5,
            priority: .current,
            url: url,
            maxPixelSize: 1800,
            wantedViewerPixels: [url: 1800]
        )
        XCTAssertTrue(decision.shouldWrite)
    }

    func testViewerKeepsExistingSizeWhileLargerDecodeRuns() async throws {
        let picture = try makeLargeJPEG(width: 2000, height: 1500)
        let file = imageFile(picture)
        let pipeline = await LivePreviewPipeline()

        await pipeline.showViewer(current: file, previous: nil, next: nil, maxPixelSize: 800)
        try await waitUntil { await pipeline.cachedViewerImage(file: file) != nil }
        let firstSize = await pipeline.viewerPixelSize(for: picture)
        XCTAssertEqual(firstSize, 800)

        // 目标尺寸变大（适合 -> 100%），旧尺寸先继续显示，不能瞬间变灰。
        await pipeline.showViewer(current: file, previous: nil, next: nil, maxPixelSize: 1600)
        let fallback = await pipeline.cachedViewerImage(file: file)
        XCTAssertNotNil(fallback)
        let stillShowing = await pipeline.viewerPixelSize(for: picture)
        XCTAssertEqual(stillShowing, 800)

        try await waitUntil { await pipeline.viewerPixelSize(for: picture) == 1600 }
        let upgraded = await pipeline.cachedViewerImage(file: file)
        XCTAssertNotNil(upgraded)
    }

    func testViewerPrefetchDoesNotBumpGeneration() async throws {
        let first = try makeLargeJPEG(width: 2000, height: 1500)
        let second = try makeLargeJPEG(width: 2000, height: 1500)
        let pipeline = await LivePreviewPipeline()
        let current = imageFile(first)
        let ahead = imageFile(second)

        await pipeline.showViewer(
            current: current,
            previous: nil,
            next: nil,
            ahead: [ahead],
            prefetchPixelSize: 600,
            maxPixelSize: 600
        )
        try await waitUntil { await pipeline.cachedViewerImage(file: current) != nil }
        try await Task.sleep(nanoseconds: 50_000_000)
        let afterCurrent = await pipeline.generation

        try await waitUntil { await pipeline.viewerPixelSize(for: second) == 600 }
        try await Task.sleep(nanoseconds: 50_000_000)
        let afterAhead = await pipeline.generation
        XCTAssertEqual(afterAhead, afterCurrent, "预取完成不应推进整屏重绘")
    }

    func testBeginFolderKeepsThumbnailsAndDropsViewers() async throws {
        let picture = try copiedFixture()
        let file = imageFile(picture)
        let pipeline = await LivePreviewPipeline()

        await pipeline.requestThumbnail(file: file)
        try await waitUntil { await pipeline.cachedThumbnail(file: file) != nil }
        await pipeline.showViewer(current: file, previous: nil, next: nil, maxPixelSize: 1200)
        try await waitUntil { await pipeline.cachedViewerImage(file: file) != nil }

        await pipeline.beginFolder(url: picture.deletingLastPathComponent())

        let thumbnail = await pipeline.cachedThumbnail(file: file)
        let viewer = await pipeline.cachedViewerImage(file: file)
        XCTAssertNotNil(thumbnail)
        XCTAssertNil(viewer)
    }

    func testBeginFolderAllowsRequeueAndLeavesCountersNonNegative() async throws {
        let picture = try copiedFixture()
        let file = imageFile(picture)
        let pipeline = await LivePreviewPipeline()

        await pipeline.requestThumbnail(file: file)
        await pipeline.beginFolder(url: picture.deletingLastPathComponent())
        await pipeline.requestThumbnail(file: file)

        try await waitUntil { await pipeline.cachedThumbnail(file: file) != nil }
        try await waitUntil { await pipeline.runningJobCounts.thumbnails == 0 }
        let running = await pipeline.runningJobCounts
        XCTAssertEqual(running.thumbnails, 0)
        XCTAssertEqual(running.totalViewers, 0)
    }

    func testRepeatedShowViewerKeepsOnlyOneRunningJob() async throws {
        let picture = try copiedFixture()
        let file = imageFile(picture)
        let pipeline = await LivePreviewPipeline()

        await pipeline.showViewer(current: file, previous: nil, next: nil, maxPixelSize: 1200)
        await pipeline.showViewer(current: file, previous: nil, next: nil, maxPixelSize: 1200)
        let running = await pipeline.runningJobCounts
        XCTAssertLessThanOrEqual(running.currentViewers, 1)

        try await waitUntil { await pipeline.cachedViewerImage(file: file) != nil }
    }

    func testOldViewerSizeDoesNotOverwriteTheNewerRequest() {
        let url = URL(fileURLWithPath: "/tmp/current.jpg")
        let decision = PreviewDecodeWriteDecision.decide(
            jobEpoch: 5,
            currentEpoch: 5,
            priority: .prefetch,
            url: url,
            maxPixelSize: 1800,
            wantedViewerPixels: [url: 4000]
        )
        XCTAssertFalse(decision.shouldWrite)
    }
}

private extension PreviewPipelineTests {
    func imageFile(_ url: URL) -> ImageFile {
        ImageFile(
            url: url,
            filename: url.lastPathComponent,
            format: .jpeg,
            modificationDate: Date(timeIntervalSince1970: 1_700_000_000),
            iCloudState: .notCloud
        )
    }

    func copiedFixture() throws -> URL {
        let fixture = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/sample.jpg")
        let copy = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("FastImageView-pipeline-\(UUID().uuidString).jpg")
        try FileManager.default.copyItem(at: fixture, to: copy)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: copy)
        }
        return copy
    }

    func waitUntil(timeout: TimeInterval = 3, _ predicate: () async -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while await !predicate() {
            if Date() >= deadline {
                XCTFail("等待解码结果超时")
                return
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }
}

private extension PreviewPipelineTests {
    func solidImage(width: Int, height: Int) -> CGImage {
        let space = CGColorSpaceCreateDeviceRGB()
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(red: 0.2, green: 0.6, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }

    func makeLargeJPEG(width: Int, height: Int) throws -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("FastImageView-large-\(UUID().uuidString).jpg")
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL,
            "public.jpeg" as CFString,
            1,
            nil
        ) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(destination, solidImage(width: width, height: height), nil)
        guard CGImageDestinationFinalize(destination) else {
            throw CocoaError(.fileWriteUnknown)
        }
        addTeardownBlock {
            try? FileManager.default.removeItem(at: url)
        }
        return url
    }
}
