import SwiftUI
import LifeMateKit

/// 目标详情页，对应原型 02 节 B1–B12 与浮层 C1–C9。
///
/// 三条硬约束（红线）在 `GoalDetailViewModel` 与本文件落实：
/// · 状态只读服务端：目标渲染 `goal.display_status`（6 态，永不逾期），
///   任务渲染 `task.display_status`（`overdue` 由服务端算）。视图不比较时间戳、
///   不调 `DisplayStatusRule`，页面里也不会出现「逾期」二字的状态标签。
/// · 按钮只由接口渲染：任务级取 `task.allowed_actions`；目标级接口未下发
///   allowed_actions，故取 `GoalTransitions.matrix` 这份与服务端同源的矩阵。
/// · 写库路径：状态按钮走 `transitionGoal` / `transitionTask`，表单的字段与
///   增删走 CRUD 接口，只有 AI 提出的改动才走「草案 → 确认 → `commitDraft`」。
struct GoalDetailView: View {
    let goalID: UUID
    private let injectedBackend: LifeMateBackend?
    private let onBack: (() -> Void)?
    private let onChat: ((UUID) -> Void)?

    @State private var model: GoalDetailViewModel?
    /// 「聊聊」类入口一律走 `AppModel.openChat` 切 tab，本页不自己 push。
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    init(goalID: UUID,
         backend: LifeMateBackend? = nil,
         onBack: (() -> Void)? = nil,
         onChat: ((UUID) -> Void)? = nil) {
        self.goalID = goalID
        self.injectedBackend = backend
        self.onBack = onBack
        self.onChat = onChat
    }

    var body: some View {
        ZStack {
            LM.Color.bg.ignoresSafeArea()
            // 加载中：VM 还没建好，先给骨架（页面态矩阵第一态）。
            if let model { content(model: model) } else { loadingBody }
        }
        .task {
            if model == nil {
                model = GoalDetailViewModel(goalID: goalID, backend: injectedBackend ?? app.backend)
            }
            await model?.load()
        }
        .onChange(of: model?.wantsDismiss ?? false) { _, shouldClose in
            // 删掉目标后这一页已经没有对象了，直接退回去，不停在报错页。
            guard shouldClose else { return }
            if let onBack { onBack() } else { dismiss() }
        }
    }

    /// 「和 AI 聊聊」：优先用注入的回调（预览/嵌入用），否则切 tab。
    private func chat() {
        if let onChat { onChat(goalID) } else { app.openChat(focusGoalID: goalID) }
    }

    private func back() {
        if let onBack { onBack() } else { dismiss() }
    }

