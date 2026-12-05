import XCTest
@testable import FastImageViewCore

final class SessionRestoreTests: XCTestCase {
    private func makeDefaults() -> UserDefaults {
        let suite = "SessionRestoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    func testMissingSessionLoadsNil() {
        let store = UserDefaultsSessionStore(defaults: makeDefaults())
        XCTAssertNil(store.load())
    }

    func testSaveAndLoadRoundTrip() {
        let defaults = makeDefaults()
        let store = UserDefaultsSessionStore(defaults: defaults)
        let session = BrowserSession(
            folder: URL(fileURLWithPath: "/photos/2026"),
            viewer: URL(fileURLWithPath: "/photos/2026/a.jpg")
        )

        store.save(session)

        XCTAssertEqual(store.load(), session)
        XCTAssertEqual(defaults.string(forKey: UserDefaultsSessionStore.folderKey), "/photos/2026")
        XCTAssertEqual(defaults.string(forKey: UserDefaultsSessionStore.viewerKey), "/photos/2026/a.jpg")
    }

    func testSavingFolderOnlyClearsViewer() {
        let defaults = makeDefaults()
        let store = UserDefaultsSessionStore(defaults: defaults)
        store.save(BrowserSession(folderPath: "/photos", viewerPath: "/photos/a.jpg"))

        store.save(BrowserSession(folderPath: "/photos"))

        XCTAssertEqual(store.load(), BrowserSession(folderPath: "/photos"))
        XCTAssertNil(defaults.string(forKey: UserDefaultsSessionStore.viewerKey))
    }

    func testEmptyStringsLoadAsNil() {
        let defaults = makeDefaults()
        defaults.set("", forKey: UserDefaultsSessionStore.folderKey)
        XCTAssertNil(UserDefaultsSessionStore(defaults: defaults).load())

        defaults.set("/photos", forKey: UserDefaultsSessionStore.folderKey)
        defaults.set("", forKey: UserDefaultsSessionStore.viewerKey)
        XCTAssertEqual(
            UserDefaultsSessionStore(defaults: defaults).load(),
            BrowserSession(folderPath: "/photos")
        )
    }

    func testClearRemovesBothKeys() {
        let defaults = makeDefaults()
        let store = UserDefaultsSessionStore(defaults: defaults)
        store.save(BrowserSession(folderPath: "/photos", viewerPath: "/photos/a.jpg"))

        store.clear()

        XCTAssertNil(store.load())
        XCTAssertNil(defaults.string(forKey: UserDefaultsSessionStore.folderKey))
        XCTAssertNil(defaults.string(forKey: UserDefaultsSessionStore.viewerKey))
    }
}
