import Foundation
import LifeMateKit

// 传输层 DTO，字段逐字对齐原型《数据契约》三段 JSON：
//   · GET  /v1/home                      原型 636–680 行
//   · GET  /v1/goals/{goal_id}           原型 1117–1200 行
//   · POST /v1/chat (SSE) + drafts/commit 原型 1638–1740 行
//
// 硬约束（勿在视图层绕过）：
//   1. snake_case 一律通过显式 CodingKeys 映射到 camelCase，不用全局
//      convertFromSnakeCase，避免字段改名时静默错位。
//   2. 状态字段一律用 LifeMateKit 枚举（GoalStatus / TaskStatus /
//      TaskDisplayStatus / LifeEventSource / LifeEventStatus / TaskAction），
//      禁止裸 String。协议里没有 kit 类型的（阶段态、记忆类型、草案类型、
//      事件类型）在本文件内定义同名枚举，并保留 unknown 降级分支。
//   3. `display_status` 是服务端下发的只读值，客户端不写、不推断；
//      `DisplayStatusRule` 只允许 MockBackend 与单测调用，视图禁止调用。

// MARK: - JSON 装配

/// 唯一使用的编解码器。真机与 mock 共用，避免两套日期口径。
enum LMJSON {

    static func makeDecoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .lenientISO8601
        return d
    }

    static func makeEncoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }

    /// 契约里同时出现 `2026-11-20T12:00:00Z`（TIMESTAMPTZ）与
    /// `2026-10-08`（DATE），因此按字符串宽松解析，两种都吃。
    static let decoder: JSONDecoder = makeDecoder()
    static let encoder: JSONEncoder = makeEncoder()
}

extension JSONDecoder.DateDecodingStrategy {
    static var lenientISO8601: JSONDecoder.DateDecodingStrategy {
        .custom { decoder -> Date in
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            if let date = LMJSONParser.instant(raw) { return date }
            if let day = LMJSONParser.day(raw) { return day }
            throw DecodingError.dataCorruptedError(in: container,
                                                   debugDescription: "不是 ISO8601 也不是 yyyy-MM-dd：\(raw)")
        }
    }
}

enum LMJSONParser {
    private static let withFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let plain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private static let dayOnly: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        f.isLenient = false
        return f
    }()

    static func instant(_ raw: String) -> Date? {
        withFraction.date(from: raw) ?? plain.date(from: raw)
    }

    static func day(_ raw: String) -> Date? {
        dayOnly.date(from: raw)
    }
}

// MARK: - 通用枚举（kit 里没有对应类型的那些）

/// `milestones.status`，《数据库详细设计》4.3。
enum MilestoneStatus: String, Codable, CaseIterable, Sendable {
    case pending, active, completed, skipped
}

/// `life_events.event_type`，只列出契约与原型出现的取值，其余降级为 unknown。
/// 带关联值的枚举不能有原始值，因此线上取值走 `wireValue` / `init(rawValue:)`。
enum LifeEventType: Codable, Sendable, Hashable {
    case actionCompleted
    case goalCreated
    case goalResumed
    case motivationChange
    case lifeChange
    case statusChange
    case unknown(String)

    init(rawValue: String) {
        switch rawValue {
        case "action_completed": self = .actionCompleted
        case "goal_created": self = .goalCreated
        case "goal_resumed": self = .goalResumed
        case "motivation_change": self = .motivationChange
        case "life_change": self = .lifeChange
        case "status_change": self = .statusChange
        default: self = .unknown(rawValue)
        }
    }

    var wireValue: String {
        switch self {
        case .actionCompleted: return "action_completed"
        case .goalCreated: return "goal_created"
        case .goalResumed: return "goal_resumed"
        case .motivationChange: return "motivation_change"
        case .lifeChange: return "life_change"
        case .statusChange: return "status_change"
        case .unknown(let raw): return raw
        }
    }

    init(from decoder: Decoder) throws {
        self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(wireValue)
    }
}

