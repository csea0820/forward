import Foundation
import LifeMateKit

// MARK: - 本地数据模型
//
// 这一组结构是《数据库详细设计》4.2–4.4 的本地投影，只保留界面要用的列。
// 原先它们是 `MockBackend.swift` 里的 private struct，只能活在内存里；
// 现在独立成层并加上 Codable，让「本地持久化」和「示例数据」共用同一份模型，
// 避免出现两套字段口径。
//
// 仍然遵守的约束：
// · `display_status` / `allowed_actions` 一律在这里组装，视图只读 DTO 字段，
//   不允许自己比较时间戳（PRD 3.3.2、原型 04 节红线）。
// · 状态与时间戳只能通过 `StatusTimestamps.applying` 改动（4.5.3 / 4.5.4）。

struct GoalRecord: Codable {
    let id: UUID
    /// 排序权重。示例数据手工指定；用户自建目标按创建顺序递增，
    /// `needs_recovery` 在组装时另外置顶。
    var rank: Int
    var title: String
    var domainName: String
    var domainColor: StatusColor
    var status: GoalStatus
    var brief: String?
    var motivation: String?
    var expectedOutcome: String?
    var startDate: Date?
    var targetDate: Date?
    /// 「多少天没记录」一律由 `idleDays(now:)` 从 `last_activity_at` 推算，
    /// 不允许写死（原型 563 行明确说过：真实数据里 N 天不写死）。
    var lastActivityAt: Date
    var createdAt: Date
    var timestamps: StatusTimestamps
    var milestones: [MilestoneRecord]
    var tasks: [TaskRecord]
    var memories: [MemoryRecordDTO]
    var activity: GoalDetailDTO.ActivitySummary

    /// 显式 init：让 `lastActivityAt` / `createdAt` 可以省略（默认取当前时刻），
    /// 手动新建目标时调用方只有「现在」这一个时间。
    init(id: UUID,
         rank: Int,
         title: String,
         domainName: String,
         domainColor: StatusColor,
         status: GoalStatus,
         brief: String?,
         motivation: String?,
         expectedOutcome: String? = nil,
         startDate: Date? = nil,
         targetDate: Date? = nil,
         lastActivityAt: Date? = nil,
         createdAt: Date? = nil,
         timestamps: StatusTimestamps,
         milestones: [MilestoneRecord],
         tasks: [TaskRecord],
         memories: [MemoryRecordDTO],
         activity: GoalDetailDTO.ActivitySummary) {
        self.id = id
        self.rank = rank
        self.title = title
        self.domainName = domainName
        self.domainColor = domainColor
        self.status = status
        self.brief = brief
        self.motivation = motivation
        self.expectedOutcome = expectedOutcome
        self.startDate = startDate
        self.targetDate = targetDate
        self.lastActivityAt = lastActivityAt ?? createdAt ?? Date()
        self.createdAt = createdAt ?? lastActivityAt ?? Date()
        self.timestamps = timestamps
        self.milestones = milestones
        self.tasks = tasks
        self.memories = memories
        self.activity = activity
    }

    /// `needs_recovery` 的中断阈值（PRD 4.5.1）。
    /// 普通目标 7 天、高优先级 3 天。真实数据没有 priority 列，
    /// MVP 先统一按 7 天，避免凭「活跃度」猜用户情绪。
    static let idleRecoveryThresholdDays = 7

    /// 距最近一次行动多少天。结束态与规划中不展示这个数字，
    /// 因为「很久没做」对它们没有意义；今天刚记过也不展示，「0 天前」不是信息。
    func idleDays(now: Date) -> Int? {
        switch status {
        case .active, .needsRecovery:
            let days = Int(now.timeIntervalSince(lastActivityAt) / 86_400)
            return days > 0 ? days : nil
        case .planning, .paused, .completed, .abandoned:
            return nil
        }
    }

    /// 进行中但已长时间无记录：系统可以「发现」，但不能替用户改状态。
    func isRecoveryCandidate(now: Date) -> Bool {
        status == .active
            && now.timeIntervalSince(lastActivityAt)
                >= TimeInterval(Self.idleRecoveryThresholdDays * 86_400)
    }

