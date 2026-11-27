import Foundation

/// 《数据库详细设计》4.4.3 的逾期计算规则。
///
/// 权威实现在服务端，客户端**只消费接口下发的 `display_status`**，
/// 不拿时间戳自己算。这份实现有两个用途：
/// 1. 无后端联调时的 MockBackend 复用同一规则，保证 mock 与真实语义一致；
/// 2. 让这条规则在 iOS 侧也有一条可运行的单测，防止展示层漂移。
/// 视图代码禁止调用本函数。
public enum DisplayStatusRule {

    public static func compute(status: TaskStatus,
                               dueAt: Date?,
                               now: Date) -> TaskDisplayStatus {
        guard !isExemptFromOverdue(status: status, dueAt: dueAt) else { return .init(from: status) }
        guard let dueAt = dueAt else { return .init(from: status) }
        return dueAt < now ? .overdue : .init(from: status)
    }

    /// 4.4.3 规则 1/3：completed、abandoned、paused 不计算逾期；`due_at` 为空永不逾期。
    public static func isExemptFromOverdue(status: TaskStatus, dueAt: Date?) -> Bool {
        if dueAt == nil { return true }
        switch status {
        case .completed, .abandoned, .paused: return true
        case .todo, .inProgress: return false
        }
    }

    /// 4.4.3 规则 2：恢复 paused 任务时，若 `due_at` 已过期，必须同时重新设置 `due_at`，
    /// 否则恢复的那一刻就进入逾期展示。
    public static func resumeNeedsReschedule(currentStatus: TaskStatus,
                                             nextStatus: TaskStatus,
                                             dueAt: Date?,
                                             now: Date) -> Bool {
        guard currentStatus == .paused, nextStatus != .paused else { return false }
        guard let dueAt = dueAt else { return false }
        return dueAt < now
    }

    /// 目标没有逾期态：超过 `target_date` 仍是 `active`。
    public static func computeGoalDisplay(status: GoalStatus) -> GoalStatus { status }
}

public extension TaskDisplayStatus {
    /// 存储态到展示态的一一映射，`overdue` 不在其中。
    init(from status: TaskStatus) {
        switch status {
        case .todo: self = .todo
        case .inProgress: self = .inProgress
        case .completed: self = .completed
        case .paused: self = .paused
        case .abandoned: self = .abandoned
        }
    }
}
