import Foundation

/// 任务存储状态，5 个，**没有 overdue**。
/// 唯一口径：《数据库详细设计》4.4.2 / 4.5.2。
public enum TaskStatus: String, Codable, CaseIterable, Sendable {
    case todo
    case inProgress = "in_progress"
    case completed
    case paused
    case abandoned
}

/// 任务展示状态，6 个。`overdue` 由服务端按 `due_at` 动态计算后下发。
///
/// 硬约束：
/// - 客户端不比较时间戳、不自行推断逾期（PRD 3.3.2、原型 04 节红线）。
/// - `overdue` 没有对应的写入类型，任何 `status = overdue` 的请求必须 400。
/// - `due_at` 为空的任务永不进入 overdue，这是正式语义，不得用 COALESCE 补默认值。
public enum TaskDisplayStatus: String, Codable, CaseIterable, Sendable {
    case todo
    case inProgress = "in_progress"
    case completed
    case paused
    case abandoned
    case overdue

    /// 展示态回落到存储态。`overdue` 本身不是存储态，必须由服务端一并下发 `status`。
    public var storedStatus: TaskStatus? {
        switch self {
        case .overdue: return nil
        case .todo: return .todo
        case .inProgress: return .inProgress
        case .completed: return .completed
        case .paused: return .paused
        case .abandoned: return .abandoned
        }
    }
}

public extension TaskStatus {
    /// 展示文案与色板，与目标状态分列：两套枚举不得混用。
    var displayLabel: String {
        switch self {
        case .todo:       return "未开始"
        case .inProgress: return "进行中"
        case .completed:  return "已完成"
        case .paused:     return "已暂停"
        case .abandoned:  return "已放弃"
        }
    }

    var colorToken: StatusColor {
        switch self {
        case .todo:       return .neutral
        case .inProgress: return .sage
        case .completed:  return .sage
        case .paused:     return .neutral
        case .abandoned:  return .neutral
        }
    }
}

public extension TaskDisplayStatus {
    var displayLabel: String {
        switch self {
        case .overdue: return "已过截止时间"
        default: return storedStatus!.displayLabel
        }
    }

    /// 逾期只用中性琥珀色，禁止红色、禁止红点（防焦虑红线）。
    var colorToken: StatusColor {
        if self == .overdue { return .amberQuiet }
        return storedStatus!.colorToken
    }
}

/// 任务状态流转的唯一事实来源，《数据库详细设计》4.5.2 逐边一致。
public enum TaskTransitions {

    /// 11 条常规边 + 1 条误操作更正边 = 12。
    public static let matrix: [TaskStatus: Set<TaskStatus>] = [
        .todo:       [.inProgress, .paused, .abandoned, .completed],
        .inProgress: [.completed, .paused, .abandoned],
        .paused:     [.todo, .inProgress, .abandoned],
        .abandoned:  [.todo],
        .completed:  [.inProgress]
    ]

    /// 常规边数，不含 `completed -> inProgress` 这条更正边。
    public static let regularEdgeCount = 11

    public static var legalEdgeCount: Int {
        matrix.values.reduce(0) { $0 + $1.count }
    }

    /// 唯一被明确禁止的边：进行中不能退回未开始。
    public static let forbiddenEdges: Set<Edge> = [Edge(.inProgress, .todo)]

    /// `overdue` 不接受写入。
    public static func canTransition(_ from: TaskStatus, to to_: TaskStatus) -> Bool {
        matrix[from]?.contains(to_) ?? false
    }

    /// 更正边只用于用户误操作，必须记操作日志。
    public static let correctionEdge = Edge(.completed, .inProgress)

    public static func isCorrection(_ edge: Edge) -> Bool {
        edge == correctionEdge
    }

    public struct Edge: Hashable, Sendable {
        public let from: TaskStatus
        public let to: TaskStatus
        public init(_ from: TaskStatus, _ to: TaskStatus) {
            self.from = from
            self.to = to
        }
    }
}

/// 服务端下发的 `allowed_actions` 元素。视图按数组渲染按钮，不再写第二套 if-else。
public enum TaskAction: Hashable, Sendable {
    case start
    case complete
    case pause
    case resume
    case reopen
    case correct
    case reschedule
    case abandon
    case edit
    case unknown(String)

    /// 触发后的目标存储态；不改变状态的动作为 nil。
    public var resultingStatus: TaskStatus? {
        switch self {
        case .start, .resume, .correct: return .inProgress
        case .complete:                 return .completed
        case .pause:                    return .paused
        case .reopen:                   return .todo
        case .abandon:                  return .abandoned
        case .reschedule, .edit, .unknown: return nil
        }
    }

    public var label: String {
        switch self {
        case .start:     return "开始"
        case .complete:  return "完成"
        case .pause:     return "暂停"
        case .resume:    return "继续"
        case .reopen:    return "重新开启"
        case .correct:   return "撤销完成"
        case .reschedule: return "改期"
        case .abandon:   return "放弃"
        case .edit:      return "编辑"
        case .unknown(let raw): return raw
        }
    }

    var rawValue: String {
        switch self {
        case .start: return "start"
        case .complete: return "complete"
        case .pause: return "pause"
        case .resume: return "resume"
        case .reopen: return "reopen"
        case .correct: return "correct"
        case .reschedule: return "reschedule"
        case .abandon: return "abandon"
        case .edit: return "edit"
        case .unknown(let raw): return raw
        }
    }
}

extension TaskAction: Codable {
    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = TaskAction(raw)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    /// 未知取值降级为 `.unknown`，服务端加动作不需要客户端同步发版。
    public init(_ raw: String) {
        switch raw {
        case "start": self = .start
        case "complete": self = .complete
        case "pause": self = .pause
        case "resume": self = .resume
        case "reopen": self = .reopen
        case "correct": self = .correct
        case "reschedule": self = .reschedule
        case "abandon": self = .abandon
        case "edit": self = .edit
        default: self = .unknown(raw)
        }
    }
}
