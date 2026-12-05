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
    ///
    /// 排序键预先算好再比较：`localizedStandardCompare` 每次比较都要做本地化处理，
    /// 50,000 个文件仅排序就要约 270ms；预计算的自然键只要约 50ms。
    public static func sorted(
        _ files: [ImageFile],
        by sort: ImageSort,
        direction: ImageSortDirection = .ascending,
        captureDates: [URL: Date] = [:]
    ) -> [ImageFile] {
        let ascending = direction == .ascending
        // 只排下标：把 ImageFile 放进排序元组会让大数组的移动/缓存成本翻几倍。
        let keys = files.map { sortKey($0.filename) }
        let order: [Int]
        switch sort {
        case .filename:
            order = files.indices.sorted { lhs, rhs in
                if keys[lhs] == keys[rhs] { return lhs < rhs }
                return ascending ? keys[lhs] < keys[rhs] : keys[lhs] > keys[rhs]
            }
        case .captureTime:
            let dates = files.map { captureDates[$0.url] }
            order = files.indices.sorted { lhs, rhs in
                switch (dates[lhs], dates[rhs]) {
                case let (left?, right?):
                    if left != right { return ascending ? left < right : left > right }
                case (.some, .none):
                    return true
                case (.none, .some):
                    return false
                case (.none, .none):
                    break
                }
                if keys[lhs] == keys[rhs] { return lhs < rhs }
                return ascending ? keys[lhs] < keys[rhs] : keys[lhs] > keys[rhs]
            }
        }
        return order.map { files[$0] }
    }

    /// Finder 风格的自然排序键：大小写、变音符号、全半角不敏感；
    /// 数字段按数值比较，位数相同（即前导零更少）的排在前面。
    ///
    /// 例：`IMG_2.jpg` < `IMG_10.jpg` < `IMG_010.jpg`。
    static func sortKey(_ filename: String) -> String {
        // 纯 ASCII 文件名只做 lowercased；folding + locale 会慢一个数量级。
        let folded: String
        if filename.unicodeScalars.allSatisfy(\.isASCII) {
            folded = filename.lowercased()
        } else {
            folded = filename.folding(
                options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                locale: Locale(identifier: "en_US_POSIX")
            )
        }
        var out = String()
        out.reserveCapacity(folded.utf8.count + 12)
        var digits = String()
        func flushDigits() {
            guard !digits.isEmpty else { return }
            let padding = max(0, 20 - digits.count)
            if padding > 0 {
                out.append(String(repeating: "0", count: padding))
            }
            out.append(digits)
            // 数值相同时，数字位数更少（前导零更少）的排前。
            let length = min(digits.count, 99)
            out.append(Character(UnicodeScalar(48 + length / 10)!))
            out.append(Character(UnicodeScalar(48 + length % 10)!))
            digits.removeAll(keepingCapacity: true)
        }
        for character in folded {
            if character.isNumber {
                digits.append(character)
            } else {
                flushDigits()
                out.append(character)
            }
        }
        flushDigits()
        return out
    }
}
