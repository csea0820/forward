import SwiftUI
import LifeMateKit

/// 目标 Tab 列表，对应原型 `#matrix`「目标列表分组」与页面状态矩阵。
///
/// 契约要点（红线）：
/// · chip 直接映射服务端 `GET /v1/goals?section=` 的分组参数，**永远不下发
///   `overdue`**（目标本身没有逾期态，接口也没这个取值）。
/// · 分组只看服务端下发的 `status` / `display_status`（目标 6 态）：客户端
///   不比较时间戳、不调 `DisplayStatusRule`、不推断逾期（红线②）。
/// · 「已完成」组包含 `abandoned`，但 chip 文案不同（已完成 / 已放弃），
///   两套态不混用（红线④）。
/// · 逾期与中断一律中性琥珀，没有红色、没有感叹号、没有「逾期 N 项」计数（红线③）。
/// · 跳转一律 `NavigationLink(value: Route.goalDetail(id))`；「聊聊」走
///   `AppModel.openChat(focusGoalID:)` 切 tab，列表页不自己 push 聊天页。
struct GoalListView: View {
    @Environment(AppModel.self) private var app
    @State private var model: GoalListViewModel?

    var body: some View {
        ZStack {
            LM.Color.bg.ignoresSafeArea()
            if let model {
                content(model: model)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    headerPlaceholder
                    GoalListLoadingBody()
                }
            }
        }
        .task(id: app.dataRevision) {
            if model == nil { model = GoalListViewModel(backend: app.backend) }
            await model?.load()
        }
        .refreshable { await model?.load(silent: true) }
    }

    @ViewBuilder
    private func content(model: GoalListViewModel) -> some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 0) {
            GoalListHeader(model: model)
            switch model.phase {
            case .loading:
                GoalListLoadingBody()
            case .failed(let text, let retryable):
                GoalListFailedBody(text: text, retryable: retryable) { await model.load() }
            case .ready:
                if model.groups.isEmpty {
                    GoalListEmptyBody(filter: model.filter,
                                      onCreate: { model.openCreateSheet() },
                                      onChat: { app.openChat(focusGoalID: nil) })
                } else {
                    listBody(model: model)
                }
            }
        }
        .sheet(isPresented: $model.showsCreateSheet) {
            GoalCreateSheet(model: model)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .overlay(alignment: .bottom) {
            if let notice = model.notice {
                GoalToast(notice: notice) { model.notice = nil }
            }
        }
    }

    // MARK: 顶栏 + 筛选 chip + 搜索

    private var headerPlaceholder: some View {
        VStack(alignment: .leading, spacing: 12) {
            HomeSkeleton(width: 64, height: 20).padding(.top, 10)
            HStack(spacing: 7) {
                ForEach(0..<4, id: \.self) { _ in HomeSkeleton(width: 64, height: 26) }
            }
        }
        .padding(.horizontal, LM.Metric.pad)
    }

    private func listBody(model: GoalListViewModel) -> some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16) {
                ForEach(model.groups) { group in
                    VStack(alignment: .leading, spacing: 10) {
                        GoalGroupHeader(group.title)
                        ForEach(group.goals) { goal in
                            NavigationLink(value: Route.goalDetail(goal.goalID)) {
                                GoalListRow(item: goal)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                Text("目标不会自动暂停或放弃，要改变它得由你点。")
                    .font(LM.Font.tag)
                    .foregroundStyle(LM.Color.ink3)
                    .padding(.top, 4)
            }
            .padding(.horizontal, LM.Metric.pad)
            .padding(.top, 14)
            .padding(.bottom, 28)
        }
    }
}

// MARK: - 筛选与分组

/// 列表筛选 chip → 服务端 `GoalListSection`。
/// 接口没有 `planning` 分组，因此「正在进行」取 `section=active`，
/// 规划中的目标在「全部」分组下仍会出现（不在客户端造分组参数）。
enum GoalListFilter: String, CaseIterable, Identifiable {
    case all
    case recovery
    case running
    case paused
    case done

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all:      return "全部"
        case .recovery: return "待重新开始"
        case .running:  return "正在进行"
        case .paused:   return "暂时暂停"
        case .done:     return "已完成"
        }
    }

    /// 本 chip 要请求的分组。「已完成」是多值口径，取两组后合并。
    var sections: [GoalListSection] {
        switch self {
        case .all:      return [.all]
        case .recovery: return [.needsRecovery]
        case .running:  return [.active]
        case .paused:   return [.paused]
        case .done:     return [.completed, .abandoned]
        }
    }

    /// 单组视图下这堆目标归在哪个标题里。
    var groupTitle: String { title }
}

