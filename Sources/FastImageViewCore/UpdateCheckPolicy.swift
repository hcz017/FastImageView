import Foundation

/// 自动更新相关的持久化键。`autoCheckUpdates` 缺席时视为开启。
public enum UpdatePreferences {
    public static let autoCheckKey = "autoCheckUpdates"
    public static let lastCheckKey = "updateLastCheckDate"
}

public enum UpdateCheckPolicy {
    /// 两次自动检查之间的最小间隔。
    public static let interval: TimeInterval = 24 * 60 * 60

    public static func shouldCheckAutomatically(enabled: Bool, lastCheck: Date?, now: Date) -> Bool {
        guard enabled else { return false }
        guard let lastCheck else { return true }
        return now.timeIntervalSince(lastCheck) >= interval
    }
}