    @ViewBuilder
    private func content(model: GoalDetailViewModel) -> some View {
        @Bindable var model = model
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                topBar(model: model)
                switch model.phase {
                case .loading: loadingBody
                case .failed(let text, let retryable): failedBody(model: model, text: text, retryable: retryable)
                case .ready: readyBody(model: model)
                }
            }
            .padding(.horizontal, LM.Metric.pad)
            .padding(.bottom, 28)
        }
        .sheet(item: $model.sheet) { sheet in
            GoalSheets(model: model, sheet: sheet)
        }
        .confirmationDialog(confirmTitle(model: model),
                            isPresented: Binding(get: { model.confirm != nil },
                                                 set: { if !$0 { model.cancelConfirm() } }),
                            titleVisibility: .visible) {
            confirmButtons(model: model)
        } message: {
            Text(confirmMessage(model: model))
        }
        .overlay(alignment: .top) {
            if let branch = model.resumeBranch { GoalResumeBranchSheet(branch: branch, model: model) }
        }
        .overlay(alignment: .bottom) {
            if let notice = model.notice { GoalToast(notice: notice) { model.notice = nil } }
        }
    }

    // MARK: - 顶栏

    private func topBar(model: GoalDetailViewModel) -> some View {
        HStack(spacing: 10) {
            Button(action: back) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(LM.Color.ink2)
            }
            .accessibilityLabel("返回")
            VStack(alignment: .leading, spacing: 3) {
                Text(model.goal?.title ?? "目标")
                    .font(LM.Font.navTitle)
                    .foregroundStyle(LM.Color.ink)
                    .lineLimit(1)
                Text(model.goal?.domain.name ?? "")
                    .font(LM.Font.tag)
                    .foregroundStyle(LM.Color.ink3)
            }
            Spacer()
            if model.detail != nil {
                Button {
                    model.openGoalMore()          // C5 GoalMoreSheet
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(LM.Color.ink2)
                        .frame(width: 30, height: 30)
                        .background(LM.Color.card, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(LM.Color.line, lineWidth: 1))
                }
                .accessibilityLabel("更多操作")
            }
        }
        .padding(.top, 6)
    }

    // MARK: - 页面态：加载中 / 失败重试（原型页面状态矩阵要求每一态都有分支）

    private var loadingBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            HomeSkeleton(width: 160, height: 20)
            HomeSkeleton(width: 240, height: 12)
            ForEach(0..<3, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 9) {
                    HomeSkeleton(width: 72, height: 16)
                    HomeSkeleton(width: 220, height: 12)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(LM.Metric.pad)
                .background(LM.Color.card,
                            in: RoundedRectangle(cornerRadius: LM.Metric.cardRadius, style: .continuous))
            }
        }
    }

    private func failedBody(model: GoalDetailViewModel, text: String, retryable: Bool) -> some View {
        LMCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("这一页暂时没打开").font(LM.Font.cardTitle).foregroundStyle(LM.Color.ink)
                Text(text).font(LM.Font.meta).foregroundStyle(LM.Color.ink2)
                if retryable {
                    LMButton(title: "重试", style: .secondary) {
                        Task { await model.load() }
                    }
                    .frame(maxWidth: 120, alignment: .leading)
                }
            }
        }
    }

    // MARK: - 就绪内容（按页面状态矩阵排布）

    private func readyBody(model: GoalDetailViewModel) -> some View {
        let layout = GoalLayout.sections(for: model.status ?? .active, expanded: model.showsMoreInfo)
        return VStack(alignment: .leading, spacing: 14) {
            ForEach(layout) { part in
                sectionView(part, model: model)
            }
            GoalDockBar(model: model, onChat: chat)   // 底部 DockBar（每态一行）
        }
    }

    /// 一个区块一次装配，位置由 `GoalLayout` 决定，视图内不再判状态。
    @ViewBuilder
    private func sectionView(_ part: GoalSection, model: GoalDetailViewModel) -> some View {
        switch part {
        case .header:     GoalHeaderCard(model: model)
        case .motivation: GoalMotivationCard(model: model)
        case .facts:      GoalFactsCard(model: model)           // B3
        case .milestones: GoalMilestonesCard(model: model)      // B4
        case .tasks:      GoalTasksCard(model: model, onChat: chat)          // B5
        case .nextStep:   GoalNextStepCard(model: model, onChat: chat)       // B8 / B10
        case .interruption: GoalInterruptionCard(model: model)  // B9
        case .activity:   GoalActivityCard(model: model)        // B6
        case .insights:   GoalInsightsCard(model: model)        // B7
        case .summary:    GoalSummaryCard(model: model)         // completed 成果汇总
        case .abandonReason: GoalAbandonCard(model: model)      // B11
        case .pastWork:   GoalPastWorkCard(model: model)        // B12
        case .pausedNote: GoalPausedNoteCard()                  // paused 的温和承接
        case .moreInfo:   GoalMoreInfoCard(model: model)        // needs_recovery 折叠区
        case .dock:       EmptyView()
        }
    }

    // MARK: - 居中确认层文案（C2 / C5 / C9）

    private func confirmMessage(model: GoalDetailViewModel) -> String {
        switch model.confirm {
        case .recovery:
            return "新任务按下面的最小行动创建，原计划保留。之前的记录一条都不删。"
        case .abandonTask:
            return "历史记录保留，随时可以重新开启。这条不会从成长页消失。"
        case .reschedule:
            return "顺延值由服务端给出；想改成别的日期，到对话里说一句就行。"
        case .goalAction:
            return GoalStatusCopy.confirmText(model.pendingGoalStatus ?? model.status ?? .active)
        case .deleteGoal:
            return model.deleteGoalCopy
        case nil:
            return ""
        }
    }

    @ViewBuilder
    private func confirmButtons(model: GoalDetailViewModel) -> some View {
        // 放弃 / 暂停 / 完成 / 重新开始都要二次确认（C2、C5、C9），
        // 标题由 confirmTitle 给出，这里只出动作。
        switch model.confirm {
        case .recovery:
            Button("重新开始") { model.confirmRecovery() }
            Button("再想想", role: .cancel) { model.cancelConfirm() }
        case .abandonTask:
            Button("放弃") { model.confirmAbandonTask() }
            Button("再想想", role: .cancel) { model.cancelConfirm() }
        case .reschedule:
            Button("顺延到新日期") { model.confirmReschedule() }
            Button("先不改", role: .cancel) { model.cancelConfirm() }
        case .goalAction:
            Button("确认") { model.confirmGoalAction() }
            Button("取消", role: .cancel) { model.cancelConfirm() }
        case .deleteGoal:
            Button("删除目标") { model.deleteGoal(cascadeEvents: false) }
            // 一条记录都没有时，「一起删」是无意义的选项，不显示。
            if model.recordCount > 0 {
                Button(model.deleteGoalCascadeTitle, role: .destructive) {
                    model.deleteGoal(cascadeEvents: true)
                }
            }
            Button("取消", role: .cancel) { model.cancelConfirm() }
        case nil:
            EmptyView()
        }
    }

    private func confirmTitle(model: GoalDetailViewModel) -> String {
        switch model.confirm {
        case .recovery:    return "重新开始「\(model.goal?.title ?? "")」？"
        case .abandonTask: return "放弃这个任务？"
        case .reschedule:  return "改期"
        case .goalAction:  return GoalStatusCopy.actionTitle(to: model.pendingGoalStatus ?? .active,
                                                             from: model.status ?? .active)
        case .deleteGoal:  return "删除「\(model.goal?.title ?? "")」？"
        case nil:          return ""
        }
    }
}

// MARK: - 区块顺序（原型「页面状态矩阵」）

/// 每一态显示哪些区块，集中在这里，视图里不散落状态判断。
enum GoalSection: String, CaseIterable, Identifiable {
    case header, motivation, facts, milestones, tasks, nextStep, interruption
    case activity, insights, summary, abandonReason, pastWork, pausedNote, moreInfo, dock

    var id: String { rawValue }
}

