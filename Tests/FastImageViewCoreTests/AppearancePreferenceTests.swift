import XCTest
@testable import FastImageViewCore

final class AppearancePreferenceTests: XCTestCase {
    private func makeDefaults() -> UserDefaults {
        let suite = "AppearancePreferenceTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    func testMissingValueFallsBackToSystem() {
        let defaults = makeDefaults()
        XCTAssertEqual(AppearancePreference(defaults: defaults), .system)
    }

    func testInvalidValueFallsBackToSystem() {
        let defaults = makeDefaults()
        defaults.set("neon", forKey: AppearancePreference.defaultsKey)
        XCTAssertEqual(AppearancePreference(defaults: defaults), .system)
    }

    func testRoundTripPersistsAllCases() {
        let defaults = makeDefaults()
        for preference in AppearancePreference.allCases {
            preference.save(to: defaults)
            XCTAssertEqual(AppearancePreference(defaults: defaults), preference)
        }
    }
}