/// `memories.memory_type`，原型取值 behavioral / goal_context / life_change。
enum MemoryType: Codable, Sendable, Hashable {
    case behavioral
    case goalContext
    case lifeChange
    case preference
    case unknown(String)

    init(rawValue: String) {
        switch rawValue {
        case "behavioral": self = .behavioral
        case "goal_context": self = .goalContext
        case "life_change": self = .lifeChange
        case "preference": self = .preference
        default: self = .unknown(rawValue)
        }
    }

    var wireValue: String {
        switch self {
        case .behavioral: return "behavioral"
        case .goalContext: return "goal_context"
        case .lifeChange: return "life_change"
        case .preference: return "preference"
        case .unknown(let raw): return raw
        }
    }

    init(from decoder: Decoder) throws {
        self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(wireValue)
    }
}

/// `life_events.status` 与 `written[].status` 的并集。
/// 同一字段名在不同表里取值域不同，因此这里做联合枚举而不是直接复用 kit。
enum RecordWriteStatus: String, Codable, Sendable {
    case confirmed, pending, rejected
    case todo
    case inProgress = "in_progress"
    case completed
    case paused
    case abandoned

    /// 能落回 kit 事件态的取值。
    var lifeEventStatus: LifeEventStatus? {
        switch self {
        case .confirmed: return .confirmed
        case .pending: return .pending
        case .rejected: return .rejected
        default: return nil
        }
    }

    /// 能落回 kit 任务存储态的取值。
    var taskStatus: TaskStatus? {
        switch self {
        case .todo: return .todo
        case .inProgress: return .inProgress
        case .completed: return .completed
        case .paused: return .paused
        case .abandoned: return .abandoned
        default: return nil
        }
    }
}

// MARK: - 事件（首页 A4 / 详情页 B6 共用）

/// `recent_events[]`。详情页比首页多一个 `duration_minutes`，可空即兼容两处。
struct LifeEventDTO: Codable, Identifiable, Sendable, Hashable {
    let eventID: UUID
    let eventType: LifeEventType
    let title: String
    let occurredAt: Date
    let source: LifeEventSource
    let status: LifeEventStatus
    /// 本地后端改名时要同步这里（详情页 B6 按 goal_title 过滤事件）。
    var goalTitle: String?
    let durationMinutes: Int?

    var id: UUID { eventID }

    enum CodingKeys: String, CodingKey {
        case eventID = "event_id"
        case eventType = "event_type"
        case title
        case occurredAt = "occurred_at"
        case source
        case status
        case goalTitle = "goal_title"
        case durationMinutes = "duration_minutes"
    }
}

// MARK: - GET /v1/home

/// 首页整包，一次请求出 A1–A9 全部区块。
struct HomeDTO: Codable, Sendable {
    let greeting: Greeting
    let companion: ProactiveCard?
    let focusGoals: [FocusGoal]
    let recentEvents: [LifeEventDTO]

    enum CodingKeys: String, CodingKey {
        case greeting
        case companion
        case focusGoals = "focus_goals"
        case recentEvents = "recent_events"
    }

    /// A1 问候语。文案由服务端模板决定，客户端只填时间。
    struct Greeting: Codable, Sendable, Hashable {
        let templateID: String
        let subtitle: String

        enum CodingKeys: String, CodingKey {
            case templateID = "template_id"
            case subtitle
        }
    }

    /// A2 主动触达卡；为 nil 时整块不渲染。
    struct ProactiveCard: Codable, Sendable, Hashable {
        let proactiveEventID: UUID
        let goalID: UUID
        let text: String
        let provenance: Provenance

        enum CodingKeys: String, CodingKey {
            case proactiveEventID = "proactive_event_id"
            case goalID = "goal_id"
            case text
            case provenance
        }

        struct Provenance: Codable, Sendable, Hashable {
            let memoryType: MemoryType
            let confidence: Double

            enum CodingKeys: String, CodingKey {
                case memoryType = "memory_type"
                case confidence
            }
        }
    }