enum GoalLayout {
    /// 区块顺序严格照原型页面状态矩阵。
    /// paused 不含 `.interruption`（用户主动暂停，永不催）。
    /// needs_recovery 把 B3 / B7 折叠进「更多信息」，展开时才补回原位。
    static func sections(for status: GoalStatus, expanded: Bool = false) -> [GoalSection] {
        let base: [GoalSection]
        switch status {
        case .planning:
            base = [.header, .motivation, .facts, .milestones, .tasks, .nextStep, .activity, .dock]
        case .active:
            base = [.header, .motivation, .facts, .milestones, .tasks, .nextStep,
                    .activity, .insights, .dock]
        case .paused:
            base = [.header, .motivation, .facts, .milestones, .tasks, .pausedNote,
                    .activity, .insights, .dock]
        case .needsRecovery:
            base = [.header, .interruption, .nextStep, .milestones, .tasks,
                    .activity, .moreInfo, .dock]
        case .completed:
            base = [.header, .motivation, .summary, .milestones, .tasks, .activity, .dock]
        case .abandoned:
            base = [.header, .abandonReason, .milestones, .tasks, .activity, .pastWork, .dock]
        }
        guard status == .needsRecovery, expanded,
              let at = base.firstIndex(of: .moreInfo) else { return base }
        var out = base
        out.insert(contentsOf: [.facts, .insights], at: at)
        return out
    }
}

// MARK: - B1 头部

/// B1 状态标签只渲染服务端 `display_status`，只可能是目标 6 态；
/// 超过 target_date 仍是「进行中」，日期行尾追加中性琥珀小字。
private struct GoalHeaderCard: View {
    let model: GoalDetailViewModel

    var body: some View {
        guard let goal = model.goal else { return AnyView(EmptyView()) }
        return AnyView(
            LMCard {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        goal.displayStatus.chip
                        Text(goal.displayStatus == .abandoned ? "历史保留" : "可随时记录")
                            .font(LM.Font.tag)
                            .foregroundStyle(LM.Color.ink3)
                        Spacer()
                    }
                    Text(goal.title).font(LM.Font.quote).foregroundStyle(LM.Color.ink)

                    // 日期行 + 超出原计划的天数（N 来自服务端 overdue_days）
                    HStack(spacing: 8) {
                        if let started = goal.startDate {
                            Text("开始于 \(GoalDateText.monthDay(started))")
                            Text("·").foregroundStyle(LM.Color.line)
                        }
                        if let target = goal.targetDate {
                            Text(GoalDateText.expected(target))
                        } else {
                            Text("没设截止时间")
                        }
                        if goal.displayStatus == .needsRecovery, let idle = goal.idleDays {
                            // 待恢复态改写为「已 N 天没有记录」，不写「已中断」。
                            Text("· 已 \(idle) 天没有记录").foregroundStyle(LM.Color.amber)
                        } else if let days = goal.overdueDays, days > 0 {
                            Text("· 已超出原计划 \(days) 天").foregroundStyle(LM.Color.amber)
                        }
                    }
                    .font(LM.Font.tag)
                    .foregroundStyle(LM.Color.ink3)

                    // 进度条只在服务端给了进度时出现（progress = 0 表示无数据）。
                    if goal.progress > 0 {
                        HStack(spacing: 10) {
                            Text("进度").font(LM.Font.tag).foregroundStyle(LM.Color.ink3)
                            HomeProgressTrack(value: goal.progress,
                                              fill: LM.Color.resolve(goal.domain.color))
                            Text("\(Int((goal.progress * 100).rounded()))%")
                                .font(LM.Font.meta)
                                .foregroundStyle(LM.Color.ink2)
                                .frame(minWidth: 34, alignment: .trailing)
                        }
                    }


                    HStack(spacing: 8) {
                        ForEach(model.goalActions) { action in
                            GoalActionButton(action: action) { model.requestGoalAction(action) }
                        }
                    }
                    .padding(.top, 2)
                }
            }
        )
    }
}

/// 目标动作按钮：主/次样式取自动作本身，不掺杂状态判断。
private struct GoalActionButton: View {
    let action: GoalDetailViewModel.GoalActionItem
    let onTap: () -> Void

    var body: some View {
        LMButton(title: action.title, style: style) { onTap() }
    }

    private var style: LMButtonStyle {
        switch action.to {
        case .active: return .primary
        case .completed: return .secondary
        default: return .ghost
        }
    }
}

// MARK: - B2 动机原文

/// B2 渲染 `goals.motivation` 原文，禁 AI 改写；为空整卡不渲染。
private struct GoalMotivationCard: View {
    let model: GoalDetailViewModel

    var body: some View {
        guard let text = model.goal?.motivation, !text.isEmpty else { return AnyView(EmptyView()) }
        let day = model.goal?.timestamps.abandonedAt ?? model.goal?.startDate
        return AnyView(
            LMCard {
                VStack(alignment: .leading, spacing: 8) {
                    Text("为什么想做这件事").font(LM.Font.cardTitle).foregroundStyle(LM.Color.ink)
                    GoalSerifQuote(text: text)
                    HStack(spacing: 5) {
                        Image(systemName: "link").font(.system(size: 10)).foregroundStyle(LM.Color.ink3)
                        Text("\(day.map { "\(GoalDateText.monthDay($0)) " } ?? "")你创建目标时的原话 · memory:goal_context")
                            .font(LM.Font.tag)
                            .foregroundStyle(LM.Color.ink3)
                    }
                }
            }
        )
    }
}

