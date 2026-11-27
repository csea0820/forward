import Foundation
import Observation
import LifeMateKit

/// 目标详情页状态容器，对应原型 02 节 B1–B12 与浮层 C1–C9。
///
/// 三条硬约束（红线），本文件是执行点：
/// · **状态只读服务端**。目标渲染 `goal.display_status`（6 态，永不逾期），
///   任务渲染 `task.display_status`（6 态，`overdue` 由服务端按 `due_at` 算）。
///   这里不比较时间戳、不调 `DisplayStatusRule`、不写 `overdue`。
/// · **按钮只由接口渲染**。任务级取 `task.allowed_actions`；目标级接口未下发
///   allowed_actions，因此取 `GoalTransitions.matrix` —— 与服务端同一份矩阵，
///   不是视图里另起的一套 if-else。权威在服务端，非法边以 409 如实反馈并重拉。
/// · **写库路径分三类**。状态按钮走 `transitionGoal` / `transitionTask`；
///   表单里的字段改动、增删任务与阶段走 `createXxx` / `updateXxx` / `deleteXxx`
///   这些直写接口（PRD 4.3.1：目标既能由对话创建，也能手动创建，写库不能只有 AI 一条路）；
///   只有 AI 主动提出的改动才走「草案 → 确认 → `commitDraft`」。
///   三类都必须经过服务端守卫，这里不本地改完装作已保存。
@MainActor
@Observable
final class GoalDetailViewModel {

    // MARK: - 页面态（原型「页面状态矩阵」每一态都要有分支）

    enum Phase: Equatable {
        case loading
        case ready
        case failed(text: String, retryable: Bool)
    }

    private(set) var phase: Phase = .loading
    private(set) var detail: GoalDetailDTO?

    /// 写操作单飞锁，避免同一目标被连点两次。
    private(set) var isBusy = false

    // MARK: - 浮层状态（C1–C9）

    /// 底部 sheet，全部共用 `.sheet + presentationDetents([.medium, .large])`。
    enum GoalSheet: String, Identifiable {
        case taskMenu      // C1 TaskActionMenu
        case taskForm      // C3 TaskCreate / C1「编辑」
        case goalForm      // C6 GoalEditForm
        case milestoneForm // C7 MilestoneEdit
        case memoryBasis   // C4 MemoryBasis（唯一不写库的浮层）
        case goalMore      // C5 GoalMoreSheet
        case record        // C8 RecordSheet（复用首页 A5）

        var id: String { rawValue }
    }

    /// 居中确认层，原型用 alert 表达，这里统一 `confirmationDialog`。
    enum GoalConfirm: String, Identifiable {
        case recovery      // C2 RecoveryConfirm：needs_recovery → active
        case abandonTask   // C9 AbandonTaskAlert
        case goalAction    // C5 / B1 目标级流转，逐项二次确认
        case reschedule    // C1「改期」确认
        case deleteGoal    // C5 删除目标，不可逆，记录要不要一起删必须选

        var id: String { rawValue }
    }

    var sheet: GoalSheet?
    var confirm: GoalConfirm?

    /// 当前浮层作用的对象。
    private(set) var sheetTaskID: UUID?
    private(set) var sheetMilestoneID: UUID?
    private(set) var sheetMemoryID: UUID?
    private(set) var pendingGoalStatus: GoalStatus?
    private(set) var pendingTaskID: UUID?

    /// C2 强制改期分支（红线⑤）：`paused` 且 `due_at` 已过时点「恢复」，
    /// 接口的 `allowed_actions` 仍含 `resume`，点击得 409
    /// `resume_requires_reschedule`，必须弹二选一，而不是只报错。
    private(set) var resumeBranch: GoalResumeBranch?

    /// 轻提示（含 409 的用户可读文案）。
    var notice: GoalNotice?

    /// 目标已被删除，视图收到后要退出这一页。
    private(set) var wantsDismiss = false

    // MARK: - 局部 UI 态（不写库）

    /// B8「先不处理」= 只关闭本次建议，不写任何状态。
    var nextStepDismissed = false
    /// B10「这周先不」同上。
    var minimalActionDismissed = false
    /// B9 已选的中断原因；nil 表示还没选。
    var interruptReason: GoalInterruptReason?
    /// needs_recovery 下 B3 / B7 折叠进「更多信息」。
    var showsMoreInfo = false

    // MARK: - C3 / C6 / C7 表单字段

    var taskTitle = ""
    var taskMinutes = 20
    /// 「记不清」= 不下发 estimated_minutes（原型 C3）。
    var taskMinutesUnknown = false
    var goalTitle = ""
    var goalDescription = ""
    var goalMotivation = ""
    var goalOutcome = ""
    /// 「期望完成时间」开关。关掉 = 清空该字段（不设截止），
    /// 因为库里 `target_date` 可空，而用户有权不要这个压力。
    var goalTargetDateOn = false
    var goalTargetDate = Calendar.current.date(byAdding: .day, value: 30, to: Date()) ?? Date()
    var milestoneTitle = ""
    /// C5「这个目标的提醒」：协议暂无提醒端点，与首页 A2 静音一样先落本地。
    var goalReminderOn = false

    let goalID: UUID
    private let backend: LifeMateBackend
    /// 单主会话，详情页的草案写入都挂在它上面。
    private let conversationID = UUID()

    init(goalID: UUID, backend: LifeMateBackend) {
        self.goalID = goalID
        self.backend = backend
    }

