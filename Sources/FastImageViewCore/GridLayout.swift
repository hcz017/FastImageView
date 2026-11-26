import Foundation

public enum GridLayout {
    /// Matches `LazyVGrid` adaptive columns: as many as fit at `minimum`, without growing past `maximum`.
    public static func columnCount(availableWidth: Double, minimum: Double, maximum: Double, spacing: Double) -> Int {
        guard availableWidth > 0, minimum > 0 else { return 1 }
        let stride = minimum + spacing
        var count = max(1, Int(floor((availableWidth + spacing) / stride)))
        while count < 64 {
            let width = (availableWidth - Double(count - 1) * spacing) / Double(count)
            let next = count + 1
            let nextWidth = (availableWidth - Double(next - 1) * spacing) / Double(next)
            if width <= maximum || nextWidth < minimum { break }
            count = next
        }
        return count
    }

    /// Move by whole rows. A short last row still accepts a downward move from the row above.
    public static func rowIndex(from index: Int, count: Int, columns: Int, deltaRows: Int) -> Int {
        guard count > 0, columns > 0, index >= 0, index < count, deltaRows != 0 else { return index }
        let target = index + deltaRows * columns
        if target >= 0 && target < count { return target }
        if deltaRows > 0 {
            let currentRow = index / columns
            let lastRow = (count - 1) / columns
            if currentRow < lastRow { return count - 1 }
        }
        return index
    }
}

/// 网格每行张数。只有 11、9、7、5、3 五档。减号增加列数，加号减少列数。
/// 每一档用等分列宽铺满内容区，左右留白相同。捏合先连续变化，松手后停靠到最近的一档。
public enum GridColumnCount {
    /// 从密到疏，和减号到加号的方向一致。
    public static let counts = [11, 9, 7, 5, 3]
    public static let defaultCount = 7
    public static let defaultsKey = "gridColumnCount"

    public static func clamped(_ count: Int) -> Int {
        counts.min { lhs, rhs in
            let left = abs(lhs - count)
            let right = abs(rhs - count)
            if left == right { return lhs < rhs }
            return left < right
        } ?? defaultCount
    }

    /// `delta` 为负时缩略图变小（列数变多），为正时变大（列数变少）。
    public static func stepped(_ count: Int, by delta: Int) -> Int {
        let current = clamped(count)
        guard let index = counts.firstIndex(of: current) else { return defaultCount }
        let next = index + delta
        guard counts.indices.contains(next) else { return current }
        return counts[next]
    }

    public static func fittedTileWidth(columns: Int, availableWidth: Double, spacing: Double) -> Double {
        let columns = Double(max(columns, 1))
        return max(1, (availableWidth - (columns - 1) * spacing) / columns)
    }

    public static func scaledWidth(
        _ width: Double,
        magnification: Double,
        minimum: Double,
        maximum: Double
    ) -> Double {
        let lower = min(minimum, maximum)
        let upper = max(minimum, maximum)
        return min(max(width * (1 + magnification), lower), upper)
    }

    /// 松手后停到格子宽度最接近的一档，和加减号用的是同一组列数。
    public static func nearestCount(tileWidth: Double, availableWidth: Double, spacing: Double) -> Int {
        guard availableWidth > 0 else { return defaultCount }
        return counts.min { lhs, rhs in
            let left = abs(fittedTileWidth(columns: lhs, availableWidth: availableWidth, spacing: spacing) - tileWidth)
            let right = abs(fittedTileWidth(columns: rhs, availableWidth: availableWidth, spacing: spacing) - tileWidth)
            if left == right { return lhs < rhs }
            return left < right
        } ?? defaultCount
    }

    /// 显示张数最多的两档（11 列和 9 列）不叠加格式图标。
    public static func hidesFormatBadge(columns: Int) -> Bool {
        clamped(columns) >= 9
    }
}

public enum ThumbnailPrefetch {
    /// 视口上下各预取这么多行，大约覆盖屏幕外几百像素。
    public static let rows = 2

    /// 当前文件上下各 `rows` 行，不含它自己。列数不足时按 1 列算。
    public static func files(around file: ImageFile, in files: [ImageFile], columns: Int, rows: Int) -> [ImageFile] {
        guard rows > 0, let index = files.firstIndex(where: { $0.url == file.url }) else { return [] }
        let span = max(columns, 1) * rows
        let start = max(0, index - span)
        let end = min(files.count, index + 1 + span)
        return Array(files[start..<index]) + Array(files[(index + 1)..<end])
    }
}
