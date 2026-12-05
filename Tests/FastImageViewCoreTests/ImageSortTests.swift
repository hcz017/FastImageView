import XCTest
@testable import FastImageViewCore

final class ImageSortTests: XCTestCase {
    private func file(_ name: String) -> ImageFile {
        ImageFile(
            url: URL(fileURLWithPath: "/pics/\(name)"),
            filename: name,
            format: .jpeg,
            modificationDate: .distantPast,
            iCloudState: .notCloud
        )
    }

    func testNaturalSortPutsSmallerNumbersFirst() {
        let files = ["IMG_10.jpg", "IMG_2.jpg"].map(file)
        XCTAssertEqual(ImageOrdering.sorted(files, by: .filename).map(\.filename), ["IMG_2.jpg", "IMG_10.jpg"])
    }

    func testNaturalSortHandlesNumbersInTheMiddleOfNames() {
        let files = ["a10b.jpg", "a2b.jpg", "a1b.jpg"].map(file)
        XCTAssertEqual(
            ImageOrdering.sorted(files, by: .filename).map(\.filename),
            ["a1b.jpg", "a2b.jpg", "a10b.jpg"]
        )
    }

    func testFewerLeadingZerosComeFirstWhenTheNumberIsTheSame() {
        let files = ["IMG_02.jpg", "IMG_2.jpg", "IMG_1.jpg"].map(file)
        XCTAssertEqual(
            ImageOrdering.sorted(files, by: .filename).map(\.filename),
            ["IMG_1.jpg", "IMG_2.jpg", "IMG_02.jpg"]
        )
    }

    func testSortingIsCaseInsensitive() {
        let files = ["b.jpg", "A.jpg", "c.jpg"].map(file)
        XCTAssertEqual(
            ImageOrdering.sorted(files, by: .filename).map(\.filename),
            ["A.jpg", "b.jpg", "c.jpg"]
        )
    }

    func testDescendingReversesNaturalOrder() {
        let files = ["IMG_10.jpg", "IMG_2.jpg", "IMG_1.jpg"].map(file)
        XCTAssertEqual(
            ImageOrdering.sorted(files, by: .filename, direction: .descending).map(\.filename),
            ["IMG_10.jpg", "IMG_2.jpg", "IMG_1.jpg"]
        )
    }

    func testCaptureTimeTieBreaksWithNaturalFilenameOrder() {
        let first = file("IMG_10.jpg")
        let second = file("IMG_2.jpg")
        let date = Date(timeIntervalSince1970: 100)
        let sorted = ImageOrdering.sorted(
            [first, second],
            by: .captureTime,
            captureDates: [first.url: date, second.url: date]
        )
        XCTAssertEqual(sorted.map(\.filename), ["IMG_2.jpg", "IMG_10.jpg"])
    }
}
