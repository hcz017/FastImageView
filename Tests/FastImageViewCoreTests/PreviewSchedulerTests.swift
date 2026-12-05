import XCTest
@testable import FastImageViewCore

final class PreviewSchedulerTests: XCTestCase {
    func testViewerJumpsAheadOfQueuedThumbnails() {
        var scheduler = PreviewScheduler()
        let folder = URL(fileURLWithPath: "/tmp")
        for index in 0..<PreviewScheduler.maxConcurrentThumbnails {
            _ = scheduler.enqueue(url: folder.appendingPathComponent("\(index).jpg"), maxPixelSize: 400, priority: .thumbnail)
        }
        var thumbnails = 0
        while let job = scheduler.startNext(running: PreviewRunning(thumbnails: thumbnails)) {
            XCTAssertEqual(job.priority, .thumbnail)
            thumbnails += 1
        }
        XCTAssertEqual(thumbnails, PreviewScheduler.maxConcurrentThumbnails)
        scheduler.yieldQueuedThumbnails()
        let currentURL = folder.appendingPathComponent("current.jpg")
        _ = scheduler.enqueue(url: currentURL, maxPixelSize: 1800, priority: .current)
        _ = scheduler.enqueue(url: folder.appendingPathComponent("side.jpg"), maxPixelSize: 400, priority: .thumbnail)
        let next = scheduler.startNext(
            running: PreviewRunning(thumbnails: PreviewScheduler.maxConcurrentThumbnails)
        )
        XCTAssertEqual(next?.url, currentURL)
        XCTAssertEqual(next?.priority, .current)
    }

    func testPrefetchBeatsThumbnail() {
        var scheduler = PreviewScheduler()
        let folder = URL(fileURLWithPath: "/tmp")
        _ = scheduler.enqueue(url: folder.appendingPathComponent("t.jpg"), maxPixelSize: 400, priority: .thumbnail)
        let prefetch = folder.appendingPathComponent("p.jpg")
        _ = scheduler.enqueue(url: prefetch, maxPixelSize: 1800, priority: .prefetch)
        XCTAssertEqual(scheduler.startNext(running: PreviewRunning())?.url, prefetch)
    }

    func testDropQueuedViewerJobsKeepsWantedAndThumbnails() {
        var scheduler = PreviewScheduler()
        let folder = URL(fileURLWithPath: "/tmp")
        let current = folder.appendingPathComponent("current.jpg")
        let previous = folder.appendingPathComponent("prev.jpg")
        let next = folder.appendingPathComponent("next.jpg")
        let stale = folder.appendingPathComponent("stale.jpg")
        let thumb = folder.appendingPathComponent("thumb.jpg")

        _ = scheduler.enqueue(url: stale, maxPixelSize: 1800, priority: .current)
        _ = scheduler.enqueue(url: folder.appendingPathComponent("old-prefetch.jpg"), maxPixelSize: 1800, priority: .prefetch)
        _ = scheduler.enqueue(url: current, maxPixelSize: 1800, priority: .current)
        _ = scheduler.enqueue(url: previous, maxPixelSize: 1800, priority: .prefetch)
        _ = scheduler.enqueue(url: next, maxPixelSize: 1800, priority: .prefetch)
        _ = scheduler.enqueue(url: thumb, maxPixelSize: 400, priority: .thumbnail)

        let wanted: [URL: Int] = [current: 1800, previous: 1800, next: 1800]
        let removed = scheduler.dropQueuedViewerJobs(keeping: wanted)

        XCTAssertEqual(Set(removed.map(\.url)), Set([
            stale,
            folder.appendingPathComponent("old-prefetch.jpg"),
        ]))
        XCTAssertTrue(removed.allSatisfy { $0.priority != .thumbnail })

        let remaining = drain(&scheduler)
        XCTAssertEqual(Set(remaining.map(\.url)), Set([current, previous, next, thumb]))
        XCTAssertTrue(remaining.contains { $0.url == thumb && $0.priority == .thumbnail })
    }

