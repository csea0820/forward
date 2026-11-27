import SwiftUI
import LifeMateKit

/// 首页。对应原型 `LifeMate-iOS高保真交互原型.html` 的 `#home` 区段（A1–A9）。
///
/// 整页用 `List`（原型实现要点：A3/A4 要下拉刷新与系统级滑动动效），
/// 卡片背景靠 `.scrollContentBackground(.hidden)` 覆盖在 `LM.Color.bg` 上。
/// 区块顺序固定为「AI 有没有话要说 → 当前重点目标 → 最近的我 → 记录入口」。
struct HomeView: View {
    @Environment(AppModel.self) private var app
    @State private var model: HomeViewModel?

    var body: some View {
        ZStack {
            LM.Color.bg.ignoresSafeArea()
            branches
        }
        .task(id: app.dataRevision) {
            if model == nil { model = HomeViewModel(backend: app.backend) }
            await model?.load()
        }
    }

    /// 加载态 / 失败态 / 内容态三个顶层分支。
    @ViewBuilder private var branches: some View {
        if let model {
            if let message = model.errorMessage, model.home == nil {
                HomeErrorView(message: message, canRetry: model.canRetry) {
                    await model.load()
                }
            } else if model.home == nil {
                HomeLoadingView()
            } else {
                HomeScreen(model: model)
            }
        } else {
            HomeLoadingView()
        }
    }
}

// MARK: - 内容态

private struct HomeScreen: View {
    @Environment(AppModel.self) private var app
    let model: HomeViewModel

    @State private var showsRecord = false
    @State private var quickMenuGoal: HomeDTO.FocusGoal?
    @State private var abandonTarget: HomeDTO.FocusGoal?
    @State private var showsAbandonConfirm = false
    @State private var showsActionMessage = false

