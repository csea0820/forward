import SwiftUI
import LifeMateKit

/// 详情页浮层 C1–C8，对应原型「浮层索引 C1–C9」（C9 是放弃任务的二次确认，
/// 由 `GoalDetailView` 的 confirmationDialog 承载）。
///
/// 统一约定：
/// · 全部 `.presentationDetents([.medium, .large])`。
/// · 浮层里出现的动作项一律来自 `allowed_actions` 或 `GoalTransitions.matrix`，
///   不在这里新增第二套「状态 → 按钮」判断（红线①）。
/// · 写库路径：状态按钮走 `transitionTask` / `transitionGoal`，表单的新建、改名、
///   删除走 CRUD 接口；只有 AI 提出的改动才走「草案 → 确认 → `commitDraft`」（红线⑥）。
struct GoalSheets: View {
    @Bindable var model: GoalDetailViewModel
    let sheet: GoalDetailViewModel.GoalSheet

    var body: some View {
        Group {
            switch sheet {
            case .taskMenu:      GoalTaskMenuSheet(model: model)         // C1 TaskActionMenu
            case .taskForm:      GoalTaskFormSheet(model: model)         // C3 TaskCreate / 编辑
            case .goalForm:      GoalEditFormSheet(model: model)         // C6 GoalEditForm
            case .milestoneForm: GoalMilestoneFormSheet(model: model)    // C7 MilestoneEdit
            case .memoryBasis:   GoalMemoryBasisSheet(model: model)      // C4 MemoryBasis
            case .goalMore:      GoalMoreSheet(model: model)             // C5 GoalMoreSheet
            case .record:        GoalRecordSheet(model: model)           // C8 RecordSheet
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(LM.Metric.sheetRadius)
    }
}

// MARK: - 浮层外壳

private struct GoalSheetShell<Content: View>: View {
    let title: String
    var subtitle: String? = nil
    var footnote: String? = nil
    @ViewBuilder var content: Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .top, spacing: 8) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(title).font(LM.Font.navTitle).foregroundStyle(LM.Color.ink)
                            if let subtitle {
                                Text(subtitle).font(LM.Font.meta).foregroundStyle(LM.Color.ink3)
                            }
                        }
                        Spacer(minLength: 4)
                        Button { dismiss() } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(LM.Color.ink3)
                                .frame(width: 28, height: 28)
                        }
                        .accessibilityLabel("关闭")
                    }
                    content
                    if let footnote {
                        Text(footnote)
                            .font(LM.Font.tag)
                            .foregroundStyle(LM.Color.ink3)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 2)
                    }
                }
                .padding(.horizontal, LM.Metric.pad)
                .padding(.top, 10)
                .padding(.bottom, 22)
            }
        }
        .background(LM.Color.bg)
    }
}