    /// A3 焦点目标行。排序、是否置顶、是否显示进度条全部由服务端字段决定。
    struct FocusGoal: Codable, Identifiable, Sendable, Hashable {
        let goalID: UUID
        let title: String
        let status: GoalStatus
        /// 只读：目标没有逾期态，此处与 status 同源下发。
        let displayStatus: GoalStatus
        let domainColor: StatusColor
        let milestoneCaption: String
        let lastActivityAt: Date
        let progress: Double
        let nextTask: NextTask?

        var id: UUID { goalID }

        enum CodingKeys: String, CodingKey {
            case goalID = "goal_id"
            case title
            case status
            case displayStatus = "display_status"
            case domainColor = "domain_color"
            case milestoneCaption = "milestone_caption"
            case lastActivityAt = "last_activity_at"
            case progress
            case nextTask = "next_task"
        }

        struct NextTask: Codable, Identifiable, Sendable, Hashable {
            let taskID: UUID
            let title: String
            let displayStatus: TaskDisplayStatus

            var id: UUID { taskID }

            enum CodingKeys: String, CodingKey {
                case taskID = "task_id"
                case title
                case displayStatus = "display_status"
            }
        }
    }
}

// MARK: - GET /v1/goals（目标 Tab 列表）

/// 列表分组。原型未单列该接口契约，字段复用首页 `focus_goals[]` 口径，
/// 分组顺序与是否置顶由服务端决定，客户端不再自己排。
enum GoalListSection: String, Codable, CaseIterable, Sendable {
    case all
    case needsRecovery = "needs_recovery"
    case active
    case paused
    case completed
    case abandoned
}

struct GoalListDTO: Codable, Sendable {
    let section: GoalListSection
    let goals: [GoalListItem]

    enum CodingKeys: String, CodingKey {
        case section
        case goals
    }

    struct GoalListItem: Codable, Identifiable, Sendable, Hashable {
        let goalID: UUID
        let title: String
        let domainName: String
        let domainColor: StatusColor
        let status: GoalStatus
        let displayStatus: GoalStatus
        let milestoneCaption: String
        let lastActivityAt: Date
        let progress: Double
        /// 是否出现在首页焦点区，服务端算，客户端不参与判断。
        let inFocus: Bool
        let nextTask: HomeDTO.FocusGoal.NextTask?

        var id: UUID { goalID }

        enum CodingKeys: String, CodingKey {
            case goalID = "goal_id"
            case title
            case domainName = "domain_name"
            case domainColor = "domain_color"
            case status
            case displayStatus = "display_status"
            case milestoneCaption = "milestone_caption"
            case lastActivityAt = "last_activity_at"
            case progress
            case inFocus = "in_focus"
            case nextTask = "next_task"
        }
    }
}

// MARK: - GET /v1/goals/{goal_id}

/// 目标详情整包，对应 B1–B12 与浮层 C1–C9 的数据源。
struct GoalDetailDTO: Codable, Sendable {
    let goal: Goal
    let milestones: [Milestone]
    let tasks: [Task]
    let recentEvents: [LifeEventDTO]
    let activitySummary: ActivitySummary
    let memories: [MemoryRecordDTO]
    let nextStep: NextStepDTO?

    enum CodingKeys: String, CodingKey {
        case goal
        case milestones
        case tasks
        case recentEvents = "recent_events"
        case activitySummary = "activity_summary"
        case memories
        case nextStep = "next_step"
    }

    struct Goal: Codable, Identifiable, Sendable, Hashable {
        let id: UUID
        let title: String
        let domain: Domain
        let status: GoalStatus
        /// 只读，服务端下发；目标无逾期态。
        let displayStatus: GoalStatus
        let description: String?
        let motivation: String?
        let expectedOutcome: String?
        let startDate: Date?
        let targetDate: Date?
        /// 仅展示，且不得着红色。
        let overdueDays: Int?
        /// 仅 needs_recovery 有值。
        let idleDays: Int?
        let progress: Double
        let timestamps: StatusTimestampsDTO

