import Foundation

/// 网格里图片的显示方式。两种模式的格子都是正方形，只切换图片的填充方式。
/// - `original`：按原比例完整显示图片，必要时在格子里留白。
/// - `fillSquare`：图片裁剪后填满整格。
/// UserDefaults 读写模式对齐 `AppearancePreference`：纯值类型 + 可注入 defaults。
public enum GridImageDisplay: String, CaseIterable, Sendable {
    case original
    case fillSquare

    public static let defaultsKey = "gridImageDisplay"
    public static let defaultMode: GridImageDisplay = .fillSquare

    /// 缺失或非法值一律回退到占满单格。
    public init(defaults: UserDefaults, key: String = GridImageDisplay.defaultsKey) {
        self = defaults.string(forKey: key).flatMap(GridImageDisplay.init(rawValue:)) ?? .defaultMode
    }

    public func save(to defaults: UserDefaults, key: String = GridImageDisplay.defaultsKey) {
        defaults.set(rawValue, forKey: key)
    }

    /// 在两种模式之间切换。
    public var toggled: GridImageDisplay {
        switch self {
        case .original: return .fillSquare
        case .fillSquare: return .original
        }
    }

    /// 是否让图片裁剪后填满正方形格子。
    public var fillsCell: Bool { self == .fillSquare }
}
