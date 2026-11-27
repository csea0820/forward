import Foundation
import LifeMateKit

/// 后端唯一入口。视图与 ViewModel 只能通过它取数与写入，
/// 禁止在页面里自己拼 URLSession。
///
/// 写操作分两类，这是有意的：
/// · 用户在界面上直接点的状态按钮 → `transitionGoal` / `transitionTask`，
///   服务端仍会做权威校验（非法边 409）。
/// · AI 草案的落库 → `commitDraft`，只有 E2 确认后才调用，
///   对应原型「所有写操作只有一条路径：卡片 → 确认 → 服务端事务」。
protocol LifeMateBackend: Sendable {

    /// `GET /v1/home`，首页 A1–A9 整包。
    func fetchHome() async throws -> HomeDTO

    /// `GET /v1/goals?section=`，目标 Tab A10–A20。
    func fetchGoalList(section: GoalListSection) async throws -> GoalListDTO

    /// `GET /v1/goals/{goal_id}`，目标详情 B1–B12 整包。
    func fetchGoalDetail(id: UUID) async throws -> GoalDetailDTO

    /// `POST /v1/goals/{goal_id}/status`。
    /// `GoalTransitions.userOnlyEdges` 由服务端权威校验，客户端这份只用于
    /// 按钮渲染与本地防御；AI 或系统触发该边会抛 `BackendError.invalidTransition`（409）。
    func transitionGoal(id: UUID, to status: GoalStatus) async throws -> GoalStatusMutationDTO

    /// `POST /v1/tasks/{task_id}/status`。
    /// paused 且 `due_at` 已过期时点 `resume` 必须返回 409
    /// `resume_requires_reschedule`，并携带 `suggested_due_at`（《数据库详细设计》4.4.3 规则 2）。
    func transitionTask(id: UUID, action: TaskAction) async throws -> TaskMutationDTO

    /// `POST /v1/chat`，SSE。返回流而不是值，因为草案可能在文本之后才到。
    /// - Parameter clientMessageID: 幂等键，重试必须复用同一个，避免重复写入。
    func sendChat(text: String,
                  conversationID: UUID,
                  currentFocusGoalID: UUID?,
                  clientMessageID: UUID) -> AsyncStream<ChatStreamEvent>

    /// `POST /v1/chat/drafts/{draft_id}/commit`。
    /// 409 `invalid_transition` / 410 `draft_expired` 都会以 `BackendError` 抛出。
    /// `POST /v1/chat/drafts/{draft_id}/commit`。
    /// 409 `invalid_transition` / 410 `draft_expired` 都会以 `BackendError` 抛出。
    func commitDraft(draftID: UUID,
                     decision: DraftDecision,
                     fields: [String: DraftValue]) async throws -> DraftCommitDTO

    // MARK: - 手动 CRUD

    // PRD 4.3.1 明确目标有两种创建方式：AI 对话、目标页手动创建。
    // 中断检测、进度、复盘全都依赖这些写入，缺了就只能演示、不能用。
    // 默认实现抛 `unsupportedIntent`，让尚未实现的文件式后端继续编译通过；
    // `LocalBackend` 全部覆写。

    /// `POST /v1/goals`。
    func createGoal(_ input: GoalCreateInput) async throws -> GoalDetailDTO
    /// `PATCH /v1/goals/{goal_id}`。只改档案字段，状态仍走 `transitionGoal`。
    func updateGoal(_ goalID: UUID, _ patch: GoalPatchInput) async throws -> GoalDetailDTO
    /// `DELETE /v1/goals/{goal_id}`。软删除；已有行动记录的目标默认拒绝，需显式 cascade。
    func deleteGoal(_ goalID: UUID, cascade: Bool) async throws
    /// `POST /v1/goals/{goal_id}/records`：手动补记一条已经发生的事。
    /// 这句话是用户自己写的，不该绕一圈等模型「理解」完再落库。
    func recordActivity(goalID: UUID, note: String, minutes: Int?) async throws -> LifeEventDTO
    /// `POST /v1/tasks`。
    func createTask(_ input: TaskCreateInput) async throws -> GoalDetailDTO.Task
    /// `PATCH /v1/tasks/{task_id}`。同样只改内容，不改状态。
    func updateTask(_ taskID: UUID, _ patch: TaskPatchInput) async throws -> GoalDetailDTO.Task
    /// `DELETE /v1/tasks/{task_id}`。
    func deleteTask(_ taskID: UUID) async throws
    /// `POST /v1/goals/{goal_id}/milestones`。
    func createMilestone(goalID: UUID, title: String, startDate: Date?, targetDate: Date?) async throws -> GoalDetailDTO.Milestone
    /// `PATCH /v1/milestones/{milestone_id}`。
    func updateMilestone(_ milestoneID: UUID, _ patch: MilestonePatchInput) async throws -> GoalDetailDTO.Milestone
    /// `DELETE /v1/milestones/{milestone_id}`。
    func deleteMilestone(_ milestoneID: UUID) async throws