/// 一个分组。`all` 视图按 `#matrix` 的四个桶出组。
struct GoalGroup: Identifiable, Equatable {
    let title: String
    let goals: [GoalListDTO.GoalListItem]
    var id: String { title }
}

/// 「全部」视图的四个桶，顺序即 `#matrix` 的展示顺序（待重新开始置顶）。
enum GoalListBucket: String, CaseIterable {
    case recovery
    case running
    case paused
    case done

    var title: String {
        switch self {
        case .recovery: return "待重新开始"
        case .running:  return "正在进行"
        case .paused:   return "暂时暂停"
        case .done:     return "已完成"
        }
    }

    /// 桶成员只看服务端 `display_status`，不做任何本地判定。
    var statuses: [GoalStatus] {
        switch self {
        case .recovery: return [.needsRecovery]
        case .running:  return [.planning, .active]
        case .paused:   return [.paused]
        case .done:     return [.completed, .abandoned]
        }
    }
}

@MainActor
@Observable
final class GoalListViewModel {

    enum Phase: Equatable {
        case loading
        case ready
        case failed(text: String, retryable: Bool)
    }

    private(set) var phase: Phase = .loading
    private(set) var items: [GoalListDTO.GoalListItem] = []
    var filter: GoalListFilter = .all
    var query = ""

    private let backend: LifeMateBackend

    init(backend: LifeMateBackend) {
        self.backend = backend
    }

    // MARK: 读取

    /// chip 变了就重新问服务端要那一组；`all` 之外客户端不再自己筛。
    func choose(_ next: GoalListFilter) async {
        guard next != filter else { return }
        filter = next
        await load()
    }

    func load(silent: Bool = false) async {
        if !silent || items.isEmpty { phase = .loading }
        do {
            var gathered: [GoalListDTO.GoalListItem] = []
            for section in filter.sections {
                let dto = try await backend.fetchGoalList(section: section)
                gathered.append(contentsOf: dto.goals)
            }
            // 多分组请求可能返回同一条（例如 section=all 本身），按 id 去重保序。
            var seen = Set<UUID>()
            items = gathered.filter { seen.insert($0.goalID).inserted }
            phase = .ready
        } catch let error as BackendError {
            let user = BackendUserMessage(error)
            phase = .failed(text: user.text, retryable: user.canRetry)
        } catch {
            phase = .failed(text: "目标列表暂时打不开，下拉再试一次。", retryable: true)
        }
    }

    // MARK: 派生

    /// `all`：按矩阵出四组（分组读的是服务端 `display_status`，顺序保持服务端返回序）。
    /// 其余 chip：单组。
    var groups: [GoalGroup] {
        let visible = items.filter(matches)
        if visible.isEmpty { return [] }
        guard filter == .all else {
            return [GoalGroup(title: filter.groupTitle, goals: visible)]
        }
        return GoalListBucket.allCases.compactMap { bucket in
            let hit = visible.filter { bucket.statuses.contains($0.displayStatus) }
            guard !hit.isEmpty else { return nil }
            return GoalGroup(title: bucket.title, goals: hit)
        }
    }

    /// 顶部小字只报事实计数，绝不报「逾期 N 项」（红线③）。
    var summaryText: String? {
        guard case .ready = phase, !items.isEmpty else { return nil }
        return "\(items.count) 个目标"
    }

