import XCTest
@testable import FastImageViewCore

final class UpdateReleaseTests: XCTestCase {
    private func candidate(_ name: String, _ url: String, digest: String? = nil) -> UpdateAssetCandidate {
        UpdateAssetCandidate(name: name, downloadURL: URL(string: url)!, digest: digest)
    }

    func testSelectsMacOSZip() {
        let candidates = [
            candidate("FastImageView-v1.3.0.dmg", "https://example.com/a.dmg"),
            candidate("FastImageView-v1.3.0.tar.gz", "https://example.com/a.tar.gz"),
            candidate("FastImageView-v1.3.0-macos.zip", "https://example.com/a.zip"),
        ]
        let selected = UpdateAssetSelection.select(from: candidates, version: AppVersion("1.3.0")!)
        XCTAssertEqual(selected?.name, "FastImageView-v1.3.0-macos.zip")
    }

    func testSelectionIsCaseInsensitive() {
        let candidates = [candidate("fastimageview-v1.3.0-MACOS.ZIP", "https://example.com/a.zip")]
        XCTAssertNotNil(UpdateAssetSelection.select(from: candidates, version: AppVersion("1.3.0")!))
    }

    func testRejectsNonHTTPS() {
        let candidates = [candidate("FastImageView-v1.3.0-macos.zip", "http://example.com/a.zip")]
        XCTAssertNil(UpdateAssetSelection.select(from: candidates, version: AppVersion("1.3.0")!))
    }

    func testPrefersAssetContainingVersion() {
        let candidates = [
            candidate("FastImageView-macos.zip", "https://example.com/plain.zip"),
            candidate("FastImageView-v1.4.0-macos.zip", "https://example.com/v140.zip"),
        ]
        let selected = UpdateAssetSelection.select(from: candidates, version: AppVersion("1.4.0")!)
        XCTAssertEqual(selected?.name, "FastImageView-v1.4.0-macos.zip")
    }

    func testFallsBackToFirstMatch() {
        let candidates = [
            candidate("FastImageView-macos.zip", "https://example.com/plain.zip"),
            candidate("FastImageView-extra-macos.zip", "https://example.com/extra.zip"),
        ]
        let selected = UpdateAssetSelection.select(from: candidates, version: AppVersion("1.4.0")!)
        XCTAssertEqual(selected?.name, "FastImageView-macos.zip")
    }

    func testNoMatchReturnsNil() {
        let candidates = [candidate("FastImageView-v1.3.0.dmg", "https://example.com/a.dmg")]
        XCTAssertNil(UpdateAssetSelection.select(from: candidates, version: AppVersion("1.3.0")!))
    }

    func testDecodesRelease() throws {
        let json = """
        {
          "tag_name": "v1.3.0",
          "body": "更新说明",
          "html_url": "https://github.com/hcz017/FastImageView/releases/tag/v1.3.0",
          "assets": [
            {"name": "FastImageView-v1.3.0.dmg", "browser_download_url": "https://example.com/a.dmg"},
            {
              "name": "FastImageView-v1.3.0-macos.zip",
              "browser_download_url": "https://example.com/a.zip",
              "digest": "sha256:abc"
            }
          ]
        }
        """.data(using: .utf8)!

        let release = try GitHubReleaseClient.decode(json)
        XCTAssertEqual(release.version, AppVersion("1.3.0"))
        XCTAssertEqual(release.tagName, "v1.3.0")
        XCTAssertEqual(release.notes, "更新说明")
        XCTAssertEqual(release.asset?.name, "FastImageView-v1.3.0-macos.zip")
        XCTAssertEqual(release.asset?.digest, "sha256:abc")
        XCTAssertEqual(release.htmlURL.absoluteString, "https://github.com/hcz017/FastImageView/releases/tag/v1.3.0")
    }

    func testDecodesNullBodyAndMissingDigest() throws {
        let json = """
        {
          "tag_name": "1.3.0",
          "body": null,
          "html_url": "https://github.com/hcz017/FastImageView/releases/tag/1.3.0",
          "assets": [
            {"name": "FastImageView-v1.3.0-macos.zip", "browser_download_url": "https://example.com/a.zip"}
          ]
        }
        """.data(using: .utf8)!

        let release = try GitHubReleaseClient.decode(json)
        XCTAssertEqual(release.notes, "")
        XCTAssertNil(release.asset?.digest)
        XCTAssertNotNil(release.asset)
    }

    func testDecodesReleaseWithoutInstallableAsset() throws {
        let json = """
        {
          "tag_name": "v1.3.0",
          "body": "说明",
          "html_url": "https://github.com/hcz017/FastImageView/releases/tag/v1.3.0",
          "assets": [
            {"name": "FastImageView-v1.3.0.dmg", "browser_download_url": "https://example.com/a.dmg"}
          ]
        }
        """.data(using: .utf8)!

        let release = try GitHubReleaseClient.decode(json)
        XCTAssertNil(release.asset)
    }

    func testInvalidJSONThrowsDecodingError() {
        let json = Data("not json".utf8)
        XCTAssertThrowsError(try GitHubReleaseClient.decode(json)) { error in
            XCTAssertEqual(error as? UpdateError, .decoding)
        }
    }

    func testMissingTagThrowsDecodingError() {
        let json = """
        {
          "body": "说明",
          "html_url": "https://example.com",
          "assets": []
        }
        """.data(using: .utf8)!

        XCTAssertThrowsError(try GitHubReleaseClient.decode(json)) { error in
            XCTAssertEqual(error as? UpdateError, .decoding)
        }
    }
}
