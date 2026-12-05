import Foundation

/// 磁盘索引的合并写策略：待写条目达到上限，或停止写入一段时间后落盘。
public struct ThumbnailPersistPolicy: Equatable, Sendable {
    /// 待写内容条目达到这个数量就立即安排一次写。
    public var maxPendingWrites: Int
    /// 最后一次内容变更后空闲这么久，就安排一次写。
    public var idleFlushInterval: TimeInterval

    public init(maxPendingWrites: Int = 64, idleFlushInterval: TimeInterval = 1.0) {
        self.maxPendingWrites = max(1, maxPendingWrites)
        self.idleFlushInterval = max(0, idleFlushInterval)
    }

    public func shouldFlushNow(pendingWrites: Int) -> Bool {
        pendingWrites >= maxPendingWrites
    }

    public func shouldFlushAfterIdle(secondsSinceLastWrite: TimeInterval) -> Bool {
        secondsSinceLastWrite >= idleFlushInterval
    }
}

/// 可注入的定时器，测试里用可控实现替代真实时间。
public protocol ThumbnailFlushScheduling: AnyObject, Sendable {
    /// 重新安排一次回调，之前未执行的回调会被取消。
    func schedule(after seconds: TimeInterval, _ work: @escaping @Sendable () -> Void)
    func cancel()
}

public final class DispatchThumbnailFlushScheduler: ThumbnailFlushScheduling, @unchecked Sendable {
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var pending: DispatchWorkItem?

    public init(queue: DispatchQueue = DispatchQueue(label: "local.FastImageView.flush", qos: .utility)) {
        self.queue = queue
    }

    public func schedule(after seconds: TimeInterval, _ work: @escaping @Sendable () -> Void) {
        lock.lock()
        pending?.cancel()
        let item = DispatchWorkItem(block: work)
        pending = item
        lock.unlock()
        queue.asyncAfter(deadline: .now() + max(0, seconds), execute: item)
    }

    public func cancel() {
        lock.lock()
        pending?.cancel()
        pending = nil
        lock.unlock()
    }
}