    func testDropQueuedViewerJobsDropsTheOldSizeForTheSameURL() {
        var scheduler = PreviewScheduler()
        let url = URL(fileURLWithPath: "/tmp/photo.jpg")
        _ = scheduler.enqueue(url: url, maxPixelSize: 1800, priority: .prefetch)
        _ = scheduler.enqueue(url: url, maxPixelSize: 4000, priority: .current)

        let removed = scheduler.dropQueuedViewerJobs(keeping: [url: 4000])
        XCTAssertEqual(removed.map(\.maxPixelSize), [1800])
        XCTAssertEqual(scheduler.startNext(running: PreviewRunning())?.maxPixelSize, 4000)
        XCTAssertNil(scheduler.startNext(running: PreviewRunning()))
    }

    func testNewestThumbnailRunsBeforeOlderOnes() {
        var scheduler = PreviewScheduler()
        let folder = URL(fileURLWithPath: "/tmp")
        let older = folder.appendingPathComponent("older.jpg")
        let newer = folder.appendingPathComponent("newer.jpg")
        _ = scheduler.enqueueThumbnailFirst(url: older, maxPixelSize: 400)
        _ = scheduler.enqueueThumbnailFirst(url: newer, maxPixelSize: 400)
        XCTAssertEqual(scheduler.startNext(running: PreviewRunning())?.url, newer)
        XCTAssertEqual(scheduler.startNext(running: PreviewRunning())?.url, older)
    }

    func testRepeatedThumbnailRequestMovesItAhead() {
        var scheduler = PreviewScheduler()
        let folder = URL(fileURLWithPath: "/tmp")
        let first = folder.appendingPathComponent("first.jpg")
        let second = folder.appendingPathComponent("second.jpg")
        _ = scheduler.enqueueThumbnailFirst(url: first, maxPixelSize: 400)
        _ = scheduler.enqueueThumbnailFirst(url: second, maxPixelSize: 400)
        _ = scheduler.enqueueThumbnailFirst(url: first, maxPixelSize: 400)
        XCTAssertEqual(scheduler.startNext(running: PreviewRunning())?.url, first)
    }

    func testCancelQueuedThumbnailLeavesViewerJob() {
        var scheduler = PreviewScheduler()
        let folder = URL(fileURLWithPath: "/tmp")
        let photo = folder.appendingPathComponent("photo.jpg")
        _ = scheduler.enqueueThumbnailFirst(url: photo, maxPixelSize: 400)
        _ = scheduler.enqueue(url: photo, maxPixelSize: 1800, priority: .current)
        let removed = scheduler.cancelQueuedThumbnails(url: photo)
        XCTAssertEqual(removed.map(\.priority), [.thumbnail])
        XCTAssertEqual(scheduler.startNext(running: PreviewRunning())?.priority, .current)
    }

    func testYieldQueuedThumbnailsReturnsRemovedJobs() {
        var scheduler = PreviewScheduler()
        let folder = URL(fileURLWithPath: "/tmp")
        let a = folder.appendingPathComponent("a.jpg")
        let b = folder.appendingPathComponent("b.jpg")
        let viewer = folder.appendingPathComponent("v.jpg")
        _ = scheduler.enqueue(url: a, maxPixelSize: 400, priority: .thumbnail)
        _ = scheduler.enqueue(url: b, maxPixelSize: 400, priority: .thumbnail)
        _ = scheduler.enqueue(url: viewer, maxPixelSize: 1800, priority: .current)

        let removed = scheduler.yieldQueuedThumbnails()
        XCTAssertEqual(Set(removed.map(\.url)), Set([a, b]))
        XCTAssertTrue(removed.allSatisfy { $0.priority == .thumbnail })
        XCTAssertEqual(scheduler.startNext(running: PreviewRunning())?.url, viewer)
        XCTAssertNil(scheduler.startNext(running: PreviewRunning()))
    }

