import ImageIO
import XCTest
@testable import FastImageViewCore

final class CaptureInfoTests: XCTestCase {
    func testFormatsTheShootingFields() {
        XCTAssertEqual(CaptureInfoFormatter.date("2026:10:18 15:04:02"), "2026-10-18 15:04")
        XCTAssertEqual(CaptureInfoFormatter.camera(make: "Apple", model: "iPhone 15 Pro"), "Apple iPhone 15 Pro")
        XCTAssertEqual(CaptureInfoFormatter.camera(make: "Apple", model: "Apple iPhone 15 Pro"), "Apple iPhone 15 Pro")
        XCTAssertEqual(CaptureInfoFormatter.camera(make: "NIKON CORPORATION", model: "NIKON Z 8"), "NIKON CORPORATION NIKON Z 8")
        XCTAssertNil(CaptureInfoFormatter.lens("iPhone 15 Pro", camera: "iPhone 15 Pro"))
        XCTAssertEqual(CaptureInfoFormatter.aperture(1.8), "f/1.8")
        XCTAssertEqual(CaptureInfoFormatter.aperture(8), "f/8")
        XCTAssertEqual(CaptureInfoFormatter.shutter(1.0 / 120.0), "1/120")
        XCTAssertEqual(CaptureInfoFormatter.shutter(2), "2s")
        XCTAssertEqual(CaptureInfoFormatter.iso(100), "100")
        XCTAssertEqual(CaptureInfoFormatter.focalLength(24), "24mm")
        XCTAssertEqual(CaptureInfoFormatter.pixelSize(width: 4032, height: 3024), "4032×3024")
    }

    func testSummaryJoinsWhateverWasRecorded() {
        let exif: [CFString: Any] = [
            kCGImagePropertyExifDateTimeOriginal: "2026:10:18 15:04:02",
            kCGImagePropertyExifFNumber: 1.8,
            kCGImagePropertyExifExposureTime: 1.0 / 125.0,
            kCGImagePropertyExifISOSpeedRatings: [80],
            kCGImagePropertyExifFocalLength: 6.9,
            kCGImagePropertyExifLensModel: "iPhone 15 Pro back camera"
        ]
        let tiff: [CFString: Any] = [
            kCGImagePropertyTIFFMake: "Apple",
            kCGImagePropertyTIFFModel: "iPhone 15 Pro"
        ]
        let info = CaptureInfoReader.parse([
            kCGImagePropertyPixelWidth: 4032,
            kCGImagePropertyPixelHeight: 3024,
            kCGImagePropertyExifDictionary: exif,
            kCGImagePropertyTIFFDictionary: tiff
        ])
        XCTAssertEqual(
            info.lines,
            [
                "拍摄时间：2026-10-18 15:04",
                "相机：Apple iPhone 15 Pro",
                "镜头：iPhone 15 Pro back camera",
                "光圈：f/1.8",
                "快门：1/125",
                "ISO：80",
                "焦距：6.9mm",
                "尺寸：4032×3024"
            ]
        )
        XCTAssertEqual(
            info.summary,
            """
            拍摄时间：2026-10-18 15:04
            相机：Apple iPhone 15 Pro
            镜头：iPhone 15 Pro back camera
            光圈：f/1.8
            快门：1/125
            ISO：80
            焦距：6.9mm
            尺寸：4032×3024
            """
        )
    }

    func testMetadataReadDoesNotCacheDecodedImage() {
        XCTAssertEqual(ImageIOMetadataOptions.dictionary[kCGImageSourceShouldCache] as? Bool, false)
    }

    func testCaptureDateParsesExifTimestampAndRejectsInvalidDays() throws {
        let date = CaptureInfoReader.captureDate(in: [
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifDateTimeOriginal: "2026:10:18 15:04:02"
            ]
        ])
        let calendar = Calendar(identifier: .gregorian)
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: try XCTUnwrap(date))
        XCTAssertEqual(parts.year, 2026)
        XCTAssertEqual(parts.month, 10)
        XCTAssertEqual(parts.day, 18)
        XCTAssertEqual(parts.hour, 15)
        XCTAssertEqual(parts.minute, 4)
        XCTAssertEqual(parts.second, 2)
        XCTAssertNil(CaptureInfoFormatter.captureDate("2026:02:31 00:00:00"))
        XCTAssertNil(CaptureInfoFormatter.captureDate("not-a-date"))
        XCTAssertNil(CaptureInfoReader.captureDate(in: [:]))
    }

    func testDimensionsAloneAreStillShown() {
        let info = CaptureInfoReader.parse([
            kCGImagePropertyPixelWidth: 800,
            kCGImagePropertyPixelHeight: 600
        ])
        XCTAssertEqual(info.lines, ["尺寸：800×600"])
        XCTAssertEqual(info.summary, "尺寸：800×600")
    }
}
