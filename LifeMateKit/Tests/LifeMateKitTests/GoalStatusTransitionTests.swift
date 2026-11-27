import XCTest
@testable import LifeMateKit

/// 目标状态流转：按边写，不按页面写。对应《数据库详细设计》4.5.1。
final class GoalStatusTransitionTests: XCTestCase {

    /// 4.5.1 表格逐边列举，共 14 条。
    func testFourteenLegalEdges() {
        let legal: [(GoalStatus, GoalStatus)] = [
            (.planning, .active), (.planning, .abandoned),
            (.active, .paused), (.active, .needsRecovery),
            (.active, .completed), (.active, .abandoned),
            (.paused, .active), (.paused, .needsRecovery), (.paused, .abandoned),
            (.needsRecovery, .active), (.needsRecovery, .paused),
            (.needsRecovery, .completed), (.needsRecovery, .abandoned),
            (.abandoned, .active)
        ]
        XCTAssertEqual(legal.count, 14)
        XCTAssertEqual(GoalTransitions.legalEdgeCount, 14,
                       "矩阵边数与表格不一致，说明有人复制了一份枚举")
        for (from, to) in legal {
            XCTAssertTrue(GoalTransitions.canTransition(from, to: to),
                          "\(from.rawValue) -> \(to.rawValue) 必须合法")
        }
    }

    func testLegalEdgesAreExactlyTheTable() {
        let table: [GoalStatus: Set<GoalStatus>] = [
            .planning: [.active, .abandoned],
            .active: [.paused, .needsRecovery, .completed, .abandoned],
            .paused: [.active, .needsRecovery, .abandoned],
            .needsRecovery: [.active, .paused, .completed, .abandoned],
            .completed: [],
            .abandoned: [.active]
        ]
        XCTAssertEqual(GoalTransitions.matrix.count, GoalStatus.allCases.count,
                       "有状态没进矩阵，默认值会静默变成禁止流转")
        for status in GoalStatus.allCases {
            XCTAssertEqual(GoalTransitions.matrix[status], table[status], status.rawValue)
        }
    }

    /// 除 14 条边外的任意组合都必须拒绝，包括自环。
    func testEverythingElseIsIllegal() {
        var rejected = 0
        for from in GoalStatus.allCases {
            for to in GoalStatus.allCases {
                if GoalTransitions.canTransition(from, to: to) { continue }
                XCTAssertFalse(GoalTransitions.canTransition(from, to: to))
                rejected += 1
            }
        }
        XCTAssertEqual(rejected, 36 - 14, "6×6 减去 14 条合法边")
    }

    func testCompletedIsTerminal() {
        XCTAssertEqual(GoalTransitions.terminalStates, [.completed])
        for to in GoalStatus.allCases {
            XCTAssertFalse(GoalTransitions.canTransition(.completed, to: to))
        }
    }

    /// 核心场景：放弃过的目标可以重新拾起，不能设计成不可逆。
    func testAbandonedCanReopen() {
        XCTAssertTrue(GoalTransitions.canTransition(.abandoned, to: .active))
        XCTAssertEqual(GoalTransitions.matrix[.abandoned], [.active])
    }

    func testPausedOnlyByUser() {
        XCTAssertTrue(GoalTransitions.userOnlyEdges.contains(.init(.active, .paused)))
        XCTAssertFalse(GoalTransitions.systemSuggestableEdges.contains(.init(.active, .paused)),
                       "系统不能擅自把目标改成暂停")
    }

    func testCompletedRequiresUserConfirmation() {
        XCTAssertTrue(GoalTransitions.userOnlyEdges.contains(.init(.active, .completed)))
    }

    /// 系统可以标记待恢复，但列入 userOnly 之外，仍需确认后再生效。
    func testNeedsRecoveryIsSystemSuggestable() {
        for from in [GoalStatus.active, .paused] {
            let edge = GoalTransitions.Edge(from, .needsRecovery)
            XCTAssertTrue(GoalTransitions.systemSuggestableEdges.contains(edge))
            XCTAssertTrue(GoalTransitions.requiresUserConfirmation(edge))
        }
    }

    func testUserOnlyEdgesMatchPrototypePython() {
        let raw = GoalTransitions.userOnlyEdges.map { "\($0.from.rawValue)->\($0.to.rawValue)" }.sorted()
        XCTAssertEqual(raw, ["active->completed", "active->paused"])
    }

    /// 目标状态没有 overdue，任何接口都不该收到它。
    func testGoalStatusHasNoOverdue() {
        XCTAssertFalse(GoalStatus.allCases.contains { $0.rawValue == "overdue" })
        XCTAssertThrowsError(try JSONDecoder().decode(GoalStatus.self, from: Data("\"overdue\"".utf8)))
    }

    /// 两套枚举不得混用：目标接口收到任务值必须失败。
    func testGoalAndTaskEnumsAreNotInterchangeable() {
        for taskValue in ["todo", "in_progress"] {
            XCTAssertThrowsError(
                try JSONDecoder().decode(GoalStatus.self, from: Data("\"\(taskValue)\"".utf8)),
                "\(taskValue) 不是合法目标状态"
            )
        }
        for goalValue in ["planning", "needs_recovery"] {
            XCTAssertThrowsError(
                try JSONDecoder().decode(TaskStatus.self, from: Data("\"\(goalValue)\"".utf8))
            )
        }
    }
}
