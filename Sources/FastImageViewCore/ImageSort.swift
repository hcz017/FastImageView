import Foundation

/// 网格、大图切换和对比都沿用这份顺序。
public enum ImageSort: String, CaseIterable, Equatable, Sendable {
    case filename
    case captureTime

    public static let defaultsKey = "imageSort"

    /// 缺失或非法值回退到文件名，和原来的列表顺序一致。
    public init(defaults: UserDefaults?, key: String = ImageSort.defaultsKey) {
        guard let raw = defaults?.string(forKey: key) else {
            self = .filename
            return
        }
        self = ImageSort(rawValue: raw) ?? .filename
    }

    public func save(to defaults: UserDefaults, key: String = ImageSort.defaultsKey) {
        defaults.set(rawValue, forKey: key)
    }
}

public enum ImageOrdering {
    /// 文件名用 Finder 自然顺序。拍摄时间从早到晚；没有拍摄时间的排在后面，彼此仍按文件名。
    public static func sorted(
        _ files: [ImageFile],
        by sort: ImageSort,
        captureDates: [URL: Date] = [:]
    ) -> [ImageFile] {
        switch sort {
        case .filename:
            return files.sorted(by: filenameAscending)
        case .captureTime:
            return files.sorted { lhs, rhs in
                switch (captureDates[lhs.url], captureDates[rhs.url]) {
                case let (left?, right?):
                    if left != right { return left < right }
                    return filenameAscending(lhs, rhs)
                case (.some, .none):
                    return true
                case (.none, .some):
                    return false
                case (.none, .none):
                    return filenameAscending(lhs, rhs)
                }
            }
        }
    }

    private static func filenameAscending(_ lhs: ImageFile, _ rhs: ImageFile) -> Bool {
        lhs.filename.localizedStandardCompare(rhs.filename) == .orderedAscending
    }
}