    /// 本地库 / 服务端是否已有该用户的业务数据。
    /// 决定首启是走引导还是直接进首页，不靠「看起来是空」猜。
    var hasAnyData: Bool { get }
}

// MARK: - 输入模型
//
// 这些是请求体，不是响应 DTO：只带用户能决定的字段，
// display_status / allowed_actions / progress 一律由后端组装后回整包。

/// 新建目标。除 `title` 外全部可空 —— PRD 4.3.1「不要求用户一次填写所有字段」。
/// `motivation` 允许留空，但详情页 B3 会继续邀请补写。
struct GoalCreateInput: Sendable, Hashable {
    var title: String
    var domainName: String = "未分类"
    var description: String?
    var motivation: String?
    var expectedOutcome: String?
    var startDate: Date?
    var targetDate: Date?
    /// 是否立刻进入 `active`。false 则落 `planning`。
    var startNow: Bool = false
}

struct GoalPatchInput: Sendable, Hashable {
    var title: String?
    var domainName: String?
    var description: String?
    var motivation: String?
    var expectedOutcome: String?
    var startDate: Date?
    var targetDate: Date?
    /// `target_date` 可空，而 nil 已经表示「这次不改」，所以清空要单独说一声。
    var clearTargetDate = false
}

struct TaskCreateInput: Sendable, Hashable {
    var goalID: UUID
    var milestoneID: UUID?
    var title: String
    var estimatedMinutes: Int?
    var dueAt: Date?
    var startAt: Date?
}

struct TaskPatchInput: Sendable, Hashable {
    var title: String?
    var estimatedMinutes: Int?
    var startAt: Date?
    var dueAt: Date?
    var milestoneID: UUID?
}

struct MilestonePatchInput: Sendable, Hashable {
    var title: String?
    var startDate: Date?
    var targetDate: Date?
    var taskTotal: Int?
    var taskDone: Int?
}

extension LifeMateBackend {
    func createGoal(_ input: GoalCreateInput) async throws -> GoalDetailDTO {
        throw BackendError.unsupported(.goal)
    }

    func updateGoal(_ goalID: UUID, _ patch: GoalPatchInput) async throws -> GoalDetailDTO {
        throw BackendError.unsupported(.goal)
    }

    func deleteGoal(_ goalID: UUID, cascade: Bool) async throws {
        throw BackendError.unsupported(.goal)
    }

    func recordActivity(goalID: UUID, note: String, minutes: Int?) async throws -> LifeEventDTO {
        throw BackendError.unsupported(.goal)
    }

    func createTask(_ input: TaskCreateInput) async throws -> GoalDetailDTO.Task {
        throw BackendError.unsupported(.task)
    }

    func updateTask(_ taskID: UUID, _ patch: TaskPatchInput) async throws -> GoalDetailDTO.Task {
        throw BackendError.unsupported(.task)
    }

    func deleteTask(_ taskID: UUID) async throws {
        throw BackendError.unsupported(.task)
    }

    func createMilestone(goalID: UUID, title: String, startDate: Date?, targetDate: Date?) async throws -> GoalDetailDTO.Milestone {
        throw BackendError.unsupported(.milestone)
    }

    func updateMilestone(_ milestoneID: UUID, _ patch: MilestonePatchInput) async throws -> GoalDetailDTO.Milestone {
        throw BackendError.unsupported(.milestone)
    }

    func deleteMilestone(_ milestoneID: UUID) async throws {
        throw BackendError.unsupported(.milestone)
    }

    /// 远程后端不暴露这个判断，按「已有数据」处理，避免误弹引导。
    var hasAnyData: Bool { true }
}

extension BackendError {
    /// 该后端没有实现这条写入路径。属于能力缺失，不是用户操作错误。
    enum UnimplementedTarget { case goal, task, milestone }

    static func unsupported(_ what: UnimplementedTarget) -> BackendError {
        let name: String
        switch what {
        case .goal: name = "目标"
        case .task: name = "任务"
        case .milestone: name = "阶段"
        }
        return .unsupportedIntent("\(name)的这项修改当前后端还不支持")
    }
}