// MARK: - B3 目标描述 / 预期结果

/// 空字段那一行不渲染；「编辑 ›」进 C6。
private struct GoalFactsCard: View {
    let model: GoalDetailViewModel

    var body: some View {
        let rows = [("目标描述", model.goal?.description),
                    ("预期结果", model.goal?.expectedOutcome)].filter { !($0.1?.isEmpty ?? true) }
        return AnyView(
            Group {
                if !rows.isEmpty {
                    LMCard {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text("目标与预期结果").font(LM.Font.cardTitle).foregroundStyle(LM.Color.ink)
                                Spacer()
                                Button("编辑 ›") { model.openGoalForm() }
                                    .font(LM.Font.meta)
                                    .foregroundStyle(LM.Color.ink3)
                            }
                            ForEach(rows, id: \.0) { row in
                                HStack(alignment: .top, spacing: 10) {
                                    Text(row.0).font(LM.Font.meta).foregroundStyle(LM.Color.ink3)
                                        .frame(width: 56, alignment: .leading)
                                    Text(row.1 ?? "").font(LM.Font.sub).foregroundStyle(LM.Color.ink2)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                }
            }
        )
    }
}

// MARK: - B4 阶段计划

/// 阶段用第四套枚举（pending/active/completed/skipped），与目标态、任务态互不共用。
/// 进度条只在阶段内任务数 ≥2 时出现；skipped 灰化保留。
private struct GoalMilestonesCard: View {
    let model: GoalDetailViewModel

    var body: some View {
        LMCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("阶段计划").font(LM.Font.cardTitle).foregroundStyle(LM.Color.ink)
                    Spacer()
                    if !model.isReadOnly {
                        Button(model.milestones.isEmpty ? "＋ 新建阶段 ›" : "调整 ›") {
                            let current = model.milestones.first(where: { $0.status == .active })
                                ?? model.milestones.first
                            model.openMilestoneForm(current)   // C7：没有阶段时 current 为 nil，即新建
                        }
                        .font(LM.Font.meta)
                        .foregroundStyle(LM.Color.ink3)
                        Spacer().frame(width: 2)
                        Button("＋ 新建任务") { model.openTaskForm(nil) }   // C3
                            .font(LM.Font.meta)
                            .foregroundStyle(LM.Color.ink2)
                    }
                }

                // 阶段时间线：一条竖线 + 每段一个点（原型用 Canvas，这里用 Path 等价实现）。
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(model.milestones) { milestone in
                        GoalMilestoneRow(milestone: milestone,
                                         interrupted: model.status == .needsRecovery
                                             && milestone.status == .active)
                    }
                }
            }
        }
    }
}

private struct GoalMilestoneRow: View {
    let milestone: GoalDetailDTO.Milestone
    let interrupted: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Circle()
                .fill(dotColor)
                .frame(width: 8, height: 8)
                .padding(.top, 4)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(milestone.title)
                        .font(LM.Font.sub)
                        .foregroundStyle(dimmed ? LM.Color.ink3 : LM.Color.ink)
                    StatusChip(label, token)
                }
                Text(GoalDateText.range(from: milestone.startDate, to: milestone.targetDate)
                     + (milestone.taskTotal > 0
                        ? " · \(milestone.taskTotal) 个任务，完成 \(milestone.taskDone) 个"
                        : ""))
                    .font(LM.Font.tag)
                    .foregroundStyle(LM.Color.ink3)
                // 阶段内任务数 ≥ 2 才画进度条；单任务阶段看完成与否就够。
                if milestone.taskTotal >= 2 {
                    HomeProgressTrack(value: Double(milestone.taskDone) / Double(milestone.taskTotal),
                                      fill: LM.Color.sage)
                        .frame(maxWidth: 180, alignment: .leading)
                }
            }
            Spacer(minLength: 0)
        }
    }

    /// UI 文案与阶段枚举一一对应，不复用目标 / 任务的标签。
    private var label: String {
        switch milestone.status {
        case .pending: return "未开始"
        case .active: return interrupted ? "中断中" : "当前阶段"
        case .completed: return "已完成"
        case .skipped: return "已跳过"
        }
    }

    private var token: StatusColor {
        switch milestone.status {
        case .pending, .skipped: return .neutral
        case .active: return .sage
        case .completed: return .sage
        }
    }

    private var dimmed: Bool { milestone.status == .skipped }

    private var dotColor: Color {
        switch milestone.status {
        case .pending: return LM.Color.line
        case .active: return LM.Color.sage
        case .completed: return LM.Color.sage
        case .skipped: return LM.Color.neutralSoft
        }
    }
}

// MARK: - B5 任务列表

/// 一屏覆盖 6 个展示态。排序、状态、caption 全取服务端；
/// 逾期行只用中性琥珀左条 + 中性文字，禁红色、删除线、感叹号。
private struct GoalTasksCard: View {
    let model: GoalDetailViewModel
    let onChat: () -> Void