    var milestoneCaption: String {
        let total = milestones.count
        guard total > 0 else { return "还没有拆出阶段" }
        let current = milestones.firstIndex(where: { $0.status == .active }) ?? 0
        return "阶段 \(current + 1)/\(total) · \(milestones[current].title)"
    }

    /// 进度只由阶段内任务完成数推导，界面上不出现大数字百分比。
    var progress: Double {
        let total = tasks.count
        guard total > 0 else { return 0 }
        return Double(tasks.filter { $0.status == .completed }.count) / Double(total)
    }

    /// `next_step` 按状态只出一组，禁止并列两个 CTA。
    func nextStep(readings: [GoalDetailDTO.Task]) -> NextStepDTO {
        switch status {
        case .planning, .paused:
            return NextStepDTO(kind: .startTalk,
                               text: status == .paused ? "什么时候想继续都可以，先聊聊也行。" : "先聊聊你想解决什么，再拆第一步。",
                               taskID: nil, planChange: nil)
        case .needsRecovery:
            return NextStepDTO(kind: .resumePlan,
                               text: "把强度降到你上次真的做到的水位，先做 15 分钟。",
                               taskID: readings.first(where: { $0.displayStatus == .overdue })?.id,
                               planChange: .init(from: "每周3次×30分钟", to: "每周2次×15分钟"))
        case .completed:
            return NextStepDTO(kind: .review, text: "回头看这段是怎么做成的。", taskID: nil, planChange: nil)
        case .abandoned:
            return NextStepDTO(kind: .minimalAction,
                               text: "想重新开始就重新开始，之前的记录都还在。",
                               taskID: nil, planChange: nil)
        case .active:
            let pick = readings.first { $0.displayStatus == .overdue } ?? readings.first { $0.displayStatus != .completed }
            return NextStepDTO(kind: .minimalAction,
                               text: tasks.isEmpty ? "先加一件十分钟内能做完的小事。" : "今天做一件 10 分钟内能完成的小事。",
                               taskID: pick?.id, planChange: nil)
        }
    }
}

struct MilestoneRecord: Codable {
    let id: UUID
    var title: String
    var status: MilestoneStatus
    var startDate: Date?
    var targetDate: Date?
    /// 计划口径。用户手填，不由任务数量反推——阶段可以只列示例子任务。
    var taskTotal: Int
    var taskDone: Int
}

struct TaskRecord: Codable {
    let id: UUID
    var milestoneID: UUID?
    var title: String
    var status: TaskStatus
    var estimatedMinutes: Int
    var startAt: Date?
    var dueAt: Date?
    var completedAt: Date?
    var timestamps: StatusTimestamps

    /// 展示态与 allowed_actions 都在这里算，等价于服务端组装响应。
    /// 真机由服务端下发，本地实现复用 `DisplayStatusRule`（4.4.3）同一规则。
    func reading(with now: Date) -> GoalDetailDTO.Task {
        let display = DisplayStatusRule.compute(status: status, dueAt: dueAt, now: now)
        let overdue = display == .overdue
            ? max(1, Int((now.timeIntervalSince(dueAt ?? now) / 86_400).rounded()))
            : nil
        return GoalDetailDTO.Task(id: id,
                                  milestoneID: milestoneID,
                                  title: title,
                                  status: status,
                                  displayStatus: display,
                                  estimatedMinutes: estimatedMinutes,
                                  startAt: startAt,
                                  dueAt: dueAt,
                                  overdueDays: overdue,
                                  allowedActions: TaskTransitionGuard.allowedActions(for: status, dueAt: dueAt))
    }
}

struct DraftRecord: Codable {
    let id: UUID
    let kind: DraftKind
    let title: String
    let goalID: UUID?
    let taskID: UUID?
    let minutes: Int
    let expiresAt: Date
    let resolved: Bool

    func copy(resolved: Bool) -> DraftRecord {
        DraftRecord(id: id, kind: kind, title: title, goalID: goalID, taskID: taskID,
                    minutes: minutes, expiresAt: expiresAt, resolved: resolved)
    }