    func testRepeatedViewerRequestKeepsOneJob() {
        var scheduler = PreviewScheduler()
        let url = URL(fileURLWithPath: "/tmp/photo.jpg")
        let first = scheduler.enqueue(url: url, maxPixelSize: 1800, priority: .prefetch)
        let second = scheduler.enqueue(url: url, maxPixelSize: 1800, priority: .current)
        XCTAssertEqual(first, second)
        XCTAssertEqual(scheduler.startNext(running: PreviewRunning())?.priority, .current)
        XCTAssertNil(scheduler.startNext(running: PreviewRunning()))
    }

    func testCancellingAMiddleThumbnailLeavesTheNewestOrderIntact() {
        var scheduler = PreviewScheduler()
        let folder = URL(fileURLWithPath: "/tmp")
        let old = folder.appendingPathComponent("old.jpg")
        let middle = folder.appendingPathComponent("middle.jpg")
        let newest = folder.appendingPathComponent("newest.jpg")
        _ = scheduler.enqueueThumbnailFirst(url: old, maxPixelSize: 400)
        _ = scheduler.enqueueThumbnailFirst(url: middle, maxPixelSize: 400)
        _ = scheduler.enqueueThumbnailFirst(url: newest, maxPixelSize: 400)

        _ = scheduler.cancelQueuedThumbnails(url: middle)
        XCTAssertEqual(scheduler.startNext(running: PreviewRunning())?.url, newest)
        XCTAssertEqual(scheduler.startNext(running: PreviewRunning())?.url, old)
        XCTAssertNil(scheduler.startNext(running: PreviewRunning()))
    }

    func testCancellingManyThumbnailsStillFindsTheLatestOne() {
        var scheduler = PreviewScheduler()
        let folder = URL(fileURLWithPath: "/tmp")
        for index in 0..<100 {
            _ = scheduler.enqueueThumbnailFirst(url: folder.appendingPathComponent("\(index).jpg"), maxPixelSize: 400)
        }
        for index in 0..<99 {
            _ = scheduler.cancelQueuedThumbnails(url: folder.appendingPathComponent("\(index).jpg"))
        }
        XCTAssertEqual(scheduler.startNext(running: PreviewRunning())?.url, folder.appendingPathComponent("99.jpg"))
        XCTAssertNil(scheduler.startNext(running: PreviewRunning()))
    }

    func testPrefetchedThumbnailWaitsBehindVisibleRequests() {
        var scheduler = PreviewScheduler()
        let visible = URL(fileURLWithPath: "/visible.jpg")
        let ahead = URL(fileURLWithPath: "/ahead.jpg")
        _ = scheduler.enqueueThumbnailFirst(url: visible, maxPixelSize: 400)
        _ = scheduler.enqueueThumbnailLast(url: ahead, maxPixelSize: 400)
        _ = scheduler.enqueueThumbnailLast(url: visible, maxPixelSize: 400)
        XCTAssertEqual(scheduler.startNext(running: PreviewRunning())?.url, visible)
        XCTAssertEqual(scheduler.startNext(running: PreviewRunning(thumbnails: 1))?.url, ahead)
    }

    private func drain(_ scheduler: inout PreviewScheduler) -> [PreviewJob] {
        var jobs: [PreviewJob] = []
        while let job = scheduler.startNext(running: PreviewRunning()) {
            jobs.append(job)
        }
        return jobs
    }

    func testCurrentStartsWhilePrefetchIsRunning() {
        var scheduler = PreviewScheduler()
        let folder = URL(fileURLWithPath: "/tmp")
        let prefetch = folder.appendingPathComponent("prefetch.jpg")
        let current = folder.appendingPathComponent("current.jpg")
        _ = scheduler.enqueue(url: prefetch, maxPixelSize: 1800, priority: .prefetch)
        _ = scheduler.enqueue(url: current, maxPixelSize: 1800, priority: .current)
        let currentJob = scheduler.startNext(
            running: PreviewRunning(prefetchViewers: 1)
        )
        XCTAssertEqual(currentJob?.url, current)
        XCTAssertEqual(currentJob?.priority, .current)
    }

