import XCTest
@testable import LifeMateKit

/// 任务状态流转：按边写。对应《数据库详细设计》4.5.2。
final class TaskStatusTransitionTests: XCTestCase {

    /// 11 条常规边。
    func testElevenRegularEdges() {
        let regular: [(TaskStatus, TaskStatus)] = [
            (.todo, .inProgress), (.todo, .paused), (.todo, .abandoned), (.todo, .completed),
            (.inProgress, .completed), (.inProgress, .paused), (.inProgress, .abandoned),
            (.paused, .todo), (.paused, .inProgress), (.paused, .abandoned),
            (.abandoned, .todo)
        ]
        XCTAssertEqual(regular.count, TaskTransitions.regularEdgeCount)
        for (from, to) in regular {
            XCTAssertTrue(TaskTransitions.canTransition(from, to: to),
                          "\(from.rawValue) -> \(to.rawValue) 必须合法")
        }
    }

    /// 第 12 条：completed -> in_progress，仅限用户误操作更正，必须记操作日志。
    func testCorrectionEdge() {
        XCTAssertTrue(TaskTransitions.canTransition(.completed, to: .inProgress))
        XCTAssertTrue(TaskTransitions.isCorrection(.init(.completed, .inProgress)))
        XCTAssertEqual(TaskTransitions.legalEdgeCount, TaskTransitions.regularEdgeCount + 1)
    }

    func testMatrixMatchesTable() {
        let table: [TaskStatus: Set<TaskStatus>] = [
            .todo: [.inProgress, .paused, .abandoned, .completed],
            .inProgress: [.completed, .paused, .abandoned],
            .paused: [.todo, .inProgress, .abandoned],
            .completed: [.inProgress],
            .abandoned: [.todo]
        ]
        XCTAssertEqual(TaskTransitions.matrix.count, TaskStatus.allCases.count)
        for status in TaskStatus.allCases {
            XCTAssertEqual(TaskTransitions.matrix[status], table[status], status.rawValue)
        }
    }

    /// 唯一被明确禁止的边：进行中不能退回未开始。
    func testInProgressNeverGoesBackToTodo() {
        XCTAssertFalse(TaskTransitions.canTransition(.inProgress, to: .todo))
        XCTAssertEqual(TaskTransitions.forbiddenEdges,
                       [TaskTransitions.Edge(.inProgress, .todo)])
    }

    func testEverythingElseIsIllegal() {
        var rejected = 0
        for from in TaskStatus.allCases {
            for to in TaskStatus.allCases where !TaskTransitions.canTransition(from, to: to) {
                rejected += 1
            }
        }
        XCTAssertEqual(rejected, 25 - TaskTransitions.legalEdgeCount)
    }

    /// 存储态 5 个、展示态 6 个，`overdue` 只存在于展示层。
    func testOverdueExistsOnlyInDisplayLayer() {
        XCTAssertEqual(TaskStatus.allCases.count, 5)
        XCTAssertEqual(TaskDisplayStatus.allCases.count, 6)
        XCTAssertNil(TaskDisplayStatus.overdue.storedStatus)
        XCTAssertFalse(TaskStatus.allCases.contains { $0.rawValue == "overdue" })
        XCTAssertThrowsError(try JSONDecoder().decode(TaskStatus.self, from: Data("\"overdue\"".utf8)),
                             "写入 overdue 必须 400")
    }

    /// 每个动作的目标态必须落在矩阵里，否则 allowed_actions 会渲染出非法按钮。
    func testEveryActionResultsInLegalStatus() {
        let actionsByStatus: [TaskStatus: [TaskAction]] = [
            .todo: [.start, .complete, .pause, .reschedule, .abandon, .edit],
            .inProgress: [.complete, .pause, .reschedule, .abandon, .edit],
            .paused: [.resume, .reopen, .abandon, .edit],
            .abandoned: [.reopen, .edit],
            .completed: [.correct, .edit]
        ]
        XCTAssertEqual(actionsByStatus.count, TaskStatus.allCases.count)
        for (status, actions) in actionsByStatus {
            for action in actions {
                guard let target = action.resultingStatus else { continue }
                XCTAssertTrue(TaskTransitions.canTransition(status, to: target),
                              "\(status.rawValue) 上的 \(action.rawValue) 会走到非法状态 \(target.rawValue)")
            }
        }
        // 同一动作在各态上的落点唯一：start/resume/correct 都指向 in_progress。
        XCTAssertTrue(TaskAction.start.resultingStatus == .inProgress)
        XCTAssertTrue(TaskAction.resume.resultingStatus == .inProgress)
        XCTAssertTrue(TaskAction.correct.resultingStatus == .inProgress)
        XCTAssertTrue(TaskAction.reopen.resultingStatus == .todo)
        XCTAssertNil(TaskAction.reschedule.resultingStatus)
    }

    /// 未知动作降级而不是解码失败，服务端加动作不要求客户端发版。
    func testUnknownActionDecodesGracefully() throws {
        let data = Data("[\"start\",\"share_to_calendar\"]".utf8)
        let decoded = try JSONDecoder().decode([TaskAction].self, from: data)
        XCTAssertEqual(decoded.count, 2)
        XCTAssertEqual(decoded[1], .unknown("share_to_calendar"))
        XCTAssertNil(decoded[1].resultingStatus)
    }

    func testAbandonedIsReversible() {
        XCTAssertTrue(TaskTransitions.canTransition(.abandoned, to: .todo))
    }
}
