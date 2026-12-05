import XCTest
@testable import FastImageViewCore

final class GridImageDisplayTests: XCTestCase {
    func testToggleSwitchesBetweenTheTwoModes() {
        XCTAssertEqual(GridImageDisplay.original.toggled, .fillSquare)
        XCTAssertEqual(GridImageDisplay.fillSquare.toggled, .original)
        XCTAssertEqual(GridImageDisplay.original.toggled.toggled, .original)
    }

    func testOnlyFillModeFillsTheCell() {
        XCTAssertFalse(GridImageDisplay.original.fillsCell)
        XCTAssertTrue(GridImageDisplay.fillSquare.fillsCell)
    }

    func testDefaultsReadingFallsBackToFillSquare() {
        let defaults = UserDefaults(suiteName: #function)!
        defer { defaults.removePersistentDomain(forName: #function) }

        XCTAssertEqual(GridImageDisplay(defaults: defaults), .fillSquare)

        GridImageDisplay.original.save(to: defaults)
        XCTAssertEqual(GridImageDisplay(defaults: defaults), .original)

        defaults.set("unknown", forKey: GridImageDisplay.defaultsKey)
        XCTAssertEqual(GridImageDisplay(defaults: defaults), .fillSquare)
    }

    func testRawValuesRoundTrip() {
        for mode in GridImageDisplay.allCases {
            XCTAssertEqual(GridImageDisplay(rawValue: mode.rawValue), mode)
        }
        XCTAssertNil(GridImageDisplay(rawValue: "unknown"))
    }
}