    // MARK: - 读取

    func load() async {
        if detail == nil { phase = .loading }
        do {
            let dto = try await backend.fetchGoalDetail(id: goalID)
            detail = dto
            phase = .ready
            goalTitle = dto.goal.title
            goalDescription = dto.goal.description ?? ""
            goalMotivation = dto.goal.motivation ?? ""
            goalOutcome = dto.goal.expectedOutcome ?? ""
        } catch let error as BackendError {
            let user = BackendUserMessage(error)
            phase = .failed(text: user.text, retryable: user.canRetry)
        } catch {
            phase = .failed(text: "这一页暂时打不开，稍后再试。", retryable: true)
        }
    }

    // MARK: - 派生数据（全部来自 DTO，无本地推断）

    var goal: GoalDetailDTO.Goal? { detail?.goal }
    var status: GoalStatus? { detail?.goal.displayStatus }
    var milestones: [GoalDetailDTO.Milestone] { detail?.milestones ?? [] }
    var tasks: [GoalDetailDTO.Task] { detail?.tasks ?? [] }
    var memories: [MemoryRecordDTO] { detail?.memories ?? [] }
    var activitySummary: GoalDetailDTO.ActivitySummary? { detail?.activitySummary }

    /// B6 行动记录：只渲染 `status == .confirmed` 的事件（放弃后记录仍在），
    /// 状态变更回传的新事件插到顶部，不重拉整页。
    private(set) var extraEvents: [LifeEventDTO] = []
    var events: [LifeEventDTO] {
        let fresh = extraEvents.filter { $0.status == .confirmed }
        let old = (detail?.recentEvents ?? []).filter { $0.status == .confirmed }
        return fresh + old
    }

    /// B8 / B10 的建议，只出一组；关闭过一次就不再出现。
    var nextStep: NextStepDTO? {
        guard let step = detail?.nextStep else { return nil }
        switch step.kind {
        case .minimalAction where nextStepDismissed: return nil
        case .resumePlan where minimalActionDismissed: return nil
        default: return step
        }
    }

    /// B7 推断：`confidence < 0.6` 不展示，上限 3 条。
    var visibleMemories: [MemoryRecordDTO] {
        Array(memories.filter { $0.confidence >= 0.6 }.prefix(3))
    }

    /// B11 放弃原因：`life_events` 里 `motivation_change` 的用户原话。
    var abandonReasonEvent: LifeEventDTO? {
        (detail?.recentEvents ?? []).first { $0.eventType == .motivationChange && $0.source == .user }
    }

    /// completed 的阶段与任务只读，不出现操作按钮。
    var isReadOnly: Bool { status == .completed }

    // MARK: - 目标级按钮（唯一来源：与服务端同源的共享矩阵）

    struct GoalActionItem: Identifiable, Hashable {
        let to: GoalStatus
        let title: String
        var id: GoalStatus { to }
    }

    /// 渲染顺序固定，避免刷新时按钮跳位。
    private static let actionOrder: [GoalStatus] = [.active, .completed, .paused, .abandoned]

    var goalActions: [GoalActionItem] {
        guard let from = status else { return [] }
        let reachable = GoalTransitions.matrix[from] ?? []
        return Self.actionOrder
            .filter { reachable.contains($0) }
            // → needs_recovery 属 `systemSuggestableEdges`（系统标记 + 用户确认），
            // 不是用户直接按钮。读的是 kit 数据，不是新写的状态判断。
            .filter { !GoalTransitions.systemSuggestableEdges.contains(GoalTransitions.Edge(from, $0)) }
            .map { GoalActionItem(to: $0, title: GoalStatusCopy.actionTitle(to: $0, from: from)) }
    }

    /// 底部 DockBar 主操作（原型页面状态矩阵的底部一行）：
    /// paused / abandoned / needs_recovery 有 →active 边，取它；没有则落回「记录进展」。
    var dockPrimary: GoalActionItem? {
        goalActions.first { $0.to == .active }
    }

    var showsRecordEntry: Bool {
        guard let status else { return false }
        switch status {
        case .planning, .active, .paused, .needsRecovery: return true
        case .completed, .abandoned: return false
        }
    }

    /// DockBar 上「聊聊」那颗按钮的文案（只是措辞，不决定按钮存不存在）。
    var dockChatTitle: String { status == .planning ? "聊聊怎么开始" : "和 AI 聊聊" }

    // MARK: - 任务级按钮（唯一来源：接口 allowed_actions）

    /// 只渲染服务端下发的数组。本地额外做一次**防御性**过滤：
    /// 动作落点不在 `TaskTransitions.matrix` 里就不显示。
    /// 权威仍在服务端，这里没有新增任何「状态 → 按钮」映射。
    func actions(for task: GoalDetailDTO.Task) -> [TaskAction] {
        task.allowedActions.filter { action in
            guard let next = action.resultingStatus else { return true }
            return TaskTransitions.canTransition(task.status, to: next)
        }
    }

