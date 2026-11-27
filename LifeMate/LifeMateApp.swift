import SwiftUI
import LifeMateKit

@main
struct LifeMateApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .preferredColorScheme(.light)
        }
    }
}

/// 全局只有一份后端与一份 current_focus。
/// 会话模型已定为「单主会话 + current_focus 游标」，切目标不清空对话上下文。
@Observable
final class AppModel {
    var backend: LifeMateBackend
    /// 取值 `goal:{uuid}` 或 nil，由服务端与本地游标共同维护，不入库为会话列。
    var currentFocusGoalID: UUID?
    /// 当前 tab。跨页跳对话只走 `openChat(focusGoalID:)`，不新开导航栈。
    var tab: Tab = .home

    init(backend: LifeMateBackend? = nil) {
        // 运行时默认是本地真库：首次启动读到空库，界面落到空态引导。
        // Preview / 验收传 MockBackend 进来，那份不落盘。
        self.backend = backend ?? Self.makeLocalBackend()
    }

    /// 装配本地后端。配好了模型服务就挂上，没配则对话走本地占位。
    static func makeLocalBackend() -> LocalBackend {
        let local = LocalBackend()
        local.chatClient = ModelSettings.resolved().map { OpenAIChatClient(config: $0) }
        return local
    }

    /// 设置页改完模型配置后调用，让正在跑的实例立刻生效，不用重启。
    func refreshChatClient() {
        guard let local = backend as? LocalBackend else { return }
        local.chatClient = ModelSettings.resolved().map { OpenAIChatClient(config: $0) }
    }

    /// 首页与目标详情里的「聊聊」入口统一走这里：
    /// 会话模型是单主会话，切 tab 时只刷新 current_focus，不清空上下文。
    func openChat(focusGoalID: UUID?) {
        currentFocusGoalID = focusGoalID
        tab = .chat
    }

    /// 本地数据被整体替换过（载入示例 / 清空）。
    /// 各 Tab 用 `.task(id:)` 观察它，否则切回去看到的还是旧快照。
    private(set) var dataRevision = 0

    func markDataChanged() {
        dataRevision += 1
    }
}

enum Tab: String, CaseIterable, Identifiable {
    case home, goals, chat, growth
    var id: String { rawValue }

    /// 四个 tab 一律禁止红点与数字角标（防焦虑红线）。
    var title: String {
        switch self {
        case .home: return "首页"
        case .goals: return "目标"
        case .chat: return "对话"
        case .growth: return "成长"
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var app
    @State private var path = NavigationPath()

    var body: some View {
        @Bindable var app = app
        NavigationStack(path: $path) {
            ZStack(alignment: .bottom) {
                group(for: app.tab)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                LMTabBar(selection: $app.tab)
            }
            .background(LM.Color.bg)
            .navigationDestination(for: Route.self) { route in
                switch route {
                case .goalDetail(let id): GoalDetailView(goalID: id)
                case .growth: GrowthPlaceholderView()
                case .settings: SettingsView()
                }
            }
            .toolbar(.hidden, for: .navigationBar)
        }
        .tint(LM.Color.sage)
    }

    @ViewBuilder
    private func group(for tab: Tab) -> some View {
        switch tab {
        case .home: HomeView()
        case .goals: GoalListView()
        case .chat: ChatView()
        case .growth: GrowthPlaceholderView()
        }
    }
}

/// 跨界面跳转的唯一入口，禁止各页面自己拼 sheet 或 push。
enum Route: Hashable {
    case goalDetail(UUID)
    case growth
    case settings
}