    private func matches(_ item: GoalListDTO.GoalListItem) -> Bool {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return true }
        return item.title.localizedCaseInsensitiveContains(text)
            || item.domainName.localizedCaseInsensitiveContains(text)
    }

    // MARK: 手动新建目标（PRD 4.3.1 的两条创建路径之一）

    /// 除标题外全部可空：不要求用户一次填完所有字段。
    static let domainChoices = ["未分类", "健康身体", "学习成长", "工作事业", "关系情感", "精神生活"]

    var showsCreateSheet = false
    var createTitle = ""
    var createDomain = GoalListViewModel.domainChoices[0]
    var createDescription = ""
    var createMotivation = ""
    /// 关掉 = 落在 `planning`，先不给自己压力。
    var createStartNow = false
    var notice: GoalNotice?
    private(set) var isSubmitting = false

    func openCreateSheet() {
        createTitle = ""
        createDomain = GoalListViewModel.domainChoices[0]
        createDescription = ""
        createMotivation = ""
        createStartNow = false
        showsCreateSheet = true
    }

    func submitCreateGoal() async {
        let title = createTitle.trimmed
        guard !title.isEmpty else {
            notice = GoalNotice(text: "先给它起个名字，一句话也行。", tone: .warning)
            return
        }
        guard !isSubmitting else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            _ = try await backend.createGoal(GoalCreateInput(title: title,
                                                            domainName: createDomain,
                                                            description: createDescription.nilIfBlank,
                                                            motivation: createMotivation.nilIfBlank,
                                                            startNow: createStartNow))
            showsCreateSheet = false
            // 新建完回到「全部」，否则容易落在一个还没有数据的分组里像没成功。
            filter = .all
            await load()
            notice = GoalNotice(text: createStartNow
                ? "「\(title)」开始了。想拆成阶段和任务，到详情页说一句就行。"
                : "「\(title)」先记在规划里。准备好再点开始。")
        } catch let error as BackendError {
            notice = GoalNotice(text: BackendUserMessage(error).text, tone: .warning)
        } catch {
            notice = GoalNotice(text: "没存下，再试一次。", tone: .warning)
        }
    }
}

// MARK: - 行

/// 一行一个目标。状态标签只渲染 `display_status`；进度条显隐读服务端 `progress`。
/// 行内不放任何状态流转按钮：列表不看状态猜动作（红线①），进出动作都在详情页。
private struct GoalListRow: View {
    let item: GoalListDTO.GoalListItem

    var body: some View {
        LMCard {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 8) {
                    item.displayStatus.chip
                    if item.inFocus {
                        Text("重点").font(LM.Font.tag).foregroundStyle(LM.Color.ink3)
                    }
                    Spacer(minLength: 4)
                    Text(HomeFormat.lastActivityCaption(for: item.lastActivityAt,
                                                        status: item.displayStatus))
                        .font(LM.Font.tag)
                        .foregroundStyle(LM.Color.ink3)
                }
                HStack(spacing: 8) {
                    Text(item.title)
                        .font(LM.Font.cardTitle)
                        .foregroundStyle(LM.Color.ink)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(LM.Color.line)
                }
                Text(item.milestoneCaption)
                    .font(LM.Font.meta)
                    .foregroundStyle(LM.Color.ink2)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if item.progress > 0 {
                    HStack(spacing: 10) {
                        HomeProgressTrack(value: item.progress,
                                          fill: LM.Color.resolve(item.domainColor))
                        Text("\(Int((item.progress * 100).rounded()))%")
                            .font(LM.Font.meta)
                            .foregroundStyle(LM.Color.ink2)
                            .frame(minWidth: 34, alignment: .trailing)
                    }
                }
                if let next = item.nextTask {
                    GoalNextTaskLine(title: next.title, displayStatus: next.displayStatus)
                }
            }
        }
    }
}

/// 下一步一行。展示态标签来自 `TaskDisplayStatus.chip`，`overdue` 念作
/// 「已过截止时间」的中性琥珀，不是红色徽章（红线③）。
private struct GoalNextTaskLine: View {
    let title: String
    let displayStatus: TaskDisplayStatus

    var body: some View {
        HStack(spacing: 6) {
            Text("下一步").font(LM.Font.tag).foregroundStyle(LM.Color.ink3)
            Text(title).font(LM.Font.meta).foregroundStyle(LM.Color.ink2).lineLimit(1)
            Spacer(minLength: 0)
            displayStatus.chip
        }
    }
}

// MARK: - 页面态（矩阵每一态都有分支）

