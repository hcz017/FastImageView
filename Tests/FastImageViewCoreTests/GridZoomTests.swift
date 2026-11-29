import XCTest
@testable import FastImageViewCore

final class GridZoomTests: XCTestCase {
    func testRestingWidthFillsContentAreaForEveryStop() {
        let available = 1200.0
        let spacing = 12.0
        for columns in GridColumnCount.counts {
            let width = GridZoom.restingWidth(columns: columns, availableWidth: available, spacing: spacing)
            let used = Double(columns) * width + Double(columns - 1) * spacing
            XCTAssertEqual(used, available, accuracy: 0.0001)
            XCTAssertEqual(
                GridZoom.columnCount(tileWidth: width, availableWidth: available, spacing: spacing),
                columns
            )
        }
    }

    func testColumnCountFollowsAdaptiveTiles() {
        // 1400 内容宽、12 间距：11 列的满铺宽度是 1280/11，此时恰好放得下 11 列。
        XCTAssertEqual(
            GridZoom.columnCount(
                tileWidth: GridZoom.restingWidth(columns: 11, availableWidth: 1400, spacing: 12),
                availableWidth: 1400,
                spacing: 12
            ),
            11
        )
        XCTAssertEqual(GridZoom.columnCount(tileWidth: 300, availableWidth: 1400, spacing: 12), 4)
        XCTAssertEqual(GridZoom.columnCount(tileWidth: 1400, availableWidth: 1400, spacing: 12), 1)
        XCTAssertEqual(GridZoom.columnCount(tileWidth: 0, availableWidth: 1400, spacing: 12), 1)
        XCTAssertEqual(GridZoom.columnCount(tileWidth: 120, availableWidth: 0, spacing: 12), 1)
    }

    func testColumnCountSurvivesATinyWindow() {
        XCTAssertEqual(GridZoom.columnCount(tileWidth: 4, availableWidth: 40, spacing: 12), 3)
    }
}
