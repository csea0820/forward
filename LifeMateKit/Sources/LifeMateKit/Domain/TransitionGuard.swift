import Foundation

/// 状态变更的触发方。每次变更必须产生 1 条 `life_events`，
/// 且 `source` 与此处取值一致（原型 04 节测试清单第 4 条）。
public enum StatusChangeActor: String, Codable, CaseIterable, Sendable {
    case user
    case ai
    case system

    public var lifeEventSource: LifeEventSource {
        switch self {
        case .user: return .user
        case .ai: return .ai
        case .system: return .system
        }
    }

    /// 只有用户能做的动作，AI 与系统一律不得代写。
    public var canWriteUserOnlyEdges: Bool { self == .user }
}

/// `life_events.source`，取值与《数据库详细设计》5.1.1 的 CHECK 一致。
public enum LifeEventSource: String, Codable, CaseIterable, Sendable {
    case user, ai, system
}

/// `life_events.status`，pending 表示 AI 抽取待用户确认，rejected 不入事实层。
public enum LifeEventStatus: String, Codable, CaseIterable, Sendable {
    case confirmed, pending, rejected
}

/// 目标状态写入的唯一入口守卫。视图与 ViewModel 都通过它，不再各写一套 if-else。
public enum GoalTransitionGuard {

    public static func validate(_ edge: GoalTransitions.Edge) throws {
        guard GoalTransitions.canTransition(edge.from, to: edge.to) else {
            throw StatusTransitionError.illegalGoalTransition(edge.from, edge.to)
        }
    }

    public static func perform(_ edge: GoalTransitions.Edge, by actor: StatusChangeActor) throws {
        try validate(edge)
        if GoalTransitions.userOnlyEdges.contains(edge), !actor.canWriteUserOnlyEdges {
            throw StatusTransitionError.requiresUserAction("\(edge.from.rawValue) -> \(edge.to.rawValue)")
        }
    }
}

/// 任务状态写入的唯一入口守卫。
public enum TaskTransitionGuard {

    /// 存储态变更。`overdue` 走不到这里，因为它没有对应的 `TaskStatus`。
    public static func apply(current: TaskStatus, action: TaskAction) throws -> TaskStatus {
        guard let target = action.resultingStatus else { return current }
        guard TaskTransitions.canTransition(current, to: target) else {
            throw StatusTransitionError.illegalTaskTransition(current, target)
        }
        return target
    }

    /// `allowed_actions` 的服务端等价实现，仅用于 MockBackend 与单测。
    /// 真机运行时按钮来自接口下发，不调用这里。
    public static func allowedActions(for status: TaskStatus,
                                      dueAt: Date? = nil) -> [TaskAction] {
        var actions: [TaskAction]
        switch status {
        case .todo:       actions = [.start, .complete, .pause, .abandon, .edit]
        case .inProgress: actions = [.complete, .pause, .abandon, .edit]
        case .paused:     actions = [.resume, .reopen, .abandon, .edit]
        case .abandoned:  actions = [.reopen, .edit]
        case .completed:  actions = [.correct, .edit]
        }
        if dueAt != nil, status == .todo || status == .inProgress {
            actions.insert(.reschedule, at: actions.count - 1)
        }
        if status == .paused, DisplayStatusRule.resumeNeedsReschedule(currentStatus: .paused,
                                                                     nextStatus: .inProgress,
                                                                     dueAt: dueAt,
                                                                     now: Date()) {
            actions.insert(.reschedule, at: 1)
        }
        return actions
    }
}