    /// `write_preview` 由服务端生成，客户端原样渲染（原型 1737 行）。
    func card(goalCandidates: [DraftFieldDTO.Candidate]) -> DraftCardDTO {
        let goalField: DraftFieldDTO
        if goalCandidates.count > 1 {
            goalField = DraftFieldDTO(key: "goal_id", value: goalID.map { .uuid($0) },
                                      candidates: goalCandidates, origin: .inferred)
        } else {
            goalField = DraftFieldDTO(key: "goal_id", value: goalID.map { .uuid($0) },
                                      candidates: nil, origin: .quote)
        }
        let preview: [String]
        switch kind {
        case .recoveryDraft:
            preview = ["goals->active", "life_events(goal_resumed)", "tasks(estimated_minutes)"]
        default:
            preview = ["life_events(action_completed)", "tasks(\(taskID?.uuidString.prefix(8) ?? "—"))->completed"]
        }
        return DraftCardDTO(kind: kind, draftID: id, fields: [
            goalField,
            DraftFieldDTO(key: "duration_minutes", value: .int(minutes), candidates: nil, origin: .inferred),
            DraftFieldDTO(key: "note", value: nil, candidates: nil, origin: .absent)
        ], writePreview: preview)
    }
}

// MARK: - 聚合根

/// 一份完整数据集，同时承担两件事：
/// 1. 可整包 JSON 编解码 → 落盘 / 读盘；
/// 2. 组装 DTO → 等价于服务端把多表 JOIN 成响应。
struct Store: Codable {
    var goals: [UUID: GoalRecord]
    /// 服务端排序口径：needs_recovery 置顶，其次按 last_activity_at 倒序。
    var order: [UUID]
    var events: [LifeEventDTO]
    var drafts: [UUID: DraftRecord]
    /// 派生索引，不入库（对应数据库里 tasks.goal_id 那一列）。
    private(set) var taskOwner: [UUID: UUID] = [:]

    /// 一个都没创建过的全新用户。
    static var fresh: Store {
        Store(goals: [:], order: [], events: [], drafts: [:])
    }

    private enum CodingKeys: String, CodingKey {
        case goals, order, events, drafts
    }

    init(goals: [UUID: GoalRecord],
         order: [UUID],
         events: [LifeEventDTO],
         drafts: [UUID: DraftRecord]) {
        self.goals = goals
        self.order = order
        self.events = events
        self.drafts = drafts
        reindex()
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        goals = try c.decode([UUID: GoalRecord].self, forKey: .goals)
        order = try c.decode([UUID].self, forKey: .order)
        events = try c.decode([LifeEventDTO].self, forKey: .events)
        drafts = try c.decode([UUID: DraftRecord].self, forKey: .drafts)
        reindex()
    }

    mutating func reindex() {
        var owners: [UUID: UUID] = [:]
        for goal in goals.values {
            for task in goal.tasks { owners[task.id] = goal.id }
        }
        taskOwner = owners
    }

    /// 按当前排序口径重排 `order`。
    mutating func resort() {
        order = goals.values.sorted { lhs, rhs in
            if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
            return lhs.lastActivityAt > rhs.lastActivityAt
        }.map(\.id)
    }

    var sortedGoals: [GoalRecord] { order.compactMap { goals[$0] } }

    func goal(containing taskID: UUID) -> (GoalRecord, Int)? {
        guard let ownerID = taskOwner[taskID], let goal = goals[ownerID],
              let index = goal.tasks.firstIndex(where: { $0.id == taskID }) else { return nil }
        return (goal, index)
    }

    // MARK: 组装

