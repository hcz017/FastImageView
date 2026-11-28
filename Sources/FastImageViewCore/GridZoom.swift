import Foundation

/// 网格缩放的纯计算：把「格子宽度」当成唯一可变的值，列数由宽度推出来。
///
/// 捏合时宽度连续变化、不吸附，松手后再停靠到最近的列数档位；加减号改的是档位，
/// 宽度由视图用弹簧过渡过去。视图按宽度逐帧重排网格，就能得到照片应用那种连续缩放。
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

    /// 最密（11 列）到最疏（3 列）之间的格子宽度，也是捏合能到达的两端。
    public static func widthRange(availableWidth: Double, spacing: Double) -> ClosedRange<Double> {
        guard let densest = GridColumnCount.counts.first,
              let sparsest = GridColumnCount.counts.last,
              availableWidth > 0
        else {
            return 1...1
        }
        let low = restingWidth(columns: densest, availableWidth: availableWidth, spacing: spacing)
        let high = restingWidth(columns: sparsest, availableWidth: availableWidth, spacing: spacing)
        let lower = max(1, min(low, high))
        return lower...max(lower, low, high)
    }

    public static func clampedWidth(_ width: Double, availableWidth: Double, spacing: Double) -> Double {
        let range = widthRange(availableWidth: availableWidth, spacing: spacing)
        return min(max(width, range.lowerBound), range.upperBound)
    }

    /// 捏合事件：按比例缩放并夹在两端档位之间。
    public static func magnifiedWidth(
        _ width: Double,
        magnification: Double,
        availableWidth: Double,
        spacing: Double
    ) -> Double {
        clampedWidth(width * (1 + magnification), availableWidth: availableWidth, spacing: spacing)
    }

    /// 松手停靠：取比例上最接近的档位，并给出该档位铺满时的宽度。
    public static func settled(
        _ width: Double,
        availableWidth: Double,
        spacing: Double
    ) -> (columns: Int, width: Double) {
        let columns = GridColumnCount.nearestCount(
            tileWidth: width,
            availableWidth: availableWidth,
            spacing: spacing
        )
        return (columns, restingWidth(columns: columns, availableWidth: availableWidth, spacing: spacing))
    }
}