    /// B5 每行状态标签下方的 caption，全部取服务端字段。
    func caption(for task: GoalDetailDTO.Task) -> String {
        switch task.displayStatus {
        case .overdue:
            let due = task.dueAt.map { "截止 \(GoalDateText.monthDay($0))" } ?? "已过截止时间"
            let days = task.overdueDays.map { " · 超出 \($0) 天" } ?? ""
            return due + days
        case .paused:
            return task.startAt.map { "\(GoalDateText.monthDay($0))开始" } ?? "先停在这儿"
        case .abandoned:
            return "你说过原因，随时能重新开启"
        case .completed:
            return "预计 \(task.estimatedMinutes) 分钟"
        case .inProgress:
            let due = task.dueAt.map { " · 截止 \(GoalDateText.monthDay($0))" } ?? ""
            return "预计 \(task.estimatedMinutes) 分钟" + due
        case .todo:
            return task.dueAt.map { "截止 \(GoalDateText.monthDay($0))" } ?? "还没定时间"
        }
    }

    // MARK: - 打开浮层

    func openTaskMenu(_ task: GoalDetailDTO.Task) {
        sheetTaskID = task.id
        sheet = .taskMenu
    }

    func openTaskForm(_ task: GoalDetailDTO.Task?) {
        sheetTaskID = task?.id
        taskTitle = task?.title ?? ""
        taskMinutes = task?.estimatedMinutes ?? 20
        sheet = .taskForm
    }

    /// C7：传 nil = 新建阶段。
    func openMilestoneForm(_ milestone: GoalDetailDTO.Milestone?) {
        sheetMilestoneID = milestone?.id
        milestoneTitle = milestone?.title ?? ""
        sheet = .milestoneForm
    }

    func openGoalForm() {
        goalTitle = goal?.title ?? ""
        goalDescription = goal?.description ?? ""
        goalMotivation = goal?.motivation ?? ""
        goalOutcome = goal?.expectedOutcome ?? ""
        goalTargetDateOn = goal?.targetDate != nil
        if let target = goal?.targetDate { goalTargetDate = target }
        sheet = .goalForm
    }

    func openMemoryBasis(_ memory: MemoryRecordDTO) {
        sheetMemoryID = memory.id
        sheet = .memoryBasis
    }

    func openGoalMore() { sheet = .goalMore }
    func openRecord() { sheet = .record }
    func closeLayer() { sheet = nil }

    /// C4 数据源：只读引用，不写库。
    var basisMemory: MemoryRecordDTO? {
        guard let id = sheetMemoryID else { return nil }
        return memories.first { $0.id == id }
    }

    var menuTask: GoalDetailDTO.Task? {
        guard let id = sheetTaskID else { return nil }
        return tasks.first { $0.id == id }
    }

    var menuMilestone: GoalDetailDTO.Milestone? {
        guard let id = sheetMilestoneID else { return nil }
        return milestones.first { $0.id == id }
    }

    // MARK: - C1 / C9 任务动作

    func perform(task: GoalDetailDTO.Task, action: TaskAction) {
        sheet = nil
        switch action {
        case .abandon:
            pendingTaskID = task.id
            confirm = .abandonTask              // C9
        case .reschedule:
            pendingTaskID = task.id
            confirm = .reschedule
        case .edit:
            openTaskForm(task)                  // C1「编辑」→ 与 C3 同款表单
        case .resume:
            // 红线⑤：能否直接恢复由服务端裁定，409 时进入 C2 强制改期分支。
            Task { await self.submitResume(task) }
        default:
            Task { await self.submit(task: task, action: action) }
        }
    }

    /// B5 勾选框：原型规范「点勾选框 = 直接完成」。
    /// 只在服务端下发的 `allowed_actions` 里找 `complete`，找不到就打开 C1
    /// 让用户自己挑 —— 这里没有「状态 → 动作」的第二套映射。
    func tapCheck(_ task: GoalDetailDTO.Task) {
        guard actions(for: task).contains(.complete) else {
            openTaskMenu(task)
            return
        }
        perform(task: task, action: .complete)
    }

    /// 勾选框能不能点，同样只看接口下发的动作，不看 `display_status`。
    /// 已放弃 / 已完成的行里，服务端只给回退类动作（`reopen` / `correct` / `edit`），
    /// 这些必须进 C1 逐项确认，不能让一次误触把长任务清掉（原型 B5）。
    /// 权威仍在服务端 `allowed_actions`，这里没有另起一套状态映射。
    func isCheckTappable(_ task: GoalDetailDTO.Task) -> Bool {
        let allowed = actions(for: task)
        let rollbackOnly: Set<TaskAction> = [.reopen, .correct, .edit]
        return !allowed.isEmpty && !rollbackOnly.isSuperset(of: Set(allowed))
    }

    private func submitResume(_ task: GoalDetailDTO.Task) async {
        guard begin() else { return }
        defer { end() }
        do {
            apply(try await backend.transitionTask(id: task.id, action: .resume))
            notice = GoalNotice(text: "已经继续了。")
        } catch let error as BackendError {
            if case let .rescheduleRequired(taskID, suggestedDueAt, _) = error {
                resumeBranch = GoalResumeBranch(taskID: taskID,
                                               taskTitle: task.title,
                                               originalDueAt: task.dueAt,
                                               suggestedDueAt: suggestedDueAt)
                return
            }
            notice = GoalNotice(text: BackendUserMessage(error).text, tone: .warning)
        } catch {
            notice = GoalNotice(text: "没连上，这条没改成。", tone: .warning)
        }
    }

