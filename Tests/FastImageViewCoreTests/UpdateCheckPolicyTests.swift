import XCTest
@testable import FastImageViewCore

final class UpdateCheckPolicyTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000_000)

    func testDisabledNeverChecks() {
        XCTAssertFalse(UpdateCheckPolicy.shouldCheckAutomatically(enabled: false, lastCheck: nil, now: now))
    }

    func testFirstLaunchChecks() {
        XCTAssertTrue(UpdateCheckPolicy.shouldCheckAutomatically(enabled: true, lastCheck: nil, now: now))
    }

    func testWithinIntervalSkips() {
        let last = now.addingTimeInterval(UpdateCheckPolicy.interval - 1)
        XCTAssertFalse(UpdateCheckPolicy.shouldCheckAutomatically(enabled: true, lastCheck: last, now: now))
    }

    func testReachingIntervalChecks() {
        let last = now.addingTimeInterval(-UpdateCheckPolicy.interval)
        XCTAssertTrue(UpdateCheckPolicy.shouldCheckAutomatically(enabled: true, lastCheck: last, now: now))
    }
}