/// SSE 事件序列，与原型 1664–1682 行逐事件对齐。
enum ChatStreamEvent: Sendable {
    /// `message.delta` —— 只追加文本 part，不重建卡片视图。
    case messageDelta(text: String)
    /// `card.draft` —— 草案卡，确认前不落地任何行。
    case cardDraft(DraftCardDTO)
    /// `trace` —— 依据行与 E3 浮层的数据源。
    case trace(ToolTraceDTO)
    /// `message.done` —— 服务端消息 id，用于与本地 `client_message_id` 对账。
    case messageDone(messageID: UUID)
    /// 流内错误：连接已建立但语义失败，前面的 delta 保留、卡片降级。
    case error(BackendError)
}

/// 统一后端错误。视图按 `kind` 决定文案与是否可重试，不再解析字符串。
enum BackendError: Error, Sendable, Hashable {
    /// 409 状态流转矩阵之外的边，含 AI 代写 user_only 边。
    case invalidTransition(from: String, to: String, message: String)
    /// 409 恢复已过期任务，必须先改期。`suggestedDueAt` 是服务端给的顺延值。
    case rescheduleRequired(taskID: UUID, suggestedDueAt: Date, message: String)
    /// 410 草案超 24h 未确认，降级为「这次没确认，已跳过」。
    case draftExpired(draftID: UUID)
    /// 422 意图不支持。
    case unsupportedIntent(String)
    /// 429 限流，按秒退避。
    case rateLimited(retryAfterSeconds: Int)
    /// 5xx 服务不可用，必须提示可改用「记录一件事」手动补记。
    case serverError(message: String)
    /// 传输层失败，用户气泡标未送达，带同一 `client_message_id` 重试。
    case network(underlying: String)
    /// 契约漂移，属于开发期问题，界面上按 serverError 呈现。
    case decoding(underlying: String)

    init(from dto: BackendErrorDTO, taskID: UUID? = nil, draftID: UUID? = nil) {
        switch dto.code {
        case .invalidTransition:
            self = .invalidTransition(from: "", to: "", message: dto.message)
        case .resumeRequiresReschedule:
            self = .rescheduleRequired(taskID: taskID ?? UUID(),
                                       suggestedDueAt: dto.suggestedDueAt ?? Date().addingTimeInterval(3 * 3600),
                                       message: dto.message)
        case .draftExpired:
            self = .draftExpired(draftID: draftID ?? UUID())
        case .unsupportedIntent:
            self = .unsupportedIntent(dto.message)
        case .rateLimited:
            self = .rateLimited(retryAfterSeconds: dto.retryAfterSeconds ?? 30)
        case .serverError, .unknown:
            self = .serverError(message: dto.message)
        }
    }
}

extension BackendError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .invalidTransition(_, _, let message):
            return message
        case .rescheduleRequired(_, _, let message):
            return message
        case .draftExpired:
            return "这次没确认，已跳过"
        case .unsupportedIntent(let message):
            return message
        case .rateLimited:
            return "同时问得有点多，稍等一下再试"
        case .serverError(let message):
            return message
        case .network:
            return "没连上，这条还没送达"
        case .decoding:
            return "服务返回的内容读不懂，稍后再试"
        }
    }
}

/// 后端错误 → 面向用户的提示，统一在一处出文案，禁止各页面自己拼。
struct BackendUserMessage: Sendable, Hashable {
    let text: String
    /// 是否值得给「重试」按钮（幂等操作才给）。
    let canRetry: Bool

    init(_ error: BackendError) {
        switch error {
        case .invalidTransition(_, _, let message):
            // 409 的具体原因只有服务端知道（非法边 / AI 代写 / 并发覆盖 / 目标已结束），
            // 所以优先用下发文案；服务端没给才退回原型 A20 的并发提示。
            text = message.isEmpty ? "这个目标刚刚在别处改过，已刷新到最新状态" : message
            canRetry = false
        case .rescheduleRequired:
            text = "这个任务已过截止时间，先改期才能继续"
            canRetry = false
        case .draftExpired:
            text = "这次没确认，已跳过"
            canRetry = false
        case .unsupportedIntent(let message):
            text = message.isEmpty ? "这件事我暂时还做不了，可以先记下来" : message
            canRetry = false
        case .rateLimited:
            text = "稍等一下再试"
            canRetry = true
        case .serverError:
            text = "AI 暂时不在，可以先用「记录一件事」记下来"
            canRetry = true
        case .network:
            text = "没连上，这条还没送达"
            canRetry = true
        case .decoding:
            text = "返回异常，稍后再试"
            canRetry = true
        }
    }
}