    var body: some View {
        LMCard {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text("当前阶段的任务").font(LM.Font.cardTitle).foregroundStyle(LM.Color.ink)
                    Spacer()
                    Text("顺序由服务端排").font(LM.Font.tag).foregroundStyle(LM.Color.ink3)
                }
                .padding(.bottom, 6)

                ForEach(model.tasks) { task in
                    GoalTaskRow(task: task, model: model)
                    if task.id != model.tasks.last?.id { HomeRule() }
                }
            }
        }
    }
}

private struct GoalTaskRow: View {
    let task: GoalDetailDTO.Task
    let model: GoalDetailViewModel

    var body: some View {
        HStack(spacing: 10) {
            // 勾选框四态：off / on / prog / pause。可点与否不看本地状态，
            // 只看接口下发的 `allowed_actions`（红线①）。
            Button {
                model.tapCheck(task)
            } label: {
                GoalTaskMark(status: task.displayStatus)
                    .frame(width: 21, height: 21)
            }
            .buttonStyle(.plain)
            .disabled(!model.isCheckTappable(task))
            .accessibilityLabel(accessibilityLabel)

            // 点行 = 打开 C1 任务操作菜单。
            Button {
                model.openTaskMenu(task)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(task.title)
                            .font(LM.Font.sub)
                            .foregroundStyle(strikethrough ? LM.Color.ink3 : LM.Color.ink)
                            .strikethrough(strikethrough, color: LM.Color.ink3)
                            .lineLimit(2)
                        Spacer(minLength: 4)
                        task.displayStatus.chip
                    }
                    // 状态标签下方必须有 caption。
                    Text(model.caption(for: task))
                        .font(LM.Font.tag)
                        .foregroundStyle(LM.Color.ink3)
                }
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 9)
        .padding(.leading, task.displayStatus == .overdue ? 9 : 0)
        .overlay(alignment: .leading) {
            if task.displayStatus == .overdue {
                // 逾期条用 --amber-bar，中性，不是红色。
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(LM.Color.amberBar)
                    .frame(width: 3)
            }
        }
        // 长按兜底入口（行不在 List 里，swipeActions 不生效）：
        // 仍只列服务端下发的 allowed_actions。
        .contextMenu {
            // 长按入口给的就是 allowed_actions 全集，不另外挑动作。
            ForEach(model.actions(for: task), id: \.self) { action in
                Button(action.label) { model.perform(task: task, action: action) }
            }
        }
    }

    private var strikethrough: Bool { task.displayStatus == .abandoned }

    private var accessibilityLabel: String {
        switch task.displayStatus {
        case .completed: return "已完成"
        case .abandoned: return "已放弃"
        case .inProgress: return "进行中"
        case .overdue: return "已过截止时间"
        case .paused: return "已暂停"
        case .todo: return "未开始"
        }
    }
}

/// 勾选框四态。
private struct GoalTaskMark: View {
    let status: TaskDisplayStatus

    var body: some View {
        switch status {
        case .completed:
            ZStack {
                Circle().fill(LM.Color.sage)
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(LM.Color.card)
            }
        case .inProgress:
            // 环形进度由服务端 progress 决定，这里只画服务端给的当前态标记。
            ZStack {
                Circle().stroke(LM.Color.line, lineWidth: 1.6)
                Circle().trim(from: 0, to: 0.62)
                    .stroke(LM.Color.sage, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .padding(1)
        case .paused:
            Circle().stroke(LM.Color.ink3, style: StrokeStyle(lineWidth: 1.4, dash: [2, 2])).padding(1)
        case .overdue, .todo:
            Circle().stroke(LM.Color.line, lineWidth: 1.6)
        case .abandoned:
            ZStack {
                Circle().stroke(LM.Color.neutralSoft, lineWidth: 1.6)
                Text("×").font(.system(size: 11)).foregroundStyle(LM.Color.ink3)
            }
        }
    }
}

// MARK: - B6 最近行动

/// 读 `life_events`（status = confirmed），任务放弃后记录仍在；
/// 汇总句用服务端 `activity_summary.caption`，不自己算完成率。
private struct GoalActivityCard: View {
    let model: GoalDetailViewModel

    var body: some View {
        guard !model.events.isEmpty else { return AnyView(EmptyView()) }
        return AnyView(
            LMCard {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("最近行动").font(LM.Font.cardTitle).foregroundStyle(LM.Color.ink)
                        Spacer()
                        // B6「全部 ›」= 跳成长页时间轴并按 goal_id 过滤。
                        NavigationLink(value: Route.growth) {
                            Text("全部记录 ›").font(LM.Font.meta).foregroundStyle(LM.Color.ink3)
                        }
                    }
                    ForEach(model.events.prefix(4)) { event in
                        HStack(alignment: .top, spacing: 8) {
                            GoalSourceBar(source: event.source)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(event.title).font(LM.Font.sub).foregroundStyle(LM.Color.ink2)
                                Text("\(GoalDateText.monthDay(event.occurredAt)) · \(GoalEventSourceText.label(event.source))")
                                    .font(LM.Font.tag)
                                    .foregroundStyle(LM.Color.ink3)
                            }
                            Spacer(minLength: 0)
                        }
                    }
                    if let caption = model.activitySummary?.caption, !caption.isEmpty {
                        HomeRule()
                        Text(caption).font(LM.Font.meta).foregroundStyle(LM.Color.ink2)
                    }
                }
            }
        )
    }
}

// MARK: - B7 AI 推断

