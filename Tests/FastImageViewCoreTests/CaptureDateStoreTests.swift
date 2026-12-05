import XCTest
@testable import FastImageViewCore

final class CaptureDateStoreTests: XCTestCase {
    func testIndexRemembersADateAndAMissingDateUntilTheFileChanges() {
        var index = CaptureDateIndex()
        let modified = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertEqual(index.knowledge(path: "/pics/a.jpg", modified: modified), .unknown)

        index.remember(path: "/pics/a.jpg", modified: modified, capturedAt: Date(timeIntervalSince1970: 20))
        XCTAssertEqual(
            index.knowledge(path: "/pics/a.jpg", modified: modified),
            .known(Date(timeIntervalSince1970: 20))
        )

        index.remember(path: "/pics/b.jpg", modified: modified, capturedAt: nil)
        XCTAssertEqual(index.knowledge(path: "/pics/b.jpg", modified: modified), .known(nil))
        XCTAssertEqual(
            index.knowledge(path: "/pics/a.jpg", modified: modified.addingTimeInterval(1)),
            .unknown
        )
    }

    func testDiskStoreReloadsCaptureDates() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("capture-dates-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let modified = Date(timeIntervalSince1970: 50)
        let capturedAt = Date(timeIntervalSince1970: 80)
        let store = try CaptureDateDiskStore(directory: directory)
        store.remember([
            CaptureDateFact(path: "/pics/a.jpg", modified: modified, capturedAt: capturedAt),
            CaptureDateFact(path: "/pics/b.jpg", modified: modified, capturedAt: nil)
        ])
        store.flush()

        let reloaded = try CaptureDateDiskStore(directory: directory)
        XCTAssertEqual(reloaded.knowledge(path: "/pics/a.jpg", modified: modified), .known(capturedAt))
        XCTAssertEqual(reloaded.knowledge(path: "/pics/b.jpg", modified: modified), .known(nil))
        XCTAssertEqual(
            reloaded.knowledge(path: "/pics/a.jpg", modified: modified.addingTimeInterval(2)),
            .unknown
        )
    }

    func testConsecutiveRemembersCoalesceAndFlushPersistsEverything() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("capture-dates-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let scheduler = ManualFlushScheduler()
        let store = try CaptureDateDiskStore(directory: directory, scheduler: scheduler)
        let modified = Date(timeIntervalSince1970: 50)
        for index in 0..<10 {
            store.remember([
                CaptureDateFact(
                    path: "/pics/\(index).jpg",
                    modified: modified,
                    capturedAt: Date(timeIntervalSince1970: TimeInterval(index))
                )
            ])
        }
        XCTAssertEqual(scheduler.pendingCount, 1)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: directory.appendingPathComponent("CaptureDates.json").path)
        )

        XCTAssertTrue(scheduler.runPending())
        let reloaded = try CaptureDateDiskStore(directory: directory)
        for index in 0..<10 {
            XCTAssertEqual(
                reloaded.knowledge(path: "/pics/\(index).jpg", modified: modified),
                .known(Date(timeIntervalSince1970: TimeInterval(index)))
            )
        }
    }

    func testLiveDirectoryIsTheAppCache() {
        XCTAssertTrue(CaptureDateDiskStore.liveDirectory().path.hasSuffix("/Caches/local.FastImageView"))
    }
}