        enum CodingKeys: String, CodingKey {
            case id
            case title
            case domain
            case status
            case displayStatus = "display_status"
            case description
            case motivation
            case expectedOutcome = "expected_outcome"
            case startDate = "start_date"
            case targetDate = "target_date"
            case overdueDays = "overdue_days"
            case idleDays = "idle_days"
            case progress
            case timestamps
        }

        struct Domain: Codable, Sendable, Hashable {
            let name: String
            let color: StatusColor
        }
    }

    /// kit 的 `StatusTimestamps` 是 camelCase 编解码，契约是 snake_case，
    /// 因此在传输层做一层键名映射，域模型保持不动。
    struct StatusTimestampsDTO: Codable, Sendable, Hashable {
        let completedAt: Date?
        let pausedAt: Date?
        let abandonedAt: Date?

        enum CodingKeys: String, CodingKey {
            case completedAt = "completed_at"
            case pausedAt = "paused_at"
            case abandonedAt = "abandoned_at"
        }

        var domain: StatusTimestamps {
            StatusTimestamps(completedAt: completedAt, pausedAt: pausedAt, abandonedAt: abandonedAt)
        }

        init(completedAt: Date? = nil, pausedAt: Date? = nil, abandonedAt: Date? = nil) {
            self.completedAt = completedAt
            self.pausedAt = pausedAt
            self.abandonedAt = abandonedAt
        }

        init(_ timestamps: StatusTimestamps) {
            self.completedAt = timestamps.completedAt
            self.pausedAt = timestamps.pausedAt
            self.abandonedAt = timestamps.abandonedAt
        }
    }

    struct Milestone: Codable, Identifiable, Sendable, Hashable {
        let id: UUID
        let title: String
        let status: MilestoneStatus
        let startDate: Date?
        let targetDate: Date?
        let taskTotal: Int
        let taskDone: Int

        enum CodingKeys: String, CodingKey {
            case id
            case title
            case status
            case startDate = "start_date"
            case targetDate = "target_date"
            case taskTotal = "task_total"
            case taskDone = "task_done"
        }
    }

    /// `allowed_actions` 由服务端下发，视图按数组渲染按钮，不再写第二套 if-else。
    struct Task: Codable, Identifiable, Sendable, Hashable {
        let id: UUID
        /// 《数据库详细设计》437 行：`milestone_id` 可空。
        /// 手动新建任务允许先不选阶段，别逼用户凭空造一个阶段。
        let milestoneID: UUID?
        let title: String
        let status: TaskStatus
        let displayStatus: TaskDisplayStatus
        let estimatedMinutes: Int
        let startAt: Date?
        let dueAt: Date?
        let overdueDays: Int?
        let allowedActions: [TaskAction]

        enum CodingKeys: String, CodingKey {
            case id
            case milestoneID = "milestone_id"
            case title
            case status
            case displayStatus = "display_status"
            case estimatedMinutes = "estimated_minutes"
            case startAt = "start_at"
            case dueAt = "due_at"
            case overdueDays = "overdue_days"
            case allowedActions = "allowed_actions"
        }
    }

    struct ActivitySummary: Codable, Sendable, Hashable {
        let last30dCount: Int
        let caption: String

        enum CodingKeys: String, CodingKey {
            case last30dCount = "last_30d_count"
            case caption
        }
    }
}

/// `memories[]`，B7「AI 对你的理解」区块。
struct MemoryRecordDTO: Codable, Identifiable, Sendable, Hashable {
    let id: UUID
    let memoryType: MemoryType
    let content: String
    let confidence: Double
    let validUntil: Date?
    let evidence: Evidence

    enum CodingKeys: String, CodingKey {
        case id
        case memoryType = "memory_type"
        case content
        case confidence
        case validUntil = "valid_until"
        case evidence
    }

    struct Evidence: Codable, Sendable, Hashable {
        let eventIDs: [UUID]
        let computation: String

        enum CodingKeys: String, CodingKey {
            case eventIDs = "event_ids"
            case computation
        }
    }
}

/// `next_step`，按目标状态只出一组，禁止并列两个 CTA。
struct NextStepDTO: Codable, Sendable {
    let kind: Kind
    let text: String
    let taskID: UUID?
    let planChange: PlanChange?