    func home(now: Date) -> HomeDTO {
        let records = sortedGoals
        // 焦点区只放还在走的目标：completed / abandoned / planning / paused 都不进
        //（原型 A6「放弃的目标不进入首页排序」）。唯一例外是所有目标都 paused，
        // 此时 A3 改为「暂停中的目标」（原型首页状态矩阵·全部暂停）。
        let live = records.filter { $0.status == .active || $0.status == .needsRecovery }
        let focus = live.isEmpty ? records.filter { $0.status == .paused } : live
        // A3 排序：needs_recovery 优先 → rank → last_activity_at 升序，最多 3 条，
        // 第 4 条起由目标页「全部」承接，客户端不再自己排。
        let rows = focus.sorted { a, b in
            let pa = a.status == .needsRecovery ? 0 : a.rank
            let pb = b.status == .needsRecovery ? 0 : b.rank
            if pa != pb { return pa < pb }
            return a.lastActivityAt < b.lastActivityAt
        }.prefix(3).map { goal -> HomeDTO.FocusGoal in
            let readings = goal.tasks.map { $0.reading(with: now) }
            let next = readings.first { $0.displayStatus == .overdue }
                ?? readings.first { $0.displayStatus == .todo || $0.displayStatus == .inProgress }
            return HomeDTO.FocusGoal(goalID: goal.id,
                                     title: goal.title,
                                     status: goal.status,
                                     displayStatus: DisplayStatusRule.computeGoalDisplay(status: goal.status),
                                     domainColor: goal.domainColor,
                                     milestoneCaption: goal.milestoneCaption,
                                     lastActivityAt: goal.lastActivityAt,
                                     progress: goal.progress,
                                     nextTask: next.map { .init(taskID: $0.id, title: $0.title, displayStatus: $0.displayStatus) })
        }

        // 主动陪伴卡：显式 needs_recovery 优先；真实数据里系统无权改状态，
        // 所以再看「进行中但已超阈值没有记录」的目标，只提示、不落库。
        let flagged = focus.first { $0.status == .needsRecovery }
        let detected = focus.first { $0.status != .needsRecovery && $0.isRecoveryCandidate(now: now) }
        let companion: HomeDTO.ProactiveCard? = {
            if let g = flagged {
                return HomeDTO.ProactiveCard(proactiveEventID: UUID(),
                                             goalID: g.id,
                                             text: "「\(g.title)」已经有 \(g.idleDays(now: now) ?? 0) 天没有记录了。要不要先做一件十分钟以内的小事？",
                                             provenance: .init(memoryType: .goalContext, confidence: 0.86))
            }
            if let g = detected {
                let days = g.idleDays(now: now) ?? GoalRecord.idleRecoveryThresholdDays
                return HomeDTO.ProactiveCard(proactiveEventID: UUID(),
                                             goalID: g.id,
                                             text: "「\(g.title)」已经 \(days) 天没有记录了。不算失败，要不要先做一件十分钟以内的小事？",
                                             provenance: .init(memoryType: .goalContext, confidence: 0.62))
            }
            return nil
        }()

        return HomeDTO(greeting: .init(templateID: "morning_2",
                                       subtitle: greetingSubtitle(now: now)),
                       companion: companion,
                       focusGoals: rows,
                       recentEvents: timeline(events, limit: 3))
    }

    /// 真实数据没有「上一段行动是 4 天前的英语听力」这种现成文案，按事实拼。
    private func greetingSubtitle(now: Date) -> String {
        guard let last = events.filter({ $0.status != .pending })
                .max(by: { $0.occurredAt < $1.occurredAt }) else {
            return "还没有任何记录，从一件小事开始。"
        }
        let days = max(0, Int(now.timeIntervalSince(last.occurredAt) / 86_400))
        let when = days == 0 ? "今天" : "\(days) 天前"
        return "上一段行动是\(when)的「\(last.title)」"
    }

    /// A4 / B6 口径：confirmed 按 occurred_at 倒序取最近 limit 条，
    /// pending 排在末尾且最多 2 条（未确认事件不是事实）。
    func timeline(_ source: [LifeEventDTO], limit: Int) -> [LifeEventDTO] {
        let sorted = source.sorted { $0.occurredAt > $1.occurredAt }
        return Array(sorted.filter { $0.status != .pending }.prefix(limit))
             + Array(sorted.filter { $0.status == .pending }.prefix(2))
    }