/// 来自 `memories`，带 memory_type 与 confidence 原始值；
/// confidence < 0.6 不展示、上限 3 条，固定一句免责。
private struct GoalInsightsCard: View {
    let model: GoalDetailViewModel

    var body: some View {
        guard !model.visibleMemories.isEmpty else { return AnyView(EmptyView()) }
        return AnyView(
            LMCard {
                VStack(alignment: .leading, spacing: 10) {
                    Text("LifeMate 对这个目标的理解").font(LM.Font.cardTitle).foregroundStyle(LM.Color.ink)
                    ForEach(model.visibleMemories) { memory in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(memory.content)
                                .font(LM.Font.sub)
                                .foregroundStyle(LM.Color.ink2)
                                .fixedSize(horizontal: false, vertical: true)
                            HStack(spacing: 6) {
                                HomePlainTag(text: "\(memory.memoryType.wireValue) · conf \(String(format: "%.2f", memory.confidence))")
                                Spacer()
                                Button("查看依据 ›") { model.openMemoryBasis(memory) }   // C4
                                    .font(LM.Font.meta)
                                    .foregroundStyle(LM.Color.ink3)
                            }
                        }
                        if memory.id != model.visibleMemories.last?.id { HomeRule() }
                    }
                    Text("这些是 AI 的推断，不是你说过的话。")
                        .font(LM.Font.tag)
                        .foregroundStyle(LM.Color.ink3)
                }
            }
        )
    }
}

// MARK: - B8 下一步 / B10 最小行动

/// active 用 B8 三按钮；needs_recovery 用 B10（原计划→建议计划并排 + 重新开始）。
/// 「先不处理」只关闭本次，不写任何状态。
private struct GoalNextStepCard: View {
    let model: GoalDetailViewModel
    let onChat: () -> Void

    var body: some View {
        guard let step = model.nextStep else { return AnyView(EmptyView()) }
        let isRecovery = step.kind == .resumePlan
        return AnyView(
            LMCard {
                VStack(alignment: .leading, spacing: 10) {
                    Text(isRecovery ? "最小行动 · 今天" : "下一步")
                        .font(LM.Font.cardTitle)
                        .foregroundStyle(LM.Color.ink)
                    if let change = step.planChange {
                        // 原计划 → 建议计划并排（next_step.plan_change）
                        HStack(alignment: .top, spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("原计划").font(LM.Font.tag).foregroundStyle(LM.Color.ink3)
                                Text(change.from).font(LM.Font.sub).foregroundStyle(LM.Color.ink3)
                                    .strikethrough(change.to != change.from, color: LM.Color.ink3)
                            }
                            Image(systemName: "arrow.right").font(.system(size: 11)).foregroundStyle(LM.Color.amber)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("建议改为").font(LM.Font.tag).foregroundStyle(LM.Color.amber)
                                Text(change.to).font(LM.Font.sub).foregroundStyle(LM.Color.ink)
                            }
                            Spacer(minLength: 0)
                        }
                    } else {
                        Text(step.text).font(LM.Font.sub).foregroundStyle(LM.Color.ink2)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if isRecovery {
                        HStack(spacing: 8) {
                            LMButton(title: "就按这个重新开始", style: .primary) { model.requestRecovery() }  // C2
                            LMButton(title: "先做，之后再说", style: .secondary) { model.actFirstAndAskLater() }
                            LMButton(title: "这周先不", style: .ghost) { model.skipThisWeek() }
                        }
                    } else {
                        HStack(spacing: 8) {
                            LMButton(title: "开始这 10 分钟", style: .primary) { model.startNextStep() }
                            LMButton(title: "改小到 5 分钟", style: .secondary) { model.shrinkNextStep() }
                            LMButton(title: "先不处理", style: .ghost) { model.dismissNextStep() }
                        }
                    }
                }
            }
            .background(LM.Color.amberSoft.opacity(isRecovery ? 1 : 0),
                        in: RoundedRectangle(cornerRadius: LM.Metric.cardRadius, style: .continuous))
        )
    }
}

// MARK: - B9 中断原因

/// 标题先区分「缺少记录」≠「放弃」；5 个 chip 单选；
/// 选择结果写 life_events(life_change, source=user, status=confirmed)；
/// 「暂时跳过」什么都不写；不提供自由填写入口。
private struct GoalInterruptionCard: View {
    @Bindable var model: GoalDetailViewModel

    var body: some View {
        LMCard {
            VStack(alignment: .leading, spacing: 12) {
                Text("缺少记录，不代表放弃")
                    .font(LM.Font.cardTitle)
                    .foregroundStyle(LM.Color.ink)
                Text("这段时间发生了什么？").font(LM.Font.meta).foregroundStyle(LM.Color.ink2)
                VStack(spacing: 8) {
                    ForEach(GoalInterruptReason.allCases) { reason in
                        GoalReasonRow(reason: reason, isOn: model.interruptReason == reason) {
                            model.interruptReason = reason
                        }
                    }
                }
                HStack(spacing: 8) {
                    LMButton(title: "记下来", style: .secondary) { model.submitInterruptReason() }
                        .disabled(model.interruptReason == nil)
                    LMButton(title: "暂时跳过", style: .ghost) { model.skipInterrupt() }
                }
            }
        }
    }
}

