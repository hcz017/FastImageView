import XCTest
@testable import FastImageViewCore

final class AppVersionTests: XCTestCase {
    func testParsesPlainAndVPrefixedVersions() {
        XCTAssertEqual(AppVersion("1.2.1")?.components, [1, 2, 1])
        XCTAssertEqual(AppVersion("v1.2.1")?.components, [1, 2, 1])
        XCTAssertEqual(AppVersion("V2")?.components, [2])
        XCTAssertEqual(AppVersion("1.2.1")?.description, "1.2.1")
    }

    func testRejectsInvalidVersions() {
        XCTAssertNil(AppVersion(""))
        XCTAssertNil(AppVersion("v"))
        XCTAssertNil(AppVersion("1..2"))
        XCTAssertNil(AppVersion("1.a"))
        XCTAssertNil(AppVersion("-1"))
    }

    func testComparison() {
        XCTAssertTrue(AppVersion("1.2.1")! > AppVersion("1.2.0")!)
        XCTAssertTrue(AppVersion("1.10")! > AppVersion("1.9")!)
        XCTAssertTrue(AppVersion("2")! > AppVersion("1.99.99")!)
    }

    func testMissingSegmentsTreatedAsZero() {
        XCTAssertEqual(AppVersion("1.2"), AppVersion("1.2.0"))
        XCTAssertEqual(AppVersion("1"), AppVersion("1.0.0.0"))
        XCTAssertFalse(AppVersion("1.2")! < AppVersion("1.2.0")!)
        XCTAssertFalse(AppVersion("1.2.0")! < AppVersion("1.2")!)
    }
}
