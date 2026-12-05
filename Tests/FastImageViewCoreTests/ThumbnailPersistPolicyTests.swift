import Foundation
import XCTest
@testable import FastImageViewCore

/// 测试用定时器：手动执行待写回调，不依赖真实时间。
final class ManualFlushScheduler: ThumbnailFlushScheduling, @unchecked Sendable {
    private let lock = NSLock()
    private var work: (@Sendable () -> Void)?
    private var delays: [TimeInterval] = []

    func schedule(after seconds: TimeInterval, _ work: @escaping @Sendable () -> Void) {
        lock.lock()
        self.work = work
        delays.append(seconds)
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        work = nil
        lock.unlock()
    }

    var scheduledDelays: [TimeInterval] {
        lock.lock()
        defer { lock.unlock() }
        return delays
    }

    var pendingCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return work == nil ? 0 : 1
    }

    @discardableResult
    func runPending() -> Bool {
        lock.lock()
        let pending = work
        work = nil
        lock.unlock()
        pending?()
        return pending != nil
    }
}

final class ThumbnailPersistPolicyTests: XCTestCase {
    func testDefaultsFlushAtSixtyFourWritesOrOneIdleSecond() {
        let policy = ThumbnailPersistPolicy()
        XCTAssertEqual(policy.maxPendingWrites, 64)
        XCTAssertEqual(policy.idleFlushInterval, 1.0)
        XCTAssertFalse(policy.shouldFlushNow(pendingWrites: 63))
        XCTAssertTrue(policy.shouldFlushNow(pendingWrites: 64))
        XCTAssertFalse(policy.shouldFlushAfterIdle(secondsSinceLastWrite: 0.99))
        XCTAssertTrue(policy.shouldFlushAfterIdle(secondsSinceLastWrite: 1.0))
    }

    func testCustomPolicyClampsToSaneValues() {
        let policy = ThumbnailPersistPolicy(maxPendingWrites: 0, idleFlushInterval: -5)
        XCTAssertEqual(policy.maxPendingWrites, 1)
        XCTAssertEqual(policy.idleFlushInterval, 0)
        XCTAssertTrue(policy.shouldFlushNow(pendingWrites: 1))
        XCTAssertTrue(policy.shouldFlushAfterIdle(secondsSinceLastWrite: 0))
    }
}