    func testTwoCurrentViewersSaferThanPrefetch() {
        var scheduler = PreviewScheduler()
        let folder = URL(fileURLWithPath: "/tmp")
        let prefetch = folder.appendingPathComponent("prefetch.jpg")
        for index in 0..<3 {
            _ = scheduler.enqueue(
                url: folder.appendingPathComponent("current-\(index).jpg"),
                maxPixelSize: 1800,
                priority: .current
            )
        }
        _ = scheduler.enqueue(url: prefetch, maxPixelSize: 1800, priority: .prefetch)

        XCTAssertEqual(scheduler.startNext(running: PreviewRunning())?.priority, .current)
        XCTAssertEqual(
            scheduler.startNext(running: PreviewRunning(currentViewers: 1))?.priority,
            .current
        )
        let running = PreviewRunning(currentViewers: 2)
        XCTAssertEqual(running.totalViewers, 2)
        XCTAssertNil(scheduler.startNext(running: running))
    }

    func testPrefetchStartsAlongsideOneCurrentButNotTwo() {
        let folder = URL(fileURLWithPath: "/tmp")
        var scheduler = PreviewScheduler()
        _ = scheduler.enqueue(url: folder.appendingPathComponent("prefetch.jpg"), maxPixelSize: 1800, priority: .prefetch)
        XCTAssertEqual(
            scheduler.startNext(running: PreviewRunning(currentViewers: 1))?.priority,
            .prefetch
        )

        scheduler = PreviewScheduler()
        _ = scheduler.enqueue(url: folder.appendingPathComponent("prefetch.jpg"), maxPixelSize: 1800, priority: .prefetch)
        XCTAssertNil(scheduler.startNext(running: PreviewRunning(currentViewers: 2)))
    }

    func testPrefetchUsesAtMostTwoSpareSlots() {
        var scheduler = PreviewScheduler()
        let folder = URL(fileURLWithPath: "/tmp")
        for index in 0..<3 {
            _ = scheduler.enqueue(
                url: folder.appendingPathComponent("ahead-\(index).jpg"),
                maxPixelSize: 2560,
                priority: .prefetch
            )
        }
        XCTAssertNotNil(scheduler.startNext(running: PreviewRunning()))
        XCTAssertNotNil(scheduler.startNext(running: PreviewRunning(prefetchViewers: 1)))
        XCTAssertNil(scheduler.startNext(running: PreviewRunning(prefetchViewers: 2)))
    }

    func testPrefetchRunsNearestFirst() {
        var scheduler = PreviewScheduler()
        let folder = URL(fileURLWithPath: "/tmp")
        let near = folder.appendingPathComponent("near.jpg")
        let far = folder.appendingPathComponent("far.jpg")
        _ = scheduler.enqueue(url: near, maxPixelSize: 2560, priority: .prefetch)
        _ = scheduler.enqueue(url: far, maxPixelSize: 2560, priority: .prefetch)
        XCTAssertEqual(scheduler.startNext(running: PreviewRunning())?.url, near)
        XCTAssertEqual(scheduler.startNext(running: PreviewRunning(prefetchViewers: 1))?.url, far)
    }

    func testPrefetchAndTwoCurrentReachTheTotalLimit() {
        var scheduler = PreviewScheduler()
        let folder = URL(fileURLWithPath: "/tmp")
        for index in 0..<3 {
            _ = scheduler.enqueue(
                url: folder.appendingPathComponent("current-\(index).jpg"),
                maxPixelSize: 1800,
                priority: .current
            )
        }
        var running = PreviewRunning(prefetchViewers: 1)
        while let job = scheduler.startNext(running: running) {
            XCTAssertEqual(job.priority, .current)
            running.currentViewers += 1
        }
        XCTAssertEqual(running.currentViewers, PreviewScheduler.maxConcurrentCurrentViewers)
        XCTAssertEqual(running.totalViewers, PreviewScheduler.maxConcurrentCurrentViewers + 1)
    }
}