    /// C2 分支 A「顺延到新截止日再恢复」：先 `.reschedule` 再 `.resume`，
    /// 两次都用响应做局部回写，不重拉整页。
    func resumeAfterReschedule() {
        guard let branch = resumeBranch else { return }
        resumeBranch = nil
        Task {
            guard self.begin() else { return }
            defer { self.end() }
            do {
                let moved = try await self.backend.transitionTask(id: branch.taskID, action: .reschedule)
                self.apply(moved)
                let resumed = try await self.backend.transitionTask(id: branch.taskID, action: .resume)
                self.apply(resumed)
                let day = GoalDateText.monthDay(moved.dueAt ?? branch.suggestedDueAt)
                self.notice = GoalNotice(text: "已改到 \(day) 并继续。")
            } catch let error as BackendError {
                self.notice = GoalNotice(text: BackendUserMessage(error).text, tone: .warning)
                if Self.refetchOn(error) { await self.load() }
            } catch {
                self.notice = GoalNotice(text: "没连上，这条没改成。", tone: .warning)
            }
        }
    }

    /// C2 分支 B「保留原日期并接受进入逾期」：《数据库详细设计》4.4.3 规则 2
    /// 不允许「已过期 + 进行中」自相矛盾，服务端必定 409。因此这一支
    /// **只写「不改期、不恢复」**，不伪造展示态、不悄悄改期（红线②⑥）。
    func keepOriginalDate() {
        resumeBranch = nil
        notice = GoalNotice(text: "先不改期，这条仍保持暂停。要动它，得先给个新的时间。")
    }

    func cancelResumeBranch() { resumeBranch = nil }

    func confirmAbandonTask() {
        guard let id = pendingTaskID, let task = tasks.first(where: { $0.id == id }) else {
            confirm = nil
            return
        }
        confirm = nil
        pendingTaskID = nil
        Task { await self.submit(task: task, action: .abandon) }
    }

    /// C1「改期」：接口只接受服务端顺延建议值（无自定义 `due_at` 入参），
    /// 想改成别的日期请到对话里说。
    func confirmReschedule() {
        guard let id = pendingTaskID, let task = tasks.first(where: { $0.id == id }) else {
            confirm = nil
            return
        }
        confirm = nil
        pendingTaskID = nil
        Task { await self.submit(task: task, action: .reschedule) }
    }

    func cancelConfirm() {
        confirm = nil
        pendingTaskID = nil
        pendingGoalStatus = nil
    }

    private func submit(task: GoalDetailDTO.Task, action: TaskAction) async {
        guard begin() else { return }
        defer { end() }
        do {
            apply(try await backend.transitionTask(id: task.id, action: action))
            notice = GoalNotice(text: GoalStatusCopy.taskDone(action))
        } catch let error as BackendError {
            // 409 的并发文案（「这个目标刚在别处改过」）如实透出后重拉。
            notice = GoalNotice(text: BackendUserMessage(error).text, tone: .warning)
            if Self.refetchOn(error) { await load() }
        } catch {
            notice = GoalNotice(text: "没连上，这条没改成。", tone: .warning)
        }
    }

    // MARK: - 目标级流转（B1 / C2 / C5）

    func requestGoalAction(_ item: GoalActionItem) {
        sheet = nil
        pendingGoalStatus = item.to
        confirm = .goalAction   // 每次状态变更都要二次确认，且必然产生一条 life_event
    }

    func confirmGoalAction() {
        guard let to = pendingGoalStatus else { confirm = nil; return }
        confirm = nil
        pendingGoalStatus = nil
        Task { await self.runGoalAction(to) }
    }

    private func runGoalAction(_ to: GoalStatus) async {
        guard begin() else { return }
        defer { end() }
        // 本地防御性校验，权威在服务端。
        guard let from = status, GoalTransitions.canTransition(from, to: to) else {
            notice = GoalNotice(text: "这个变化现在做不了，先聊聊。", tone: .warning)
            return
        }
        do {
            let dto = try await backend.transitionGoal(id: goalID, to: to)
            apply(dto)
            notice = GoalNotice(text: GoalStatusCopy.goalDone(to))
        } catch let error as BackendError {
            notice = GoalNotice(text: BackendUserMessage(error).text, tone: .warning)
            if Self.refetchOn(error) { await load() }
        } catch {
            notice = GoalNotice(text: "没连上，这条没改成。", tone: .warning)
        }
    }

    /// C2 RecoveryConfirm：needs_recovery → active，由用户亲手确认。
    func confirmRecovery() {
        confirm = nil
        Task { await self.runGoalAction(.active) }
    }

    /// B10「就按这个重新开始」→ 打开 C2。
    func requestRecovery() {
        minimalActionDismissed = false
        confirm = .recovery
    }

    // MARK: - B8 下一步（active / planning）

    /// 「开始这 10 分钟」= 对该任务执行接口允许的 `start`。
    func startNextStep() {
        guard let id = detail?.nextStep?.taskID,
              let task = tasks.first(where: { $0.id == id }) else {
            notice = GoalNotice(text: "这一步还没落成任务，先到对话里说一句。")
            return
        }
        guard actions(for: task).contains(.start) else {
            // 服务端没给这个动作就不点，绝不自己推断。
            notice = GoalNotice(text: "这一步现在不能直接开始，点开看它能做什么。", tone: .warning)
            openTaskMenu(task)
            return
        }
        Task { await self.submit(task: task, action: .start) }
    }

