import Foundation

/// 目标状态（存储态）。唯一口径：《数据库详细设计》4.5.1 / PRD 3.3.1。
///
/// 目标没有逾期态：超过 `target_date` 仍是 `active`，
/// 是否进入 `needs_recovery` 由中断检测规则决定，不由客户端推断。
public enum GoalStatus: String, Codable, CaseIterable, Sendable {
    case planning
    case active
    case paused
    case needsRecovery = "needs_recovery"
    case completed
    case abandoned
}

/// 目标状态流转的唯一事实来源。
///
/// 客户端持有一份用于按钮渲染与本地防御性校验；服务端为权威校验方。
/// 两处必须与《数据库详细设计》4.5.1 的表格逐边一致，由
/// `GoalStatusTransitionTests` 按边断言，不允许散落 if-else。
public enum GoalTransitions {

    /// 14 条合法边。
    public static let matrix: [GoalStatus: Set<GoalStatus>] = [
        .planning:       [.active, .abandoned],
        .active:         [.paused, .needsRecovery, .completed, .abandoned],
        .paused:         [.active, .needsRecovery, .abandoned],
        .needsRecovery:  [.active, .paused, .completed, .abandoned],
        .completed:      [],
        .abandoned:      [.active]
    ]

    public static var legalEdgeCount: Int {
        matrix.values.reduce(0) { $0 + $1.count }
    }

    public static func canTransition(_ from: GoalStatus, to to_: GoalStatus) -> Bool {
        matrix[from]?.contains(to_) ?? false
    }

    /// 终态：没有任何出边。
    public static let terminalStates: Set<GoalStatus> = [.completed]

    /// 只能由用户主动触发的边，AI 可以建议但不能代写。
    /// 与原型《枚举落地》里的 `USER_ONLY` 逐边一致，也与服务端 `domain/status.py` 同源。
    public static let userOnlyEdges: Set<Edge> = [
        Edge(.active, .paused),
        Edge(.active, .completed)
    ]

    /// 系统可以标记 `needs_recovery`，但状态真正改变必须经用户确认。
    public static let systemSuggestableEdges: Set<Edge> = [
        Edge(.active, .needsRecovery),
        Edge(.paused, .needsRecovery)
    ]

    public struct Edge: Hashable, Sendable {
        public let from: GoalStatus
        public let to: GoalStatus
        public init(_ from: GoalStatus, _ to: GoalStatus) {
            self.from = from
            self.to = to
        }
    }

    public static func requiresUserConfirmation(_ edge: Edge) -> Bool {
        userOnlyEdges.contains(edge) || systemSuggestableEdges.contains(edge)
    }
}

/// 目标状态在界面上的展示文案。同一状态在六处界面必须完全一致。
public extension GoalStatus {
    var displayLabel: String {
        switch self {
        case .planning:      return "规划中"
        case .active:        return "进行中"
        case .paused:        return "暂停中"
        case .needsRecovery: return "待恢复"
        case .completed:     return "已完成"
        case .abandoned:     return "已放弃"
        }
    }

    /// 语义色板 token，由设计系统映射到具体色值。禁止在视图里写字面量色值。
    var colorToken: StatusColor {
        switch self {
        case .planning:      return .neutral
        case .active:        return .sage
        case .paused:        return .neutral
        case .needsRecovery: return .amber
        case .completed:     return .sage
        case .abandoned:     return .neutral
        }
    }
}