    var body: some View {
        List {
            // A1 顶部区域：问候语（客户端固定文案池）+ 服务端副标题 + 头像入口
            HomeGreetingSection(greeting: model.greeting, isEmpty: model.isNewcomer)
                .homeRow(top: 20)

            // 状态矩阵·久未打开：距上次打开 > 14 天，置顶一条「回来看看」，
            // 不做「你已经 14 天没打卡」的措辞。
            if model.showsWelcomeBack {
                HomeWelcomeBackCard(onDismiss: model.dismissWelcomeBack)
                    .homeRow(top: 14)
            }

            // A2 AI 陪伴卡片：companion 为 nil 时整块不渲染，不留空位。
            if let companion = model.companion {
                HomeCompanionCard(card: companion,
                                  onTalk: { enterChat(goalID: companion.goalID) },
                                  onAdjust: { enterChat(goalID: companion.goalID) },
                                  onMute: { model.muteCompanion(for: companion.goalID) })
                    .homeRow(top: 16)
            }

            // A8 全新用户首屏：一个开放问题，不做功能介绍轮播。
            if model.focusGoals.isEmpty {
                HomeNewcomerCard(onTalk: { enterChat(goalID: nil) })
                    .homeRow(top: 14)
            }

            // A3 重要目标 / 全部暂停改名 / A9 目标空态
            HomeSectionHeader(title: model.isAllPaused ? "暂停中的目标" : "正在进行的目标",
                              note: model.isAllPaused ? "暂停不等于放弃，随时可以接着走。" : nil,
                              trailingTitle: "全部 ›",
                              trailing: nil)
                .homeRow(top: 26)

            if model.focusGoals.isEmpty {
                HomeEmptyGoalsCard().homeRow()
            } else {
                goalsCard.homeRow()
            }

            // A4 最近的自己 / pending 确认条 / A5 记录入口
            HomeSectionHeader(title: "最近的自己",
                              trailingTitle: "成长时间线 ›",
                              trailing: .growth)
                .homeRow(top: 26)

            if model.recentEvents.isEmpty {
                HomeEmptyRecentCard(onRecord: { showsRecord = true },
                                    canRecord: !model.focusGoals.isEmpty).homeRow()
            } else {
                recentCard.homeRow()
            }

            Text("这里不显示待办数量和逾期红点。")
                .font(LM.Font.sub)
                .foregroundStyle(LM.Color.ink3)
                .frame(maxWidth: .infinity, alignment: .center)
                .homeRow(top: 18, bottom: 4)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 1)
        // A7 TabBar（LMTabBar）由 RootView 统一挂在底部，这里留出它的遮挡高度。
        .contentMargins(.bottom, 96, for: .scrollContent)
        .refreshable { await model.load() }
        .sheet(isPresented: $showsRecord) {
            HomeRecordSheet(goals: model.focusGoals) { goalID, note, minutes in
                await model.saveRecord(goalID: goalID, note: note, minutes: minutes)
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .presentationBackground(LM.Color.bg)
        }
        .sheet(item: $quickMenuGoal) { goal in
            HomeGoalQuickMenu(goal: goal,
                              onTransition: { status in
                                  Task { await model.transition(goal, to: status) }
                              },
                              onAdjust: { enterChat(goalID: goal.goalID) },
                              onTalk: { enterChat(goalID: goal.goalID) },
                              onAbandon: {
                                  quickMenuGoal = nil
                                  abandonTarget = goal
                                  showsAbandonConfirm = true
                              })
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .presentationBackground(LM.Color.bg)
        }
        // A6「放弃这个目标」必须二次确认（原型 A6 规范）。
        .confirmationDialog("放弃「\(abandonTarget?.title ?? "")」？",
                            isPresented: $showsAbandonConfirm,
                            titleVisibility: .visible) {
            Button("确认放弃", role: .destructive) {
                if let goal = abandonTarget {
                    abandonTarget = nil
                    Task { await model.transition(goal, to: .abandoned) }
                }
            }
            Button("再想想", role: .cancel) { abandonTarget = nil }
        } message: {
            Text("放弃后不再进入首页排序，已经记下的东西都还在，以后随时可以重新拾起。")
        }
        .alert(model.actionMessage ?? "", isPresented: $showsActionMessage) {
            Button("知道了", role: .cancel) { model.actionMessage = nil }
        }
        .onChange(of: model.actionMessage) { _, message in
            showsActionMessage = message != nil
        }
    }

    // MARK: A3

    private var goalsCard: some View {
        HomeSurface(horizontal: 18, vertical: 2) {
            ForEach(Array(model.focusGoals.enumerated()), id: \.element.id) { index, goal in
                HomeGoalRow(goal: goal,
                            hidesProgress: model.isAllPaused,
                            onMenu: { quickMenuGoal = goal })
                    .onLongPressGesture(minimumDuration: 0.35) {
                        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
                        quickMenuGoal = goal
                    }
                if index < model.focusGoals.count - 1 { HomeRule() }
            }
        }
    }

    // MARK: A4 + A5

    private var recentCard: some View {
        LMCard {
            ForEach(Array(model.recentEvents.enumerated()), id: \.element.id) { index, event in
                HomeEventRow(event: event,
                             status: model.effectiveStatus(of: event),
                             barColor: eventBarColor(for: event),
                             onConfirm: { Task { await model.resolve(event, to: .confirmed) } },
                             onReject: { Task { await model.resolve(event, to: .rejected) } })
                if index < model.recentEvents.count - 1 { HomeRule() }
            }

            HomeRule(spacing: 14)

            LMButton(title: "记录一件事", style: .secondary, fullWidth: true) {
                showsRecord = true
            }
            .accessibilityLabel("记录一件事，打开记录面板")
        }
    }

    /// A4 竖条颜色 = 关联目标的领域色，查不到就用中性色。
    /// 颜色不是状态判定：pending 事件用中性琥珀，与 A3 待恢复同一口径。
    private func eventBarColor(for event: LifeEventDTO) -> SwiftUI.Color {
        if model.effectiveStatus(of: event) == .pending { return LM.Color.amberBar }
        guard let title = event.goalTitle,
              let goal = model.focusGoals.first(where: { $0.title == title }) else {
            return LM.Color.line2
        }
        return LM.Color.resolve(goal.domainColor)
    }

    // MARK: 入口

    /// 「聊聊」类入口：写 current_focus 游标（契约要求进对话时注入）。
    /// TODO(route): `Route` 目前只有 goalDetail / growth，切到「对话」Tab 的状态在 RootView 内部，
    /// 首页先注入游标并给出提示，不自己另造一套跳转。
    private func enterChat(goalID: UUID?) {
        app.currentFocusGoalID = goalID
        quickMenuGoal = nil
        model.actionMessage = goalID == nil
            ? "切到「对话」就能接着聊，我已经把上下文带上了。"
            : "已经带上这个目标的上下文，切到「对话」就能接着聊。"
    }
}

// MARK: - 加载态

/// 骨架屏用 neutralSoft，不给任何闪烁或计数。
private struct HomeLoadingView: View {
    var body: some View {
        List {
            VStack(alignment: .leading, spacing: 10) {
                HomeSkeleton(width: 168, height: 24)
                HomeSkeleton(width: 226, height: 13)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .homeRow(top: 24, bottom: 8)

            HomeSurface {
                VStack(alignment: .leading, spacing: 12) {
                    HomeSkeleton(width: 120, height: 15)
                    HomeSkeleton(width: 260, height: 12)
                    HomeSkeleton(width: 200, height: 12)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .homeRow(top: 18)

            HomeSurface {
                VStack(alignment: .leading, spacing: 12) {
                    HomeSkeleton(width: 180, height: 15)
                    HomeSkeleton(width: 240, height: 12)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .homeRow(top: 12)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 1)
        .contentMargins(.bottom, 96, for: .scrollContent)
        .accessibilityLabel("首页加载中")
    }
}

// MARK: - 失败态

private struct HomeErrorView: View {
    let message: String
    let canRetry: Bool
    let retry: () async -> Void

    @State private var pending = false

    var body: some View {
        VStack(spacing: LM.Metric.gap) {
            Text("首页没打开")
                .font(LM.Font.navTitle)
                .foregroundStyle(LM.Color.ink)
            Text(message)
                .font(LM.Font.sub)
                .foregroundStyle(LM.Color.ink2)
                .multilineTextAlignment(.center)
                .lineSpacing(4)
            if canRetry {
                LMButton(title: "再试一次", style: .primary) {
                    guard !pending else { return }
                    pending = true
                    Task {
                        await retry()
                        pending = false
                    }
                }
                .padding(.top, 4)
            }
        }
        .padding(LM.Metric.pad)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - List 行

private extension View {
    /// 首页行：去掉系统分隔线，左右内边距取原型的 `--pad`。
    func homeRow(top: CGFloat = 0, bottom: CGFloat = 0) -> some View {
        self.listRowInsets(EdgeInsets(top: top,
                                      leading: LM.Metric.pad,
                                      bottom: bottom,
                                      trailing: LM.Metric.pad))
            .listRowSeparator(.hidden)
            .listRowBackground(SwiftUI.Color.clear)
    }
}

// MARK: - 预览

private func homePreviewRoot(empty: Bool) -> some View {
    let backend = MockBackend()
    backend.setEmpty(empty)
    return NavigationStack {
        HomeView()
            .environment(AppModel(backend: backend))
    }
}

#Preview("常规态") {
    homePreviewRoot(empty: false)
}

#Preview("全新用户") {
    homePreviewRoot(empty: true)
}
