import XCTest
@testable import FastImageViewCore

private final class RecordingMetadataReader: ImageMetadataReading, @unchecked Sendable {
    private let lock = NSLock()
    private var reads = 0
    private var size: ImagePixelSize?

    init(size: ImagePixelSize? = ImagePixelSize(width: 6000, height: 4000)) {
        self.size = size
    }

    func pixelSize(url: URL) -> ImagePixelSize? {
        lock.lock()
        defer { lock.unlock() }
        reads += 1
        return size
    }

    var readCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return reads
    }
}

private final class ClaimCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func increment() {
        lock.lock()
        value += 1
        lock.unlock()
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

final class ImageMetadataCacheTests: XCTestCase {
    private let url = URL(fileURLWithPath: "/pics/a.nef")
    private let modified = Date(timeIntervalSince1970: 1_700_000_000)

    func testLookupMissThenHitAndModifiedDateInvalidates() {
        let reader = RecordingMetadataReader()
        let cache = ImageMetadataCache(reader: reader)
        XCTAssertEqual(cache.lookup(url: url, modified: modified), .miss)

        XCTAssertTrue(cache.claimLoad(url: url, modified: modified))
        let size = ImagePixelSize(width: 6000, height: 4000)
        cache.store(url: url, modified: modified, size: size)

        XCTAssertEqual(cache.lookup(url: url, modified: modified), .hit(size))
        XCTAssertEqual(cache.lookup(url: url, modified: modified.addingTimeInterval(1)), .miss)
        XCTAssertFalse(cache.claimLoad(url: url, modified: modified))

        // 修改时间变了要重新读一次，读回后同样的新 key 不再重复读。
        XCTAssertEqual(cache.load(url: url, modified: modified.addingTimeInterval(1)), size)
        XCTAssertEqual(reader.readCount, 1)
        _ = cache.load(url: url, modified: modified.addingTimeInterval(1))
        XCTAssertEqual(reader.readCount, 1)
    }

    func testFailedReadIsCachedAndNotRetried() {
        let reader = RecordingMetadataReader(size: nil)
        let cache = ImageMetadataCache(reader: reader)

        XCTAssertNil(cache.load(url: url, modified: modified))
        XCTAssertEqual(reader.readCount, 1)
        XCTAssertEqual(cache.lookup(url: url, modified: modified), .hit(nil))
        XCTAssertFalse(cache.claimLoad(url: url, modified: modified))
    }

    func testConcurrentClaimsOnlyOneWins() {
        let cache = ImageMetadataCache(reader: RecordingMetadataReader())
        let wins = ClaimCounter()
        DispatchQueue.concurrentPerform(iterations: 32) { _ in
            if cache.claimLoad(url: url, modified: modified) {
                wins.increment()
            }
        }
        XCTAssertEqual(wins.count, 1)
    }

    func testCapacityEvictsTheOldestEntry() {
        let cache = ImageMetadataCache(reader: RecordingMetadataReader(), capacity: 2)
        let another = URL(fileURLWithPath: "/pics/b.nef")
        let third = URL(fileURLWithPath: "/pics/c.nef")
        cache.store(url: url, modified: modified, size: ImagePixelSize(width: 1, height: 1))
        cache.store(url: another, modified: modified, size: ImagePixelSize(width: 2, height: 2))
        cache.store(url: third, modified: modified, size: ImagePixelSize(width: 3, height: 3))

        XCTAssertEqual(cache.count, 2)
        XCTAssertEqual(cache.lookup(url: url, modified: modified), .miss)
        XCTAssertEqual(cache.lookup(url: another, modified: modified), .hit(ImagePixelSize(width: 2, height: 2)))
        XCTAssertEqual(cache.lookup(url: third, modified: modified), .hit(ImagePixelSize(width: 3, height: 3)))
    }

    func testLoadReadsOnlyOncePerKey() {
        let reader = RecordingMetadataReader()
        let cache = ImageMetadataCache(reader: reader)
        _ = cache.load(url: url, modified: modified)
        _ = cache.load(url: url, modified: modified)
        XCTAssertEqual(reader.readCount, 1)
    }

    func testReleaseAllowsAnotherClaimWithoutWritingACacheEntry() {
        let cache = ImageMetadataCache(reader: RecordingMetadataReader())
        XCTAssertTrue(cache.claimLoad(url: url, modified: modified))
        cache.release(url: url, modified: modified)
        XCTAssertEqual(cache.lookup(url: url, modified: modified), .miss)
        XCTAssertTrue(cache.claimLoad(url: url, modified: modified))
    }
}
