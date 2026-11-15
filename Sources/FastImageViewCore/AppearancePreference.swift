import Foundation

/// 应用外观偏好：跟随系统、强制浅色、强制深色。
/// UserDefaults 读写模式对齐 RecentFolderList：纯值类型 + 可注入 defaults。
public enum AppearancePreference: String, CaseIterable, Sendable {
    case system
    case light
    case dark

    public static let defaultsKey = "appearancePreference"

    /// 缺失或非法值一律回退到跟随系统。
    public init(defaults: UserDefaults, key: String = AppearancePreference.defaultsKey) {
        self = defaults.string(forKey: key).flatMap(AppearancePreference.init(rawValue:)) ?? .system
    }

    public func save(to defaults: UserDefaults, key: String = AppearancePreference.defaultsKey) {
        defaults.set(rawValue, forKey: key)
    }
}
