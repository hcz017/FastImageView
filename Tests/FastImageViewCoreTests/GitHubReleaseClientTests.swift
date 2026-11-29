import XCTest
@testable import FastImageViewCore

final class GitHubReleaseClientTests: XCTestCase {
    override func tearDown() {
        StubURLProtocol.handler = nil
        super.tearDown()
    }

    func testLatestReleaseParsesResponse() async throws {
        StubURLProtocol.handler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/vnd.github+json")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-GitHub-Api-Version"), "2022-11-28")
            XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), "FastImageView/1.2.1")
            let body = """
            {
              "tag_name": "v1.3.0",
              "body": "更新说明",
              "html_url": "https://github.com/hcz017/FastImageView/releases/tag/v1.3.0",
              "assets": [
                {
                  "name": "FastImageView-v1.3.0-macos.zip",
                  "browser_download_url": "https://example.com/a.zip",
                  "digest": "sha256:abc"
                }
              ]
            }
            """.data(using: .utf8)!
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: nil
            )!
            return (response, body)
        }

        let client = GitHubReleaseClient(session: makeSession(), userAgent: "FastImageView/1.2.1")
        let release = try await client.latestRelease()
        XCTAssertEqual(release?.version, AppVersion("1.3.0"))
        XCTAssertEqual(release?.asset?.name, "FastImageView-v1.3.0-macos.zip")
    }

    func testNonSuccessStatusThrowsNetworkError() async {
        StubURLProtocol.handler = { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 403,
                httpVersion: nil,
                headerFields: nil
            )!
            return (response, Data())
        }

        let client = GitHubReleaseClient(session: makeSession())
        do {
            _ = try await client.latestRelease()
            XCTFail("应当抛错")
        } catch {
            XCTAssertEqual(error as? UpdateError, .network)
        }
    }

    func testTransportFailureThrowsNetworkError() async {
        StubURLProtocol.handler = { _ in
            throw URLError(.notConnectedToInternet)
        }

        let client = GitHubReleaseClient(session: makeSession())
        do {
            _ = try await client.latestRelease()
            XCTFail("应当抛错")
        } catch {
            XCTAssertEqual(error as? UpdateError, .network)
        }
    }

    private func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: configuration)
    }
}

private final class StubURLProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else { return }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