    enum CodingKeys: String, CodingKey {
        case kind
        case text
        case taskID = "task_id"
        case planChange = "plan_change"
    }

    enum Kind: Codable, Sendable, Hashable {
        case minimalAction
        case resumePlan
        case startTalk
        case review
        case unknown(String)

        init(rawValue: String) {
            switch rawValue {
            case "minimal_action": self = .minimalAction
            case "resume_plan": self = .resumePlan
            case "start_talk": self = .startTalk
            case "review": self = .review
            default: self = .unknown(rawValue)
            }
        }

        var wireValue: String {
            switch self {
            case .minimalAction: return "minimal_action"
            case .resumePlan: return "resume_plan"
            case .startTalk: return "start_talk"
            case .review: return "review"
            case .unknown(let raw): return raw
            }
        }

        init(from decoder: Decoder) throws {
            self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            try container.encode(wireValue)
        }
    }

    /// 原计划 → 建议计划，必须并排展示。
    struct PlanChange: Codable, Sendable, Hashable {
        let from: String
        let to: String
    }
}

// MARK: - 状态变更响应

/// `POST /v1/goals/{goal_id}/status` 的响应：局部刷新，不重拉整页。
struct GoalStatusMutationDTO: Codable, Sendable {
    let goalID: UUID
    let status: GoalStatus
    let displayStatus: GoalStatus
    let timestamps: GoalDetailDTO.StatusTimestampsDTO
    let idleDays: Int?
    let event: LifeEventDTO?

    enum CodingKeys: String, CodingKey {
        case goalID = "goal_id"
        case status
        case displayStatus = "display_status"
        case timestamps
        case idleDays = "idle_days"
        case event
    }
}

/// `POST /v1/tasks/{task_id}/status` 的响应。
/// 逾期展示态随 due_at 变化，因此改期动作也要回传 display_status。
struct TaskMutationDTO: Codable, Sendable {
    let taskID: UUID
    let status: TaskStatus
    let displayStatus: TaskDisplayStatus
    let overdueDays: Int?
    let dueAt: Date?
    let startAt: Date?
    let timestamps: GoalDetailDTO.StatusTimestampsDTO
    let allowedActions: [TaskAction]

    enum CodingKeys: String, CodingKey {
        case taskID = "task_id"
        case status
        case displayStatus = "display_status"
        case overdueDays = "overdue_days"
        case dueAt = "due_at"
        case startAt = "start_at"
        case timestamps
        case allowedActions = "allowed_actions"
    }
}

// MARK: - POST /v1/chat

/// SSE 事件里的草案卡类型。原型出现 action_draft，其余按意图命名。
enum DraftKind: Codable, Sendable, Hashable {
    case actionDraft
    case goalDraft
    case planDraft
    case recoveryDraft
    case reflectionDraft
    case memoryDraft
    case unknown(String)

    init(rawValue: String) {
        switch rawValue {
        case "action_draft": self = .actionDraft
        case "goal_draft": self = .goalDraft
        case "plan_draft": self = .planDraft
        case "recovery_draft": self = .recoveryDraft
        case "reflection_draft": self = .reflectionDraft
        case "memory_draft": self = .memoryDraft
        default: self = .unknown(rawValue)
        }
    }

    var wireValue: String {
        switch self {
        case .actionDraft: return "action_draft"
        case .goalDraft: return "goal_draft"
        case .planDraft: return "plan_draft"
        case .recoveryDraft: return "recovery_draft"
        case .reflectionDraft: return "reflection_draft"
        case .memoryDraft: return "memory_draft"
        case .unknown(let raw): return raw
        }
    }

    init(from decoder: Decoder) throws {
        self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(wireValue)
    }
}

/// `card.draft` 事件体。`write_preview` 由服务端生成，客户端原样渲染。
struct DraftCardDTO: Codable, Identifiable, Sendable {
    let kind: DraftKind
    let draftID: UUID
    let fields: [DraftFieldDTO]
    let writePreview: [String]

    var id: UUID { draftID }