    /// 「改小到 5 分钟」只改 `estimated_minutes`，不改状态、不新建任务。
    /// 协议没有 `PATCH /v1/tasks/{id}`，字段写入只有草案通道。
    func shrinkNextStep() {
        guard let task = tasks.first(where: { $0.id == detail?.nextStep?.taskID }) else { return }
        let title = task.title
        Task {
            await self.submitDraft(text: "把「\(title)」这一步的预计时长改小，只做 5 分钟，状态先不动。",
                                   fields: ["estimated_minutes": .int(5)])
        }
    }

    func dismissNextStep() { nextStepDismissed = true }

    // MARK: - B9 中断原因（needs_recovery）

    /// 写 `life_events(event_type = life_change, source = user, status = confirmed)`。
    func submitInterruptReason() {
        guard let reason = interruptReason else { return }
        let text = reason.leadsToRecord
            ? "这段时间我其实在动，只是没记下来。想把最近的补一条记录。"
            : "这段时间发生了什么：\(reason.label)。目标先按现在这样，不用催我。"
        Task { await self.submitDraft(text: text, fields: [:]) }
    }

    /// 「暂时跳过」什么都不写。
    func skipInterrupt() {
        interruptReason = nil
        notice = GoalNotice(text: "先放着，什么时候想说都行。")
    }

    // MARK: - B10 最小行动

    /// 「先做，之后再说」= 不恢复状态，只留一次行动记录（原型要求保留该路径）。
    func actFirstAndAskLater() {
        let text = detail?.nextStep?.text ?? "今天做一件 10 分钟内能完成的小事。"
        Task {
            await self.submitDraft(text: "今天先做这件小事：\(text)计划本身先保持原样。", fields: [:])
        }
    }

    func skipThisWeek() { minimalActionDismissed = true }

    // MARK: - C3 新建 / C6 C7 编辑（手动 CRUD）