/// 顶栏：标题 + 筛选 chip + 搜索。
/// 拆成独立视图只为一件事：`$model.query` 必须绑到 VM 本身。
private struct GoalListHeader: View {
    @Bindable var model: GoalListViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("目标").font(LM.Font.greet).foregroundStyle(LM.Color.ink)
                if let summary = model.summaryText {
                    Text(summary).font(LM.Font.tag).foregroundStyle(LM.Color.ink3)
                }
                Spacer(minLength: 0)
                // 手动创建与对话创建是 PRD 4.3.1 并列的两条路径，不能只留一条。
                Button { model.openCreateSheet() } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(LM.Color.ink2)
                        .frame(width: 30, height: 30)
                        .background(LM.Color.card, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(LM.Color.line, lineWidth: 1))
                }
                .accessibilityLabel("新建目标")
            }
            .padding(.top, 10)

            // chip 与服务端 `section` 参数一一对应：换 chip 就重新请求，
            // 客户端不自己造分组条件，也不会出现 overdue（红线②）。
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    ForEach(GoalListFilter.allCases) { filter in
                        HomeChoiceChip(
                            title: filter.title,
                            isOn: model.filter == filter,
                            hint: "只看\(filter.title)的目标",
                            action: { Task { await model.choose(filter) } }
                        )
                    }
                }
            }

            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(LM.Color.ink3)
                TextField("搜索目标", text: $model.query)
                    .font(LM.Font.meta)
                    .foregroundStyle(LM.Color.ink)
                    .textFieldStyle(.plain)
                    .submitLabel(.search)
                if !model.query.isEmpty {
                    Button { model.query = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(LM.Color.line)
                    }
                    .accessibilityLabel("清空搜索")
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .background(LM.Color.card,
                        in: RoundedRectangle(cornerRadius: LM.Metric.buttonRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: LM.Metric.buttonRadius, style: .continuous)
                .strokeBorder(LM.Color.line2, lineWidth: 1))
        }
        .padding(.horizontal, LM.Metric.pad)
    }
}

/// 分组标题。只报分组名，不报逾期条数（红线③）。
private struct GoalGroupHeader: View {
    let title: String
    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title)
            .font(LM.Font.quote)
            .foregroundStyle(LM.Color.ink3)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct GoalListLoadingBody: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(0..<3, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 9) {
                    HomeSkeleton(width: 72, height: 16)
                    HomeSkeleton(width: 160, height: 14)
                    HomeSkeleton(width: 220, height: 10)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(LM.Metric.pad)
                .background(LM.Color.card, in: RoundedRectangle(cornerRadius: LM.Metric.cardRadius,
                                                                style: .continuous))
            }
        }
        .padding(.horizontal, LM.Metric.pad)
        .padding(.top, 16)
        .accessibilityLabel("正在加载目标列表")
    }
}

private struct GoalListFailedBody: View {
    let text: String
    let retryable: Bool
    let retry: () async -> Void

    var body: some View {
        LMCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("目标列表暂时没打开").font(LM.Font.cardTitle).foregroundStyle(LM.Color.ink)
                Text(text).font(LM.Font.meta).foregroundStyle(LM.Color.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                if retryable {
                    LMButton(title: "重试", style: .secondary) { Task { await retry() } }
                        .frame(maxWidth: 120, alignment: .leading)
                }
            }
        }
        .padding(.horizontal, LM.Metric.pad)
        .padding(.top, 16)
    }
}

/// 空态分两种：真的没有目标 / 这个分组下没有，措辞不同但都不催（红线③④）。
private struct GoalListEmptyBody: View {
    let filter: GoalListFilter
    let onCreate: () -> Void
    let onChat: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "leaf")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(LM.Color.sage)
            Text(headline).font(LM.Font.cardTitle).foregroundStyle(LM.Color.ink)
            Text(subline)
                .font(LM.Font.meta)
                .foregroundStyle(LM.Color.ink2)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if filter == .all {
                HStack(spacing: 10) {
                    LMButton(title: "新建一个目标", style: .primary) { onCreate() }
                    LMButton(title: "和 AI 聊聊", style: .secondary) { onChat() }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(LM.Metric.pad)
        .padding(.top, 30)
    }

    private var headline: String {
        filter == .all ? "还没有目标" : "\(filter.title)里暂时没有"
    }

    private var subline: String {
        switch filter {
        case .all:
            return "起个名字就能开始，别的信息以后随时补。也可以先聊聊你想做的事。"
        case .done:
            return "做完或放弃的目标都会留在这儿，记录不会消失。"
        default:
            return "这一组现在没有目标，别的分组不受影响。"
        }
    }
}

// MARK: - 手动新建目标

/// 只收用户自己能决定的字段；progress / display_status 一律由后端组装。
/// 动机一栏留空也没关系，详情页 B3 会继续邀请补写（AI 不代写）。
private struct GoalCreateSheet: View {
    @Bindable var model: GoalListViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("新建目标").font(LM.Font.navTitle).foregroundStyle(LM.Color.ink)
                        Text("只有名字是必填的，其余以后随时能补。")
                            .font(LM.Font.meta).foregroundStyle(LM.Color.ink3)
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

