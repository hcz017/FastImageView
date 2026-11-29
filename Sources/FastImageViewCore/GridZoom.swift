import Foundation

/// 网格缩放的纯计算：格子宽度由当前档位换算，列数由宽度推出来。
public enum GridZoom {
    /// 某一档位刚好铺满内容区时的格子宽度。
    public static func restingWidth(columns: Int, availableWidth: Double, spacing: Double) -> Double {
        GridColumnCount.fittedTileWidth(columns: columns, availableWidth: availableWidth, spacing: spacing)
    }

    /// 固定格子宽度时能放下的列数。和 `LazyVGrid` 的 `.adaptive(minimum:maximum:)` 规则一致。
    public static func columnCount(tileWidth: Double, availableWidth: Double, spacing: Double) -> Int {
        guard availableWidth > 0, tileWidth > 0 else { return 1 }
        // 恰好铺满时浮点误差可能落在档位下方一点点，加一个极小量避免少算一列。
        let fit = (availableWidth + spacing) / (tileWidth + spacing)
        return max(1, Int(floor(fit + 1e-9)))
    }
}
