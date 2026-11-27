import XCTest
@testable import LifeMateKit

/// 逾期展示 + 时间戳矩阵。对应 4.4.3 / 4.5.3 / 4.5.4。
final class DisplayStatusAndTimestampTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var past: Date { now.addingTimeInterval(-3 * 86_400) }
    private var future: Date { now.addingTimeInterval(3 * 86_400) }

    // MARK: - 4.4.3 逾期计算

    func testOverdueOnlyForTodoAndInProgressWithPastDue() {
        for status in [TaskStatus.todo, .inProgress] {
            XCTAssertEqual(DisplayStatusRule.compute(status: status, dueAt: past, now: now), .overdue)
            XCTAssertEqual(DisplayStatusRule.compute(status: status, dueAt: future, now: now),
                           TaskDisplayStatus(from: status))
        }
        for status in [TaskStatus.completed, .paused, .abandoned] {
            XCTAssertEqual(DisplayStatusRule.compute(status: status, dueAt: past, now: now),
                           TaskDisplayStatus(from: status),
                           "\(status.rawValue) 过期了也不进逾期")
        }
    }

    /// O5：due_at 为空 = 永不逾期。不得用 COALESCE 补默认截止时间。
    func testNilDueAtNeverOverdue() {
        for status in TaskStatus.allCases {
            XCTAssertEqual(DisplayStatusRule.compute(status: status, dueAt: nil, now: now),
                           TaskDisplayStatus(from: status))
            XCTAssertTrue(DisplayStatusRule.isExemptFromOverdue(status: status, dueAt: nil))
        }
    }

    /// 规则 1：暂停期间不触发逾期。
    func testPausedIsExempt() {
        XCTAssertTrue(DisplayStatusRule.isExemptFromOverdue(status: .paused, dueAt: past))
    }

    /// 规则 2：恢复已逾期的暂停任务必须先改期，否则恢复那一刻就显示逾期。
    func testResumeExpiredTaskRequiresReschedule() {
        XCTAssertTrue(DisplayStatusRule.resumeNeedsReschedule(currentStatus: .paused,
                                                             nextStatus: .inProgress,
                                                             dueAt: past, now: now))
        XCTAssertFalse(DisplayStatusRule.resumeNeedsReschedule(currentStatus: .paused,
                                                              nextStatus: .inProgress,
                                                              dueAt: future, now: now))
        XCTAssertFalse(DisplayStatusRule.resumeNeedsReschedule(currentStatus: .paused,
                                                              nextStatus: .inProgress,
                                                              dueAt: nil, now: now),
                       "无截止时间的任务恢复后也不算逾期")
    }

    /// 目标没有逾期态。
    func testGoalHasNoOverdueDisplay() {
        XCTAssertEqual(DisplayStatusRule.computeGoalDisplay(status: .active), .active)
        XCTAssertFalse(GoalStatus.allCases.map { $0.rawValue }.contains("overdue"))
    }

    // MARK: - 4.5.3 / 4.5.4 时间戳矩阵

    func testEnteringStateWritesExactlyOneTimestamp() {
        let cases: [(TaskStatus, StatusTimestamps.Field)] = [
            (.completed, .completed), (.paused, .paused), (.abandoned, .abandoned)
        ]
        for (status, field) in cases {
            let next = StatusTimestamps.empty.applying(status: status, at: now)
            XCTAssertNotNil(next.value(field))
            try? next.validate(taskStatus: status)
            for other in StatusTimestamps.Field.allCases where other != field {
                XCTAssertNil(next.value(other), "进入 \(status.rawValue) 必须清空 \(other.rawValue)")
            }
        }
        for status in [TaskStatus.todo, .inProgress] {
            let fromDirty = StatusTimestamps(completedAt: now, pausedAt: now, abandonedAt: now)
            let next = fromDirty.applying(status: status, at: now)
            XCTAssertEqual(next, .empty, "离开带时间戳的状态必须三列全清")
        }
    }

    func testTimestampMismatchIsCaught() {
        XCTAssertThrowsError(try StatusTimestamps.empty.validate(taskStatus: .completed))
        XCTAssertThrowsError(try StatusTimestamps(completedAt: now).validate(taskStatus: .paused))
        XCTAssertThrowsError(try StatusTimestamps(completedAt: now, pausedAt: now)
                                .validate(taskStatus: .completed))
        XCTAssertNoThrow(try StatusTimestamps(pausedAt: now).validate(taskStatus: .paused))
        XCTAssertNoThrow(try StatusTimestamps.empty.validate(taskStatus: .inProgress))
    }

    /// 目标矩阵（4.5.4）：needs_recovery 不写任何时间戳。
    func testGoalTimestampMatrix() {
        XCTAssertNoThrow(try StatusTimestamps.empty.validate(goalStatus: .needsRecovery))
        XCTAssertThrowsError(try StatusTimestamps(pausedAt: now).validate(goalStatus: .needsRecovery))
        XCTAssertNoThrow(try StatusTimestamps.empty.applying(status: GoalStatus.abandoned, at: now)
                            .validate(goalStatus: .abandoned))
        XCTAssertNoThrow(try StatusTimestamps.empty.applying(status: GoalStatus.completed, at: now)
                            .validate(goalStatus: .completed))
    }

    /// 每次状态变更产生一条 life_event，source 与实际触发方一致（原型测试清单第 4 条）。
    func testSideEventMatchesActor() {
        let user = StatusChangeActor.user
        let ai = StatusChangeActor.ai
        XCTAssertEqual(user.lifeEventSource, .user)
        XCTAssertEqual(ai.lifeEventSource, .ai)
        XCTAssertEqual(StatusChangeActor.system.lifeEventSource, .system)
    }

    /// 只有用户能触发的边，AI 代写必须被拒。
    func testAiCannotWriteUserOnlyEdge() {
        let edge = GoalTransitions.Edge(.active, .paused)
        XCTAssertThrowsError(try GoalTransitionGuard.perform(edge, by: .ai))
        XCTAssertNoThrow(try GoalTransitionGuard.perform(edge, by: .user))
        let suggestable = GoalTransitions.Edge(.active, .needsRecovery)
        XCTAssertNoThrow(try GoalTransitionGuard.perform(suggestable, by: .system),
                         "系统可标记待恢复")
    }
}
