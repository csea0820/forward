import Foundation
import LifeMateKit

/// 本地后端：数据真的存在设备上，可以新建、修改、删除目标与任务。
///
/// 与真实服务端的分工（原型 10 节「本地实现 vs 服务端」）：
/// · `display_status`、`allowed_actions`、流转校验在这里算，用的是 kit 里
///   与服务端同构的那份规则（`DisplayStatusRule` / `GoalTransitionGuard` /
///   `TaskTransitionGuard`）。接上服务端后这些字段改成直接读响应，视图不用动。
/// · 中断检测在这里只做「发现」，不替用户改状态（PRD 3.3.2 第 2 条）。
///
/// 视图代码禁止调用 `DisplayStatusRule`，一律读 DTO 字段。
///
/// 一处口径要知道：`milestones[].task_total / task_done` 是**计划口径**，由用户填写；
/// `tasks[]` 允许只是示例子集，两者数量可以不一致。视图统计一律读这两个字段，
/// 不要自己 `tasks.filter(milestone_id)` 去数。
class LocalBackend: LifeMateBackend, @unchecked Sendable {

    /// 状态变更触发方。`.ai` / `.system` 时，`user_only` 边
    /// （active→paused、active→completed）返回 409，用于验收「AI 可以建议但不能代写」。
    /// 界面上直接点按钮走 `.user`；草案确认走 `.ai`。
    var actor: StatusChangeActor = .user

    /// 时间口径。真实使用取当前时间；演示与自测可注入固定时刻。
    var clock: () -> Date = { Date() }
    private var now: Date { clock() }

    private let lock = NSLock()
    private var store: Store
    /// 对话的多轮上下文，按会话 id 存在内存里，不落盘。
    /// 聊天记录不是业务事实，重开 App 从本地库重建上下文即可。
    private var histories: [UUID: [OpenAIChatClient.Message]] = [:]
    /// 上下文里最多带几轮。再多既不省钱也没帮助。
    private static let maxTurns = 6
    /// nil 表示不落盘（Preview 与单测用）。
    private let repository: StoreRepository?
    /// nil 表示还没配好模型服务，对话退回本地占位实现。
    var chatClient: OpenAIChatClient?

    /// 兼容既有引用：两张演示草案的 id 归属于样例数据集，不属于运行时。
    static let expiredDraftID = SampleData.expiredDraftID
    static let conflictDraftID = SampleData.conflictDraftID

    init(store explicit: Store? = nil,
         persist: Bool = true,
         actor: StatusChangeActor = .user,
         chatClient: OpenAIChatClient? = nil,
         clock: @escaping () -> Date = { Date() }) {
        let repository = persist ? StoreRepository() : nil
        self.repository = repository
        self.actor = actor
        self.chatClient = chatClient
        self.clock = clock
        self.store = explicit ?? repository?.load() ?? .fresh
    }

    // MARK: - 本地库状态

    var hasAnyData: Bool {
        lock.lmWithLock { !store.goals.isEmpty || !store.events.isEmpty }
    }

    /// 载入示例数据（设置页入口）。与已有数据按 id 合并，不覆盖用户自己建的东西。
    func loadSampleData() {
        mutate { store in
            let sample = SampleData.store(clock: RelativeClock(now: now))
            for (id, goal) in sample.goals where store.goals[id] == nil {
                store.goals[id] = goal
            }
            store.events.append(contentsOf: sample.events.filter { incoming in
                !store.events.contains { $0.eventID == incoming.eventID }
            })
            store.resort()
        }
    }

    /// 清空本地业务数据，回到全新用户的首启状态。
    func clearAllData() {
        mutate { $0 = .fresh }
    }

    /// 设置页只读用：当前这份库的快照。返回的是副本，改不到正在用的实例。
    func currentStoreSnapshot() -> Store {
        lock.lmWithLock { store }
    }

    // MARK: - 写入公共设施

    /// 所有写入路径的统一收口：持锁改内存 → 落盘。
    /// 现有实现里那些 `lock.lmWithLock { … }` 是同一语义，保持原样但在返回前调 `saveLocked()`。
    @discardableResult
    func mutate(_ body: (inout Store) -> Void) -> Bool {
        lock.lmWithLock {
            body(&store)
            return saveLocked()
        }
    }

    /// 只能在持有锁的代码路径里调用。返回落盘是否成功；不落盘时算成功。
    @discardableResult
    private func saveLocked() -> Bool {
        repository?.save(store) ?? true
    }

    // MARK: - 读取

    func fetchHome() async throws -> HomeDTO {
        try await latency()
        let snapshot = lock.lmWithLock { store }
        return snapshot.home(now: now)
    }

    func fetchGoalList(section: GoalListSection) async throws -> GoalListDTO {
        try await latency()
        let snapshot = lock.lmWithLock { store }
        return snapshot.goalList(section: section, now: now)
    }

    func fetchGoalDetail(id: UUID) async throws -> GoalDetailDTO {
        try await latency()
        let snapshot = lock.lmWithLock { store }
        guard let goal = snapshot.goals[id] else {
            throw BackendError.serverError(message: "这个目标不在了，可能已被删除")
        }
        return snapshot.detail(of: goal, now: now)
    }