    /// C3 与 C1「编辑」：表单字段和库列一一对应，直接写，不再绕对话。
    /// 「记不清」= `estimatedMinutes = 0`，本地后端与视图都按「未填」处理；
    /// 不给 `due_at`，无截止的任务永不进入逾期（C3 规范）。
    func saveTaskForm() {
        let title = taskTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            notice = GoalNotice(text: "写下要做什么，才能存进来。", tone: .warning)
            return
        }
        let isEdit = sheetTaskID != nil
        let minutes = taskMinutesUnknown ? 0 : taskMinutes
        let milestoneID = menuMilestone?.id ?? milestones.first(where: { $0.status == .active })?.id
        Task {
            guard begin() else { return }
            defer { end() }
            do {
                if let taskID = sheetTaskID {
                    _ = try await backend.updateTask(taskID,
                                                     TaskPatchInput(title: title,
                                                                    estimatedMinutes: minutes,
                                                                    milestoneID: milestoneID))
                } else {
                    _ = try await backend.createTask(TaskCreateInput(goalID: goalID,
                                                                     milestoneID: milestoneID,
                                                                     title: title,
                                                                     estimatedMinutes: minutes))
                }
                await load()
                self.sheet = nil
                self.taskTitle = ""
                self.notice = GoalNotice(text: isEdit ? "改好了。" : "加进来了。")
            } catch let error as BackendError {
                notice = GoalNotice(text: BackendUserMessage(error).text, tone: .warning)
            } catch {
                notice = GoalNotice(text: "没存下，这条只在这次会话里。", tone: .warning)
            }
        }
    }

    func deleteTask(_ taskID: UUID) {
        Task {
            guard begin() else { return }
            defer { end() }
            do {
                try await backend.deleteTask(taskID)
                await load()
                self.sheet = nil
                self.notice = GoalNotice(text: "删掉了。已发生的时间记录仍然留着。")
            } catch let error as BackendError {
                notice = GoalNotice(text: BackendUserMessage(error).text, tone: .warning)
            } catch {
                notice = GoalNotice(text: "没删掉，再试一次。", tone: .warning)
            }
        }
    }

    /// C6：只提交改动过的字段。空串表示「清掉」，未改的字段不下发。
    func saveGoalEdit() {
        let title = goalTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let desc = goalDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        let motive = goalMotivation.trimmingCharacters(in: .whitespacesAndNewlines)
        let outcome = goalOutcome.trimmingCharacters(in: .whitespacesAndNewlines)
        let changedDate = goalTargetDateOn != (goal?.targetDate != nil)
            || (goalTargetDateOn && goalTargetDate != goal?.targetDate)
        let patch = GoalPatchInput(title: title == goal?.title ? nil : title,
                                   domainName: nil,
                                   description: desc,
                                   motivation: motive,
                                   expectedOutcome: outcome,
                                   startDate: nil,
                                   targetDate: changedDate && goalTargetDateOn ? goalTargetDate : nil,
                                   clearTargetDate: changedDate && !goalTargetDateOn)
        guard title != goal?.title || !desc.isEmpty || !motive.isEmpty || !outcome.isEmpty || changedDate else {
            notice = GoalNotice(text: "至少留一项，全空的改动我不提交。", tone: .warning)
            return
        }
        Task {
            guard begin() else { return }
            defer { end() }
            do {
                _ = try await backend.updateGoal(goalID, patch)
                await load()
                self.sheet = nil
                self.notice = GoalNotice(text: "存好了。")
            } catch let error as BackendError {
                notice = GoalNotice(text: BackendUserMessage(error).text, tone: .warning)
            } catch {
                notice = GoalNotice(text: "没存下，这条改动还在你手上。", tone: .warning)
            }
        }
    }

    /// C7：新建走 `createMilestone`，改名走 `updateMilestone`。
    func saveMilestoneEdit() {
        let title = milestoneTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            notice = GoalNotice(text: "阶段名不能空着。", tone: .warning)
            return
        }
        let editing = sheetMilestoneID
        Task {
            guard begin() else { return }
            defer { end() }
            do {
                if let id = editing {
                    _ = try await backend.updateMilestone(id, MilestonePatchInput(title: title))
                } else {
                    _ = try await backend.createMilestone(goalID: goalID, title: title,
                                                          startDate: nil, targetDate: nil)
                }
                await load()
                self.sheet = nil
                self.milestoneTitle = ""
                self.notice = GoalNotice(text: editing == nil
                    ? "阶段加上了。任务和记录都能挂到它下面。"
                    : "改好了，已经引用它的记录跟着这个名字走。")
            } catch let error as BackendError {
                notice = GoalNotice(text: BackendUserMessage(error).text, tone: .warning)
            } catch {
                notice = GoalNotice(text: "没存下，再试一次。", tone: .warning)
            }
        }
    }

    func deleteMilestone(_ milestoneID: UUID) {
        Task {
            guard begin() else { return }
            defer { end() }
            do {
                try await backend.deleteMilestone(milestoneID)
                await load()
                self.sheet = nil
                self.notice = GoalNotice(text: "阶段删了，挂在下面的任务改成不归阶段，没有一起丢。")
            } catch let error as BackendError {
                notice = GoalNotice(text: BackendUserMessage(error).text, tone: .warning)
            } catch {
                notice = GoalNotice(text: "没删掉，再试一次。", tone: .warning)
            }
        }
    }

    // MARK: - C8 记录进展（复用首页 A5 的 UI 与写入范式）

    func commitRecord(goalID recordGoalID: UUID?, note: String, minutes: Int?) async -> Bool {
        let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            notice = GoalNotice(text: "写下做了什么，才能记下来。", tone: .warning)
            return false
        }
        guard begin() else { return false }
        defer { end() }
        do {
            let event = try await backend.recordActivity(goalID: recordGoalID ?? goalID,
                                                         note: text,
                                                         minutes: minutes)
            // 不重拉整页：新记录插到 B6 顶部就够，其余数据没变。
            extraEvents.insert(event, at: 0)
            return true
        } catch let error as BackendError {
            notice = GoalNotice(text: BackendUserMessage(error).text, tone: .warning)
            return false
        } catch {
            notice = GoalNotice(text: "没连上，这条还没记下。", tone: .warning)
            return false
        }
    }

    /// C5「删除目标及全部数据」：连带阶段与任务一起删。
    /// 已经发生过的行动记录默认不删——那是事实，不是计划。
    var deleteGoalCopy: String {
        let records = recordCount
        return records > 0
            ? "阶段和任务会一起删掉。\(records) 条已经发生的记录按你的选择处理。"
            : "删掉之后这个目标下的阶段和任务都没了，找不回来。"
    }

    /// 这个目标下已经发生的行动记录条数，决定删除时要不要给「一起删」。
    var recordCount: Int {
        detail?.recentEvents.filter { $0.goalTitle == goal?.title }.count ?? 0
    }

    /// 只有真的删过记录才需要说清「记录也没了」。
    var deleteGoalCascadeTitle: String {
        recordCount > 0 ? "连同 \(recordCount) 条记录一起删" : "连历史记录一起删"
    }

    func requestDeleteGoal() {
        sheet = nil
        confirm = .deleteGoal
    }

    /// `cascadeEvents` = true 时把那些行动记录一起删掉。
    func deleteGoal(cascadeEvents: Bool) {
        confirm = nil
        sheet = nil
        Task {
            guard begin() else { return }
            defer { end() }
            do {
                try await backend.deleteGoal(goalID, cascade: cascadeEvents)
                wantsDismiss = true
            } catch let error as BackendError {
                notice = GoalNotice(text: BackendUserMessage(error).text, tone: .warning)
            } catch {
                notice = GoalNotice(text: "没删掉，再试一次。", tone: .warning)
            }
        }
    }

    /// C5「这个目标的提醒」：单独开关，不影响其它目标。
    func toggleReminder() {
        goalReminderOn.toggle()
        notice = GoalNotice(text: goalReminderOn
            ? "只提醒这一个目标，其它目标不受影响。"
            : "这个目标的提醒先关掉，别的提醒不变。")
    }

    // MARK: - C4 依据（查看依据 / 同意 / 不是这样）

    /// 「不是这样」把这条 memory 置为 invalidated 并从下次上下文移除。
    /// 协议没有 memory 端点，走草案通道（红线⑥），不自己改内存糊弄过去。
    func invalidateBasis() {
        guard let memory = basisMemory else { return }
        let content = memory.content
        sheet = nil
        Task {
            await self.submitDraft(text: "「\(content)」这条推断不是这样，先撤掉它，下次别再拿它劝我。",
                                   fields: [:])
        }
    }

    /// 「同意」不写库：推断已由服务端维护，用户认可只是本次确认。
    func agreeBasis() {
        sheet = nil
        notice = GoalNotice(text: "知道了，这条继续留着。")
    }

    // MARK: - C8 选项（A5 只读 goalID / title）

    var recordGoals: [HomeDTO.FocusGoal] {
        guard let goal else { return [] }
        return [HomeDTO.FocusGoal(goalID: goal.id,
                                  title: goal.title,
                                  status: goal.status,
                                  displayStatus: goal.displayStatus,
                                  domainColor: goal.domain.color,
                                  milestoneCaption: milestones.first.map { $0.title } ?? "",
                                  lastActivityAt: goal.startDate ?? Date(),
                                  progress: goal.progress,
                                  nextTask: nil)]
    }

    // MARK: - 局部回写（状态流转不重拉整页）

    private func apply(_ dto: GoalStatusMutationDTO) {
        guard let old = detail?.goal else { return }
        let next = GoalDetailDTO.Goal(id: old.id,
                                      title: old.title,
                                      domain: old.domain,
                                      status: dto.status,
                                      displayStatus: dto.displayStatus,
                                      description: old.description,
                                      motivation: old.motivation,
                                      expectedOutcome: old.expectedOutcome,
                                      startDate: old.startDate,
                                      targetDate: old.targetDate,
                                      overdueDays: old.overdueDays,
                                      idleDays: dto.idleDays,
                                      progress: old.progress,
                                      timestamps: dto.timestamps)
        detail = GoalDetailDTO(goal: next,
                               milestones: milestones,
                               tasks: tasks,
                               recentEvents: detail?.recentEvents ?? [],
                               activitySummary: summaryForRebuild,
                               memories: memories,
                               nextStep: detail?.nextStep)
        if let event = dto.event { extraEvents.insert(event, at: 0) }
    }

    private func apply(_ dto: TaskMutationDTO) {
        guard tasks.contains(where: { $0.id == dto.taskID }) else { return }
        let rows = tasks.map { old -> GoalDetailDTO.Task in
            guard old.id == dto.taskID else { return old }
            return GoalDetailDTO.Task(id: old.id,
                                      milestoneID: old.milestoneID,
                                      title: old.title,
                                      status: dto.status,
                                      displayStatus: dto.displayStatus,
                                      estimatedMinutes: old.estimatedMinutes,
                                      startAt: dto.startAt,
                                      dueAt: dto.dueAt,
                                      overdueDays: dto.overdueDays,
                                      allowedActions: dto.allowedActions)
        }
        detail = GoalDetailDTO(goal: detail!.goal,
                               milestones: milestones,
                               tasks: rows,
                               recentEvents: detail?.recentEvents ?? [],
                               activitySummary: summaryForRebuild,
                               memories: memories,
                               nextStep: detail?.nextStep)
    }

    /// 重建 DTO 时的活动摘要兜底。
    private var summaryForRebuild: GoalDetailDTO.ActivitySummary {
        detail?.activitySummary ?? GoalDetailDTO.ActivitySummary(last30dCount: 0, caption: "最近 30 天还没有记录")
    }

    /// 草案通道：`sendChat` 取卡 → `commitDraft(.confirm)`。
    /// 卡片指向别的目标时不提交，避免把改动写到别的目标上。
    @discardableResult
    private func submitDraft(text: String, fields: [String: DraftValue]) async -> Bool {
        guard begin() else { return false }
        defer { end() }
        var draft: DraftCardDTO?
        var streamError: BackendError?
        for await event in backend.sendChat(text: text,
                                           conversationID: conversationID,
                                           currentFocusGoalID: goalID,
                                           clientMessageID: UUID()) {
            switch event {
            case .cardDraft(let card): draft = card
            case .error(let error): streamError = error
            default: break
            }
        }
        if let streamError {
            notice = GoalNotice(text: BackendUserMessage(streamError).text, tone: .warning)
            return false
        }
        guard let draft else {
            notice = GoalNotice(text: BackendUserMessage(.unsupportedIntent("")).text, tone: .warning)
            return false
        }
        if let cardGoal = draft.fields.first(where: { $0.key == "goal_id" })?.value?.uuidValue,
           cardGoal != goalID {
            notice = GoalNotice(text: "这条我先记在对话里，到对话里确认更安全。", tone: .warning)
            return false
        }
        var merged = fields
        merged["goal_id"] = .uuid(goalID)
        do {
            _ = try await backend.commitDraft(draftID: draft.draftID, decision: .confirm, fields: merged)
            // commit 只回 `written` / `goal_patch`，事件正文得由服务端重算，按 A5 范式重拉。
            extraEvents.removeAll()
            await load()
            return true
        } catch let error as BackendError {
            notice = GoalNotice(text: BackendUserMessage(error).text, tone: .warning)
            return false
        } catch {
            notice = GoalNotice(text: "没连上，这次没写进去。", tone: .warning)
            return false
        }
    }

    /// 只有「并发覆盖 / 服务不可用」这类才值得重拉；非法边是用户能看懂的结论。
    private static func refetchOn(_ error: BackendError) -> Bool {
        switch error {
        case .invalidTransition, .serverError, .decoding: return true
        case .rescheduleRequired, .draftExpired, .unsupportedIntent, .rateLimited, .network: return false
        }
    }

    private func begin() -> Bool {
        guard !isBusy else { return false }
        isBusy = true
        return true
    }

    private func end() { isBusy = false }
}

