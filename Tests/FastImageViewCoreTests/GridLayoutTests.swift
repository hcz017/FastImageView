import XCTest
@testable import FastImageViewCore

final class GridLayoutTests: XCTestCase {
    func testColumnCountFollowsAdaptiveTiles() {
        XCTAssertEqual(
            GridLayout.columnCount(availableWidth: 688, minimum: 168, maximum: 220, spacing: 12),
            3
        )
        XCTAssertEqual(
            GridLayout.columnCount(availableWidth: 1400, minimum: 168, maximum: 220, spacing: 12),
            7
        )
        XCTAssertEqual(GridLayout.columnCount(availableWidth: 40, minimum: 168, maximum: 220, spacing: 12), 1)
    }

    func testVerticalMoveStepsByARowAndStopsAtTheEnds() {
        XCTAssertEqual(GridLayout.rowIndex(from: 0, count: 10, columns: 4, deltaRows: 1), 4)
        XCTAssertEqual(GridLayout.rowIndex(from: 5, count: 10, columns: 4, deltaRows: -1), 1)
        XCTAssertEqual(GridLayout.rowIndex(from: 6, count: 10, columns: 4, deltaRows: 1), 9)
        XCTAssertEqual(GridLayout.rowIndex(from: 8, count: 10, columns: 4, deltaRows: 1), 8)
        XCTAssertEqual(GridLayout.rowIndex(from: 1, count: 10, columns: 4, deltaRows: -1), 1)
    }

    func testColumnStopsAreTheFiveOddCountsAndPinchSnapsToThem() {
        XCTAssertEqual(GridColumnCount.counts, [11, 9, 7, 5, 3])
        XCTAssertEqual(GridColumnCount.stepped(7, by: -1), 9)
        XCTAssertEqual(GridColumnCount.stepped(7, by: 1), 5)
        XCTAssertEqual(GridColumnCount.stepped(11, by: -1), 11)
        XCTAssertEqual(GridColumnCount.stepped(3, by: 1), 3)
        XCTAssertEqual(GridColumnCount.clamped(8), 7)
        XCTAssertEqual(GridColumnCount.clamped(4), 3)

        let available = 1200.0
        let spacing = 12.0
        for columns in GridColumnCount.counts {
            let width = GridColumnCount.fittedTileWidth(columns: columns, availableWidth: available, spacing: spacing)
            XCTAssertEqual(GridColumnCount.nearestCount(tileWidth: width, availableWidth: available, spacing: spacing), columns)
        }
        let seven = GridColumnCount.fittedTileWidth(columns: 7, availableWidth: available, spacing: spacing)
        let five = GridColumnCount.fittedTileWidth(columns: 5, availableWidth: available, spacing: spacing)
        let towardFive = seven + (five - seven) * 0.6
        XCTAssertEqual(GridColumnCount.nearestCount(tileWidth: towardFive, availableWidth: available, spacing: spacing), 5)

        XCTAssertTrue(GridColumnCount.hidesFormatBadge(columns: 11))
        XCTAssertTrue(GridColumnCount.hidesFormatBadge(columns: 9))
        XCTAssertFalse(GridColumnCount.hidesFormatBadge(columns: 7))
    }

    func testThumbnailPrefetchCoversRowsAroundTheCurrentFile() {
        let files = (0..<10).map { file($0) }
        XCTAssertEqual(
            ThumbnailPrefetch.files(around: files[4], in: files, columns: 3, rows: 1).map(\.filename),
            ["1.jpg", "2.jpg", "3.jpg", "5.jpg", "6.jpg", "7.jpg"]
        )
        XCTAssertEqual(
            ThumbnailPrefetch.files(around: files[0], in: files, columns: 4, rows: 2).map(\.filename),
            ["1.jpg", "2.jpg", "3.jpg", "4.jpg", "5.jpg", "6.jpg", "7.jpg", "8.jpg"]
        )
        XCTAssertTrue(ThumbnailPrefetch.files(around: file(99), in: files, columns: 3, rows: 2).isEmpty)
    }

    private func file(_ index: Int) -> ImageFile {
        ImageFile(
            url: URL(fileURLWithPath: "/pics/\(index).jpg"),
            filename: "\(index).jpg",
            format: .jpeg,
            modificationDate: .distantPast,
            iCloudState: .notCloud
        )
    }
}