    func goalList(section: GoalListSection, now: Date) -> GoalListDTO {
        let records = sortedGoals
        let filtered: [GoalRecord]
        switch section {
        case .all:
            filtered = records
        case .needsRecovery, .active, .paused, .completed, .abandoned:
            filtered = records.filter { $0.status == section.goalStatus }
        }
        let items = filtered.map { goal -> GoalListDTO.GoalListItem in
            let readings = goal.tasks.map { $0.reading(with: now) }
            let next = readings.first { $0.displayStatus == .overdue }
                ?? readings.first { $0.displayStatus == .todo || $0.displayStatus == .inProgress }
            return GoalListDTO.GoalListItem(goalID: goal.id,
                                            title: goal.title,
                                            domainName: goal.domainName,
                                            domainColor: goal.domainColor,
                                            status: goal.status,
                                            displayStatus: DisplayStatusRule.computeGoalDisplay(status: goal.status),
                                            milestoneCaption: goal.milestoneCaption,
                                            lastActivityAt: goal.lastActivityAt,
                                            progress: goal.progress,
                                            inFocus: goal.status == .active || goal.status == .needsRecovery,
                                            nextTask: next.map { .init(taskID: $0.id, title: $0.title, displayStatus: $0.displayStatus) })
        }
        return GoalListDTO(section: section, goals: items)
    }

    func detail(of goal: GoalRecord, now: Date) -> GoalDetailDTO {
        let readings = goal.tasks.map { $0.reading(with: now) }
        let goalOverdue = readings.compactMap(\.overdueDays).max()
        return GoalDetailDTO(
            goal: .init(id: goal.id,
                        title: goal.title,
                        domain: .init(name: goal.domainName, color: goal.domainColor),
                        status: goal.status,
                        displayStatus: DisplayStatusRule.computeGoalDisplay(status: goal.status),
                        description: goal.brief,
                        motivation: goal.motivation,
                        expectedOutcome: goal.expectedOutcome,
                        startDate: goal.startDate,
                        targetDate: goal.targetDate,
                        overdueDays: goalOverdue,
                        idleDays: goal.idleDays(now: now),
                        progress: goal.progress,
                        timestamps: GoalDetailDTO.StatusTimestampsDTO(goal.timestamps)),
            milestones: goal.milestones.map {
                GoalDetailDTO.Milestone(id: $0.id, title: $0.title, status: $0.status,
                                        startDate: $0.startDate, targetDate: $0.targetDate,
                                        taskTotal: $0.taskTotal, taskDone: $0.taskDone)
            },
            tasks: readings,
            recentEvents: timeline(events.filter { $0.goalTitle == goal.title }, limit: 5),
            activitySummary: goal.activity,
            memories: goal.memories,
            nextStep: goal.nextStep(readings: readings)
        )
    }

    // MARK: 写入公共件

    mutating func append(event: LifeEventDTO) { events.insert(event, at: 0) }

    /// 4.2「last_activity_at 是冗余列」：写入事实层的同时抬高冗余列。
    mutating func touchActivity(goalID: UUID, at date: Date) {
        guard var goal = goals[goalID] else { return }
        goal.lastActivityAt = max(goal.lastActivityAt, date)
        goals[goalID] = goal
    }
}

extension GoalListSection {
    var goalStatus: GoalStatus {
        switch self {
        case .all: return .active
        case .needsRecovery: return .needsRecovery
        case .active: return .active
        case .paused: return .paused
        case .completed: return .completed
        case .abandoned: return .abandoned
        }
    }
}

extension StatusTransitionError {
    /// 409 响应里回填 from/to，只用于展示与日志。
    var fromRaw: String {
        switch self {
        case .illegalGoalTransition(let from, _): return from.rawValue
        case .illegalTaskTransition(let from, _): return from.rawValue
        default: return ""
        }
    }

    var toRaw: String {
        switch self {
        case .illegalGoalTransition(_, let to): return to.rawValue
        case .illegalTaskTransition(_, let to): return to.rawValue
        default: return ""
        }
    }
}

extension NSLocking {
    func lmWithLock<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}

extension String {
    /// 全空白的输入等于没填。手动表单允许用户逐项留空（PRD 4.3.1），
    /// 但不能因此把 `"   "` 当成一个合法标题存进库。
    var nilIfBlank: String? {
        trimmed.isEmpty ? nil : self
    }

    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