// MARK: - 支撑类型

/// C2 强制改期分支的数据。
struct GoalResumeBranch: Equatable {
    let taskID: UUID
    let taskTitle: String
    let originalDueAt: Date?
    /// 服务端 409 带回来的顺延建议值，UI 直接预填。
    let suggestedDueAt: Date
}

/// B9 的 5 个原因 chip（单选，不提供自由填写入口）。
enum GoalInterruptReason: String, CaseIterable, Identifiable {
    case busy
    case body
    case lowEnergy
    case tooHeavy
    case actuallyMoving

    var id: String { rawValue }

    var label: String {
        switch self {
        case .busy:           return "工作变忙了"
        case .body:           return "身体不太舒服"
        case .lowEnergy:      return "提不起劲"
        case .tooHeavy:       return "计划太重了"
        case .actuallyMoving: return "其实在动，只是没记"
        }
    }

    /// 这一条引导补记录，而不是只写原因。
    var leadsToRecord: Bool { self == .actuallyMoving }
}

/// 轻提示。
struct GoalNotice: Identifiable {
    enum Tone { case quiet, warning }
    let text: String
    var tone: Tone = .quiet
    let id = UUID()
}

/// 状态与动作的文案集中在这里，视图里不出现散落的文案分支。
enum GoalStatusCopy {
    static func actionTitle(to: GoalStatus, from: GoalStatus) -> String {
        switch to {
        case .planning:      return "回到规划"
        case .active:        return from == .planning ? "开始执行" : "重新开始"
        case .paused:        return "暂停这个目标"
        case .completed:     return "标记完成"
        case .abandoned:     return "放弃目标"
        case .needsRecovery: return "先放一放"
        }
    }

