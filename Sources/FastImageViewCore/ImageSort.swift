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

public enum ImageSortDirection: String, Equatable, Sendable {
    case ascending
    case descending

    public static let defaultsKey = "imageSortDirection"

    /// 缺失或非法值回退到升序，和原来的列表顺序一致。
    public init(defaults: UserDefaults?, key: String = ImageSortDirection.defaultsKey) {
        guard let raw = defaults?.string(forKey: key) else {
            self = .ascending
            return
        }
        self = ImageSortDirection(rawValue: raw) ?? .ascending
    }

    public func save(to defaults: UserDefaults, key: String = ImageSortDirection.defaultsKey) {
        defaults.set(rawValue, forKey: key)
    }
}

public enum ImageOrdering {
    /// 文件名用 Finder 自然顺序。拍摄时间升序从早到晚、降序从晚到早；没有拍摄时间的始终排在后面。
    public static func sorted(
        _ files: [ImageFile],
        by sort: ImageSort,
        direction: ImageSortDirection = .ascending,
        captureDates: [URL: Date] = [:]
    ) -> [ImageFile] {
        let ascending = direction == .ascending
        switch sort {
        case .filename:
            return files.sorted { filenameOrdered($0, $1, ascending: ascending) }
        case .captureTime:
            return files.sorted { lhs, rhs in
                switch (captureDates[lhs.url], captureDates[rhs.url]) {
                case let (left?, right?):
                    if left != right { return ascending ? left < right : left > right }
                    return filenameOrdered(lhs, rhs, ascending: ascending)
                case (.some, .none):
                    return true
                case (.none, .some):
                    return false
                case (.none, .none):
                    return filenameOrdered(lhs, rhs, ascending: ascending)
                }
            }
        }
    }

    private static func filenameOrdered(_ lhs: ImageFile, _ rhs: ImageFile, ascending: Bool) -> Bool {
        let order = lhs.filename.localizedStandardCompare(rhs.filename)
        return ascending ? order == .orderedAscending : order == .orderedDescending
    }
}
