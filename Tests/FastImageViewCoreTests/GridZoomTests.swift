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

    func testWidthRangeMatchesDensestAndSparsestStops() {
        let available = 1400.0
        let spacing = 12.0
        let range = GridZoom.widthRange(availableWidth: available, spacing: spacing)
        XCTAssertEqual(range.lowerBound, GridColumnCount.fittedTileWidth(columns: 11, availableWidth: available, spacing: spacing), accuracy: 0.0001)
        XCTAssertEqual(range.upperBound, GridColumnCount.fittedTileWidth(columns: 3, availableWidth: available, spacing: spacing), accuracy: 0.0001)

        XCTAssertEqual(GridZoom.clampedWidth(10, availableWidth: available, spacing: spacing), range.lowerBound)
        XCTAssertEqual(GridZoom.clampedWidth(10_000, availableWidth: available, spacing: spacing), range.upperBound)
    }

    func testMagnificationScalesProportionallyAndStopsAtTheEnds() {
        let available = 1400.0
        let spacing = 12.0
        let start = GridZoom.restingWidth(columns: 7, availableWidth: available, spacing: spacing)
        XCTAssertEqual(
            GridZoom.magnifiedWidth(start, magnification: 0.1, availableWidth: available, spacing: spacing),
            start * 1.1,
            accuracy: 0.0001
        )
        let range = GridZoom.widthRange(availableWidth: available, spacing: spacing)
        XCTAssertEqual(
            GridZoom.magnifiedWidth(range.upperBound, magnification: 0.5, availableWidth: available, spacing: spacing),
            range.upperBound,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            GridZoom.magnifiedWidth(range.lowerBound, magnification: -0.5, availableWidth: available, spacing: spacing),
            range.lowerBound,
            accuracy: 0.0001
        )
    }

    func testSettlingPicksTheNearestStopByRatio() {
        let available = 1200.0
        let spacing = 12.0
        let seven = GridZoom.restingWidth(columns: 7, availableWidth: available, spacing: spacing)
        let five = GridZoom.restingWidth(columns: 5, availableWidth: available, spacing: spacing)

        let towardFive = seven + (five - seven) * 0.6
        let settledFive = GridZoom.settled(towardFive, availableWidth: available, spacing: spacing)
        XCTAssertEqual(settledFive.columns, 5)
        XCTAssertEqual(settledFive.width, five, accuracy: 0.0001)

        let towardSeven = seven + (five - seven) * 0.4
        let settledSeven = GridZoom.settled(towardSeven, availableWidth: available, spacing: spacing)
        XCTAssertEqual(settledSeven.columns, 7)
        XCTAssertEqual(settledSeven.width, seven, accuracy: 0.0001)
    }

    func testSettlingUsesRatioRatherThanAbsoluteDistance() {
        // 1200 宽、12 间距时 7 列是 162.9，5 列是 230.4。195 按绝对值更接近 7 列，
        // 按比例更接近 5 列；停靠采用比例，缩小时不会被大格子那一档吸住。
        XCTAssertEqual(GridZoom.settled(195, availableWidth: 1200, spacing: 12).columns, 5)
    }

    func testSettlingALiveWidthWiderThanTheSparsestStopGoesToThreeColumns() {
        let available = 1200.0
        let spacing = 12.0
        let settled = GridZoom.settled(1000, availableWidth: available, spacing: spacing)
        XCTAssertEqual(settled.columns, 3)
        XCTAssertEqual(
            settled.width,
            GridColumnCount.fittedTileWidth(columns: 3, availableWidth: available, spacing: spacing),
            accuracy: 0.0001
        )
    }

    func testColumnCountAndRangeSurviveATinyWindow() {
        XCTAssertEqual(GridZoom.columnCount(tileWidth: 4, availableWidth: 40, spacing: 12), 3)
        let range = GridZoom.widthRange(availableWidth: 40, spacing: 12)
        XCTAssertGreaterThanOrEqual(range.lowerBound, 1)
        XCTAssertLessThanOrEqual(range.lowerBound, range.upperBound)
    }
}