    // MARK: - 状态写入

    func transitionGoal(id: UUID, to status: GoalStatus) async throws -> GoalStatusMutationDTO {
        try await latency()
        return try lock.lmWithLock {
            guard var goal = store.goals[id] else {
                throw BackendError.serverError(message: "这个目标不在了，可能已被删除")
            }
            // 先查矩阵合法性，再查 user_only 权限，与服务端同一顺序。
            do {
                try GoalTransitionGuard.perform(GoalTransitions.Edge(goal.status, status), by: actor)
            } catch let error as StatusTransitionError {
                throw BackendError.invalidTransition(from: goal.status.rawValue,
                                                     to: status.rawValue,
                                                     message: Self.explain(error))
            }
            goal.status = status
            goal.timestamps = goal.timestamps.applying(status: status, at: now)
            if status == .active { goal.lastActivityAt = now }
            store.goals[id] = goal

            let event = LifeEventDTO(eventID: UUID(),
                                     eventType: Self.eventType(for: status),
                                     title: Self.eventTitle(for: status, goal: goal.title),
                                     occurredAt: now,
                                     source: actor.lifeEventSource,
                                     status: .confirmed,
                                     goalTitle: goal.title,
                                     durationMinutes: nil)
            store.events.insert(event, at: 0)
            saveLocked()

            return GoalStatusMutationDTO(goalID: goal.id,
                                         status: goal.status,
                                         displayStatus: DisplayStatusRule.computeGoalDisplay(status: goal.status),
                                         timestamps: GoalDetailDTO.StatusTimestampsDTO(goal.timestamps),
                                         idleDays: goal.idleDays(now: now),
                                         event: event)
        }
    }

    func transitionTask(id: UUID, action: TaskAction) async throws -> TaskMutationDTO {
        try await latency()
        return try lock.lmWithLock {
            guard let ownerID = store.taskOwner[id], var goal = store.goals[ownerID],
                  let index = goal.tasks.firstIndex(where: { $0.id == id }) else {
                throw BackendError.serverError(message: "这件事找不到了")
            }
            var task = goal.tasks[index]

            // 4.4.3 规则 2：paused 任务 due_at 已过期，恢复那一刻就进逾期，必须先改期。
            if action == .resume,
               DisplayStatusRule.resumeNeedsReschedule(currentStatus: task.status,
                                                       nextStatus: .inProgress,
                                                       dueAt: task.dueAt,
                                                       now: now) {
                throw BackendError(from: .init(code: .resumeRequiresReschedule,
                                               message: "这个任务已过截止时间，先改期才能继续",
                                               suggestedDueAt: suggestedDueAt(for: task),
                                               retryAfterSeconds: nil),
                                   taskID: task.id)
            }

            do {
                task.status = try TaskTransitionGuard.apply(current: task.status, action: action)
            } catch let error as StatusTransitionError {
                throw BackendError.invalidTransition(from: error.fromRaw,
                                                     to: error.toRaw,
                                                     message: Self.explain(error))
            }
            switch action {
            case .start, .resume, .correct:
                if task.startAt == nil { task.startAt = now }
            case .complete:
                task.completedAt = now
            case .reschedule:
                task.dueAt = suggestedDueAt(for: task)
            case .reopen:
                task.startAt = nil
            case .pause, .abandon, .edit, .unknown:
                break
            }
            task.timestamps = task.timestamps.applying(status: task.status, at: now)
            goal.tasks[index] = task
            goal.lastActivityAt = now
            store.goals[ownerID] = goal

            if action == .complete {
                store.events.insert(LifeEventDTO(eventID: UUID(),
                                                 eventType: .actionCompleted,
                                                 title: task.title,
                                                 occurredAt: now,
                                                 source: actor.lifeEventSource,
                                                 status: .confirmed,
                                                 goalTitle: goal.title,
                                                 durationMinutes: task.estimatedMinutes),
                                    at: 0)
            }
            let reading = task.reading(with: now)
            saveLocked()
            return TaskMutationDTO(taskID: task.id,
                                   status: task.status,
                                   displayStatus: reading.displayStatus,
                                   overdueDays: reading.overdueDays,
                                   dueAt: task.dueAt,
                                   startAt: task.startAt,
                                   timestamps: GoalDetailDTO.StatusTimestampsDTO(task.timestamps),
                                   allowedActions: reading.allowedActions)
        }
    }

    // MARK: - 对话

    func sendChat(text: String,
                  conversationID: UUID,
                  currentFocusGoalID: UUID?,
                  clientMessageID: UUID) -> AsyncStream<ChatStreamEvent> {
        let request = ChatRequestBody(conversationID: conversationID,
                                      currentFocus: currentFocusGoalID.map(FocusCursor.goal),
                                      content: text,
                                      clientMessageID: clientMessageID)
        let clock = now
        return AsyncStream { continuation in
            let job = Task { [weak self] in
                guard let self else {
                    continuation.finish()
                    return
                }
                await self.streamTurn(request: request, clock: clock, into: continuation)
            }
            continuation.onTermination = { _ in job.cancel() }
        }
    }

