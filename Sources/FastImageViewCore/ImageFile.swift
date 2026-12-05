import Foundation

public enum ImageFormat: String, CaseIterable, Equatable, Sendable {
    case jpeg, png, heic, gif, tiff, webp, bmp
    case nef, nrw, cr2, cr3, arw, sr2, srf, raf, orf, rw2, dng, pef

    public var isRaw: Bool {
        switch self {
        case .nef, .nrw, .cr2, .cr3, .arw, .sr2, .srf, .raf, .orf, .rw2, .dng, .pef:
            return true
        case .jpeg, .png, .heic, .gif, .tiff, .webp, .bmp:
            return false
        }
    }

    public var badge: String {
        switch self {
        case .jpeg: "JPG"
        case .png: "PNG"
        case .heic: "HEIC"
        case .gif: "GIF"
        case .tiff: "TIF"
        case .webp: "WEBP"
        case .bmp: "BMP"
        case .nef: "NEF"
        case .nrw: "NRW"
        case .cr2: "CR2"
        case .cr3: "CR3"
        case .arw: "ARW"
        case .sr2: "SR2"
        case .srf: "SRF"
        case .raf: "RAF"
        case .orf: "ORF"
        case .rw2: "RW2"
        case .dng: "DNG"
        case .pef: "PEF"
        }
    }

    private static let byExtension: [String: ImageFormat] = [
        "jpg": .jpeg, "jpeg": .jpeg, "png": .png, "heic": .heic, "heif": .heic,
        "gif": .gif, "tif": .tiff, "tiff": .tiff, "webp": .webp, "bmp": .bmp,
        "nef": .nef, "nrw": .nrw, "cr2": .cr2, "cr3": .cr3, "arw": .arw,
        "sr2": .sr2, "srf": .srf, "raf": .raf, "orf": .orf, "rw2": .rw2,
        "dng": .dng, "pef": .pef
    ]

    public static func from(filename: String) -> ImageFormat? {
        let ext = (filename as NSString).pathExtension.lowercased()
        guard !ext.isEmpty else { return nil }
        return byExtension[ext]
    }
}

public enum ICloudState: Equatable, Sendable {
    case notCloud
    case downloaded
    case notDownloaded

    public static func map(isUbiquitous: Bool, status: URLUbiquitousItemDownloadingStatus?) -> ICloudState {
        guard isUbiquitous else { return .notCloud }
        if status == .notDownloaded { return .notDownloaded }
        return .downloaded
    }
}

public struct ImageFile: Equatable, Identifiable, Sendable {
    public var id: URL { url }
    public var url: URL
    public var filename: String
    public var format: ImageFormat
    public var modificationDate: Date
    public var iCloudState: ICloudState
    /// 文件路径的缓存。`URL.path` 每次访问都要桥接/解码，50,000 个文件累计可达上百毫秒。
    public let path: String

    public init(
        url: URL,
        filename: String,
        format: ImageFormat,
        modificationDate: Date,
        iCloudState: ICloudState,
        path: String? = nil
    ) {
        self.url = url
        self.filename = filename
        self.format = format
        self.modificationDate = modificationDate
        self.iCloudState = iCloudState
        self.path = path ?? url.path
    }
}