private struct GoalReasonRow: View {
    let reason: GoalInterruptReason
    let isOn: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 8) {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 14))
                    .foregroundStyle(isOn ? LM.Color.sage : LM.Color.ink3)
                Text(reason.label).font(LM.Font.sub).foregroundStyle(LM.Color.ink)
                Spacer()
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 10)
            .background(isOn ? LM.Color.sageSoft : LM.Color.bg,
                        in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(isOn ? LM.Color.sage.opacity(0.5) : LM.Color.line, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("中断原因 \(reason.label)")
    }
}

// MARK: - completed 成果汇总（只读）

private struct GoalSummaryCard: View {
    let model: GoalDetailViewModel

    var body: some View {
        LMCard {
            VStack(alignment: .leading, spacing: 8) {
                Text("这段路做完了").font(LM.Font.cardTitle).foregroundStyle(LM.Color.ink)
                if let caption = model.activitySummary?.caption, !caption.isEmpty {
                    Text(caption).font(LM.Font.sub).foregroundStyle(LM.Color.ink2)
                }
                Text("阶段与任务保持只读，随时能回来看。")
                    .font(LM.Font.tag)
                    .foregroundStyle(LM.Color.ink3)
            }
        }
    }
}

// MARK: - B11 放弃时的原因

/// 原因取 `life_events(motivation_change)` 的用户原话，标题写「放弃时的原因」；
/// 固定一句中性解读，不做评判。
private struct GoalAbandonCard: View {
    let model: GoalDetailViewModel

    var body: some View {
        LMCard {
            VStack(alignment: .leading, spacing: 8) {
                Text("放弃时的原因").font(LM.Font.cardTitle).foregroundStyle(LM.Color.ink)
                if let event = model.abandonReasonEvent {
                    GoalSerifQuote(text: event.title)
                    Text("\(GoalDateText.monthDay(event.occurredAt)) 你在对话中的表述 · life_events:motivation_change")
                        .font(LM.Font.tag)
                        .foregroundStyle(LM.Color.ink3)
                } else {
                    Text("没有留下当时的原因。")
                        .font(LM.Font.meta)
                        .foregroundStyle(LM.Color.ink3)
                }
                Text("这是合理止损，不是失败。历史数据完整保留。")
                    .font(LM.Font.meta)
                    .foregroundStyle(LM.Color.ink2)
            }
        }
    }
}

// MARK: - B12 曾经做过的

/// 放弃态也要展示「曾经做过的」：历史不删、不折叠、不放负向指标。
private struct GoalPastWorkCard: View {
    let model: GoalDetailViewModel

    var body: some View {
        let done = model.tasks.filter { $0.displayStatus == .completed }
        return AnyView(
            Group {
                if !done.isEmpty {
                    LMCard {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("曾经做过的").font(LM.Font.cardTitle).foregroundStyle(LM.Color.ink)
                            ForEach(done) { task in
                                HStack(spacing: 8) {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(LM.Color.sage)
                                    Text(task.title).font(LM.Font.sub).foregroundStyle(LM.Color.ink2)
                                    Spacer(minLength: 0)
                                }
                            }
                            Text("事实层不因目标放弃而消失")
                                .font(LM.Font.tag)
                                .foregroundStyle(LM.Color.ink3)
                        }
                    }
                }
            }
        )
    }
}

// MARK: - paused 承接

/// 暂停态不出现任何中断提示，只留一句温和承接。
private struct GoalPausedNoteCard: View {
    var body: some View {
        LMCard {
            VStack(alignment: .leading, spacing: 6) {
                Text("什么时候想继续都可以").font(LM.Font.cardTitle).foregroundStyle(LM.Color.ink)
                Text("是你主动按下的暂停。要继续时点「重新开始」，或者先聊聊。")
                    .font(LM.Font.meta)
                    .foregroundStyle(LM.Color.ink2)
            }
        }
    }
}

/// needs_recovery 把 B3 / B7 折叠到这里，避免一屏堆压力。
private struct GoalMoreInfoCard: View {
    let model: GoalDetailViewModel