    enum CodingKeys: String, CodingKey {
        case kind
        case draftID = "draft_id"
        case fields
        case writePreview = "write_preview"
    }
}

/// 草案字段。`origin` 说明值从哪来：用户原话 / AI 推断 / 缺失。
struct DraftFieldDTO: Codable, Sendable, Hashable {
    let key: String
    let value: DraftValue?
    let candidates: [Candidate]?
    let origin: Origin?

    enum CodingKeys: String, CodingKey {
        case key
        case value
        case candidates
        case origin
    }

    struct Candidate: Codable, Sendable, Hashable {
        let goalID: UUID
        let title: String

        enum CodingKeys: String, CodingKey {
            case goalID = "goal_id"
            case title
        }
    }

    enum Origin: Codable, Sendable, Hashable {
        case quote
        case inferred
        case absent
        case unknown(String)

        init(rawValue: String) {
            switch rawValue {
            case "quote": self = .quote
            case "inferred": self = .inferred
            case "absent": self = .absent
            default: self = .unknown(rawValue)
            }
        }

        var wireValue: String {
            switch self {
            case .quote: return "quote"
            case .inferred: return "inferred"
            case .absent: return "absent"
            case .unknown(let raw): return raw
            }
        }

        init(from decoder: Decoder) throws {
            self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            try container.encode(wireValue)
        }
    }
}

/// 草案字段值的联合类型。解码时先试 UUID 再试字符串，
/// 因为 `goal_id` 与 `content` 在 JSON 里同为字符串。
enum DraftValue: Codable, Sendable, Hashable {
    case uuid(UUID)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case string(String)
    case date(Date)

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let i = try? c.decode(Int.self) { self = .int(i); return }
        if let b = try? c.decode(Bool.self) { self = .bool(b); return }
        if let d = try? c.decode(Double.self) { self = .double(d); return }
        let s = try c.decode(String.self)
        if let uuid = UUID(uuidString: s) { self = .uuid(uuid); return }
        if let instant = LMJSONParser.instant(s) { self = .date(instant); return }
        if let day = LMJSONParser.day(s) { self = .date(day); return }
        self = .string(s)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .uuid(let v): try c.encode(v.uuidString.lowercased())
        case .int(let v): try c.encode(v)
        case .double(let v): try c.encode(v)
        case .bool(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .date(let v): try c.encode(LMJSONParser.iso8601(v))
        }
    }

    var uuidValue: UUID? {
        if case .uuid(let v) = self { return v }
        return nil
    }

    var intValue: Int? {
        if case .int(let v) = self { return v }
        return nil
    }

    var stringValue: String? {
        switch self {
        case .string(let v): return v
        case .uuid(let v): return v.uuidString
        case .int(let v): return String(v)
        case .double(let v): return String(v)
        case .bool(let v): return String(v)
        case .date(let v): return LMJSONParser.iso8601(v)
        }
    }
}

extension LMJSONParser {
    static func iso8601(_ date: Date) -> String { plain.string(from: date) }
}

/// `trace` 事件体，E3 浮层的数据源。
struct ToolTraceDTO: Codable, Sendable {
    let reads: Int
    let writes: Int
    let items: [Item]

    struct Item: Codable, Identifiable, Sendable, Hashable {
        let tool: String
        let effect: Effect
        let evidence: [String]

        var id: String { "\(tool):\(effect.rawValue)" }

        enum Effect: String, Codable, Sendable {
            case read
            case write
            case suggest
        }
    }
}

/// `POST /v1/chat` 请求体。客户端只发文本 + 会话焦点，不发推断。
struct ChatRequestBody: Codable, Sendable {
    let conversationID: UUID
    let currentFocus: FocusCursor?
    let content: String
    let clientMessageID: UUID

    enum CodingKeys: String, CodingKey {
        case conversationID = "conversation_id"
        case currentFocus = "current_focus"
        case content
        case clientMessageID = "client_message_id"
    }
}

/// 会话焦点游标，线上格式固定为 `goal:<uuid>`。不入库为会话列。
enum FocusCursor: Codable, Sendable, Hashable {
    case goal(UUID)

