import Foundation

/// 三个状态时间戳，目标与任务共用同一套维护规则。
///
/// 规则来源：《数据库详细设计》4.5.3（任务）与 4.5.4（目标）。
/// 进入态必须写、离开态必须清空，不允许残留。
public struct StatusTimestamps: Codable, Hashable, Sendable {
    public var completedAt: Date?
    public var pausedAt: Date?
    public var abandonedAt: Date?

    public init(completedAt: Date? = nil, pausedAt: Date? = nil, abandonedAt: Date? = nil) {
        self.completedAt = completedAt
        self.pausedAt = pausedAt
        self.abandonedAt = abandonedAt
    }

    public static let empty = StatusTimestamps()
}

public extension StatusTimestamps {

    /// 写入某个状态对应的时间戳，并清空其余两个。
    /// 这是唯一允许改动这三个字段的路径，供 `GoalService.transition` / `TaskService.transition` 调用。
    func applying(status: TaskStatus, at date: Date) -> StatusTimestamps {
        var next = self
        switch status {
        case .completed:
            next.completedAt = date
            next.pausedAt = nil
            next.abandonedAt = nil
        case .paused:
            next.pausedAt = date
            next.completedAt = nil
            next.abandonedAt = nil
        case .abandoned:
            next.abandonedAt = date
            next.completedAt = nil
            next.pausedAt = nil
        case .todo, .inProgress:
            next.completedAt = nil
            next.pausedAt = nil
            next.abandonedAt = nil
        }
        return next
    }

    /// 与 `applying(status:at:)` 同规则，目标态复用同一实现，避免两套逻辑漂移。
    func applying(status: GoalStatus, at date: Date) -> StatusTimestamps {
        switch status {
        case .completed:     return applying(status: TaskStatus.completed, at: date)
        case .paused:        return applying(status: TaskStatus.paused, at: date)
        case .abandoned:     return applying(status: TaskStatus.abandoned, at: date)
        case .planning, .active, .needsRecovery:
            return applying(status: TaskStatus.todo, at: date)
        }
    }

    /// 4.5.3 / 4.5.4 矩阵逐条断言。
    func validate(taskStatus: TaskStatus) throws {
        try validate(requirement: Self.requirement(for: taskStatus))
    }

    func validate(goalStatus: GoalStatus) throws {
        try validate(requirement: Self.requirement(for: goalStatus))
    }

    private func validate(requirement: Requirement) throws {
        if let mustSet = requirement.mustSet, value(mustSet) == nil {
            throw StatusTransitionError.timestampMismatch("\(requirement.label) 必须写 \(mustSet.rawValue)")
        }
        for must in requirement.mustNil where value(must) != nil {
            throw StatusTransitionError.timestampMismatch("\(requirement.label) 必须清空 \(must.rawValue)")
        }
    }

    func value(_ field: Field) -> Date? {
        switch field {
        case .completed: return completedAt
        case .paused: return pausedAt
        case .abandoned: return abandonedAt
        }
    }

    enum Field: String, CaseIterable { case completed = "completed_at", paused = "paused_at", abandoned = "abandoned_at" }

    struct Requirement {
        let label: String
        let mustSet: Field?
        let mustNil: [Field]
    }

    /// todo / in_progress 三列全空；completed / paused / abandoned 恰好一列非空。
    static func requirement(for status: TaskStatus) -> Requirement {
        switch status {
        case .todo:       return Requirement(label: "todo", mustSet: nil, mustNil: [.completed, .paused, .abandoned])
        case .inProgress: return Requirement(label: "in_progress", mustSet: nil, mustNil: [.completed, .paused, .abandoned])
        case .completed:  return Requirement(label: "completed", mustSet: .completed, mustNil: [.paused, .abandoned])
        case .paused:     return Requirement(label: "paused", mustSet: .paused, mustNil: [.completed, .abandoned])
        case .abandoned:  return Requirement(label: "abandoned", mustSet: .abandoned, mustNil: [.completed, .paused])
        }
    }

    /// `needs_recovery` 由系统标记、用户确认，不写任何时间戳。
    static func requirement(for status: GoalStatus) -> Requirement {
        switch status {
        case .planning, .active, .needsRecovery:
            return Requirement(label: status.rawValue, mustSet: nil, mustNil: [.completed, .paused, .abandoned])
        case .completed: return requirement(for: TaskStatus.completed)
        case .paused:    return requirement(for: TaskStatus.paused)
        case .abandoned: return requirement(for: TaskStatus.abandoned)
        }
    }
}
