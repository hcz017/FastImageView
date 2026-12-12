import CoreGraphics
import SwiftUI

/// 网格与大图共享的根坐标空间，用于换算过渡动画的起止位置。
enum HeroTransitionSpace {
    static let name = "FastImageView.hero"
}

/// 每个网格缩略图把「可见图片区域」发布到根坐标空间。
/// 只发布可见区域，占满单格模式下裁剪掉的部分不参与动画。
struct GridImageFramePreferenceKey: PreferenceKey {
    static var defaultValue: [URL: CGRect] = [:]

    static func reduce(value: inout [URL: CGRect], nextValue: () -> [URL: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

/// 一次网格 ↔ 大图切换的视觉快照。
struct HeroTransition {
    enum Phase {
        case entering
        case exiting
    }

    let phase: Phase
    let image: CGImage
    let startRect: CGRect
    var endRect: CGRect
    let token: UUID
}