    private func streamTurn(request: ChatRequestBody,
                            clock: Date,
                            into continuation: AsyncStream<ChatStreamEvent>.Continuation) async {
        let trimmed = request.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            continuation.yield(.error(.unsupportedIntent("还没有可处理的内容")))
            continuation.finish()
            return
        }
        // 逾期不可写，模型侧也要拒（原型 1651 行）。
        if trimmed.contains("标记逾期") || trimmed.contains("改成逾期") {
            continuation.yield(.messageDelta(text: "逾期不用标记，它由截止时间算出来。"))
            continuation.yield(.error(.unsupportedIntent("overdue 不接受写入")))
            continuation.finish()
            return
        }
        if let client = lock.lmWithLock({ chatClient }) {
            await streamWithModel(client, request: request, text: trimmed,
                                 clock: clock, into: continuation)
            return
        }
        await streamScripted(request: request, text: trimmed, clock: clock, into: continuation)
    }

    // MARK: 真实模型通路

    /// 流式正文 + 末尾 ```json 草案。模型没产出可用草案时只出文本，不硬凑卡片。
    private func streamWithModel(_ client: OpenAIChatClient,
                                 request: ChatRequestBody,
                                 text: String,
                                 clock: Date,
                                 into continuation: AsyncStream<ChatStreamEvent>.Continuation) async {
        let snapshot = lock.lmWithLock { conversationSnapshot(focus: request.currentFocus?.goalID) }
        var history = lock.lmWithLock { histories[request.conversationID] ?? [] }
        if history.isEmpty {
            history.append(.init(role: "system",
                                 content: ModelSettings.systemPrompt + "\n\n" + snapshot))
        }
        history.append(.init(role: "user", content: text))

        let filter = ModelTextFilter()
        var answer = ""
        var failed: BackendError?
        do {
            for try await chunk in client.streamText(messages: history) {
                answer += chunk
                let flushed = filter.consume(chunk)
                if !flushed.isEmpty { continuation.yield(.messageDelta(text: flushed)) }
            }
            let tail = filter.finish()
            if !tail.isEmpty { continuation.yield(.messageDelta(text: tail)) }
        } catch {
            failed = Self.map(error)
        }

        if let draft = lock.lmWithLock({ recordDraft(from: filter.jsonBlock, clock: clock) }) {
            continuation.yield(.cardDraft(draft))
            continuation.yield(.trace(.init(reads: 3, writes: 0, items: [
                .init(tool: "read_goals", effect: .read, evidence: ["goals", "tasks"]),
                .init(tool: "read_life_events", effect: .read, evidence: ["life_events"]),
                .init(tool: "propose_draft", effect: .suggest, evidence: [draft.draftID.uuidString.lowercased()])
            ])))
        }
        if let failed { continuation.yield(.error(failed)) }
        continuation.yield(.messageDone(messageID: UUID()))
        continuation.finish()

        // 只有真正拿到回答才记进多轮上下文，失败的那轮不污染历史。
        guard failed == nil, !answer.isEmpty else { return }
        lock.lmWithLock {
            var next = history
            next.append(.init(role: "assistant", content: filter.visibleText))
            histories[request.conversationID] = Array(next.suffix(Self.maxTurns * 2 + 1))
        }
    }

    /// 模型给的草案 JSON → 本地草案记录。解析不出来就返回 nil，界面上只是没卡。
    private func recordDraft(from raw: String?, clock: Date) -> DraftCardDTO? {
        guard let raw, let data = raw.data(using: .utf8),
              let proposal = try? LMJSON.decoder.decode(DraftProposal.self, from: data) else { return nil }
        let kind = proposal.kind?.kindValue ?? .actionDraft
        // 实测模型经常只写 note 不写 title，标题缺就按类型补一句，
        // 别让一条能确认的草案因为少了标题被整条丢掉。
        // 创建意图卡上那个名字就是将来目标的标题，所以 `goal_title` 优先。
        let heading = kind == .goalDraft
            ? (proposal.goalTitle?.trimmed.nilIfBlank ?? proposal.titleValue)
            : proposal.titleValue
        let title = heading
            ?? proposal.note?.trimmed.nilIfBlank
            ?? Self.fallbackDraftTitle(kind)
        guard !title.isEmpty else { return nil }

        let candidates = store.order.compactMap { store.goals[$0] }
        let resolvedGoal: GoalRecord? = {
            if let id = proposal.goalIDValue { return store.goals[id] }
            guard let name = proposal.goalTitle?.trimmed, !name.isEmpty else { return nil }
            return candidates.first { $0.title == name }
                ?? candidates.first { $0.title.contains(name) || name.contains($0.title) }
        }()
        let resolvedTask: TaskRecord? = {
            guard let id = proposal.taskIDValue else { return nil }
            return store.taskOwner[id].flatMap { store.goals[$0]?.tasks.first { $0.id == id } }
        }()
        let id = UUID()
        let draft = DraftRecord(id: id,
                                kind: kind,
                                title: title,
                                goalID: resolvedGoal?.id,
                                taskID: resolvedTask?.id,
                                minutes: max(0, proposal.durationMinutes ?? 0),
                                expiresAt: clock.addingTimeInterval(24 * 3600),
                                resolved: false)
        store.drafts[id] = draft
        saveLocked()
        return draft.card(goalCandidates: candidates.map { .init(goalID: $0.id, title: $0.title) })
    }

    /// 没有标题时给一张卡的中性默认名，措辞保持「等你确认」而不是已经做完。
    private static func fallbackDraftTitle(_ kind: DraftKind) -> String {
        switch kind {
        case .actionDraft: return "记一条进展"
        case .goalDraft: return "新建一个目标"
        case .planDraft: return "调整计划"
        case .recoveryDraft: return "回到这件事"
        case .reflectionDraft: return "写一段复盘"
        case .memoryDraft: return "记一条备忘"
        case .unknown: return "确认一下"
        }
    }

    private static func map(_ error: Error) -> BackendError {
        if let chat = error as? ChatBackendError {
            switch chat {
            case .notConfigured: return .serverError(message: "还没配好模型服务")
            case .status(401, _), .status(403, _): return .serverError(message: "模型服务拒绝了这把 Key")
            case .status(429, _): return .rateLimited(retryAfterSeconds: 30)
            case .status(let code, let detail): return .serverError(message: "模型服务返回 \(code)：\(detail)")
            case .upstream(let detail): return .serverError(message: detail)
            case .transport: return .network(underlying: "chat stream")
            }
        }
        return .network(underlying: error.localizedDescription)
    }

    /// 把本地库的当前事实压成一段上下文喂给模型。
    /// 只给事实，不给「建议你做什么」——建议由模型自己出，避免我们把它的话又复述一遍。
    private func conversationSnapshot(focus: UUID?) -> String {
        let goals = store.order.compactMap { store.goals[$0] }
        guard !goals.isEmpty else {
            return "用户目前还没有任何目标。今天是 \(Self.dateString(now))。"
        }
        var lines = ["今天是 \(Self.dateString(now))。用户已有的目标："]
        for goal in goals {
            let open = goal.tasks.filter { $0.status == .todo || $0.status == .inProgress }
            lines.append("- id=\(goal.id.uuidString.lowercased()) 「\(goal.title)」"
                + " 状态=\(goal.status.rawValue)"
                + " 最近记录=\(Self.dateString(goal.lastActivityAt))"
                + " 未完成任务=\(open.count)"
                + (focus == goal.id ? "（当前聚焦）" : ""))
        }
        return lines.joined(separator: "\n")
    }

    private static func dateString(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: date)
    }

    // MARK: 占位通路（未配模型服务时）

    private func streamScripted(request: ChatRequestBody,
                                text: String,
                                clock: Date,
                                into continuation: AsyncStream<ChatStreamEvent>.Continuation) async {
        let draft = lock.lmWithLock { makeDraft(matching: text, clock: clock) }
        let chunks = draft.kind == .recoveryDraft
            ? ["我把「重新开始」这件事排好了。", "先按每次 15 分钟做三次，再看要不要调。"]
            : ["这一课你卡了两次，", "第三次才讲开。我把它记成一次 80 分钟的投入。"]
        for chunk in chunks {
            if Task.isCancelled { break }
            continuation.yield(.messageDelta(text: chunk))
            try? await Task.sleep(nanoseconds: 220_000_000)
        }
        continuation.yield(.cardDraft(draft))
        continuation.yield(.trace(.init(reads: 6, writes: 0, items: [
            .init(tool: "retrieve_memories", effect: .read, evidence: ["evt…4f2", "evt…8a1"]),
            .init(tool: "match_goal", effect: .read, evidence: ["goal…1a7"]),
            .init(tool: "propose_draft", effect: .suggest, evidence: [draft.draftID.uuidString.lowercased()])
        ])))
        continuation.yield(.messageDone(messageID: UUID()))
        continuation.finish()
    }

    /// 按文本挑意图；写库前的状态只存在于内存，确认后才落。
    private func makeDraft(matching text: String, clock: Date) -> DraftCardDTO {
        let wantsRecovery = text.contains("恢复") || text.contains("重新开始") || text.contains("捡起来")
        let candidates = store.order.compactMap { store.goals[$0] }
            .filter { $0.status == .active || $0.status == .needsRecovery }
        let target = wantsRecovery
            ? candidates.first { $0.status == .needsRecovery }
            : candidates.first { $0.status == .active }
        let task = target?.tasks.first { $0.status == .todo || $0.status == .inProgress }
        let id = UUID()
        let minutes = wantsRecovery ? 15 : 80
        let kind: DraftKind = wantsRecovery ? .recoveryDraft : .actionDraft
        let draft = DraftRecord(id: id,
                                kind: kind,
                                title: wantsRecovery ? "重新开始「\(target?.title ?? "")」" : (task?.title ?? "记录一件事"),
                                goalID: target?.id,
                                taskID: wantsRecovery ? nil : task?.id,
                                minutes: minutes,
                                expiresAt: clock.addingTimeInterval(24 * 3600),
                                resolved: false)
        store.drafts[id] = draft
        saveLocked()
        return draft.card(goalCandidates: candidates.map { .init(goalID: $0.id, title: $0.title) })
    }

    func commitDraft(draftID: UUID,
                     decision: DraftDecision,
                     fields: [String: DraftValue]) async throws -> DraftCommitDTO {
        try await latency()
        return try lock.lmWithLock {
            guard let draft = store.drafts[draftID] else {
                throw BackendError.draftExpired(draftID: draftID)
            }
            guard draft.expiresAt > now else {
                throw BackendError(from: .init(code: .draftExpired,
                                               message: "这次没确认，已跳过",
                                               suggestedDueAt: nil,
                                               retryAfterSeconds: nil),
                                   draftID: draft.id)
            }
            guard !draft.resolved else {
                throw BackendError.invalidTransition(from: draft.kind.wireValue,
                                                     to: "already_resolved",
                                                     message: "这张卡已经处理过了")
            }
            if decision == .reject {
                store.drafts[draftID] = draft.copy(resolved: true)
                saveLocked()
                return DraftCommitDTO(written: [], goalPatch: nil)
            }

            // 「创建意图」这张卡的语义是新建目标，不是往已有目标上记一笔。
            if draft.kind == .goalDraft {
                return try commitGoalDraft(draft, draftID: draftID, fields: fields)
            }

            // 服务端重算一遍校验：goal_id 可以被用户改写（decision = modify）。
            let resolvedGoalID = fields["goal_id"]?.uuidValue ?? draft.goalID
            guard let goalID = resolvedGoalID, var goal = store.goals[goalID] else {
                throw BackendError(from: .init(code: .unsupportedIntent,
                                               message: "这件事我暂时还做不了，可以先记下来",
                                               suggestedDueAt: nil, retryAfterSeconds: nil))
            }
            // 结束态目标上不允许再记事情 = 非法流转 409。
            if goal.status == .completed || goal.status == .abandoned {
                throw BackendError.invalidTransition(from: goal.status.rawValue,
                                                     to: TaskStatus.completed.rawValue,
                                                     message: "这个目标已经是结束态，不能再往里记事情")
            }

            let minutes = fields["duration_minutes"]?.intValue ?? draft.minutes
            var written: [DraftCommitDTO.Written] = []
            let event = LifeEventDTO(eventID: UUID(),
                                     eventType: draft.kind == .recoveryDraft ? .goalResumed : .actionCompleted,
                                     title: draft.title,
                                     occurredAt: now,
                                     source: .ai,
                                     status: .confirmed,
                                     goalTitle: goal.title,
                                     durationMinutes: minutes)
            store.events.insert(event, at: 0)
            written.append(.init(table: "life_events", id: event.eventID, status: .confirmed))

            if let taskID = draft.taskID, let index = goal.tasks.firstIndex(where: { $0.id == taskID }) {
                var task = goal.tasks[index]
                task.status = .completed
                task.completedAt = now
                task.timestamps = task.timestamps.applying(status: TaskStatus.completed, at: now)
                goal.tasks[index] = task
                written.append(.init(table: "tasks", id: task.id, status: .completed))
            }
            goal.lastActivityAt = now
            if draft.kind == .recoveryDraft, goal.status == .needsRecovery {
                // 草案确认也是一次状态流转，必须过守卫；触发方是 .ai，
                // 但因为用户已经点了确认，needs_recovery→active 不在 user_only 边里。
                do {
                    try GoalTransitionGuard.perform(GoalTransitions.Edge(goal.status, .active), by: .ai)
                } catch let error as StatusTransitionError {
                    throw BackendError.invalidTransition(from: error.fromRaw,
                                                          to: GoalStatus.active.rawValue,
                                                          message: Self.explain(error))
                }
                goal.status = .active
                goal.timestamps = goal.timestamps.applying(status: GoalStatus.active, at: now)
            }
            store.goals[goalID] = goal
            store.drafts[draftID] = draft.copy(resolved: true)
            saveLocked()
            return DraftCommitDTO(written: written, goalPatch: .init(lastActivityAt: goal.lastActivityAt))
        }
    }

    /// 只能在持有锁的路径里调用。
    ///
    /// 实测模型会把「改已有目标的计划」也报成 `kind:"goal"` 并带上已有的 goal_id，
    /// 这种情况下若照字面新建就会多出一个重复目标，所以先查归属：
    /// 草案已经挂到某个目标上，就把它当成一次不支持的改写请求退回给用户，绝不建第二个。
    private func commitGoalDraft(_ draft: DraftRecord,
                                 draftID: UUID,
                                 fields: [String: DraftValue]) throws -> DraftCommitDTO {
        let attached = fields["goal_id"]?.uuidValue ?? draft.goalID
        if let attached, let existing = store.goals[attached] {
            throw BackendError.unsupportedIntent(
                "「\(existing.title)」已经在这儿了，改它的计划到详情页动手。")
        }
        let name = (fields["name"]?.stringValue ?? draft.title).trimmed
        guard !name.isEmpty else {
            throw BackendError.unsupportedIntent("先给这件事起个名字，哪怕很短。")
        }
        if let same = store.order.compactMap({ store.goals[$0] }).first(where: { $0.title == name }) {
            throw BackendError.unsupportedIntent("「\(same.title)」已经有了，不用再建一个。")
        }
        // 确认按钮写的是「就这样开始」，所以按用户意愿直接落到 active，
        // 与列表页手动新建时打开「立刻开始」是同一条路径。
        let goal = insertGoal(title: name, input: .init(title: name, startNow: true))
        store.drafts[draftID] = draft.copy(resolved: true)
        saveLocked()
        return DraftCommitDTO(written: [.init(table: "goals", id: goal.id, status: .confirmed)],
                              goalPatch: nil)
    }

    // MARK: - 手动 CRUD

    // PRD 4.3.1：目标有两种创建方式（AI 对话 / 手动创建），两者都必须真的能写库。
    // 这些方法只改档案字段，状态一律仍走 `transitionGoal` / `transitionTask`，
    // 免得出现「编辑顺手把状态改了」这种绕过流转矩阵的路径。

    /// 手动补记。与 `commitDraft` 的区别只有一件事：这里没有 AI 参与，
    /// 用户写的那句原话就是记录本身，所以 `source` 是 `.user`。
    func recordActivity(goalID: UUID, note: String, minutes: Int?) async throws -> LifeEventDTO {
        try await latency()
        let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            throw BackendError.unsupportedIntent("写下做了什么，才能记下来。")
        }
        return try lock.lmWithLock {
            guard var goal = store.goals[goalID] else {
                throw BackendError.serverError(message: "这个目标找不到了")
            }
            if goal.status == .completed || goal.status == .abandoned {
                throw BackendError.invalidTransition(from: goal.status.rawValue,
                                                     to: goal.status.rawValue,
                                                     message: "这个目标已经是结束态，不能再往里记事情")
            }
            let event = LifeEventDTO(eventID: UUID(),
                                     eventType: .actionCompleted,
                                     title: text,
                                     occurredAt: now,
                                     source: .user,
                                     status: .confirmed,
                                     goalTitle: goal.title,
                                     durationMinutes: minutes)
            store.events.insert(event, at: 0)
            goal.lastActivityAt = now
            store.goals[goalID] = goal
            saveLocked()
            return event
        }
    }

    func createGoal(_ input: GoalCreateInput) async throws -> GoalDetailDTO {
        try await latency()
        let title = input.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            throw BackendError.unsupportedIntent("先给这件事起个名字，哪怕很短。")
        }
        return lock.lmWithLock { store.detail(of: insertGoal(title: title, input: input), now: now) }
    }

    /// 只能在持有锁的路径里调用：写一条目标档案。
    /// 手动新建与 AI「创建意图」草案确认后都走这里，两条路径落的是同一张表。
    @discardableResult
    private func insertGoal(title: String, input: GoalCreateInput) -> GoalRecord {
        let start = input.startDate ?? now
        let status: GoalStatus = input.startNow ? .active : .planning
        var timestamps = StatusTimestamps.empty
        timestamps = timestamps.applying(status: .planning, at: start)
        if input.startNow { timestamps = timestamps.applying(status: .active, at: start) }
        let goal = GoalRecord(id: UUID(),
                              rank: (store.goals.values.map(\.rank).max() ?? 0) + 1,
                              title: title,
                              domainName: input.domainName.isEmpty ? "未分类" : input.domainName,
                              domainColor: Self.domainColor(for: input.domainName),
                              status: status,
                              brief: input.description?.nilIfBlank,
                              motivation: input.motivation?.nilIfBlank,
                              expectedOutcome: input.expectedOutcome?.nilIfBlank,
                              startDate: input.startDate,
                              targetDate: input.targetDate,
                              lastActivityAt: start,
                              createdAt: start,
                              timestamps: timestamps,
                              milestones: [],
                              tasks: [],
                              memories: [],
                              activity: .init(last30dCount: 0, caption: "还没开始"))
        store.goals[goal.id] = goal
        store.resort()
        store.append(event: Self.goalCreatedEvent(goal: goal, at: now, source: actor.lifeEventSource))
        saveLocked()
        return goal
    }

    func updateGoal(_ goalID: UUID, _ patch: GoalPatchInput) async throws -> GoalDetailDTO {
        try await latency()
        return try lock.lmWithLock {
            guard var goal = store.goals[goalID] else {
                throw BackendError.serverError(message: "这个目标不在了，可能已被删除")
            }
            let previousTitle = goal.title
            if let title = patch.title?.nilIfBlank { goal.title = title }
            if let domain = patch.domainName?.nilIfBlank {
                goal.domainName = domain
                goal.domainColor = Self.domainColor(for: domain)
            }
            if let brief = patch.description { goal.brief = brief.nilIfBlank }
            if let motivation = patch.motivation { goal.motivation = motivation.nilIfBlank }
            if let outcome = patch.expectedOutcome { goal.expectedOutcome = outcome.nilIfBlank }
            if let start = patch.startDate { goal.startDate = start }
            if patch.clearTargetDate {
                goal.targetDate = nil
            } else if let target = patch.targetDate {
                goal.targetDate = target
            }
            store.goals[goalID] = goal
            // 详情页 B6 按 goal_title 过滤事件，改名后把历史事件一起带上，避免记录断层。
            if goal.title != previousTitle {
                for index in store.events.indices where store.events[index].goalTitle == previousTitle {
                    store.events[index].goalTitle = goal.title
                }
            }
            saveLocked()
            return store.detail(of: goal, now: now)
        }
    }

    func deleteGoal(_ goalID: UUID, cascade: Bool) async throws {
        try await latency()
        try lock.lmWithLock {
            guard let goal = store.goals[goalID] else { return }
            let records = store.events.filter { $0.goalTitle == goal.title }.count
            if records > 0 && !cascade {
                throw BackendError.unsupportedIntent(
                    "「\(goal.title)」下已经有 \(records) 条行动记录，删掉就一起没了。确认要删再选「连同记录一起删」。")
            }
            store.goals.removeValue(forKey: goalID)
            store.order.removeAll { $0 == goalID }
            store.drafts = store.drafts.filter { $0.value.goalID != goalID }
            // 选「连同记录一起删」才真删；否则那些行是已经发生过的事实，留下。
            if cascade { store.events.removeAll { $0.goalTitle == goal.title } }
            store.reindex()
            saveLocked()
        }
    }

    func createTask(_ input: TaskCreateInput) async throws -> GoalDetailDTO.Task {
        try await latency()
        let title = input.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            throw BackendError.unsupportedIntent("写下要做什么，才能存进来。")
        }
        return try lock.lmWithLock {
            guard var goal = store.goals[input.goalID] else {
                throw BackendError.serverError(message: "这个目标不在了，可能已被删除")
            }
            if let milestoneID = input.milestoneID,
               !goal.milestones.contains(where: { $0.id == milestoneID }) {
                throw BackendError.serverError(message: "这个阶段已经不在了")
            }
            let task = TaskRecord(id: UUID(),
                                  milestoneID: input.milestoneID,
                                  title: title,
                                  status: .todo,
                                  // 0 = 用户选了「记不清」。协议字段是必填 Int，用 0 表达未填，
                                  // 视图按 0 隐藏时长，不显示「预计 0 分钟」。
                                  estimatedMinutes: max(0, input.estimatedMinutes ?? 0),
                                  startAt: input.startAt,
                                  dueAt: input.dueAt,
                                  completedAt: nil,
                                  timestamps: StatusTimestamps.empty)
            goal.tasks.append(task)
            store.goals[input.goalID] = goal
            store.reindex()
            store.touchActivity(goalID: input.goalID, at: now)
            saveLocked()
            return task.reading(with: now)
        }
    }

    func updateTask(_ taskID: UUID, _ patch: TaskPatchInput) async throws -> GoalDetailDTO.Task {
        try await latency()
        return try lock.lmWithLock {
            guard let ownerID = store.taskOwner[taskID], var goal = store.goals[ownerID],
                  let index = goal.tasks.firstIndex(where: { $0.id == taskID }) else {
                throw BackendError.serverError(message: "这件事找不到了")
            }
            var task = goal.tasks[index]
            if let title = patch.title?.nilIfBlank { task.title = title }
            if let minutes = patch.estimatedMinutes { task.estimatedMinutes = max(0, minutes) }
            if let start = patch.startAt { task.startAt = start }
            if let due = patch.dueAt { task.dueAt = due }
            if let milestoneID = patch.milestoneID {
                guard goal.milestones.contains(where: { $0.id == milestoneID }) else {
                    throw BackendError.serverError(message: "这个阶段已经不在了")
                }
                task.milestoneID = milestoneID
            }
            goal.tasks[index] = task
            store.goals[ownerID] = goal
            saveLocked()
            return task.reading(with: now)
        }
    }

    func deleteTask(_ taskID: UUID) async throws {
        try await latency()
        lock.lmWithLock {
            guard let ownerID = store.taskOwner[taskID], var goal = store.goals[ownerID],
                  let index = goal.tasks.firstIndex(where: { $0.id == taskID }) else { return }
            goal.tasks.remove(at: index)
            store.goals[ownerID] = goal
            store.drafts = store.drafts.filter { $0.value.taskID != taskID }
            store.reindex()
            saveLocked()
        }
    }

    func createMilestone(goalID: UUID, title: String, startDate: Date?, targetDate: Date?) async throws -> GoalDetailDTO.Milestone {
        try await latency()
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            throw BackendError.unsupportedIntent("阶段名不能空着。")
        }
        return try lock.lmWithLock {
            guard var goal = store.goals[goalID] else {
                throw BackendError.serverError(message: "这个目标不在了，可能已被删除")
            }
            // 第一个阶段自动设为 active，其余 pending：没有 active 时详情页没有「当前阶段」口径。
            let becomesActive = !goal.milestones.contains { $0.status == .active }
            let milestone = MilestoneRecord(id: UUID(),
                                            title: name,
                                            status: becomesActive ? .active : .pending,
                                            startDate: startDate,
                                            targetDate: targetDate,
                                            taskTotal: 0,
                                            taskDone: 0)
            goal.milestones.append(milestone)
            store.goals[goalID] = goal
            saveLocked()
            return .init(id: milestone.id, title: milestone.title, status: milestone.status,
                         startDate: milestone.startDate, targetDate: milestone.targetDate,
                         taskTotal: milestone.taskTotal, taskDone: milestone.taskDone)
        }
    }

    func updateMilestone(_ milestoneID: UUID, _ patch: MilestonePatchInput) async throws -> GoalDetailDTO.Milestone {
        try await latency()
        return try lock.lmWithLock {
            guard let owner = store.goals.first(where: { $0.value.milestones.contains { $0.id == milestoneID } }),
                  let index = owner.value.milestones.firstIndex(where: { $0.id == milestoneID }) else {
                throw BackendError.serverError(message: "这个阶段找不到了")
            }
            var goal = owner.value
            var milestone = goal.milestones[index]
            if let title = patch.title?.nilIfBlank { milestone.title = title }
            if let start = patch.startDate { milestone.startDate = start }
            if let target = patch.targetDate { milestone.targetDate = target }
            if let total = patch.taskTotal { milestone.taskTotal = max(0, total) }
            if let done = patch.taskDone { milestone.taskDone = max(0, min(done, milestone.taskTotal)) }
            goal.milestones[index] = milestone
            store.goals[owner.key] = goal
            saveLocked()
            return .init(id: milestone.id, title: milestone.title, status: milestone.status,
                         startDate: milestone.startDate, targetDate: milestone.targetDate,
                         taskTotal: milestone.taskTotal, taskDone: milestone.taskDone)
        }
    }

    func deleteMilestone(_ milestoneID: UUID) async throws {
        try await latency()
        lock.lmWithLock {
            guard let owner = store.goals.first(where: { $0.value.milestones.contains { $0.id == milestoneID } }) else { return }
            var goal = owner.value
            goal.milestones.removeAll { $0.id == milestoneID }
            // 挂在被删阶段下的任务不连带删，只是脱离阶段（对应库里 milestone_id 置空）。
            for index in goal.tasks.indices where goal.tasks[index].milestoneID == milestoneID {
                goal.tasks[index].milestoneID = nil
            }
            store.goals[owner.key] = goal
            saveLocked()
        }
    }

    private static func goalCreatedEvent(goal: GoalRecord, at date: Date, source: LifeEventSource) -> LifeEventDTO {
        LifeEventDTO(eventID: UUID(),
                     eventType: .goalCreated,
                     title: "新建了「\(goal.title)」",
                     occurredAt: date,
                     source: source,
                     status: .confirmed,
                     goalTitle: goal.title,
                     durationMinutes: nil)
    }

    private static func domainColor(for name: String) -> StatusColor {
        switch name.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "健康身体", "运动", "身体": return .sage
        case "学习成长", "学习": return .slateblue
        case "精神生活", "兴趣": return .mauve
        case "工作事业", "事业": return .amber
        case "关系情感", "家人", "朋友": return .amberQuiet
        default: return .neutral
        }
    }

    // MARK: - 小工具

    private func latency() async throws {
        try? await Task.sleep(nanoseconds: 180_000_000)
        if Task.isCancelled { throw BackendError.network(underlying: "cancelled") }
    }

    /// 顺延建议值：从「现在」往后推，保证永远落在未来（UI 直接预填改期面板）。
    private func suggestedDueAt(for task: TaskRecord) -> Date {
        max(now, task.dueAt ?? now).addingTimeInterval(3 * 3600)
    }

    private static func explain(_ error: StatusTransitionError) -> String {
        switch error {
        case .illegalGoalTransition(let from, let to):
            return "目标不能从\(from.displayLabel)改成\(to.displayLabel)"
        case .illegalTaskTransition(let from, let to):
            return "这件事不能从\(from.displayLabel)变成\(to.displayLabel)"
        case .overdueIsNotWritable:
            return "逾期不是写入值，只能改期"
        case .mixedStatusDomain:
            return "目标和任务用的不是同一套状态"
        case .requiresUserAction(let edge):
            return "这一步需要你亲自确认（\(edge)）"
        case .timestampMismatch(let detail):
            return "状态与时间对不上：\(detail)"
        }
    }

    private static func eventType(for status: GoalStatus) -> LifeEventType {
        switch status {
        case .active: return .goalResumed
        case .abandoned: return .motivationChange
        case .completed: return .statusChange
        default: return .statusChange
        }
    }

    private static func eventTitle(for status: GoalStatus, goal: String) -> String {
        switch status {
        case .planning: return "开始规划「\(goal)」"
        case .active: return "重新开始了「\(goal)」"
        case .paused: return "暂停了「\(goal)」"
        case .needsRecovery: return "「\(goal)」缺少最近的记录"
        case .completed: return "完成了「\(goal)」"
        case .abandoned: return "放弃了「\(goal)」"
        }
    }
}