/// 浮层里的一行可点项（C1 / C5 共用）。`amber` 只用于「放弃」这类中性提醒，
/// 全程没有红色（红线③）。
private struct GoalSheetRow: View {
    let title: String
    let effect: String?
    var quiet = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(LM.Font.sub)
                        .foregroundStyle(quiet ? LM.Color.ink2 : LM.Color.ink)
                    if let effect {
                        Text(effect).font(LM.Font.tag).foregroundStyle(LM.Color.ink3)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(LM.Color.line)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(LM.Color.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(LM.Color.line, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - C1 TaskActionMenu

/// C1：数组原样来自 `tasks[].allowed_actions`，视图这边只做顺序整理与
/// `TaskTransitions` 的防御性复核（权威仍在服务端）。
private struct GoalTaskMenuSheet: View {
    @Bindable var model: GoalDetailViewModel

    var body: some View {
        GoalSheetShell(title: model.menuTask?.title ?? "任务",
                       subtitle: subtitle,
                       footnote: "没有「标记为逾期」这一项。overdue 不可写入，它由 due_at 与 status 计算得出。") {
            if let task = model.menuTask {
                VStack(spacing: 8) {
                    ForEach(model.actions(for: task), id: \.self) { action in
                        GoalSheetRow(title: action.label,
                                     effect: GoalTaskActionCopy.effect(action),
                                     quiet: action == .abandon) {
                            model.perform(task: task, action: action)
                        }
                    }
                }
            } else {
                Text("这条任务刚刚在别处改过了，下拉刷新看看最新状态。")
                    .font(LM.Font.meta).foregroundStyle(LM.Color.ink3)
            }
        }
    }

    /// 标题下那行：展示态 + 存储态 + 截止日，全部是服务端字段。
    private var subtitle: String {
        guard let task = model.menuTask else { return "" }
        var parts = ["status=\(task.status.rawValue)"]
        if let due = task.dueAt { parts.append("截止 \(GoalDateText.monthDay(due))") }
        return task.displayStatus.displayLabel + " · " + parts.joined(separator: " · ")
    }
}

// MARK: - C3 TaskCreate / 编辑

private struct GoalTaskFormSheet: View {
    @Bindable var model: GoalDetailViewModel

    private var isEdit: Bool { model.menuTask != nil }

    var body: some View {
        GoalSheetShell(title: isEdit ? "编辑行动" : "新建行动",
                       subtitle: model.menuMilestone.map { "放进「\($0.title)」" } ?? "放进当前阶段",
                       footnote: "留空截止时间的任务不会进入逾期；想设时间随时说一句。") {
            VStack(alignment: .leading, spacing: 12) {
                GoalFieldLabel(isEdit ? "标题" : "要做什么")
                TextField("例：跟读一段 3 分钟的材料", text: $model.taskTitle, axis: .vertical)
                    .font(LM.Font.body)
                    .lineLimit(1...3)
                    .padding(12)
                    .background(LM.Color.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(LM.Color.line2, lineWidth: 1))

                GoalFieldLabel("预计时长")
                HStack(spacing: 7) {
                    ForEach([10, 20, 40], id: \.self) { minutes in
                        HomeChoiceChip(title: "\(minutes) 分钟",
                                       isOn: !model.taskMinutesUnknown && model.taskMinutes == minutes,
                                       hint: "预计 \(minutes) 分钟") {
                            model.taskMinutesUnknown = false
                            model.taskMinutes = minutes
                        }
                    }
                    HomeChoiceChip(title: "记不清",
                                   isOn: model.taskMinutesUnknown,
                                   hint: "不下发预计时长") {
                        model.taskMinutesUnknown = true
                    }
                }
                LMButton(title: isEdit ? "保存" : "加入这个阶段", style: .primary, fullWidth: true) {
                    model.saveTaskForm()
                }
                .padding(.top, 4)
                if let task = model.menuTask {
                    LMButton(title: "删除这条任务", style: .secondary, fullWidth: true) {
                        model.deleteTask(task.id)
                    }
                }
            }
        }
    }
}

private struct GoalFieldLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(LM.Font.meta).foregroundStyle(LM.Color.ink2)
    }
}

// MARK: - C6 GoalEditForm

/// C6：字段与 `goals` 列一一对应；创建时允许留空的字段编辑时同样允许留空。
/// 「动机」只能由用户确认，AI 不代写（红线⑦）。
private struct GoalEditFormSheet: View {
    @Bindable var model: GoalDetailViewModel

    var body: some View {
        GoalSheetShell(title: "修改目标信息",
                       subtitle: "只改你填的这几项，状态不动。",
                       footnote: "动机由你自己填写，AI 不代写。") {
            VStack(alignment: .leading, spacing: 12) {
                GoalFieldLabel("标题")
                GoalTextInput("这个目标叫什么", text: $model.goalTitle)
                GoalFieldLabel("目标描述")
                GoalTextInput("想把这件事做成什么样", text: $model.goalDescription, lines: 2)
                GoalFieldLabel("动机")
                GoalTextInput("为什么想做这件事", text: $model.goalMotivation, lines: 2)
                GoalFieldLabel("预期结果")
                GoalTextInput("怎么算做到了", text: $model.goalOutcome, lines: 2)
                Toggle(isOn: $model.goalTargetDateOn) {
                    Text("设一个期望完成时间")
                        .font(LM.Font.body)
                        .foregroundStyle(LM.Color.ink)
                }
                .tint(LM.Color.sage)
                if model.goalTargetDateOn {
                    DatePicker("期望完成",
                               selection: $model.goalTargetDate,
                               displayedComponents: .date)
                        .font(LM.Font.body)
                        .tint(LM.Color.sage)
                }
                LMButton(title: "保存修改", style: .primary, fullWidth: true) {
                    model.saveGoalEdit()
                }
                .padding(.top, 4)
            }
        }
    }
}

private struct GoalTextInput: View {
    let placeholder: String
    @Binding var text: String
    var lines: Int = 1

    init(_ placeholder: String, text: Binding<String>, lines: Int = 1) {
        self.placeholder = placeholder
        _text = text
        self.lines = lines
    }

    var body: some View {
        TextField(placeholder, text: $text, axis: .vertical)
            .font(LM.Font.body)
            .lineLimit(1...lines)
            .padding(12)
            .background(LM.Color.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(LM.Color.line2, lineWidth: 1))
    }
}

// MARK: - C7 MilestoneEdit

private struct GoalMilestoneFormSheet: View {
    @Bindable var model: GoalDetailViewModel

    private var isEdit: Bool { model.menuMilestone != nil }

    var body: some View {
        GoalSheetShell(title: isEdit ? "编辑阶段" : "新建阶段",
                       subtitle: model.menuMilestone.map { GoalDateText.range(from: $0.startDate, to: $0.targetDate) }
                           ?? "新阶段排在现有阶段之后",
                       footnote: "阶段顺序与起止时间由服务端重排；这里只改名字，别的想调就说一句。") {
            VStack(alignment: .leading, spacing: 12) {
                GoalFieldLabel("阶段名称")
                GoalTextInput("例：先把耳朵叫醒", text: $model.milestoneTitle)
                LMButton(title: isEdit ? "保存阶段" : "加上这个阶段", style: .primary, fullWidth: true) {
                    model.saveMilestoneEdit()
                }
                .padding(.top, 4)
                if let milestone = model.menuMilestone {
                    LMButton(title: "删除这个阶段", style: .secondary, fullWidth: true) {
                        model.deleteMilestone(milestone.id)
                    }
                }
            }
        }
    }
}

// MARK: - C4 MemoryBasis

/// C4：查看依据本身只读；「不是这样」才写库（置 invalidated + 一条事件）。
private struct GoalMemoryBasisSheet: View {
    @Bindable var model: GoalDetailViewModel

    var body: some View {
        GoalSheetShell(title: "这条推断从哪来",
                       subtitle: model.basisMemory.map { "\( $0.memoryType.wireValue) · conf \(String(format: "%.2f", $0.confidence))" },
                       footnote: "这些是 AI 的推断，不是你说过的话。不认可就撤掉，下次不再拿它劝你。") {
            if let memory = model.basisMemory {
                VStack(alignment: .leading, spacing: 12) {
                    Text(memory.content)
                        .font(LM.Font.sub)
                        .foregroundStyle(LM.Color.ink)
                        .fixedSize(horizontal: false, vertical: true)

                    GoalBasisLine(label: "依据",
                                  value: memory.evidence.eventIDs.isEmpty
                                    ? "没有挂具体事件"
                                    : memory.evidence.eventIDs.prefix(4)
                                        .map { String($0.uuidString.prefix(7)).lowercased() }
                                        .joined(separator: "、"))
                    GoalBasisLine(label: "计算", value: memory.evidence.computation)
                    GoalBasisLine(label: "置信度", value: String(format: "%.2f", memory.confidence))
                    GoalBasisLine(label: "有效期",
                                  value: memory.validUntil.map(GoalDateText.monthDay) ?? "长期有效")

                    HStack(spacing: 8) {
                        LMButton(title: "不是这样", style: .secondary) { model.invalidateBasis() }
                        LMButton(title: "同意", style: .quiet) { model.agreeBasis() }
                    }
                    .padding(.top, 2)
                }
            } else {
                Text("这条推断已经不在这页了。").font(LM.Font.meta).foregroundStyle(LM.Color.ink3)
            }
        }
    }
}

private struct GoalBasisLine: View {
    let label: String
    let value: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text(label).font(LM.Font.tag).foregroundStyle(LM.Color.ink3).frame(width: 44, alignment: .leading)
            Text(value).font(LM.Font.meta).foregroundStyle(LM.Color.ink2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }
}

// MARK: - C5 GoalMoreSheet

/// C5：每一项都是独立入口，状态流转项仍从矩阵派生，逐个二次确认。
private struct GoalMoreSheet: View {
    @Bindable var model: GoalDetailViewModel

    var body: some View {
        GoalSheetShell(title: "更多操作",
                       subtitle: model.goal?.title,
                       footnote: "暂停、完成、放弃都必须二次确认。删除目标及全部数据不可逆，会带到对话里逐条确认。") {
            VStack(spacing: 8) {
                GoalSheetRow(title: "修改目标信息", effect: "标题 / 描述 / 动机 / 预期结果") {
                    model.openGoalForm()                 // → C6
                }
                // 状态流转项：读的是 goalActions（与服务端同源的一份矩阵）。
                ForEach(model.goalActions) { item in
                    GoalSheetRow(title: item.title, effect: "会先弹一次确认", quiet: item.to == .abandoned) {
                        model.requestGoalAction(item)
                    }
                }
                GoalSheetRow(title: "调整期望时间", effect: "只改 target_date · 不改状态") {
                    model.openGoalForm()
                }
                GoalSheetRow(title: "这个目标的提醒",
                             effect: model.goalReminderOn ? "已开 · 不影响其它目标" : "已关 · 不影响其它目标") {
                    model.toggleReminder()
                }
                GoalSheetRow(title: "删除这个目标及全部数据",
                             effect: "不可逆 · goals / milestones / tasks / life_events",
                             quiet: true) {
                    model.requestDeleteGoal()
                }
            }
        }
    }
}

// MARK: - C8 RecordSheet

/// C8：复用首页 A5 的记录浮层，goal_id 预填当前目标；写入走草案通道。
private struct GoalRecordSheet: View {
    let model: GoalDetailViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        HomeRecordSheet(goals: model.recordGoals) { goalID, note, minutes in
            let saved = await model.commitRecord(goalID: goalID, note: note, minutes: minutes)
            if saved { dismiss() }
            return saved
        }
    }
}