                Text("它是什么").font(LM.Font.meta).foregroundStyle(LM.Color.ink2)
                TextField("例：把口语练到能开会被追问", text: $model.createTitle, axis: .vertical)
                    .font(LM.Font.body)
                    .lineLimit(1...3)
                    .padding(12)
                    .background(LM.Color.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(LM.Color.line2, lineWidth: 1))

                Text("归到哪一类").font(LM.Font.meta).foregroundStyle(LM.Color.ink2)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) {
                        ForEach(GoalListViewModel.domainChoices, id: \.self) { name in
                            HomeChoiceChip(title: name,
                                           isOn: model.createDomain == name,
                                           hint: "归到\(name)") {
                                model.createDomain = name
                            }
                        }
                    }
                }

                Text("现在卡在哪（可留空）").font(LM.Font.meta).foregroundStyle(LM.Color.ink2)
                TextField("一两句就说清", text: $model.createDescription, axis: .vertical)
                    .font(LM.Font.body)
                    .lineLimit(1...4)
                    .padding(12)
                    .background(LM.Color.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(LM.Color.line2, lineWidth: 1))

                Text("为什么是这件事（可留空）").font(LM.Font.meta).foregroundStyle(LM.Color.ink2)
                TextField("写给自己看", text: $model.createMotivation, axis: .vertical)
                    .font(LM.Font.body)
                    .lineLimit(1...4)
                    .padding(12)
                    .background(LM.Color.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(LM.Color.line2, lineWidth: 1))

                Toggle(isOn: $model.createStartNow) {
                    Text("立刻开始").font(LM.Font.body).foregroundStyle(LM.Color.ink)
                }
                .tint(LM.Color.sage)

                LMButton(title: model.createStartNow ? "创建并开始" : "先存进规划",
                         style: .primary,
                         fullWidth: true) {
                    Task { await model.submitCreateGoal() }
                }
                .disabled(model.isSubmitting)
                .padding(.top, 2)

                Text("动机由你自己填写，AI 不代写。拆解阶段和任务可以创建以后再说一句。")
                    .font(LM.Font.tag)
                    .foregroundStyle(LM.Color.ink3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, LM.Metric.pad)
            .padding(.top, 12)
            .padding(.bottom, 24)
        }
        .background(LM.Color.bg)
    }
}

// MARK: - Preview

private func goalListPreview(_ backend: LifeMateBackend) -> some View {
    NavigationStack { GoalListView() }
        .environment(AppModel(backend: backend))
}

#Preview("目标列表 · 常规") {
    goalListPreview(MockBackend())
}

/// 空态预览用的替身：只有列表返空，其余照 mock 走。
private struct GoalListEmptyBackend: LifeMateBackend {
    private let base = MockBackend()

    func fetchHome() async throws -> HomeDTO { try await base.fetchHome() }

    func fetchGoalList(section: GoalListSection) async throws -> GoalListDTO {
        GoalListDTO(section: section, goals: [])
    }

    func fetchGoalDetail(id: UUID) async throws -> GoalDetailDTO { try await base.fetchGoalDetail(id: id) }

    func transitionGoal(id: UUID, to status: GoalStatus) async throws -> GoalStatusMutationDTO {
        try await base.transitionGoal(id: id, to: status)
    }

    func transitionTask(id: UUID, action: TaskAction) async throws -> TaskMutationDTO {
        try await base.transitionTask(id: id, action: action)
    }

    func sendChat(text: String,
                  conversationID: UUID,
                  currentFocusGoalID: UUID?,
                  clientMessageID: UUID) -> AsyncStream<ChatStreamEvent> {
        base.sendChat(text: text,
                      conversationID: conversationID,
                      currentFocusGoalID: currentFocusGoalID,
                      clientMessageID: clientMessageID)
    }

    func commitDraft(draftID: UUID,
                     decision: DraftDecision,
                     fields: [String: DraftValue]) async throws -> DraftCommitDTO {
        try await base.commitDraft(draftID: draftID, decision: decision, fields: fields)
    }
}

#Preview("目标列表 · 空态") {
    goalListPreview(GoalListEmptyBackend())
}
