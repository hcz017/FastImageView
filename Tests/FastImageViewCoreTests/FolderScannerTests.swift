import XCTest
@testable import FastImageViewCore

final class FolderScannerTests: XCTestCase {
    private struct LegacyScanner: FolderScanning {
        func scan(folder: URL) throws -> [ImageFile] { [] }
    }

    func testScansOnlyCurrentLevelImagesInNaturalOrder() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data().write(to: root.appendingPathComponent("notes.txt"))
        try Data().write(to: root.appendingPathComponent("IMG_10.jpg"))
        try Data().write(to: root.appendingPathComponent("IMG_2.JPG"))
        try Data().write(to: root.appendingPathComponent(".hidden.png"))
        let sub = root.appendingPathComponent("sub", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try Data().write(to: sub.appendingPathComponent("nested.jpg"))

        let files = try FolderScanner().scan(folder: root)
        XCTAssertEqual(files.map(\.filename), ["IMG_2.JPG", "IMG_10.jpg"])
        XCTAssertEqual(files.map(\.format), [.jpeg, .jpeg])
        XCTAssertEqual(files.map(\.iCloudState), [.notCloud, .notCloud])
    }

    func testReadsASingleFileWithoutScanningTheFolder() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let image = root.appendingPathComponent("IMG_3.HEIC")
        try Data().write(to: image)

        let file = try XCTUnwrap(FolderScanner.file(url: image))
        XCTAssertEqual(file.filename, "IMG_3.HEIC")
        XCTAssertEqual(file.format, .heic)
        XCTAssertEqual(file.iCloudState, .notCloud)
        XCTAssertNil(FolderScanner.file(url: root.appendingPathComponent("notes.txt")))
    }

    func testScanWithIdentityReturnsATokenForEachImage() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data().write(to: root.appendingPathComponent("a.jpg"))
        try Data().write(to: root.appendingPathComponent("b.png"))

        let scan = try FolderScanner().scanWithIdentity(folder: root)
        XCTAssertEqual(scan.files.map(\.filename), ["a.jpg", "b.png"])
        for file in scan.files {
            XCTAssertNotNil(scan.identityByName[file.filename])
        }
    }

    func testLegacyScannerDefaultIdentityIsEmpty() throws {
        let scan = try LegacyScanner().scanWithIdentity(folder: URL(fileURLWithPath: "/tmp"))
        XCTAssertTrue(scan.files.isEmpty)
        XCTAssertTrue(scan.identityByName.isEmpty)
    }
}