    var body: some View {
        Button {
            model.showsMoreInfo.toggle()
        } label: {
            HStack(spacing: 6) {
                Text(model.showsMoreInfo ? "收起更多信息" : "展开更多信息")
                Image(systemName: model.showsMoreInfo ? "chevron.up" : "chevron.down")
                    .font(.system(size: 10))
            }
            .font(LM.Font.meta)
            .foregroundStyle(LM.Color.ink3)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 10)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 底部操作栏

/// 每态一行：planning「聊聊怎么开始」/ active「记录进展 / 和 AI 聊聊」/
/// paused、abandoned「重新开始 / 和 AI 聊聊」/ completed「回顾这段过程」。
private struct GoalDockBar: View {
    let model: GoalDetailViewModel
    let onChat: () -> Void

    var body: some View {
        let spec = GoalDockSpec(for: model)
        HStack(spacing: 8) {
            if let record = spec.recordTitle {
                LMButton(title: record, style: .primary) { model.openRecord() }   // C8
                    .frame(maxWidth: .infinity)
            }
            if let restart = spec.restart {
                LMButton(title: restart.title, style: .primary) { model.requestGoalAction(restart) }
                    .frame(maxWidth: .infinity)
            }
            if spec.completed {
                // 成果汇总只读，唯一出口是回看这段过程（成长页）。
                NavigationLink(value: Route.growth) {
                    Text("回顾这段过程")
                        .font(LM.Font.sub)
                        .foregroundStyle(LM.Color.ink)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(LM.Color.card, in: RoundedRectangle(cornerRadius: LM.Metric.buttonRadius,
                                                                        style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: LM.Metric.buttonRadius, style: .continuous)
                            .strokeBorder(LM.Color.line, lineWidth: 1))
                }
            }
            LMButton(title: spec.chatTitle, style: spec.recordTitle == nil && spec.restart == nil ? .primary : .secondary) {
                onChat()
            }
            .frame(maxWidth: .infinity)
        }
    }
}

/// 原话引用（原型 `.serif-q`）：动机、放弃原因都用它，字体走 `LM.Font.quote`。
private struct GoalSerifQuote: View {
    let text: String

    var body: some View {
        Text(text)
            .font(LM.Font.quote)
            .foregroundStyle(LM.Color.ink)
            .lineSpacing(4)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// B6 行动记录左侧竖条：3px、随内容拉伸（原型 `.grow .bar`）。
/// 颜色只区分来源，逾期/中断才是琥珀，这里不涉及状态判定。
private struct GoalSourceBar: View {
    let source: LifeEventSource

    var body: some View {
        RoundedRectangle(cornerRadius: 2, style: .continuous)
            .fill(source == .user ? LM.Color.sage : LM.Color.slateblue)
            .frame(width: 3)
            .padding(.vertical, 2)
    }
}

/// 底部一行的按钮构成。全部读 VM 的矩阵派生值，视图里不写状态判断。
private struct GoalDockSpec {
    let recordTitle: String?
    let restart: GoalDetailViewModel.GoalActionItem?
    let chatTitle: String
    let completed: Bool

    @MainActor
    init(for model: GoalDetailViewModel) {
        restart = model.dockPrimary                 // 有 →active 边才有「重新开始」
        recordTitle = model.showsRecordEntry ? "记录进展" : nil
        completed = model.status == .completed
        chatTitle = model.dockChatTitle
    }
}

// MARK: - C2 恢复确认 · 强制改期分支

/// 红线⑤：`paused` 任务点「恢复」时若截止已过，接口仍下发 `resume`，
/// 点击得到 409 `resume_requires_reschedule`，这里必须让用户二选一，
/// 禁用「直接恢复」。
private struct GoalResumeBranchSheet: View {
    let branch: GoalResumeBranch
    let model: GoalDetailViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("这个任务已过截止时间")
                .font(LM.Font.cardTitle)
                .foregroundStyle(LM.Color.ink)
            Text("「\(branch.taskTitle)」原定 \(branch.originalDueAt.map(GoalDateText.monthDay) ?? "无期限")。"
                 + "直接恢复会立刻变成已过截止时间，所以先定一下时间。")
                .font(LM.Font.meta)
                .foregroundStyle(LM.Color.ink2)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 8) {
                LMButton(title: "顺延到 \(GoalDateText.monthDay(branch.suggestedDueAt)) 并继续",
                         style: .primary, fullWidth: true) {
                    model.resumeAfterReschedule()
                }
                LMButton(title: "保留原日期，先不改期",
                         style: .secondary, fullWidth: true) {
                    model.keepOriginalDate()
                }
                LMButton(title: "再想想", style: .ghost, fullWidth: true) {
                    model.cancelResumeBranch()
                }
            }
        }
        .padding(LM.Metric.pad)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LM.Color.card, in: RoundedRectangle(cornerRadius: LM.Metric.cardRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: LM.Metric.cardRadius, style: .continuous)
            .strokeBorder(LM.Color.amber.opacity(0.45), lineWidth: 1))
        .shadow(color: LM.Color.ink.opacity(0.10), radius: 18, y: 8)
        .padding(LM.Metric.pad)
    }
}

// MARK: - 轻提示

/// 轻提示，详情页与列表页共用。
struct GoalToast: View {
    let notice: GoalNotice
    let onDismiss: () -> Void

    var body: some View {
        Button(action: onDismiss) {
            HStack(spacing: 8) {
                Circle()
                    .fill(notice.tone == .warning ? LM.Color.amber : LM.Color.sage)
                    .frame(width: 6, height: 6)
                Text(notice.text).font(LM.Font.meta).foregroundStyle(LM.Color.ink)
                Spacer(minLength: 4)
                Text("好").font(LM.Font.tag).foregroundStyle(LM.Color.ink3)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(LM.Color.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(notice.tone == .warning ? LM.Color.amber.opacity(0.45) : LM.Color.line,
                              lineWidth: 1))
        }
        .buttonStyle(.plain)
        .padding(LM.Metric.pad)
    }
}

// MARK: - Preview

private func goalPreviewRoot<Content: View>(goalID: UUID,
                                          @ViewBuilder _ content: (UUID) -> Content) -> some View {
    NavigationStack { content(goalID) }
        .environment(AppModel(backend: MockBackend()))
}

#Preview("常规目标（进行中）") {
    goalPreviewRoot(goalID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!) { id in
        GoalDetailView(goalID: id)
    }
}

#Preview("待恢复目标") {
    goalPreviewRoot(goalID: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!) { id in
        GoalDetailView(goalID: id)
    }
}

#Preview("取不到目标（失败重试态）") {
    goalPreviewRoot(goalID: UUID()) { id in
        GoalDetailView(goalID: id)
    }
}
