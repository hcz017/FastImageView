import XCTest
@testable import FastImageViewCore

final class UpdateDownloadingTests: XCTestCase {
    func testVerifyDigestAcceptsMatchingSHA256() throws {
        let file = try makeFile(contents: "hello")
        defer { try? FileManager.default.removeItem(at: file) }

        try URLSessionUpdateDownloader.verifyDigest(
            "sha256:2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824",
            file: file
        )
    }

    func testVerifyDigestRejectsMismatch() throws {
        let file = try makeFile(contents: "hello")
        defer { try? FileManager.default.removeItem(at: file) }

        XCTAssertThrowsError(
            try URLSessionUpdateDownloader.verifyDigest("sha256:deadbeef", file: file)
        ) { error in
            XCTAssertEqual(error as? UpdateError, .digestMismatch)
        }
    }

    func testVerifyDigestRejectsUnsupportedAlgorithm() throws {
        let file = try makeFile(contents: "hello")
        defer { try? FileManager.default.removeItem(at: file) }

        XCTAssertThrowsError(
            try URLSessionUpdateDownloader.verifyDigest("md5:abc", file: file)
        ) { error in
            XCTAssertEqual(error as? UpdateError, .verificationFailed)
        }
    }

    func testDownloadRejectsNonHTTPSBeforeNetworking() async {
        let asset = UpdateAsset(
            name: "FastImageView-v1.3.0-macos.zip",
            downloadURL: URL(string: "http://example.com/a.zip")!,
            digest: nil
        )
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("update-test-\(UUID().uuidString).zip")

        do {
            try await URLSessionUpdateDownloader().download(asset, to: destination)
            XCTFail("应当拒绝 HTTP 地址")
        } catch {
            XCTAssertEqual(error as? UpdateError, .insecureURL)
        }
    }

    private func makeFile(contents: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("update-test-\(UUID().uuidString).bin")
        try Data(contents.utf8).write(to: url)
        return url
    }
}
