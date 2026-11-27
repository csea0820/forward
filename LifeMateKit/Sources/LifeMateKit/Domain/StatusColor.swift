import Foundation

/// 状态语义色板 token。视图只能通过这些 token 取色，
/// 避免同一状态在六处界面长成四个样子。
public enum StatusColor: String, Codable, Sendable {
    /// 主绿 `#5E7F6C`
    case sage
    /// 提醒琥珀 `#B9822F`
    case amber
    /// 中性琥珀，逾期专用：只表达「已过截止时间」，不表达失败
    case amberQuiet
    /// 灰米色，中性状态
    case neutral
    /// 领域色：蓝
    case slateblue
    /// 领域色：紫
    case mauve
}

/// 非法流转的统一错误。服务端返回 409，客户端本地防御时抛同一个类型。
public enum StatusTransitionError: Error, Hashable, Sendable {
    /// 目标：4.5.1 矩阵之外的边
    case illegalGoalTransition(GoalStatus, GoalStatus)
    /// 任务：4.5.2 矩阵之外的边，含被明确禁止的 in_progress -> todo
    case illegalTaskTransition(TaskStatus, TaskStatus)
    /// 逾期不接受写入
    case overdueIsNotWritable
    /// 两套枚举混用：目标接口收到任务值，或反之
    case mixedStatusDomain
    /// 只有用户能触发的边，AI 或系统不得代写
    case requiresUserAction(String)
    /// 时间戳与状态不自洽（4.5.3 / 4.5.4）
    case timestampMismatch(String)
}