    init?(wireValue: String) {
        guard wireValue.hasPrefix("goal:") else { return nil }
        guard let id = UUID(uuidString: String(wireValue.dropFirst(5))) else { return nil }
        self = .goal(id)
    }

    var wireValue: String {
        switch self {
        case .goal(let id): return "goal:\(id.uuidString.lowercased())"
        }
    }

    /// 取出游标指向的目标 id。将来加 `memory:` 之类游标时这里返回 nil。
    var goalID: UUID? {
        if case .goal(let id) = self { return id }
        return nil
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let parsed = FocusCursor(wireValue: raw) else {
            throw DecodingError.dataCorruptedError(in: container,
                                                   debugDescription: "current_focus 必须是 goal:<uuid>，实际 \(raw)")
        }
        self = parsed
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(wireValue)
    }
}

/// `decision` 三值，对应 E2 的「确认 / 修改后确认 / 不要」。
enum DraftDecision: String, Codable, CaseIterable, Sendable {
    case confirm
    case modify
    case reject
}

/// `POST /v1/chat/drafts/{draft_id}/commit` 请求体。
struct CommitRequestBody: Codable, Sendable {
    let fields: [String: DraftValue]
    let decision: DraftDecision
}

/// commit 的 200 响应。
struct DraftCommitDTO: Codable, Sendable {
    let written: [Written]
    let goalPatch: GoalPatch?

    enum CodingKeys: String, CodingKey {
        case written
        case goalPatch = "goal_patch"
    }

    struct Written: Codable, Identifiable, Sendable, Hashable {
        let table: String
        let id: UUID
        let status: RecordWriteStatus
    }
}

/// 局部更新补丁：状态变更后不重拉整页，只把这几列写回内存模型。
struct GoalPatch: Codable, Sendable, Hashable {
    let lastActivityAt: Date?

    enum CodingKeys: String, CodingKey {
        case lastActivityAt = "last_activity_at"
    }
}

// MARK: - 错误体

/// 服务端统一错误体（409 / 410 / 429 / 5xx）。
struct BackendErrorDTO: Codable, Sendable {
    let code: Code
    let message: String
    /// `resume_requires_reschedule` 时给出建议截止日。
    let suggestedDueAt: Date?
    /// `rate_limited` 时给出退避秒数。
    let retryAfterSeconds: Int?

    enum CodingKeys: String, CodingKey {
        case code
        case message
        case suggestedDueAt = "suggested_due_at"
        case retryAfterSeconds = "retry_after_seconds"
    }

    enum Code: Codable, Sendable, Hashable {
        case invalidTransition
        case resumeRequiresReschedule
        case draftExpired
        case unsupportedIntent
        case rateLimited
        case serverError
        case unknown(String)

        init(rawValue: String) {
            switch rawValue {
            case "invalid_transition": self = .invalidTransition
            case "resume_requires_reschedule": self = .resumeRequiresReschedule
            case "draft_expired": self = .draftExpired
            case "unsupported_intent": self = .unsupportedIntent
            case "rate_limited": self = .rateLimited
            case "server_error": self = .serverError
            default: self = .unknown(rawValue)
            }
        }

        var wireValue: String {
            switch self {
            case .invalidTransition: return "invalid_transition"
            case .resumeRequiresReschedule: return "resume_requires_reschedule"
            case .draftExpired: return "draft_expired"
            case .unsupportedIntent: return "unsupported_intent"
            case .rateLimited: return "rate_limited"
            case .serverError: return "server_error"
            case .unknown(let raw): return raw
            }
        }

        /// HTTP 状态码，真机据此判断，mock 也按同一份口径抛错。
        var httpStatus: Int {
            switch self {
            case .invalidTransition, .resumeRequiresReschedule: return 409
            case .draftExpired: return 410
            case .unsupportedIntent: return 422
            case .rateLimited: return 429
            case .serverError, .unknown: return 500
            }
        }

        init(from decoder: Decoder) throws {
            self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            try container.encode(wireValue)
        }
    }
}