    static func goalDone(_ to: GoalStatus) -> String {
        switch to {
        case .planning:      return "回到规划，先把它想清楚。"
        case .active:        return "已经重新开始了。"
        case .paused:        return "已暂停，什么时候想继续都可以。"
        case .completed:     return "记为完成，这段过程都留着。"
        case .abandoned:     return "已放弃，记录仍然完整保留。"
        case .needsRecovery: return "先放一放。"
        }
    }

    /// 二次确认层的说明句：不评判、不催促（红线④），并明确记录会保留。
    static func confirmText(_ to: GoalStatus) -> String {
        switch to {
        case .planning:      return "回到规划状态，已有的阶段与记录不动。"
        case .active:        return "状态变为「进行中」。之前的记录全部保留，计划不重置、不补档。"
        case .paused:        return "暂停只由你主动触发，系统不会自己暂停。想继续随时点回来。"
        case .completed:     return "阶段与任务转为只读，已经发生过的记录仍然计入成长页。"
        case .abandoned:     return "这是合理止损。历史数据完整保留，以后还能重新开始。"
        case .needsRecovery: return "先放一放，不算失败，也不会催你。"
        }
    }

    static func taskDone(_ action: TaskAction) -> String {
        switch action {
        case .start:      return "已经开始了。"
        case .complete:   return "记上了，这条完成。"
        case .pause:      return "先停在这儿，随时能接上。"
        case .resume:     return "已经继续了。"
        case .reopen:     return "重新开启，回到未开始。"
        case .correct:    return "这次完成已撤销。"
        case .reschedule: return "截止日已经挪开了。"
        case .abandon:    return "已放弃，这条记录还在。"
        case .edit, .unknown: return "已更新。"
        }
    }
}

/// 把服务端下发的日期念成人话。只做格式化，不做任何状态判定。
enum GoalDateText {
    private static func make(_ template: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.setLocalizedDateFormatFromTemplate(template)
        return f
    }

    private static let monthDayFormatter = make("M月d日")
    private static let yearMonthFormatter = make("yyyy年M月")
    private static let shortFormatter = make("MM/dd")

    static func monthDay(_ date: Date) -> String { monthDayFormatter.string(from: date) }

    /// B1 的期望日期，原型写作「期望 2027 年 4 月底」。
    static func expected(_ date: Date) -> String { "期望 \(yearMonthFormatter.string(from: date)) 底" }

    /// B4 阶段区间；缺端点就不编。
    static func range(from start: Date?, to end: Date?) -> String {
        switch (start, end) {
        case let (a?, b?): return "\(shortFormatter.string(from: a)) – \(shortFormatter.string(from: b))"
        case let (nil, b?): return "计划至 \(shortFormatter.string(from: b))"
        case let (a?, nil): return "\(shortFormatter.string(from: a)) 起"
        case (nil, nil):    return "还没定时间"
        }
    }
}

/// B6 事件来源的中性说法。`LifeEventSource` 本身没有 label，文案集中在这里。
enum GoalEventSourceText {
    static func label(_ source: LifeEventSource) -> String {
        switch source {
        case .user: return "你记录"
        case .ai:   return "AI 推断"
        case .system: return "系统"
        }
    }
}

/// C1 每一项动作后面的「写入效果」说明（原型 C1 表格右列）。
/// 只解释服务端会做什么，不参与按钮渲染。
enum GoalTaskActionCopy {
    static func effect(_ action: TaskAction) -> String {
        switch action {
        case .start:      return "→ in_progress · 写 start_at"
        case .complete:   return "→ completed · 记一条 action_completed"
        case .pause:      return "→ paused · 暂停期间不再计逾期"
        case .resume:     return "→ 沿用暂停前的存储态"
        case .reopen:     return "→ todo · 已有记录保留"
        case .correct:    return "→ in_progress · 同时软删那次完成记录"
        case .reschedule: return "仅更新 due_at · 不写状态"
        case .abandon:    return "→ abandoned · 需要二次确认"
        case .edit:       return "只改标题与预计时长"
        case .unknown:    return "由服务端定义"
        }
    }
}
